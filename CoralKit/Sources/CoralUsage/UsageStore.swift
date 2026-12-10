import CoralKit
import Foundation

/// Each tool's plan and what's left of its limits, for the Usage tab, the footer strip and the
/// running-low pill. Reads Claude Code, Codex, Copilot, Grok and Antigravity off the main actor; OpenCode and Cursor
/// have no source and never appear. A tool that can't be read this time keeps its last snapshot.
@MainActor
public final class UsageStore: ObservableObject {
    public static let shared = UsageStore()

    /// Tools with a plan or limits, in the order Claude Code, Codex, Copilot, Grok, Antigravity. Limits whose reset has
    /// passed show as full until the next fetch.
    @Published public private(set) var tools: [ToolUsage] = []
    /// When any tool last returned fresh data.
    @Published public private(set) var updatedAt: Date?
    /// When a read last came back, whatever it found: with no tool signed in, `updatedAt` stays nil but this doesn't.
    @Published public private(set) var readAt: Date?

    /// Fires when a limit first drops below 25% left, and again below 10%, once per limit per reset window.
    public var onRunningLow: ((AgentKind, UsageLimit) -> Void)?

    /// A fetch younger than this is reused unless forced.
    public static let minInterval: TimeInterval = 60
    public static let visibleInterval: Duration = .seconds(5 * 60)
    public static let hiddenInterval: Duration = .seconds(15 * 60)
    public static let order: [AgentKind] = [.claudeCode, .codex, .copilot, .grok, .antigravity]
    /// Tools read less often than every poll, even when forced, and without holding back the others. Each Grok
    /// read starts a whole Grok agent, so Grok is read at most every 15 minutes; each Antigravity read starts agy,
    /// which asks Google (2–3 s), so at most every 5.
    public static let minIntervals: [AgentKind: TimeInterval] = [.grok: 15 * 60, .antigravity: 5 * 60]

    /// The readers, one per tool. Tests replace them.
    public var readers: [AgentKind: @Sendable (Date) async -> UsageFetch] = [
        .claudeCode: { await ClaudeUsage.fetch(now: $0) },
        .codex: { await CodexUsage.fetch(now: $0) },
        .copilot: { await CopilotUsage.fetch(now: $0) },
        .grok: { await GrokUsage.fetch(now: $0) },
        .antigravity: { await AntigravityUsage.fetch(now: $0) },
    ]

    private let isDemo: Bool
    private let defaults: UserDefaults
    private let now: () -> Date
    private var snapshots: [AgentKind: ToolUsage] = [:]
    /// When each tool last returned fresh data (`.usage`), not a kept snapshot.
    private var freshAt: [AgentKind: Date] = [:]
    /// When each tool in `minIntervals` was last read, whatever came back but `.absent` (nothing was started),
    /// so a failing read waits too while a newly signed-in tool shows on the next refresh.
    private var attemptedAt: [AgentKind: Date] = [:]
    /// Slow tools (`minIntervals`) whose read is still running, so overlapping refreshes start one each.
    private var slowInFlight: Set<AgentKind> = []
    private var lastFetch: Date?
    private var inFlight: Task<Void, Never>?
    /// `stop` was called: nothing is read until the next `setVisible`.
    private var stopped = false
    /// Bumped by `stop`, so a read started before it is dropped when it answers.
    private var generation = 0
    private var poll: Task<Void, Never>?
    private var visible = false
    private var alerts: UsageAlerts
    /// Readings of each tool's all-models week, oldest first, for "used while away" and Baton's week.
    public private(set) var weekSamples: [WeekSample] = []

    /// A reading of the same week this recent is skipped unless it changed.
    public static let sampleInterval: TimeInterval = 30 * 60
    /// Most readings kept, all tools together.
    public static let sampleLimit = 2_000
    public static let samplesKey = "usage.weekSamples"
    /// When each tool's billing changed, oldest first, so old turns show the billing they ran under.
    public private(set) var billingChanges: [BillingChange] = []
    /// Most billing changes kept, all tools together.
    public static let billingChangeLimit = 200
    public static let billingChangesKey = "usage.billingChanges"

    public init(isDemo: Bool = ProcessInfo.processInfo.arguments.contains("-demo"), defaults: UserDefaults = .standard,
                now: @escaping () -> Date = Date.init) {
        self.isDemo = isDemo
        self.defaults = defaults
        self.now = now
        alerts = isDemo ? UsageAlerts() : UsageAlerts.load(from: defaults)
        if isDemo {
            tools = Self.demo(now: now())
            updatedAt = now()
            weekSamples = Self.demoSamples(now: now())
        } else {
            weekSamples = Self.loadSamples(from: defaults).filter { now().timeIntervalSince($0.at) <= WeekUsage.keep }
            billingChanges = Self.loadBillingChanges(from: defaults)
        }
    }

