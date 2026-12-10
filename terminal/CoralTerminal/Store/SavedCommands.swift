import Foundation
import GRDB

/// One saved command (T2.14): a shell line kept on this Mac, for one project or for every project.
struct SavedCommandRecord: StoreRecord, Identifiable, Equatable {
    static let databaseTableName = "saved_command"

    var id: String
    var name: String
    var command: String
    /// The word typed at the prompt to run it (`bot`); nil for none.
    var alias: String?
    /// The project's folder; nil for Everywhere.
    var project: String?
    /// That project's name when it was saved, for when the project is gone.
    var projectName: String?
    /// Runs in the tab you are in (when it sits at a prompt) instead of a new tab.
    var runsHere: Bool
    var uses: Int
    var created: Date
    var updated: Date
    var lastUsed: Date?

    enum CodingKeys: String, CodingKey {
        case id, name, command, alias, project, uses, created, updated
        case projectName = "project_name"
        case runsHere = "runs_here"
        case lastUsed = "last_used"
    }

    var isEverywhere: Bool { project == nil }
}

/// Why a command wasn't saved.
enum SavedCommandError: Error, Equatable {
    case empty
    /// The name, alias or command looks like a key or token (the kind, in words).
    case looksLikeAKey(String)
    /// Not a word a shell can run: letters, digits, `_ . -`, starting with a letter or `_`.
    case badAlias
    /// Another saved command in the same place already uses this alias.
    case aliasInUse(String)
    /// The alias is a command, builtin, alias or function the shell already has.
    case aliasTaken(String)
    /// More than one line.
    case multiLine
    /// A risky command (it deletes, force-pushes…): Run asks first every time, which an alias typed at the prompt can't.
    case riskyAlias

    var words: String {
        switch self {
        case .empty: return "Give it a name and a command."
        case .looksLikeAKey(let kind): return "This looks like a \(kind). Coral doesn't save keys."
        case .badAlias: return "Use letters, digits, _ . or -, starting with a letter."
        case .aliasInUse(let name): return "\(name) already runs another saved command here."
        case .aliasTaken(let name): return "\(name) is already a command on this Mac. Pick another name."
        case .multiLine: return "One line only. Join the steps with && or ;."
        case .riskyAlias: return "Risky commands get no alias, so Run can ask first every time."
        }
    }
}

enum SavedCommands {
    /// Checks a command before it is saved. `others` are the saved commands it must not clash with; `taken` says if a
    /// word is already a command on this Mac (nil skips that check).
    static func check(_ command: SavedCommandRecord, others: [SavedCommandRecord],
                      taken: ((String) -> Bool)? = nil) throws {
        let name = command.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = command.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !line.isEmpty else { throw SavedCommandError.empty }
        for field in [command.name, command.command, command.alias ?? ""] {
            if let found = SecretScan.first(in: field) { throw SavedCommandError.looksLikeAKey(found.kind) }
        }
        if HistorySecrets.looksSecret(line) { throw SavedCommandError.looksLikeAKey("key or password") }
        // Run types the line at the prompt, where a new line would end it early.
        if line.contains(where: \.isNewline) { throw SavedCommandError.multiLine }
        guard let alias = command.alias, !alias.isEmpty else { return }
        guard CommandAliases.isValidName(alias) else { throw SavedCommandError.badAlias }
        // Typed at the prompt an alias runs at once, so a risky command keeps Run's question instead.
        if AskedCommands.danger(line) != nil { throw SavedCommandError.riskyAlias }
        let clash = others.contains { other in
            other.id != command.id && other.alias == alias && other.project == command.project
        }
        if clash { throw SavedCommandError.aliasInUse(alias) }
        if let taken, taken(alias) { throw SavedCommandError.aliasTaken(alias) }
    }

