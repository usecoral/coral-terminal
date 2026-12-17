#if MISSIONS
import Foundation
import GRDB
import TerminalKit

// Edit a running mission (missions-plan.md MS3.3, Figma M1.2 `1911:1318`): the card turns into a form over a draft of
// the steps; the checks run as the person types; Apply changes only what they changed. Pure: the draft, the checks,
// what changed and what Apply does to each step are decided here and tested; the store writes it in one transaction
// (`TerminalDatabase.writeMissionEdit`) and `AgentActs.applyMissionEdit` stops and restarts the agents.

enum MissionEdit {
    /// One step as the form holds it.
    struct StepDraft: Equatable, Sendable, Identifiable {
        /// The step's id; a new step's is made at Apply from `key`.
        var id: String
        /// The lead's key, or one made from the title for a new step (`newKey`).
        var key: String
        var isNew: Bool
        var title: String
        /// The folders as typed: "web/", "api/, db/".
        var folders: String
        var agent: String
        var model: String?
        /// The draft id of the step it waits for.
        var waitsFor: String?
    }

    struct Draft: Equatable, Sendable {
        var missionID: String
        /// The plan's version when the form opened: Apply refuses if the lead changed the plan since.
        var planVersion: Int
        /// The steps as they were when the draft was made: Apply refuses if one started, finished or moved tabs since
        /// (the MS3 review: the plan's version doesn't move when a step does). Nil: as they are at Apply.
        var seen: [Seen]? = nil
        var steps: [StepDraft]
    }

    /// The form's first draft: the mission's steps as they are, in order.
    static func draft(mission: Mission, steps all: [MissionStep]) -> Draft {
        let steps = all.filter { $0.record.missionID == mission.id }.sorted { $0.record.position < $1.record.position }
        return Draft(missionID: mission.id, planVersion: mission.record.planVersion, seen: seen(all, mission: mission.id),
                     steps: steps.map {
            StepDraft(id: $0.id, key: MissionTools.key(of: $0, mission: mission.id), isNew: false, title: $0.record.title,
                      folders: $0.record.scope.map { MissionShaper.normalized($0) == "." ? "." : MissionShaper.normalized($0) + "/" }
                          .joined(separator: ", "),
                      agent: $0.record.agent ?? "default", model: $0.record.model, waitsFor: $0.waitsFor)
        })
    }

    /// The folders a typed line names: split on commas and spaces, each without its trailing slashes.
    static func scope(_ folders: String) -> [String] {
        folders.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" }).map(String.init)
            .map { $0 == "./" ? "." : $0 }
            .map(MissionShaper.normalized)
    }

    // MARK: Checks

    /// What stops Apply, by the row it is about (1-based, as the card numbers them), in the card's words.
    struct Problem: Equatable, Sendable {
        /// The rows it marks: one for a field, two for an overlap, the whole loop for a waits-for loop.
        var rows: [Int]
        var words: String
    }

