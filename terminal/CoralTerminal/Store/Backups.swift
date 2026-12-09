import Foundation
import GRDB

/// What a backup file holds, after it passed the checks.
struct BackupInfo: Equatable, Sendable {
    /// The file's modification date.
    var made: Date
    var projects: Int
    var tabs: Int
    /// The applied migration identifiers, in registration order.
    var migrations: [String]
}

/// Why Restore refuses a file.
enum BackupError: Error, Equatable {
    /// Not Coral Terminal's database, or one whose schema was changed (extra or edited tables, triggers, views,
    /// indexes).
    case notABackup
    /// Made by a newer Coral Terminal: it has migrations this version doesn't know.
    case newerVersion
    /// SQLite can't read it, or its integrity check fails.
    case damaged
}

/// Backups (T1.6, user 2026-10-28): a checkpoint so Time Machine copies a whole file, daily and before-upgrade
/// snapshots (the last 7 kept), and one-file backups the person keeps anywhere, checked before Restore.
extension TerminalDatabase {
    /// Snapshots live here: `snapshots/` next to the database file.
    static func snapshotsFolder(for fileURL: URL) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("snapshots", isDirectory: true)
    }

    static let keptSnapshots = 7

    /// Folds the write-ahead log back into the main file, so a Time Machine copy of the folder is whole.
    func checkpoint() throws {
        try writer.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
    }

    /// Writes a consistent copy of the whole database to `url`, owner-only. An existing file there is replaced
    /// only once the new copy is complete.
    func backup(to url: URL) throws {
        try Self.backup(writer, to: url)
    }

    /// `backup(to:)` for a writer that isn't wrapped yet: the before-upgrade snapshot copies the file before
    /// any migration runs.
    static func backup(_ writer: any DatabaseWriter, to url: URL) throws {
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        // VACUUM INTO refuses any file that exists, even an empty one, so the copy is written into a private
        // 0700 folder beside the target: nobody else can read it before it is made 0600 and moved into place.
        let scratch = folder.appendingPathComponent(".\(UUID().uuidString).sqlite-partial", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let temp = scratch.appendingPathComponent("backup.sqlite")
        try writer.writeWithoutTransaction { db in try db.execute(sql: "VACUUM INTO ?", arguments: [temp.path]) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: temp)
        } else {
            try files.moveItem(at: temp, to: url)
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Snapshots

    /// Today's snapshot (`terminal-<yyyy-MM-dd>.sqlite` in `snapshots/`) when there is none yet for `now`'s
    /// local day; nil when there already is one. Old snapshots past the last 7 go either way.
    @discardableResult
    func snapshotIfDue(fileURL: URL, now: Date = Date(), calendar: Calendar = .current) throws -> URL? {
        let folder = Self.snapshotsFolder(for: fileURL)
        try Self.prepareSnapshotsFolder(folder)
        let day = Self.stampFormatter("yyyy-MM-dd", calendar: calendar).string(from: now)
        let url = folder.appendingPathComponent("terminal-\(day).sqlite")
        var made: URL?
        if !FileManager.default.fileExists(atPath: url.path) {
            try backup(to: url)
            made = url
        }
        try Self.pruneSnapshots(in: folder)
        return made
    }

    /// Keeps the `keep` newest `terminal-*.sqlite` files by modification date and deletes the rest. Anything
    /// else in the folder, and every symlink, is left alone.
    static func pruneSnapshots(in folder: URL, keep: Int = keptSnapshots) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey]
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        var snapshots: [(url: URL, date: Date)] = []
        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix("terminal-"), name.hasSuffix(".sqlite"),
                  let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            snapshots.append((item, values.contentModificationDate ?? .distantPast))
        }
        snapshots.sort { $0.date > $1.date }
        for old in snapshots.dropFirst(max(keep, 0)) {
            try FileManager.default.removeItem(at: old.url)
        }
    }

    /// A snapshot's file for a moment: `terminal-<kind>-<yyyy-MM-dd-HHmmss>.sqlite` ("before-upgrade",
    /// "before-restore") in `snapshots/`, the folder made 0700.
    static func eventSnapshotURL(_ kind: String, fileURL: URL, now: Date = Date()) throws -> URL {
        let folder = snapshotsFolder(for: fileURL)
        try prepareSnapshotsFolder(folder)
        let stamp = stampFormatter("yyyy-MM-dd-HHmmss", calendar: .current).string(from: now)
        return folder.appendingPathComponent("terminal-\(kind)-\(stamp).sqlite")
    }

    /// The newest snapshot's date, nil when there is none.
    static func newestSnapshot(for fileURL: URL) -> Date? {
        let folder = snapshotsFolder(for: fileURL)
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        else { return nil }
        return items.compactMap { item -> Date? in
            let name = item.lastPathComponent
            guard name.hasPrefix("terminal-"), name.hasSuffix(".sqlite"),
                  let values = try? item.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true
            else { return nil }
            return values.contentModificationDate
        }.max()
    }

    private static func prepareSnapshotsFolder(_ folder: URL) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: folder.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    /// A fixed format in the POSIX locale, so file names never follow the person's language.
    private static func stampFormatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    // MARK: Restore

    /// Checks a file before Restore uses it. It must have Coral Terminal's migrations table, only migrations this
    /// version knows (else `.newerVersion`), pass `PRAGMA quick_check`, and its schema (sqlite_master rows: type,
    /// name, tbl_name, sql; excluding names starting "sqlite_") must equal, row for row, a fresh in-memory
    /// database migrated up to the same last migration. Any extra or changed table, trigger, view or index means
    /// `.notABackup`: a file someone crafted can't bring triggers of its own.
    ///
    /// The check reads a private copy (with the file's -wal when there is one, so a live or Time Machine copy
    /// counts what its log holds) in a 0700 temporary folder, through a query-only connection. SQLite never
    /// writes beside the person's file, and nothing in the file can change anything.
    static func checkBackup(at url: URL) throws -> BackupInfo {
        let made = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        var info = try withCheckedCopy(of: url) { _, info in info }
        info.made = made
        return info
    }

    /// Copies `url` (and its -wal) into a private folder, checks the copy, and hands it to `body` while it exists.
    private static func withCheckedCopy<T>(of url: URL, _ body: (URL, BackupInfo) throws -> T) throws -> T {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("coral-backup-check-\(UUID().uuidString)",
                                                                      isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let copy = scratch.appendingPathComponent("check.sqlite")
        try files.copyItem(at: url, to: copy)
        let log = URL(fileURLWithPath: url.path + "-wal")
        if files.fileExists(atPath: log.path) {
            try files.copyItem(at: log, to: URL(fileURLWithPath: copy.path + "-wal"))
        }
        return try body(copy, try check(copy))
    }

    /// The checks on a file only this process can see.
    private static func check(_ file: URL) throws -> BackupInfo {
        var configuration = Configuration()
        // Reads only. Unlike `readonly`, this still lets SQLite open a WAL file and read its log.
        configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA query_only = 1") }
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(path: file.path, configuration: configuration)
        } catch {
            throw BackupError.damaged
        }
        defer { try? queue.close() }
        let known = migrator.migrations
        let found: Set<String>?
        do {
            found = try queue.read { db -> Set<String>? in
                guard try db.tableExists("grdb_migrations") else { return nil }
                return try String.fetchSet(db, sql: "SELECT identifier FROM grdb_migrations")
            }
        } catch {
            throw BackupError.damaged
        }
        guard let applied = found else { throw BackupError.notABackup }
        if applied.contains(where: { !known.contains($0) }) { throw BackupError.newerVersion }
        // Applied must be exactly the first n known migrations, n > 0.
        let migrations = known.filter(applied.contains)
        guard let last = migrations.last, migrations == Array(known.prefix(migrations.count)) else {
            throw BackupError.notABackup
        }
        do {
            let result = try queue.read { db in try String.fetchAll(db, sql: "PRAGMA quick_check") }
            guard result == ["ok"] else { throw BackupError.damaged }
        } catch {
            throw BackupError.damaged
        }
        let reference = try DatabaseQueue()
        try migrator.migrate(reference, upTo: last)
        let theirs: [[String?]]
        do {
            theirs = try queue.read(schema)
        } catch {
            throw BackupError.damaged
        }
        guard theirs == (try reference.read(schema)) else { throw BackupError.notABackup }
        do {
            return try queue.read { db in
                BackupInfo(made: Date(), projects: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM project") ?? 0,
                           tabs: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tab") ?? 0,
                           migrations: migrations)
            }
        } catch {
            throw BackupError.damaged
        }
    }

    /// Every schema row but SQLite's own, in a fixed order.
    private static func schema(_ db: Database) throws -> [[String?]] {
        try Row.fetchAll(db, sql: """
            SELECT type, name, tbl_name, sql FROM sqlite_master
            WHERE substr(name, 1, 7) != 'sqlite_' ORDER BY type, name
            """).map { row in [row[0], row[1], row[2], row[3]] }
    }

    /// Puts a checked backup in place of `fileURL`, while no database is open on it. The backup (with its log)
    /// is checked again in a private copy, so a file changed after the first check never lands, then written as
    /// one consolidated 0600 file next to `fileURL`; `fileURL`'s -wal and -shm go and the new file replaces it
    /// atomically. The next open migrates it (with the before-upgrade snapshot).
    static func installBackup(_ url: URL, at fileURL: URL) throws {
        let files = FileManager.default
        let staged = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).sqlite-restore")
        defer { try? files.removeItem(at: staged) }
        try withCheckedCopy(of: url) { copy, _ in
            // The schema is ours by now; this connection only copies it out.
            let queue = try DatabaseQueue(path: copy.path)
            defer { try? queue.close() }
            try backup(queue, to: staged)
        }
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: fileURL.path + suffix)
            if files.fileExists(atPath: side.path) { try files.removeItem(at: side) }
        }
        if files.fileExists(atPath: fileURL.path) {
            _ = try files.replaceItemAt(fileURL, withItemAt: staged)
        } else {
            try files.moveItem(at: staged, to: fileURL)
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
