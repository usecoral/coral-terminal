import Foundation
import SQLite3

/// agy's own title for a conversation ("Nano Banana Parallax Site"), which it writes early in the first turn to
/// `~/.gemini/antigravity-cli/conversation_summaries.db` (`conversation_summaries.title`, keyed by conversation id).
/// The transcript has no title line, so this is where a tab's name comes from. Opened read-only, never written.
public enum AntigravityTitles {
    /// The title for the conversation whose transcript is at `path`
    /// (`<agy home>/brain/<conversation>/.system_generated/logs/transcript_full.jsonl`). Nil when the path isn't
    /// an agy transcript, the database can't be read, or agy hasn't titled it yet (an empty title).
    public static func title(transcriptAt path: String) -> String? {
        guard let (home, id) = conversation(transcriptAt: path) else { return nil }
        return title(id: id, database: home + "/conversation_summaries.db")
    }

    /// agy's home and the conversation id from a transcript path.
    static func conversation(transcriptAt path: String) -> (home: String, id: String)? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let brain = parts.lastIndex(of: "brain"), brain > 0, brain + 1 < parts.count,
              parts[(brain + 2)...].first == ".system_generated" else { return nil }
        let id = parts[brain + 1]
        guard !id.isEmpty, id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return (parts[..<brain].joined(separator: "/"), id)
    }

    static func title(id: String, database: String) -> String? {
        guard FileManager.default.fileExists(atPath: database) else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            return nil
        }
        sqlite3_busy_timeout(db, 200)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT title FROM conversation_summaries WHERE conversation_id = ?1 LIMIT 1",
                                 -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW,
              let text = sqlite3_column_text(statement, 0) else { return nil }
        let title = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}
