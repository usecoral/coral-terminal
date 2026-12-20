import GRDB
import XCTest
@testable import CoralTerminal

/// The terminal's database (T2.1): the schema and its migration, file permissions, the append-only journal,
/// receipts, settings, cascades and ordering.
final class TerminalDatabaseTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TerminalDatabaseTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func project(_ id: String, pinned: Bool = false, position: Int = 0) -> ProjectRecord {
        ProjectRecord(id: id, folder: "/work/\(id)", name: id, color: 0xAF52DE, pinned: pinned,
                      position: position, created: t0)
    }

    private func tab(_ id: String, project: String = "P", group: String? = nil, position: Int = 0,
                     kind: TabRecord.Kind = .agent) -> TabRecord {
        TabRecord(id: id, projectID: project, groupID: group, position: position, title: "Tab \(id)", kind: kind,
                  agentKind: kind == .agent ? AgentKind.claudeCode.rawValue : nil, sessionID: "S-\(id)",
                  transcriptPath: "/t/\(id).jsonl", cwd: "/work/\(project)", branch: "main", worktree: nil,
                  pinned: false, created: t0, lastSeen: t0.addingTimeInterval(5))
    }

    private func event(_ id: String, session: String = "S1", tab: String? = "T1", time: Date? = nil,
                       kind: AgentEventKind = .turnStarted) -> AgentEventRecord {
        AgentEventRecord(eventID: id, kind: kind, time: time ?? t0, agent: AgentKind.codex.rawValue,
                         sessionID: session, tabID: tab, detail: "{\"n\":1}")
    }

    private func posixMode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func assertAppendOnly(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard let error = error as? DatabaseError else {
            return XCTFail("not a DatabaseError: \(error)", file: file, line: line)
        }
        XCTAssertTrue(error.message?.contains("append-only") == true, "\(error)", file: file, line: line)
    }

    // MARK: 1. Schema

    func testFreshDatabaseHasEveryTableAndOnlyV1() throws {
        let db = try TerminalDatabase.inMemory()
        let tables = ["project", "tab_group", "tab", "pane", "note", "server", "closed_tab", "agent_event",
                      "notification_receipt", "setting", "saved_prompt", "mod_grant", "power_use", "mod_denied", "mod_store", "mod_picked",
                      "mod_send_key", "mod_send_off", "mod_send_agent", "mod_start_yes", "mod_start_tab",
                      "saved_command", "saved_command_offer_off", "agent_grant", "face_message"]
        try db.writer.read { db in
            for table in tables { XCTAssertTrue(try db.tableExists(table), table) }
            XCTAssertTrue(try db.triggerExists("agent_event_no_update"))
            XCTAssertTrue(try db.triggerExists("agent_event_no_delete"))
        }
        XCTAssertEqual(try db.writer.read { try TerminalDatabase.migrator.appliedMigrations($0) },
                       ["v1", "saved_prompts", "tab_restore", "closed_place", "restore_state", "shell_command", "mod_powers", "mod_denied", "mod_store", "mod_picked", "mod_sends", "mod_reserved_ids", "mod_starts", "tab_text_size", "saved_commands", "agent_lineage", "agent_started_run", "face_message_created", "mission_v1", "mission_events", "mission_resume", "mission_shape", "mission_version", "mission_mode", "mission_spend", "mission_taste", "tab_snooze", "tab_away_reason"])
    }

    /// SW (review round 2, N2): Don't allow anywhere, on the real database in a file: no row is no, a row is yes, and
    /// a database that can't answer is yes (a typed `claude` then gets no words of that mod).
    func testDeniedAnywhereIsFalseWithNoRowAndTrueOnAnError() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("denied-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        let queue = try DatabaseQueue(path: file.path)
        let db = try TerminalDatabase(writer: queue)
        XCTAssertFalse(db.isDeniedAnywhere(mod: "dad-jokes"))
        db.setDenied(true, mod: "dad-jokes", project: "/p/one")
        XCTAssertTrue(db.isDeniedAnywhere(mod: "dad-jokes"))
        XCTAssertFalse(db.isDeniedAnywhere(mod: "other"))
        db.setDenied(false, mod: "dad-jokes", project: "/p/one")
        XCTAssertFalse(db.isDeniedAnywhere(mod: "dad-jokes"))
        try queue.write { try $0.execute(sql: "DROP TABLE mod_denied") }
        XCTAssertTrue(db.isDeniedAnywhere(mod: "dad-jokes"))
    }

    /// T1.9 (Figma AC4b): Command history counts what is kept and clears it all; a secret is never kept.
    func testCommandHistoryCountsAndClears() throws {
        let db = try TerminalDatabase(writer: DatabaseQueue())
        XCTAssertEqual(try db.shellCommandCount(), 0)
        try db.addShellCommand(CommandEntry(text: "git status", folder: "/p", exit: 0, at: t0))
        try db.addShellCommand(CommandEntry(text: "npm test", folder: "/p", exit: 1, at: t0))
        try db.addShellCommand(CommandEntry(text: "export TOKEN=ghp_0123456789abcdefghijklmnopqrstuvwxyzAB", folder: "/p",
                                            exit: 0, at: t0))
        XCTAssertEqual(try db.shellCommandCount(), 2)
        try db.deleteShellCommands()
        XCTAssertEqual(try db.shellCommandCount(), 0)
        XCTAssertEqual(GeneralPage.commandsLine(0), "Nothing kept yet.")
        XCTAssertEqual(GeneralPage.commandsLine(1), "1 command kept on this Mac.")
        XCTAssertTrue(GeneralPage.commandsLine(1284).hasSuffix(" commands kept on this Mac."))
    }

    func testDatesAreStoredAsRealSeconds() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("P"))
        let row = try db.writer.read { try Row.fetchOne($0, sql: "SELECT typeof(created) AS t, created FROM project") }
        XCTAssertEqual(row?["t"] as String?, "real")
        XCTAssertEqual(row?["created"] as Double?, t0.timeIntervalSince1970)
    }

    // MARK: 2. Migration

    func testMigratingFromV1KeepsEveryRowAndDoesntRerun() throws {
        let queue = try DatabaseQueue()
        try TerminalDatabase.migrator.migrate(queue, upTo: "v1")
        try queue.write { db in
            try project("P").insert(db)
            // As v1 wrote it: the columns `tab_restore` adds aren't there yet.
            try db.execute(sql: """
                INSERT INTO tab (id, project_id, position, title, kind, agent_kind, session_id, transcript_path, cwd, \
                branch, pinned, created, last_seen) VALUES ('T1', 'P', 0, 'Tab T1', 'agent', 'claudeCode', 'S-T1', \
                '/t/T1.jsonl', '/work/P', 'main', 0, ?, ?)
                """, arguments: [t0.timeIntervalSince1970, t0.addingTimeInterval(5).timeIntervalSince1970])
            try db.execute(sql: """
                INSERT INTO agent_event (event_id, kind, time, agent, session_id) VALUES ('E1', 'turnStarted', 1, 'codex', 'S1')
                """)
            try db.execute(sql: "INSERT INTO setting (key, value) VALUES ('theme', '\"dark\"')")
        }

        let db = try TerminalDatabase(writer: queue)
        XCTAssertEqual(try db.projects(), [project("P")])
        XCTAssertEqual(try db.tabs(project: "P"), [tab("T1")])
        XCTAssertEqual(try db.events(session: "S1").map(\.eventID), ["E1"])
        XCTAssertEqual(try db.setting("theme", as: String.self), "dark")

        // Opening again runs nothing new.
        let again = try TerminalDatabase(writer: queue)
        try again.writer.read { db in
            XCTAssertEqual(try TerminalDatabase.migrator.completedMigrations(db), ["v1", "saved_prompts", "tab_restore", "closed_place", "restore_state", "shell_command", "mod_powers", "mod_denied", "mod_store", "mod_picked", "mod_sends", "mod_reserved_ids", "mod_starts", "tab_text_size", "saved_commands", "agent_lineage", "agent_started_run", "face_message_created", "mission_v1", "mission_events", "mission_resume", "mission_shape", "mission_version", "mission_mode", "mission_spend", "mission_taste", "tab_snooze", "tab_away_reason"])
            XCTAssertTrue(try db.tableExists("saved_prompt"))
            XCTAssertTrue(try TerminalDatabase.migrator.hasCompletedMigrations(db))
            XCTAssertFalse(try TerminalDatabase.migrator.hasBeenSuperseded(db))
        }
        XCTAssertEqual(try again.projects().count, 1)
    }

    // MARK: 3. File

    func testFileIsPrivateAndPersists() throws {
        let fileURL = root.appendingPathComponent("Coral Terminal/terminal.sqlite")
        do {
            let db = try TerminalDatabase(fileURL: fileURL)
            try db.save(project("P"))
        }
        XCTAssertEqual(try posixMode(fileURL.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try posixMode(fileURL), 0o600)

        let reopened = try TerminalDatabase(fileURL: fileURL)
        XCTAssertEqual(try reopened.projects(), [project("P")])
    }

    func testExistingLooseFileAndFolderAreMadePrivate() throws {
        let folder = root.appendingPathComponent("Coral Terminal")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let fileURL = folder.appendingPathComponent("terminal.sqlite")
        do {
            let db = try TerminalDatabase(fileURL: fileURL)
            try db.save(project("P"))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        let reopened = try TerminalDatabase(fileURL: fileURL)
        XCTAssertEqual(try posixMode(fileURL), 0o600)
        XCTAssertEqual(try posixMode(folder), 0o700)
        XCTAssertEqual(try reopened.projects().count, 1)
    }

    // MARK: 4 to 6. Journal

    func testDuplicateEventIsWrittenOnce() throws {
        let db = try TerminalDatabase.inMemory()
        XCTAssertTrue(try db.append(event("E1")))
        XCTAssertFalse(try db.append(event("E1")))
        let events = try db.events(session: "S1")
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.seq, 1)
        XCTAssertEqual(events.first?.eventKind, .turnStarted)
        XCTAssertEqual(events.first?.detail, "{\"n\":1}")
        XCTAssertEqual(try db.lastSeq(), 1)
    }

    func testJournalReadsBySessionAfterSeqAndByTab() throws {
        let db = try TerminalDatabase.inMemory()
        XCTAssertEqual(try db.lastSeq(), 0)
        try db.append(event("E1", session: "S1", tab: "T1"))
        try db.append(event("E2", session: "S2", tab: "T2"))
        try db.append(event("E3", session: "S1", tab: "T1"))
        XCTAssertEqual(try db.events(session: "S1").map(\.eventID), ["E1", "E3"])
        XCTAssertEqual(try db.events(session: "S1", after: 1).map(\.eventID), ["E3"])
        XCTAssertEqual(try db.events(tab: "T2").map(\.eventID), ["E2"])
        XCTAssertEqual(try db.lastSeq(), 3)
    }

    func testJournalRefusesUpdateAndDelete() throws {
        let db = try TerminalDatabase.inMemory()
        try db.append(event("E1"))
        XCTAssertThrowsError(try db.writer.write { try $0.execute(sql: "UPDATE agent_event SET kind = 'error'") }) {
            assertAppendOnly($0)
        }
        XCTAssertThrowsError(try db.writer.write { try $0.execute(sql: "DELETE FROM agent_event") }) {
            assertAppendOnly($0)
        }
        XCTAssertEqual(try db.events(session: "S1").map(\.kind), ["turnStarted"])
    }

    func testPruneRemovesOnlyOlderEventsAndPutsTheGuardBack() throws {
        let db = try TerminalDatabase.inMemory()
        try db.append(event("old1", time: t0))
        try db.append(event("old2", time: t0.addingTimeInterval(10)))
        try db.append(event("new", time: t0.addingTimeInterval(100)))
        XCTAssertEqual(try db.pruneEvents(before: t0.addingTimeInterval(50)), 2)
        XCTAssertEqual(try db.events(session: "S1").map(\.eventID), ["new"])
        XCTAssertThrowsError(try db.writer.write { try $0.execute(sql: "DELETE FROM agent_event") }) {
            assertAppendOnly($0)
        }
        try db.writer.read { db in
            XCTAssertTrue(try db.triggerExists("agent_event_no_update"))
            XCTAssertTrue(try db.triggerExists("agent_event_no_delete"))
        }
    }

    // MARK: 7. Cascades

    func testDeletingAProjectRemovesEverythingInIt() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("P"))
        try db.save(project("Q", position: 1))
        try db.save(GroupRecord(id: "G", projectID: "P", name: "API", tint: GroupTint.green.rawValue, position: 0))
        try db.save(tab("T1", group: "G"))
        try db.save(tab("T2", position: 1))
        try db.save(tab("QT", project: "Q"))
        try db.save(PaneRecord(id: "Pa", tabID: "T1", position: 0, cwd: "/work/P", hostSession: "H1"))
        try db.save(NoteRecord(id: "N", projectID: "P", tabID: "T1", text: "x", created: t0, updated: t0))
        try db.save(ServerRecord(id: "Sv", tabID: "T1", port: 3000, label: "next dev", seen: t0))
        try db.closeTab(id: "T2", at: t0)

        try db.deleteProject(id: "P")
        try db.writer.read { db in
            for table in ["tab_group", "pane", "note", "server", "closed_tab"] {
                XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)"), 0, table)
            }
        }
        XCTAssertEqual(try db.projects().map(\.id), ["Q"])
        XCTAssertEqual(try db.tabs(project: "P"), [])
        XCTAssertEqual(try db.tabs(project: "Q").map(\.id), ["QT"])
    }

    func testRecentlyClosedKeepsTabsThirtyDays() throws {
        let db = try TerminalDatabase.inMemory()
        let now = Date()
        try db.save(project("P"))
        try db.save(tab("Old"))
        try db.save(tab("New", position: 1))
        try db.closeTab(id: "Old", at: now.addingTimeInterval(-31 * 86_400))
        try db.closeTab(id: "New", at: now.addingTimeInterval(-29 * 86_400))
        XCTAssertEqual(try db.closedTabCount(), 1, "reads skip a tab closed over 30 days ago before any prune")
        XCTAssertEqual(try db.recentlyClosed(project: "P", limit: 10).map(\.id), ["New"])
        XCTAssertNil(try db.reopen(closedID: "Old"))
        XCTAssertEqual(try db.pruneRecentlyClosed(now: now), 1)
        XCTAssertEqual(try db.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM closed_tab") }, 1)
        XCTAssertEqual(try db.pruneRecentlyClosed(now: now), 0)
    }

    func testDeletingAGroupLeavesItsTabsLoose() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("P"))
        try db.save(GroupRecord(id: "G", projectID: "P", name: "API", tint: GroupTint.purple.rawValue, position: 0))
        try db.save(tab("T1", group: "G"))
        XCTAssertEqual(try db.groups(project: "P").map(\.id), ["G"])
        try db.deleteGroup(id: "G")
        XCTAssertEqual(try db.groups(project: "P"), [])
        XCTAssertEqual(try db.tabs(project: "P").map(\.groupID), [nil])
    }

    func testDeletingATabRemovesItsPanesAndServersAndUnlinksNotes() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("P"))
        try db.save(tab("T1"))
        try db.save(PaneRecord(id: "Pa2", tabID: "T1", position: 1, cwd: nil, hostSession: nil))
        try db.save(PaneRecord(id: "Pa1", tabID: "T1", position: 0, cwd: "/w", hostSession: "H"))
        try db.save(ServerRecord(id: "Sv", tabID: "T1", port: 3000, label: "web", seen: t0))
        try db.save(NoteRecord(id: "N", projectID: "P", tabID: "T1", text: "x", created: t0, updated: t0))
        XCTAssertEqual(try db.panes(tab: "T1").map(\.id), ["Pa1", "Pa2"])
        XCTAssertEqual(try db.servers(tab: "T1").map(\.port), [3000])
        XCTAssertThrowsError(try db.save(ServerRecord(id: "Sv2", tabID: "T1", port: 3000, label: "dup", seen: t0)))

        try db.deleteTab(id: "T1")
        XCTAssertEqual(try db.panes(tab: "T1"), [])
        XCTAssertEqual(try db.servers(tab: "T1"), [])
        XCTAssertEqual(try db.notes(project: "P").map(\.tabID), [nil])
        XCTAssertEqual(try db.recentlyClosed(project: "P", limit: 10), [])
    }

    // MARK: 8. Close and reopen

    func testCloseTabKeepsACopyAndReopenTakesItBack() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("P"))
        try db.save(GroupRecord(id: "G", projectID: "P", name: "API", tint: GroupTint.none.rawValue, position: 0))
        let original = tab("T1", group: "G")
        try db.save(original)
        try db.save(tab("T2", position: 1))

        try db.closeTab(id: "T1", at: t0.addingTimeInterval(60))
        try db.closeTab(id: "T2", at: t0.addingTimeInterval(120))
        XCTAssertEqual(try db.tabs(project: "P"), [])
        let closed = try db.recentlyClosed(project: "P", limit: 10)
        XCTAssertEqual(closed.map(\.id), ["T2", "T1"])
        XCTAssertEqual(closed.last, ClosedTabRecord(tab: original, closed: t0.addingTimeInterval(60)))
        XCTAssertEqual(closed.last?.groupID, "G")
        XCTAssertEqual(closed.last?.sessionID, "S-T1")
        XCTAssertEqual(try db.recentlyClosed(project: "P", limit: 1).map(\.id), ["T2"])

        XCTAssertEqual(try db.reopen(closedID: "T1"), ClosedTabRecord(tab: original, closed: t0.addingTimeInterval(60)))
        XCTAssertNil(try db.reopen(closedID: "T1"))
        XCTAssertEqual(try db.recentlyClosed(project: "P", limit: 10).map(\.id), ["T2"])

        try db.closeTab(id: "nope", at: t0)
        XCTAssertEqual(try db.recentlyClosed(project: "P", limit: 10).map(\.id), ["T2"])
    }

    func testClosingTheSameIDAgainReplacesTheOldCopy() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("P"))
        try db.save(tab("T1"))
        try db.closeTab(id: "T1", at: t0)
        try db.save(tab("T1"))
        try db.closeTab(id: "T1", at: t0.addingTimeInterval(9))
        XCTAssertEqual(try db.recentlyClosed(project: "P", limit: 10).map(\.closed), [t0.addingTimeInterval(9)])
    }

    // MARK: 9. Receipts

    func testNotificationIsReservedOnce() throws {
        let db = try TerminalDatabase.inMemory()
        XCTAssertTrue(try db.reserveNotification("S1:approval:7", at: t0))
        XCTAssertFalse(try db.reserveNotification("S1:approval:7", at: t0.addingTimeInterval(1)))
        XCTAssertTrue(try db.reserveNotification("S1:approval:8", at: t0.addingTimeInterval(100)))
        XCTAssertEqual(try db.pruneReceipts(before: t0.addingTimeInterval(50)), 1)
        XCTAssertTrue(try db.reserveNotification("S1:approval:7"))
    }

    // MARK: 10. Settings

    private enum Theme: String, Codable { case light, dark }
    private struct Font: Codable, Equatable { var name: String; var size: Double }

    func testSettingsRoundTripAndForgiveWrongTypes() throws {
        let db = try TerminalDatabase.inMemory()
        XCTAssertNil(try db.setting("missing", as: Bool.self))

        try db.setSetting(true, for: "bell")
        try db.setSetting("zsh", for: "shell")
        try db.setSetting(Theme.dark, for: "theme")
        try db.setSetting(Font(name: "SF Mono", size: 13), for: "font")
        try db.setSetting(14, for: "size")
        XCTAssertEqual(try db.setting("bell", as: Bool.self), true)
        XCTAssertEqual(try db.setting("shell", as: String.self), "zsh")
        XCTAssertEqual(try db.setting("theme", as: Theme.self), .dark)
        XCTAssertEqual(try db.setting("font", as: Font.self), Font(name: "SF Mono", size: 13))
        XCTAssertEqual(try db.setting("size", as: Int.self), 14)
        XCTAssertEqual(try db.writer.read { try String.fetchOne($0, sql: "SELECT value FROM setting WHERE key = 'font'") },
                       "{\"name\":\"SF Mono\",\"size\":13}")

        try db.setSetting(false, for: "bell")
        XCTAssertEqual(try db.setting("bell", as: Bool.self), false)

        // A value of another type, or one this version can't read, is nil, not an error.
        XCTAssertNil(try db.setting("shell", as: Bool.self))
        try db.writer.write { try $0.execute(sql: "INSERT INTO setting (key, value) VALUES ('theme2', '\"sepia\"')") }
        XCTAssertNil(try db.setting("theme2", as: Theme.self))

        XCTAssertEqual(try db.allSettingKeys(), ["bell", "font", "shell", "size", "theme", "theme2"])
        try db.setSetting(nil as Bool?, for: "bell")
        XCTAssertNil(try db.setting("bell", as: Bool.self))
        XCTAssertFalse(try db.allSettingKeys().contains("bell"))
    }

    // MARK: 11. Ordering

    func testProjectsPinnedFirstThenByPositionAndTabsByPosition() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("A", position: 0))
        try db.save(project("B", pinned: true, position: 3))
        try db.save(project("C", position: 1))
        try db.save(project("D", pinned: true, position: 1))
        XCTAssertEqual(try db.projects().map(\.id), ["D", "B", "A", "C"])

        try db.save(tab("T3", project: "A", position: 2))
        try db.save(tab("T1", project: "A", position: 0))
        try db.save(tab("T2", project: "A", position: 1, kind: .shell))
        XCTAssertEqual(try db.tabs(project: "A").map(\.id), ["T1", "T2", "T3"])
        XCTAssertNil(try db.tabs(project: "A")[1].agentKind)

        var moved = try XCTUnwrap(try db.tabs(project: "A").first)
        moved.position = 9
        try db.save(moved)
        XCTAssertEqual(try db.tabs(project: "A").map(\.id), ["T2", "T3", "T1"])
    }

    func testOneProjectPerFolder() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("A"))
        var other = project("B")
        other.folder = "/work/A"
        XCTAssertThrowsError(try db.save(other))
    }

    // MARK: 12. Checks

    func testTabKindCheckRejectsOther() throws {
        let db = try TerminalDatabase.inMemory()
        try db.save(project("P"))
        XCTAssertThrowsError(try db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO tab (id, project_id, position, title, kind, cwd, created, last_seen)
                VALUES ('T', 'P', 0, 't', 'other', '/w', 0, 0)
                """)
        })
        XCTAssertEqual(try db.tabs(project: "P"), [])
    }
}
