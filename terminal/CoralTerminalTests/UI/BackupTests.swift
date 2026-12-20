import GRDB
import XCTest
@testable import CoralTerminal

/// Database backups (T1.6): one-file backups, the checkpoint, daily and before-upgrade snapshots, and the checks
/// Restore runs before it puts a file in place.
final class BackupTests: XCTestCase {
    private var root: URL!
    private var file: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BackupTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("app/terminal.sqlite")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private func fill(_ db: TerminalDatabase, projects: [String] = ["P", "Q"]) throws {
        for (i, p) in projects.enumerated() {
            try db.save(ProjectRecord(id: p, folder: "/work/\(p)", name: p, color: 0xAF52DE, pinned: false,
                                      position: i, created: t0))
            try db.save(TabRecord(id: "T-\(p)", projectID: p, groupID: nil, position: 0, title: p, kind: .shell,
                                  agentKind: nil, sessionID: nil, transcriptPath: nil, cwd: "/work", branch: nil,
                                  worktree: nil, pinned: false, created: t0, lastSeen: t0))
        }
        try db.setSetting("dark", for: "appearance.theme")
    }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// A good backup at `name` in the root, made from a filled file database.
    private func makeBackup(_ name: String = "backup.sqlite") throws -> URL {
        let db = try TerminalDatabase(fileURL: file)
        try fill(db)
        let url = root.appendingPathComponent(name)
        try db.backup(to: url)
        try db.close()
        return url
    }

