import Foundation

/// Which coding agent runs a session.
public enum AgentKind: String, Codable, Sendable, Hashable, CaseIterable {
    case claudeCode, codex, copilot, openCode, grok, antigravity
    /// A raw value this build doesn't know.
    case unknown

    public init(from decoder: Decoder) throws {
        self = AgentKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .copilot: "Copilot"
        case .openCode: "OpenCode"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .unknown: "Agent"
        }
    }
}

/// What a session is doing right now. An unknown value decodes to `idle`.
public enum AgentState: String, Codable, Sendable, Hashable, CaseIterable {
    case needsYou, working, done, idle

    public init(from decoder: Decoder) throws {
        self = AgentState(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .idle
    }
}

/// One file touched by a finished task.
public struct FileChange: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var added: Int?
    public var removed: Int?

    public init(path: String, added: Int? = nil, removed: Int? = nil) {
        self.path = path
        self.added = added
        self.removed = removed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.value(.path, or: "")
        added = try c.decodeIfPresent(Int.self, forKey: .added)
        removed = try c.decodeIfPresent(Int.self, forKey: .removed)
    }
}

/// Describes a finished task.
public struct TurnResult: Codable, Equatable, Hashable, Sendable {
    public var summary: String?
    /// Seconds.
    public var duration: TimeInterval?
    public var files: [FileChange]
    public var costUSD: Double?
    public var finishedAt: Date?
    /// Why the turn ended early (the agent's model or API error), shown instead of a summary. Nil when the
    /// turn finished normally.
    public var failure: String?
    /// Fresh tokens the turn used (input not read from cache + cache writes + output); nil when unknown.
    public var tokens: Int?
    /// How the turn was paid for; nil from an older Mac (treat as real money).
    public var billing: Billing?

    public init(summary: String? = nil, duration: TimeInterval? = nil, files: [FileChange] = [], costUSD: Double? = nil,
                finishedAt: Date? = nil, failure: String? = nil, tokens: Int? = nil, billing: Billing? = nil) {
        self.summary = summary
        self.duration = duration
        self.files = files
        self.costUSD = costUSD
        self.finishedAt = finishedAt
        self.failure = failure
        self.tokens = tokens
        self.billing = billing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration)
        files = try c.value(.files, or: [])
        costUSD = try c.decodeIfPresent(Double.self, forKey: .costUSD)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        failure = try c.decodeIfPresent(String.self, forKey: .failure)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens)
        billing = try c.decodeIfPresent(Billing.self, forKey: .billing)
    }
}

/// Why a session looks stuck.
public struct StuckAlert: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, Hashable, CaseIterable {
        case noProgress, repeatedError, spendRate, overBudget
        /// A raw value this build doesn't know.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var kind: Kind
    public var since: Date
    public var errorText: String?
    public var repeatCount: Int?
    public var costPerMinuteUSD: Double?
    public var spentUSD: Double?
    public var budgetUSD: Double?

    public init(kind: Kind, since: Date, errorText: String? = nil, repeatCount: Int? = nil, costPerMinuteUSD: Double? = nil,
                spentUSD: Double? = nil, budgetUSD: Double? = nil) {
        self.kind = kind
        self.since = since
        self.errorText = errorText
        self.repeatCount = repeatCount
        self.costPerMinuteUSD = costPerMinuteUSD
        self.spentUSD = spentUSD
        self.budgetUSD = budgetUSD
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: .unknown)
        since = try c.value(.since, or: wireEpoch)
        errorText = try c.decodeIfPresent(String.self, forKey: .errorText)
        repeatCount = try c.decodeIfPresent(Int.self, forKey: .repeatCount)
        costPerMinuteUSD = try c.decodeIfPresent(Double.self, forKey: .costPerMinuteUSD)
        spentUSD = try c.decodeIfPresent(Double.self, forKey: .spentUSD)
        budgetUSD = try c.decodeIfPresent(Double.self, forKey: .budgetUSD)
    }
}

