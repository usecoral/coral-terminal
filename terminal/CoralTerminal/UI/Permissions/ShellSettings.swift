import Darwin
import Foundation

/// The shell that reads the settings file.
enum ShellKind: String, Equatable, Sendable {
    case zsh, bash, fish

    var syntax: ShellSecretLine.Syntax { self == .fish ? .fish : .sh }
}

/// One plain line of the settings file as the simple view shows it (Figma T1).
struct ShellSettingEntry: Equatable, Identifiable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case secret, shortcut, folder, setting
    }

    var kind: Kind
    /// Secret and setting: the variable. Shortcut: the short word. Folder: the folder as shown (`~/.local/bin`).
    var name: String
    /// Always nil for a secret: it is write-only. Shortcut: the command. Folder: as `name`. Setting: the value.
    var value: String?
    /// 0-based line index.
    var index: Int
    /// False when another line sets the same name too; Edit refuses it (Remove still works).
    var editable: Bool

    var id: String { "\(kind.rawValue):\(index)" }
}

/// The settings file as it was read. Never holds a secret's value.
struct ShellSettingsSnapshot: Equatable, Sendable {
    /// As found under home, e.g. `~/.zshrc` (maybe a symlink).
    var file: URL
    /// Symlinks resolved: the file that is written. Nil while the file doesn't exist.
    var realFile: URL?
    /// "~/.zshrc".
    var display: String
    var syntax: ShellSecretLine.Syntax
    /// SHA-256 of the whole file's bytes when it was read; "" when it doesn't exist.
    var fileHash: String
    var secrets: [ShellSettingEntry]
    var shortcuts: [ShellSettingEntry]
    var folders: [ShellSettingEntry]
    var settings: [ShellSettingEntry]
    /// Lines Coral leaves as they are, blank lines and comments not counted.
    var otherLines: Int
    /// The whole file (Figma T2), each secret value shown as `ShellSettings.bullets`.
    var maskedText: String
    var exists: Bool

    var entries: [ShellSettingEntry] { secrets + shortcuts + folders + settings }
}

enum ShellSettingsError: Error, Equatable {
    case changedSinceRead
    /// The name (or folder) that is already there; the page opens Edit instead.
    case exists(String)
    case invalidName
    case invalidValue
    case hiddenValueChanged
    /// 1-based, in the edited text; nil when the shell didn't say where.
    case syntax(line: Int?)
    case setTwice
    /// The file's display path.
    case unsafeFile(String)
    case unsupportedShell
    /// What couldn't be saved: a display path, "the backup" or "the copy".
    case failed(String)

    /// One short line for the page. Never holds a value, and never the shell's own words.
    var message: String {
        switch self {
        case .changedSinceRead: "It changed since you looked. Check it again."
        case .exists(let name): "\(name) is already there. Edit it instead."
        case .invalidName: "Use letters, digits and _."
        case .invalidValue: "One line, up to 4 KB."
        case .hiddenValueChanged: "A hidden value was changed. Use Edit for secrets."
        case .syntax(let line?): "Line \(line) has a mistake. Nothing was saved."
        case .syntax(nil): "It has a mistake. Nothing was saved."
        case .setTwice: "It's set on more than one line. Change it in Text."
        case .unsafeFile(let display): "Coral can't safely write \(display)."
        case .unsupportedShell: "Coral can't edit this terminal's settings yet."
        case .failed(let what): "Couldn't save \(what)."
        }
    }
}

/// What the terminal settings page reads and changes: the real file (`ShellSettings`) or the sample.
protocol ShellSettingsSource: Sendable {
    /// Throws `unsupportedShell` when the login shell isn't zsh, bash or fish.
    func read() async throws -> ShellSettingsSnapshot
    /// Secrets are write-only: the old value is never read back.
    func setValue(_ entry: ShellSettingEntry, to value: String, in snapshot: ShellSettingsSnapshot) async throws
    /// A folder's path goes in `name` (`value` is not used). Returns the line written, a secret's value masked.
    @discardableResult
    func add(_ kind: ShellSettingEntry.Kind, name: String, value: String,
             in snapshot: ShellSettingsSnapshot) async throws -> String
    func remove(_ entry: ShellSettingEntry, in snapshot: ShellSettingsSnapshot) async throws
    /// `edited` is `snapshot.maskedText` as the user changed it.
    func saveText(_ edited: String, basedOn snapshot: ShellSettingsSnapshot) async throws
    /// The newest copy kept before a change, if any.
    func lastVersion() async -> SettingsBackup?
    /// Puts the newest copy back, after keeping one of what is there now (so it can be undone the same way).
    func putBackLastVersion() async throws
}

/// The user's shell startup file, read and changed in plain words (Figma T1 to T3). Only plain one-line forms
/// become entries; every other line stays exactly as it is. A secret's value never leaves this file's
/// `ShellSettingsText`: entries hold no value for it and the text view shows it masked. Every write re-reads the
/// file, refuses when it changed since it was read, keeps a copy of the whole old file in Coral Terminal's private
/// backups folder, and goes through `DotfileWriter` (temp file next to it, then a rename).
struct ShellSettings: ShellSettingsSource {
    let home: URL
    /// 0700; each change keeps `<id>.json` (its record) and `<id>.bak` (the whole file before), see
    /// `DotfileWriter.Backups`.
    let backups: URL
    /// 0700; the text view's syntax check writes its file here and deletes it right after.
    let tmp: URL
    /// The login shell's path; nil when unknown.
    let shellPath: String?
    /// Names that are secrets whatever they are called, besides the ones in `secretNames`.
    let markedSecrets: Set<String>
    /// The names the user added as secrets (`secret-names.json`, next to the backups folder).
    let secretNames: SecretNames

