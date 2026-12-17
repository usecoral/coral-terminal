#if MISSIONS
import Foundation
import GRDB

// Taste (missions-plan.md MS3.8; the person's decisions of 2026-12-17): each Undo split and each Edit is kept, on this
// Mac only, as something the person showed Coral. Two Undo splits of the same kind (the same project and the same set
// of folders) and the shaper stops making that split: the plan runs one agent at a time and the card says why. An Edit
// that merges steps counts like an Undo split for the folders it merged. An Edit that changes a step's agent or model
// is kept for orchestra's routing taste, not acted on yet. Settings › Missions lists each rule that holds, with Forget.
// Pure here; the store is below.

enum MissionTaste {
    enum Kind: String, Codable, Equatable, Sendable {
        /// The person pressed Undo split on a running split.
        case undoSplit = "undo_split"
        /// The person's Edit put two or more steps' folders into one step.
        case editMerge = "edit_merge"
        /// The person's Edit changed a step's agent or model (kept for later, not read by the shaper).
        case editAgent = "edit_agent"

        /// Kinds that count toward a split the shaper stops.
        var holdsSplits: Bool { self != .editAgent }
    }

    /// One thing the person showed Coral.
    struct Note: Equatable, Sendable {
        var kind: Kind
        var project: String
        /// The folders it is about, normalized, sorted, no repeats.
        var folders: [String]
        /// For `editAgent`: what it was and what it became ("claude opus → codex").
        var detail: String? = nil
    }

    /// A split the shaper no longer makes in this project.
    struct Rule: Equatable, Sendable, Identifiable {
        var project: String
        var folders: [String]
        /// How many Undo splits and merging Edits it came from.
        var times: Int

        var id: String { project + "\n" + folders.joined(separator: "\n") }
        /// "api/ + web/", as the card and Settings say it.
        var words: String { MissionTaste.words(folders) }
    }

    /// Two of the same kind and the split stops (the plan's done-when).
    static let holdsAfter = 2

    /// The "same kind": the steps' folders, normalized, sorted, each once. The whole project ("." in any step) stays ".".
    static func folders(_ scopes: [[String]]) -> [String] {
        let all = Set(scopes.flatMap { $0.map(MissionShaper.normalized) })
        return all.contains(".") ? ["."] : all.sorted()
    }

    static func words(_ folders: [String]) -> String {
        folders.map { $0 == "." ? "the whole project" : $0 + "/" }.joined(separator: " + ")
    }

    /// The rules that hold from what was kept: per project and folder set, `holdsAfter` or more notes that hold splits.
    static func rules(_ notes: [Note]) -> [Rule] {
        var counts: [String: Rule] = [:]
        for note in notes where note.kind.holdsSplits {
            var rule = Rule(project: note.project, folders: note.folders, times: 0)
            rule = counts[rule.id] ?? rule
            rule.times += 1
            counts[rule.id] = rule
        }
        return counts.values.filter { $0.times >= holdsAfter }
            .sorted { ($0.project, $0.words) < ($1.project, $1.words) }
    }

    // MARK: From an Edit

    /// What an Edit shows: each step that took in a removed step's folders is a merge of those folders; each kept step
    /// whose agent or model changed is an agent note.
    static func notes(fromEdit draft: MissionEdit.Draft, original all: [MissionStep], project: String) -> [Note] {
        let original = all.filter { $0.record.missionID == draft.missionID }
        let kept = Set(draft.steps.map(\.id))
        let removed = original.filter { !kept.contains($0.id) }
        var out: [Note] = []
        for step in draft.steps where !step.isNew {
            guard let old = original.first(where: { $0.id == step.id }) else { continue }
            let scope = MissionEdit.scope(step.folders)
            // A removed step all of whose folders this step now covers: its work moved here.
            let absorbed = removed.filter { gone in
                !gone.record.scope.isEmpty && gone.record.scope.map(MissionShaper.normalized).allSatisfy { folder in
                    scope.contains { MissionShaper.covers($0, folder) }
                }
            }
            if !absorbed.isEmpty {
                out.append(Note(kind: .editMerge, project: project,
                                folders: folders([old.record.scope] + absorbed.map(\.record.scope))))
            }
            let was = (old.record.agent ?? "default", old.record.model)
            if was.0 != step.agent || was.1 != step.model {
                let from = [was.0, was.1].compactMap { $0 }.joined(separator: " ")
                let to = [step.agent, step.model].compactMap { $0 }.joined(separator: " ")
                out.append(Note(kind: .editAgent, project: project, folders: folders([scope]), detail: "\(from) → \(to)"))
            }
        }
        return out
    }
}

// MARK: Store

/// One kept note (`mission_taste`, MissionSchema.swift). Local only: never sent anywhere, erased with Forget.
struct MissionTasteRecord: StoreRecord {
    static let databaseTableName = "mission_taste"

    var id: Int64?
    var projectID: String
    var kind: String
    /// The folders as JSON, sorted.
    var folders: String
    var detail: String?
    var missionID: String?
    var created: Date

    enum CodingKeys: String, CodingKey {
        case id, kind, folders, detail, created
        case projectID = "project_id", missionID = "mission_id"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    var note: MissionTaste.Note? {
        guard let kind = MissionTaste.Kind(rawValue: kind),
              let folders = try? JSONDecoder().decode([String].self, from: Data(folders.utf8)) else { return nil }
        return MissionTaste.Note(kind: kind, project: projectID, folders: folders, detail: detail)
    }
}

extension TerminalDatabase {
    /// Keeps what the person showed Coral.
    func keepTaste(_ notes: [MissionTaste.Note], mission: String?, at time: Date) throws {
        guard !notes.isEmpty else { return }
        try writer.write { db in
            for note in notes {
                let folders = String(decoding: try JSONEncoder().encode(note.folders), as: UTF8.self)
                var record = MissionTasteRecord(id: nil, projectID: note.project, kind: note.kind.rawValue, folders: folders,
                                                detail: note.detail, missionID: mission, created: time)
                try record.insert(db)
            }
        }
    }

    /// Everything kept, oldest first.
    func tasteNotes() throws -> [MissionTaste.Note] {
        try writer.read { db in try MissionTasteRecord.order(Column("created"), Column("id")).fetchAll(db).compactMap(\.note) }
    }

    /// The splits the shaper no longer makes.
    func tasteRules() throws -> [MissionTaste.Rule] { MissionTaste.rules(try tasteNotes()) }

    /// Forget in Settings › Missions: every note behind the rule goes, so it takes two more undos to come back.
    func forgetTaste(_ rule: MissionTaste.Rule) throws {
        try writer.write { db in
            for record in try MissionTasteRecord.filter(Column("project_id") == rule.project).fetchAll(db)
            where record.note?.folders == rule.folders && record.note?.kind.holdsSplits == true {
                _ = try record.delete(db)
            }
        }
    }

    /// Undo changes after an Undo split brings the split back: that undo no longer counts.
    func unkeepUndoSplit(mission: String) throws {
        try writer.write { db in
            guard let last = try MissionTasteRecord.filter(Column("mission_id") == mission && Column("kind") == MissionTaste.Kind.undoSplit.rawValue)
                .order(Column("created").desc, Column("id").desc).fetchOne(db) else { return }
            _ = try last.delete(db)
        }
    }
}
#endif