    // MARK: Billing and the week

    /// What the phone's Usage card shows as of `now`: plan tools with limits, none on an API key; passed resets show full.
    public func planUsage(now: Date = Date()) -> [PlanUsage] {
        tools.compactMap { tool in
            guard billing(for: tool.kind) != .apiKey else { return nil }
            let current = tool.current(at: now)
            guard !current.limits.isEmpty else { return nil }
            return PlanUsage(kind: current.kind, plan: current.plan, limits: current.limits.map {
                PlanLimit(id: $0.id, label: $0.label, percentLeft: $0.percentLeft, resetsAt: $0.resetsAt, isWeekly: $0.isWeekly)
            })
        }
    }

    /// How `kind`'s work is paid for now: nil when the tool isn't shown (no usage source, e.g. OpenCode),
    /// `.apiKey` on an API key, `.extraUsage` past the plan's limits on credits, else `.plan`. Always nil for
    /// Grok: the unit of its on-demand use is unknown, so its turns get no billing label.
    public func billing(for kind: AgentKind) -> Billing? {
        guard kind != .grok, let tool = tools.first(where: { $0.kind == kind }) else { return nil }
        if tool.plan == "API key" { return .apiKey }
        if tool.onCredits { return .extraUsage }
        return .plan
    }

    /// How `kind`'s work was paid for at `date` (`billing(_:kind:at:current:)` over the recorded changes).
    public func billing(for kind: AgentKind, at date: Date) -> Billing? {
        Self.billing(billingChanges, kind: kind, at: date, current: billing(for: kind))
    }

    /// The latest change for `kind` from at or before `date`; before every change, the earliest one (the tool
    /// most likely never switched); with no change recorded, `current`.
    public nonisolated static func billing(_ changes: [BillingChange], kind: AgentKind, at date: Date,
                                           current: Billing?) -> Billing? {
        let mine = changes.filter { $0.kind == kind }.sorted { $0.from < $1.from }
        guard let first = mine.first else { return current }
        return (mine.last { $0.from <= date } ?? first).billing
    }

    /// Notes a change when a shown tool's billing differs from its last recorded one; saves when it did.
    private func recordBilling() {
        guard !isDemo else { return }
        var changed = false
        for tool in tools {
            guard let billing = billing(for: tool.kind),
                  billingChanges.last(where: { $0.kind == tool.kind })?.billing != billing else { continue }
            billingChanges.append(BillingChange(kind: tool.kind, billing: billing, from: now()))
            changed = true
        }
        guard changed else { return }
        billingChanges = Array(billingChanges.suffix(Self.billingChangeLimit))
        if let data = try? JSONEncoder().encode(billingChanges) { defaults.set(data, forKey: Self.billingChangesKey) }
    }

    public static func loadBillingChanges(from defaults: UserDefaults) -> [BillingChange] {
        guard let data = defaults.data(forKey: billingChangesKey),
              let changes = try? JSONDecoder().decode([BillingChange].self, from: data) else { return [] }
        return changes.sorted { $0.from < $1.from }
    }

    /// When `kind` last returned fresh data; nil when it never did (a failing read keeps the old time).
    public func fetchedAt(_ kind: AgentKind) -> Date? {
        isDemo ? updatedAt : freshAt[kind]
    }

    /// `kind`'s all-models week now (its first weekly limit); nil when it has none.
    public func weekLeft(_ kind: AgentKind) -> UsageLimit? {
        tools.first(where: { $0.kind == kind })?.limits.first(where: \.isWeekly)
    }

    /// Percent of `kind`'s week used in `(since, until]` (`WeekUsage.used`); nil when the readings can't say.
    /// The demo's readings end at `until`, so any demo away window shows the same use.
    public func weekUsed(_ kind: AgentKind, since: Date, until: Date) -> Int? {
        let samples = isDemo ? Self.demoSamples(now: until) : weekSamples
        return WeekUsage.used(samples.filter { $0.kind == kind }, since: since, until: until)
    }

