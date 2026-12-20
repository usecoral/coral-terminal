import Foundation
import GRDB

/// Coral Terminal's database: projects, groups, tabs, the agent journal and settings (T2.1). One SQLite file,
/// migrated on open. Every public write is one transaction.
final class TerminalDatabase: Sendable {
    let writer: any DatabaseWriter

    /// The app's file: `terminal.sqlite` in `AgentGuard.appSupportFolder`.
    static var appFileURL: URL {
        AgentGuard.appSupportFolder.appendingPathComponent("terminal.sqlite")
    }

    /// Opens or creates the file (DatabasePool, WAL), folder 0700 and file 0600, and migrates it. SQLite gives
    /// the -wal and -shm files the main file's mode, so they stay private too. A file that already has data and
    /// has migrations to run is first copied to `snapshots/terminal-before-upgrade-<time>.sqlite`; if that copy
    /// fails, the file is not migrated and this throws.
    convenience init(fileURL: URL) throws {
        try self.init(fileURL: fileURL, migrator: Self.migrator)
    }

    /// `init(fileURL:)` with another migrator, so tests can stand in for a newer version.
    convenience init(fileURL: URL, migrator: DatabaseMigrator) throws {
        try Self.prepareFile(fileURL)
        let pool = try DatabasePool(path: fileURL.path)
        let needsUpgrade = try pool.read { db in
            try !migrator.hasCompletedMigrations(db) && !migrator.appliedIdentifiers(db).isEmpty
        }
        if needsUpgrade {
            let snapshot = try Self.eventSnapshotURL("before-upgrade", fileURL: fileURL)
            try Self.backup(pool, to: snapshot)
            try Self.pruneSnapshots(in: Self.snapshotsFolder(for: fileURL))
        }
        try self.init(writer: pool, migrator: migrator)
    }

    /// In memory (DatabaseQueue()), migrated. For tests and the sample.
    static func inMemory() throws -> TerminalDatabase {
        try TerminalDatabase(writer: DatabaseQueue())
    }

    /// Any writer, migrated. Tests use it to migrate a database step by step.
    init(writer: any DatabaseWriter, migrator: DatabaseMigrator = TerminalDatabase.migrator) throws {
        self.writer = writer
        try migrator.migrate(writer)
    }

    /// Closes the connections. Erase and Restore call it before they touch the file; any use afterwards throws.
    func close() throws {
        try writer.close()
    }

