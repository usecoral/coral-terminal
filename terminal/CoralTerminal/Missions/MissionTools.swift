#if MISSIONS
import Foundation
import GRDB
import TerminalKit

// Missions' tools on the app's side (missions-plan.md MS2.1): the `mission` face verb, after the host proved the caller
// and `AgentActs` checked the setting and found the caller's tab. Three layers:
// - `MissionTools.decide` (pure): who the caller is to the mission (its lead, a step's agent, or neither), what the op
//   may do, and the limits. A refusal, or the effect to carry out.
// - `TerminalDatabase.applyMissionTool` / `MissionFiles`: the effect on the store and the files, in one transaction.
// - `AgentActs.missionAct`: the glue, and the one effect that opens a tab (`start-step` rides `start`'s own path, so the
//   person's yes, the limits and the worktree rules hold unchanged).

enum MissionTools {
    /// Who the calling tab is to the missions Coral holds.
    enum Role: Equatable {
        /// It leads `mission` (an active one: not landed).
        case lead(Mission)
        /// It is the agent of `step` in `mission`.
        case worker(Mission, MissionStep)
        case none
    }

    /// The caller's role, from its tab id. A tab is a step's agent before it is anyone's lead: a worker may not lead.
    static func role(of tab: String, missions: [Mission], steps: [MissionStep]) -> Role {
        let active = missions.filter { $0.state != .landed }
        if let step = steps.first(where: { $0.record.tabID == tab }),
           let mission = active.first(where: { $0.id == step.record.missionID }) {
            return .worker(mission, step)
        }
        if let mission = active.first(where: { $0.record.leadTab == tab && MissionState.led.contains($0.state) }) {
            return .lead(mission)
        }
        return .none
    }

    /// A step's id is its mission's and the lead's key: unique, and safe as a file name (`MissionFiles.isValidID`).
    static func stepID(mission: String, key: String) -> String { "\(mission)-\(key)" }

    static func key(of step: MissionStep, mission: String) -> String {
        String(step.id.dropFirst(mission.count + 1))
    }

    /// The branch a step's worktree gets: Coral's prefix, the mission's first 8 characters and the key.
    static func branch(mission: String, key: String) -> String { "coral/\(mission.prefix(8).lowercased())/\(key)" }

    /// States in which a step's agent is at work, for "agents at once".
    static let busy: Set<StepState> = [.running, .needsYou, .review]

    /// Agents at once for a new mission, until Settings › Missions has its own (3.6): one under the tree's working
    /// limit, which counts the lead too.
    static let defaultMaxAgents = AgentTrees.workingLimit - 1

    /// The refusal of a start past the mission's agents at once, with the shaper's reason when it holds one agent.
    static func atOnceWords(_ busy: Int, _ mission: Mission) -> String {
        if let reason = mission.record.shapeReason { return "\(busy) at work, and this plan runs one agent at a time: \(reason)" }
        return "\(busy) of \(mission.atOnce) agents at once are at work"
    }

    /// The shaper's steps for a plan.
    static func shaperSteps(_ steps: [FaceMissionStep]) -> [MissionShaper.Step] {
        steps.map { MissionShaper.Step(key: $0.key, scope: $0.scope, waitsFor: $0.waitsFor) }
    }

    /// The line the lead hears about the shape, so it starts no more than may run.
    static func shapeLine(_ shape: MissionShaper.Shape) -> String {
        switch shape {
        case .one(let reason): "shape: one agent at a time (\(reason.words))"
        case let .split(atOnce, _, crowded): "shape: split, \(atOnce) at once" + (crowded ? "; many steps, keep it lean" : "")
        }
    }

    enum Effect: Equatable {
        case create(title: String, steps: [FaceMissionStep], body: String?)
        case replace(mission: String, title: String, steps: [FaceMissionStep], body: String?)
        /// MS3.4: a new version of a mission under way, applied through Edit's path (only changed steps restart).
        case revise(mission: Mission, steps: [FaceMissionStep], body: String?)
        case start(mission: Mission, step: MissionStep, key: String)
        case done(mission: String, step: String)
        case ask(mission: String, questions: [FaceMissionQuestion])
        case ready(mission: String, judge: String?)
        case status(Mission)
        /// MS2.5: the person's plan usage, for the lead, or an agent about to propose (no mission yet).
        case usage(Mission?)

