#if MISSIONS
import CoralKit
import CoralUsage
import Foundation

// MS3.7 (Figma M5): how much of each vendor's week a mission has used, against its limit (Settings › Missions, the
// same share of each vendor's week, the person's call 2026-12-14). Coral reads plan usage per vendor, not per agent,
// so a mission's spend is the week used since its first start: other use of that vendor meanwhile counts too, and
// the card says so. A week that resets mid-mission carries its count over. Pure: the store keeps one `Meter` per
// mission and vendor, and this moves it on with each read.
/// The budget card's three answers (Figma M5).
enum MissionBudgetPick: Equatable, Sendable { case add, finish, stop }

enum MissionSpend {
    /// The vendors Coral can meter: the ones with a plan week it reads.
    static let metered: [CoralKit.AgentKind] = [.claudeCode, .codex]

    /// One vendor's count for one mission.
    struct Meter: Equatable, Sendable, Codable {
        var vendor: String
        /// The week's percent used when counting started, or since the last reset.
        var baseline: Int
        /// The percent used at the last read.
        var last: Int
        /// Spent in weeks that have since reset.
        var carried: Int
        /// When the week being counted resets, as last read.
        var resetsAt: Date?

        /// Percent of the week this mission has used.
        var spent: Int { carried + max(0, last - baseline) }

        /// The first read: counting starts here.
        init(vendor: String, used: Int, resetsAt: Date?) {
            self.vendor = vendor
            baseline = used
            last = used
            carried = 0
            self.resetsAt = resetsAt
        }

        /// A new read. The week reset when its reset time passed or moved on, or when it reads less than half of the
        /// last read: what was counted so far is carried and the new week counts from zero. A smaller dip (a recompute,
        /// rounding) is no reset: the meter keeps its highest read, so it never counts a dip twice (the MS3 review).
        func reading(used: Int, resetsAt newReset: Date?, at now: Date) -> Meter {
            var next = self
            let passed = resetsAt.map { $0 <= now } ?? false
            let moved = resetsAt != nil && newReset != nil && newReset! > resetsAt!.addingTimeInterval(3600)
            if passed || moved || used < last / 2 {
                next.carried = spent
                next.baseline = 0
                next.last = used
            } else {
                next.last = max(used, last)
            }
            next.resetsAt = newReset
            return next
        }
    }

    /// The general week of a vendor's plan, as percent used, and when it resets. A model's own week ("Fable") isn't
    /// the plan's week: it is left out.
    static func week(_ tool: ToolUsage, now: Date) -> (used: Int, resetsAt: Date?)? {
        let weeks = tool.limits.filter(\.isWeekly)
        let general = weeks.first { $0.id == "claude.weekly" } ?? weeks.first { !$0.id.hasPrefix("claude.weekly.") }
        guard let limit = general?.current(at: now) else { return nil }
        return (100 - limit.percentLeft, limit.resetsAt)
    }

    /// The meters after a read: a vendor seen for the first time starts at what it reads now.
    static func read(_ meters: [Meter], tools: [ToolUsage], now: Date) -> [Meter] {
        var out = meters
        for tool in tools where metered.contains(tool.kind) {
            guard let week = week(tool, now: now) else { continue }
            let vendor = tool.kind.rawValue
            if let i = out.firstIndex(where: { $0.vendor == vendor }) {
                out[i] = out[i].reading(used: week.used, resetsAt: week.resetsAt, at: now)
            } else {
                out.append(Meter(vendor: vendor, used: week.used, resetsAt: week.resetsAt))
            }
        }
        return out
    }

    /// The vendors at or past the limit, in `metered` order.
    static func over(_ meters: [Meter], limit: Int) -> [String] {
        metered.map(\.rawValue).filter { vendor in meters.first { $0.vendor == vendor }.map { $0.spent >= limit } ?? false }
    }