    /// Every check the form runs as the person types: a title, folders inside the project, no two steps' folders
    /// overlapping, waits-for links that name a step and never loop, and at least two steps (one is not a mission).
    /// `allowOne`: Undo split's own version (MS3.8), the one write that leaves a mission with one step.
    static func problems(_ draft: Draft, allowOne: Bool = false) -> [Problem] {
        var out: [Problem] = []
        let steps = draft.steps
        if steps.count < (allowOne ? 1 : 2) { out.append(Problem(rows: [], words: "One step is not a mission: keep two or more, or Stop")) }
        if steps.count > FaceMission.maxSteps {
            out.append(Problem(rows: [], words: "Up to \(FaceMission.maxSteps) steps"))
        }
        let scopes = steps.map { scope($0.folders) }
        for (i, step) in steps.enumerated() {
            let title = step.title.trimmingCharacters(in: .whitespaces)
            if title.isEmpty { out.append(Problem(rows: [i + 1], words: "Step \(i + 1) needs a title")) }
            else if title.utf8.count > FaceMission.titleBytes || title.contains(where: \.isNewline) {
                out.append(Problem(rows: [i + 1], words: "Step \(i + 1)'s title is one short line"))
            }
            if scopes[i].isEmpty {
                out.append(Problem(rows: [i + 1], words: "Step \(i + 1) needs a folder"))
            } else if scopes[i].count > FaceMission.maxScope {
                out.append(Problem(rows: [i + 1], words: "Step \(i + 1) has more than \(FaceMission.maxScope) folders"))
            } else if let bad = scopes[i].first(where: { !FaceMission.isScopePath($0) }) {
                out.append(Problem(rows: [i + 1], words: "\(bad) isn't a folder in the project"))
            }
        }
        // Folder overlap: the shaper's rule, so a split can't put two writers on one file.
        overlap: for i in steps.indices {
            for j in steps.indices where j > i {
                for a in scopes[i] where FaceMission.isScopePath(a) {
                    for b in scopes[j] where FaceMission.isScopePath(b) && MissionShaper.overlaps(a, b) {
                        let outer = MissionShaper.outer(a, b)
                        out.append(Problem(rows: [i + 1, j + 1],
                                           words: "Steps \(i + 1) and \(j + 1) both change \(outer == "." ? "the whole project" : outer + "/"): make them one step"))
                        continue overlap
                    }
                }
            }
        }
        let index = Dictionary(uniqueKeysWithValues: steps.enumerated().map { ($0.element.id, $0.offset) })
        var loops = Set<[Int]>()
        for (i, step) in steps.enumerated() {
            guard let waits = step.waitsFor else { continue }
            guard let target = index[waits] else {
                out.append(Problem(rows: [i + 1], words: "Step \(i + 1) waits for a step that's gone"))
                continue
            }
            guard target != i else {
                out.append(Problem(rows: [i + 1], words: "Step \(i + 1) can't wait for itself"))
                continue
            }
            // One link each: a loop is a chain that comes back to where it began.
            var chain = [i]
            var next: Int? = target
            while let n = next, chain.count <= steps.count {
                if n == i {
                    let rows = chain.sorted().map { $0 + 1 }
                    if loops.insert(rows).inserted {
                        out.append(Problem(rows: rows, words: "Steps \(MissionLiveContent.list(rows.map(String.init))) wait for each other in a loop"))
                    }
                    break
                }
                if chain.contains(n) { break }  // a loop further on, reported from its own steps
                chain.append(n)
                next = steps[n].waitsFor.flatMap { index[$0] }
            }
        }
        return out
    }

    // MARK: What changed

    enum Change: Equatable, Sendable {
        /// Nothing the agent works from: maybe its place in the list or its waits-for.
        case same
        /// Its title, folders, agent or model: its agent restarts.
        case changed
        case added
        case removed
    }

    /// What the agent works from: a change to any of these restarts it. Order and waits-for don't.
    static func restarts(_ old: MissionStep, _ new: StepDraft) -> Bool {
        old.record.title != new.title.trimmingCharacters(in: .whitespaces)
            || old.record.scope.map(MissionShaper.normalized) != scope(new.folders)
            || (old.record.agent ?? "default") != new.agent
            || old.record.model != new.model
    }

