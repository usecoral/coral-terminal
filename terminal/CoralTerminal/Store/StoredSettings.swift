import Foundation
import GRDB

/// Settings as JSON values by key, in the `setting` table. The Settings window keeps its values here.
extension TerminalDatabase {
    /// The value for `key`. Nil when it's missing, and also when the stored JSON doesn't read as `T`: a value
    /// written by a newer version must not crash this one, so that never throws.
    func setting<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        let stored = try writer.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
        }
        guard let stored else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(stored.utf8))
    }

    /// Stores `value` as JSON for `key`. Nil deletes the key.
    func setSetting<T: Encodable>(_ value: T?, for key: String) throws {
        guard let value else {
            try writer.write { db in
                try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [key])
            }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(value), as: UTF8.self)
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO setting (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """, arguments: [key, json])
        }
    }

    /// Every stored key, sorted.
    func allSettingKeys() throws -> [String] {
        try writer.read { db in
            try String.fetchAll(db, sql: "SELECT key FROM setting ORDER BY key")
        }
    }
}