        var isCreate: Bool { if case .create = self { true } else { false } }
    }

    struct Refusal: Error, Equatable {
        var code: FaceExit
        var words: String
    }

    static let offWords = "Missions is off: turn on Settings › Missions"
    /// MS3.6: Ask first, before the person's Start (M1.5).
    static let waitForStart = "The person picked Ask first: no step starts until they press Start on the plan's card. Wait; Coral tells you when"
    static let notLead = "Only the mission's lead can do that"
    static let workerCantLead = "A step's agent can't lead a mission: say step_done when your step is done"
    static let noMission = "This tab leads no mission and works on none"
    static let underWay = "The mission waits for the person: its plan can't change now. Tell the person what you'd change"
    static let reviseOne = "Steps are under way: a new version keeps two or more steps. To end the mission, tell the person to Stop it"

    /// States in which a mission's agents wait for the person: nothing may wake them but the person (the live test of
    /// MS3.1: a lead freed by Stop sent its steps "please finish", and they went on).
    static let held: Set<MissionState> = [.stopped, .interrupted, .paused]

    /// Why an agent's message may not go to `tab`: it ran a step of a mission that waits for the person. Nil otherwise.
    static func sendRefusal(to tab: String, missions: [Mission], steps: [MissionStep]) -> String? {
        guard let step = steps.first(where: { $0.record.tabID == tab }),
              let mission = missions.first(where: { $0.id == step.record.missionID }),
              held.contains(mission.state) else { return nil }
        return "The person \(mission.state == .paused ? "paused" : mission.state == .stopped ? "stopped" : "has to resume") "
            + "this agent's mission. Don't restart its agents; tell the person what is left."
    }

    /// `mission_status` from a tab that led a mission the person stopped (or that waits for Resume or for room in the
    /// budget): what happened, and that it waits. Nil when the tab led none.
    static func heldLines(for tab: String, missions: [Mission], steps: [MissionStep]) -> [String]? {
        guard let mission = missions.filter({ $0.record.leadTab == tab && held.contains($0.state) })
            .max(by: { $0.record.updated < $1.record.updated }) else { return nil }
        let why = switch mission.state {
        case .stopped: "the person pressed Stop"
        case .paused: "it reached its limit"
        default: "Coral closed while it ran; the person can resume it"
        }
        return statusLines(mission, steps: steps) + [
            "\(why): you lead it no longer. Don't restart its agents or do its steps yourself; tell the person what is "
                + "left and wait for them.",
        ]
    }

    static let oneStep = "One step is not a mission: do it yourself in this tab, as usual, with no propose_plan"

    static let leadsNow = "you lead this mission: you change no files yourself (Coral refuses your edits); the steps do the work"
    static let leadKinds: Set<AgentKind> = [.claudeCode, .codex, .pi]
    static let cantLead = "Only Claude Code, Codex or pi can lead a mission: their edits are the ones Coral can hold while they lead"
    static let leadUnguarded = "Coral can't hold this tab's edits while it leads (its guard isn't running): start the agent with New agent, or type claude, codex or pi in a Coral tab with Settings › Agents › agent hooks on, then propose again"

    /// MS2.3: whether a tab may become a lead. A lead changes no file itself, and Coral, not the prompt, holds that: so
    /// only an agent whose edits Coral's guard refuses (`AgentGuard.setLeads`), started with the guard on, may lead.
    static func leadRefusal(kind: AgentKind, guarded: Bool) -> Refusal? {
        guard leadKinds.contains(kind) else { return Refusal(code: .no, words: cantLead) }
        guard guarded else { return Refusal(code: .no, words: leadUnguarded) }
        return nil
    }

