import CryptoKit
import Darwin
import Foundation

/// A copy of a whole dotfile, kept before a change Coral made to it: its record in the backups folder.
struct SettingsBackup: Codable, Equatable, Identifiable, Sendable {
    var id: String
    /// "settings-save" (a whole-file copy "Put back the last version" restores) or "secret-remove" (a removed
    /// secret's line, which its page puts back).
    var kind: String
    var display: String
    var realPath: String
    var at: Date
    /// SHA-256 of the copy's bytes.
    var hash: String
}

/// The file work shared by the shell dotfile editors (`ShellSecrets`, `ShellSettings`): reading a dotfile without
/// following a symlink at its real path, splitting it into lines that join back to its exact bytes, and writing it
/// through a temp file next to it and a rename, only when it still hashes to what was read. A symlinked `~/.zshrc`
/// stays a symlink. Nothing here logs a file's bytes; only `Backups` keeps them, in the private backups folder.
enum DotfileWriter {
    /// Why a read or a write stopped. Each editor turns it into its own plain words.
    enum Failure: Error, Equatable {
        /// Missing now, or not the bytes that were read.
        case changedSinceRead
        /// A symlink at the real path, not a regular file, not this user's, another name for it, or too big.
        case unsafeFile
        /// The copy kept before a change couldn't be written; nothing changed.
        case backup
        case failed
    }

    /// `~/Library/Application Support/Coral Terminal/backups`: 0700, each file in it 0600.
    static var backupsFolder: URL {
        AgentGuard.appSupportFolder.appendingPathComponent("backups", isDirectory: true)
    }

    // MARK: Reading

    struct Snapshot {
        var data: Data
        var info: stat
        var lines: [RawLine]
    }

    enum Opened {
        case file(Snapshot)
        case missing
        /// A symlink, not a regular file, or over the size limit.
        case unsafe
        case unreadable
    }

    /// The bytes at `real`, never through a symlink there, with the stat of the file they came from.
    static func snapshot(of real: URL) -> Opened {
        // O_NONBLOCK: a FIFO there must not hang the read.
        let fd = Darwin.open(real.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR: return .missing
            case ELOOP: return .unsafe
            default: return .unreadable
            }
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { return .unreadable }
        let max = ConnectionsReader.maxDotfileSize
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= off_t(max) else { return .unsafe }
        // readToEnd gives nil for an empty file.
        let data: Data
        do { data = try handle.readToEnd() ?? Data() } catch { return .unreadable }
        guard data.count <= max else { return .unsafe }
        return .file(Snapshot(data: data, info: info, lines: lines(data)))
    }

    /// The real file's current bytes, when it is still safe to write.
    static func current(_ real: URL) throws -> Snapshot {
        switch snapshot(of: real) {
        case .file(let snapshot):
            guard isSafe(snapshot.info) else { throw Failure.unsafeFile }
            return snapshot
        case .missing: throw Failure.changedSinceRead
        case .unsafe: throw Failure.unsafeFile
        case .unreadable: throw Failure.failed
        }
    }

    /// A regular file of this user's, with no other name, within the size limit.
    static func isSafe(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == getuid() && info.st_nlink == 1
            && info.st_size <= off_t(ConnectionsReader.maxDotfileSize)
    }

