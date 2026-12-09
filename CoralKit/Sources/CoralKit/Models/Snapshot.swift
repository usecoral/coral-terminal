import Foundation

/// Everything the phone shows, sent in full when it connects.
public struct Snapshot: Codable, Equatable, Hashable, Sendable {
    public var macName: String
    public var agents: [AgentSummary]
    public var queue: [QueueItem]
    public var baton: BatonRun?
    /// Where and what the phone may start. Nil: this Mac doesn't offer starting agents (e.g. an older Mac).
    public var startOptions: StartOptions?
    /// Minutes without input on the Mac before pushes go (0: at once), set on the Mac. Nil: the Mac didn't say.
    public var pushAwayMinutes: Int?
    /// False on Coral Free: the phone shows and alerts but doesn't answer, start, message or ask. Nil: an older Mac
    /// that didn't say, read as allowed (it checks on its side).
    public var phoneActions: Bool?
    /// The animal id picked on the Mac, `"none"` for no companion. Nil: an older Mac (the phone shows Coral).
    public var companion: String?
    /// The Mac app's version ("0.1.2"). Nil: an older Mac that didn't say.
    public var macVersion: String?
    /// The oldest phone build this Mac works with; an older phone asks to be updated. Nil: any.
    public var minPhoneVersion: String?
    /// Each plan tool's limits, live (Figma 28). Nil: an older Mac that doesn't send them.
    public var usage: [PlanUsage]?

    public init(macName: String, agents: [AgentSummary] = [], queue: [QueueItem] = [], baton: BatonRun? = nil,
                startOptions: StartOptions? = nil, pushAwayMinutes: Int? = nil, phoneActions: Bool? = nil,
                companion: String? = nil, macVersion: String? = nil, minPhoneVersion: String? = nil,
                usage: [PlanUsage]? = nil) {
        self.macName = macName
        self.agents = agents
        self.queue = queue
        self.baton = baton
        self.startOptions = startOptions
        self.pushAwayMinutes = pushAwayMinutes
        self.phoneActions = phoneActions
        self.companion = companion
        self.macVersion = macVersion
        self.minPhoneVersion = minPhoneVersion
        self.usage = usage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        macName = try c.value(.macName, or: "")
        agents = try c.value(.agents, or: [])
        queue = try c.value(.queue, or: [])
        baton = try c.decodeIfPresent(BatonRun.self, forKey: .baton)
        startOptions = try c.decodeIfPresent(StartOptions.self, forKey: .startOptions)
        pushAwayMinutes = try? c.decodeIfPresent(Int.self, forKey: .pushAwayMinutes)
        phoneActions = try? c.decodeIfPresent(Bool.self, forKey: .phoneActions)
        companion = try? c.decodeIfPresent(String.self, forKey: .companion)
        macVersion = try? c.decodeIfPresent(String.self, forKey: .macVersion)
        minPhoneVersion = try? c.decodeIfPresent(String.self, forKey: .minPhoneVersion)
        usage = try? c.decodeIfPresent([PlanUsage].self, forKey: .usage)
    }
}
