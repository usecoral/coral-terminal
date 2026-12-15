import Foundation
import GRDB

/// What happened in an agent session, as the journal records it.
enum AgentEventKind: String, Codable, Sendable, CaseIterable {
    case sessionStarted, sessionEnded, turnStarted, turnCompleted,
         childSpawned, childCompleted, childFailed,
         approvalRequested, questionRequested, planRequested,
         error, stateChanged, idleObserved, attentionResolved, messagePublished
    /// AS1 (docs/41 §2.5): an agent in a tab acted on other tabs through the face. The detail holds tab ids, byte counts
    /// and the outcome, never a word of a task, message or reply.
    case faceStart = "face.start", faceSend = "face.send", faceRead = "face.read", faceStop = "face.stop",
         faceList = "face.list", faceGroup = "face.group", faceMission = "face.mission", facePreview = "face.preview"
    /// Missions (missions-plan.md MS1.3): Coral's own acts on a mission, one event each, filed under the mission
    /// (`agent_event.mission_id`). The detail holds ids, words Coral chose, counts and times (`MissionAct`), never a
    /// word of a task, plan, brief, message or answer.
    case missionSplit = "mission.split", missionStepStart = "mission.stepStart", missionReview = "mission.review",
         missionDecision = "mission.decision", missionLock = "mission.lock", missionCheck = "mission.check",
         missionLand = "mission.land", missionPause = "mission.pause", missionInterrupt = "mission.interrupt",
         missionResume = "mission.resume", missionStop = "mission.stop", missionEdit = "mission.edit"
}

/// The agent journal: append only, read by session or tab, pruned by age. And notification receipts, so
/// one alert is never shown twice.
extension TerminalDatabase {
    /// How long events are kept: as long as Recently closed. The hourly upkeep prunes older ones.
    static let journalMaxAge = Double(closedTabDays) * 86_400

    /// Writes one event. False, and nothing written, when its `eventID` is already there: hooks that fire
    /// twice are normal, so a duplicate never throws. The database picks `seq`; the given one is ignored.
    @discardableResult
    func append(_ event: AgentEventRecord) throws -> Bool {
        try writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO agent_event (event_id, kind, time, agent, session_id, tab_id, subagent, pending_work, detail)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(event_id) DO NOTHING
                    """,
                arguments: [event.eventID, event.kind, event.time.timeIntervalSince1970, event.agent,
                            event.sessionID, event.tabID, event.subagent, event.pendingWork, event.detail])
            return db.changesCount > 0
        }
    }

    /// A session's events after `seq`, oldest first.
    func events(session: String, after seq: Int64 = 0) throws -> [AgentEventRecord] {
        try writer.read { db in
            try AgentEventRecord.filter(Column("session_id") == session && Column("seq") > seq)
                .order(Column("seq")).fetchAll(db)
        }
    }

    /// A tab's events, oldest first.
    func events(tab: String) throws -> [AgentEventRecord] {
        try writer.read { db in
            try AgentEventRecord.filter(Column("tab_id") == tab).order(Column("seq")).fetchAll(db)
        }
    }

    /// The newest event's `seq`; 0 when the journal is empty.
    func lastSeq() throws -> Int64 {
        try writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM agent_event") ?? 0
        }
    }

    /// Deletes events older than `time` and returns how many. The delete guard is lifted and put back inside
    /// the same transaction, so if anything fails the guard is still there. The update guard is never lifted.
    /// A mission's events stay as long as the mission does (its activity log, MS9); they go with it after that.
    func pruneEvents(before time: Date) throws -> Int {
        try writer.write { db in
            try db.execute(sql: "DROP TRIGGER agent_event_no_delete")
            try db.execute(sql: """
                DELETE FROM agent_event WHERE time < ?
                AND (mission_id IS NULL OR mission_id NOT IN (SELECT id FROM mission))
                """, arguments: [time.timeIntervalSince1970])
            let count = db.changesCount
            try db.execute(sql: Self.noDeleteTriggerSQL)
            return count
        }
    }

    /// Claims the right to show the alert for `key`. True only the first time. Call it BEFORE showing the
    /// alert and show it only on true: a crash between the two can lose an alert, but never shows one twice.
    func reserveNotification(_ key: String, at time: Date = Date()) throws -> Bool {
        try writer.write { db in
            try db.execute(sql: "INSERT INTO notification_receipt (key, reserved) VALUES (?, ?) ON CONFLICT(key) DO NOTHING",
                           arguments: [key, time.timeIntervalSince1970])
            return db.changesCount > 0
        }
    }

    /// Deletes receipts reserved before `time` and returns how many.
    func pruneReceipts(before time: Date) throws -> Int {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM notification_receipt WHERE reserved < ?",
                           arguments: [time.timeIntervalSince1970])
            return db.changesCount
        }
    }
}
