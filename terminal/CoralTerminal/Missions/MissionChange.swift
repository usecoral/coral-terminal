#if MISSIONS
import Foundation
import GRDB
import TerminalKit

// Change it in words (missions-plan.md MS3.4, Figma M1.3 `1911:1849`): the person asks the lead for a change, the lead
// proposes a new version, and Coral applies it through Edit's path (only changed steps restart). The card keeps the
// version before (the store's `mission_version`), marks what changed (was Opus, New, waits changed), and offers Show
// version N and Undo changes. Pure: the versions, the marks and the card's words are made here and tested.

enum MissionChange {
    /// Who made the newest version.
    enum By: String, Codable, Equatable, Sendable {
        /// The lead, from the person's words in Chat.
        case lead
        /// The person, with Edit.
        case person
        /// The person's Undo changes: the version before, back.
        case undo
        /// The person's Undo split (MS3.8): one step with the whole plan.
        case undoSplit = "undo_split"
    }

    /// One step of a version, by the lead's key: only what the plan says, never its state or its agent's work.
    struct Step: Codable, Equatable, Sendable {
        var key: String
        var title: String
        var scope: [String]
        var agent: String?
        var model: String?
        /// The key of the step it waits for.
        var waitsFor: String?
    }

    /// The version before the newest, as the store keeps it, and what its change did.
    struct Previous: Codable, Equatable, Sendable {
        /// Its number: the newest is `number + 1`.
        var number: Int
        var steps: [Step]
        /// Who made the newest version from it.
        var by: By
        /// The keys whose agents the change restarted.
        var restarted: [String]
        /// The keys whose agents worked on through it.
        var kept: [String]
    }

    // MARK: Versions

    /// A mission's steps as a version, in order.
    static func steps(_ all: [MissionStep], mission: String) -> [Step] {
        let mine = all.filter { $0.record.missionID == mission }.sorted { $0.record.position < $1.record.position }
        let keys = Dictionary(uniqueKeysWithValues: mine.map { ($0.id, MissionTools.key(of: $0, mission: mission)) })
        return mine.map {
            Step(key: keys[$0.id]!, title: $0.record.title, scope: $0.record.scope.map(MissionShaper.normalized),
                 agent: $0.record.agent, model: $0.record.model, waitsFor: $0.waitsFor.flatMap { keys[$0] })
        }
    }

    /// A lead's proposal as a version.
    static func steps(_ proposal: [FaceMissionStep]) -> [Step] {
        proposal.map {
            Step(key: $0.key, title: $0.title.trimmingCharacters(in: .whitespaces), scope: $0.scope.map(MissionShaper.normalized),
                 agent: $0.agent, model: $0.model, waitsFor: $0.waitsFor)
        }
    }

    /// Edit's draft for a version (the lead's new one, or the one Undo brings back): a step whose key the mission has
    /// keeps its id, any other is new. Apply then changes only what differs, as the person's Edit does.
    static func draft(_ version: [Step], mission: Mission, steps all: [MissionStep]) -> MissionEdit.Draft {
        let have = Set(all.filter { $0.record.missionID == mission.id }.map(\.id))
        func id(_ key: String) -> String { MissionTools.stepID(mission: mission.id, key: key) }
        return MissionEdit.Draft(missionID: mission.id, planVersion: mission.record.planVersion, steps: version.map {
            MissionEdit.StepDraft(id: id($0.key), key: $0.key, isNew: !have.contains(id($0.key)), title: $0.title,
                                  folders: $0.scope.map { $0 == "." ? "." : $0 + "/" }.joined(separator: ", "),
                                  agent: $0.agent ?? "default", model: $0.model, waitsFor: $0.waitsFor.map(id))
        })
    }

    // MARK: Marks

    /// What changed in one step since the version before.
    enum Mark: Equatable, Sendable {
        case new
        /// Another agent or model: the old one's word ("Opus", "Codex").
        case agent(was: String)
        case title(was: String)
        /// Other folders: the old ones, as the card writes them.
        case folders(was: String)
        /// It waits for another step, or none: the old one's number in the new version (nil: it waited for none, or
        /// for a step that's gone).
        case waits(was: Int?, gone: Bool)

        /// The tag on the row.
        var tag: String {
            switch self {
            case .new: "New"
            case .agent(let was): "was \(was)"
            case .title: "renamed"
            case .folders(let was): "was \(was)"
            case .waits: "waits changed"
            }
        }

