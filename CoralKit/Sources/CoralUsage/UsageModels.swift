import CoralKit
import Foundation

/// One usage limit of a tool's plan: how much is left and when it resets.
public struct UsageLimit: Equatable, Identifiable, Sendable {
    /// Stable across fetches: "claude.session", "claude.weekly", "claude.weekly.fable", "codex.10080", "copilot.premium".
    public let id: String
    /// "Session" (windows of a few hours), "Week", a model's name for a model-scoped week ("Fable"), "Premium".
    public let label: String
    /// 0...100: what's left, not what's used.
    public let percentLeft: Int
    public let resetsAt: Date?
    public let isWeekly: Bool

    public init(id: String, label: String, percentLeft: Int, resetsAt: Date?, isWeekly: Bool) {
        self.id = id
        self.label = label
        self.percentLeft = percentLeft
        self.resetsAt = resetsAt
        self.isWeekly = isWeekly
    }

    /// What's left given the percent used, clamped to 0...100 (over 100 used is 0 left, negative is 100).
    public static func percentLeft(used: Double) -> Int {
        guard used.isFinite else { return 100 }
        return max(0, min(100, 100 - Int(used.rounded())))
    }

    /// This limit as it stands at `now`: once its reset has passed it's full again, with no reset time,
    /// until the next fetch says otherwise.
    public func current(at now: Date) -> UsageLimit {
        guard let resetsAt, resetsAt <= now else { return self }
        return UsageLimit(id: id, label: label, percentLeft: 100, resetsAt: nil, isWeekly: isWeekly)
    }
}

/// When a limit reaches 0% left at its pace so far this window.
public struct UsageProjection: Equatable, Sendable {
    public let emptyAt: Date
    /// It reaches 0% before it resets.
    public let runsOut: Bool

    public init(emptyAt: Date, runsOut: Bool) {
        self.emptyAt = emptyAt
        self.runsOut = runsOut
    }
}

extension UsageLimit {
    /// The least use and time into a window before its pace means anything.
    public static let projectionMinUsed = 2
    public static let projectionMinElapsed: TimeInterval = 15 * 60

    /// When this limit's window began, from its id and reset: Claude's and Antigravity's 5 hours, Claude's, Grok's and
    /// Antigravity's weeks 7 days, Codex's from its id ("codex.300" = 300 minutes), Copilot's premium and Grok's month a calendar month.
    /// Nil for unknown windows or without a reset time.
    public func windowStart(calendar: Calendar = .current) -> Date? {
        guard let resetsAt else { return nil }
        let day: TimeInterval = 24 * 3600
        if id == "claude.session" || id == "antigravity.5h" {
            return resetsAt.addingTimeInterval(-5 * 3600)
        }
        if id == "claude.weekly" || id.hasPrefix("claude.weekly.") || id == "grok.weekly" || id == "antigravity.weekly" {
            return resetsAt.addingTimeInterval(-7 * day)
        }
        if id.hasPrefix("codex."), let minutes = Int(id.dropFirst("codex.".count)), minutes > 0 {
            return resetsAt.addingTimeInterval(-TimeInterval(minutes) * 60)
        }
        if id == "copilot.premium" || id == "grok.monthly" {
            return calendar.date(byAdding: .month, value: -1, to: resetsAt)
        }
        return nil
    }

    /// When this limit hits 0% at its average pace since the window began (used ÷ time elapsed). Nil when its window
    /// is unknown, it has reset or is empty, or under `projectionMinUsed`% used or `projectionMinElapsed` in.
    public func projection(at now: Date, calendar: Calendar = .current) -> UsageProjection? {
        guard let resetsAt, resetsAt > now, percentLeft > 0, let start = windowStart(calendar: calendar) else { return nil }
        let elapsed = now.timeIntervalSince(start)
        let used = 100 - percentLeft
        guard used >= Self.projectionMinUsed, elapsed >= Self.projectionMinElapsed else { return nil }
        let emptyAt = now.addingTimeInterval(Double(percentLeft) * elapsed / Double(used))
        return UsageProjection(emptyAt: emptyAt, runsOut: emptyAt < resetsAt)
    }
}

/// One tool's plan and limits, as last fetched.
public struct ToolUsage: Equatable, Sendable {
    public let kind: AgentKind
    /// "Max", "Pro", "Plus", "Team", "API key", …; nil when the source doesn't say.
    public let plan: String?
    /// Past the plan's limits and running on extra usage or credits.
    public let onCredits: Bool
    /// Session first, then the week, then model-scoped weeks.
    public let limits: [UsageLimit]
    public let fetchedAt: Date

    public init(kind: AgentKind, plan: String?, onCredits: Bool, limits: [UsageLimit], fetchedAt: Date) {
        self.kind = kind
        self.plan = plan
        self.onCredits = onCredits
        self.limits = limits
        self.fetchedAt = fetchedAt
    }

    /// This snapshot with every limit as it stands at `now` (`UsageLimit.current`).
    public func current(at now: Date) -> ToolUsage {
        ToolUsage(kind: kind, plan: plan, onCredits: onCredits, limits: limits.map { $0.current(at: now) },
                  fetchedAt: fetchedAt)
    }