    /// The op's checks, in order: the caller's role, the op's own rules, the limits. Pure.
    static func decide(_ args: [String: String], role: Role, steps all: [MissionStep]) -> Result<Effect, Refusal> {
        if let failure = FaceMission.validate(args) { return .failure(Refusal(code: .usage, words: failure.message)) }
        let op = args["op"] ?? ""
        func mine(_ mission: Mission) -> [MissionStep] {
            all.filter { $0.record.missionID == mission.id }.sorted { $0.record.position < $1.record.position }
        }
        switch op {
        case "propose":
            guard case .success(let steps) = FaceMission.steps(args["steps"] ?? "") else {
                return .failure(Refusal(code: .usage, words: "propose: bad steps"))
            }
            let title = args["title"] ?? ""
            // Coral, not the prompt, refuses a split whose steps change the same folders (the shaper's first rule;
            // the rest of its shape comes with the repo's files in 3.1).
            if let overlap = overlap(steps) { return .failure(Refusal(code: .no, words: overlap)) }
            switch role {
            case .worker: return .failure(Refusal(code: .usage, words: workerCantLead))
            case .none:
                // MS3.2: one step is not a mission (the guide says so; Coral holds to it), so a one-step ask never
                // shows a card: the agent does it in its own tab. A lead's new version may still come down to one.
                guard steps.count > 1 else { return .failure(Refusal(code: .no, words: oneStep)) }
                return .success(.create(title: title, steps: steps, body: args["body"]))
            case .lead(let mission):
                // A new version replaces the plan while nothing of it has started; once steps are under way it is
                // applied as an edit (MS3.4, M1.3): only the steps it changes restart, and the card marks them.
                if mission.state == .shaping, mine(mission).allSatisfy({ $0.state == .queued }) {
                    return .success(.replace(mission: mission.id, title: title, steps: steps, body: args["body"]))
                }
                guard MissionEdit.editable.contains(mission.state) else { return .failure(Refusal(code: .no, words: underWay)) }
                guard steps.count > 1 else { return .failure(Refusal(code: .no, words: reviseOne)) }
                return .success(.revise(mission: mission, steps: steps, body: args["body"]))
            }
        case "start-step":
            guard case .lead(let mission) = role else { return .failure(Refusal(code: .usage, words: notLead)) }
            guard !mission.waitsForStart else { return .failure(Refusal(code: .no, words: waitForStart)) }
            guard [.shaping, .running].contains(mission.state) else {
                return .failure(Refusal(code: .no, words: "The mission is \(mission.state.rawValue): no step starts now"))
            }
            let key = args["step"] ?? ""
            let steps = mine(mission)
            guard let step = steps.first(where: { $0.id == stepID(mission: mission.id, key: key) }) else {
                return .failure(Refusal(code: .usage, words: "No step \(key) in this mission"))
            }
            guard step.state == .queued || step.state == .failed else {
                return .failure(Refusal(code: .no, words: "Step \(key) is \(step.state.rawValue)"))
            }
            if let waits = step.waitsFor, let other = steps.first(where: { $0.id == waits }), other.state != .done {
                return .failure(Refusal(code: .no, words: "Step \(key) waits for \(Self.key(of: other, mission: mission.id))"))
            }
            let running = steps.filter { busy.contains($0.state) }.count
            guard running < mission.atOnce else {
                return .failure(Refusal(code: .limit, words: Self.atOnceWords(running, mission)))
            }
            return .success(.start(mission: mission, step: step, key: key))
        case "step-done":
            guard case .worker(let mission, let step) = role else {
                return .failure(Refusal(code: .usage, words: "Only a step's own agent says its step is done"))
            }
            guard step.state == .running || step.state == .needsYou else {
                return .failure(Refusal(code: .no, words: "This step is \(step.state.rawValue)"))
            }
            return .success(.done(mission: mission.id, step: step.id))
        case "decide":
            guard case .lead(let mission) = role else { return .failure(Refusal(code: .usage, words: notLead)) }
            guard case .success(let questions) = FaceMission.questions(args["questions"] ?? "") else {
                return .failure(Refusal(code: .usage, words: "decide: bad questions"))
            }
            return .success(.ask(mission: mission.id, questions: questions))
        case "land":
            guard case .lead(let mission) = role else { return .failure(Refusal(code: .usage, words: notLead)) }
            let steps = mine(mission)
            guard !steps.isEmpty, steps.allSatisfy({ $0.state == .done }) else {
                let open = steps.filter { $0.state != .done }.map { key(of: $0, mission: mission.id) }
                return .failure(Refusal(code: .no, words: "Not every step is done: \(open.joined(separator: ", "))"))
            }
            guard mission.state.canMove(to: .ready) else {
                return .failure(Refusal(code: .no, words: "The mission is \(mission.state.rawValue)"))
            }
            return .success(.ready(mission: mission.id, judge: args["judge"]))
        case "status":
            switch role {
            case .lead(let mission), .worker(let mission, _): return .success(.status(mission))
            case .none: return .failure(Refusal(code: .no, words: noMission))
            }
        case "usage":
            // MS2.5: live Claude and Codex usage, after the person's yes to read it (`MissionUsage`). The lead reads it
            // while it plans, so before it proposes too; a step's agent has no use for it.
            switch role {
            case .lead(let mission): return .success(.usage(mission))
            case .none: return .success(.usage(nil))
            case .worker: return .failure(Refusal(code: .usage, words: "A step's agent doesn't read plan usage: its lead does"))
            }
        default:
            return .failure(Refusal(code: .usage, words: "mission: \(FaceMission.ops.joined(separator: ", "))"))
        }
    }