    /// Each step's change, by id: the draft's steps, then the ones it dropped.
    static func changes(original all: [MissionStep], draft: Draft) -> [String: Change] {
        let original = all.filter { $0.record.missionID == draft.missionID }
        let byID = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) })
        var out: [String: Change] = [:]
        for step in draft.steps {
            guard let old = byID[step.id], !step.isNew else { out[step.id] = .added; continue }
            out[step.id] = restarts(old, step) ? .changed : .same
        }
        for old in original where out[old.id] == nil { out[old.id] = .removed }
        return out
    }

    /// Whether the draft differs from the plan at all (order and waits-for count): Apply is off until it does.
    static func isEdited(original all: [MissionStep], draft: Draft) -> Bool {
        let original = all.filter { $0.record.missionID == draft.missionID }.sorted { $0.record.position < $1.record.position }
        guard original.map(\.id) == draft.steps.map(\.id) else { return true }
        return zip(original, draft.steps).contains { old, new in restarts(old, new) || old.waitsFor != new.waitsFor }
    }

    // MARK: What Apply does

    /// The person's answer for a changed step that already has work (the decision of 2026-12-14).
    enum Keep: String, Equatable, Sendable {
        /// Keep its worktree and commits; its agent restarts there with the new brief.
        case work
        /// A fresh worktree from the project's HEAD; the old branch stays on disk, untouched.
        case clean
    }

    /// What happens to one step's agent.
    enum Act: Equatable, Sendable {
        /// Ctrl-C, then the new brief in the same tab: same agent and model, its work kept.
        case brief(step: String, tab: String)
        /// Ctrl-C, then a new agent (another kind or model) in the step's own worktree, its work kept.
        case newAgent(step: String, tab: String, folder: String)
        /// Ctrl-C, then a new agent in a fresh worktree.
        case fresh(step: String, tab: String)
        /// The step is gone: Ctrl-C, its branch stays.
        case stop(step: String, tab: String)
    }

    struct Plan: Equatable, Sendable {
        var acts: [Act] = []
        /// Changed steps with work and no answer yet: Apply asks first (keep its work, or start clean).
        var asks: [String] = []
    }

    /// What Apply does to each step's agent. Unchanged steps keep going; a changed or dropped step with no agent yet
    /// needs nothing but the write; a changed step whose agent has work waits for the person's answer.
    static func plan(original all: [MissionStep], draft: Draft, hasWork: Set<String>, answers: [String: Keep]) -> Plan {
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let drafts = Dictionary(uniqueKeysWithValues: draft.steps.map { ($0.id, $0) })
        var plan = Plan()
        let changes = changes(original: all, draft: draft)
        // In the card's order, then the dropped ones.
        let order = draft.steps.map(\.id) + all.filter { $0.record.missionID == draft.missionID }
            .sorted { $0.record.position < $1.record.position }.map(\.id).filter { drafts[$0] == nil }
        for id in order {
            guard let change = changes[id], let old = byID[id], let tab = old.record.tabID,
                  old.state != .queued else { continue }
            switch change {
            case .same, .added: continue
            case .removed:
                if MissionTools.busy.contains(old.state) { plan.acts.append(.stop(step: id, tab: tab)) }
            case .changed:
                guard let new = drafts[id] else { continue }
                // A failed step isn't at work: it starts again through start_step, which holds agents at once and the
                // budget (the MS3 audit), not as a restart here.
                if old.state == .failed { continue }
                let keep: Keep
                if hasWork.contains(id) {
                    guard let answer = answers[id] else { plan.asks.append(id); continue }
                    keep = answer
                } else {
                    keep = .work
                }
                let sameAgent = (old.record.agent ?? "default") == new.agent && old.record.model == new.model
                switch keep {
                case .clean: plan.acts.append(.fresh(step: id, tab: tab))
                case .work:
                    if sameAgent, MissionTools.busy.contains(old.state) {
                        plan.acts.append(.brief(step: id, tab: tab))
                    } else if let folder = old.record.worktree {
                        plan.acts.append(.newAgent(step: id, tab: tab, folder: folder))
                    } else {
                        plan.acts.append(.fresh(step: id, tab: tab))
                    }
                }
            }
        }
        return plan
    }

    // MARK: Keys and words

    /// A key for a new step from its title, unique among `taken`: "add-emails", "add-emails-2". At most
    /// `FaceMission.keyBytes`, so the step's id stays a valid file name.
    static func newKey(title: String, taken: Set<String>) -> String {
        var slug = ""
        for scalar in title.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) { slug.unicodeScalars.append(scalar) }
            else if !slug.isEmpty, !slug.hasSuffix("-") { slug += "-" }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        var base = String(slug.prefix(FaceMission.keyBytes - 3))
        while base.hasSuffix("-") { base.removeLast() }
        if base.isEmpty { base = "step" }
        if !taken.contains(base) { return base }
        for n in 2...99 where !taken.contains("\(base)-\(n)") { return "\(base)-\(n)" }
        return "step-\(taken.count + 1)"
    }

    /// The steps as the lead's tools take them, for the same checks a propose passes (`FaceMission.steps`).
    static func faceSteps(_ draft: Draft) -> [FaceMissionStep] {
        let keys = Dictionary(uniqueKeysWithValues: draft.steps.map { ($0.id, $0.key) })
        return draft.steps.map {
            FaceMissionStep(key: $0.key, title: $0.title.trimmingCharacters(in: .whitespaces), scope: scope($0.folders),
                            agent: $0.agent, model: $0.model, waitsFor: $0.waitsFor.flatMap { keys[$0] })
        }
    }

    /// The note a restarted agent gets with its work kept (Figma M1.2's weak spot: "Coral hands the agent a note of
    /// what it had done"): what the person changed, and that its work so far is still there.
    static func restartNote(old: MissionStep, new: StepDraft, keptWork: Bool) -> String {
        var changed: [String] = []
        let title = new.title.trimmingCharacters(in: .whitespaces)
        if old.record.title != title { changed.append("its title, from \"\(old.record.title)\" to \"\(title)\"") }
        let folders = scope(new.folders)
        if old.record.scope.map(MissionShaper.normalized) != folders {
            changed.append("its folders, from \(old.record.scope.joined(separator: ", ")) to \(folders.joined(separator: ", "))")
        }
        var lines = [
            "The person changed this step in Coral\(changed.isEmpty ? "" : ": " + MissionLiveContent.list(changed)).",
            "Your turn was stopped for the change. Work on the step as it is now; change only its folders.",
        ]
        if keptWork {
            lines.append("Your work so far is still in this worktree: check git status and git log, keep what fits the "
                         + "changed step and undo what doesn't.")
        }
        return lines.joined(separator: "\n")
    }

    /// A restarted step's tab name after the person renamed the step: the new title, as a step's tab is named at its
    /// start, but only while the tab still has the name Coral gave it (a tab the person renamed keeps theirs). Nil to
    /// leave it.
    static func tabTitle(current: String, old: String, new: String) -> String? {
        func named(_ title: String) -> String? { AgentTrees.title(AgentSendText.name(title, limit: 60)) }
        guard old != new, let was = named(old), current == was, let next = named(new), next != current else { return nil }
        return next
    }

    /// The lead's line after an edit: what the person changed, so it doesn't redo or undo it.
    static func leadNote(changes: [String: Change], draft: Draft, restarted: Int) -> String {
        func keys(_ c: Change) -> [String] { draft.steps.filter { changes[$0.id] == c }.map(\.key) }
        let removed = changes.filter { $0.value == .removed }.count
        var parts: [String] = []
        if !keys(.changed).isEmpty { parts.append("changed \(keys(.changed).joined(separator: ", "))") }
        if !keys(.added).isEmpty { parts.append("added \(keys(.added).joined(separator: ", "))") }
        if removed > 0 { parts.append("removed \(removed) step\(removed == 1 ? "" : "s")") }
        if parts.isEmpty { parts.append("changed the order or what waits for what") }
        var line = "The person edited the plan in Coral: \(parts.joined(separator: "; ")). "
        if restarted > 0 {
            line += restarted == 1 ? "Coral restarted that step's agent; don't start it again. "
                : "Coral restarted those steps' agents; don't start them again. "
        }
        line += "Read mission_status for the plan as it is now"
        if !keys(.added).isEmpty { line += ", and start the new steps when they may start" }
        return line + "."
    }
}