    /// Every symlink resolved, the file's included; nil when it doesn't lead to anything.
    static func realPath(_ url: URL) -> URL? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    static func syntax(of file: URL) -> ShellSecretLine.Syntax {
        file.pathExtension == "fish" ? .fish : .sh
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Writing

    /// Writes `bytes` to a new file next to `real` with the old file's mode (and group), then renames it over
    /// `real` if `real` still hashes to `expecting`. The temp file never outlives a failure.
    static func commit(_ bytes: [UInt8], to real: URL, like old: stat, expecting hash: String) throws {
        let temp = try writeTemp(bytes, beside: real, mode: old.st_mode & 0o777, group: old.st_gid)
        // Another writer since the read: leave its change alone.
        let now: Snapshot
        do {
            now = try current(real)
        } catch {
            unlink(temp.path)
            throw error
        }
        guard sha256(now.data) == hash else {
            unlink(temp.path)
            throw Failure.changedSinceRead
        }
        guard rename(temp.path, real.path) == 0 else {
            unlink(temp.path)
            throw Failure.failed
        }
    }

    /// Makes a new file at `url` holding `bytes`, with `mode`, only when nothing is there (not even a symlink):
    /// written next to it, then moved in with an exclusive rename.
    static func create(_ bytes: [UInt8], at url: URL, mode: mode_t) throws {
        let temp = try writeTemp(bytes, beside: url, mode: mode, group: nil)
        guard renamex_np(temp.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            unlink(temp.path)
            throw code == EEXIST ? Failure.changedSinceRead : Failure.failed
        }
    }

    /// A new temp file next to `file` holding `bytes`, flushed to disk, with `mode` (the umask can't drop bits) and
    /// `group` when given (another group may read it only when `mode` lets no group read it anyway).
    private static func writeTemp(_ bytes: [UInt8], beside file: URL, mode: mode_t, group: gid_t?) throws -> URL {
        let temp = file.deletingLastPathComponent()
            .appendingPathComponent(".\(file.lastPathComponent).coral-\(UUID().uuidString)")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw Failure.failed }
        // The umask can drop bits from `open`'s mode.
        var ok = fchmod(fd, mode) == 0
        var info = stat()
        if ok, let group, fstat(fd, &info) == 0, info.st_gid != group, fchown(fd, uid_t.max, group) != 0 {
            // Another group may read it only when the old one couldn't either.
            ok = mode & 0o070 == 0
        }
        if ok { ok = writeAll(fd, bytes) }
        if ok { ok = fsync(fd) == 0 }
        if close(fd) != 0 { ok = false }
        guard ok else {
            unlink(temp.path)
            throw Failure.failed
        }
        return temp
    }

    /// Every byte, retrying an interrupted write.
    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    // MARK: Backups

    /// Ids are what `UUID().uuidString` writes, so no path is ever built from anything else.
    static func canonicalID(_ id: String) -> String? {
        UUID(uuidString: id)?.uuidString == id ? id : nil
    }

    /// The copies Coral keeps of a dotfile before it changes it, for both editors: `<id>.bak` (the whole file
    /// before) and `<id>.json` (its record, a `SettingsBackup` and maybe more), both 0600 in a 0700 folder. A copy
    /// can hold secret values, so none is kept longer than `maxAge`, nor more than `perFile` for one file: `sweep`
    /// deletes the rest at every write and when a page opens. Unlinks never follow a symlink.
    struct Backups: Sendable {
        let folder: URL

        /// Copies kept per file; older ones are deleted.
        static let perFile = 20
        /// A whole-file copy kept before a change, which "Put back the last version" restores.
        static let settingsSave = "settings-save"
        /// 7 days.
        static let maxAge: TimeInterval = 7 * 24 * 60 * 60

        func recordURL(_ id: String) -> URL { folder.appendingPathComponent("\(id).json") }
        func copyURL(_ id: String) -> URL { folder.appendingPathComponent("\(id).bak") }

        /// Keeps `data` and `record` under `id`, making the folder 0700 when missing. Throws `Failure.backup`,
        /// leaving neither, when either can't be written.
        func keep<Record: Encodable>(_ data: Data, record: Record, id: String) throws {
            guard canonicalID(id) != nil else { throw Failure.backup }
            do {
                try SecureFiles.ensureFolder(folder, createParents: true)
                try SecureFiles.writeAtomically(data, to: copyURL(id))
                try SecureFiles.writeAtomically(JSONEncoder().encode(record), to: recordURL(id))
            } catch {
                delete(id)
                throw Failure.backup
            }
        }

        /// Writes `bytes` over `real` through `DotfileWriter.commit` (only while it still holds `old`), after
        /// keeping a whole-file copy of `old` as a settings save. The copy goes again when the write fails.
        func commit(_ bytes: [UInt8], over old: Snapshot, real: URL, display: String) throws {
            let backup = SettingsBackup(id: UUID().uuidString, kind: Self.settingsSave, display: display,
                                        realPath: real.path, at: Date(), hash: sha256(old.data))
            defer { sweep() }
            try keep(old.data, record: backup, id: backup.id)
            do {
                try DotfileWriter.commit(bytes, to: real, like: old.info, expecting: backup.hash)
            } catch {
                delete(backup.id)
                throw error
            }
        }

        /// The records of `kind`, of the file at `realPath` when given, newest first. Records Coral can't read
        /// are skipped.
        func list(kind: String, realPath: String? = nil) -> [SettingsBackup] {
            all().filter { $0.kind == kind && (realPath == nil || $0.realPath == realPath) }
        }