    /// Worth showing: it has a plan or at least one limit.
    public var isShown: Bool { plan != nil || !limits.isEmpty }
}

/// What one reader found this cycle.
public enum UsageFetch: Equatable, Sendable {
    /// Fresh data.
    case usage(ToolUsage)
    /// The tool isn't installed or isn't signed in: it leaves the list.
    case absent
    /// Couldn't read it this time (offline, expired token, timeout): keep the last snapshot. `plan`, when known,
    /// stands in if there's no snapshot yet.
    case keep(plan: String?)
}

/// Decides when a limit is running low: the first time it drops below 25% left, and again below 10%,
/// once per limit per reset window. Its memory survives relaunches, so a low limit alerts once, not
/// on every launch.
public struct UsageAlerts: Equatable {
    public struct Entry: Codable, Equatable {
        /// The last level alerted: 25 or 10.
        public var threshold: Int
        /// The window it was alerted in.
        public var resetsAt: Date?

        public init(threshold: Int, resetsAt: Date?) {
            self.threshold = threshold
            self.resetsAt = resetsAt
        }
    }

    /// Reset times this close are the same window; servers move them by fractions of a second between fetches.
    public static let sameWindowTolerance: TimeInterval = 10 * 60

    public private(set) var alerted: [String: Entry] = [:]

    public init(alerted: [String: Entry] = [:]) { self.alerted = alerted }

    /// The level a limit is below: 10, 25, or nil when it isn't low.
    public static func level(percentLeft: Int) -> Int? {
        percentLeft < 10 ? 10 : percentLeft < 25 ? 25 : nil
    }

    /// Records a new snapshot of `tools` and returns the limits that just crossed a level.
    public mutating func update(_ tools: [ToolUsage]) -> [(kind: AgentKind, limit: UsageLimit)] {
        var fired: [(kind: AgentKind, limit: UsageLimit)] = []
        for tool in tools {
            for limit in tool.limits {
                let key = tool.kind.rawValue + "|" + limit.id
                if let entry = alerted[key], !Self.sameWindow(entry.resetsAt, limit.resetsAt) {
                    alerted[key] = nil
                }
                guard let level = Self.level(percentLeft: limit.percentLeft) else {
                    alerted[key] = nil
                    continue
                }
                if let entry = alerted[key], entry.threshold <= level { continue }
                alerted[key] = Entry(threshold: level, resetsAt: limit.resetsAt)
                fired.append((tool.kind, limit))
            }
        }
        return fired
    }

    public static func sameWindow(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) < sameWindowTolerance
        default: false
        }
    }

    // MARK: Persistence

    public static let defaultsKey = "usage.alerted"

    public static func load(from defaults: UserDefaults) -> UsageAlerts {
        guard let data = defaults.data(forKey: defaultsKey),
              let alerted = try? JSONDecoder().decode([String: Entry].self, from: data) else { return UsageAlerts() }
        return UsageAlerts(alerted: alerted)
    }

    public func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(alerted) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

/// One reading of a tool's all-models week (the first `isWeekly` limit).
public struct WeekSample: Codable, Equatable, Sendable {
    public let kind: AgentKind
    public let at: Date
    public let percentLeft: Int
    public let resetsAt: Date?

    public init(kind: AgentKind, at: Date, percentLeft: Int, resetsAt: Date?) {
        self.kind = kind
        self.at = at
        self.percentLeft = percentLeft
        self.resetsAt = resetsAt
    }
}

public enum WeekUsage {
    /// Readings older than this are dropped.
    public static let keep: TimeInterval = 8 * 24 * 3600
    /// With no reading at or before `since`, the first reading may start this late and still count.
    public static let lateStart: TimeInterval = 30 * 60

    /// Percent of the week used in (since, until], from the readings of one tool. Walks from the last reading at or
    /// before `since` (else the first one within `lateStart` after it) to the last reading at or before `until`.
    /// Within one window a drop in what's left is use; across a reset (resetsAt moved) the new window's use so far
    /// (100 − left) counts and the old window's tail is unknown. Nil when there's no usable start reading or no
    /// later reading.
    public static func used(_ samples: [WeekSample], since: Date, until: Date) -> Int? {
        let sorted = samples.filter { $0.at <= until }.sorted { $0.at < $1.at }
        guard let start = sorted.lastIndex(where: { $0.at <= since })
                ?? sorted.firstIndex(where: { $0.at.timeIntervalSince(since) <= lateStart }),
              start < sorted.count - 1 || sorted[start].at > since else { return nil }
        var used = 0
        var previous = sorted[start]
        for sample in sorted[(start + 1)...] {
            if UsageAlerts.sameWindow(previous.resetsAt, sample.resetsAt) {
                used += max(0, previous.percentLeft - sample.percentLeft)
            } else {
                used += max(0, 100 - sample.percentLeft)
            }
            previous = sample
        }
        return used
    }
}

/// From `from` on, `kind`'s work was paid for under `billing` (as `UsageStore.billing(for:)` read it).
public struct BillingChange: Codable, Equatable, Sendable {
    public let kind: AgentKind
    public let billing: Billing
    public let from: Date

    public init(kind: AgentKind, billing: Billing, from: Date) {
        self.kind = kind
        self.billing = billing
        self.from = from
    }
}
