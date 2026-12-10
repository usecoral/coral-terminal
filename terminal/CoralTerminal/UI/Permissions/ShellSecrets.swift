import Darwin
import Foundation

/// A secret exported on exactly one plain line of a shell dotfile, as `ShellSecrets.locate` found it.
struct ShellSecretLine: Equatable, Sendable {
    enum Syntax: Sendable { case sh, fish }
    var name: String
    /// As found under home, e.g. `~/.zshrc` (maybe a symlink).
    var file: URL
    /// Symlinks resolved: the file that is written.
    var realFile: URL
    /// "~/.zshrc".
    var display: String
    /// 0-based line index.
    var index: Int
    var syntax: Syntax
    /// SHA-256 of the whole file's bytes when it was read.
    var fileHash: String
}

enum ShellSecretState: Equatable, Sendable {
    case editable(ShellSecretLine)
    /// Plain words for the page.
    case notEditable(reason: String)
    case missing
}

/// A secret line Coral took out of a dotfile, which can be put back.
struct RemovedSecret: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var display: String
    var realPath: String
    var lineIndex: Int
    var removedAt: Date
}

enum ShellSecretsError: Error, Equatable {
    case changedSinceRead
    case notEditable(String)
    /// The file's display path.
    case unsafeFile(String)
    case invalidValue
    /// The file's display path.
    case alreadyBack(String)
    /// What couldn't be saved: a display path or "the backup".
    case failed(String)

    /// One short line for the page. Never holds a value.
    var message: String {
        switch self {
        case .changedSinceRead: "It changed since you looked. Check it again."
        case .notEditable(let reason): reason
        case .unsafeFile(let display): "Coral can't safely write \(display)."
        case .invalidValue: "One line, up to 4 KB."
        case .alreadyBack(let display): "It's already back in \(display)."
        case .failed(let what): "Couldn't save \(what)."
        }
    }
}