    /// `secretNames`: nil keeps them in `secret-names.json` next to `backups` (in Application Support for the app,
    /// in the test's own folder for a test).
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         backups: URL = DotfileWriter.backupsFolder,
         tmp: URL = AgentGuard.appSupportFolder.appendingPathComponent("tmp", isDirectory: true),
         shellPath: String? = ShellSettings.loginShell(),
         markedSecrets: Set<String> = [],
         secretNames: URL? = nil) {
        self.home = home
        self.backups = backups
        self.tmp = tmp
        self.shellPath = shellPath
        self.markedSecrets = markedSecrets
        self.secretNames = SecretNames(file: secretNames
            ?? backups.deletingLastPathComponent().appendingPathComponent("secret-names.json"))
    }

    /// Exactly eight U+2022, in place of each hidden value.
    static let bullets = String(repeating: "\u{2022}", count: 8)
    static let syntaxTimeout: Duration = .seconds(5)

    /// The user's login shell, from the user database (not `$SHELL`).
    static func loginShell() -> String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        let path = String(cString: shell)
        return path.isEmpty ? nil : path
    }

    /// The file the login shell reads for every new terminal, and that shell.
    var target: (file: URL, kind: ShellKind)? {
        guard let shellPath else { return nil }
        switch URL(fileURLWithPath: shellPath).lastPathComponent {
        case "zsh":
            return (home.appendingPathComponent(".zshrc"), .zsh)
        case "bash":
            // macOS terminals start bash as a login shell, which reads the first of these that exists (never
            // `~/.bashrc` on its own). None yet: `~/.bash_profile` is made.
            let files = [".bash_profile", ".bash_login", ".profile"].map { home.appendingPathComponent($0) }
            var info = stat()
            return (files.first { lstat($0.path, &info) == 0 } ?? files[0], .bash)
        case "fish":
            return (home.appendingPathComponent(".config/fish/config.fish"), .fish)
        default:
            return nil
        }
    }

    /// Plain line that `add` would write, a secret's value masked (Figma T3's preview).
    static func previewLine(kind: ShellSettingEntry.Kind, name: String, value: String,
                            syntax: ShellSecretLine.Syntax,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        ShellSettingsText.previewLine(kind: kind, name: name, value: value, syntax: syntax, home: home.path)
    }

    // MARK: Source

    func read() async throws -> ShellSettingsSnapshot {
        // The page opens or reads again: copies past their time go first.
        store.sweep()
        let loaded = try load()
        return loaded.text.snapshot(file: loaded.file, realFile: loaded.real, display: loaded.display,
                                    hash: loaded.hash, exists: loaded.snapshot != nil)
    }

    func setValue(_ entry: ShellSettingEntry, to value: String, in snapshot: ShellSettingsSnapshot) async throws {
        let loaded = try verified(snapshot)
        try write(loaded.text.settingValue(entry, to: value), over: loaded)
    }

    @discardableResult
    func add(_ kind: ShellSettingEntry.Kind, name: String, value: String,
             in snapshot: ShellSettingsSnapshot) async throws -> String {
        let loaded = try verified(snapshot)
        let (bytes, line) = try loaded.text.adding(kind, name: name, value: value)
        // The name first, so the value is never read back as a plain setting.
        if kind == .secret {
            do {
                try secretNames.record(name)
            } catch {
                throw ShellSettingsError.failed("the secret's name")
            }
        }
        try write(bytes, over: loaded)
        return line
    }

    func remove(_ entry: ShellSettingEntry, in snapshot: ShellSettingsSnapshot) async throws {
        let loaded = try verified(snapshot)
        try write(loaded.text.removing(entry), over: loaded)
    }

    func saveText(_ edited: String, basedOn snapshot: ShellSettingsSnapshot) async throws {
        let loaded = try verified(snapshot)
        let bytes = try loaded.text.restored(edited: edited)
        guard bytes.count <= ConnectionsReader.maxDotfileSize else { throw ShellSettingsError.failed(loaded.display) }
        guard bytes != loaded.bytes else { return }
        try await checkSyntax(bytes, kind: loaded.kind, display: loaded.display)
        // The write still refuses when the file changed during the check.
        try write(bytes, over: loaded)
    }

    func lastVersion() async -> SettingsBackup? {
        guard let target, let real = DotfileWriter.realPath(target.file) else { return nil }
        return store.list(kind: DotfileWriter.Backups.settingsSave, realPath: real.path).first
    }

    /// Once it is back in the file, the copy put back is deleted: the file holds it, and the copy kept of what
    /// was there before puts that back the same way.
    func putBackLastVersion() async throws {
        let loaded = try load()
        guard let real = loaded.real, let last = store.list(kind: DotfileWriter.Backups.settingsSave, realPath: real.path).first else {
            throw ShellSettingsError.changedSinceRead
        }
        guard let data = store.copy(last.id, hash: last.hash) else { throw ShellSettingsError.failed("the copy") }
        try write([UInt8](data), over: loaded)
        store.delete(last.id)
    }

    private var store: DotfileWriter.Backups { DotfileWriter.Backups(folder: backups) }

    // MARK: Reading

    private struct Loaded {
        var file: URL
        var kind: ShellKind
        var display: String
        /// Nil while the file doesn't exist.
        var real: URL?
        var snapshot: DotfileWriter.Snapshot?
        var text: ShellSettingsText

        var bytes: [UInt8] { snapshot.map { [UInt8]($0.data) } ?? [] }
        var hash: String { snapshot.map { DotfileWriter.sha256($0.data) } ?? "" }
    }

    /// The file as it is now. A missing file reads as empty; a dangling symlink, a file that isn't safe to write
    /// or isn't UTF-8 is refused.
    private func load() throws -> Loaded {
        guard let (file, kind) = target else { throw ShellSettingsError.unsupportedShell }
        let display = ConnectionsReader.displayPath(file.path, home: home)
        let marked = markedSecrets.union(secretNames.load())
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            guard errno == ENOENT else { throw ShellSettingsError.unsafeFile(display) }
            return Loaded(file: file, kind: kind, display: display, real: nil, snapshot: nil,
                          text: ShellSettingsText(Data(), kind: kind, home: home.path, markedSecrets: marked))
        }
        guard let real = DotfileWriter.realPath(file) else { throw ShellSettingsError.unsafeFile(display) }
        let snapshot: DotfileWriter.Snapshot
        do {
            snapshot = try DotfileWriter.current(real)
        } catch {
            throw Self.mapped(error, display: display)
        }
        guard String(data: snapshot.data, encoding: .utf8) != nil else { throw ShellSettingsError.unsafeFile(display) }
        return Loaded(file: file, kind: kind, display: display, real: real, snapshot: snapshot,
                      text: ShellSettingsText(snapshot.data, kind: kind, home: home.path, markedSecrets: marked))
    }

    /// The file as it is now, which must still be exactly what `snapshot` was read from.
    private func verified(_ snapshot: ShellSettingsSnapshot) throws -> Loaded {
        let loaded = try load()
        guard loaded.file.path == snapshot.file.path, loaded.real?.path == snapshot.realFile?.path,
              (loaded.snapshot != nil) == snapshot.exists, loaded.hash == snapshot.fileHash else {
            throw ShellSettingsError.changedSinceRead
        }
        return loaded
    }

    private static func mapped(_ error: Error, display: String) -> ShellSettingsError {
        if let error = error as? ShellSettingsError { return error }
        switch error as? DotfileWriter.Failure {
        case .changedSinceRead: return .changedSinceRead
        case .unsafeFile: return .unsafeFile(display)
        case .backup: return .failed("the backup")
        case .failed, nil: return .failed(display)
        }
    }

    // MARK: Writing

    /// Writes `bytes` in place of what `loaded` read, after keeping a copy of it. A missing file is created 0600.
    private func write(_ bytes: [UInt8], over loaded: Loaded) throws {
        guard let old = loaded.snapshot, let real = loaded.real else {
            do {
                try makeParents(of: loaded.file)
                try DotfileWriter.create(bytes, at: loaded.file, mode: 0o600)
            } catch {
                throw Self.mapped(error, display: loaded.display)
            }
            return
        }
        guard bytes != [UInt8](old.data) else { return }
        do {
            try store.commit(bytes, over: old, real: real, display: loaded.display)
        } catch {
            throw Self.mapped(error, display: loaded.display)
        }
    }

    /// Missing folders above a new file (fish's `~/.config/fish`), each 0700. Folders that exist are left alone.
    private func makeParents(of file: URL) throws {
        var missing: [URL] = []
        var parent = file.deletingLastPathComponent()
        var info = stat()
        while parent.path != "/", lstat(parent.path, &info) != 0 {
            guard errno == ENOENT else { throw DotfileWriter.Failure.failed }
            missing.append(parent)
            parent = parent.deletingLastPathComponent()
        }
        for folder in missing.reversed() where mkdir(folder.path, 0o700) != 0 && errno != EEXIST {
            throw DotfileWriter.Failure.failed
        }
    }

    // MARK: Syntax check

    /// The shell that reads the file parses `bytes` without running them (`-n`), from a private temp file that is
    /// deleted right after. Only the line number is taken from what it says: its own words can echo a line.
    private func checkSyntax(_ bytes: [UInt8], kind: ShellKind, display: String) async throws {
        guard let (shell, arguments) = syntaxCommand(kind) else { throw ShellSettingsError.failed(display) }
        let file = tmp.appendingPathComponent("check-\(UUID().uuidString)")
        do {
            try SecureFiles.ensureFolder(tmp, createParents: true)
        } catch {
            throw ShellSettingsError.failed(display)
        }
        removeStaleChecks()
        let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ShellSettingsError.failed(display) }
        defer { unlink(file.path) }
        var ok = fchmod(fd, 0o600) == 0 && DotfileWriter.writeAll(fd, bytes)
        if close(fd) != 0 { ok = false }
        guard ok else { throw ShellSettingsError.failed(display) }

        var result = await ConnectionsReader.runCLI(shell, arguments + [file.path], Self.syntaxTimeout)
        if kind == .fish, let first = result, first.status != 0,
           Self.isUnknownOption(first.err + "\n" + first.out, file: file.lastPathComponent) {
            // A fish older than `--no-config` (3.2): the check alone. It still runs nothing.
            result = await ConnectionsReader.runCLI(shell, Self.fishFallbackArguments + [file.path], Self.syntaxTimeout)
        }
        guard let result else { throw ShellSettingsError.failed(display) }
        guard result.status != 0 else { return }
        let count = DotfileWriter.lines(Data(bytes)).count
        throw ShellSettingsError.syntax(line: Self.errorLine(in: result.err + "\n" + result.out,
                                                             file: file.lastPathComponent, lineCount: count))
    }

    /// A check file outlives its check only when the app quit during one; it can hold secret values, so any older
    /// than a minute goes. Unlinks never follow a symlink.
    private func removeStaleChecks() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: tmp.path) else { return }
        let cutoff = time(nil) - 60
        for name in names where name.hasPrefix("check-") {
            let path = tmp.appendingPathComponent(name).path
            var info = stat()
            if lstat(path, &info) == 0, info.st_mtimespec.tv_sec < cutoff { unlink(path) }
        }
    }

    /// The login shell when it is that shell, with `syntaxArguments`. fish has no stand-in at a fixed path.
    private func syntaxCommand(_ kind: ShellKind) -> (URL, [String])? {
        let fm = FileManager.default
        let login = shellPath.flatMap { path -> URL? in
            let url = URL(fileURLWithPath: path)
            return url.lastPathComponent == kind.rawValue && fm.isExecutableFile(atPath: path) ? url : nil
        }
        switch kind {
        case .zsh: return (login ?? URL(fileURLWithPath: "/bin/zsh"), Self.syntaxArguments(kind))
        case .bash: return (login ?? URL(fileURLWithPath: "/bin/bash"), Self.syntaxArguments(kind))
        case .fish: return login.map { ($0, Self.syntaxArguments(kind)) }
        }
    }

    /// Parse only, reading no startup file first: `zsh -f -n`, `bash --norc --noprofile -n`,
    /// `fish --no-config --no-execute`. The file's path goes last.
    static func syntaxArguments(_ kind: ShellKind) -> [String] {
        switch kind {
        case .zsh: ["-f", "-n"]
        case .bash: ["--norc", "--noprofile", "-n"]
        case .fish: ["--no-config", "--no-execute"]
        }
    }

    /// For a fish that doesn't know `--no-config`.
    static let fishFallbackArguments = ["--no-execute"]

    /// Whether fish refused its options rather than the file: it named no line of the file, and said "option".
    static func isUnknownOption(_ output: String, file name: String) -> Bool {
        !output.contains(name) && output.lowercased().contains("option")
    }

    /// The line a shell blamed, from `name:N:` (zsh), `name: line N:` (bash) or `name (line N)` (fish), within the
    /// file's lines.
    static func errorLine(in output: String, file name: String, lineCount: Int) -> Int? {
        var rest = output[...]
        while let found = rest.range(of: name) {
            rest = rest[found.upperBound...]
            for lead in [":", ": line ", " (line ", ", line "] where rest.hasPrefix(lead) {
                let digits = rest.dropFirst(lead.count).prefix { $0.isASCII && $0.isNumber }
                if let line = Int(digits), line > 0 { return min(line, max(lineCount, 1)) }
            }
        }
        return nil
    }
}

