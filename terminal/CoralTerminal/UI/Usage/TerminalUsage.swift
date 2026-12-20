import Combine
import CoralKit
import CoralUsage
import Foundation
import Observation

/// What's left of each agent tool's plan, for the top bar's Usage button and its card (Figma US1–US8). The readers
/// are the island's (`CoralUsage`); this keeps the user's yes to reading the tools' sign-ins, starts and stops
/// polling, and says which tool the button shows.
@MainActor
@Observable
final class TerminalUsage {
    /// Where the yes to reading the tools' sign-ins is kept.
    static let consentKey = "CoralTerminalUsageConsent"

    /// The user said yes, or this is the sample (which reads nothing).
    private(set) var consented: Bool
    /// Each tool's plan and limits, in the order Claude Code, Codex, Copilot, Grok, Antigravity.
    private(set) var tools: [ToolUsage] = [] {
        didSet { if oldValue != tools { toolsGeneration &+= 1 } }
    }
    /// Moves on with every read that sets `tools`, so what is worked out from them (`SnoozeMenu.usageReset`) is
    /// worked out again once, and views reading it redraw.
    private(set) var toolsGeneration = 0
    /// When any tool last answered.
    private(set) var updatedAt: Date?
    /// A read since the yes has come back, whatever it found, so an empty list means no tool was found.
    private(set) var loaded = false
    /// The sample: invented numbers, nothing read from this Mac.
    let isSample: Bool

    @ObservationIgnored private let store: UsageStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var sinks: Set<AnyCancellable> = []
    /// The card is on screen, so a read started by the yes polls at the card's pace.
    @ObservationIgnored private var cardShown = false
    /// MS3.7: a mission is metering spend, so reads keep the card's pace while it runs.
    @ObservationIgnored private var missionRunning = false
    /// MS3.7: told after each read with this Mac's tools (never the sample's, never without the yes), so missions
    /// meter their spend. Only the app's wiring sets it.
    @ObservationIgnored static var read: (@MainActor ([ToolUsage]) -> Void)?

    init(store: UsageStore, defaults: UserDefaults = .standard, isSample: Bool = false) {
        self.store = store
        self.defaults = defaults
        self.isSample = isSample
        consented = isSample || defaults.bool(forKey: Self.consentKey)
        store.$tools.sink { [weak self] tools in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tools = tools
                if self.consented, !self.isSample, !tools.isEmpty { Self.read?(tools) }
            }
        }.store(in: &sinks)
        store.$updatedAt.sink { [weak self] at in MainActor.assumeIsolated { self?.updatedAt = at } }.store(in: &sinks)
        store.$readAt.sink { [weak self] at in MainActor.assumeIsolated { self?.loaded = at != nil } }.store(in: &sinks)
        if isSample { loaded = true }
        if consented, !isSample { start() }
    }

    /// The app's, shared by every window: this Mac's tools, or in Debug the sample with `-SampleUsage NAME`.
    static let app: TerminalUsage = {
        #if DEBUG
        if let name = LaunchArgument.string("SampleUsage"), let sample = SampleUsage(rawValue: name) {
            return TerminalUsage(store: sample.store(), defaults: UserDefaults(suiteName: "CoralTerminalSampleUsage") ?? .standard,
                                 isSample: true)
        }
        #endif
        // Set once, before any read: the readers find gh, codex and grok on the login shell's PATH, as the new-agent
        // menu does.
        UsageIO.locate = { name in
            let path = await InstalledAgents.loginPATH() ?? []
            return InstalledAgents.locate(name, in: path + UsageIO.usualFolders(home: NSHomeDirectory()))?.path
        }
        return TerminalUsage(store: .shared)
    }()

    /// Keeps the yes and reads every tool now.
    func consent() {
        guard !consented else { return }
        consented = true
        defaults.set(true, forKey: Self.consentKey)
        start()
    }

    /// Stops reading, forgets what was read and the yes: the button asks again on its next click.
    func revoke() {
        guard !isSample else { return }
        consented = false
        defaults.removeObject(forKey: Self.consentKey)
        store.forget()
    }

    /// The card is on screen: read now (within the store's one-minute reuse) and every 5 minutes while it shows;
    /// every 15 once it goes.
    func setCardShown(_ shown: Bool) {
        cardShown = shown
        guard consented, !isSample else { return }
        store.setVisible(shown || missionRunning)
        if shown { Task { await store.refresh() } }
    }

    /// MS2.5: a lead asked (`read_usage`): read now, unless the last read is under a minute old (the store's reuse).
    /// Nothing without the yes.
    func readForAgent() async {
        guard consented, !isSample else { return }
        await store.refresh()
    }

    /// The button has nothing to show: the yes was given, the first read came back, and no tool has a plan.
    var nothingFound: Bool { consented && loaded && tools.isEmpty }

    /// MS3.7: while a mission runs, read every 5 minutes as the card does, so its limit holds within a read.
    func setMissionRunning(_ running: Bool) {
        guard running != missionRunning else { return }
        missionRunning = running
        guard consented, !isSample else { return }
        store.setVisible(cardShown || running)
    }

    /// The person's yes is in, so spend can be metered.
    var canMeter: Bool { consented && !isSample }

    private func start() {
        store.setVisible(cardShown || missionRunning)
        Task { await store.refresh(force: true) }
    }
}

