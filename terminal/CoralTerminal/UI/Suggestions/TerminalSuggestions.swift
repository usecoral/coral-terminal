import Foundation
import Observation
import OSLog
import TerminalKit

/// T1.9: command suggestions in Terminal tabs. The session host says what each shell at a prompt shows (`ShellEvent`);
/// this keeps Coral's own record of the commands (`shell_command`), reads each shell's own history file, picks the
/// grey ending (`CommandSuggester`) and hands it to the tab's surface, which draws it and takes the accept key.
/// Everything stays on this Mac: no network, no model.
@MainActor
final class TerminalSuggestions {
    static let shared = TerminalSuggestions()
    nonisolated private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "suggestions")

    /// What one session's shell said about itself, and the command it runs.
    private struct Shell {
        var fields: [String: String] = [:]
        var running: CommandEntry?
        var line: ShellLine?
        /// Where the line last showed, so a suggestion can come once the history is read.
        weak var surface: SurfaceView?
        var project: String?
    }

    private var shells: [UUID: Shell] = [:]
    /// Coral's own record, oldest first; nil until read.
    private var own: [CommandEntry]?
    private var reading = false
    /// Each history file's commands, by path, with when it was last read and the file's date then.
    private var files: [String: (checked: Date, modified: Date?, commands: [String])] = [:]
    private var fileReads: Set<String> = []
    /// How often a history file is looked at again.
    private static let fileRecheck: TimeInterval = 30

    private let settings: TerminalSettings
    private let database: () -> TerminalDatabase?

    init(settings: TerminalSettings = .shared, database: @escaping () -> TerminalDatabase? = { TerminalSettings.shared.database }) {
        self.settings = settings
        self.database = database
    }

    /// One event from the host for the shell shown by `surface` (nil: no window shows it now; the record still grows),
    /// in the tab of a project whose folder is `project`.
    func handle(_ event: ShellEvent, surface: SurfaceView?, project: String?) {
        var shell = shells[event.session] ?? Shell()
        defer { shells[event.session] = shell }
        // Read early, so the first line typed already has it.
        _ = ownCommands()
        shell.surface = surface
        shell.project = project
        switch event.kind {
        case .report(let fields):
            // A full report names the shell; a short one (the keymap) adds to it.
            if fields[ShellReport.shell] != nil {
                shell.fields = fields
                if let path = fields[ShellReport.historyFile], let kind = fields[ShellReport.shell] {
                    readHistoryFile(path, shell: kind)
                }
            } else {
                shell.fields.merge(fields) { _, new in new }
            }
            if fields[ShellReport.keymap] == "vicmd" { surface?.showSuggestion(nil) }
            if let theirs = fields[ShellReport.autosuggest], !theirs.isEmpty, ShellGreyText.shared.found != theirs {
                ShellGreyText.shared.found = theirs
            }
        case .command(let folder, let text):
            if let unfinished = shell.running { keep(unfinished) }
            shell.running = CommandEntry(text: text, folder: folder, exit: nil, at: Date())
            shell.line = nil
            surface?.hideChoices()
            surface?.showSuggestion(nil)
        case .finished(let exit):
            if var ran = shell.running {
                ran.exit = exit
                keep(ran)
            }
            shell.running = nil
        case .away:
            shell.line = nil
            surface?.hideChoices()
            surface?.showSuggestion(nil)
        case .line(let line):
            // The line changed under an open Tab list: its choices were for the old one.
            if shell.line != line { surface?.hideChoices() }
            shell.line = line
            surface?.showSuggestion(suggestion(for: line, shell: shell, project: project))
        case .choices(let choices):
            // Shown even if "Show choices on Tab" just went off: zsh hears it at its next prompt. zsh shows nothing of
            // its own once it sent them, so when this window can't show them it gets its own Tab back (pick 0).
            let shown = surface?.showChoices(ShownChoices(session: event.session, list: choices.list, items: choices.items,
                                                          column: choices.column, row: choices.row)) ?? false
            if !shown { AgentLink.shared?.pick(ShellPickRequest(session: event.session, list: choices.list, index: 0)) }
        }
    }

    /// Whether the session's shell sits at its prompt with nothing typed and nothing running: the host has seen its
    /// integration, no command started since the last prompt, and the line at the prompt is empty.
    func atEmptyPrompt(_ session: UUID) -> Bool {
        guard let shell = shells[session], shell.fields[ShellReport.shell] != nil, shell.running == nil,
              let line = shell.line else { return false }
        return line.text.isEmpty
    }

    /// The session ended: what it said goes too.
    func forget(_ session: UUID) {
        shells[session] = nil
    }

    /// Forgets Coral's own record (Settings › General › Command history, Figma AC4b). The shell's own history file
    /// stays; Erase all deletes the record with the database.
    func clearHistory() throws {
        try database()?.deleteShellCommands()
        own = []
    }

    // MARK: Picking

    /// Shows again what each shell at a prompt would get now: after the history is read, or a setting changed.
    func refresh() {
        for shell in shells.values {
            guard let line = shell.line, let surface = shell.surface else { continue }
            surface.showSuggestion(suggestion(for: line, shell: shell, project: shell.project))
        }
    }

    private func suggestion(for line: ShellLine, shell: Shell, project: String?) -> ShownSuggestion? {
        guard settings.suggestAsYouType, line.atEnd, !line.text.isEmpty else { return nil }
        // The shell's own grey text keeps the line unless the person picked Coral's (its script pauses theirs).
        if let theirs = shell.fields[ShellReport.autosuggest], !theirs.isEmpty, settings.suggestGreyFrom == .theirs {
            return nil
        }
        if shell.fields[ShellReport.keymap] == "vicmd" { return nil }
        guard let own = ownCommands() else { return nil }
        let historyPath = shell.fields[ShellReport.historyFile] ?? ""
        let place = CommandSuggester.place(folder: shell.fields[ShellReport.folder], project: project)
        guard let whole = CommandSuggester.suggest(typed: line.text, place: place, own: own,
                                                   shellHistory: files[historyPath]?.commands ?? []) else { return nil }
        let rest = String(whole.dropFirst(line.text.count))
        guard SuggestionKeys.isTypeable(rest), !SuggestionKeys.hasWide(rest) else { return nil }
        return ShownSuggestion(prompt: line.prompt, typed: line.text, rest: rest, column: line.column, row: line.row)
    }

    // MARK: Coral's own record

    /// The record, read once off the main thread; nil until then.
    private func ownCommands() -> [CommandEntry]? {
        if let own { return own }
        guard !reading, let database = database() else { return nil }
        reading = true
        Task.detached(priority: .utility) {
            let read = (try? database.shellCommands()) ?? []
            await MainActor.run {
                // Commands kept while it read are already in it.
                self.own = read
                self.reading = false
                self.refresh()
            }
        }
        return nil
    }

    /// Keeps a command for suggestions, only while they are on: off, Coral records nothing.
    private func keep(_ entry: CommandEntry) {
        guard settings.suggestAsYouType, !entry.text.isEmpty, !HistorySecrets.looksSecret(entry.text) else { return }
        own?.append(entry)
        if let count = own?.count, count > TerminalDatabase.shellCommandLimit + 500 {
            own?.removeFirst(count - TerminalDatabase.shellCommandLimit)
        }
        guard let database = database() else { return }
        Task.detached(priority: .utility) {
            do {
                try database.addShellCommand(entry)
            } catch {
                Self.log.error("Couldn't keep a command: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: The shell's own history file

    private func readHistoryFile(_ path: String, shell: String) {
        guard path.hasPrefix("/"), !fileReads.contains(path) else { return }
        if let known = files[path], Date().timeIntervalSince(known.checked) < Self.fileRecheck { return }
        fileReads.insert(path)
        let modifiedBefore = files[path]?.modified
        Task.detached(priority: .utility) {
            let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            var commands: [String]?
            if modified != modifiedBefore || modifiedBefore == nil {
                commands = Self.readTail(path).map { ShellHistoryFile.commands($0, shell: shell) }
            }
            await MainActor.run {
                self.fileReads.remove(path)
                let kept = commands ?? self.files[path]?.commands ?? []
                self.files[path] = (Date(), modified, kept)
                if commands != nil { self.refresh() }
            }
        }
    }

    /// The last `ShellHistoryFile.maxBytes` of a plain file the user owns; nil for anything else.
    nonisolated private static func readTail(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let size = UInt64(max(info.st_size, 0))
        let start = size > UInt64(ShellHistoryFile.maxBytes) ? size - UInt64(ShellHistoryFile.maxBytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        // Started mid-file: the first line is cut, so it goes.
        if start > 0, let newline = data.firstIndex(of: 0x0a) { data = data.suffix(from: data.index(after: newline)) }
        return data
    }
}

/// T1.9: the shell's own grey text, as a shell last reported it (zsh-autosuggestions, fish, ble.sh), for Settings'
/// "Grey text from" row, which shows only once there is one. Not kept: it comes back with the next prompt.
@MainActor @Observable
final class ShellGreyText {
    static let shared = ShellGreyText()
    var found: String?
}

/// What a surface shows after the cursor: the rest of a suggested command, for the line `typed` at prompt `prompt`.
struct ShownSuggestion: Equatable, Sendable {
    var prompt: UInt32
    var typed: String
    var rest: String
    /// The cursor's cell in the host's screen (`ShellLine`), where the rest starts.
    var column: UInt16
    var row: UInt16
}
