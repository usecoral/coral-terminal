import Foundation
import GRDB

// Missions' tables (missions-plan.md MS1.1, `mission_v1`). Registered in every build, MISSIONS or not: migrations are
// append-only and run in order, so a migration only some builds register would leave a dev database and a release one
// with different histories. Empty tables add no Missions UI or verbs; the records and the store that use them are
// under `#if MISSIONS` (MissionStore.swift).
//
// What a row may hold: titles, states, ids, paths, hashes, counts and times. Never a message body, a reply, a brief, a
// free-text answer or a secret (the `AgentJournal` rule); plans and briefs live as files (MS1.5) or in the person's
// own plan file.
extension TerminalDatabase {
    static func createMissionV1(_ db: Database) throws {
        // One mission: an ask Coral split, or a plan it runs. Its lead is a tab (which may close, so no foreign key).
        try db.create(table: "mission") { t in
            t.primaryKey("id", .text)
            t.column("project_id", .text).notNull().references("project", onDelete: .cascade)
            t.column("title", .text).notNull()
            // MissionState (MS1.2): shaping, running, paused, reviewing, ready, landing, landed, stopped, interrupted.
            t.column("state", .text).notNull()
            // split (a one-line ask Coral split) or plan (Run the plan, from the person's own file).
            t.column("shape", .text).notNull()
            t.column("lead_tab", .text)
            t.column("lead_agent", .text)
            // The card's version (M1.3 keeps the last two), and the hash of plan.md as Coral last read it.
            t.column("plan_version", .integer).notNull().defaults(to: 1)
            t.column("plan_hash", .text)
            // Per-mission limits (M6): the usage percent it may spend, and how many agents at once.
            t.column("spend_limit", .integer)
            t.column("max_agents", .integer).notNull().defaults(to: 1)
            t.column("landed_commit", .text)
            t.column("created", .double).notNull()
            t.column("updated", .double).notNull()
            t.column("ended", .double)
        }
        try db.create(index: "mission_project_updated", on: "mission", columns: ["project_id", "updated"])
        try db.create(index: "mission_state_updated", on: "mission", columns: ["state", "updated"])
        try db.create(index: "mission_updated", on: "mission", columns: ["updated"])

        // A flat step: one agent, one worktree, a declared folder scope.
        try db.create(table: "mission_step") { t in
            t.primaryKey("id", .text)
            t.column("mission_id", .text).notNull().references("mission", onDelete: .cascade)
            t.column("position", .integer).notNull()
            t.column("title", .text).notNull()
            // StepState (MS1.2): queued, running, needsYou, review, done, failed.
            t.column("state", .text).notNull()
            // The folders it may change, a JSON array of paths relative to the project.
            t.column("scope", .text).notNull().defaults(to: "[]")
            t.column("agent", .text)
            t.column("model", .text)
            t.column("tab_id", .text)
            t.column("session_id", .text)
            t.column("branch", .text)
            t.column("worktree", .text)
            t.column("base_commit", .text)
            t.column("head_commit", .text)
            // The plan version that added it, for the card's "New" mark (M1.3).
            t.column("plan_version", .integer).notNull().defaults(to: 1)
            t.column("brief_hash", .text)
            // Bounded retries: review rounds (2, then ask) and send-backs after a failed landing (1, then ask).
            t.column("review_rounds", .integer).notNull().defaults(to: 0)
            t.column("send_backs", .integer).notNull().defaults(to: 0)
            t.column("created", .double).notNull()
            t.column("updated", .double).notNull()
            t.column("started", .double)
            t.column("ended", .double)
        }
        try db.create(index: "mission_step_mission_position", on: "mission_step", columns: ["mission_id", "position"])
        try db.create(index: "mission_step_state", on: "mission_step", columns: ["state", "updated"])

        // "Waits for": at most one per step, inside its own mission, never itself.
        try db.create(table: "mission_link") { t in
            t.primaryKey("step_id", .text).references("mission_step", onDelete: .cascade)
            t.column("waits_for", .text).notNull().references("mission_step", onDelete: .cascade)
            t.check(sql: "step_id <> waits_for")
        }
        try db.create(index: "mission_link_waits_for", on: "mission_link", columns: ["waits_for"])

        // An ask for the person (a question, Land, the budget, the first cross-vendor share, a destructive command)
        // and how it was answered. The question's title and its options' labels are shown words; a typed "Other"
        // answer is not kept here (it goes into the plan file).
        try db.create(table: "mission_decision") { t in
            t.primaryKey("id", .text)
            t.column("mission_id", .text).notNull().references("mission", onDelete: .cascade)
            t.column("step_id", .text).references("mission_step", onDelete: .setNull)
            t.column("kind", .text).notNull()
            t.column("title", .text).notNull()
            // A JSON array of the option labels offered, and of the ones picked.
            t.column("options", .text).notNull().defaults(to: "[]")
            t.column("picked", .text)
            // open, answered, withdrawn (the mission moved on), expired.
            t.column("state", .text).notNull()
            // person (Mac), phone, or suggested (Use suggested answers).
            t.column("answered_by", .text)
            t.column("created", .double).notNull()
            t.column("answered", .double)
        }
        try db.create(index: "mission_decision_mission_state", on: "mission_decision", columns: ["mission_id", "state"])

        // The record of a landing in flight (MS0.4: the lock itself is a kernel lock the app holds; this row says
        // which landing holds it and how far it got, for the UI and for crash recovery). One per repo and target.
        try db.create(table: "mission_lock") { t in
            t.column("repo", .text).notNull()
            t.column("target", .text).notNull()
            t.column("mission_id", .text).notNull().references("mission", onDelete: .cascade)
            t.column("step_id", .text).references("mission_step", onDelete: .setNull)
            t.column("phase", .text).notNull()
            t.column("base", .text)
            t.column("landing", .text)
            t.column("taken", .double).notNull()
            t.primaryKey(["repo", "target"])
        }

        // Where a mission or a card came from: the person's plan file, or an issue in GitHub, Linear or Jira.
        try db.create(table: "mission_source") { t in
            t.primaryKey("id", .text)
            t.column("project_id", .text).notNull().references("project", onDelete: .cascade)
            t.column("mission_id", .text).references("mission", onDelete: .setNull)
            // planFile or issue.
            t.column("kind", .text).notNull()
            t.column("path", .text)
            t.column("file_hash", .text)
            t.column("provider", .text)
            t.column("external_id", .text)
            t.column("url", .text)
            // Threat model: an issue from someone who isn't a collaborator is never picked up on its own.
            t.column("from_collaborator", .boolean).notNull().defaults(to: false)
            t.column("created", .double).notNull()
            t.column("updated", .double).notNull()
        }
        try db.execute(sql: """
            CREATE UNIQUE INDEX mission_source_external ON mission_source(project_id, provider, external_id)
            WHERE external_id IS NOT NULL
            """)

        // A card on the project's board (M8): Backlog, To do, Now, Review, Done.
        try db.create(table: "mission_card") { t in
            t.primaryKey("id", .text)
            t.column("project_id", .text).notNull().references("project", onDelete: .cascade)
            t.column("mission_id", .text).references("mission", onDelete: .setNull)
            t.column("step_id", .text).references("mission_step", onDelete: .setNull)
            t.column("source_id", .text).references("mission_source", onDelete: .setNull)
            // backlog, todo, now, review, done.
            t.column("lane", .text).notNull()
            t.column("position", .double).notNull()
            t.column("title", .text).notNull()
            // person, agent (filed as Proposed), github, linear, jira.
            t.column("origin", .text).notNull()
            t.column("created", .double).notNull()
            t.column("updated", .double).notNull()
        }
        try db.create(index: "mission_card_project_lane", on: "mission_card", columns: ["project_id", "lane", "position"])
        try db.create(index: "mission_card_mission", on: "mission_card", columns: ["mission_id"])
    }

