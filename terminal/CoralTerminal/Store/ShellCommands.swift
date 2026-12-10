import Foundation
import GRDB

/// One command typed at a shell prompt in a Terminal tab (T1.9), as the shell integration reported it. Never one that
/// looks like a key or token (`HistorySecrets`): the store refuses those whatever called it.
struct ShellCommandRecord: StoreRecord {
    static let databaseTableName = "shell_command"

    var id: Int64?
    var text: String
    var folder: String
    var exit: Int32?
    var at: Date

    var entry: CommandEntry { CommandEntry(text: text, folder: folder, exit: exit, at: at) }

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension TerminalDatabase {
    /// The most commands kept; older ones go as new ones come.
    static let shellCommandLimit = 10_000

    /// The newest `limit` commands, oldest first.
    func shellCommands(limit: Int = shellCommandLimit) throws -> [CommandEntry] {
        try writer.read { db in
            try ShellCommandRecord.order(Column("id").desc).limit(limit).fetchAll(db).reversed().map(\.entry)
        }
    }

    /// Keeps `entry` unless it looks like a key or token; drops the oldest past the limit.
    func addShellCommand(_ entry: CommandEntry) throws {
        guard !HistorySecrets.looksSecret(entry.text), !HistorySecrets.looksSecret(entry.folder) else { return }
        try writer.write { db in
            var record = ShellCommandRecord(id: nil, text: entry.text, folder: entry.folder, exit: entry.exit, at: entry.at)
            try record.insert(db)
            if let id = record.id, id > Int64(Self.shellCommandLimit), id % 100 == 0 {
                try ShellCommandRecord.filter(Column("id") <= id - Int64(Self.shellCommandLimit)).deleteAll(db)
            }
        }
    }

    /// Forgets every command (Settings, and Erase all).
    /// How many commands are kept (Settings › General › Command history).
    func shellCommandCount() throws -> Int {
        try writer.read { db in try ShellCommandRecord.fetchCount(db) }
    }

    func deleteShellCommands() throws {
        try writer.write { db in _ = try ShellCommandRecord.deleteAll(db) }
    }
}