    /// Makes the folder 0700 and the file 0600, creating them when missing, before SQLite opens the file.
    private static func prepareFile(_ fileURL: URL) throws {
        let files = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        if !files.fileExists(atPath: folder.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        if !files.fileExists(atPath: fileURL.path) {
            guard files.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// The journal's delete guard. Kept in one place: the migration creates it and `pruneEvents` puts it back.
    static let noDeleteTriggerSQL = """
        CREATE TRIGGER agent_event_no_delete BEFORE DELETE ON agent_event \
        BEGIN SELECT RAISE(ABORT, 'agent_event is append-only'); END
        """

    /// The journal's update guard. Never dropped.
    static let noUpdateTriggerSQL = """
        CREATE TRIGGER agent_event_no_update BEFORE UPDATE ON agent_event \
        BEGIN SELECT RAISE(ABORT, 'agent_event is append-only'); END
        """

    /// Every migration in order, named: "v1", then "saved_prompts". Later migrations are appended, never edited: a
    /// shipped migration has already run on users' files. The database is never erased on a schema change.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "project") { t in
                t.primaryKey("id", .text)
                t.column("folder", .text).notNull().unique()
                t.column("name", .text).notNull()
                t.column("color", .integer).notNull()
                t.column("pinned", .boolean).notNull().defaults(to: false)
                t.column("position", .integer).notNull()
                t.column("created", .double).notNull()
            }
            try db.create(table: "tab_group") { t in
                t.primaryKey("id", .text)
                t.column("project_id", .text).notNull().indexed()
                    .references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("tint", .text).notNull()
                t.column("position", .integer).notNull()
            }
            try db.create(table: "tab") { t in
                t.primaryKey("id", .text)
                t.column("project_id", .text).notNull().indexed()
                    .references("project", onDelete: .cascade)
                t.column("group_id", .text).indexed()
                    .references("tab_group", onDelete: .setNull)
                t.column("position", .integer).notNull()
                t.column("title", .text).notNull()
                t.column("kind", .text).notNull().check(sql: "kind IN ('shell','agent')")
                t.column("agent_kind", .text)
                t.column("session_id", .text).indexed()
                t.column("transcript_path", .text)
                t.column("cwd", .text).notNull()
                t.column("branch", .text)
                t.column("worktree", .text)
                t.column("pinned", .boolean).notNull().defaults(to: false)
                t.column("created", .double).notNull()
                t.column("last_seen", .double).notNull()
            }
            try db.create(table: "pane") { t in
                t.primaryKey("id", .text)
                t.column("tab_id", .text).notNull().indexed()
                    .references("tab", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("cwd", .text)
                t.column("host_session", .text)
            }
            try db.create(table: "note") { t in
                t.primaryKey("id", .text)
                t.column("project_id", .text).notNull()
                    .references("project", onDelete: .cascade)
                t.column("tab_id", .text)
                    .references("tab", onDelete: .setNull)
                t.column("text", .text).notNull()
                t.column("created", .double).notNull()
                t.column("updated", .double).notNull()
            }
            try db.create(table: "server") { t in
                t.primaryKey("id", .text)
                t.column("tab_id", .text).notNull()
                    .references("tab", onDelete: .cascade)
                t.column("port", .integer).notNull()
                t.column("label", .text).notNull()
                t.column("seen", .double).notNull()
                t.uniqueKey(["tab_id", "port"])
            }
            try db.create(table: "closed_tab") { t in
                t.primaryKey("id", .text)
                t.column("project_id", .text).notNull()
                    .references("project", onDelete: .cascade)
                t.column("group_id", .text)
                t.column("title", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("agent_kind", .text)
                t.column("session_id", .text)
                t.column("transcript_path", .text)
                t.column("cwd", .text).notNull()
                t.column("branch", .text)
                t.column("worktree", .text)
                t.column("closed", .double).notNull().indexed()
            }
            try db.create(table: "agent_event") { t in
                t.autoIncrementedPrimaryKey("seq")
                t.column("event_id", .text).notNull().unique()
                t.column("kind", .text).notNull()
                t.column("time", .double).notNull()
                t.column("agent", .text).notNull()
                t.column("session_id", .text).notNull()
                t.column("tab_id", .text).indexed()
                t.column("subagent", .boolean).notNull().defaults(to: false)
                t.column("pending_work", .boolean).notNull().defaults(to: false)
                t.column("detail", .text)
            }
            try db.create(index: "agent_event_on_session_id_seq", on: "agent_event", columns: ["session_id", "seq"])
            try db.execute(sql: noUpdateTriggerSQL)
            try db.execute(sql: noDeleteTriggerSQL)
            try db.create(table: "notification_receipt") { t in
                t.primaryKey("key", .text)
                t.column("reserved", .double).notNull()
            }
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        // T5.12: the user's saved prompts. Plain text, never anything that looks like a key (`SecretScan`).
        migrator.registerMigration("saved_prompts") { db in
            try db.create(table: "saved_prompt") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("text", .text).notNull()
                t.column("word", .text).notNull()
                t.column("project", .text).indexed()
                t.column("project_name", .text)
                t.column("uses", .integer).notNull().defaults(to: 0)
                t.column("created", .double).notNull()
                t.column("updated", .double).notNull()
                t.column("last_used", .double)
            }
        }
        // T0.5 (reattach, with the real tabs of T2.1 to T2.3): what a tab needs to come back as it was. The name
        // its row shows ("Claude 2") and its model, shown and as the id the start used; the repo of its worktree.
        migrator.registerMigration("tab_restore") { db in
            try db.alter(table: "tab") { t in
                t.add(column: "agent_name", .text)
                t.add(column: "model", .text)
                t.add(column: "model_id", .text)
                t.add(column: "worktree_repo", .text)
            }
        }
        // T4.3: a reopened tab comes back where it was, with its name and model.
        migrator.registerMigration("closed_place") { db in
            try db.alter(table: "closed_tab") { t in
                t.add(column: "position", .integer).notNull().defaults(to: 0)
                t.add(column: "agent_name", .text)
                t.add(column: "model", .text)
                t.add(column: "model_id", .text)
                t.add(column: "worktree_repo", .text)
            }
        }
        // T4.2: an agent's last state and when it began, for Restore after restart's Last line.
        migrator.registerMigration("restore_state") { db in
            try db.alter(table: "tab") { t in
                t.add(column: "state", .text)
                t.add(column: "state_since", .double)
            }
        }
        // T1.9: the commands typed in Terminal tabs, for suggestions: Coral's own record, on this Mac only.
        migrator.registerMigration("shell_command") { db in
            try db.create(table: "shell_command") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("text", .text).notNull()
                t.column("folder", .text).notNull()
                t.column("exit", .integer)
                t.column("at", .double).notNull()
            }
        }
        // P2.4: what the person said yes to for each mod (docs/36 §12.3), and the power log (§12.4).
        migrator.registerMigration("mod_powers") { db in
            try db.create(table: "mod_grant") { t in
                t.primaryKey("id", .text)
                t.column("mod", .text).notNull().indexed()
                t.column("project", .text).notNull()
                t.column("version", .text).notNull()
                t.column("powers_hash", .text).notNull()
                t.column("programs", .text).notNull()
                t.column("granted_at", .double).notNull()
            }
            // Each power the person said yes to for a mod, in any project: a yes in another project with no new
            // power needs no card (the user, 2026-11-14).
            try db.create(table: "mod_consent") { t in
                t.column("mod", .text).notNull()
                t.column("power", .text).notNull()
                t.primaryKey(["mod", "power"])
            }
            // The projects the person took a mod's yes back from: the card asks again there.
            try db.create(table: "mod_revoked") { t in
                t.column("mod", .text).notNull()
                t.column("project", .text).notNull()
                t.primaryKey(["mod", "project"])
            }
            try db.create(table: "power_use") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("mod", .text).notNull().indexed()
                t.column("power", .text).notNull()
                t.column("summary", .text).notNull()
                t.column("outcome", .text).notNull()
                t.column("reason", .text)
                t.column("bytes", .integer).notNull()
                t.column("exit_code", .integer)
                t.column("time", .double).notNull()
            }
        }
        // P2.5: the projects where the person said Don't allow on a mod's consent card. Kept across launches, so a
        // yes from another project never carries over there; only their Ask again clears it.
        migrator.registerMigration("mod_denied") { db in
            try db.create(table: "mod_denied") { t in
                t.column("mod", .text).notNull()
                t.column("project", .text).notNull()
                t.primaryKey(["mod", "project"])
            }
        }
        // docs/39 section 4.1 (K4, Lane C): what each copy of a mod keeps with `localStorage`, by the copy's key (a
        // block's id, `_` for the mod's own). Strings only; forgotten with the mod. Back up keeps it with the rest.
        migrator.registerMigration("mod_store") { db in
            try db.create(table: "mod_store") { t in
                t.column("mod", .text).notNull()
                t.column("copy", .text).notNull()
                t.column("key", .text).notNull()
                t.column("value", .text).notNull()
                t.column("updated", .double).notNull()
                t.primaryKey(["mod", "copy", "key"])
            }
        }
        // docs/39 section 6.1 (K7, Lane E): the folders a person picked for a mod in the system picker, each read as
        // `picked:<id>`; listed in Settings › Mods and forgotten with the mod.
        migrator.registerMigration("mod_picked") { db in
            try db.create(table: "mod_picked") { t in
                t.column("mod", .text).notNull()
                t.column("id", .text).notNull()
                t.column("path", .text).notNull()
                t.column("picked_at", .double).notNull()
                t.primaryKey(["mod", "id"])
            }
        }
        // I3: what the person answered about mods' sends (`ModSendStore`): keys asked once, projects where a mod's
        // sends are off, agents a mod has written to before.
        migrator.registerMigration("mod_sends") { db in try TerminalDatabase.createModSends(db) }
        // I3: "github" and "coral" are Coral's own mods now. Whatever a folder of the person's by those names was given
        // before this build (a yes, consent, kept values, picked folders, denials, send answers) is wiped once, so
        // nothing of an old personal mod carries over to Coral's.
        migrator.registerMigration("mod_reserved_ids") { db in
            for table in ["mod_grant", "mod_consent", "mod_revoked", "mod_denied", "mod_store", "mod_picked",
                          "mod_send_key", "mod_send_off", "mod_send_agent"] where try db.tableExists(table) {
                try db.execute(sql: "DELETE FROM \(table) WHERE mod IN ('github', 'coral')")
            }
        }
        // K10: what Coral keeps of mods' starts (`ModStartStore`): the first-use yes per mod and project, with the grant
        // it was given under, and the tabs each mod started.
        migrator.registerMigration("mod_starts") { db in try TerminalDatabase.createModStarts(db) }
        // K3+++: a tab's own text size (⌘+ ⌘−), in points over Settings' size, so it comes back as it was.
        migrator.registerMigration("tab_text_size") { db in
            try db.alter(table: "tab") { t in t.add(column: "text_step", .integer) }
        }
        // T2.14: saved commands and their aliases, the offers the person said Not now to, and an index for run counts.
        migrator.registerMigration("saved_commands") { db in try TerminalDatabase.createSavedCommands(db) }
        // Agents start agents: who started a tab and with what task, the Hand off link by id, Put away saved, the
        // powers a project gave its agents, and which message went to which tab (no text, ever).
        migrator.registerMigration("agent_lineage") { db in try TerminalDatabase.createAgentLineage(db) }
        // The agent run a started tab began with, so a lead never acts on a run the person started there since.
        migrator.registerMigration("agent_started_run") { db in try TerminalDatabase.createAgentStartedRun(db) }
        // When each message to a tab was made, so `read --last` finds the newest whatever became of it.
        migrator.registerMigration("face_message_created") { db in try TerminalDatabase.createFaceMessageCreated(db) }
        // Missions (missions-plan.md MS1.1): missions, steps, waits-for, asks, the landing record, sources and board
        // cards. In every build, empty until Missions writes them (MissionSchema.swift says why).
        migrator.registerMigration("mission_v1") { db in try TerminalDatabase.createMissionV1(db) }
        // MS1.3: the journal files Coral's mission acts under their mission, for its activity log.
        migrator.registerMigration("mission_events") { db in try TerminalDatabase.createMissionEvents(db) }
        // MS1.4: where an Interrupted mission resumes to.
        migrator.registerMigration("mission_resume") { db in try TerminalDatabase.createMissionResume(db) }
        // MS3.1: the shaper's answer, for the live card and the agents-at-once hold.
        migrator.registerMigration("mission_shape") { db in try TerminalDatabase.createMissionShape(db) }
        // MS3.4: the version before the newest, for the card's marks, Show version N and Undo changes.
        migrator.registerMigration("mission_version") { db in try TerminalDatabase.createMissionVersion(db) }
        // MS3.6: each mission's On its own mode, and when the person pressed Start (Ask first).
        migrator.registerMigration("mission_mode") { db in try TerminalDatabase.createMissionMode(db) }
        // MS3.7: each mission's spend of each vendor's week.
        migrator.registerMigration("mission_spend") { db in try TerminalDatabase.createMissionSpend(db) }
        // MS3.8: what Undo split and Edit showed Coral of the person's taste.
        migrator.registerMigration("mission_taste") { db in try TerminalDatabase.createMissionTaste(db) }
        // AS9: a snoozed tab's wake time, Keep in the list, and when something last happened on the tab.
        migrator.registerMigration("tab_snooze") { db in try TerminalDatabase.createTabSnooze(db) }
        // AS9: why a tab put itself away, so its fold row still says it after a relaunch.
        migrator.registerMigration("tab_away_reason") { db in
            try db.alter(table: "tab") { t in t.add(column: "put_away_reason", .text) }
        }
        return migrator
    }
}