// MARK: - Secret names

/// The names the user added as secrets in the terminal settings (Figma T3), so a value added as `MY_THING` reads
/// back as a secret, masked, though its name doesn't say so. Only names, never values: a JSON array of strings in
/// a 0600 file, written atomically, never through a symlink. A file Coral can't read counts as no names.
struct SecretNames: Sendable {
    let file: URL

    /// Most names kept; the oldest go first.
    static let limit = 500

    /// The app's: `secret-names.json` in Coral Terminal's Application Support folder.
    static let app = SecretNames(file: AgentGuard.appSupportFolder.appendingPathComponent("secret-names.json"))

    func load() -> Set<String> {
        guard (try? SecureFiles.checkFile(file)) == true, let data = SecureFiles.read(file), data.count <= 64 * 1024,
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(names.filter(GuardNames.isVariableName))
    }

    /// Adds `name` (a valid variable name) to the file, making its folder 0700 when missing.
    func record(_ name: String) throws {
        guard GuardNames.isVariableName(name) else { throw ShellSettingsError.invalidName }
        var names = (try? SecureFiles.checkFile(file)) == true
            ? SecureFiles.read(file).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [] : []
        guard !names.contains(name) else { return }
        names.append(name)
        names = Array(names.filter(GuardNames.isVariableName).suffix(Self.limit))
        // An existing folder keeps its mode: it holds more than this file.
        let folder = file.deletingLastPathComponent()
        if try !SecureFiles.checkFolderIfPresent(folder) { try SecureFiles.ensureFolder(folder, createParents: true) }
        try SecureFiles.writeAtomically(JSONEncoder().encode(names), to: file)
    }
}

// MARK: - Text

/// The pure part: one file's lines, which of them are entries, the masked text, and each edit as new bytes. The
/// real file and the sample both use it. Holds secret values; nothing here leaves it but masked text.
struct ShellSettingsText {
    typealias RawLine = DotfileWriter.RawLine
    typealias Kind = ShellSettingEntry.Kind

    static let marker = "# Added by Coral Terminal"

    let kind: ShellKind
    let home: String
    /// Names read as secrets whatever they are called (the ones the user added as secrets).
    let markedSecrets: Set<String>
    let lines: [RawLine]
    /// Per line: the entry it holds, if any.
    let found: [Found?]
    /// Per line: it starts inside a quote, a here-document or a `\` continuation.
    let inside: [Bool]
    /// The text ends inside a quote or a here-document.
    let endsOpen: Bool

    var syntax: ShellSecretLine.Syntax { kind.syntax }

    init(_ data: Data, kind: ShellKind, home: String, markedSecrets: Set<String> = []) {
        self.kind = kind
        self.home = home
        self.markedSecrets = markedSecrets
        lines = DotfileWriter.lines(data)
        (inside, endsOpen) = Self.scanQuotes(lines, syntax: kind.syntax)
        var found: [Found?] = []
        for (index, line) in lines.enumerated() {
            let text = line.text
            guard !inside[index], text.unicodeScalars.last != "\\" else {
                found.append(nil)
                continue
            }
            found.append(Self.parse(lines, at: index, kind: kind, home: home, marked: markedSecrets))
        }
        self.found = found
    }

    /// One entry's line, split around the part an edit replaces: line = before + token + after.
    struct Found {
        enum Form: Equatable {
            /// `export NAME=VALUE`, `set -gx NAME VALUE`.
            case variable
            /// `alias NAME='cmd'`, fish `alias NAME 'cmd'`, `abbr -a NAME 'cmd'`.
            case shortcut
            /// `export PATH="DIR:$PATH"` (prepend) or `"$PATH:DIR"`.
            case pathExport(prepend: Bool)
            /// zsh `path+=(DIR)`, `path=(DIR $path)`: the token is DIR alone.
            case pathArray
            /// fish `fish_add_path DIR`.
            case fishAddPath
        }

        var kind: Kind
        var name: String
        /// Decoded. A secret's stays here.
        var value: String
        var before: String
        var token: String
        var after: String
        var form: Form
    }

    // MARK: Snapshot

