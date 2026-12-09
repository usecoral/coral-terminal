import Foundation

/// One plan tool's limits as the Mac last read them, for the phone's Usage card (Figma 28).
public struct PlanUsage: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var kind: AgentKind
    /// "Max", "Pro", "Plus", …; nil when the source doesn't say.
    public var plan: String?
    /// Session first, then the week, then model-scoped weeks, in the Mac's order.
    public var limits: [PlanLimit]

    public var id: String { kind.rawValue }

    public init(kind: AgentKind, plan: String? = nil, limits: [PlanLimit]) {
        self.kind = kind
        self.plan = plan
        self.limits = limits
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: .unknown)
        plan = try? c.decodeIfPresent(String.self, forKey: .plan)
        limits = try c.value(.limits, or: [])
    }
}

/// One limit of a plan: what's left and when it resets.
public struct PlanLimit: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// Stable across reads: "claude.session", "claude.weekly", "claude.weekly.fable", "codex.10080".
    public var id: String
    /// "Session", "Week", a model's name for a model-scoped week ("Fable"), "Premium".
    public var label: String
    /// 0...100: what's left, not what's used.
    public var percentLeft: Int
    public var resetsAt: Date?
    public var isWeekly: Bool

    public init(id: String, label: String, percentLeft: Int, resetsAt: Date? = nil, isWeekly: Bool) {
        self.id = id
        self.label = label
        self.percentLeft = percentLeft
        self.resetsAt = resetsAt
        self.isWeekly = isWeekly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: "")
        label = try c.value(.label, or: "")
        percentLeft = min(max(try c.value(.percentLeft, or: 0), 0), 100)
        resetsAt = try? c.decodeIfPresent(Date.self, forKey: .resetsAt)
        isWeekly = try c.value(.isWeekly, or: false)
    }
}