// MARK: Which tool the button shows

/// The tool and limit on the Usage button: the open tab's tool and its tightest limit; a plain Terminal, Home or All
/// shows the tool with the least left; and any tool under 25% takes the button, lowest first, so a limit about to stop
/// another agent never hides. A week of one model only counts for a tab running that model.
enum UsagePick {
    static let low = 25
    static let critical = 10

    struct Shown: Equatable {
        let kind: CoralKit.AgentKind
        let limit: UsageLimit
    }

    /// The limit with the least left (the first of equals, so a session before its week). A week of one model only
    /// ("Fable") counts when the open tab runs that model: an empty Fable week doesn't stop an Opus agent.
    static func tightest(_ tool: ToolUsage, model: String? = nil) -> UsageLimit? {
        tool.limits.filter { applies($0, model: model) }.min { $0.percentLeft < $1.percentLeft }
    }

    /// A model-scoped week ("claude.weekly.fable") applies only to a tab whose model names it ("Fable 5.1").
    static func applies(_ limit: UsageLimit, model: String?) -> Bool {
        guard limit.id.hasPrefix("claude.weekly.") else { return true }
        guard let model, !model.isEmpty else { return false }
        return model.localizedCaseInsensitiveContains(limit.label)
    }

    /// `model`: the open tab's model ("Opus 5.5"), nil when unknown or a plain Terminal. `running`: the tools some
    /// tab of the open project (or of All) runs. A tool under 25% takes the button only when such a tab runs it: an Antigravity plan at 9%
    /// doesn't push Claude off while every agent is Claude. nil counts every tool as running.
    static func shown(_ tools: [ToolUsage], focused: CoralKit.AgentKind?, model: String? = nil,
                      running: Set<CoralKit.AgentKind>? = nil) -> Shown? {
        let all = tools.compactMap { tool in
            tightest(tool, model: tool.kind == focused ? model : nil).map { Shown(kind: tool.kind, limit: $0) }
        }
        let inUse = running.map { running in all.filter { running.contains($0.kind) || $0.kind == focused } } ?? all
        let byLeft: (Shown, Shown) -> Bool = { $0.limit.percentLeft < $1.limit.percentLeft }
        guard let lowest = (inUse.isEmpty ? all : inUse).min(by: byLeft) else { return nil }
        if lowest.limit.percentLeft < low { return lowest }
        return all.first { $0.kind == focused } ?? lowest
    }

    /// The tab's agent as the usage readers name it; nil for a plain Terminal.
    static func kind(_ agent: AgentKind?) -> CoralKit.AgentKind? {
        guard let agent, agent != .shell else { return nil }
        return CoralKit.AgentKind(rawValue: agent.rawValue)
    }