    /// A step's vendor, as the meters name it ("claudeCode"); "default" is the lead's kind. Nil for a vendor Coral
    /// can't meter.
    static func vendor(of step: MissionStep, lead: String?) -> String? {
        let kind = AgentTrees.kind(step.record.agent ?? "default", defaultKind: lead.flatMap(AgentKind.init(rawValue:)))
        guard let kind, metered.map(\.rawValue).contains(kind.rawValue) else { return nil }
        return kind.rawValue
    }

    /// Steps not finished: what still needs a vendor's week.
    static let unfinished: Set<StepState> = [.queued, .running, .needsYou, .failed]

    /// The vendors that pause the mission: at or past the limit, with a step still to do on them. The lead's own use
    /// counts in its vendor's meter, but alone it never pauses: after "Finish with Codex" the Claude lead keeps leading.
    static func pausing(_ meters: [Meter], limit: Int, mission: Mission, steps: [MissionStep]) -> [String] {
        let needed = Set(steps.filter { $0.record.missionID == mission.id && unfinished.contains($0.state) }
            .compactMap { vendor(of: $0, lead: mission.record.leadAgent) })
        return over(meters, limit: limit).filter(needed.contains)
    }

    /// "Claude", "Codex": the Usage button's names.
    static func shortName(_ vendor: String) -> String {
        CoralKit.AgentKind(rawValue: vendor).map(UsagePick.shortName) ?? vendor
    }

    /// The plan's word for a vendor ("claude", "codex").
    static func word(_ vendor: String) -> String { vendor == AgentKind.claudeCode.rawValue ? "claude" : vendor }

    /// "Finish with Codex": Edit's draft with every unfinished step on a paused vendor moved to `to` (its model left to
    /// the new agent), and keep-its-work answers for them, so each restarts in its own worktree with what it did.
    static func finishDraft(mission: Mission, steps: [MissionStep], pausing: [String],
                            to vendor: String) -> (draft: MissionEdit.Draft, answers: [String: MissionEdit.Keep]) {
        var draft = MissionEdit.draft(mission: mission, steps: steps)
        var answers: [String: MissionEdit.Keep] = [:]
        let byID = Dictionary(uniqueKeysWithValues: steps.map { ($0.id, $0) })
        for i in draft.steps.indices {
            guard let step = byID[draft.steps[i].id], unfinished.contains(step.state),
                  let from = Self.vendor(of: step, lead: mission.record.leadAgent), pausing.contains(from) else { continue }
            draft.steps[i].agent = word(vendor)
            draft.steps[i].model = nil
            answers[step.id] = .work
        }
        return (draft, answers)
    }

    /// What the lead hears when its mission pauses at the limit.
    static func pausedNote(vendors: [String], limit: Int) -> String {
        let names = MissionLiveContent.list(vendors.map { (AgentKind(rawValue: $0)?.displayName ?? $0) })
        return "Coral paused the mission: it used \(limit)% of the person's \(names) week, its limit. Agents at work "
            + "finish their turn; start nothing and send them nothing. The person picks: add to the limit, finish "
            + "with the other vendor, or stop."
    }

    /// Why a step can't start now (MS3.7), or nil.
    static func startRefusal(_ meters: [Meter], limit: Int?, mission: Mission, step: MissionStep) -> String? {
        guard let limit, let vendor = vendor(of: step, lead: mission.record.leadAgent),
              over(meters, limit: limit).contains(vendor) else { return nil }
        return "This mission used its limit of the person's \(AgentKind(rawValue: vendor)?.displayName ?? vendor) week: "
            + "\(limit)%. Coral pauses it for the person"
    }

    /// A vendor under the limit for "Finish with …": the first metered vendor not in `over` that has a meter.
    static func room(_ meters: [Meter], limit: Int) -> String? {
        let full = Set(over(meters, limit: limit))
        return metered.map(\.rawValue).first { vendor in !full.contains(vendor) && meters.contains { $0.vendor == vendor } }
    }
}
#endif