    /// Opens a backup read-write to tamper with it, the way someone crafting a file would.
    private func tamper(_ url: URL, _ sql: String) throws {
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in try db.execute(sql: sql) }
        try queue.close()
    }

    // MARK: 1. backup(to:)

    func testBackupIsPrivateCompleteAndReplaces() throws {
        let db = try TerminalDatabase(fileURL: file)
        try fill(db)
        let url = root.appendingPathComponent("out/b.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try db.backup(to: url)
        XCTAssertEqual(try mode(url), 0o600)
        let copy = try TerminalDatabase(writer: DatabaseQueue(path: url.path))
        XCTAssertEqual(try copy.projects().map(\.id), ["P", "Q"])
        XCTAssertEqual(try copy.setting("appearance.theme", as: String.self), "dark")
        try copy.close()

        try db.deleteProject(id: "Q")
        try db.backup(to: url)
        let again = try TerminalDatabase(writer: DatabaseQueue(path: url.path))
        XCTAssertEqual(try again.projects().map(\.id), ["P"])
        try again.close()
        XCTAssertEqual(names(in: url.deletingLastPathComponent()), ["b.sqlite"])
    }

    func testFailedBackupLeavesNoPartialFile() throws {
        let db = try TerminalDatabase(fileURL: file)
        let folder = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A dangling link where the file should go: it doesn't "exist", so the final move runs and fails after
        // the copy was written.
        let blocked = folder.appendingPathComponent("b.sqlite")
        try FileManager.default.createSymbolicLink(atPath: blocked.path, withDestinationPath: "nowhere")
        XCTAssertThrowsError(try db.backup(to: blocked))
        XCTAssertEqual(names(in: folder), ["b.sqlite"])
        XCTAssertThrowsError(try db.backup(to: root.appendingPathComponent("missing/b.sqlite")))
    }

    // MARK: 2. checkpoint()

    func testCheckpointEmptiesTheLog() throws {
        let db = try TerminalDatabase(fileURL: file)
        try fill(db)
        let wal = URL(fileURLWithPath: file.path + "-wal")
        try db.checkpoint()
        let size = (try? FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? Int) ?? 0
        XCTAssertEqual(size, 0)
    }

    // MARK: 3. Snapshots

    func testSnapshotOncePerDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let db = try TerminalDatabase(fileURL: file)
        let first = try db.snapshotIfDue(fileURL: file, now: t0, calendar: calendar)
        XCTAssertEqual(first?.lastPathComponent, "terminal-2027-01-15.sqlite")
        XCTAssertNil(try db.snapshotIfDue(fileURL: file, now: t0.addingTimeInterval(3600), calendar: calendar))
        let folder = TerminalDatabase.snapshotsFolder(for: file)
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(try XCTUnwrap(first)), 0o600)
        XCTAssertNotNil(try db.snapshotIfDue(fileURL: file, now: t0.addingTimeInterval(86_400), calendar: calendar))
        XCTAssertEqual(names(in: folder), ["terminal-2027-01-15.sqlite", "terminal-2027-01-16.sqlite"])
    }

    func testPruneKeepsSevenNewestAndLeavesOthers() throws {
        let folder = root.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for day in 1...9 {
            let url = folder.appendingPathComponent("terminal-2026-10-0\(day).sqlite")
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(Double(day) * 86_400)],
                                                  ofItemAtPath: url.path)
        }
        try Data("n".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        let target = root.appendingPathComponent("target.sqlite")
        try Data("t".utf8).write(to: target)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("terminal-link.sqlite"),
                                                   withDestinationURL: target)
        try TerminalDatabase.pruneSnapshots(in: folder)
        XCTAssertEqual(names(in: folder), ["notes.txt"] + (3...9).map { "terminal-2026-10-0\($0).sqlite" }
                       + ["terminal-link.sqlite"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(TerminalDatabase.newestSnapshot(for: root.appendingPathComponent("terminal.sqlite")),
                       t0.addingTimeInterval(9 * 86_400))
    }

    // MARK: 4. Before an upgrade

    func testUpgradeMakesASnapshotFirst() throws {
        let fresh = try TerminalDatabase(fileURL: file)
        let folder = TerminalDatabase.snapshotsFolder(for: file)
        XCTAssertEqual(names(in: folder), [], "a fresh file needs no snapshot")
        try fill(fresh)
        try fresh.close()

        var newer = TerminalDatabase.migrator
        newer.registerMigration("v2-test") { db in
            try db.create(table: "upgrade_marker") { t in t.column("id", .integer) }
        }
        let upgraded = try TerminalDatabase(fileURL: file, migrator: newer)
        let snapshots = names(in: folder)
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertTrue(snapshots[0].hasPrefix("terminal-before-upgrade-"), snapshots[0])
        let copy = try DatabaseQueue(path: folder.appendingPathComponent(snapshots[0]).path)
        XCTAssertEqual(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM project") }, 2)
        XCTAssertEqual(try copy.read { try $0.tableExists("upgrade_marker") }, false)
        try copy.close()
        XCTAssertEqual(try upgraded.writer.read { try $0.tableExists("upgrade_marker") }, true)
        try upgraded.close()

        // Up to date: no more snapshots.
        try TerminalDatabase(fileURL: file, migrator: newer).close()
        XCTAssertEqual(names(in: folder).count, 1)
    }

    // MARK: 5. checkBackup

    func testGoodBackupPasses() throws {
        let url = try makeBackup()
        let info = try TerminalDatabase.checkBackup(at: url)
        XCTAssertEqual(info.projects, 2)
        XCTAssertEqual(info.tabs, 2)
        XCTAssertEqual(info.migrations, ["v1", "saved_prompts", "tab_restore", "closed_place", "restore_state", "shell_command", "mod_powers", "mod_denied", "mod_store", "mod_picked", "mod_sends", "mod_reserved_ids", "mod_starts", "tab_text_size", "saved_commands", "agent_lineage", "agent_started_run", "face_message_created", "mission_v1", "mission_events", "mission_resume", "mission_shape", "mission_version", "mission_mode", "mission_spend", "mission_taste", "tab_snooze", "tab_away_reason"])
        let modified = try XCTUnwrap(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        XCTAssertEqual(info.made, modified)
        // The check never writes beside the person's file.
        XCTAssertEqual(names(in: root).filter { $0.hasPrefix("backup") }, ["backup.sqlite"])
    }

    func testLiveFileWithItsLogPasses() throws {
        // A file still open (rows in its -wal), like a Time Machine copy of the folder.
        let live = try TerminalDatabase(fileURL: file)
        try fill(live, projects: ["A", "B", "C"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path + "-wal"))
        let info = try TerminalDatabase.checkBackup(at: file)
        XCTAssertEqual(info.projects, 3)
        XCTAssertEqual(info.tabs, 3)
        let target = root.appendingPathComponent("moved/terminal.sqlite")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TerminalDatabase.installBackup(file, at: target)
        try live.close()
        let moved = try TerminalDatabase(fileURL: target)
        XCTAssertEqual(try moved.projects().map(\.id), ["A", "B", "C"])
        try moved.close()
    }

    func testExtraTriggerIsRefused() throws {
        let url = try makeBackup()
        try tamper(url, "CREATE TRIGGER evil AFTER INSERT ON tab BEGIN DELETE FROM project; END")
        XCTAssertThrowsError(try TerminalDatabase.checkBackup(at: url)) { XCTAssertEqual($0 as? BackupError, .notABackup) }
    }

    func testChangedTableIsRefused() throws {
        let url = try makeBackup()
        try tamper(url, "ALTER TABLE project ADD COLUMN note TEXT")
        XCTAssertThrowsError(try TerminalDatabase.checkBackup(at: url)) { XCTAssertEqual($0 as? BackupError, .notABackup) }
        let dropped = try makeBackup("b2.sqlite")
        try tamper(dropped, "DROP TRIGGER agent_event_no_update")
        XCTAssertThrowsError(try TerminalDatabase.checkBackup(at: dropped)) {
            XCTAssertEqual($0 as? BackupError, .notABackup)
        }
    }

    func testRandomBytesAreRefused() throws {
        let url = root.appendingPathComponent("random.sqlite")
        var bytes = [UInt8](repeating: 0, count: 8192)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        try Data(bytes).write(to: url)
        XCTAssertThrowsError(try TerminalDatabase.checkBackup(at: url)) { error in
            XCTAssertTrue([.damaged, .notABackup].contains(error as? BackupError), "\(error)")
        }
    }

    func testNewerVersionIsRefused() throws {
        let url = try makeBackup()
        try tamper(url, "INSERT INTO grdb_migrations (identifier) VALUES ('v99')")
        XCTAssertThrowsError(try TerminalDatabase.checkBackup(at: url)) {
            XCTAssertEqual($0 as? BackupError, .newerVersion)
        }
    }

    func testPlainSQLiteIsRefused() throws {
        let url = root.appendingPathComponent("other.sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in try db.execute(sql: "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)") }
        try queue.close()
        XCTAssertThrowsError(try TerminalDatabase.checkBackup(at: url)) { XCTAssertEqual($0 as? BackupError, .notABackup) }
        let empty = root.appendingPathComponent("empty.sqlite")
        FileManager.default.createFile(atPath: empty.path, contents: nil)
        XCTAssertThrowsError(try TerminalDatabase.checkBackup(at: empty)) {
            XCTAssertEqual($0 as? BackupError, .notABackup)
        }
    }

    // MARK: 6. installBackup

    func testInstallBackupReplacesTheFile() throws {
        let url = try makeBackup()
        // The live file moves on after the backup, with a log beside it.
        let live = try TerminalDatabase(fileURL: file)
        try live.deleteProject(id: "P")
        try live.close()
        for suffix in ["-wal", "-shm"] { try Data("stale".utf8).write(to: URL(fileURLWithPath: file.path + suffix)) }

        try TerminalDatabase.installBackup(url, at: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + "-shm"))
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(names(in: file.deletingLastPathComponent()), ["terminal.sqlite"])
        let reopened = try TerminalDatabase(fileURL: file)
        XCTAssertEqual(try reopened.projects().map(\.id), ["P", "Q"])
        try reopened.close()
    }

    func testInstallRefusesABadFileAndChangesNothing() throws {
        let live = try TerminalDatabase(fileURL: file)
        try fill(live, projects: ["Live"])
        try live.close()
        let bad = root.appendingPathComponent("bad.sqlite")
        try Data("not a database".utf8).write(to: bad)
        XCTAssertThrowsError(try TerminalDatabase.installBackup(bad, at: file))
        XCTAssertEqual(names(in: file.deletingLastPathComponent()).filter { !$0.hasPrefix("terminal.sqlite") }, [])
        let reopened = try TerminalDatabase(fileURL: file)
        XCTAssertEqual(try reopened.projects().map(\.id), ["Live"])
        try reopened.close()
    }
}