// MARK: Projects, groups, tabs

extension TerminalDatabase {
    /// Every project, pinned first, then by position.
    func projects() throws -> [ProjectRecord] {
        try writer.read { db in
            try ProjectRecord.order(Column("pinned").desc, Column("position").asc).fetchAll(db)
        }
    }

    /// Inserts the project, or updates the one with its id.
    func save(_ project: ProjectRecord) throws {
        try writer.write { db in try project.save(db) }
    }

    /// Deletes the project and everything in it: groups, tabs, panes, notes, servers and closed tabs.
    func deleteProject(id: String) throws {
        try writer.write { db in _ = try ProjectRecord.deleteOne(db, key: id) }
    }

    /// A project's groups by position.
    func groups(project: String) throws -> [GroupRecord] {
        try writer.read { db in
            try GroupRecord.filter(Column("project_id") == project).order(Column("position")).fetchAll(db)
        }
    }

    /// Inserts the group, or updates the one with its id.
    func save(_ group: GroupRecord) throws {
        try writer.write { db in try group.save(db) }
    }

    /// Deletes the group. Its tabs stay, loose in the project.
    func deleteGroup(id: String) throws {
        try writer.write { db in _ = try GroupRecord.deleteOne(db, key: id) }
    }

    /// A project's tabs by position, grouped or loose.
    func tabs(project: String) throws -> [TabRecord] {
        try writer.read { db in
            try TabRecord.filter(Column("project_id") == project).order(Column("position")).fetchAll(db)
        }
    }