    func snapshot(file: URL, realFile: URL?, display: String, hash: String, exists: Bool) -> ShellSettingsSnapshot {
        let entries = self.entries()
        return ShellSettingsSnapshot(
            file: file, realFile: realFile, display: display, syntax: syntax, fileHash: hash,
            secrets: entries.filter { $0.kind == .secret }, shortcuts: entries.filter { $0.kind == .shortcut },
            folders: entries.filter { $0.kind == .folder }, settings: entries.filter { $0.kind == .setting },
            otherLines: otherLines, maskedText: masked().text, exists: exists)
    }

    func entries() -> [ShellSettingEntry] {
        found.enumerated().compactMap { index, found in
            guard let found else { return nil }
            return ShellSettingEntry(kind: found.kind, name: found.name,
                                     value: found.kind == .secret ? nil : found.value,
                                     index: index, editable: isEditable(index))
        }
    }

    /// Lines that are not entries, blank lines and comments not counted.
    var otherLines: Int {
        lines.indices.filter { index in
            guard found[index] == nil else { return false }
            if inside[index] { return true }
            let trimmed = Self.trimmed(lines[index].text)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }.count
    }

    /// Not set on another line too. Folders can repeat.
    func isEditable(_ index: Int) -> Bool {
        guard let entry = found[index] else { return false }
        switch entry.kind {
        case .folder: return true
        case .shortcut:
            return !found.indices.contains {
                $0 != index && found[$0]?.kind == .shortcut && found[$0]?.name == entry.name
            }
        case .secret, .setting:
            return !lines.indices.contains { $0 != index && !inside[$0] && exportedName($0) == entry.name }
        }
    }

    private func exportedName(_ index: Int) -> String? {
        let trimmed = Self.trimmed(lines[index].text)
        if trimmed.hasPrefix("#") { return nil }
        return syntax == .sh ? ConnectionsReader.shExport(trimmed) : ConnectionsReader.fishExport(trimmed)
    }

    // MARK: Masking

    /// The text with every hidden value as bullets, and the line each masked line stands for. A masked line is
    /// one whose masked form differs from the real one; each one's text is unique (a line that would read like an
    /// earlier one gets one more bullet each time: 8, 9, 10 ...), so an edit maps every masked line back to its
    /// own real line, however the lines were moved or deleted. A real line that holds bullets itself stands for
    /// itself.
    func masked() -> (text: String, originals: [String: String]) {
        var spans: [[Range<Int>]] = []
        var values: Set<String> = []
        for index in lines.indices {
            var found = Self.secretSpans(lines[index].text, syntax: syntax, marked: markedSecrets)
            if let entry = self.found[index], entry.kind == .secret {
                let start = entry.before.unicodeScalars.count
                found.append((start..<(start + entry.token.unicodeScalars.count), entry.value))
                values.insert(entry.token)
            }
            spans.append(Self.merged(found.map(\.range)))
            values.formUnion(found.map(\.value))
            for span in found {
                values.insert(String(String.UnicodeScalarView(Array(lines[index].text.unicodeScalars)[span.range])))
            }
        }
        // A value written again on another line (a comment, a second command) is hidden there too.
        let long = values.filter { $0.count >= 8 }.sorted { $0.count > $1.count }

        func masking(_ index: Int, bullets count: Int) -> String {
            let bullets = String(repeating: "\u{2022}", count: count)
            let s = Array(lines[index].text.unicodeScalars)
            var out = String.UnicodeScalarView()
            var at = 0
            for range in spans[index] {
                out.append(contentsOf: s[at..<range.lowerBound])
                out.append(contentsOf: bullets.unicodeScalars)
                at = range.upperBound
            }
            out.append(contentsOf: s[at...])
            var text = String(out)
            for value in long where text.contains(value) {
                text = text.replacingOccurrences(of: value, with: bullets)
            }
            return text
        }

        var originals: [String: String] = [:]
        for line in lines where line.text.contains(Self.hiddenMark) { originals[line.text] = line.text }
        var out = lines.map(\.text)
        for index in lines.indices {
            let real = lines[index].text
            var count = ShellSettings.bullets.count
            var shown = masking(index, bullets: count)
            guard shown != real else { continue }
            while originals[shown] != nil {
                count += 1
                shown = masking(index, bullets: count)
            }
            originals[shown] = real
            out[index] = shown
        }
        let text = zip(out, lines).map { $0 + String(decoding: $1.ending, as: UTF8.self) }.joined()
        return (text, originals)
    }

    /// What marks a line as holding a hidden value: four bullets.
    static let hiddenMark = String(repeating: "\u{2022}", count: 4)

    /// Overlapping or touching ranges joined, in order.
    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for range in ranges.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, range.lowerBound <= last.upperBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    /// Every literal value of a secret name on a line, as scalar ranges, each with its value decoded: every
    /// `NAME=VALUE` (after `export`, `typeset -x`, `declare -x`, `local -x`, `readonly`, `env`, in a comment, or
    /// several on one line), `${NAME:-VALUE}` and the other defaults, `setenv NAME VALUE` (launchctl's too) and
    /// `set [flags] NAME VALUE...` (each item). A quote left open at the end of the line (a value that goes on
    /// over more lines) hides the rest of the line. A value that holds `$` or a backtick is a command or another
    /// variable, not a literal, and stays shown.
    static func secretSpans(_ text: String, syntax: ShellSecretLine.Syntax, marked: Set<String> = [])
        -> [(range: Range<Int>, value: String)] {
        let s = Array(text.unicodeScalars)
        var spans: [(range: Range<Int>, value: String)] = []

        func isNameStart(_ c: Unicode.Scalar) -> Bool { c.isASCII && (c.properties.isAlphabetic || c == "_") }
        func nameEnd(_ i: Int) -> Int {
            guard i < s.count, isNameStart(s[i]) else { return i }
            var j = i + 1
            while j < s.count, isNameStart(s[j]) || ("0"..."9").contains(s[j]) { j += 1 }
            return j
        }
        func string(_ range: Range<Int>) -> String { String(String.UnicodeScalarView(s[range])) }
        func secret(_ range: Range<Int>) -> Bool { !range.isEmpty && isSecret(string(range), marked: marked) }
        func blanks(_ i: Int) -> Int {
            var j = i
            while j < s.count, s[j] == " " || s[j] == "\t" { j += 1 }
            return j
        }
        /// One word from `i`: adjacent quoted and bare pieces, up to a blank or an operator (or `quote`, for a
        /// word inside a quote). Nil when it is empty.
        func word(_ i: Int, inside quote: Unicode.Scalar? = nil) -> (range: Range<Int>, value: String, end: Int)? {
            var k = i
            var value = String.UnicodeScalarView()
            var literal = true
            if let quote {
                while k < s.count, s[k] != quote, s[k] != " ", s[k] != "\t" {
                    if s[k] == "$" || s[k] == "`" { literal = false }
                    value.append(s[k])
                    k += 1
                }
                return literal && k > i ? (i..<k, String(value), k) : nil
            }
            while k < s.count {
                let c = s[k]
                if c == "'" || c == "\"" {
                    var m = k + 1
                    while m < s.count, s[m] != c {
                        if s[m] == "\\", m + 1 < s.count, c == "\"" || syntax == .fish {
                            value.append(s[m + 1])
                            m += 2
                            continue
                        }
                        if c == "\"", s[m] == "$" || s[m] == "`" { literal = false }
                        value.append(s[m])
                        m += 1
                    }
                    guard m < s.count else {
                        // Open at the end of the line: the value goes on over the next lines.
                        guard literal, !value.isEmpty else { return nil }
                        return ((k == i ? k + 1 : i)..<s.count, String(value), s.count)
                    }
                    k = m + 1
                } else if c == "\\" {
                    guard k + 1 < s.count else { break }
                    value.append(s[k + 1])
                    k += 2
                } else if " \t;&|<>()".unicodeScalars.contains(c) {
                    break
                } else {
                    if c == "$" || c == "`" { literal = false }
                    value.append(c)
                    k += 1
                }
            }
            return literal && !value.isEmpty ? (i..<k, String(value), k) : nil
        }

        let boundary = " \t;&|({#'\"`!".unicodeScalars
        var i = 0
        while i < s.count {
            // ${NAME:-VALUE}, ${NAME-VALUE}, ${NAME:=VALUE} and the like.
            if s[i] == "$", i + 1 < s.count, s[i + 1] == "{" {
                let start = i + 2
                let end = nameEnd(start)
                var op = end
                if op < s.count, s[op] == ":" { op += 1 }
                if secret(start..<end), op < s.count, "-=+?".unicodeScalars.contains(s[op]) {
                    let from = op + 1
                    var j = from
                    var depth = 1
                    while j < s.count {
                        if s[j] == "{" { depth += 1 }
                        if s[j] == "}" { depth -= 1 }
                        if depth == 0 { break }
                        j += 1
                    }
                    let raw = string(from..<j)
                    if j < s.count, j > from, !raw.contains("$"), !raw.contains("`") {
                        spans.append((from..<j, raw.filter { $0 != "'" && $0 != "\"" }))
                    }
                    i = max(j, from)
                    continue
                }
                i = start
                continue
            }
            guard isNameStart(s[i]), i == 0 || boundary.contains(s[i - 1]) else {
                i += 1
                continue
            }
            let end = nameEnd(i)
            let name = string(i..<end)
            if end < s.count, s[end] == "=" {
                if secret(i..<end) {
                    let quote = i > 0 && (s[i - 1] == "'" || s[i - 1] == "\"") ? s[i - 1] : nil
                    if let found = word(end + 1, inside: quote) {
                        spans.append((found.range, found.value))
                        i = found.end
                        continue
                    }
                }
                i = end + 1
                continue
            }
            if name == "setenv" || name == "set", end < s.count, s[end] == " " || s[end] == "\t" {
                var j = blanks(end)
                // set's flags: -gx, --export.
                while name == "set", j < s.count, s[j] == "-" {
                    while j < s.count, s[j] != " ", s[j] != "\t" { j += 1 }
                    j = blanks(j)
                }
                let nameStart = j
                let varEnd = nameEnd(j)
                if secret(nameStart..<varEnd), varEnd < s.count, s[varEnd] == " " || s[varEnd] == "\t" {
                    j = blanks(varEnd)
                    // setenv takes one value; set takes a list, every item of it.
                    while j < s.count, s[j] != "#" {
                        guard let found = word(j) else { break }
                        spans.append((found.range, found.value))
                        j = blanks(found.end)
                        if name == "setenv" || j == found.end { break }
                    }
                    i = max(j, varEnd)
                    continue
                }
            }
            i = end
        }
        return spans
    }

