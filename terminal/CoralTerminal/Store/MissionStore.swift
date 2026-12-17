#if MISSIONS
import Foundation
import GRDB

// Missions' store (missions-plan.md MS1.1): the records over `mission_v1` (MissionSchema.swift) and the reads the
// sidebar and board need. States are kept as their raw words here; MS1.2 types them and refuses illegal moves.

/// One mission.
struct MissionRecord: StoreRecord {
    static let databaseTableName = "mission"

    var id: String
    var projectID: String
    var title: String
    var state: String
    var shape: String
    var leadTab: String? = nil
    var leadAgent: String? = nil
    var planVersion: Int = 1
    var planHash: String? = nil
    var spendLimit: Int? = nil
    var maxAgents: Int = 1
    var landedCommit: String? = nil
    var created: Date
    var updated: Date
    var ended: Date? = nil
    /// Where an Interrupted mission resumes to (MS1.4).
    var resumeState: String? = nil
    /// MS3.1: why the shaper runs this plan as one agent, in its words (nil for a split).
    var shapeReason: String? = nil
    /// MS3.1: how many steps may work at a time (the shaper's answer, never past `maxAgents`).
    var atOnce: Int = 1
    /// MS3.6: the On its own mode it started with (a `MissionMode` raw word).
    var mode: String = "smart"
    /// MS3.6: when the person pressed Start on an Ask first mission.
    var personStart: Date? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, state, shape, created, updated, ended, mode
        case personStart = "person_start"
        case resumeState = "resume_state", shapeReason = "shape_reason", atOnce = "at_once"
        case projectID = "project_id", leadTab = "lead_tab", leadAgent = "lead_agent", planVersion = "plan_version"
        case planHash = "plan_hash", spendLimit = "spend_limit", maxAgents = "max_agents"
        case landedCommit = "landed_commit"
    }
}

/// One step of a mission.
struct MissionStepRecord: StoreRecord {
    static let databaseTableName = "mission_step"

    var id: String
    var missionID: String
    var position: Int
    var title: String
    var state: String
    /// Folders relative to the project, JSON-encoded in the row.
    var scope: [String] = []
    var agent: String? = nil
    var model: String? = nil
    var tabID: String? = nil
    var sessionID: String? = nil
    var branch: String? = nil
    var worktree: String? = nil
    var baseCommit: String? = nil
    var headCommit: String? = nil
    var planVersion: Int = 1
    var briefHash: String? = nil
    var reviewRounds: Int = 0
    var sendBacks: Int = 0
    var created: Date
    var updated: Date
    var started: Date? = nil
    var ended: Date? = nil
    /// The step it waits for (`mission_link`), when a read filled it in. Not a column: never written with the row.
    var waitsFor: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, position, title, state, scope, agent, model, branch, worktree, created, updated, started, ended
        case missionID = "mission_id", tabID = "tab_id", sessionID = "session_id", baseCommit = "base_commit"
        case headCommit = "head_commit", planVersion = "plan_version", briefHash = "brief_hash"
        case reviewRounds = "review_rounds", sendBacks = "send_backs"
    }

    static func databaseJSONEncoder(for column: String) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}

/// The record of a landing in flight (MS0.4: the lock itself is a kernel lock; this row says who holds it).
struct MissionLockRecord: StoreRecord {
    static let databaseTableName = "mission_lock"

    var repo: String
    var target: String
    var missionID: String
    var stepID: String? = nil
    var phase: String
    var base: String? = nil
    var landing: String? = nil
    var taken: Date

    enum CodingKeys: String, CodingKey {
        case repo, target, phase, base, landing, taken
        case missionID = "mission_id", stepID = "step_id"
    }
}

/// One card on a project's board (M8).
struct MissionCardRecord: StoreRecord {
    static let databaseTableName = "mission_card"

    var id: String
    var projectID: String
    var missionID: String? = nil
    var stepID: String? = nil
    var sourceID: String? = nil
    var lane: String
    var position: Double
    var title: String
    var origin: String
    var created: Date
    var updated: Date

    enum CodingKeys: String, CodingKey {
        case id, lane, position, title, origin, created, updated
        case projectID = "project_id", missionID = "mission_id", stepID = "step_id", sourceID = "source_id"
    }
}

/// What the sidebar and the board show for a mission without its steps: the row and how many steps are in each state.
struct MissionSummary: Equatable, Sendable {
    var mission: MissionRecord
    /// Step state → count.
    var steps: [String: Int]
}

extension TerminalDatabase {
    /// Every mission, newest change first, or only `project`'s, with its step counts. Two queries, whatever the count.
    func missionSummaries(project: String? = nil) throws -> [MissionSummary] {
        try writer.read { db in
            var request = MissionRecord.order(Column("updated").desc)
            if let project { request = request.filter(Column("project_id") == project) }
            let missions = try request.fetchAll(db)
            var counts: [String: [String: Int]] = [:]
            let sql = project == nil
                ? "SELECT mission_id, state, COUNT(*) FROM mission_step GROUP BY mission_id, state"
                : """
                  SELECT s.mission_id, s.state, COUNT(*) FROM mission_step s JOIN mission m ON m.id = s.mission_id
                  WHERE m.project_id = ? GROUP BY s.mission_id, s.state
                  """
            let rows = try Row.fetchCursor(db, sql: sql, arguments: project.map { [$0] } ?? [])
            while let row = try rows.next() {
                counts[row[0], default: [:]][row[1]] = row[2]
            }
            return missions.map { MissionSummary(mission: $0, steps: counts[$0.id] ?? [:]) }
        }
    }