    /// Two steps whose folders overlap (the same, one inside the other, or "."), in the shaper's words; nil when none do.
    static func overlap(_ steps: [FaceMissionStep]) -> String? {
        guard steps.count > 1 else { return nil }
        let scopes = steps.map { $0.scope.map(MissionShaper.normalized) }
        for i in steps.indices {
            for j in steps.indices where j > i {
                for a in scopes[i] {
                    for b in scopes[j] where MissionShaper.overlaps(a, b) {
                        return "Steps \(steps[i].key) and \(steps[j].key) both change \(MissionShaper.outer(a, b)): make them one step, or do the work yourself"
                    }
                }
            }
        }
        return nil
    }

    /// What `status` says: the mission, then a line per step. Coral's words, the lead's titles cut to one short line.
    static func statusLines(_ mission: Mission, steps: [MissionStep]) -> [String] {
        let mine = steps.filter { $0.record.missionID == mission.id }.sorted { $0.record.position < $1.record.position }
        var lines = ["mission \(mission.state.rawValue) v\(mission.record.planVersion): \(AgentSendText.name(mission.record.title, limit: 80))"]
        for step in mine {
            var line = "\(key(of: step, mission: mission.id)) \(step.state.rawValue) \(step.record.agent ?? "?")"
            if let waits = step.waitsFor { line += " waits-for \(String(waits.dropFirst(mission.id.count + 1)))" }
            line += ": \(AgentSendText.name(step.record.title, limit: 80))"
            lines.append(line)
        }
        if mission.waitsForStart { lines.append(waitForStart) }
        return lines
    }

    /// MS3.6: what the lead hears when the person presses Start on an Ask first plan: the steps it may start now.
    /// What the lead hears when one of its steps says it is done (`step-done`): which step, then what it can start now
    /// (queued, or failed, with nothing it waits for still undone), or `ready` once every step is done. `steps` as they
    /// are after the move.
    static func doneNote(_ mission: Mission, step done: MissionStep, steps: [MissionStep]) -> String {
        let mine = steps.filter { $0.record.missionID == mission.id }.sorted { $0.record.position < $1.record.position }
        var note = "Coral: step \(key(of: done, mission: mission.id)) (\(AgentSendText.name(done.record.title, limit: 80))) is done"
        if let branch = done.record.branch { note += ", on branch \(branch)" }
        note += "."
        if mine.allSatisfy({ $0.state == .done }) {
            return note + " Every step is done: check the work, then say ready."
        }
        let startable = mine.filter { step in
            [.queued, .failed].contains(step.state)
                && (step.waitsFor.map { waits in mine.first { $0.id == waits }?.state == .done } ?? true)
        }
        guard !startable.isEmpty else { return note + " The other steps are still at work." }
        return note + " Start next, up to \(mission.atOnce) at once: "
            + startable.map { "start_step \(key(of: $0, mission: mission.id))" }.joined(separator: ", ") + "."
    }

    static func startedNote(_ mission: Mission, steps: [MissionStep]) -> String {
        let ready = steps.filter { $0.record.missionID == mission.id && $0.waitsFor == nil && $0.state == .queued }
            .sorted { $0.record.position < $1.record.position }
            .map { "start_step \(key(of: $0, mission: mission.id))" }
        guard !ready.isEmpty else { return "The person pressed Start on the plan's card." }
        return "The person pressed Start on the plan's card. Start the steps now, up to \(mission.atOnce) at once: "
            + ready.joined(separator: ", ") + "."
    }