    // MARK: Edits

    /// The file with `entry`'s value replaced, keeping its indent, its trailing comment and its line ending.
    func settingValue(_ entry: ShellSettingEntry, to value: String) throws -> [UInt8] {
        let found = try located(entry)
        guard isEditable(entry.index) else { throw ShellSettingsError.setTwice }
        let token: String
        switch found.form {
        case .variable, .shortcut:
            guard ShellSecrets.isValidValue(value) else { throw ShellSettingsError.invalidValue }
            token = Self.quoted(value, syntax: syntax)
        case .pathExport(let prepend):
            guard let dir = FolderRef(input: value, home: home) else { throw ShellSettingsError.invalidValue }
            token = prepend ? "\"\(dir.shRaw):$PATH\"" : "\"$PATH:\(dir.shRaw)\""
        case .pathArray:
            guard let dir = FolderRef(input: value, home: home) else { throw ShellSettingsError.invalidValue }
            token = "\"\(dir.shRaw)\""
        case .fishAddPath:
            guard let dir = FolderRef(input: value, home: home) else { throw ShellSettingsError.invalidValue }
            token = dir.fishToken
        }
        var lines = self.lines
        lines[entry.index].content = Array((found.before + token + found.after).utf8)
        return DotfileWriter.join(lines)
    }

    /// The file with a new line at the end of Coral's own block (made the first time: one blank line, then
    /// `# Added by Coral Terminal`). Returns it with the line, a secret's value masked.
    func adding(_ kind: Kind, name: String, value: String) throws -> (bytes: [UInt8], line: String) {
        let line = try Self.line(kind: kind, name: name, value: value, syntax: syntax, home: home)
        switch kind {
        case .folder:
            let dir = FolderRef(input: name, home: home)!
            if let same = found.compactMap({ $0 }).first(where: {
                $0.kind == .folder && FolderRef(input: $0.value, home: home)?.absolute(home) == dir.absolute(home)
            }) {
                throw ShellSettingsError.exists(same.value)
            }
        case .shortcut:
            if found.contains(where: { $0?.kind == .shortcut && $0?.name == name }) {
                throw ShellSettingsError.exists(name)
            }
        case .secret, .setting:
            if found.contains(where: { ($0?.kind == .secret || $0?.kind == .setting) && $0?.name == name }) {
                throw ShellSettingsError.exists(name)
            }
        }

        var lines = self.lines
        let eol = DotfileWriter.lineEnding(lines)
        let new = RawLine(content: Array(line.utf8), ending: eol)
        if let marker = lines.indices.last(where: { !inside[$0] && Self.trimmed(lines[$0].text) == Self.marker }) {
            var at = marker + 1
            while at < lines.count, !Self.trimmed(lines[at].text).isEmpty { at += 1 }
            if at == lines.count, lines[at - 1].ending.isEmpty { lines[at - 1].ending = eol }
            lines.insert(new, at: at)
        } else {
            if let last = lines.indices.last {
                if lines[last].ending.isEmpty { lines[last].ending = eol }
                if !Self.trimmed(lines[last].text).isEmpty { lines.append(RawLine(content: [], ending: eol)) }
            }
            lines.append(RawLine(content: Array(Self.marker.utf8), ending: eol))
            lines.append(new)
        }
        return (DotfileWriter.join(lines), Self.masking(line, kind: kind, syntax: syntax))
    }

    /// The file without `entry`'s line. It keeps ending, or not ending, with a line break.
    func removing(_ entry: ShellSettingEntry) throws -> [UInt8] {
        _ = try located(entry)
        var lines = self.lines
        let taken = lines.remove(at: entry.index)
        if entry.index == lines.count, taken.ending.isEmpty, !lines.isEmpty { lines[lines.count - 1].ending = [] }
        return DotfileWriter.join(lines)
    }

    /// The real bytes for `edited` (the masked text as the user changed it): each masked line left as it was
    /// shown goes back to its own real line, by its exact text (each one's is unique). A line with bullets that
    /// isn't one of them is refused.
    func restored(edited: String) throws -> [UInt8] {
        let originals = masked().originals
        var lines = DotfileWriter.lines(Data(edited.utf8))
        for index in lines.indices {
            let text = lines[index].text
            if let real = originals[text] {
                lines[index].content = Array(real.utf8)
            } else if text.contains(Self.hiddenMark) {
                throw ShellSettingsError.hiddenValueChanged
            }
        }
        return DotfileWriter.join(lines)
    }

    /// `entry` as this text still holds it.
    private func located(_ entry: ShellSettingEntry) throws -> Found {
        guard found.indices.contains(entry.index), let found = found[entry.index], found.kind == entry.kind,
              found.name == entry.name else { throw ShellSettingsError.changedSinceRead }
        return found
    }

    // MARK: New lines

