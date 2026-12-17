#if MISSIONS
import Foundation

// The live card in the lead's Chat (missions-plan.md MS3.1, Figma M1 `1908:1300`): what Coral did with the lead's plan
// and why, in one card. Pure: built from the store's mission and steps, so every word is tested; the view only draws.

struct MissionLiveContent: Equatable, Sendable, Identifiable {
    var id: String
    var state: MissionState
    /// When the mission was made: the card sits after the chat entry from then.
    var created: Date
    /// "Started 2 agents".
    var header: String
    /// "Split by folder: web/ and api/".
    var shape: String
    /// Why, in one line.
    var reason: String
    var rows: [Row]
    /// "2 at once (max 3)", the limit when there is one.
    var facts: [String]
    /// What VoiceOver says for the card as a whole.
    var spoken: String
    /// The plan's version (M1.3).
    var version: Int = 1
    /// The newest change, while the store keeps the version before it (M1.3): nil on a first version.
    var change: Changed?
    /// The version before, as rows, for Show version N.
    var previousRows: [Row] = []
    /// Ask first before the person's Start (MS3.6, M1.5): Start leads the buttons and nothing runs.
    var waitsForStart = false
    /// Paused at its limit (MS3.7, M5): the card asks Add 5%, Finish with the vendor with room, or Stop here.
    var budget: Budget?

    struct Budget: Equatable, Sendable {
        /// "Claude 20% of 20% · Codex 3% of 20%".
        var spent: String
        /// "Finish with Codex": the vendor with room, when there is one.
        var finishWith: String?
    }

    struct Changed: Equatable, Sendable {
        var by: MissionChange.By
        /// "Applied · 3 changes".
        var applied: String
        /// The version before's number, for "Show version 1".
        var previous: Int
        /// "Checkout page restarted on Sonnet; Webhooks kept going".
        var outcome: String?
        /// The steps the new version dropped, by title.
        var removed: [String]
    }

    struct Row: Equatable, Sendable, Identifiable {
        var id: String
        var number: Int
        var title: String
        /// The step's folders ("web/"), drawn in mono; or Coral's note ("you press Land").
        var note: String
        var noteIsFolder: Bool
        var status: Status?
        /// The agent and model chip: `agent` is the kind word the lead gave ("codex"), `model` its model.
        var agent: String?
        var model: String?
        /// "waits for 1, 2", shown instead of the chip while the step waits.
        var waits: String?
        /// What changed since the version before (M1.3): was Opus, New, waits changed.
        var marks: [MissionChange.Mark] = []
        /// A step Undo split stopped (M1.6): folded and dimmed, its branch kept.
        var stopped = false
    }

    enum Status: String, Equatable, Sendable {
        case working, needsYou, inReview, done, failed
        /// A paused mission's agent at work: its turn ends, then it waits (MS3.7).
        case finishing

        var words: String {
            switch self {
            case .working: "working"
            case .needsYou: "needs you"
            case .inReview: "in review"
            case .done: "done"
            case .failed: "failed"
            case .finishing: "finishing its turn"
            }
        }

        init?(_ state: StepState) {
            switch state {
            case .queued: return nil
            case .running: self = .working
            case .needsYou: self = .needsYou
            case .review: self = .inReview
            case .done: self = .done
            case .failed: self = .failed
            }
        }
    }

    /// Start on the card (M1.5).
    var canStart: Bool { waitsForStart }
    /// Stop on the card: the mission can still move to Stopped.
    var canStop: Bool { state.canMove(to: .stopped) }
    /// Edit on the card (MS3.3): only while the mission runs and its agents may restart.
    var canEdit: Bool { MissionEdit.editable.contains(state) }
    /// Resume on the card: an Interrupted mission goes back to where it was.
    var canResume: Bool { state == .interrupted }
    /// Undo split ⌥⌘Z (MS3.8): a split that runs and isn't waiting for Start.
    var canUndoSplit = false
    /// The spend limit's fact, which the card shows as `needsUsage` while Coral may not read usage (the person's pick,
    /// 2026-12-17: without usage reads the limit can't hold, so the card says so).
    var limitFact: String?
    static let needsUsage = "Spend limit needs usage access"