    /// MS2.4: a step's brief, the same at its first message and whenever its session starts again (start, resume,
    /// clear, compaction): what to do, where, what the other steps own, how to finish, and how to pick up where it left
    /// off. The lead's words are the person's own agent's, so they go in as they are, but every text passes the secret
    /// pass first: a brief never carries a key or token. Pure.
    static func brief(mission: Mission, step: MissionStep, key: String, steps all: [MissionStep], leadWords: String?,
                      roleRules: String = "") -> String {
        let others = all.filter { $0.record.missionID == mission.id && $0.id != step.id }
            .sorted { $0.record.position < $1.record.position }
        var lines = [
            "Coral brief: you are step \(key) of the mission \"\(mission.record.title)\": \(step.record.title).",
        ]
        if let words = leadWords?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
            lines += ["", "From the mission's lead:", words]
        }
        lines += ["", "Change only these folders: \(step.record.scope.joined(separator: ", ")). Other steps own the rest:"]
        lines += others.isEmpty ? ["(no other steps)"] : others.map {
            "- step \(Self.key(of: $0, mission: mission.id)) (\($0.record.scope.joined(separator: ", "))): \($0.record.title)"
        }
        lines += [
            "",
            "When your step is done: commit it on this worktree's branch, then call step_done. Don't push or merge.",
            "If this session started again (after a restart or a compaction), carry on from where you were: git status "
                + "and git log in this worktree show what you did so far.",
        ]
        // 4.0: the person's and the repo's rules for a worker, each with its id (already through the secret pass).
        if !roleRules.isEmpty { lines += ["", roleRules] }
        return withoutSecrets(lines.joined(separator: "\n"))
    }

    /// The secret pass (threat model: no secrets in briefs): every key- or token-like run goes, and Coral says so.
    static func withoutSecrets(_ text: String) -> String {
        var out = text
        var removed: [String] = []
        // Back to front, so the earlier ranges still hold.
        for finding in SecretScan.all(in: text).sorted(by: { $0.range.location > $1.range.location }) {
            out = SecretScan.removing(finding, from: out)
            removed.append(finding.kind)
        }
        guard !removed.isEmpty else { return out }
        return out + "\n(Coral took out what looked like a \(Set(removed).sorted().joined(separator: ", ")): ask the person for it.)"
    }
}

extension MissionStep {
    /// The step it waits for, by id (`mission_link`), when the store filled it in.
    var waitsFor: String? { record.waitsFor }
}

extension TerminalDatabase {
    /// The missions and steps a role is found among: every mission not landed, and their steps with their links.
    func missionToolState() throws -> (missions: [Mission], steps: [MissionStep]) {
        try writer.read { db in
            let missions = try MissionRecord.filter(Column("state") != MissionState.landed.rawValue).fetchAll(db)
                .compactMap { try? Mission($0) }
            let ids = missions.map(\.id)
            var steps = try MissionStepRecord.filter(ids.contains(Column("mission_id"))).fetchAll(db)
            let links = try Row.fetchAll(db, sql: "SELECT step_id, waits_for FROM mission_link")
            let waits = Dictionary(uniqueKeysWithValues: links.map { ($0["step_id"] as String, $0["waits_for"] as String) })
            for i in steps.indices { steps[i].waitsFor = waits[steps[i].id] }
            return (missions, steps.compactMap { try? MissionStep($0) })
        }
    }