    /// The exact line `add` writes. Throws `invalidName` or `invalidValue`.
    static func line(kind: Kind, name: String, value: String, syntax: ShellSecretLine.Syntax,
                     home: String) throws -> String {
        switch kind {
        case .secret, .setting:
            guard GuardNames.isVariableName(name), name != "PATH" else { throw ShellSettingsError.invalidName }
            guard ShellSecrets.isValidValue(value) else { throw ShellSettingsError.invalidValue }
            return syntax == .sh ? "export \(name)=\(quoted(value, syntax: .sh))"
                : "set -gx \(name) \(quoted(value, syntax: .fish))"
        case .shortcut:
            guard isShortcutName(name) else { throw ShellSettingsError.invalidName }
            guard ShellSecrets.isValidValue(value) else { throw ShellSettingsError.invalidValue }
            return syntax == .sh ? "alias \(name)=\(quoted(value, syntax: .sh))"
                : "alias \(name) \(quoted(value, syntax: .fish))"
        case .folder:
            guard let dir = FolderRef(input: name, home: home) else { throw ShellSettingsError.invalidName }
            return syntax == .sh ? "export PATH=\"\(dir.shRaw):$PATH\"" : "fish_add_path \(dir.fishToken)"
        }
    }

    /// `line` for the add sheet's preview: never throws, and a secret's value is masked.
    static func previewLine(kind: Kind, name: String, value: String, syntax: ShellSecretLine.Syntax,
                            home: String) -> String {
        if let line = try? line(kind: kind, name: name, value: value, syntax: syntax, home: home) {
            return masking(line, kind: kind, syntax: syntax)
        }
        // Not writable yet (still being typed): the same shape.
        switch kind {
        case .secret: return syntax == .sh ? "export \(name)=\(ShellSettings.bullets)"
            : "set -gx \(name) \(ShellSettings.bullets)"
        case .setting: return syntax == .sh ? "export \(name)=\(quoted(value, syntax: .sh))"
            : "set -gx \(name) \(quoted(value, syntax: .fish))"
        case .shortcut: return syntax == .sh ? "alias \(name)=\(quoted(value, syntax: .sh))"
            : "alias \(name) \(quoted(value, syntax: .fish))"
        case .folder: return syntax == .sh ? "export PATH=\"\(FolderRef.shEscaped(name)):$PATH\""
            : "fish_add_path \(quoted(name, syntax: .fish))"
        }
    }

    /// A secret line as the text view shows it: its value token as bullets.
    static func masking(_ line: String, kind: Kind, syntax: ShellSecretLine.Syntax) -> String {
        guard kind == .secret else { return line }
        let separator = syntax == .sh ? "=" : " "
        let prefix = syntax == .sh ? "export " : "set -gx "
        guard let name = line.dropFirst(prefix.count).split(separator: Character(separator)).first else {
            return line
        }
        return prefix + name + separator + ShellSettings.bullets
    }

    /// A secret by its name, or one the user added as a secret.
    static func isSecret(_ name: String, marked: Set<String>) -> Bool {
        marked.contains(name) || ConnectionsReader.isSecretName(name)
    }

    static func quoted(_ value: String, syntax: ShellSecretLine.Syntax) -> String {
        syntax == .sh ? ShellSecrets.shQuoted(value) : ShellSecrets.fishQuoted(value)
    }