    /// Inserts the tab, or updates the one with its id.
    func save(_ tab: TabRecord) throws {
        try writer.write { db in try tab.save(db) }
    }

    /// Deletes the tab and its panes and servers, keeping no closed copy. `closeTab` keeps one.
    func deleteTab(id: String) throws {
        try writer.write { db in _ = try TabRecord.deleteOne(db, key: id) }
    }

    /// Closes a tab: copies it into Recently closed (replacing an older copy with its id) and deletes it, in
    /// one transaction. An unknown id does nothing.
    func closeTab(id: String, at time: Date) throws {
        try writer.write { db in
            guard let tab = try TabRecord.fetchOne(db, key: id) else { return }
            try ClosedTabRecord(tab: tab, closed: time).save(db)
            _ = try TabRecord.deleteOne(db, key: id)
        }
    }

    /// A project's closed tabs, newest first.
    func recentlyClosed(project: String, limit: Int) throws -> [ClosedTabRecord] {
        try writer.read { db in
            try ClosedTabRecord.filter(Column("project_id") == project && Self.keptNow())
                .order(Column("closed").desc).limit(limit).fetchAll(db)
        }
    }

    /// Every project's closed tabs, newest first.
    func recentlyClosed(limit: Int) throws -> [ClosedTabRecord] {
        try writer.read { db in
            try ClosedTabRecord.filter(Self.keptNow()).order(Column("closed").desc).limit(limit).fetchAll(db)
        }
    }

