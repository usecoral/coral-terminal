import Foundation
import Observation

/// One section of the terminal settings' Simple view (Figma T1): its head and its rows.
struct TerminalSettingsSection: Equatable, Identifiable {
    var kind: ShellSettingEntry.Kind
    var title: String
    /// One short grey line beside the title.
    var line: String
    var entries: [ShellSettingEntry]

    var id: String { kind.rawValue }
}

/// The Text view's edits not saved yet, with the file as it was read when they started: a save is checked
/// against that, so a change made outside since is never written over.
struct TerminalTextDraft: Equatable {
    var text: String
    var base: ShellSettingsSnapshot
}

/// What the add sheet (Figma T3) holds while it is filled in. A secret's value lives only here and in the sheet.
struct TerminalSettingsDraft: Equatable {
    var kind: ShellSettingEntry.Kind
    var name = ""
    var value = ""
}

/// The terminal settings pages' logic, apart from SwiftUI (Figma T1 to T3): the sections and their words, the
/// rows' notes and buttons, the lines under them, the Text view's changed lines and secret chips, and the add
/// sheet's checks and preview. "Terminal" and "terminal settings" in the words; the shell's name and the file's
/// path only in small print.
enum TerminalSettingsPageModel {
    /// The id `WorkspaceUI.showConnectionDetail` takes for this page. No connection item has it.
    static let pageID = "terminal-settings"

    static let title = "Terminal settings"
    static let subtitle = "What every new terminal and agent starts with"

    // MARK: Simple (T1)

    /// Secrets, Shortcuts, Folders for apps, Settings, in that order; an empty one too (it shows its head only).
    static func sections(_ snapshot: ShellSettingsSnapshot) -> [TerminalSettingsSection] {
        ShellSettingEntry.Kind.allCases.map { kind in
            let entries: [ShellSettingEntry] = switch kind {
            case .secret: snapshot.secrets
            case .shortcut: snapshot.shortcuts
            case .folder: snapshot.folders
            case .setting: snapshot.settings
            }
            return TerminalSettingsSection(kind: kind, title: sectionTitle(kind), line: sectionLine(kind),
                                           entries: entries)
        }
    }

    static func sectionTitle(_ kind: ShellSettingEntry.Kind) -> String {
        switch kind {
        case .secret: "Secrets"
        case .shortcut: "Shortcuts"
        case .folder: "Folders for apps"
        case .setting: "Settings"
        }
    }

    static func sectionLine(_ kind: ShellSettingEntry.Kind) -> String {
        switch kind {
        case .secret: "Agents can read these unless you hide them"
        case .shortcut: "Short words that run a longer command"
        case .folder: "Where the terminal looks for programs"
        case .setting: "Plain values programs read"
        }
    }

    /// The add sheet's kind chips.
    static func kindTitle(_ kind: ShellSettingEntry.Kind) -> String {
        switch kind {
        case .secret: "Secret"
        case .shortcut: "Shortcut"
        case .folder: "Folder for apps"
        case .setting: "Setting"
        }
    }

    /// The small grey note under a folder Coral knows.
    static func folderNote(_ path: String) -> String? {
        switch path {
        case "~/.local/bin": "Claude Code is here"
        case "/opt/homebrew/bin": "Homebrew apps"
        default: nil
        }
    }

    /// Under a secret's name: who logs in with it, when Coral knows ("OpenCode can log in with it").
    static func secretNote(_ name: String) -> String? {
        let logins = ConnectionWords.secretLogins(name)
        return logins.isEmpty ? nil : "\(ConnectionWords.list(logins)) can log in with it"
    }

    /// What a row's value column shows: dots for a secret, nothing for a folder (its path is its name).
    static func shownValue(_ entry: ShellSettingEntry) -> String? {
        switch entry.kind {
        case .secret: String(repeating: "\u{2022}", count: 12)
        case .folder: nil
        case .shortcut, .setting: entry.value
        }
    }

    /// "Edit", or "Edit in Text" when the name is set on more than one line.
    static func editTitle(_ entry: ShellSettingEntry) -> String {
        entry.editable ? "Edit" : "Edit in Text"
    }

    /// What the inline field starts with: empty for a secret (its value is never read back), else the value.
    static func editStart(_ entry: ShellSettingEntry) -> String {
        switch entry.kind {
        case .secret: ""
        case .folder: entry.value ?? entry.name
        case .shortcut, .setting: entry.value ?? ""
        }
    }