    /// MS1.3: which mission a journal event belongs to (Coral's mission acts; nil for every other event), read in
    /// order by the mission's activity log.
    static func createMissionEvents(_ db: Database) throws {
        try db.alter(table: "agent_event") { t in t.add(column: "mission_id", .text) }
        try db.execute(sql: """
            CREATE INDEX agent_event_mission_seq ON agent_event(mission_id, seq) WHERE mission_id IS NOT NULL
            """)
    }

    /// MS1.4: where an Interrupted mission goes back to on Resume (a MissionState word; nil unless interrupted).
    static func createMissionResume(_ db: Database) throws {
        try db.alter(table: "mission") { t in t.add(column: "resume_state", .text) }
    }

    /// MS3.1: the shaper's answer for the plan, as the card shows it. `shape_reason` is why it runs as one agent (nil
    /// for a split); `at_once` is how many of its steps may work at a time.
    static func createMissionShape(_ db: Database) throws {
        try db.alter(table: "mission") { t in
            t.add(column: "shape_reason", .text)
            t.add(column: "at_once", .integer).notNull().defaults(to: 1)
        }
        // Missions from before the shaper ran as many at once as their limit allowed (the MS3 review).
        try db.execute(sql: "UPDATE mission SET at_once = max_agents")
    }

    /// MS3.6: the On its own mode the mission started with (Settings › Missions; a later change never reaches it), and
    /// when the person pressed Start on an Ask first mission (nil: not yet, or a mode that doesn't wait).
    static func createMissionMode(_ db: Database) throws {
        try db.alter(table: "mission") { t in
            t.add(column: "mode", .text).notNull().defaults(to: "smart")
            t.add(column: "person_start", .datetime)
        }
    }