    /// The `limit` newest closed tabs of each project, all newest first. The newest `limit` across every project are
    /// always among them, however many one busy project closed.
    func recentlyClosed(perProject limit: Int) throws -> [ClosedTabRecord] {
        try writer.read { db in
            try ClosedTabRecord.fetchAll(db, sql: """
                SELECT * FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY project_id ORDER BY closed DESC) AS place
                               FROM closed_tab WHERE closed >= ?)
                WHERE place <= ? ORDER BY closed DESC
                """, arguments: [Self.cutoff(Date()).timeIntervalSince1970, limit])
        }
    }

    /// Takes a closed tab out of Recently closed and returns it, so the caller can open it again. Nil when
    /// it isn't there.
    func reopen(closedID: String) throws -> ClosedTabRecord? {
        try writer.write { db in
            guard let closed = try ClosedTabRecord.fetchOne(db, key: closedID), closed.closed >= Self.cutoff(Date())
            else { return nil }
            _ = try ClosedTabRecord.deleteOne(db, key: closedID)
            return closed
        }
    }

    /// The id of every tab that still exists: open, or in Recently closed. What is kept on disk per tab (its pasted
    /// images, T5.7) goes once its tab is in neither.
    func knownTabIDs() throws -> Set<String> {
        try writer.read { db in
            let open = try TabRecord.select(Column("id"), as: String.self).fetchSet(db)
            return open.union(try ClosedTabRecord.select(Column("id"), as: String.self).fetchSet(db))
        }
    }

    /// How many tabs are in Recently closed, across every project.
    func closedTabCount() throws -> Int {
        try writer.read { db in try ClosedTabRecord.filter(Self.keptNow()).fetchCount(db) }
    }

    /// How long Recently closed keeps a tab (Settings › Privacy says so).
    nonisolated static let closedTabDays = 30

    private nonisolated static func cutoff(_ now: Date) -> Date {
        now.addingTimeInterval(-Double(closedTabDays) * 86_400)
    }

    /// Closed tabs still inside the window: reads skip older ones, so an app left open never shows them.
    /// Stored as seconds since 1970 (`StoreRecord`): a Date bound here would compare as text.
    private nonisolated static func keptNow(_ now: Date = Date()) -> SQLExpression {
        Column("closed") >= cutoff(now).timeIntervalSince1970
    }

    /// Deletes closed tabs older than `closedTabDays` before `now`. Returns how many it removed.
    @discardableResult
    func pruneRecentlyClosed(now: Date = Date()) throws -> Int {
        try writer.write { db in try ClosedTabRecord.filter(!Self.keptNow(now)).deleteAll(db) }
    }

    /// Empties Recently closed in every project. Returns how many it removed.
    @discardableResult
    func clearRecentlyClosed() throws -> Int {
        try writer.write { db in try ClosedTabRecord.deleteAll(db) }
    }
}