    /// `[A-Za-z0-9_.-]+`, not starting with `-` (that would read as an option).
    static func isShortcutName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-")
            && name.unicodeScalars.allSatisfy { isAlphaNumeric($0) || "_.-".unicodeScalars.contains($0) }
    }

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }

    fileprivate static func isAlphaNumeric(_ c: Unicode.Scalar) -> Bool {
        c.isASCII && (c.properties.isAlphabetic || ("0"..."9").contains(c))
    }

    /// Unquoted values Coral reads as plain: `[A-Za-z0-9_./:@%+=,-]`.
    fileprivate static func isPlainChar(_ c: Unicode.Scalar) -> Bool {
        isAlphaNumeric(c) || "_./:@%+=,-".unicodeScalars.contains(c)
    }

    // MARK: Parsing

    /// The entry on line `index`, if it is one of the plain forms.
    private static func parse(_ lines: [RawLine], at index: Int, kind: ShellKind, home: String,
                              marked: Set<String>) -> Found? {
        let text = lines[index].text
        let trimmed = Self.trimmed(text)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        switch kind.syntax {
        case .sh:
            if let name = ConnectionsReader.shExport(trimmed) {
                if name == "PATH" { return pathExport(text, home: home) }
                return variable(lines, at: index, name: name, syntax: .sh, marked: marked)
            }
            if let alias = shAlias(text) { return alias }
            return kind == .zsh ? pathArray(text, home: home) : nil
        case .fish:
            if let name = ConnectionsReader.fishExport(trimmed) {
                return name == "PATH" ? nil : variable(lines, at: index, name: name, syntax: .fish, marked: marked)
            }
            return fishShortcut(text) ?? fishAddPath(text, home: home)
        }
    }

    private static func variable(_ lines: [RawLine], at index: Int, name: String,
                                 syntax: ShellSecretLine.Syntax, marked: Set<String>) -> Found? {
        guard let parts = DotfileWriter.plainParts(lines, at: index, name: name, syntax: syntax) else { return nil }
        let s = Array(lines[index].text.unicodeScalars)
        let start = parts.before.unicodeScalars.count
        let end = s.count - parts.after.unicodeScalars.count
        var c = LineCursor(lines[index].text)
        c.i = start
        let value: String?
        if syntax == .sh {
            value = c.shSingle() ?? c.strictDouble() ?? c.bare()
        } else {
            value = c.fishSingle() ?? c.strictDouble() ?? c.bare()
        }
        guard let value, c.i == end else { return nil }
        return Found(kind: isSecret(name, marked: marked) ? .secret : .setting, name: name, value: value,
                     before: parts.before, token: c.text(start..<end), after: parts.after, form: .variable)
    }

    /// `alias NAME='cmd'`, `alias NAME="cmd"` (no `$`, backtick or `\`) or `alias NAME=word`, then at most a comment.
    private static func shAlias(_ text: String) -> Found? {
        var c = LineCursor(text)
        c.blanks()
        guard c.word("alias"), c.blanks() > 0 else { return nil }
        let name = c.shortcutName()
        guard !name.isEmpty, c.at("=") else { return nil }
        c.i += 1
        let start = c.i
        guard let value = c.shSingle() ?? c.strictDouble() ?? c.bare() else { return nil }
        let end = c.i
        guard c.onlyComment() else { return nil }
        return Found(kind: .shortcut, name: name, value: value, before: c.text(0..<start), token: c.text(start..<end),
                     after: c.text(end..<c.s.count), form: .shortcut)
    }

    /// fish `alias NAME 'cmd'` (or `NAME='cmd'`), `abbr -a NAME 'cmd'` (or plain words), then at most a comment.
    private static func fishShortcut(_ text: String) -> Found? {
        var c = LineCursor(text)
        c.blanks()
        let isAbbr = c.word("abbr")
        if isAbbr {
            guard c.blanks() > 0, c.word("--add") || c.word("-a"), c.blanks() > 0 else { return nil }
        } else {
            guard c.word("alias"), c.blanks() > 0 else { return nil }
        }
        let name = c.shortcutName()
        guard !name.isEmpty else { return nil }
        if !isAbbr, c.at("=") {
            c.i += 1
        } else {
            guard c.blanks() > 0 else { return nil }
        }
        let start = c.i
        guard let value = c.fishSingle() ?? c.strictDouble() ?? c.bareWords() else { return nil }
        let end = c.i
        guard c.onlyComment() else { return nil }
        return Found(kind: .shortcut, name: name, value: value, before: c.text(0..<start), token: c.text(start..<end),
                     after: c.text(end..<c.s.count), form: .shortcut)
    }

    /// `export PATH="DIR:$PATH"` or `export PATH="$PATH:DIR"` (quoted or not), one DIR, then at most a comment.
    private static func pathExport(_ text: String, home: String) -> Found? {
        var c = LineCursor(text)
        c.blanks()
        guard c.word("export"), c.blanks() > 0, c.word("PATH"), c.at("=") else { return nil }
        c.i += 1
        let start = c.i
        guard let (raw, quoted) = c.dirWord(stop: "") else { return nil }
        let end = c.i
        guard c.onlyComment() else { return nil }
        var dirRaw: String?
        var prepend = true
        for ref in ["$PATH", "${PATH}"] {
            if raw.hasSuffix(":" + ref) {
                dirRaw = String(raw.dropLast(ref.count + 1))
            } else if raw.hasPrefix(ref + ":") {
                dirRaw = String(raw.dropFirst(ref.count + 1))
                prepend = false
            }
            if dirRaw != nil { break }
        }
        guard let dirRaw, let dir = FolderRef(raw: dirRaw, quoted: quoted, syntax: .sh, tilde: false) else {
            return nil
        }
        let shown = dir.display(home)
        return Found(kind: .folder, name: shown, value: shown, before: c.text(0..<start), token: c.text(start..<end),
                     after: c.text(end..<c.s.count), form: .pathExport(prepend: prepend))
    }

    /// zsh `path+=(DIR)` or `path=(DIR $path)`, one DIR, then at most a comment.
    private static func pathArray(_ text: String, home: String) -> Found? {
        var c = LineCursor(text)
        c.blanks()
        guard c.word("path") else { return nil }
        let append = c.word("+=(")
        guard append || c.word("=(") else { return nil }
        c.blanks()
        let start = c.i
        guard let (raw, quoted) = c.dirWord(stop: ")") else { return nil }
        let end = c.i
        if append {
            c.blanks()
        } else {
            guard c.blanks() > 0, c.word("$path") else { return nil }
            c.blanks()
        }
        guard c.at(")") else { return nil }
        c.i += 1
        guard c.onlyComment(), let dir = FolderRef(raw: raw, quoted: quoted, syntax: .sh, tilde: !quoted) else {
            return nil
        }
        let shown = dir.display(home)
        return Found(kind: .folder, name: shown, value: shown, before: c.text(0..<start), token: c.text(start..<end),
                     after: c.text(end..<c.s.count), form: .pathArray)
    }

    /// fish `fish_add_path DIR` (letter flags kept), one DIR, then at most a comment.
    private static func fishAddPath(_ text: String, home: String) -> Found? {
        var c = LineCursor(text)
        c.blanks()
        guard c.word("fish_add_path"), c.blanks() > 0 else { return nil }
        while c.at("-") {
            _ = c.run { $0 == "-" || ($0.isASCII && $0.properties.isAlphabetic) }
            guard c.blanks() > 0 else { return nil }
        }
        let start = c.i
        let dir: FolderRef?
        if c.at("'") {
            dir = c.fishSingle().flatMap { FolderRef(literal: $0) }
        } else {
            dir = c.dirWord(stop: "").flatMap {
                FolderRef(raw: $0.raw, quoted: $0.quoted, syntax: .fish, tilde: !$0.quoted)
            }
        }
        let end = c.i
        guard let dir, c.onlyComment() else { return nil }
        let shown = dir.display(home)
        return Found(kind: .folder, name: shown, value: shown, before: c.text(0..<start), token: c.text(start..<end),
                     after: c.text(end..<c.s.count), form: .fishAddPath)
    }

    // MARK: Quotes

    /// Per line, whether it starts inside a quote, a here-document or a `\` continuation; and whether the text
    /// ends open. Rough on purpose: when unsure, lines count as inside, and inside lines are never entries.
    static func scanQuotes(_ lines: [RawLine], syntax: ShellSecretLine.Syntax) -> (inside: [Bool], endsOpen: Bool) {
        enum State: Equatable {
            case normal, single, double, ansi
            case heredoc(String, tabs: Bool)
        }
        var state = State.normal
        var continued = false
        var inside: [Bool] = []
        for line in lines {
            inside.append(state != .normal || continued)
            continued = false
            if case .heredoc(let word, let tabs) = state {
                let text = tabs ? String(line.text.drop { $0 == "\t" }) : line.text
                if text == word { state = .normal }
                continue
            }
            let s = Array(line.text.unicodeScalars)
            var pending: (String, Bool)?
            var i = 0
            scan: while i < s.count {
                let c = s[i]
                switch state {
                case .normal:
                    if c == "\\" {
                        if i + 1 >= s.count { continued = true }
                        i += 2
                        continue
                    }
                    if c == "'" {
                        state = .single
                    } else if c == "\"" {
                        state = .double
                    } else if syntax == .sh, c == "$", i + 1 < s.count, s[i + 1] == "'" {
                        state = .ansi
                        i += 2
                        continue
                    } else if c == "#", i == 0 || " \t;".unicodeScalars.contains(s[i - 1]) {
                        break scan
                    } else if syntax == .sh, c == "<", i + 1 < s.count, s[i + 1] == "<",
                              !(i + 2 < s.count && s[i + 2] == "<") {
                        var j = i + 2
                        var tabs = false
                        if j < s.count, s[j] == "-" {
                            tabs = true
                            j += 1
                        }
                        while j < s.count, s[j] == " " || s[j] == "\t" { j += 1 }
                        var word = String.UnicodeScalarView()
                        while j < s.count, !" \t;&|<>()".unicodeScalars.contains(s[j]) {
                            if !"'\"\\".unicodeScalars.contains(s[j]) { word.append(s[j]) }
                            j += 1
                        }
                        if !word.isEmpty, pending == nil { pending = (String(word), tabs) }
                        i = j
                        continue
                    }
                case .single:
                    if syntax == .fish, c == "\\" {
                        i += 2
                        continue
                    }
                    if c == "'" { state = .normal }
                case .double, .ansi:
                    if c == "\\" {
                        i += 2
                        continue
                    }
                    if c == (state == .double ? "\"" : "'") { state = .normal }
                case .heredoc:
                    break scan
                }
                i += 1
            }
            if state == .normal, let pending { state = .heredoc(pending.0, tabs: pending.1) }
        }
        return (inside, state != .normal)
    }

    /// 1-based line where the text's open quote or here-document starts; nil when it ends closed.
    var openLine: Int? {
        guard endsOpen else { return nil }
        return (inside.lastIndex(of: false) ?? 0) + 1
    }
}

// MARK: - Folders

/// A folder as a settings line names it: under home (`$HOME/rest`, `~/rest`) or an absolute path.
private struct FolderRef: Equatable {
    var underHome: Bool
    /// Under home: the rest after it ("" or "/..."). Else the absolute path.
    var path: String

    init(underHome: Bool, path: String) {
        self.underHome = underHome
        self.path = path
    }

    /// What the user typed: `~`, `~/...` or an absolute path; one line, no `:`, up to 4 KB. A path under home is
    /// kept as under home. Trailing slashes are dropped.
    init?(input: String, home: String) {
        guard ShellSecrets.isValidValue(input), !input.contains(":") else { return nil }
        var text = input
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        if text == "~" || text.hasPrefix("~/") {
            self.init(underHome: true, path: String(text.dropFirst()))
        } else if text.hasPrefix("/") {
            if text == home || text.hasPrefix(home + "/"), home != "/" {
                self.init(underHome: true, path: String(text.dropFirst(home.count)))
            } else {
                self.init(underHome: false, path: text)
            }
        } else {
            return nil
        }
    }

    /// A fish single-quoted folder: no variables, so it must be absolute.
    init?(literal: String) {
        guard literal.hasPrefix("/"), !literal.contains(":") else { return nil }
        self.init(underHome: false, path: literal)
    }

