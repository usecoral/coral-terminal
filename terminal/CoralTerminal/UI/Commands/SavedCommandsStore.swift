import Foundation
import Observation
import OSLog

/// Saved commands and aliases (T2.14, Figma SC1 to SC11): the person's commands, what each Terminal tab runs now, and
/// the commands each project already has. One for the app; every window reads it.
@MainActor
@Observable
final class SavedCommandsStore {
    static let shared = SavedCommandsStore()
    nonisolated private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "commands")

    private(set) var all: [SavedCommandRecord] = []
    /// What a Terminal tab's shell runs now, by tab id: the line as typed and the folder it ran in.
    private(set) var running: [String: Run] = [:]
    /// Where each tab's shell last ran something, and its last lines (newest last), for Save command….
    @ObservationIgnored private(set) var lastFolder: [String: String] = [:]
    @ObservationIgnored private(set) var recent: [String: [String]] = [:]
    /// Commands found in each project's folder (`ProjectCommands`), by folder.
    private(set) var found: [String: [ProjectCommands.Found]] = [:]
    /// Settings › Commands: offer to save a line run 3 times in a week.
    var offerOn: Bool {
        didSet { UserDefaults.standard.set(offerOn, forKey: Self.offerKey) }
    }

    struct Run: Equatable {
        var text: String
        var folder: String
    }

    @ObservationIgnored private let database: () -> TerminalDatabase?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var foundAt: [String: Date] = [:]

    static let offerKey = "commands.offer"
    static let offerShownKey = "commands.offerShownAt"

    init(database: @escaping () -> TerminalDatabase? = { TerminalSettings.shared.database }) {
        self.database = database
        offerOn = UserDefaults.standard.object(forKey: Self.offerKey) as? Bool ?? true
    }

    // MARK: Saved commands

    /// Reads them once; later reads come from saves here.
    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        reload()
        syncAliases()
    }

    private func reload() {
        do {
            all = try database()?.savedCommands() ?? []
        } catch {
            Self.log.error("Couldn't read saved commands: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Saves (new or edited) after the store's checks, and brings the shells' aliases up to date.
    func save(_ command: SavedCommandRecord) throws {
        guard let database = database() else { throw SavedCommandError.empty }
        var command = command
        command.updated = Date()
        try database.save(command, taken: { [weak self] name in self?.isTaken(name, by: command.id) ?? false })
        reload()
        syncAliases()
    }

    func delete(_ id: String) {
        try? database()?.deleteSavedCommand(id: id)
        reload()
        syncAliases()
    }

    func used(_ id: String) {
        try? database()?.recordUse(ofCommand: id, at: Date())
        reload()
    }

    /// This project's (`folder`) and Everywhere's.
    func shown(project folder: String?) -> (here: [SavedCommandRecord], everywhere: [SavedCommandRecord]) {
        SavedCommands.shown(all, project: folder)
    }

    /// Whether `command` text is already saved for `folder`'s project or Everywhere.
    func isSaved(_ text: String, project folder: String?) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.contains { c in
            guard c.project == nil || c.project == folder else { return false }
            if c.command == line { return true }
            // Typed by its alias (`bot`, `bot --dry-run`): already saved.
            guard let alias = c.alias, !alias.isEmpty else { return false }
            return line == alias || line.hasPrefix(alias + " ")
        }
    }

    /// Writes the shells' alias files off the main thread, one write at a time in order, so a quick delete then
    /// save never leaves the older set on disk.
    private func syncAliases() {
        let aliases = SavedCommands.aliases(all)
        Self.aliasWrites.async { CommandAliases.sync(aliases) }
    }

    nonisolated private static let aliasWrites = DispatchQueue(label: "app.usecoral.Terminal.command-aliases", qos: .utility)

    /// A name that is already a program on this Mac (on the app's PATH and the usual install folders). The shells
    /// check again when they define it (aliases, functions, builtins), and never shadow one.
    func isTaken(_ name: String, by id: String) -> Bool {
        if let known = takenSeen[name] { return known }
        let taken = Self.onPath(name)
        takenSeen[name] = taken
        return taken
    }

    /// `isTaken` answers, so the Save form doesn't look through every PATH folder on each key.
    @ObservationIgnored private var takenSeen: [String: Bool] = [:]

    nonisolated static func onPath(_ name: String) -> Bool {
        let home = NSHomeDirectory()
        let more = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                    home + "/.local/bin", home + "/.cargo/bin", home + "/bin", home + "/.bun/bin", home + "/.deno/bin",
                    home + "/go/bin", home + "/.npm-global/bin"]
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":" + more.joined(separator: ":")
        return path.split(separator: ":").contains { dir in
            FileManager.default.isExecutableFile(atPath: String(dir) + "/" + name)
        }
    }

    // MARK: What runs

    /// A shell said a command started (`text` in `folder`), or that it finished (nil).
    func tab(_ tab: String, runs run: Run?) {
        if running[tab] != run { running[tab] = run }
        guard let run else { return }
        lastFolder[tab] = run.folder
        let line = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        var lines = (recent[tab] ?? []).filter { $0 != line }
        lines.append(line)
        recent[tab] = Array(lines.suffix(20))
    }

    func tabClosed(_ tab: String) {
        running[tab] = nil
        lastFolder[tab] = nil
        recent[tab] = nil
    }

    /// The line a right-click on `rowText` means (Save command…): the newest line this tab ran that the row shows
    /// after its prompt, else the tab's last line.
    func line(in tab: String, rowText: String?) -> String? {
        let lines = recent[tab] ?? []
        if let row = rowText?.trimmingCharacters(in: .whitespaces), !row.isEmpty,
           let hit = lines.last(where: { row.hasSuffix($0) }) {
            return hit
        }
        return lines.last
    }

    /// A tab among `tabs` running `command` (typed out, or by its alias), first found.
    func runningTab(of command: SavedCommandRecord, among tabs: [String]) -> String? {
        tabs.first { tab in
            guard let text = running[tab]?.text.trimmingCharacters(in: .whitespaces) else { return false }
            if text == command.command { return true }
            guard let alias = command.alias, !alias.isEmpty else { return false }
            return text == alias || text.hasPrefix(alias + " ")
        }
    }

    /// Lines run lately in `folder`'s project that aren't saved yet, newest first (From history).
    func recentLines(inProject folder: String) -> [String] {
        ((try? database()?.recentCommands(inProject: folder, limit: 12)) ?? [])
            .filter { !isSaved($0, project: folder) }.prefix(8).map { $0 }
    }

    // MARK: Found in the project

    /// Reads the project's own commands again when last read over 30 s ago.
    func refreshFound(_ folder: String) {
        if let at = foundAt[folder], Date().timeIntervalSince(at) < 30 { return }
        foundAt[folder] = Date()
        Task.detached(priority: .utility) {
            let list = ProjectCommands.find(in: folder)
            await MainActor.run { if self.found[folder] != list { self.found[folder] = list } }
        }
    }

    /// Found commands not saved yet.
    func unsaved(in folder: String) -> [ProjectCommands.Found] {
        (found[folder] ?? []).filter { !isSaved($0.command, project: folder) }
    }

    // MARK: The offer (SC4)

    /// After `run` finished well in a tab of the project at `project`: how many times it ran this week when it
    /// should be offered for saving, else nil. Ran 3 times in the project within 7 days, worth saving
    /// (`worthOffering`), not saved, not said Not now to, and no offer in the last day.
    func shouldOffer(_ run: Run, project: String) async -> Int? {
        guard offerOn, let database = database() else { return nil }
        let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.worthOffering(text), !isSaved(text, project: project),
              !HistorySecrets.looksSecret(text) else { return nil }
        if let last = UserDefaults.standard.object(forKey: Self.offerShownKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 3600 { return nil }
        // Coral keeps the run a moment after it finishes (T1.9's record, off the main thread).
        try? await Task.sleep(for: .milliseconds(600))
        let since = Date().addingTimeInterval(-7 * 24 * 3600)
        return await Task.detached(priority: .utility) { () -> Int? in
            guard (try? database.offerDismissed(text, project: project)) != true else { return nil }
            let count = (try? database.runCount(of: text, inProject: project, since: since)) ?? 0
            return count >= 3 ? count : nil
        }.value
    }

    /// Agents Coral starts itself (New agent), so a saved line for them repeats what Coral has. Also their
    /// common wrappers.
    nonisolated static let agentCommands: Set<String> = [
        "claude", "codex", "opencode", "copilot", "agy", "gemini", "aider", "amp", "cursor-agent", "goose",
        "crush", "qwen", "droid", "kiro-cli", "auggie", "cline",
    ]

    /// Everyday commands that are clear and quick to type, whatever follows them.
    nonisolated static let everydayCommands: Set<String> = [
        "cd", "ls", "ll", "la", "pwd", "clear", "exit", "logout", "cat", "less", "more", "open", "code", "vim", "vi",
        "nvim", "nano", "man", "which", "echo", "history", "top", "htop", "mkdir", "rm", "rmdir", "touch", "mv", "cp",
        "y", "n", "yes", "no", "z", "source", ".", "export", "brew", "whoami", "date", "reset", "tmux",
    ]

    /// Whether a line is worth saving: retyping it costs something. Never an agent's start line (`claude -c`),
    /// an everyday command (`cd src`, `git status`), or a short line with nothing after the command (`ls`, `y`).
    /// Otherwise: a pipe, `&&` or `;`, a script by its path, or arguments and at least 12 characters.
    nonisolated static func worthOffering(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 400 else { return false }
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        // Skip leading VAR=value and the wrappers that don't change what runs.
        while let first = words.first,
              (first.contains("=") && !first.hasPrefix("=")) || ["sudo", "npx", "bunx", "pnpx", "env", "command", "exec",
                                                                 "time", "nohup"].contains(first) {
            words.removeFirst()
        }
        guard let head = words.first else { return false }
        let name = (head as NSString).lastPathComponent.lowercased()
        if agentCommands.contains(name) { return false }
        // A pipe or chain is work to retype, even from an everyday command (`cat log | grep error`).
        if ["|", "&&", "||", ";"].contains(where: { text.contains($0) }) { return true }
        if everydayCommands.contains(name) || (name == "git" && words.count <= 2) { return false }
        if head.contains("/") { return true }
        return words.count >= 2 && text.count >= 12
    }

    func offerShown() {
        UserDefaults.standard.set(Date(), forKey: Self.offerShownKey)
    }

    func notNow(_ text: String, project: String) {
        try? database()?.dismissOffer(of: text, project: project)
    }

    /// "Don't ask again" on the offer: turns the offer off (Settings › Commands turns it back on).
    func neverOffer() {
        offerOn = false
    }
}