/// Replaces or removes one secret's export line in the user's shell dotfiles, and puts a removed one back (I2).
/// Only a plain one-assignment line is ever touched, and only when the file is still exactly what was read. Every
/// write goes through a temp file next to the real file and a rename, so a symlinked `~/.zshrc` stays a symlink.
/// A value is never logged, never put in an error, and never written anywhere but the dotfile and the copy kept
/// before each change, in Coral Terminal's private backups folder (`DotfileWriter.Backups`: 7 days at most, and
/// a removed line's until it is put back or forgotten).
struct ShellSecrets: Sendable {
    let home: URL
    /// 0700; each change keeps `<id>.json` (its record) and `<id>.bak` (the whole file before), both 0600.
    let backups: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         backups: URL = DotfileWriter.backupsFolder) {
        self.home = home
        self.backups = backups
    }

    /// The longest value Coral writes, in bytes.
    static let maxValueSize = 4096
    /// The kind of copy a removal keeps: its page puts it back.
    static let removeKind = "secret-remove"

    private var store: DotfileWriter.Backups { DotfileWriter.Backups(folder: backups) }

    // MARK: Locate

    /// Where `name` is exported, and whether Coral can change it there.
    func locate(_ name: String) -> ShellSecretState {
        struct Match { var file: URL; var real: URL; var syntax: ShellSecretLine.Syntax; var snapshot: Snapshot; var index: Int }
        var seen: Set<String> = []
        var matches: [Match] = []
        for dotfile in ConnectionsReader.dotfiles {
            let file = home.appendingPathComponent(dotfile)
            // Two names for one file (`.bashrc` linked to `.zshrc`) are scanned once.
            guard let real = Self.realPath(file), seen.insert(real.path).inserted,
                  case .file(let snapshot) = Self.snapshot(of: real),
                  String(data: snapshot.data, encoding: .utf8) != nil else { continue }
            let exports = Self.exports(snapshot.lines, syntax: Self.syntax(of: file))
            for (index, exported) in exports.enumerated() where exported == name {
                matches.append(Match(file: file, real: real, syntax: Self.syntax(of: file), snapshot: snapshot,
                                     index: index))
            }
        }
        guard let found = matches.first else { return .missing }
        let display = ConnectionsReader.displayPath(found.file.path, home: home)
        guard matches.count == 1 else {
            return .notEditable(reason: "It's set on more than one line. Change it in \(display) yourself.")
        }
        guard Self.plainParts(found.snapshot.lines, at: found.index, name: name, syntax: found.syntax) != nil else {
            return .notEditable(reason: Self.notPlain(display))
        }
        guard Self.isSafe(found.snapshot.info) else {
            return .notEditable(reason: "Coral can't safely write \(display).")
        }
        return .editable(ShellSecretLine(name: name, file: found.file, realFile: found.real, display: display,
                                         index: found.index, syntax: found.syntax,
                                         fileHash: Self.sha256(found.snapshot.data)))
    }

    // MARK: Replace and remove

    /// Writes `value` in place of the line's old value, keeping its indent, its trailing comment and its line
    /// ending. A copy of the whole file before is kept as a settings save, which the terminal settings' "Put back
    /// the last version" restores.
    func replace(_ line: ShellSecretLine, with value: String) throws {
        guard Self.isValidValue(value) else { throw ShellSecretsError.invalidValue }
        let (snapshot, parts) = try checked(line)
        var lines = snapshot.lines
        let quoted = line.syntax == .sh ? Self.shQuoted(value) : Self.fishQuoted(value)
        lines[line.index].content = Array((parts.before + quoted + parts.after).utf8)
        do {
            try store.commit(Self.join(lines), over: snapshot, real: line.realFile, display: line.display)
        } catch {
            throw Self.mapped(error, display: line.display)
        }
    }

    /// Takes the line out of its file, after saving a backup to put it back with.
    func remove(_ line: ShellSecretLine) throws -> RemovedSecret {
        let (snapshot, _) = try checked(line)
        var lines = snapshot.lines
        let taken = lines.remove(at: line.index)
        // The file keeps ending, or not ending, with a line break.
        if line.index == lines.count, taken.ending.isEmpty, !lines.isEmpty { lines[lines.count - 1].ending = [] }
        let after = Self.join(lines)

        let record = RemovedRecord(id: UUID().uuidString, display: line.display, realPath: line.realFile.path,
                                   at: Date(), hash: line.fileHash, name: line.name, lineIndex: line.index,
                                   line: taken.text, ending: String(decoding: taken.ending, as: UTF8.self),
                                   afterHash: Self.sha256(Data(after)))
        // Both kept before the dotfile changes, so a removal always has its way back.
        defer { store.sweep() }
        do {
            try store.keep(snapshot.data, record: record, id: record.id)
        } catch {
            throw ShellSecretsError.failed("the backup")
        }
        do {
            try commit(after, to: line.realFile, like: snapshot.info, expecting: line.fileHash, display: line.display)
        } catch {
            store.delete(record.id)
            throw error
        }
        return record.secret
    }

    // MARK: Removed lines

    /// Every removed line that can be put back, newest first. Records Coral can't read are skipped. Copies past
    /// their time go first (the secret pages read this when they open).
    func removed() -> [RemovedSecret] {
        store.sweep()
        return store.list(kind: Self.removeKind).compactMap { loadRecord($0.id)?.secret }
    }

    /// Puts a removed line back: the whole file as it was when nothing else changed it since, else the line alone
    /// at its old place (or the end). Then its record and backup are deleted.
    func putBack(_ removed: RemovedSecret) throws {
        guard Self.canonicalID(removed.id) != nil else { throw ShellSecretsError.changedSinceRead }
        guard let record = loadRecord(removed.id) else {
            throw store.hasRecord(removed.id) ? ShellSecretsError.failed("the backup") : ShellSecretsError.changedSinceRead
        }
        let secret = record.secret
        let real = URL(fileURLWithPath: secret.realPath)
        let snapshot = try current(real, display: secret.display)
        let hash = Self.sha256(snapshot.data)

        var restored: [UInt8]?
        if hash == record.afterHash, let backup = store.copy(secret.id, hash: record.hash) {
            restored = [UInt8](backup)
        }
        if restored == nil {
            guard !Self.exports(snapshot.lines, syntax: DotfileWriter.syntax(of: real)).contains(secret.name) else {
                throw ShellSecretsError.alreadyBack(secret.display)
            }
            restored = Self.join(Self.inserting(record.line, ending: record.ending, into: snapshot.lines,
                                                at: secret.lineIndex))
        }
        try commit(restored!, to: real, like: snapshot.info, expecting: hash, display: secret.display)
        store.delete(secret.id)
    }

    /// Deletes a removed line's record and backup; it can't be put back after this.
    func forget(_ removed: RemovedSecret) {
        guard Self.canonicalID(removed.id) != nil,
              (try? SecureFiles.checkFolderIfPresent(backups)) == true else { return }
        store.delete(removed.id)
    }

    // MARK: Records

    /// What a removal keeps besides the copy of the whole file before: the line itself and the file's hash
    /// after. Its first fields are a `SettingsBackup`'s, so `DotfileWriter.Backups` keeps and sweeps it like any.
    private struct RemovedRecord: Codable {
        var id: String
        var kind = ShellSecrets.removeKind
        var display: String
        var realPath: String
        var at: Date
        /// The whole file before: what the copy hashes to.
        var hash: String
        var name: String
        var lineIndex: Int
        /// The removed line's exact text, without its line ending.
        var line: String
        /// "\n", "\r\n" or "".
        var ending: String
        var afterHash: String

        var secret: RemovedSecret {
            RemovedSecret(id: id, name: name, display: display, realPath: realPath, lineIndex: lineIndex, removedAt: at)
        }
    }

    /// A removal's record of ours that reads back whole and names itself; nil otherwise.
    private func loadRecord(_ id: String) -> RemovedRecord? {
        guard let record = store.record(id, as: RemovedRecord.self), record.kind == Self.removeKind else { return nil }
        return record
    }

    /// Ids are what `UUID().uuidString` writes, so no path is ever built from anything else.
    private static func canonicalID(_ id: String) -> String? { DotfileWriter.canonicalID(id) }

    // MARK: Writing

    /// The file as it is now, which must still be the one `line` came from, with the line still plain.
    private func checked(_ line: ShellSecretLine) throws -> (Snapshot, PlainParts) {
        guard Self.realPath(line.file)?.path == line.realFile.path, Self.syntax(of: line.file) == line.syntax else {
            throw ShellSecretsError.changedSinceRead
        }
        let snapshot = try current(line.realFile, display: line.display)
        guard Self.sha256(snapshot.data) == line.fileHash, snapshot.lines.indices.contains(line.index),
              Self.exports(snapshot.lines, syntax: line.syntax)[line.index] == line.name else {
            throw ShellSecretsError.changedSinceRead
        }
        guard let parts = Self.plainParts(snapshot.lines, at: line.index, name: line.name, syntax: line.syntax) else {
            throw ShellSecretsError.notEditable(Self.notPlain(line.display))
        }
        return (snapshot, parts)
    }

    /// The real file's current bytes, when it is still safe to write.
    private func current(_ real: URL, display: String) throws -> Snapshot {
        do { return try DotfileWriter.current(real) } catch { throw Self.mapped(error, display: display) }
    }

    /// Writes `bytes` over `real` through `DotfileWriter.commit`: only if `real` still hashes to `expecting`.
    private func commit(_ bytes: [UInt8], to real: URL, like old: stat, expecting hash: String,
                        display: String) throws {
        do {
            try DotfileWriter.commit(bytes, to: real, like: old, expecting: hash)
        } catch {
            throw Self.mapped(error, display: display)
        }
    }

    private static func mapped(_ error: Error, display: String) -> ShellSecretsError {
        switch error as? DotfileWriter.Failure {
        case .changedSinceRead: .changedSinceRead
        case .unsafeFile: .unsafeFile(display)
        case .backup: .failed("the backup")
        case .failed, nil: .failed(display)
        }
    }

    // MARK: Files

    private typealias Snapshot = DotfileWriter.Snapshot
    private typealias RawLine = DotfileWriter.RawLine
    private typealias PlainParts = DotfileWriter.PlainParts

    private static func snapshot(of real: URL) -> DotfileWriter.Opened { DotfileWriter.snapshot(of: real) }
    private static func isSafe(_ info: stat) -> Bool { DotfileWriter.isSafe(info) }
    private static func realPath(_ url: URL) -> URL? { DotfileWriter.realPath(url) }
    private static func syntax(of file: URL) -> ShellSecretLine.Syntax { DotfileWriter.syntax(of: file) }

    static func sha256(_ data: Data) -> String { DotfileWriter.sha256(data) }

    // MARK: Lines

    private static func lines(_ data: Data) -> [RawLine] { DotfileWriter.lines(data) }
    private static func join(_ lines: [RawLine]) -> [UInt8] { DotfileWriter.join(lines) }

    /// Per line, the name it exports, read the way the Connections page reads it. Lines inside a here-document,
    /// a quote that spans lines or a `\` continuation export nothing: they are text, not commands
    /// (`ShellSettingsText.scanQuotes`, the terminal settings' own scanner).
    private static func exports(_ lines: [RawLine], syntax: ShellSecretLine.Syntax) -> [String?] {
        let inside = ShellSettingsText.scanQuotes(lines, syntax: syntax).inside
        return lines.indices.map { index in
            guard !inside[index] else { return nil }
            let trimmed = String(lines[index].text.drop { $0 == " " || $0 == "\t" })
            if trimmed.hasPrefix("#") { return nil }
            return ConnectionsReader.shExport(trimmed) ?? ConnectionsReader.fishExport(trimmed)
        }
    }

    /// `text` back in at `index` (the end when the file is shorter now), with the file's own line ending. The file
    /// keeps ending, or not ending, with a line break.
    private static func inserting(_ text: String, ending: String, into lines: [RawLine], at index: Int) -> [RawLine] {
        var lines = lines
        let recorded = Array(ending.utf8)
        let eol = lines.first(where: { !$0.ending.isEmpty })?.ending ?? (recorded.isEmpty ? Array("\n".utf8) : recorded)
        var line = RawLine(content: Array(text.utf8), ending: lines.isEmpty ? recorded : eol)
        let at = min(max(index, 0), lines.count)
        if at == lines.count, let last = lines.last, last.ending.isEmpty {
            lines[lines.count - 1].ending = eol
            line.ending = []
        }
        lines.insert(line, at: at)
        return lines
    }

    // MARK: Plain lines

    private static func notPlain(_ display: String) -> String {
        "It's not a plain export line. Change it in \(display) yourself."
    }

    /// See `DotfileWriter.plainParts`.
    private static func plainParts(_ lines: [RawLine], at index: Int, name: String,
                                   syntax: ShellSecretLine.Syntax) -> PlainParts? {
        DotfileWriter.plainParts(lines, at: index, name: name, syntax: syntax)
    }

    // MARK: Values

    /// One line (no `\n`, `\r` or NUL), not empty, up to 4 KB.
    static func isValidValue(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= maxValueSize
            && !value.unicodeScalars.contains { $0 == "\n" || $0 == "\r" || $0 == "\0" }
    }

    /// `'value'`, each `'` written `'\''`.
    static func shQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `'value'` for fish: `\` written `\\`, `'` written `\'`.
    static func fishQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: #"\\"#).replacingOccurrences(of: "'", with: #"\'"#) + "'"
    }
}