    /// "14 more lines Coral leaves as they are"; nil when there are none.
    static func otherLinesLine(_ count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: "1 more line Coral leaves as it is"
        default: "\(count) more lines Coral leaves as they are"
        }
    }

    /// "~/.zshrc · Coral keeps a copy for 7 days before every change".
    static func simpleFooter(_ display: String) -> String {
        "\(display) · Coral keeps a copy for 7 days before every change"
    }

    /// "~/.zshrc · Secret values stay hidden. Coral keeps a copy for 7 days before every change."
    static func textFooter(_ display: String) -> String {
        "\(display) · Secret values stay hidden. Coral keeps a copy for 7 days before every change."
    }

    /// Under the editor when the file changed outside Coral since the edit started.
    static let staleDraftLine = "It changed since you started editing. Discard your edit to see the new version."

    /// "Put back the version from 5 min ago?"
    static func putBackQuestion(_ backup: SettingsBackup, now: Date) -> String {
        "Put back the version from \(relative(backup.at, now: now))?"
    }

    static func relative(_ date: Date, now: Date) -> String {
        let seconds = max(now.timeIntervalSince(date), 0)
        switch seconds {
        case ..<60: return "a moment ago"
        case ..<3600: return "\(Int(seconds / 60)) min ago"
        case ..<86_400: return "\(Int(seconds / 3600)) h ago"
        case ..<172_800: return "yesterday"
        default: return "\(Int(seconds / 86_400)) days ago"
        }
    }

    /// "Remove GEMINI_API_KEY?"
    static func removeTitle(_ entry: ShellSettingEntry) -> String { "Remove \(entry.name)?" }

    /// The remove sheet's one line: for a secret, who stops working without it (C2f's login map) and that later
    /// starts won't have it.
    static func removeLine(_ entry: ShellSettingEntry) -> String {
        let copy = "Coral keeps a copy for 7 days."
        guard entry.kind == .secret else { return copy }
        let base = "Agents and terminals that start later won't have it. \(copy)"
        return ConnectionWords.stopsWorking(entry.name).map { "\($0) \(base)" } ?? base
    }

    // MARK: Text (T2)

    /// The secret chips over the editor, one per secret.
    static func chips(_ snapshot: ShellSettingsSnapshot) -> [ShellSettingEntry] { snapshot.secrets }

    /// 0-based lines of `edited` that are new or changed against `original` (each gets the green bar).
    static func changedLines(original: String, edited: String) -> Set<Int> {
        let old = lines(original)
        let new = lines(edited)
        var changed: Set<Int> = []
        for change in new.difference(from: old) {
            if case .insert(let offset, _, _) = change { changed.insert(offset) }
        }
        return changed
    }

    /// How many lines the save bar says changed: the larger of lines added and lines taken out, so a line edited
    /// in place counts once.
    static func changedCount(original: String, edited: String) -> Int {
        var inserted = 0
        var removed = 0
        for change in lines(edited).difference(from: lines(original)) {
            switch change {
            case .insert: inserted += 1
            case .remove: removed += 1
            }
        }
        return max(inserted, removed)
    }

    /// "3 lines changed. New terminals and agents get it; running ones keep what they had."
    static func changedLine(_ count: Int) -> String {
        "\(count == 1 ? "1 line" : "\(count) lines") changed. New terminals and agents get it; running ones keep what they had."
    }

    /// The text's lines, split on line breaks only (a final break makes no extra line).
    static func lines(_ text: String) -> [Substring] {
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false)
        if parts.count > 1, parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }

    // MARK: Add (T3)

    /// Whether Add can be pressed: the line `add` would write is valid.
    static func isValid(_ draft: TerminalSettingsDraft, syntax: ShellSecretLine.Syntax, home: String) -> Bool {
        let value = draft.kind == .folder ? "" : draft.value
        guard draft.kind == .folder || !value.isEmpty else { return false }
        return (try? ShellSettingsText.line(kind: draft.kind, name: draft.name, value: value, syntax: syntax,
                                            home: home)) != nil
    }

    /// The preview's line, a secret's value as dots.
    static func preview(_ draft: TerminalSettingsDraft, syntax: ShellSecretLine.Syntax, home: String) -> String {
        ShellSettingsText.previewLine(kind: draft.kind, name: draft.name, value: draft.value, syntax: syntax,
                                      home: home)
    }

    /// "Adds this line to ~/.zshrc".
    static func previewTitle(_ display: String) -> String { "Adds this line to \(display)" }

    /// The line under the preview.
    static func addNote(_ kind: ShellSettingEntry.Kind) -> String {
        kind == .secret ? "New terminals and agents get it. Hide it from one agent in Connections."
            : "New terminals get it."
    }

    /// The fields' labels: Name and Value; Word and Command for a shortcut; Folder for a folder (no value).
    static func fieldTitles(_ kind: ShellSettingEntry.Kind) -> (name: String, value: String?) {
        switch kind {
        case .secret, .setting: ("Name", "Value")
        case .shortcut: ("Word", "Command")
        case .folder: ("Folder", nil)
        }
    }

    /// A chosen folder as the field shows it: `~/...` under home.
    static func folderInput(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if home != "/", path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Each row's id, kept while lines above it come and go: its kind and name, and which of that name it is.
    static func rowIDs(_ entries: [ShellSettingEntry]) -> [String] {
        var seen: [String: Int] = [:]
        return entries.map { entry in
            let key = "\(entry.kind.rawValue):\(entry.name)"
            let count = seen[key, default: 0]
            seen[key] = count + 1
            return count == 0 ? key : "\(key)#\(count + 1)"
        }
    }

    /// The row an `exists` error names, so the page opens its Edit instead. A folder is matched by its path as
    /// shown, a variable by its name as a secret or a setting.
    static func existing(_ name: String, kind: ShellSettingEntry.Kind,
                         in snapshot: ShellSettingsSnapshot) -> ShellSettingEntry? {
        switch kind {
        case .folder: snapshot.folders.first { $0.name == name }
        case .shortcut: snapshot.shortcuts.first { $0.name == name }
        case .secret, .setting: (snapshot.secrets + snapshot.settings).first { $0.name == name }
        }
    }
}