        /// What VoiceOver says for it.
        var spoken: String {
            switch self {
            case .new: "new step"
            case .agent(let was): "was \(was)"
            case .title(let was): "renamed from \(was)"
            case .folders(let was): "folders were \(was)"
            case .waits(let was, let gone):
                if let was { "used to wait for step \(was)" } else if gone { "waited for a removed step" } else { "didn't wait before" }
            }
        }
    }

    struct Diff: Equatable, Sendable {
        /// By key, only the steps that changed, each mark in the card's order.
        var marks: [String: [Mark]] = [:]
        /// The old version's steps the new one dropped.
        var removed: [Step] = []
        /// Steps changed, added or removed: the header's count. Order alone counts for nothing.
        var count: Int { marks.count + removed.count }
    }

    /// The marks from `old` to `new`, matched by key.
    static func diff(old: [Step], new: [Step]) -> Diff {
        let was = Dictionary(old.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let number = Dictionary(new.enumerated().map { ($0.element.key, $0.offset + 1) }, uniquingKeysWith: { a, _ in a })
        let keys = Set(new.map(\.key))
        var out = Diff()
        for step in new {
            guard let before = was[step.key] else { out.marks[step.key] = [.new]; continue }
            var marks: [Mark] = []
            if (before.agent ?? "default") != (step.agent ?? "default") {
                marks.append(.agent(was: agentWord(before.agent)))
            } else if before.model != step.model {
                marks.append(.agent(was: modelWord(before.model, agent: before.agent)))
            }
            if before.title != step.title { marks.append(.title(was: before.title)) }
            if before.scope != step.scope { marks.append(.folders(was: MissionLiveContent.folders(before.scope))) }
            if before.waitsFor != step.waitsFor {
                let gone = before.waitsFor.map { !keys.contains($0) } ?? false
                marks.append(.waits(was: before.waitsFor.flatMap { number[$0] }, gone: gone))
            }
            if !marks.isEmpty { out.marks[step.key] = marks }
        }
        out.removed = old.filter { !keys.contains($0.key) }
        return out
    }

    /// A model's short word: Claude's family ("Opus"), any other model as given; no model is the agent's default.
    static func modelWord(_ model: String?, agent: String? = nil) -> String {
        guard let model, !model.isEmpty else { return "default" }
        let lower = model.lowercased()
        for family in ["opus", "sonnet", "haiku", "fable"] where lower.contains(family) { return family.capitalized }
        if lower.hasPrefix("gpt-") { return "GPT-" + model.dropFirst(4) }
        return model
    }

    /// An agent's name ("Codex"), or its word when Coral doesn't know it.
    static func agentWord(_ agent: String?) -> String {
        guard let agent, agent != "default" else { return "your default agent" }
        return AgentTrees.kind(agent, defaultKind: nil)?.displayName ?? agent
    }

    // MARK: The card's words

    /// "Applied · 3 changes", "Undone · 2 changes".
    static func applied(_ by: By, count: Int) -> String {
        let changes = count == 1 ? "1 change" : "\(count) changes"
        if by == .undoSplit { return "Split undone" }
        return (by == .undo ? "Undone" : "Applied") + " · " + changes
    }

    /// The line after the buttons: "Checkout page restarted on Sonnet; Webhooks kept going". Nil when nothing ran.
    static func outcome(_ previous: Previous, now: [Step]) -> String? {
        let byKey = Dictionary(now.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let restarted = previous.restarted.compactMap { key in byKey[key].map { step -> String in
            let was = previous.steps.first { $0.key == key }
            let other = was.map { ($0.agent ?? "default") != (step.agent ?? "default") || $0.model != step.model } ?? false
            guard other else { return "\(short(step.title)) restarted" }
            let on = (was?.agent ?? "default") != (step.agent ?? "default") ? agentWord(step.agent) : modelWord(step.model)
            return "\(short(step.title)) restarted on \(on)"
        } }
        let kept = previous.kept.compactMap { byKey[$0].map { short($0.title) } }
        var parts = restarted
        if !kept.isEmpty { parts.append("\(MissionLiveContent.list(kept)) kept going") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "; ")
    }

    private static func short(_ title: String) -> String { AgentSendText.name(title, limit: 40) }

    // MARK: What the lead and the agents hear

    /// The lead's answer when its new version applied: what Coral did, so it starts only what is new.
    static func leadApplied(diff: Diff, version: Int, restarted: [String], kept: [String], start: [String]) -> [String] {
        var lines = ["applied v\(version): \(diff.count) change\(diff.count == 1 ? "" : "s")"]
        if !restarted.isEmpty { lines.append("Coral restarted \(restarted.joined(separator: ", ")) with the new plan; don't start them again") }
        if !kept.isEmpty { lines.append("\(kept.joined(separator: ", ")) kept working, untouched") }
        if !start.isEmpty { lines.append("start when they may: \(start.joined(separator: ", "))") }
        return lines
    }

    /// The lead's answer when its new version waits for the person (a changed step has work).
    static func leadWaits(version: Int, keys: [String]) -> [String] {
        ["v\(version) waits for the person: \(keys.joined(separator: ", ")) \(keys.count == 1 ? "has" : "have") work, and the "
            + "person picks keep it or start clean. Coral applies it then and tells you; start nothing meanwhile."]
    }

    /// The note a restarted agent gets before its new brief when the lead changed its step, or Undo did.
    static func restartNote(by: By, old: MissionStep, new: MissionEdit.StepDraft, keptWork: Bool) -> String {
        let person = MissionEdit.restartNote(old: old, new: new, keptWork: keptWork)
        switch by {
        case .person: return person
        case .lead: return person.replacingOccurrences(of: "The person changed this step in Coral",
                                                       with: "The lead changed this step, at the person's ask")
        case .undo: return person.replacingOccurrences(of: "The person changed this step in Coral",
                                                       with: "The person undid the last change to this step in Coral")
        case .undoSplit: return MissionUndoSplit.restartNote(others: 1)
        }
    }
}
extension TerminalDatabase {
    /// Keeps `previous` as the mission's version before its newest, in the caller's transaction (one row a mission).
    static func writePrevious(_ db: Database, mission: String, _ previous: MissionChange.Previous, at time: Date) throws {
        func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
        try db.execute(sql: """
            INSERT INTO mission_version (mission_id, number, steps, by, restarted, kept, created) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(mission_id) DO UPDATE SET number = excluded.number, steps = excluded.steps, by = excluded.by,
                restarted = excluded.restarted, kept = excluded.kept, created = excluded.created
            """, arguments: [mission, previous.number, try json(previous.steps), previous.by.rawValue,
                             try json(previous.restarted), try json(previous.kept), time.timeIntervalSince1970])
    }

    /// The version before the newest, by mission, for the missions given. A row Coral can't read is left out.
    func previousVersions(_ missions: [String]) throws -> [String: MissionChange.Previous] {
        guard !missions.isEmpty else { return [:] }
        return try writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT mission_id, number, steps, by, restarted, kept FROM mission_version
                WHERE mission_id IN (\(missions.map { _ in "?" }.joined(separator: ",")))
                """, arguments: StatementArguments(missions))
            var out: [String: MissionChange.Previous] = [:]
            let decoder = JSONDecoder()
            for row in rows {
                guard let by = MissionChange.By(rawValue: row["by"]),
                      let steps = try? decoder.decode([MissionChange.Step].self, from: Data((row["steps"] as String).utf8)),
                      let restarted = try? decoder.decode([String].self, from: Data((row["restarted"] as String).utf8)),
                      let kept = try? decoder.decode([String].self, from: Data((row["kept"] as String).utf8)) else { continue }
                out[row["mission_id"]] = MissionChange.Previous(number: row["number"], steps: steps, by: by,
                                                                restarted: restarted, kept: kept)
            }
            return out
        }
    }

    /// A mission's steps with their waits-for links, read in the caller's transaction.
    static func stepsWithLinks(_ db: Database, mission: String) throws -> [MissionStep] {
        var rows = try MissionStepRecord.filter(Column("mission_id") == mission).fetchAll(db)
        let links = try Row.fetchAll(db, sql: """
            SELECT step_id, waits_for FROM mission_link WHERE step_id IN (SELECT id FROM mission_step WHERE mission_id = ?)
            """, arguments: [mission])
        let waits = Dictionary(links.map { ($0["step_id"] as String, $0["waits_for"] as String) }, uniquingKeysWith: { a, _ in a })
        for i in rows.indices { rows[i].waitsFor = waits[rows[i].id] }
        return try rows.map { try MissionStep($0) }
    }
}
#endif
