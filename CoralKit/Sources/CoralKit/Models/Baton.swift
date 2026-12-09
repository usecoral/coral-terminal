import Foundation

/// One step of a Baton run.
public struct BatonPhase: Codable, Equatable, Hashable, Sendable {
    /// An unknown value decodes to `pending`.
    public enum State: String, Codable, Sendable, Hashable, CaseIterable {
        case pending, active, done, failed

        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .pending
        }
    }

    public var title: String
    public var state: State

    public init(title: String, state: State = .pending) {
        self.title = title
        self.state = state
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.value(.title, or: "")
        state = try c.value(.state, or: .pending)
    }
}

/// What happens to a question or approval nothing allows while a run is unattended.
public enum QuestionMode: String, Codable, Sendable, Hashable, CaseIterable {
    /// It waits as a card on the Mac and the phone; the session waits with it.
    case ask
    /// Coral denies it at once and tells the agent to choose its own recommendation; the choice is recorded.
    case agentChooses

    /// An unknown value decodes to `ask`.
    public init(from decoder: Decoder) throws {
        self = QuestionMode(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .ask
    }
}

/// The guard rails the user set for an unattended run.
public struct SafetyLimits: Codable, Equatable, Hashable, Sendable {
    public var newBranch: Bool
    public var commitBeforeHandoff: Bool
    /// 0: no cap.
    public var spendCapUSD: Double
    /// Only what Coral's approval rules (or the user) allow runs. Baton step 3 always enforces it:
    /// sessions run in Claude Code's `default` permission mode whatever this says.
    public var onlyAllowedCommands: Bool
    /// Failed steps after which the run ends.
    public var maxFailures: Int
    /// Stop time, nil for no limit.
    public var until: Date?
    public var questions: QuestionMode
    /// On a plan: the run stops before Claude's week drops under this percent left. 0: no floor. Clamped 0...90.
    public var keepWeekPercent: Int

    public init(newBranch: Bool = true, commitBeforeHandoff: Bool = true, spendCapUSD: Double = 0,
                onlyAllowedCommands: Bool = true, maxFailures: Int = 3, until: Date? = nil,
                questions: QuestionMode = .ask, keepWeekPercent: Int = 20) {
        self.newBranch = newBranch
        self.commitBeforeHandoff = commitBeforeHandoff
        self.spendCapUSD = spendCapUSD
        self.onlyAllowedCommands = onlyAllowedCommands
        self.maxFailures = maxFailures
        self.until = until
        self.questions = questions
        self.keepWeekPercent = min(max(keepWeekPercent, 0), 90)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        newBranch = try c.value(.newBranch, or: true)
        commitBeforeHandoff = try c.value(.commitBeforeHandoff, or: true)
        spendCapUSD = try c.value(.spendCapUSD, or: 0)
        onlyAllowedCommands = try c.value(.onlyAllowedCommands, or: true)
        maxFailures = try c.value(.maxFailures, or: 3)
        until = try c.decodeIfPresent(Date.self, forKey: .until)
        questions = try c.value(.questions, or: .ask)
        keepWeekPercent = min(max(try c.value(.keepWeekPercent, or: 20), 0), 90)
    }
}

/// One agent session that took part in a run.
public struct SessionLink: Codable, Equatable, Hashable, Sendable {
    public var sessionID: String
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    /// Index into the run's `phases` of the phase it worked on.
    public var phase: Int?
    /// The handoff note it wrote for the next session (Markdown).
    public var note: String?