/// One agent session as the phone sees it.
public struct AgentSummary: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Session id.
    public var id: String
    public var kind: AgentKind
    public var task: String
    /// Short label like "shop/web".
    public var folder: String
    public var state: AgentState
    public var startedAt: Date
    public var lastActivityAt: Date
    public var waitingSince: Date?
    public var brief: Brief?
    public var lastTurn: TurnResult?
    public var stuck: StuckAlert?
    /// The session runs tools without asking (Claude Code `bypassPermissions`, Codex `bypassPermissions` or
    /// `dontAsk`, Copilot allow-all): a message can make it do anything, and no request comes back first.
    public var runsWithoutAsking: Bool
    /// The SSH server the session runs on ("dev-box"); nil for a session on the Mac itself.
    public var server: String?
    /// Why the session's server is unreachable ("Can't reach dev-box · Retrying…"); nil while it's online.
    public var serverOffline: String?
    /// The session's hand off in progress; nil when none.
    public var handoff: AgentHandoff?
    /// This session started from another one's hand off note; nil otherwise.
    public var handedOffFrom: HandedOffFrom?
    /// The project (git repo) the session's folder belongs to on the Mac; nil from a Mac that doesn't send it, and
    /// for a server's session.
    public var project: ProjectRef?
    /// The Watchdog's watch of the session's prompt; nil when none, and from a Mac that doesn't send it.
    public var watch: AgentWatchSummary?

    public init(id: String, kind: AgentKind = .claudeCode, task: String = "", folder: String = "", state: AgentState = .idle,
                startedAt: Date, lastActivityAt: Date, waitingSince: Date? = nil, brief: Brief? = nil,
                lastTurn: TurnResult? = nil, stuck: StuckAlert? = nil, runsWithoutAsking: Bool = false,
                server: String? = nil, serverOffline: String? = nil, handoff: AgentHandoff? = nil,
                handedOffFrom: HandedOffFrom? = nil, project: ProjectRef? = nil, watch: AgentWatchSummary? = nil) {
        self.id = id
        self.kind = kind
        self.task = task
        self.folder = folder
        self.state = state
        self.startedAt = startedAt
        self.lastActivityAt = lastActivityAt
        self.waitingSince = waitingSince
        self.brief = brief
        self.lastTurn = lastTurn
        self.stuck = stuck
        self.runsWithoutAsking = runsWithoutAsking
        self.server = server
        self.serverOffline = serverOffline
        self.handoff = handoff
        self.handedOffFrom = handedOffFrom
        self.project = project
        self.watch = watch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.value(.kind, or: .unknown)
        task = try c.value(.task, or: "")
        folder = try c.value(.folder, or: "")
        state = try c.value(.state, or: .idle)
        startedAt = try c.value(.startedAt, or: wireEpoch)
        lastActivityAt = try c.value(.lastActivityAt, or: wireEpoch)
        waitingSince = try c.decodeIfPresent(Date.self, forKey: .waitingSince)
        brief = try c.decodeIfPresent(Brief.self, forKey: .brief)
        lastTurn = try c.decodeIfPresent(TurnResult.self, forKey: .lastTurn)
        stuck = try c.decodeIfPresent(StuckAlert.self, forKey: .stuck)
        runsWithoutAsking = try c.value(.runsWithoutAsking, or: false)
        server = try c.decodeIfPresent(String.self, forKey: .server)
        serverOffline = try c.decodeIfPresent(String.self, forKey: .serverOffline)
        handoff = try c.decodeIfPresent(AgentHandoff.self, forKey: .handoff)
        handedOffFrom = try c.decodeIfPresent(HandedOffFrom.self, forKey: .handedOffFrom)
        project = try c.decodeIfPresent(ProjectRef.self, forKey: .project)
        watch = try? c.decodeIfPresent(AgentWatchSummary.self, forKey: .watch)
    }
}