        /// Every record that reads back whole and names itself, newest first.
        private func all() -> [SettingsBackup] {
            guard (try? SecureFiles.checkFolderIfPresent(folder)) == true,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
            return names.compactMap { name -> SettingsBackup? in
                guard name.hasSuffix(".json"), let id = canonicalID(String(name.dropLast(5))) else { return nil }
                return record(id, as: SettingsBackup.self)
            }
            .sorted { $0.at > $1.at }
        }

        /// The record of `id` read as `type`, when it reads back whole and names itself; nil otherwise.
        func record<Record: Decodable>(_ id: String, as type: Record.Type) -> Record? {
            guard canonicalID(id) != nil, (try? SecureFiles.checkFolderIfPresent(folder)) == true else { return nil }
            let url = recordURL(id)
            guard (try? SecureFiles.checkFile(url)) == true, let data = SecureFiles.read(url),
                  let record = try? JSONDecoder().decode(type, from: data),
                  (try? JSONDecoder().decode(SettingsBackup.self, from: data))?.id == id else { return nil }
            return record
        }

        /// Whether something is where `id`'s record would be.
        func hasRecord(_ id: String) -> Bool {
            guard canonicalID(id) != nil else { return false }
            var info = stat()
            return lstat(recordURL(id).path, &info) == 0
        }

        /// The copy's bytes, only when they still hash to `hash`.
        func copy(_ id: String, hash: String) -> Data? {
            guard canonicalID(id) != nil, (try? SecureFiles.checkFile(copyURL(id))) == true,
                  let data = SecureFiles.read(copyURL(id)), data.count <= ConnectionsReader.maxDotfileSize,
                  sha256(data) == hash else { return nil }
            return data
        }

        func delete(_ id: String) {
            guard canonicalID(id) != nil else { return }
            unlink(recordURL(id).path)
            unlink(copyURL(id).path)
        }

        /// Deletes every copy older than `maxAge` and all but the newest `perFile` of each file. Also files here
        /// that are no copy's: an older name's at once, and a copy without its record (or a record Coral can't
        /// read) once it is a minute old, so a copy being kept right now stays.
        func sweep(now: Date = Date()) {
            guard (try? SecureFiles.checkFolderIfPresent(folder)) == true,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
            let records = all()
            var drop: Set<String> = []
            var perPath: [String: Int] = [:]
            for backup in records {
                let count = perPath[backup.realPath, default: 0]
                if now.timeIntervalSince(backup.at) >= Self.maxAge || count >= Self.perFile
                    || (try? SecureFiles.checkFile(copyURL(backup.id))) != true {
                    drop.insert(backup.id)
                } else {
                    perPath[backup.realPath] = count + 1
                }
            }
            let known = Set(records.map(\.id))
            for name in names {
                let stem = name.hasSuffix(".json") ? name.dropLast(5) : name.hasSuffix(".bak") ? name.dropLast(4) : nil
                // Temp files of a write in progress (`.<name>.<uuid>.tmp`) and anything else are left alone.
                guard let stem else { continue }
                let legacy = stem.hasPrefix("settings-")
                guard let id = canonicalID(legacy ? String(stem.dropFirst(9)) : String(stem)) else { continue }
                let path = folder.appendingPathComponent(name).path
                if legacy || drop.contains(id) {
                    unlink(path)
                } else if !known.contains(id) {
                    var info = stat()
                    if lstat(path, &info) == 0, Double(info.st_mtimespec.tv_sec) < now.timeIntervalSince1970 - 60 {
                        unlink(path)
                    }
                }
            }
        }
    }

    // MARK: Lines

    /// One line's bytes and its ending ("\n", "\r\n", or none for a last line without one). Joined back they are
    /// the file's exact bytes.
    struct RawLine: Equatable {
        var content: [UInt8]
        var ending: [UInt8]
        /// Exact: the file is UTF-8 and lines split only at ASCII bytes.
        var text: String { String(decoding: content, as: UTF8.self) }
    }

    static func lines(_ data: Data) -> [RawLine] {
        let bytes = [UInt8](data)
        var lines: [RawLine] = []
        var start = 0
        for (i, byte) in bytes.enumerated() where byte == UInt8(ascii: "\n") {
            let crlf = i > start && bytes[i - 1] == UInt8(ascii: "\r")
            lines.append(RawLine(content: Array(bytes[start..<(crlf ? i - 1 : i)]),
                                 ending: crlf ? Array("\r\n".utf8) : Array("\n".utf8)))
            start = i + 1
        }
        if start < bytes.count { lines.append(RawLine(content: Array(bytes[start...]), ending: [])) }
        return lines
    }