    /// Keeps a reading of each fresh tool's all-models week when it changed, or the tool's last reading is
    /// `sampleInterval` old; drops readings older than `WeekUsage.keep`, keeps at most `sampleLimit`, and saves.
    private func recordSamples(_ fresh: [ToolUsage]) {
        guard !isDemo else { return }
        let at = now()
        var samples = weekSamples.filter { at.timeIntervalSince($0.at) <= WeekUsage.keep }
        var changed = samples.count != weekSamples.count
        for tool in fresh {
            guard let week = tool.limits.first(where: \.isWeekly) else { continue }
            if let last = samples.last(where: { $0.kind == tool.kind }), last.percentLeft == week.percentLeft,
               UsageAlerts.sameWindow(last.resetsAt, week.resetsAt),
               at.timeIntervalSince(last.at) < Self.sampleInterval {
                continue
            }
            samples.append(WeekSample(kind: tool.kind, at: at, percentLeft: week.percentLeft, resetsAt: week.resetsAt))
            changed = true
        }
        guard changed else { return }
        weekSamples = Array(samples.suffix(Self.sampleLimit))
        if let data = try? JSONEncoder().encode(weekSamples) { defaults.set(data, forKey: Self.samplesKey) }
    }

    public static func loadSamples(from defaults: UserDefaults) -> [WeekSample] {
        guard let data = defaults.data(forKey: samplesKey),
              let samples = try? JSONDecoder().decode([WeekSample].self, from: data) else { return [] }
        return samples.sorted { $0.at < $1.at }
    }

    /// Each tool's all-models week, for the footer strip ("Claude 72% · Codex 99%"). Limits come ordered
    /// session, week, scoped weeks, so it's the first weekly one; a low scoped week has its own pill.
    public var weeklySummary: [(kind: AgentKind, percentLeft: Int)] {
        tools.compactMap { tool in
            tool.limits.first(where: \.isWeekly).map { (tool.kind, $0.percentLeft) }
        }
    }

    // MARK: Refreshing

