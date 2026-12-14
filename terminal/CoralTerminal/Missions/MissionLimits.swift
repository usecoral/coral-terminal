import Foundation

#if MISSIONS
/// Settings › Missions › On its own (missions-plan.md MS3.6, Figma M6): how much Coral does without asking.
enum MissionMode: String, Codable, CaseIterable, Sendable {
    /// Coral saves the lead's plan and starts nothing until the person's Start (M1.5).
    case askFirst
    /// Coral picks the shape and starts; the live card tells it in one line (M1). The default.
    case smart
    /// Smart, plus review notes go to agents and failed checks retry without asking. Recorded per mission now; MS4 and
    /// MS5 read it when review and checks exist.
    case handsOff

    var title: String {
        switch self {
        case .askFirst: "Ask first"
        case .smart: "Smart"
        case .handsOff: "Hands-off"
        }
    }

    var line: String {
        switch self {
        case .askFirst: "Coral shows the plan and waits for Start."
        case .smart: "Coral picks the shape and starts. One line tells you: Edit, Undo, Stop."
        case .handsOff: "Smart, plus review notes go to agents and failed checks retry without asking."
        }
    }
}

/// What a new mission starts with, from Settings › Missions. A mission keeps these for its life: a change in Settings
/// reaches only missions proposed after it (the person's call, 2026-12-14).
struct MissionLimits: Equatable, Sendable {
    var mode: MissionMode
    /// Percent of the person's week the mission may use before Coral pauses it (MS3.7 holds it).
    var spendLimit: Int
    /// How many of its steps may work at a time, at most.
    var maxAgents: Int

    /// The spend choices Settings offers, in percent of the week.
    static let spendChoices = [5, 10, 20, 30, 50]
    static let defaultSpend = 20
    /// Agents at once: one up to the tree's working limit (`AgentTrees.workingLimit`).
    static let agentChoices = Array(1...AgentTrees.workingLimit)

    static let standard = MissionLimits(mode: .smart, spendLimit: defaultSpend, maxAgents: MissionTools.defaultMaxAgents)

    /// A stored or typed spend: one Settings offers, else the nearest (the lower on a tie).
    static func spend(_ percent: Int) -> Int {
        spendChoices.min { abs($0 - percent) < abs($1 - percent) } ?? defaultSpend
    }

    /// A stored or typed agents-at-once, held to the choices.
    static func agents(_ count: Int) -> Int { min(max(count, 1), AgentTrees.workingLimit) }

    /// The person's current choice.
    @MainActor static var current: MissionLimits {
        let settings = TerminalSettings.shared
        var spend = settings.missionSpend
        #if DEBUG
        // `-MissionSpendLimit 1`: a smaller limit than Settings offers, so a live test of the budget pause (MS3.7)
        // spends little of the person's week. Debug only.
        if let percent = LaunchArgument.integer("MissionSpendLimit"), (1...100).contains(percent) { spend = percent }
        #endif
        return MissionLimits(mode: settings.missionMode, spendLimit: spend, maxAgents: settings.missionAgents)
    }
}
#endif