    init(mission: Mission, steps all: [MissionStep], previous: MissionChange.Previous? = nil,
         meters: [MissionSpend.Meter] = [], timeZone: TimeZone = .current) {
        let steps = all.filter { $0.record.missionID == mission.id }.sorted { $0.record.position < $1.record.position }
        id = mission.id
        state = mission.state
        created = mission.record.created
        let number = Dictionary(uniqueKeysWithValues: steps.enumerated().map { ($0.element.id, $0.offset + 1) })
        let started = steps.filter { $0.record.tabID != nil }.count
        header = Self.header(mission.state, started: started, steps: steps.count)
        waitsForStart = mission.waitsForStart
        if waitsForStart { header = Self.readyWords(steps: steps.count, atOnce: mission.atOnce) }
        let folders = steps.map { Self.folders($0.record.scope) }
        if let words = mission.record.shapeReason {
            shape = "One agent at a time"
            reason = Self.sentence(words)
        } else if steps.count > 1 {
            // Every step's folders in one list: "api/, db/ and web/", never "api/ and db/ and web/" (live test).
            let all = Self.folders(steps.flatMap(\.record.scope))
            shape = "Split by folder: \(all)"
            reason = steps.count == 2
                ? "\(all) share no files, so two writers can't collide."
                : "No two steps share a folder, so no two writers collide."
        } else {
            shape = "One agent"
            reason = steps.isEmpty ? "No steps yet." : "One step: nothing to split."
        }
        var rows = steps.enumerated().map { i, step in
            var status = Status(step.state)
            if mission.state == .paused, status == .working { status = .finishing }
            let waits = step.waitsFor.flatMap { number[$0] }
            let showWaits = status == nil && waits != nil
            return Row(id: step.id, number: i + 1, title: step.record.title, note: folders[i], noteIsFolder: true,
                       status: status, agent: showWaits ? nil : step.record.agent, model: showWaits ? nil : step.record.model,
                       waits: showWaits ? "waits for \(waits!)" : nil)
        }
        // Land is the person's, always last: it waits for every step nothing else waits for.
        let waitedOn = Set(steps.compactMap(\.waitsFor))
        let ends = steps.filter { !waitedOn.contains($0.id) }.compactMap { number[$0.id] }
        rows.append(Row(id: "\(mission.id)-land", number: steps.count + 1, title: "Land", note: "you press Land",
                        noteIsFolder: false, waits: ends.isEmpty ? nil : "waits for \(ends.map(String.init).joined(separator: ", "))"))
        // M1.3: the marks of the newest change, while the version before is kept and is the one just before.
        version = mission.record.planVersion
        if let previous, previous.number == mission.record.planVersion - 1 {
            let now = MissionChange.steps(steps, mission: mission.id)
            let diff = MissionChange.diff(old: previous.steps, new: now)
            for (i, step) in now.enumerated() { rows[i].marks = diff.marks[step.key] ?? [] }
            change = Changed(by: previous.by, applied: MissionChange.applied(previous.by, count: diff.count),
                             previous: previous.number, outcome: MissionChange.outcome(previous, now: now),
                             removed: diff.removed.map(\.title))
            let old = Dictionary(previous.steps.enumerated().map { ($0.element.key, $0.offset + 1) }, uniquingKeysWith: { a, _ in a })
            previousRows = previous.steps.enumerated().map { i, step in
                let waits = step.waitsFor.flatMap { old[$0] }
                return Row(id: "\(mission.id)-v\(previous.number)-\(step.key)", number: i + 1, title: step.title,
                           note: Self.folders(step.scope), noteIsFolder: true, agent: waits == nil ? step.agent ?? "default" : nil,
                           model: waits == nil ? step.model : nil, waits: waits.map { "waits for \($0)" })
            }
        }
        // M1.6: right after Undo split, one agent now; the stopped steps fold under it.
        if let change, change.by == .undoSplit, let keeper = steps.first {
            header = "Undid the split"
            shape = "One agent now"
            let who = AgentTrees.kind(keeper.record.agent ?? "", defaultKind: nil)?.displayName ?? "Step 1"
            reason = MissionUndoSplit.cardLine(keeper: who, others: change.removed)
            self.change?.outcome = "Coral will remember this"
            let old = Dictionary(previous?.steps.enumerated().map { ($0.element.title, ($0.offset + 1, $0.element.scope)) } ?? [],
                                 uniquingKeysWith: { a, _ in a })
            let stopped = change.removed.enumerated().map { i, title in
                Row(id: "\(mission.id)-stopped-\(i)", number: old[title]?.0 ?? steps.count + i + 1, title: title,
                    note: Self.folders(old[title]?.1 ?? []), noteIsFolder: true, stopped: true)
            }
            for i in rows.indices { rows[i].marks = [] }  // the line above says what changed
            rows.insert(contentsOf: stopped, at: max(0, rows.count - 1))
            rows[rows.count - 1].number = (stopped.map(\.number) + [steps.count]).max()! + 1
        }
        canUndoSplit = MissionUndoSplit.can(mission, steps: steps)
        self.rows = rows
        var facts: [String] = []
        if mission.record.shapeReason == nil, steps.count > 1 {
            facts.append("\(mission.atOnce) at once (max \(mission.record.maxAgents))")
        }
        if let limit = mission.record.spendLimit {
            limitFact = "Within your limit: \(limit)% per mission"
            facts.append(limitFact!)
        }
        // MS3.7 (M5): paused at the limit, the card says what was spent and what counted, and asks.
        if mission.state == .paused, let limit = mission.record.spendLimit,
           case let pausing = MissionSpend.pausing(meters, limit: limit, mission: mission, steps: steps), !pausing.isEmpty {
            let names = Self.list(pausing.map(MissionSpend.shortName))
            header = "Budget"
            shape = "Paused at \(limit)% of your \(names) week"
            let spent = MissionSpend.metered.compactMap { kind in meters.first { $0.vendor == kind.rawValue } }
                .map { "\(MissionSpend.shortName($0.vendor)) \($0.spent)% of \(limit)%" }.joined(separator: " · ")
            budget = Budget(spent: spent, finishWith: MissionSpend.room(meters, limit: limit).map(MissionSpend.shortName))
            reason = spent
            facts = ["Nothing is lost"]
            let first = meters.first { $0.vendor == pausing[0] }
            if let reset = first?.resetsAt {
                facts.append("Resets " + MissionUsage.time(reset, now: mission.record.updated, timeZone: timeZone))
            }
            if let since = steps.compactMap(\.record.started).min() {
                facts.append("Counts all \(names) use since " + MissionUsage.time(since, now: since, timeZone: timeZone))
            }
        }
        self.facts = facts
        let spokenRows = steps.enumerated().map { i, step in
            let who = AgentTrees.kind(step.record.agent ?? "", defaultKind: nil)?.displayName
            return ([step.record.title, who, Status(step.state)?.words ?? (step.waitsFor != nil ? rows[i].waits : "waiting")]
                .compactMap { $0 }).joined(separator: ", ")
        }
        let marked = spokenRows.enumerated().map { i, line in
            rows[i].marks.isEmpty ? line : line + ", " + rows[i].marks.map(\.spoken).joined(separator: ", ")
        }
        let versionNumber = mission.record.planVersion
        let changed = change.map { ["Version \(versionNumber), \($0.applied.replacingOccurrences(of: " · ", with: ", ").lowercased())"] } ?? []
        spoken = ([header + ", " + shape.lowercasedFirst] + changed + marked).joined(separator: ". ") + "."
    }

