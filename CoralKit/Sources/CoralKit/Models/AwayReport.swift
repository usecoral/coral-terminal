import Foundation

/// What happened on a Mac while the phone was away. The Mac sends it just before the sync reply's snapshot
/// when the phone comes back after `minimumAway`, and with the morning push. The phone keeps the latest
/// per Mac for its Report tab.
public struct AwayReport: Codable, Equatable, Sendable, Identifiable {
    /// The phone must have been away this long for a report on open.
    public static let minimumAway: TimeInterval = 3 * 60 * 60

    public var id: UUID
    /// When the phone was last seen, or the end of the last report.
    public var since: Date
    /// When the Mac made it.
    public var until: Date
    /// One per session, newest first: its last turn that ended in the window. Baton's sessions are left out;
    /// they're in `baton`.
    public var finished: [AwayTurn]
    /// Questions and approvals still waiting when the report was made.
    public var waiting: Int
    /// Agents stuck when the report was made.
    public var stuck: [AwayStuck]
    /// Known real-money spend in the window (API key, extra usage, tools without a usage source); plan work
    /// never counts. Nil when none.
    public var spentUSD: Double?
    /// The Baton run that went on in the window, trimmed like the snapshot's.
    public var baton: BatonRun?
    /// Plan usage per tool: the week left now and what the window used. Empty when none is known.
    public var usage: [AwayUsage]
    /// How the spend in `spentUSD` was paid for; nil when mixed or unknown.
    public var spentBilling: Billing?

    public init(id: UUID = UUID(), since: Date, until: Date, finished: [AwayTurn] = [], waiting: Int = 0,
                stuck: [AwayStuck] = [], spentUSD: Double? = nil, baton: BatonRun? = nil, usage: [AwayUsage] = [],
                spentBilling: Billing? = nil) {
        self.id = id
        self.since = since
        self.until = until
        self.finished = finished
        self.waiting = waiting
        self.stuck = stuck
        self.spentUSD = spentUSD
        self.baton = baton
        self.usage = usage
        self.spentBilling = spentBilling
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        since = try c.decode(Date.self, forKey: .since)
        until = try c.decode(Date.self, forKey: .until)
        finished = try c.value(.finished, or: [])
        waiting = try c.value(.waiting, or: 0)
        stuck = try c.value(.stuck, or: [])
        spentUSD = try c.value(.spentUSD, or: nil)
        baton = try c.value(.baton, or: nil)
        usage = try c.value(.usage, or: [])
        spentBilling = try c.decodeIfPresent(Billing.self, forKey: .spentBilling)
    }
}

/// One plan tool's week in an away report.
public struct AwayUsage: Codable, Equatable, Sendable, Identifiable {
    public var kind: AgentKind
    /// 0...100, the week now.
    public var percentLeft: Int
    /// Used in the window, 0 or more.
    public var usedPercent: Int
    /// When the week resets, if known.
    public var resetsAt: Date?

    public var id: String { kind.rawValue }

    public init(kind: AgentKind, percentLeft: Int, usedPercent: Int, resetsAt: Date? = nil) {
        self.kind = kind
        self.percentLeft = percentLeft
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: .unknown)
        percentLeft = min(max(try c.value(.percentLeft, or: 0), 0), 100)
        usedPercent = max(try c.value(.usedPercent, or: 0), 0)
        resetsAt = try c.decodeIfPresent(Date.self, forKey: .resetsAt)
    }
}

/// A session's last turn that ended while the phone was away.
public struct AwayTurn: Codable, Equatable, Sendable, Identifiable {
    public var sessionID: String
    /// The Brief's title, else the task.
    public var title: String
    public var kind: AgentKind
    public var folder: String
    /// What the turn did, short; nil when unknown.
    public var summary: String?
    public var finishedAt: Date
    public var costUSD: Double?
    /// Fresh tokens the turn used; nil when unknown.
    public var tokens: Int?
    /// How the turn was paid for; nil from an older Mac.
    public var billing: Billing?
    /// The turn ended in an error.
    public var failed: Bool
    /// The session is still open on the Mac, so its agent screen works on the phone.
    public var live: Bool

    public var id: String { sessionID }