    /// MS3.6: the person's Start on an Ask first plan. False when the mission isn't one waiting for it (another mode,
    /// already started, or past shaping), so a second click does nothing.
    func personStarted(_ id: String, at time: Date) throws -> Bool {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE mission SET person_start = ?, updated = ?
                WHERE id = ? AND mode = ? AND person_start IS NULL AND state = ?
                """, arguments: [time, time, id, MissionMode.askFirst.rawValue, MissionState.shaping.rawValue])
            return db.changesCount > 0
        }
    }

    /// The store side of `propose` (a new mission, or a new version of one nothing of has started): the mission, its
    /// steps in order and their waits-for links, in one transaction. Returns the mission's id.
    func writeProposedPlan(_ effect: MissionTools.Effect, project: String, lead: TabItem, planHash: String?,
                           missionID newID: String = UUID().uuidString, shape: MissionShaper.Shape? = nil,
                           limits: MissionLimits = .standard, at time: Date) throws -> String {
        try writer.write { db in
            let id: String
            let title: String
            let steps: [FaceMissionStep]
            switch effect {
            case let .create(t, s, _):
                id = newID
                title = t
                steps = s
                var record = MissionRecord(id: id, projectID: project, title: title, state: MissionState.shaping.rawValue,
                                           shape: MissionShape.split.rawValue, leadTab: lead.id, leadAgent: lead.kind.rawValue,
                                           planHash: planHash, spendLimit: limits.spendLimit, maxAgents: limits.maxAgents,
                                           created: time, updated: time)
                record.mode = limits.mode.rawValue
                record.shaped(shape)
                try record.insert(db)
            case let .replace(mission, t, s, _):
                id = mission
                title = t
                steps = s
                guard var record = try MissionRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
                // Checked again in the write (the MS3 audit): `decide` saw a plan nothing of which ran, before an await.
                let rows = try MissionStepRecord.filter(Column("mission_id") == id).fetchAll(db)
                guard record.state == MissionState.shaping.rawValue,
                      rows.allSatisfy({ $0.state == StepState.queued.rawValue && $0.tabID == nil }) else {
                    throw MissionError.illegalMove(from: record.state, to: "a new plan: a step started meanwhile")
                }
                // MS3.4: the version before, for the card's marks (nothing of it ran, so nothing restarted).
                let before = MissionChange.steps(try Self.stepsWithLinks(db, mission: id), mission: id)
                try Self.writePrevious(db, mission: id, MissionChange.Previous(number: record.planVersion, steps: before,
                                                                             by: .lead, restarted: [], kept: []), at: time)
                record.title = title
                record.planVersion += 1
                record.planHash = planHash
                record.updated = time
                record.shaped(shape)
                try record.update(db)
                try db.execute(sql: "DELETE FROM mission_step WHERE mission_id = ?", arguments: [id])
            default:
                throw MissionError.illegalMove(from: "propose", to: "\(effect)")
            }
            let version = try Int.fetchOne(db, sql: "SELECT plan_version FROM mission WHERE id = ?", arguments: [id]) ?? 1
            for (i, step) in steps.enumerated() {
                try MissionStepRecord(id: MissionTools.stepID(mission: id, key: step.key), missionID: id, position: i,
                                      title: step.title, state: StepState.queued.rawValue, scope: step.scope,
                                      agent: step.agent, model: step.model, planVersion: version,
                                      created: time, updated: time).insert(db)
            }
            for step in steps {
                guard let waits = step.waitsFor else { continue }
                try db.execute(sql: "INSERT INTO mission_link (step_id, waits_for) VALUES (?, ?)",
                               arguments: [MissionTools.stepID(mission: id, key: step.key), MissionTools.stepID(mission: id, key: waits)])
            }
            try Self.writeAct(db, .split(steps: steps.count, agents: Set(steps.map(\.agent)).count, shape: .split),
                              mission: id, at: time, eventID: "split:\(id):v\(version)")
            return id
        }
    }

    /// The store side of `decide`: one open ask per question, with the labels offered. Returns their ids.
    func writeDecisions(mission: String, questions: [FaceMissionQuestion], at time: Date) throws -> [String] {
        try writer.write { db in
            var ids: [String] = []
            for q in questions {
                let id = UUID().uuidString
                let labels = try String(decoding: JSONEncoder().encode(q.options.map(\.label)), as: UTF8.self)
                try db.execute(sql: """
                    INSERT INTO mission_decision (id, mission_id, kind, title, options, state, created)
                    VALUES (?, ?, 'question', ?, ?, 'open', ?)
                    """, arguments: [id, mission, q.question, labels, time.timeIntervalSince1970])
                try Self.writeAct(db, .decision(id: id, kind: .question, event: .asked, options: q.options.count, picked: 0, by: nil),
                                  mission: mission, at: time, eventID: "decision:\(id):asked")
                ids.append(id)
            }
            return ids
        }
    }

    /// The store side of `land`: the mission is ready for the person's Land, with a Land ask open.
    func writeReadyToLand(mission: String, at time: Date) throws {
        try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: mission) else { throw MissionError.notFound(mission) }
            record.state = try Mission(record).state.moved(to: .ready).rawValue
            record.updated = time
            try record.update(db)
            let id = UUID().uuidString
            try db.execute(sql: """
                INSERT INTO mission_decision (id, mission_id, kind, title, options, state, created)
                VALUES (?, ?, 'land', 'Land', '["Land","Send back"]', 'open', ?)
                """, arguments: [id, mission, time.timeIntervalSince1970])
            try Self.writeAct(db, .decision(id: id, kind: .land, event: .asked, options: 2, picked: 0, by: nil),
                              mission: mission, at: time, eventID: "decision:\(id):asked")
        }
    }

    /// MS2 review: holds a step for its start before the start asks anyone, in one transaction, so two start-steps at
    /// once can't both open an agent for it or go past "agents at once". The start's answer then records its tab
    /// (`writeStepStarted`), or gives the step back (`releaseStep`).
    func reserveStep(mission: String, step: String, maxAgents: Int, at time: Date) throws -> MissionTools.Refusal? {
        try writer.write { db in
            guard var record = try MissionStepRecord.fetchOne(db, key: step) else { throw MissionError.notFound(step) }
            // The person's Stop, a pause or Ask first is the last word (the MS3 audit): checked in the same write.
            if let refusal = try Self.startRefusal(db, mission: mission) { return refusal }
            let state = try MissionStep(record).state
            guard state == .queued || state == .failed else {
                return MissionTools.Refusal(code: .no, words: "This step is \(state.rawValue)")
            }
            let busy = try String.fetchAll(db, sql: "SELECT state FROM mission_step WHERE mission_id = ?", arguments: [mission])
                .filter { MissionTools.busy.contains(StepState(rawValue: $0) ?? .queued) }.count
            guard busy < maxAgents else {
                return MissionTools.Refusal(code: .limit, words: "\(busy) of \(maxAgents) agents at once are at work")
            }
            record.state = try state.moved(to: .running).rawValue
            record.tabID = nil
            record.updated = time
            try record.update(db)
            return nil
        }
    }

    /// A reserved step's start didn't open an agent: it is queued again.
    func releaseStep(_ step: String, at time: Date) throws {
        try writer.write { db in
            guard var record = try MissionStepRecord.fetchOne(db, key: step), record.state == StepState.running.rawValue,
                  record.tabID == nil else { return }
            record.state = StepState.queued.rawValue
            record.updated = time
            try record.update(db)
        }
    }

    /// Why no step of `mission` may start now: it isn't shaping, running or in review, or it waits for the person's
    /// Start. Nil when one may.
    static func startRefusal(_ db: Database, mission: String) throws -> MissionTools.Refusal? {
        guard let record = try MissionRecord.fetchOne(db, key: mission) else { throw MissionError.notFound(mission) }
        let m = try Mission(record)
        guard MissionEdit.editable.contains(m.state) else {
            return MissionTools.Refusal(code: .no, words: "The mission is \(m.state.rawValue): nothing starts")
        }
        if m.waitsForStart { return MissionTools.Refusal(code: .no, words: MissionTools.waitForStart) }
        return nil
    }

    /// A step's agent opened: the step runs in that tab, branch and worktree; the mission runs. False (nothing
    /// written, the step given back) when the mission stopped, paused or waits meanwhile: the caller stops the agent.
    @discardableResult
    func writeStepStarted(mission: String, step: String, tab: String, branch: String?, worktree: String?,
                          agent: String, model: String?, at time: Date) throws -> Bool {
        try writer.write { db in
            if try Self.startRefusal(db, mission: mission) != nil {
                if var record = try MissionStepRecord.fetchOne(db, key: step), record.state == StepState.running.rawValue,
                   record.tabID == nil {
                    record.state = StepState.queued.rawValue
                    record.updated = time
                    try record.update(db)
                }
                return false
            }
            guard var record = try MissionStepRecord.fetchOne(db, key: step) else { throw MissionError.notFound(step) }
            // Reserved by `reserveStep` before its start: running already.
            let current = try MissionStep(record).state
            if current != .running { record.state = try current.moved(to: .running).rawValue }
            record.tabID = tab
            record.branch = branch
            record.worktree = worktree
            record.updated = time
            if record.started == nil { record.started = time }
            record.ended = nil
            try record.update(db)
            if var m = try MissionRecord.fetchOne(db, key: mission), m.state == MissionState.shaping.rawValue {
                m.state = try Mission(m).state.moved(to: .running).rawValue
                m.updated = time
                try m.update(db)
            } else {
                try db.execute(sql: "UPDATE mission SET updated = ? WHERE id = ?", arguments: [time.timeIntervalSince1970, mission])
            }
            try Self.writeAct(db, .stepStart(step: step, agent: agent, model: model, tab: tab), mission: mission, at: time,
                              eventID: "step-start:\(step):\(time.timeIntervalSince1970)")
            return true
        }
    }
}
#endif