    /// The button's name for a tool: "Claude", "Codex", "Copilot", "Grok".
    static func shortName(_ kind: CoralKit.AgentKind) -> String {
        kind == .claudeCode ? "Claude" : kind.displayName
    }

    /// A limit as the tip and VoiceOver say it: "Claude session", "Codex week", "Claude Fable".
    static func limitName(_ kind: CoralKit.AgentKind, _ limit: UsageLimit) -> String {
        switch limit.label {
        case "Session", "Week", "Month", "Premium": "\(shortName(kind)) \(limit.label.lowercased())"
        default: "\(shortName(kind)) \(limit.label)"
        }
    }

    /// "Claude session · 41% left · resets in 2h 14m"
    static func tip(_ shown: Shown, now: Date) -> String {
        [limitName(shown.kind, shown.limit), UsageFormat.percentText(shown.limit.percentLeft),
         UsageFormat.resetText(shown.limit.resetsAt, now: now).map { "resets \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// How low a limit is: the usual colors, amber under 25% left, red under 10%.
enum UsageLevel: Equatable {
    case normal, low, critical

    init(percentLeft: Int) {
        self = percentLeft < UsagePick.critical ? .critical : percentLeft < UsagePick.low ? .low : .normal
    }
}

// MARK: Sample

#if DEBUG
/// `-SampleUsage NAME` (Debug): the Figma states with invented numbers. Nothing is read from this Mac.
enum SampleUsage: String {
    /// US1, US2: Claude 41% of its session, Codex fine.
    case ok
    /// US3: Codex 18% of its week, so it takes the button.
    case low
    /// US4: Claude 7% of its session, running out before it resets.
    case critical
    /// The yes was given and no tool was found: the button hides.
    case empty
    /// AS9 (Figma SZ4): Claude's session at 0%, back in about 2 hours: the limit card shows on an open Claude tab.
    case out

    @MainActor func store(now: Date = Date()) -> UsageStore {
        let store = UsageStore(isDemo: true, defaults: UserDefaults(suiteName: "CoralTerminalSampleUsage") ?? .standard,
                               now: { Date() })
        store.apply([.claudeCode: claude(now), .codex: codex(now), .copilot: .absent, .grok: .absent])
        return store
    }

    private func claude(_ now: Date) -> UsageFetch {
        guard self != .empty else { return .absent }
        let session = self == .critical ? 7 : self == .out ? 0 : 41
        let reset: TimeInterval = self == .critical ? 70 * 60 : self == .out ? 2 * 3600 : 2 * 3600 + 14 * 60
        return .usage(ToolUsage(kind: .claudeCode, plan: "Max", onCredits: false, limits: [
            UsageLimit(id: "claude.session", label: "Session", percentLeft: session,
                       resetsAt: now.addingTimeInterval(reset), isWeekly: false),
            UsageLimit(id: "claude.weekly", label: "Week", percentLeft: self == .critical ? 58 : 72,
                       resetsAt: Self.next(weekday: 5, after: now), isWeekly: true),
        ], fetchedAt: now))
    }

    private func codex(_ now: Date) -> UsageFetch {
        guard self != .empty else { return .absent }
        return .usage(ToolUsage(kind: .codex, plan: "Plus", onCredits: false, limits: [
            UsageLimit(id: "codex.300", label: "Session", percentLeft: 88, resetsAt: now.addingTimeInterval(3 * 3600 + 2 * 60),
                       isWeekly: false),
            UsageLimit(id: "codex.10080", label: "Week", percentLeft: self == .ok ? 64 : 18,
                       resetsAt: Self.next(weekday: 2, after: now), isWeekly: true),
        ], fetchedAt: now))
    }

    private static func next(weekday: Int, after now: Date) -> Date? {
        Calendar.current.nextDate(after: now, matching: DateComponents(hour: 9, minute: 0, weekday: weekday),
                                  matchingPolicy: .nextTime)
    }
}
#endif