    static func header(_ state: MissionState, started: Int, steps: Int) -> String {
        switch state {
        case .shaping: started == 0 ? "Planned \(steps) step\(steps == 1 ? "" : "s")" : startedWords(started)
        case .running: startedWords(started)
        case .paused: "Paused"
        case .reviewing: "In review"
        case .ready: "Ready to land"
        case .landing: "Landing"
        case .landed: "Landed"
        case .stopped: "Stopped"
        case .interrupted: "Interrupted: Coral closed while it ran"
        }
    }

    /// M1.5: "Plan ready · 3 steps, 2 at once. Nothing runs until you start it."
    static func readyWords(steps: Int, atOnce: Int) -> String {
        let pace = atOnce <= 1 ? "one at a time" : "\(atOnce) at once"
        return "Plan ready · \(steps) step\(steps == 1 ? "" : "s"), \(pace). Nothing runs until you start it."
    }

    private static func startedWords(_ n: Int) -> String { "Started \(n) agent\(n == 1 ? "" : "s")" }

    /// A step's folders as the card writes them: "web/", "api/webhooks/ and db/".
    static func folders(_ scope: [String]) -> String {
        list(scope.map { MissionShaper.normalized($0) }.map { $0 == "." ? "the whole project" : $0 + "/" })
    }

    /// "a", "a and b", "a, b and c".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    /// The shaper's words ("api and web both change api: one agent") as the card's line under "One agent at a time".
    static func sentence(_ words: String) -> String {
        var s = words
        if let cut = s.range(of: ": one agent", options: [.backwards, .anchored]) { s.removeSubrange(cut) }
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }

    // MARK: Where it sits

    enum Place: Hashable { case after(String), top, end }

    /// After the newest chat entry from no later than the mission's start, so the card stays with the turn that
    /// proposed it. Entries all after it: the top (only once nothing older is left to load). No times: the end.
    static func place(created: Date, entries: [(id: String, at: Date?)], hasOlder: Bool) -> Place? {
        let timed = entries.filter { $0.at != nil }
        guard !timed.isEmpty else { return .end }
        if let last = timed.last(where: { $0.at! <= created }) { return .after(last.id) }
        return hasOlder ? nil : .top
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
#endif