    /// Reads every tool, unless the last read was under a minute ago (then only re-checks passed resets).
    /// A tool in `minIntervals` read within its interval is skipped, forced or not; one that is due reads in
    /// the background and shows when it answers, without holding this call. Concurrent calls share one read.
    public func refresh(force: Bool = false) async {
        guard !isDemo, !stopped else { return }
        if let inFlight { return await inFlight.value }
        if !force, let lastFetch, now().timeIntervalSince(lastFetch) < Self.minInterval {
            publish()
            return
        }
        let task = Task { await self.fetchAll() }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Polls every 5 minutes while the usage UI is on screen, every 15 otherwise. The first call starts
    /// polling; becoming visible refreshes right away (within the one-minute reuse).
    public func setVisible(_ visible: Bool) {
        guard !isDemo else { return }
        stopped = false
        let changed = visible != self.visible || poll == nil
        self.visible = visible
        guard changed else { return }
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let interval = self.visible ? Self.visibleInterval : Self.hiddenInterval
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// Stops reading until the next `setVisible` (the user took back their yes to reading the tools): no poll, no
    /// new read, and what a read already running finds is dropped.
    public func stop() {
        stopped = true
        generation += 1
        poll?.cancel()
        poll = nil
        inFlight?.cancel()
    }

    /// `stop`, then forgets everything read: the snapshots, and the week readings, billing changes and alerts it
    /// saved.
    public func forget() {
        stop()
        snapshots = [:]
        freshAt = [:]
        attemptedAt = [:]
        lastFetch = nil
        tools = []
        updatedAt = nil
        readAt = nil
        weekSamples = []
        billingChanges = []
        alerts = UsageAlerts()
        guard !isDemo else { return }
        for key in [Self.samplesKey, Self.billingChangesKey, UsageAlerts.defaultsKey] { defaults.removeObject(forKey: key) }
    }

    /// Claude Code reported a rate-limit change (`rate_limit_event`): read again, at most once a minute
    /// unless requests are now refused.
    public func noteRateLimitEvent(rejected: Bool = false, resetsAt: Date? = nil) {
        guard !isDemo else { return }
        Task { await self.refresh(force: rejected) }
    }

    private func fetchAll() async {
        let started = now()
        let generation = generation
        lastFetch = started
        let due = Self.order.filter { !tooSoon($0, at: started) }
        for kind in due where Self.minIntervals[kind] != nil && !slowInFlight.contains(kind) {
            guard let reader = readers[kind] else { continue }
            slowInFlight.insert(kind)
            Task {
                let result = await reader(started)
                self.slowInFlight.remove(kind)
                guard self.generation == generation else { return }
                if result != .absent { self.attemptedAt[kind] = started }
                self.apply([kind: result], at: started)
            }
        }
        let results = await withTaskGroup(of: (AgentKind, UsageFetch).self) { group in
            for kind in due where Self.minIntervals[kind] == nil {
                guard let reader = readers[kind] else { continue }
                group.addTask { (kind, await reader(started)) }
            }
            var results: [AgentKind: UsageFetch] = [:]
            for await (kind, result) in group { results[kind] = result }
            return results
        }
        guard self.generation == generation else { return }
        apply(results, at: started)
    }

    /// Takes in read results: fresh data replaces a snapshot, absent drops it, a kept read leaves it (or
    /// shows the plan alone when there's nothing yet). Then records week readings and publishes.
    private func apply(_ results: [AgentKind: UsageFetch], at started: Date) {
        var freshTools: [ToolUsage] = []
        for (kind, result) in results {
            switch result {
            case .usage(let usage):
                snapshots[kind] = usage
                freshAt[kind] = usage.fetchedAt
                freshTools.append(usage)
            case .absent:
                snapshots[kind] = nil
            case .keep(let plan):
                if snapshots[kind] == nil, let plan {
                    snapshots[kind] = ToolUsage(kind: kind, plan: plan, onCredits: false, limits: [], fetchedAt: started)
                }
            }
        }
        if !freshTools.isEmpty { updatedAt = now() }
        readAt = now()
        recordSamples(freshTools)
        publish()
    }

    /// Whether `kind` was read within its own minimum interval of `date`, fresh or not (an absent read doesn't
    /// count); its snapshot then stands.
    private func tooSoon(_ kind: AgentKind, at date: Date) -> Bool {
        guard let interval = Self.minIntervals[kind], let last = attemptedAt[kind] else { return false }
        return date.timeIntervalSince(last) < interval
    }

    /// Publishes the snapshots as they stand now, and fires running-low alerts.
    private func publish() {
        let at = now()
        let current = Self.order.compactMap { snapshots[$0]?.current(at: at) }.filter(\.isShown)
        if current != tools { tools = current }
        recordBilling()
        let before = alerts
        let fired = alerts.update(current)
        if alerts != before { alerts.save(to: defaults) }
        for (kind, limit) in fired { onRunningLow?(kind, limit) }
    }

    /// For tests: snapshots as if just fetched, then published.
    public func apply(_ results: [AgentKind: UsageFetch]) {
        apply(results, at: now())
    }

    // MARK: Demo

    /// The Figma data: Claude Code on Max and Codex on Pro, with Claude's Fable week running low. The weeks
    /// match the demo away report's usage strip (`demoSamples`).
    public static func demo(now: Date = Date()) -> [ToolUsage] {
        let calendar = Calendar.current
        func next(weekday: Int, hour: Int) -> Date? {
            calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: 0, weekday: weekday),
                              matchingPolicy: .nextTime)
        }
        let thursday = next(weekday: 5, hour: 9)
        let monday = next(weekday: 2, hour: 8)
        return [
            ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false, limits: [
                UsageLimit(id: "claude.session", label: "Session", percentLeft: 62,
                           resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60), isWeekly: false),
                UsageLimit(id: "claude.weekly", label: "Week", percentLeft: 54, resetsAt: thursday, isWeekly: true),
                UsageLimit(id: "claude.weekly.fable", label: "Fable", percentLeft: 18, resetsAt: thursday, isWeekly: true),
            ], fetchedAt: now),
            ToolUsage(kind: .codex, plan: "Pro", onCredits: false, limits: [
                UsageLimit(id: "codex.300", label: "Session", percentLeft: 96,
                           resetsAt: now.addingTimeInterval(4 * 3600 + 10 * 60), isWeekly: false),
                UsageLimit(id: "codex.10080", label: "Week", percentLeft: 93, resetsAt: monday, isWeekly: true),
            ], fetchedAt: now),
        ]
    }

    /// Readings behind the demo away report: since three days ago Claude's week went 72% → 54% left (−18%)
    /// and Codex's 99% → 93% (−6%).
    public static func demoSamples(now: Date = Date()) -> [WeekSample] {
        let tools = demo(now: now)
        let start = now.addingTimeInterval(-3 * 24 * 3600)
        return tools.flatMap { tool -> [WeekSample] in
            guard let week = tool.limits.first(where: \.isWeekly) else { return [] }
            let used = tool.kind == .claudeCode ? 18 : 6
            return [WeekSample(kind: tool.kind, at: start, percentLeft: week.percentLeft + used, resetsAt: week.resetsAt),
                    WeekSample(kind: tool.kind, at: now, percentLeft: week.percentLeft, resetsAt: week.resetsAt)]
        }.sorted { $0.at < $1.at }
    }
}