    /// The commands that show in `folder`'s project (its own, then Everywhere), each group by use then name.
    static func shown(_ all: [SavedCommandRecord], project folder: String?) -> (here: [SavedCommandRecord],
                                                                               everywhere: [SavedCommandRecord]) {
        let order: (SavedCommandRecord, SavedCommandRecord) -> Bool = {
            $0.uses != $1.uses ? $0.uses > $1.uses
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        let here = folder.map { f in all.filter { $0.project == f } } ?? []
        return (here.sorted(by: order), all.filter(\.isEverywhere).sorted(by: order))
    }

    /// The aliases the shells define.
    static func aliases(_ all: [SavedCommandRecord]) -> [CommandAliases.Alias] {
        all.compactMap { c in
            guard let alias = c.alias, !alias.isEmpty else { return nil }
            return CommandAliases.Alias(name: alias, command: c.command, projectFolder: c.project)
        }
    }

    /// A short name from a command line: `./run_bot.sh start` → "run_bot.sh start", capped at 40 characters.
    static func suggestedName(for line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.split(separator: "\n").first { text = String(first) }
        if text.hasPrefix("./") { text.removeFirst(2) }
        return text.count > 40 ? String(text.prefix(39)) + "…" : text
    }
}

extension TerminalDatabase {
    func savedCommands() throws -> [SavedCommandRecord] {
        try writer.read { db in
            try SavedCommandRecord.order(Column("uses").desc, Column("name").collating(.nocase)).fetchAll(db)
        }
    }

    /// Inserts or updates the command after `SavedCommands.check`, so no key reaches the database from any path.
    func save(_ command: SavedCommandRecord, taken: ((String) -> Bool)? = nil) throws {
        var command = command
        command.name = command.name.trimmingCharacters(in: .whitespacesAndNewlines)
        command.command = command.command.trimmingCharacters(in: .whitespacesAndNewlines)
        command.alias = command.alias?.trimmingCharacters(in: .whitespaces)
        if command.alias?.isEmpty == true { command.alias = nil }
        try SavedCommands.check(command, others: try savedCommands(), taken: taken)
        try writer.write { db in try command.save(db) }
    }

    func deleteSavedCommand(id: String) throws {
        try writer.write { db in _ = try SavedCommandRecord.deleteOne(db, key: id) }
    }

    func recordUse(ofCommand id: String, at time: Date) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE saved_command SET uses = uses + 1, last_used = ? WHERE id = ?",
                           arguments: [time.timeIntervalSince1970, id])
        }
    }

    // MARK: The offer (SC4)

    /// How many times `text` ran in `folder` or below since `since` (Coral's own record, T1.9).
    func runCount(of text: String, inProject folder: String, since: Date) throws -> Int {
        try writer.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM shell_command
                WHERE text = ? AND (folder = ? OR substr(folder, 1, length(?) + 1) = ? || '/') AND at >= ?
                """, arguments: [text, folder, folder, folder, since.timeIntervalSince1970]) ?? 0
        }
    }

    /// The newest distinct lines run in `folder` or below, newest first.
    func recentCommands(inProject folder: String, limit: Int) throws -> [String] {
        try writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT text FROM shell_command
                WHERE folder = ? OR substr(folder, 1, length(?) + 1) = ? || '/'
                GROUP BY text ORDER BY MAX(at) DESC LIMIT ?
                """, arguments: [folder, folder, folder, limit])
        }
    }

    /// The person said Not now to saving `text` in `project`: never offer it again there.
    func dismissOffer(of text: String, project: String) throws {
        try writer.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO saved_command_offer_off (text, project) VALUES (?, ?)",
                           arguments: [text, project])
        }
    }

    func offerDismissed(_ text: String, project: String) throws -> Bool {
        try writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM saved_command_offer_off WHERE text = ? AND project = ?",
                              arguments: [text, project]) ?? false
        }
    }

    static func createSavedCommands(_ db: Database) throws {
        try db.create(table: "saved_command") { t in
            t.primaryKey("id", .text)
            t.column("name", .text).notNull()
            t.column("command", .text).notNull()
            t.column("alias", .text)
            t.column("project", .text)
            t.column("project_name", .text)
            t.column("runs_here", .boolean).notNull().defaults(to: false)
            t.column("uses", .integer).notNull().defaults(to: 0)
            t.column("created", .double).notNull()
            t.column("updated", .double).notNull()
            t.column("last_used", .double)
        }
        try db.create(table: "saved_command_offer_off") { t in
            t.column("text", .text).notNull()
            t.column("project", .text).notNull()
            t.primaryKey(["text", "project"])
        }
        try db.create(index: "shell_command_text", on: "shell_command", columns: ["text", "at"])
    }
}