/// What Recently closed reads and takes back (T4.3), so the menus never name the database.
protocol ClosedTabs: AnyObject {
    /// The newest closed tabs of each project, all newest first.
    func recentlyClosed(perProject limit: Int) throws -> [ClosedTabRecord]
    /// Takes one out to open it again; nil when it is gone.
    func reopen(closedID: String) throws -> ClosedTabRecord?
}

extension TerminalDatabase: ClosedTabs {}

// MARK: The window's rows (T0.5)

/// One save of the window's projects, groups, tabs and panes: what to write and what went. Applied in one
/// transaction, so a crash between two writes never leaves half a move.
struct WorkspaceChange: Equatable, Sendable {
    var projects: [ProjectRecord] = []
    var groups: [GroupRecord] = []
    var tabs: [TabRecord] = []
    var panes: [PaneRecord] = []
    /// Tabs the person closed: copied into Recently closed, then deleted.
    var closedTabs: [String] = []
    var deletedPanes: [String] = []
    var deletedGroups: [String] = []
    var deletedProjects: [String] = []

    var isEmpty: Bool { self == WorkspaceChange() }
}

/// Everything the window loads at launch, read at once.
struct WorkspaceRows: Equatable, Sendable {
    var projects: [ProjectRecord] = []
    var groups: [GroupRecord] = []
    var tabs: [TabRecord] = []
    var panes: [PaneRecord] = []
}

extension TerminalDatabase {
    /// Every project (pinned first, then by position), group, tab and pane, groups and tabs by position.
    func workspaceRows() throws -> WorkspaceRows {
        try writer.read { db in
            WorkspaceRows(
                projects: try ProjectRecord.order(Column("pinned").desc, Column("position").asc).fetchAll(db),
                groups: try GroupRecord.order(Column("position")).fetchAll(db),
                tabs: try TabRecord.order(Column("position")).fetchAll(db),
                panes: try PaneRecord.order(Column("position")).fetchAll(db))
        }
    }

    /// Writes `change` in one transaction: what went first (a folder removed and added again in one change must not
    /// meet itself), then the rows, a tab's new group before the tab. `time` is when closed tabs closed.
    func apply(_ change: WorkspaceChange, at time: Date) throws {
        guard !change.isEmpty else { return }
        try writer.write { db in
            for id in change.closedTabs {
                guard let tab = try TabRecord.fetchOne(db, key: id) else { continue }
                try ClosedTabRecord(tab: tab, closed: time).save(db)
                _ = try TabRecord.deleteOne(db, key: id)
            }
            for id in change.deletedPanes { _ = try PaneRecord.deleteOne(db, key: id) }
            for id in change.deletedGroups { _ = try GroupRecord.deleteOne(db, key: id) }
            for id in change.deletedProjects { _ = try ProjectRecord.deleteOne(db, key: id) }
            for project in change.projects { try project.save(db) }
            for group in change.groups { try group.save(db) }
            for tab in change.tabs { try tab.save(db) }
            for pane in change.panes { try pane.save(db) }
        }
    }
}

// MARK: Panes, notes, servers

extension TerminalDatabase {
    /// A tab's panes by position.
    func panes(tab: String) throws -> [PaneRecord] {
        try writer.read { db in
            try PaneRecord.filter(Column("tab_id") == tab).order(Column("position")).fetchAll(db)
        }
    }

    func save(_ pane: PaneRecord) throws {
        try writer.write { db in try pane.save(db) }
    }

    func deletePane(id: String) throws {
        try writer.write { db in _ = try PaneRecord.deleteOne(db, key: id) }
    }

    /// A project's notes, oldest first.
    func notes(project: String) throws -> [NoteRecord] {
        try writer.read { db in
            try NoteRecord.filter(Column("project_id") == project).order(Column("created")).fetchAll(db)
        }
    }

    func save(_ note: NoteRecord) throws {
        try writer.write { db in try note.save(db) }
    }

    func deleteNote(id: String) throws {
        try writer.write { db in _ = try NoteRecord.deleteOne(db, key: id) }
    }

    /// A tab's servers by port.
    func servers(tab: String) throws -> [ServerRecord] {
        try writer.read { db in
            try ServerRecord.filter(Column("tab_id") == tab).order(Column("port")).fetchAll(db)
        }
    }

    func save(_ server: ServerRecord) throws {
        try writer.write { db in try server.save(db) }
    }

    func deleteServer(id: String) throws {
        try writer.write { db in _ = try ServerRecord.deleteOne(db, key: id) }
    }
}
