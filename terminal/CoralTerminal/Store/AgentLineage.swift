import Foundation
import GRDB

// Agents start agents (docs/41 §3): the powers a project gave its agents, and the log of which message went to which
// tab. Neither keeps a word anyone said: the log holds ids, times and a state, so `read --last` can match a reply.

/// One message sent to a tab, as `face_message` keeps it: never its text.
struct FaceMessage: Equatable, Sendable {
    var id: String
    var session: String?
    var typed: Date?
    /// "held", "typed", "unconfirmed", "failed", "expired", "declined", "dropped" (held when its window went).
    var state: String
    var created: Date?
}

extension TerminalDatabase {
    /// The power an agent needs to start other agent tabs in a project.
    nonisolated static let agentStartsPower = "agents.start"

    /// Messages older than this are dropped with the rest of the pruning.
    nonisolated static let faceMessageDays = 30

    // MARK: Grants

    /// The person allowed `power` for the agents of `project`. Asking again keeps the first time.
    func grant(project: String, power: String, at time: Date = Date()) {
        // A write that fails leaves no grant, which is the safe side.
        try? writer.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO agent_grant (project_id, power, granted) VALUES (?, ?, ?)",
                           arguments: [project, power, time.timeIntervalSince1970])
        }
    }

    /// Takes the power back.
    func revoke(project: String, power: String) {
        try? writer.write { db in
            try db.execute(sql: "DELETE FROM agent_grant WHERE project_id = ? AND power = ?", arguments: [project, power])
        }
    }

    /// Whether the project gave its agents `power`. A database that can't answer says no: a power is never assumed.
    func isGranted(project: String, power: String) -> Bool {
        (try? writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM agent_grant WHERE project_id = ? AND power = ?",
                              arguments: [project, power])
        }) ?? false
    }

    /// Every grant, oldest first.
    func grants() -> [(project: String, power: String, granted: Date)] {
        (try? writer.read { db in
            try Row.fetchAll(db, sql: "SELECT project_id, power, granted FROM agent_grant ORDER BY granted, project_id, power")
                .map { (project: $0["project_id"], power: $0["power"], granted: Date(timeIntervalSince1970: $0["granted"])) }
        }) ?? []
    }

    // MARK: Messages sent to a tab

    /// Notes that a message went to `to`, made at `created`. `id` is the caller's own, so a retry writes one row. Never
    /// the text.
    func recordFaceMessage(id: String, from: String?, to: String, session: String?, typed: Date?, state: String,
                           created: Date = Date()) {
        try? writer.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO face_message (id, from_tab, to_tab, session_id, typed, state, created)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [id, from, to, session, typed?.timeIntervalSince1970, state, created.timeIntervalSince1970])
        }
    }

    /// Moves a message on: when it was typed, and its state ("queued", "typed", "answered"...).
    func updateFaceMessage(id: String, typed: Date?, state: String) {
        try? writer.write { db in
            try db.execute(sql: "UPDATE face_message SET typed = ?, state = ? WHERE id = ?",
                           arguments: [typed?.timeIntervalSince1970, state, id])
        }
    }

    /// The newest message sent to `to`, by when it was made (`faceMessages`).
    func lastFaceMessage(to: String) -> (id: String, session: String?, typed: Date?, state: String)? {
        faceMessages(to: to, limit: 1).first.map { (id: $0.id, session: $0.session, typed: $0.typed, state: $0.state) }
    }

    /// The messages sent to `to`, newest first by when each was made (a row from before `created` was kept goes last,
    /// newest written first).
    func faceMessages(to: String, limit: Int = 20) -> [FaceMessage] {
        (try? writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, session_id, typed, state, created FROM face_message WHERE to_tab = ?
                ORDER BY created IS NULL, created DESC, rowid DESC LIMIT ?
                """, arguments: [to, limit]).map { row in
                let typed: Double? = row["typed"]
                let created: Double? = row["created"]
                return FaceMessage(id: row["id"], session: row["session_id"], typed: typed.map(Date.init(timeIntervalSince1970:)),
                                   state: row["state"], created: created.map(Date.init(timeIntervalSince1970:)))
            }
        }) ?? []
    }

    /// Marks "dropped" every message still held that was made before `opened` (the workspace window's open): only a
    /// window's own queue types a held message, and that queue went with the window, on a quit, crash or close. Never
    /// typed again: Coral doesn't type a lead's words into a tab after a restart. Returns how many.
    @discardableResult
    func dropHeldFaceMessages(before opened: Date) throws -> Int {
        try writer.write { db in
            try db.execute(sql: "UPDATE face_message SET state = 'dropped' WHERE state = 'held' AND COALESCE(created, 0) < ?",
                           arguments: [opened.timeIntervalSince1970])
            return db.changesCount
        }
    }

    /// Drops messages typed more than `faceMessageDays` before `now`. Returns how many went.
    @discardableResult
    func pruneFaceMessages(now: Date = Date()) throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(Self.faceMessageDays) * 86_400).timeIntervalSince1970
        return try writer.write { db in
            // Every row by when it was made, held, failed and expired ones too; a row from before `created` by when it
            // was typed, or at once when it never was.
            try db.execute(sql: "DELETE FROM face_message WHERE COALESCE(created, typed, 0) < ?", arguments: [cutoff])
            return db.changesCount
        }
    }

    // MARK: Migration

    /// When each message row was made, so the newest is known whatever became of it (`face_message_created`).
    static func createFaceMessageCreated(_ db: Database) throws {
        try db.alter(table: "face_message") { t in t.add(column: "created", .double) }
        try db.create(index: "face_message_to_created", on: "face_message", columns: ["to_tab", "created"])
    }

    /// AS9 (`tab_snooze`, after `mission_taste`).
    static func createTabSnooze(_ db: Database) throws {
        try db.alter(table: "tab") { t in
            t.add(column: "snoozed_until", .double)
            t.add(column: "keep_in_list", .integer).notNull().defaults(to: 0)
            t.add(column: "last_active", .double)
        }
    }

    /// The run a started tab began with: the lead acts only on that run (`agent_started_run`, after `agent_lineage`).
    static func createAgentStartedRun(_ db: Database) throws {
        try db.alter(table: "tab") { t in t.add(column: "started_run", .text) }
    }

    static func createAgentLineage(_ db: Database) throws {
        try db.alter(table: "tab") { t in
            t.add(column: "started_by", .text)
            t.add(column: "started_task", .text)
            t.add(column: "continued_from", .text)
            t.add(column: "put_away_at", .double)
        }
        try db.alter(table: "closed_tab") { t in
            t.add(column: "started_by", .text)
            t.add(column: "started_task", .text)
        }
        try db.create(table: "agent_grant") { t in
            t.column("project_id", .text).notNull().references("project", onDelete: .cascade)
            t.column("power", .text).notNull()
            t.column("granted", .double).notNull()
            t.primaryKey(["project_id", "power"])
        }
        try db.create(table: "face_message") { t in
            t.primaryKey("id", .text)
            t.column("from_tab", .text)
            t.column("to_tab", .text).notNull()
            t.column("session_id", .text)
            t.column("typed", .double)
            t.column("state", .text).notNull()
        }
        try db.create(index: "face_message_to_typed", on: "face_message", columns: ["to_tab", "typed"])
    }
}