// MARK: - Center

/// What the terminal settings page knows about the settings file: the snapshot as last read, the newest copy
/// Coral kept, and each change through the source, read again right after. One for this Mac and one for the
/// sample (in memory only), picked like `ShellSecretsCenter`.
@MainActor
@Observable
final class TerminalSettingsCenter {
    @ObservationIgnored let source: any ShellSettingsSource
    /// The folder the file's `~` stands for: what the add sheet's preview and Choose… use.
    let home: String
    private(set) var snapshot: ShellSettingsSnapshot?
    /// Why the last read failed, if it did (another shell, a file Coral can't safely write).
    private(set) var readError: ShellSettingsError?
    private(set) var lastVersion: SettingsBackup?
    /// The Text view's edits not saved yet (nil: none). Kept here, so leaving the page doesn't lose them.
    var textDraft: TerminalTextDraft?

    init(source: any ShellSettingsSource, home: String) {
        self.source = source
        self.home = home
    }

    static let app = TerminalSettingsCenter(source: ShellSettings(),
                                            home: FileManager.default.homeDirectoryForCurrentUser.path)
    static let sample = TerminalSettingsCenter(source: SampleShellSettings(), home: SampleShellSettings.home)

    static func center(sample: Bool) -> TerminalSettingsCenter { sample ? .sample : .app }

    /// Reads the file and the newest copy again.
    func refresh() async {
        do {
            let read = try await source.read()
            if snapshot != read { snapshot = read }
            if readError != nil { readError = nil }
        } catch {
            readError = (error as? ShellSettingsError) ?? .failed("your terminal settings")
        }
        let last = await source.lastVersion()
        if lastVersion != last { lastVersion = last }
    }

    func setValue(_ entry: ShellSettingEntry, to value: String) async throws {
        try await change { try await source.setValue(entry, to: value, in: $0) }
    }

    func add(_ kind: ShellSettingEntry.Kind, name: String, value: String) async throws {
        try await change { try await source.add(kind, name: name, value: value, in: $0) }
    }

    func remove(_ entry: ShellSettingEntry) async throws {
        try await change { try await source.remove(entry, in: $0) }
    }

    /// Saves against the file as it was when the edit started, not as last read: a change made outside since
    /// throws `changedSinceRead`, and the draft stays.
    func saveText(_ draft: TerminalTextDraft) async throws {
        do {
            try await source.saveText(draft.text, basedOn: draft.base)
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }

    func putBackLastVersion() async throws {
        do {
            try await source.putBackLastVersion()
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }

    /// Runs one change on the snapshot as read, then reads again, whether it went through or not (a file that
    /// changed since shows as it is now).
    private func change(_ body: (ShellSettingsSnapshot) async throws -> Void) async throws {
        if snapshot == nil { await refresh() }
        guard let snapshot else { throw readError ?? ShellSettingsError.changedSinceRead }
        do {
            try await body(snapshot)
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }
}