    /// MS3.7: one row per mission and vendor: the week's percent used when counting started (or since a reset), at the
    /// last read, what earlier weeks carried, and when this week resets. Only percents and a time: no usage detail.
    static func createMissionSpend(_ db: Database) throws {
        try db.create(table: "mission_spend") { t in
            t.column("mission_id", .text).notNull().references("mission", onDelete: .cascade)
            t.column("vendor", .text).notNull()
            t.column("baseline", .integer).notNull()
            t.column("last", .integer).notNull()
            t.column("carried", .integer).notNull()
            t.column("resets_at", .datetime)
            t.primaryKey(["mission_id", "vendor"])
        }
    }

    /// MS3.8: what the person showed Coral by Undo split and Edit (MissionTaste.swift): the project, the kind, the
    /// folders it is about, and for an agent change what it became. Local only; Forget in Settings › Missions erases
    /// it. No mission foreign key: a note outlives the mission it came from (closing a mission keeps the person's taste).
    static func createMissionTaste(_ db: Database) throws {
        try db.create(table: "mission_taste") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("project_id", .text).notNull()
            t.column("kind", .text).notNull()
            t.column("folders", .text).notNull()
            t.column("detail", .text)
            t.column("mission_id", .text)
            t.column("created", .double).notNull()
        }
        try db.create(index: "mission_taste_project", on: "mission_taste", columns: ["project_id"])
    }

    /// MS3.4: one row per mission, the version before its newest (M1.3 keeps the last two): its steps' plan (keys,
    /// titles, folders, agent, model, waits-for: no brief, no state), who made the newest from it, and which steps'
    /// agents that restarted or kept going.
    static func createMissionVersion(_ db: Database) throws {
        try db.create(table: "mission_version") { t in
            t.primaryKey("mission_id", .text).references("mission", onDelete: .cascade)
            t.column("number", .integer).notNull()
            t.column("steps", .text).notNull()
            t.column("by", .text).notNull()
            t.column("restarted", .text).notNull().defaults(to: "[]")
            t.column("kept", .text).notNull().defaults(to: "[]")
            t.column("created", .double).notNull()
        }
    }
}