enum MissionEditError: Error, Equatable {
    /// The lead proposed a new version while the form was open.
    case planChanged
    /// A step started, finished or moved tabs while the form was open: what Apply would do no longer holds.
    case stepsMoved
    /// The mission is no longer one an edit can change (stopped, landing, landed…).
    case notEditable(String)
    /// The draft fails the form's or the lead's checks.
    case refused(String)
}

extension MissionEdit {
    /// States in which the card's Edit works: the mission runs and its agents may restart. A stopped, interrupted or
    /// paused mission waits for the person (`MissionTools.held`): Resume first.
    static let editable: Set<MissionState> = [.shaping, .running, .reviewing]

    /// What a step was when the form's plan was made: Apply goes ahead only if every step is still so.
    struct Seen: Equatable, Sendable {
        var id: String
        var state: String
        var tab: String?
    }

    static func seen(_ steps: [MissionStep], mission: String) -> [Seen] {
        steps.filter { $0.record.missionID == mission }.map { Seen(id: $0.id, state: $0.record.state, tab: $0.record.tabID) }
            .sorted { $0.id < $1.id }
    }
}

extension TerminalDatabase {
    /// Apply's write, in one transaction: refused if the plan's version or any step moved since the form's plan was
    /// made; then each step as the draft has it (order, title, folders, agent, model), new steps queued, dropped steps
    /// gone, the waits-for links anew, the steps whose agent restarts in a new tab held for that start (running, no
    /// tab, as `reserveStep` holds one), a new plan version and one `mission.edit` act. Returns each draft id's step id.
    @discardableResult
    func writeMissionEdit(_ draft: MissionEdit.Draft, plan: MissionEdit.Plan, seen: [MissionEdit.Seen],
                          by: MissionChange.By = .person, at time: Date) throws -> [String: String] {
        try writer.write { db in
            guard var mission = try MissionRecord.fetchOne(db, key: draft.missionID) else {
                throw MissionError.notFound(draft.missionID)
            }
            let state = try Mission(mission).state
            guard MissionEdit.editable.contains(state) else { throw MissionEditError.notEditable(state.rawValue) }
            guard mission.planVersion == draft.planVersion else { throw MissionEditError.planChanged }
            guard plan.asks.isEmpty else { throw MissionEditError.refused("A changed step still needs your answer") }
            if let problem = MissionEdit.problems(draft, allowOne: by == .undoSplit).first { throw MissionEditError.refused(problem.words) }
            let json = String(decoding: try JSONEncoder().encode(MissionEdit.faceSteps(draft)), as: UTF8.self)
            if case .failure(let failure) = FaceMission.steps(json) { throw MissionEditError.refused(failure.message) }
            let rows = try MissionStepRecord.filter(Column("mission_id") == draft.missionID).fetchAll(db)
            let now = rows.map { MissionEdit.Seen(id: $0.id, state: $0.state, tab: $0.tabID) }.sorted { $0.id < $1.id }
            guard now == seen else { throw MissionEditError.stepsMoved }
            let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            let typed = try Self.stepsWithLinks(db, mission: draft.missionID)
            let changes = MissionEdit.changes(original: typed, draft: draft)
            let version = mission.planVersion + 1
            // MS3.4: the version before, for the card's marks, Show version N and Undo changes.
            let restartedIDs = Set(plan.acts.compactMap { act -> String? in
                switch act {
                case .brief(let step, _), .newAgent(let step, _, _), .fresh(let step, _): step
                case .stop: nil
                }
            })
            func key(_ id: String) -> String { String(id.dropFirst(draft.missionID.count + 1)) }
            try Self.writePrevious(db, mission: draft.missionID, MissionChange.Previous(
                number: mission.planVersion, steps: MissionChange.steps(typed, mission: draft.missionID), by: by,
                restarted: draft.steps.map(\.id).filter(restartedIDs.contains).map(key),
                kept: draft.steps.filter { changes[$0.id] == .same }.map(\.id)
                    .filter { id in typed.first { $0.id == id }.map { MissionTools.busy.contains($0.state) } ?? false }.map(key)),
                at: time)
            var ids: [String: String] = [:]
            for step in draft.steps {
                ids[step.id] = step.isNew ? MissionTools.stepID(mission: draft.missionID, key: step.key) : step.id
            }
            guard Set(ids.values).count == ids.count, ids.values.allSatisfy(MissionFiles.isValidID) else {
                throw MissionEditError.refused("Two steps have the same name")
            }
            var newTab = Set<String>()
            var fresh = Set<String>()
            for act in plan.acts {
                switch act {
                case .newAgent(let step, _, _): newTab.insert(step)
                case .fresh(let step, _): newTab.insert(step); fresh.insert(step)
                case .brief, .stop: break
                }
            }
            // Dropped steps, and every link of the mission, go first: the links are written anew below.
            let gone = rows.map(\.id).filter { changes[$0] == .removed }
            try db.execute(sql: "DELETE FROM mission_link WHERE step_id IN (SELECT id FROM mission_step WHERE mission_id = ?)",
                           arguments: [draft.missionID])
            for id in gone { try db.execute(sql: "DELETE FROM mission_step WHERE id = ?", arguments: [id]) }
            for (i, step) in draft.steps.enumerated() {
                let id = ids[step.id]!
                let scope = MissionEdit.scope(step.folders)
                let title = step.title.trimmingCharacters(in: .whitespaces)
                if var record = byID[id], !step.isNew {
                    record.position = i
                    record.title = title
                    record.scope = scope
                    record.agent = step.agent
                    record.model = step.model
                    if changes[id] == .changed { record.planVersion = version }
                    if newTab.contains(id) {
                        // Held for its restart: running with no tab, so no start-step can take it meanwhile.
                        if record.state != StepState.running.rawValue {
                            record.state = try MissionStep(record).state.moved(to: .running).rawValue
                        }
                        record.tabID = nil
                        record.ended = nil
                    }
                    if fresh.contains(id) {
                        record.branch = nil
                        record.worktree = nil
                        record.baseCommit = nil
                        record.headCommit = nil
                    }
                    record.updated = time
                    try record.update(db)
                } else {
                    try MissionStepRecord(id: id, missionID: draft.missionID, position: i, title: title,
                                          state: StepState.queued.rawValue, scope: scope, agent: step.agent,
                                          model: step.model, planVersion: version, created: time, updated: time).insert(db)
                }
            }
            for step in draft.steps {
                guard let waits = step.waitsFor, let target = ids[waits] else { continue }
                try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES (?, ?)", arguments: [ids[step.id]!, target])
            }
            mission.planVersion = version
            mission.updated = time
            try mission.update(db)
            let count = { (c: MissionEdit.Change) in changes.values.filter { $0 == c }.count }
            try Self.writeAct(db, .edit(version: version, changed: count(.changed), added: count(.added),
                                        removed: count(.removed), restarted: plan.acts.filter { if case .stop = $0 { false } else { true } }.count),
                              mission: draft.missionID, at: time, eventID: "edit:\(draft.missionID):v\(version)")
            return ids
        }
    }
}
#endif