    static func join(_ lines: [RawLine]) -> [UInt8] {
        lines.flatMap { $0.content + $0.ending }
    }

    /// The file's own line ending: its first one, else "\n".
    static func lineEnding(_ lines: [RawLine]) -> [UInt8] {
        lines.first(where: { !$0.ending.isEmpty })?.ending ?? Array("\n".utf8)
    }

    // MARK: Plain lines

    /// A plain line, split around its value: line = before + value + after.
    struct PlainParts {
        var before: String
        var after: String
    }

    /// The line at `index` when it is exactly one assignment of `name` and nothing else, in the file's own syntax:
    /// `export NAME=VALUE` (sh) or `set -gx NAME VALUE` (fish, flags from g, x, U, l with an x), then at most blanks
    /// and a `# comment`. VALUE is one token: `'...'` (sh: pieces joined by `\'`; fish: only `\\` and `\'`
    /// escaped), `"..."` with no `"`, `$`, backtick or `\`, or unquoted `[A-Za-z0-9_./:@%+=,-]+`. Nil for
    /// anything else, and for a line the one before continues with a trailing `\`.
    static func plainParts(_ lines: [RawLine], at index: Int, name: String,
                           syntax: ShellSecretLine.Syntax) -> PlainParts? {
        guard lines.indices.contains(index) else { return nil }
        if index > 0, lines[index - 1].content.last == UInt8(ascii: "\\") { return nil }
        let s = Array(lines[index].text.unicodeScalars)
        guard s.last != "\\" else { return nil }
        var i = 0

        @discardableResult
        func blanks() -> Int {
            let start = i
            while i < s.count, s[i] == " " || s[i] == "\t" { i += 1 }
            return i - start
        }
        func word(_ text: String) -> Bool {
            let w = Array(text.unicodeScalars)
            guard i + w.count <= s.count, Array(s[i..<(i + w.count)]) == w else { return false }
            i += w.count
            return true
        }
        func at(_ c: Unicode.Scalar) -> Bool { i < s.count && s[i] == c }

        blanks()
        switch syntax {
        case .sh:
            guard word("export"), blanks() > 0, word(name), at("=") else { return nil }
            i += 1
        case .fish:
            guard word("set"), blanks() > 0 else { return nil }
            var exported = false
            while at("-") {
                i += 1
                let start = i
                while i < s.count, "gxUl".unicodeScalars.contains(s[i]) {
                    if s[i] == "x" { exported = true }
                    i += 1
                }
                guard i > start, blanks() > 0 else { return nil }
            }
            guard exported, word(name), blanks() > 0 else { return nil }
        }

        let valueStart = i
        if syntax == .sh, at("'") || (at("\\") && i + 1 < s.count && s[i + 1] == "'") {
            while true {
                if at("'") {
                    i += 1
                    while i < s.count, s[i] != "'" { i += 1 }
                    guard at("'") else { return nil }
                    i += 1
                } else if at("\\"), i + 1 < s.count, s[i + 1] == "'" {
                    i += 2
                } else {
                    break
                }
            }
        } else if syntax == .fish, at("'") {
            i += 1
            while i < s.count, s[i] != "'" {
                if s[i] == "\\" {
                    guard i + 1 < s.count, s[i + 1] == "\\" || s[i + 1] == "'" else { return nil }
                    i += 1
                }
                i += 1
            }
            guard at("'") else { return nil }
            i += 1
        } else if at("\"") {
            i += 1
            while i < s.count, s[i] != "\"" {
                guard !"$`\\".unicodeScalars.contains(s[i]) else { return nil }
                i += 1
            }
            guard at("\"") else { return nil }
            i += 1
        } else {
            while i < s.count, s[i].isASCII,
                  s[i].properties.isAlphabetic || ("0"..."9").contains(s[i]) || "_./:@%+=,-".unicodeScalars.contains(s[i]) {
                i += 1
            }
            guard i > valueStart else { return nil }
        }
        let valueEnd = i

        if i < s.count {
            guard blanks() > 0, i == s.count || at("#") else { return nil }
        }
        func string(_ part: ArraySlice<Unicode.Scalar>) -> String {
            var text = String.UnicodeScalarView()
            text.append(contentsOf: part)
            return String(text)
        }
        return PlainParts(before: string(s[..<valueStart]), after: string(s[valueEnd...]))
    }
}