    /// Moves a mission to `next`, if its state machine allows it from the state the row holds now (read in the same
    /// transaction, so two writers can't both move it from the same state). Returns the mission as written.
    /// With `act`, the act's journal event is written in the same transaction: the move and its event land together
    /// or not at all.
    @discardableResult
    func moveMission(_ id: String, to next: MissionState, at time: Date = Date(), act: MissionAct? = nil,
                     eventID: String = UUID().uuidString) throws -> Mission {
        let moved = try writer.write { db in
            guard var record = try MissionRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let state = try Mission(record).state.moved(to: next)
            record.state = state.rawValue
            record.updated = time
            if state.isFinal { record.ended = time }
            if case .land(_, .landed, let commit?) = act, !commit.isEmpty, record.landedCommit == nil {
                record.landedCommit = commit
            }
            try record.update(db)
            if let act { try Self.writeAct(db, act, mission: id, at: time, eventID: eventID) }
            return try Mission(record)
        }
        #if CORAL_MEMORY
        if moved.state == .landed {
            let dbRef = self
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    AgentActs.shared.scheduleMissionWorkstreamRecord(id, outcome: .landed, database: dbRef)
                }
            } else {
                Task { @MainActor in
                    AgentActs.shared.scheduleMissionWorkstreamRecord(id, outcome: .landed, database: dbRef)
                }
            }
        }
        #endif
        return moved
    }

    /// Moves a step to `next` under the same rule; its mission's `updated` moves too, so the sidebar's order follows.
    @discardableResult
    func moveStep(_ id: String, to next: StepState, at time: Date = Date(), act: MissionAct? = nil,
                  eventID: String = UUID().uuidString) throws -> MissionStep {
        try writer.write { db in
            guard var record = try MissionStepRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let state = try MissionStep(record).state.moved(to: next)
            record.state = state.rawValue
            record.updated = time
            if state == .running, record.started == nil { record.started = time }
            record.ended = state == .done || state == .failed ? time : nil
            try record.update(db)
            try db.execute(sql: "UPDATE mission SET updated = ? WHERE id = ?",
                           arguments: [time.timeIntervalSince1970, record.missionID])
            if let act { try Self.writeAct(db, act, mission: record.missionID, at: time, eventID: eventID) }
            return try MissionStep(record)
        }
    }

    /// Moves a card to `lane`, if `mover` may make that move.
    @discardableResult
    func moveCard(_ id: String, to lane: CardLane, by mover: CardLane.Mover, position: Double,
                  at time: Date = Date()) throws -> MissionCard {
        try writer.write { db in
            guard var record = try MissionCardRecord.fetchOne(db, key: id) else { throw MissionError.notFound(id) }
            let next = try MissionCard(record).lane.moved(to: lane, by: mover)
            record.lane = next.rawValue
            record.position = position
            record.updated = time
            try record.update(db)
            return try MissionCard(record)
        }
    }

    // MARK: Acts (MS1.3)

    /// Journals one act of Coral's on `mission`. False, and nothing written, when `eventID` is already there, so an
    /// act retried after a crash is kept once.
    @discardableResult
    func recordAct(_ act: MissionAct, mission: String, at time: Date = Date(),
                   eventID: String = UUID().uuidString) throws -> Bool {
        try writer.write { db in try Self.writeAct(db, act, mission: mission, at: time, eventID: eventID) }
    }

    @discardableResult
    static func writeAct(_ db: Database, _ act: MissionAct, mission: String, at time: Date, eventID: String) throws -> Bool {
        try db.execute(sql: """
            INSERT INTO agent_event (event_id, kind, time, agent, session_id, mission_id, detail)
            VALUES (?, ?, ?, 'coral', ?, ?, ?)
            ON CONFLICT(event_id) DO NOTHING
            """, arguments: [eventID, act.kind.rawValue, time.timeIntervalSince1970, "mission:" + mission, mission,
                             act.detail])
        return db.changesCount > 0
    }

    /// A mission's activity: its acts in the order they happened (`newestFirst` for the log's view, M2.6).
    func missionActivity(_ mission: String, newestFirst: Bool = false) throws -> [MissionActivity] {
        try writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT seq, time, kind, detail FROM agent_event WHERE mission_id = ?
                ORDER BY seq \(newestFirst ? "DESC" : "ASC")
                """, arguments: [mission])
            return rows.compactMap { row in
                guard let kind = AgentEventKind(rawValue: row["kind"]) else { return nil }
                return MissionActivity(seq: row["seq"], time: Date(timeIntervalSince1970: row["time"]), kind: kind,
                                       detail: row["detail"] ?? "")
            }
        }
    }

    /// A mission's steps, in plan order.
    func missionSteps(_ mission: String) throws -> [MissionStepRecord] {
        try writer.read { db in
            try MissionStepRecord.filter(Column("mission_id") == mission).order(Column("position")).fetchAll(db)
        }
    }
}
#endif