    /// A DIR word as written (inside its double quotes when `quoted`): an optional `$HOME` (or `${HOME}` in sh; or
    /// a leading `~` when `tilde`), then an absolute rest. Quoted: escapes of `\`, `"`, `$` (and backtick in sh)
    /// only. Unquoted: plain characters only. Never a `:` or another variable.
    init?(raw: String, quoted: Bool, syntax: ShellSecretLine.Syntax, tilde: Bool) {
        let s = Array(raw.unicodeScalars)
        var k = 0
        var underHome = false
        if tilde, s.first == "~" {
            underHome = true
            k = 1
        } else if syntax == .sh, raw.hasPrefix("${HOME}") {
            underHome = true
            k = 7
        } else if raw.hasPrefix("$HOME") {
            underHome = true
            k = 5
        }
        let escapable = syntax == .sh ? "\\\"$`" : "\\\"$"
        var out = String.UnicodeScalarView()
        while k < s.count {
            let c = s[k]
            if c == "\\" {
                guard quoted, k + 1 < s.count, escapable.unicodeScalars.contains(s[k + 1]) else { return nil }
                out.append(s[k + 1])
                k += 2
                continue
            }
            guard !":$`\"'".unicodeScalars.contains(c) else { return nil }
            guard quoted || (ShellSettingsText.isPlainChar(c) && c != ":") else { return nil }
            out.append(c)
            k += 1
        }
        let path = String(out)
        guard underHome ? (path.isEmpty || path.hasPrefix("/")) : path.hasPrefix("/") else { return nil }
        self.init(underHome: underHome, path: path)
    }

    func absolute(_ home: String) -> String {
        var full = underHome ? home + path : path
        while full.count > 1, full.hasSuffix("/") { full.removeLast() }
        return full
    }

    /// `~/.local/bin`, `/opt/homebrew/bin`.
    func display(_ home: String) -> String {
        if underHome { return "~" + path }
        return ConnectionsReader.displayPath(path, home: URL(fileURLWithPath: home))
    }

    /// For inside sh double quotes: `$HOME/rest` or the path, `\ " $` and backtick escaped.
    var shRaw: String { (underHome ? "$HOME" : "") + Self.shEscaped(path) }

    /// fish: `~/rest` or `/path` when it is all plain characters, else `"$HOME/rest"` or `"/path"`, `\ " $` escaped.
    var fishToken: String {
        if path.unicodeScalars.allSatisfy(ShellSettingsText.isPlainChar) { return (underHome ? "~" : "") + path }
        var escaped = path
        for c in ["\\", "\"", "$"] { escaped = escaped.replacingOccurrences(of: c, with: "\\" + c) }
        return "\"" + (underHome ? "$HOME" : "") + escaped + "\""
    }

    static func shEscaped(_ text: String) -> String {
        var escaped = text
        for c in ["\\", "\"", "$", "`"] { escaped = escaped.replacingOccurrences(of: c, with: "\\" + c) }
        return escaped
    }
}

// MARK: - LineCursor

/// Reads one line's scalars left to right. Each token reader moves on only when it matched.
private struct LineCursor {
    let s: [Unicode.Scalar]
    var i = 0

    init(_ text: String) { s = Array(text.unicodeScalars) }

    func at(_ c: Unicode.Scalar) -> Bool { i < s.count && s[i] == c }

    func text(_ range: Range<Int>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: s[range])
        return String(view)
    }

    @discardableResult
    mutating func blanks() -> Int {
        let start = i
        while i < s.count, s[i] == " " || s[i] == "\t" { i += 1 }
        return i - start
    }

    mutating func word(_ text: String) -> Bool {
        let w = Array(text.unicodeScalars)
        guard i + w.count <= s.count, Array(s[i..<(i + w.count)]) == w else { return false }
        i += w.count
        return true
    }

    mutating func run(_ matches: (Unicode.Scalar) -> Bool) -> String {
        let start = i
        while i < s.count, matches(s[i]) { i += 1 }
        return text(start..<i)
    }

    /// The end, or blanks then the end or a `# comment`: all that may follow a plain line's last token.
    mutating func onlyComment() -> Bool {
        if i >= s.count { return true }
        guard blanks() > 0 else { return false }
        return i >= s.count || at("#")
    }

    mutating func shortcutName() -> String {
        guard !at("-") else { return "" }
        return run { ShellSettingsText.isAlphaNumeric($0) || "_.-".unicodeScalars.contains($0) }
    }

    /// sh `'...'` pieces joined by `\'`, decoded.
    mutating func shSingle() -> String? {
        guard at("'") || (at("\\") && i + 1 < s.count && s[i + 1] == "'") else { return nil }
        var j = i
        var out = String.UnicodeScalarView()
        while true {
            if j < s.count, s[j] == "'" {
                j += 1
                while j < s.count, s[j] != "'" {
                    out.append(s[j])
                    j += 1
                }
                guard j < s.count else { return nil }
                j += 1
            } else if j + 1 < s.count, s[j] == "\\", s[j + 1] == "'" {
                out.append("'")
                j += 2
            } else {
                break
            }
        }
        i = j
        return String(out)
    }

    /// fish `'...'` with only `\\` and `\'` escaped, decoded.
    mutating func fishSingle() -> String? {
        guard at("'") else { return nil }
        var j = i + 1
        var out = String.UnicodeScalarView()
        while j < s.count, s[j] != "'" {
            if s[j] == "\\" {
                guard j + 1 < s.count, s[j + 1] == "\\" || s[j + 1] == "'" else { return nil }
                j += 1
            }
            out.append(s[j])
            j += 1
        }
        guard j < s.count else { return nil }
        i = j + 1
        return String(out)
    }

    /// `"..."` with no `"`, `$`, backtick or `\` inside.
    mutating func strictDouble() -> String? {
        guard at("\"") else { return nil }
        var j = i + 1
        while j < s.count, s[j] != "\"" {
            guard !"$`\\".unicodeScalars.contains(s[j]) else { return nil }
            j += 1
        }
        guard j < s.count else { return nil }
        let inner = text((i + 1)..<j)
        i = j + 1
        return inner
    }

    /// One unquoted word of plain characters.
    mutating func bare() -> String? {
        let start = i
        let word = run(ShellSettingsText.isPlainChar)
        guard !word.isEmpty else {
            i = start
            return nil
        }
        return word
    }

    /// Unquoted plain words separated by blanks, up to the end or a `# comment`; joined by one space.
    mutating func bareWords() -> String? {
        var j = i
        var words: [String] = []
        var end = i
        while true {
            let start = j
            while j < s.count, ShellSettingsText.isPlainChar(s[j]) { j += 1 }
            guard j > start else { return nil }
            words.append(text(start..<j))
            end = j
            while j < s.count, s[j] == " " || s[j] == "\t" { j += 1 }
            if j >= s.count || s[j] == "#" { break }
            guard j > end else { return nil }
        }
        i = end
        return words.joined(separator: " ")
    }

    /// A DIR word: `"..."` (its raw inside, escapes kept) or unquoted up to a blank or `stop`.
    mutating func dirWord(stop: String) -> (raw: String, quoted: Bool)? {
        if at("\"") {
            var j = i + 1
            while j < s.count, s[j] != "\"" {
                if s[j] == "\\" { j += 1 }
                j += 1
            }
            guard j < s.count else { return nil }
            let raw = text((i + 1)..<j)
            i = j + 1
            return (raw, true)
        }
        let stops = " \t" + stop
        let start = i
        let raw = run { !stops.unicodeScalars.contains($0) }
        guard !raw.isEmpty else {
            i = start
            return nil
        }
        return (raw, false)
    }
}
