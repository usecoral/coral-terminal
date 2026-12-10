import Foundation
import GRDB

/// One saved prompt (T5.12): Coral's own, kept on this Mac as plain text. `{ }` words in `text` are blanks.
struct SavedPromptRecord: StoreRecord, Identifiable {
    static let databaseTableName = "saved_prompt"

    var id: String
    var name: String
    var text: String
    /// The `/` word without its slash: "review-merge".
    var word: String
    /// The project it belongs to (its folder, or its id for a project with no folder); nil for every project.
    var project: String?
    /// That project's name when it was saved, for when the project is gone.
    var projectName: String?
    var uses: Int
    var created: Date
    var updated: Date
    var lastUsed: Date?

    enum CodingKeys: String, CodingKey {
        case id, name, text, word, project, uses, created, updated
        case projectName = "project_name"
        case lastUsed = "last_used"
    }
}

/// Why a prompt wasn't saved.
enum SavedPromptError: Error, Equatable {
    /// The name or text looks like a key or token. The store refuses it whatever the UI showed.
    case looksLikeAKey(String)
    case empty
}

extension TerminalDatabase {
    /// Every saved prompt, most used first, then by name.
    func savedPrompts() throws -> [SavedPromptRecord] {
        try writer.read { db in
            try SavedPromptRecord.order(Column("uses").desc, Column("name").collating(.nocase))
                .fetchAll(db)
        }
    }

    /// Inserts or updates the prompt. Refuses an empty one and anything that looks like a key (`SecretScan`), so
    /// no key reaches the file from any path.
    func save(_ prompt: SavedPromptRecord) throws {
        let name = prompt.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !text.isEmpty, !prompt.word.isEmpty else { throw SavedPromptError.empty }
        for field in [prompt.name, prompt.text, prompt.word] {
            if let found = SecretScan.first(in: field) { throw SavedPromptError.looksLikeAKey(found.kind) }
        }
        try writer.write { db in try prompt.save(db) }
    }

    func deleteSavedPrompt(id: String) throws {
        try writer.write { db in _ = try SavedPromptRecord.deleteOne(db, key: id) }
    }

    /// Counts one use of the prompt (put in the box or sent).
    func recordUse(ofPrompt id: String, at time: Date) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE saved_prompt SET uses = uses + 1, last_used = ? WHERE id = ?",
                           arguments: [time.timeIntervalSince1970, id])
        }
    }
}