    public init(sessionID: String, title: String, kind: AgentKind, folder: String, summary: String? = nil,
                finishedAt: Date, costUSD: Double? = nil, failed: Bool = false, live: Bool = false,
                tokens: Int? = nil, billing: Billing? = nil) {
        self.sessionID = sessionID
        self.title = title
        self.kind = kind
        self.folder = folder
        self.summary = summary
        self.finishedAt = finishedAt
        self.costUSD = costUSD
        self.failed = failed
        self.live = live
        self.tokens = tokens
        self.billing = billing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        title = try c.value(.title, or: "")
        kind = try c.value(.kind, or: .unknown)
        folder = try c.value(.folder, or: "")
        summary = try c.value(.summary, or: nil)
        finishedAt = try c.decode(Date.self, forKey: .finishedAt)
        costUSD = try c.value(.costUSD, or: nil)
        failed = try c.value(.failed, or: false)
        live = try c.value(.live, or: false)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens)
        billing = try c.decodeIfPresent(Billing.self, forKey: .billing)
    }
}

/// An agent stuck when the report was made.
public struct AwayStuck: Codable, Equatable, Sendable, Identifiable {
    public var sessionID: String
    public var title: String
    /// "No progress for 12 min", "Same error 3 times".
    public var line: String

    public var id: String { sessionID }

    public init(sessionID: String, title: String, line: String) {
        self.sessionID = sessionID
        self.title = title
        self.line = line
    }
}

/// Mac → phone, only inside an Apple push: the morning report is ready.
public struct ReportNotice: Codable, Equatable, Sendable {
    public var reportID: UUID
    /// "Good morning".
    public var title: String
    /// `AwaySummary.headline`.
    public var body: String

    public init(reportID: UUID, title: String, body: String) {
        self.reportID = reportID
        self.title = title
        self.body = body
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reportID = try c.decode(UUID.self, forKey: .reportID)
        title = try c.value(.title, or: "Good morning")
        body = try c.value(.body, or: "")
    }
}

/// Phone → Mac: when to send the morning push, and whether to push when an agent finishes.
/// A Mac that never got one uses `standard`.
public struct ReportSettings: Codable, Equatable, Sendable {
    public static let standard = ReportSettings(morningPush: true, hour: 8, minute: 0,
                                                timeZone: TimeZone.current.identifier)

    public var morningPush: Bool
    public var hour: Int
    public var minute: Int
    /// The phone's time zone identifier, so 8:00 means 8:00 where the phone is.
    public var timeZone: String
    /// Push a `DoneNotice` when an agent finishes while the user is away from the Mac. Missing: on.
    public var donePush: Bool

    public init(morningPush: Bool, hour: Int, minute: Int, timeZone: String, donePush: Bool = true) {
        self.morningPush = morningPush
        self.hour = hour
        self.minute = minute
        self.timeZone = timeZone
        self.donePush = donePush
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        morningPush = try c.value(.morningPush, or: true)
        hour = min(max(try c.value(.hour, or: 8), 0), 23)
        minute = min(max(try c.value(.minute, or: 0), 0), 59)
        timeZone = try c.value(.timeZone, or: TimeZone.current.identifier)
        donePush = try c.value(.donePush, or: true)
    }
}

/// Short texts about an away report, shared by the Mac and the phone.
public enum AwaySummary {
    /// Nothing happened: no report is sent and no push goes out.
    public static func isEmpty(_ report: AwayReport) -> Bool {
        report.finished.isEmpty && report.waiting == 0 && report.stuck.isEmpty && report.baton == nil
    }

    /// The push body and Home card line, e.g. "Baton: 3 of 4 phases done · 2 agents finished · 1 question waiting
    /// · 1 stuck · $4.20 spent". Zeros are left out; the spend only when known and above 0.
    public static func headline(_ report: AwayReport) -> String {
        headlineParts(report).joined(separator: " · ")
    }

    public static func headlineParts(_ report: AwayReport) -> [String] {
        var parts: [String] = []
        if let run = report.baton {
            let progress = BatonSummary.progress(run)
            parts.append(progress.isEmpty ? "Baton ran" : "Baton: \(progress)")
        }
        let finished = report.finished.count
        if finished > 0 { parts.append(finished == 1 ? "1 agent finished" : "\(finished) agents finished") }
        if report.waiting > 0 {
            parts.append(report.waiting == 1 ? "1 question waiting" : "\(report.waiting) questions waiting")
        }
        if !report.stuck.isEmpty { parts.append("\(report.stuck.count) stuck") }
        if let spent = report.spentUSD, spent > 0 { parts.append(String(format: "$%.2f spent", spent)) }
        return parts
    }

    /// "Good morning" from 5:00 to 11:59, "Good afternoon" to 16:59, else "Good evening".
    public static func greeting(_ date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }
}