    public init(sessionID: String, title: String = "", startedAt: Date, endedAt: Date? = nil, phase: Int? = nil,
                note: String? = nil) {
        self.sessionID = sessionID
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.phase = phase
        self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        title = try c.value(.title, or: "")
        startedAt = try c.value(.startedAt, or: wireEpoch)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        phase = try c.decodeIfPresent(Int.self, forKey: .phase)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

/// An unattended, multi-session run.
public struct BatonRun: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var folder: String
    /// What the user asked for; every session gets it.
    public var goal: String
    /// The plan whose checkboxes are the phases, relative to `folder` (or absolute). Nil: typed phases.
    public var planFile: String?
    /// Hand off to a fresh session once the main thread's context reaches this many tokens.
    public var contextLimit: Int
    /// The branch the run works on, once made.
    public var branch: String?
    /// The save points it committed, oldest first (full shas).
    public var commits: [String]
    public var startedAt: Date
    public var endedAt: Date?
    public var phases: [BatonPhase]
    /// Index into `phases`.
    public var currentPhase: Int?
    public var spentUSD: Double
    public var limits: SafetyLimits
    public var handoffs: Int
    public var sessions: [SessionLink]
    public var questionsWaiting: Int
    /// Failed steps in a row; a step that finishes cleanly sets it back to 0.
    public var failures: Int
    /// One line per request Coral answered for the agent ("Phase 2: blocked git push origin main").
    public var agentChoices: [String]
    /// Why the run ended, once it has: "Spend cap reached", "Stopped", …
    public var stopReason: String?
    /// Claude Code's billing when the run started; nil = unknown, treat as real money.
    public var billing: Billing?
    /// Claude's all-models week left, percent, latest reading.
    public var weekLeftPercent: Int?
    /// Week used since the run started, percent.
    public var weekUsedPercent: Int?

    public static let defaultContextLimit = 200_000

    public init(id: UUID = UUID(), folder: String = "", goal: String = "", planFile: String? = nil,
                contextLimit: Int = BatonRun.defaultContextLimit, branch: String? = nil, commits: [String] = [], startedAt: Date, endedAt: Date? = nil, phases: [BatonPhase] = [],
                currentPhase: Int? = nil, spentUSD: Double = 0, limits: SafetyLimits = SafetyLimits(), handoffs: Int = 0,
                sessions: [SessionLink] = [], questionsWaiting: Int = 0, failures: Int = 0,
                agentChoices: [String] = [], stopReason: String? = nil, billing: Billing? = nil,
                weekLeftPercent: Int? = nil, weekUsedPercent: Int? = nil) {
        self.id = id
        self.folder = folder
        self.goal = goal
        self.planFile = planFile
        self.contextLimit = contextLimit
        self.branch = branch
        self.commits = commits
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.phases = phases
        self.currentPhase = currentPhase
        self.spentUSD = spentUSD
        self.limits = limits
        self.handoffs = handoffs
        self.sessions = sessions
        self.questionsWaiting = questionsWaiting
        self.failures = failures
        self.agentChoices = agentChoices
        self.stopReason = stopReason
        self.billing = billing
        self.weekLeftPercent = weekLeftPercent
        self.weekUsedPercent = weekUsedPercent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        folder = try c.value(.folder, or: "")
        goal = try c.value(.goal, or: "")
        planFile = try c.decodeIfPresent(String.self, forKey: .planFile)
        contextLimit = try c.value(.contextLimit, or: BatonRun.defaultContextLimit)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        commits = try c.value(.commits, or: [])
        startedAt = try c.value(.startedAt, or: wireEpoch)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        phases = try c.value(.phases, or: [])
        currentPhase = try c.decodeIfPresent(Int.self, forKey: .currentPhase)
        spentUSD = try c.value(.spentUSD, or: 0)
        limits = try c.value(.limits, or: SafetyLimits())
        handoffs = try c.value(.handoffs, or: 0)
        sessions = try c.value(.sessions, or: [])
        questionsWaiting = try c.value(.questionsWaiting, or: 0)
        failures = try c.value(.failures, or: 0)
        agentChoices = try c.value(.agentChoices, or: [])
        stopReason = try c.decodeIfPresent(String.self, forKey: .stopReason)
        billing = try c.decodeIfPresent(Billing.self, forKey: .billing)
        weekLeftPercent = try c.decodeIfPresent(Int.self, forKey: .weekLeftPercent)
        weekUsedPercent = try c.decodeIfPresent(Int.self, forKey: .weekUsedPercent)
    }
}
