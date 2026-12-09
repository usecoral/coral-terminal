import AppKit
import CoralKit
import CryptoKit
import CoralParts
import Darwin
import Foundation
import GRDB

// K7 · files (docs/39 section 6, Lane E). A mod's code never opens a file: the runner has no file access, and every
// read, write, list, watch, pick and drop goes through here, in the app. A mod reaches only:
// - `project`: its copy's project, with `reads` / `writes: files` (or a glob) and the person's yes there; links resolved
//   and still inside for reads, never followed for writes;
// - `data`: its own folder, `ModData/<id>/`, 0700, opened without following a link; free; it goes with the mod;
// - `picked:<id>`: a folder the person chose in the system picker (`mod_picked`), its real path checked on each use;
// - `dropped:<id>`: a file the person dropped on one of its nodes, for 10 minutes.
// Never `.env*`, `.git`, `*.pem`, `*.key`, `id_*`, `.ssh`, `.aws`, `.npmrc`, `.netrc`; never written: a hidden part
// (`.claude`, `.mcp.json`, `.husky`, `.vscode`, `.github`, `.git/hooks`), `CLAUDE.md`, `AGENTS.md` and files that run
// on their own (`Makefile`, `justfile`, `lefthook.yml`, …). Text only, 1 MB a read or a write, 8 MB a minute a mod.

/// Where a mod's file is (docs/39 section 6.1): `in` as the mod wrote it.
enum ModFilePlace: Hashable, Sendable {
    case project, data, picked(String), dropped(String)

    init?(_ text: String) {
        if text == "project" { self = .project; return }
        if text == "data" { self = .data; return }
        if text.hasPrefix("picked:"), ModFileRules.isID(String(text.dropFirst(7))) { self = .picked(String(text.dropFirst(7))); return }
        if text.hasPrefix("dropped:"), ModFileRules.isID(String(text.dropFirst(8))) { self = .dropped(String(text.dropFirst(8))); return }
        return nil
    }

    var name: String {
        switch self {
        case .project: "project"
        case .data: "data"
        case .picked(let id): "picked:" + id
        case .dropped(let id): "dropped:" + id
        }
    }
}

/// The rules on names and paths, plain functions so each one has its test (`ModFilesTests`).
enum ModFileRules {
    /// What one read hands back at most, and one write takes.
    static let readBytes = 1 << 20
    static let writeBytes = 1 << 20
    /// Bytes read and written by one mod in a minute.
    static let minuteBytes = 8 << 20
    /// What an `onResult` carries of a read: an event's values are at most `RunnerLimits.stateBytes` in all.
    static let resultBytes = 192 * 1024
    static let watchesPerMod = 16
    /// Changes under a watch are gathered this long and told once.
    static let coalesce = Duration.milliseconds(250)
    /// How long a dropped file stays readable.
    static let droppedFor: TimeInterval = 600
    static let pathBytes = 1024
    /// What a list hands back, and how much of a folder it looks through to find it.
    static let listEntries = 500
    static let listVisits = 5_000
    static let listDepth = 12

    /// An id a mod names a picked folder or a dropped file by: `p1`, `d3`.
    static func isID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 32
            && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }
    }

    /// The parts of a path as a mod gave it, relative to its folder, or why it is no such path. `folder`: a trailing `/`
    /// may close it, and `.` alone is the folder itself (no parts).
    static func parts(_ path: String, folder: Bool = false) -> Result<[String], BrokerRefusal> {
        guard !path.isEmpty, path.utf8.count <= pathBytes, !path.utf8.contains(0) else { return .failure(BrokerRefusal("not a plain path")) }
        if folder, path == "." || path == "./" { return .success([]) }
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { return .failure(BrokerRefusal("a path is relative to its folder: no / or ~ in front")) }
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if folder, parts.count > 1, parts.last == "" { parts.removeLast() }
        guard !parts.contains(where: \.isEmpty) else { return .failure(BrokerRefusal("a path has no empty part (//)")) }
        guard !parts.contains(where: { $0 == "." || $0 == ".." }) else { return .failure(BrokerRefusal("a path stays inside its folder: no . or ..")) }
        return .success(parts)
    }

    /// A name as the disk may compare it: composed, case folded (the Kelvin sign is a k, the long s an s), full-width
    /// letters as plain ones, and with the characters that draw nothing taken out. Two names that fold the same are
    /// held to the same rules, so `.ENV`, `ＣＬＡＵＤＥ.md` and `.e\u{200B}nv` meet the rule `.env` does.
    static func fold(_ name: String) -> String {
        let composed = name.precomposedStringWithCanonicalMapping.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }
        return String(String.UnicodeScalarView(composed)).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    /// Names that hold secrets, as folded: never read or written by a mod (docs/39 section 6.2; the review of
    /// 2026-11-14 added the agents' and the cloud tools' own).
    static let secretNames: Set<String> = [".git", ".ssh", ".aws", ".npmrc", ".netrc", ".mcp.json", ".claude", ".claude.json", ".codex", ".gemini",
                                           ".continue", ".dev.vars", ".yarnrc.yml", ".pypirc", ".git-credentials", ".pgpass", ".htpasswd", ".kube",
                                           ".docker", ".gnupg", ".secrets", ".boto", ".s3cfg", ".sentryclirc"]
    static let secretSuffixes = [".env", ".pem", ".key", ".tfvars", ".ppk", ".asc", ".p12", ".pfx", ".jks"]
    static let secretPrefixes = [".env", "id_", "terraform.tfstate", "credentials"]
    /// Two parts in a row that hold an editor's agent servers and their tokens.
    static let secretPairs: [(String, String)] = [(".vscode", "mcp.json"), (".cursor", "mcp.json")]

    /// Never read or written by a mod (docs/39 section 6.2): secrets, keys, credentials and git's own folder.
    static func readDenied(_ part: String) -> Bool {
        let name = fold(part)
        return secretNames.contains(name) || secretSuffixes.contains { name.hasSuffix($0) } || secretPrefixes.contains { name.hasPrefix($0) }
            || name.contains("secret") || (name.hasPrefix("serviceaccount") && name.hasSuffix(".json"))
    }

    /// Files a tool runs or an agent reads as its orders, by name, wherever they sit (folded).
    static let runsCode: Set<String> = ["claude.md", "agents.md", "agents.override.md", "agent.md", "gemini.md", "crush.md", "qwen.md", "warp.md",
                                        "opencode.json", "opencode.jsonc", "crush.json", "makefile", "gnumakefile", "justfile", "rakefile",
                                        "taskfile.yml", "taskfile.yaml", "jenkinsfile", "azure-pipelines.yml", "bitbucket-pipelines.yml",
                                        "appveyor.yml", "buildspec.yml", "cloudbuild.yaml", "netlify.toml", "vercel.json", "devbox.json"]
    /// Kinds of file macOS runs, or opens as a program, when the person opens one: never written nor dragged out.
    static let opensToRun: Set<String> = ["terminal", "command", "tool", "webloc", "fileloc", "inetloc", "scpt", "scptd", "workflow", "app",
                                          "pkg", "mpkg"]

    /// Whether opening a file named `part` (or anything inside a folder named so) runs something.
    static func runsOnOpen(_ part: String) -> Bool {
        let name = fold(part)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return opensToRun.contains(String(name[name.index(after: dot)...]))
    }

    /// Never written by a mod: what reads can't touch, any hidden part (`.claude`, `.mcp.json`, `.husky`, `.vscode`,
    /// `.github`, `.git/hooks`, `.envrc`, a tool's dotfile), what runs code or steers an agent by its name, and a file
    /// that runs when opened.
    static func writeDenied(_ part: String) -> Bool {
        let name = fold(part)
        let lefthook = name.hasPrefix("lefthook") && [".yml", ".yaml", ".json", ".toml"].contains { name.hasSuffix($0) }
        let mise = name.hasPrefix("mise") && name.hasSuffix(".toml")
        return readDenied(part) || name.hasPrefix(".") || runsCode.contains(name) || (name.hasPrefix("claude.") && name.hasSuffix(".md"))
            || lefthook || mise || name.hasSuffix(".code-workspace") || runsOnOpen(part)
    }

    /// Why a mod may not reach `parts`, if it may not.
    static func refusal(_ parts: [String], writing: Bool) -> BrokerRefusal? {
        if let part = parts.first(where: readDenied) {
            return BrokerRefusal("\(PartFinding.plain(part, limit: 40)) is never read or written by a mod (secrets, keys, git's own folder)")
        }
        let folded = parts.map(fold)
        for (first, second) in secretPairs where zip(folded, folded.dropFirst()).contains(where: { $0 == first && $1 == second }) {
            return BrokerRefusal("\(first)/\(second) is never read or written by a mod (it holds an agent's servers and tokens)")
        }
        if writing, let part = parts.first(where: writeDenied) {
            return BrokerRefusal("\(PartFinding.plain(part, limit: 40)) is never written by a mod: hidden files and what runs code or steers an agent stay the person's")
        }
        return nil
    }

    /// Whether `parts` match a `files:<glob>` glob: `*` and `?` inside one part, `**` any number of parts. A hidden part
    /// is matched only by the same name written out (`files:.foo/**`); no wildcard and no `**` ever reaches one.
    static func matches(_ glob: String, _ parts: [String]) -> Bool {
        let pattern = glob.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var table = Array(repeating: Array(repeating: false, count: parts.count + 1), count: pattern.count + 1)
        table[pattern.count][parts.count] = true
        for i in stride(from: pattern.count - 1, through: 0, by: -1) {
            for j in stride(from: parts.count, through: 0, by: -1) {
                guard j < parts.count else {
                    table[i][j] = pattern[i] == "**" && table[i + 1][j]
                    continue
                }
                let hidden = parts[j].hasPrefix(".")
                if pattern[i] == "**" {
                    table[i][j] = table[i + 1][j] || (!hidden && table[i][j + 1])
                } else if hidden {
                    table[i][j] = pattern[i] == parts[j] && table[i + 1][j + 1]
                } else {
                    table[i][j] = part(pattern[i], parts[j]) && table[i + 1][j + 1]
                }
            }
        }
        return table[0][0]
    }

    /// One part against one pattern part: `*` any run, `?` one character.
    static func part(_ pattern: String, _ name: String) -> Bool {
        let p = Array(pattern.unicodeScalars), n = Array(name.unicodeScalars)
        var table = Array(repeating: Array(repeating: false, count: n.count + 1), count: p.count + 1)
        table[p.count][n.count] = true
        for i in stride(from: p.count - 1, through: 0, by: -1) {
            for j in stride(from: n.count, through: 0, by: -1) {
                switch p[i] {
                case "*": table[i][j] = table[i + 1][j] || (j < n.count && table[i][j + 1])
                case "?": table[i][j] = j < n.count && table[i + 1][j + 1]
                default: table[i][j] = j < n.count && p[i] == n[j] && table[i + 1][j + 1]
                }
            }
        }
        return table[0][0]
    }

    /// Whether a `reads` or `writes` list names files at all.
    static func namesFiles(_ grants: [String]) -> Bool { grants.contains { PartPowers.filesGlob($0) != nil } }

    /// Whether a `reads` or `writes` list covers `parts`: `files` covers the project's visible files (no hidden part),
    /// `files:<glob>` its glob.
    static func covers(_ grants: [String], _ parts: [String]) -> Bool {
        grants.contains { value in
            guard let glob = PartPowers.filesGlob(value) else { return false }
            return glob.map { matches($0, parts) } ?? !parts.contains { $0.hasPrefix(".") }
        }
    }

    /// Folders the system and other apps keep, as real paths (`/etc` is `/private/etc`): never handed to a mod, nor
    /// anything inside them.
    static let systemFolders = ["/System", "/Library", "/private/etc", "/private/var/db", "/private/var/root", "/private/var/log", "/usr", "/bin",
                                "/sbin", "/dev", "/cores", "/Applications", "/Volumes/Recovery"]

    /// Why a folder may not be a root a mod's files or commands are reached in (a project, a picked folder), in words for
    /// the person: the whole disk, the home folder or one that holds it (Coral's own Home project is the home folder),
    /// `~/Library`, a system folder, a hidden folder of home (`~/.claude`, `~/.ssh`, `~/.config/gh`) or a path through
    /// a folder that holds secrets by its exact name (`.ssh`, `.aws`, `.claude`, `secretNames`; not a project merely
    /// named `secret-santa`). The last two because every later check looks only below the root (V1.6 security audit: a
    /// project at `~/.claude` let a mod write `settings.json`). An agent's worktree under `.claude/worktrees` is refused
    /// too, on purpose (the user, 2026-11-18): mods stay out of folders agents keep their settings in. `real` and `home`
    /// are real paths.
    static func rootRefusal(_ real: String, home: String) -> String? {
        if real == "/" { return "The whole disk is never handed to a mod." }
        if RealPath.isInside(home, real) { return "Your home folder is never handed to a mod: open the project's own folder." }
        if RealPath.isInside(real, home + "/Library") { return "~/Library holds your apps' data and keys, so it is never handed to a mod." }
        if systemFolders.contains(where: { RealPath.isInside(real, $0) }) { return "A system folder is never handed to a mod." }
        if RealPath.isInside(real, home), real.dropFirst(home.count + 1).hasPrefix(".") { return "A hidden folder of your home holds settings and keys, so it is never handed to a mod." }
        if let part = real.split(separator: "/").map(String.init).first(where: { secretNames.contains(fold($0)) }) {
            return "\(PartFinding.plain(part, limit: 40)) holds keys or secrets, so it is never handed to a mod."
        }
        return nil
    }

    /// Why a folder the person picked is not handed to a mod (docs/39 section 6.3): what no root may be, a hidden folder of
    /// the home folder (`~/.config`, `~/.kube`), one of `refused` (the system's temporary folders), a path with a secret's
    /// name in it.
    static func pickRefusal(_ real: String, home: String, refused: [String] = ["/private/var/folders"]) -> String? {
        if let refusal = rootRefusal(real, home: home) { return refusal.replacingOccurrences(of: ": open the project's own folder.", with: ". Pick the folder it needs.") }
        if refused.contains(where: { RealPath.isInside(real, $0) }) { return "A system folder is never handed to a mod." }
        // A picked folder is held closer still: any part with a secret's look (`id_…`, `….pem`, `secret`).
        if let part = real.split(separator: "/").map(String.init).first(where: readDenied) {
            return "\(PartFinding.plain(part, limit: 40)) holds keys or secrets, so it is never handed to a mod."
        }
        return nil
    }

    /// A read or write past the mod's 8 MB a minute: tried again when the minute is over.
    static let overBudget = BrokerRefusal("more than 8 MB of files in a minute; it is read again when the minute is over", counts: false, retryable: true)

    /// Text a mod may be handed or may write: UTF-8 with no NUL.
    static func isText(_ data: Data) -> Bool {
        !data.contains(0) && String(data: data, encoding: .utf8) != nil
    }
}

/// File work by descriptor, never by a path the file system resolves again: each folder is opened from the one above
/// it without following a link, so a link put in place after a check is never gone through.
enum ModFileIO {
    static let folderFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// A folder by its real path.
    static func open(_ path: String) -> Int32? {
        let fd = Darwin.open(path, folderFlags)
        return fd >= 0 ? fd : nil
    }

    /// The folder `folders` down from `dir`, never through a link; the caller closes it. `create`: makes what is missing
    /// with that mode.
    static func walk(_ dir: Int32, _ folders: [String], create: mode_t? = nil) -> Result<Int32, BrokerRefusal> {
        var current = dup(dir)
        guard current >= 0 else { return .failure(BrokerRefusal("the folder can't be opened", counts: false)) }
        for name in folders {
            var next = openat(current, name, folderFlags)
            if next < 0, errno == ENOENT, let mode = create {
                if mkdirat(current, name, mode) != 0, errno != EEXIST {
                    close(current)
                    return .failure(BrokerRefusal("a folder can't be made there", counts: false))
                }
                next = openat(current, name, folderFlags)
            }
            let failure = errno
            close(current)
            guard next >= 0 else { return .failure(refusal(failure)) }
            current = next
        }
        return .success(current)
    }

    static func refusal(_ code: Int32) -> BrokerRefusal {
        switch code {
        case ENOENT: BrokerRefusal("no such file", counts: false)
        case ELOOP, ENOTDIR: BrokerRefusal("a link stands there: a link is never followed here")
        default: BrokerRefusal("it can't be opened", counts: false)
        }
    }

    /// The text of `name` in `dir`: a plain file, not a link, at most `limit` bytes, UTF-8 with no NUL.
    static func read(_ dir: Int32, _ name: String, limit: Int = ModFileRules.readBytes, room: Int = .max) -> Result<Data, BrokerRefusal> {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(refusal(errno)) }
        defer { close(fd) }
        return readOpen(fd, limit: limit, room: room)
    }

    /// `room`: what the mod's minute has left; a file that fits a read but not the minute is a retryable refusal.
    static func readOpen(_ fd: Int32, limit: Int, room: Int = .max) -> Result<Data, BrokerRefusal> {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return .failure(BrokerRefusal("not a plain file (a folder, a device or a pipe is never read)"))
        }
        // Another name for the same file (a hard link) may be anything on the disk: `~/.ssh/id_rsa` under `notes.md`.
        guard info.st_nlink <= 1 else { return .failure(BrokerRefusal("the file has other names (a hard link), so it is never read")) }
        guard info.st_size <= off_t(limit) else { return .failure(BrokerRefusal("larger than \(limit >> 20) MB, so it is not read", counts: false)) }
        guard info.st_size <= off_t(room) else { return .failure(ModFileRules.overBudget) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return .failure(BrokerRefusal("it can't be read", counts: false)) }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        guard data.count <= limit else { return .failure(BrokerRefusal("larger than \(limit >> 20) MB, so it is not read", counts: false)) }
        guard ModFileRules.isText(data) else { return .failure(BrokerRefusal("not text (UTF-8 with no NUL), so it is not read", counts: false)) }
        return .success(data)
    }

    enum Written: Equatable {
        case written
        /// `expected` was not what the file holds now: this is what it holds.
        case stale(current: String?)
    }

    /// Writes `data` as `name` in `dir`: to a new file beside it, renamed over it, so a reader sees all of the old or
    /// all of the new. Never through a link (a link there is refused, and one put there after the check is replaced,
    /// not followed), never a file with other names (a hard link), never one that can be run, and never with an
    /// execute bit: a new file is 0644, an old one keeps its read and write bits.
    static func write(_ dir: Int32, _ name: String, _ data: Data, expected: String?) -> Result<Written, BrokerRefusal> {
        var info = stat()
        var mode: mode_t = 0o644
        var exists = false
        if fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            switch info.st_mode & S_IFMT {
            case S_IFLNK: return .failure(BrokerRefusal("a link is never written through"))
            case S_IFREG: break
            default: return .failure(BrokerRefusal("not a plain file"))
            }
            guard info.st_nlink <= 1 else { return .failure(BrokerRefusal("the file has other names (a hard link), so it is never written")) }
            guard info.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH) == 0 else { return .failure(BrokerRefusal("the file can be run, so a mod never changes it")) }
            mode = info.st_mode & 0o666
            exists = true
        } else if errno != ENOENT {
            return .failure(BrokerRefusal("it can't be checked", counts: false))
        }
        if let expected {
            let current: String
            if exists {
                switch read(dir, name) {
                case .success(let bytes): current = String(decoding: bytes, as: UTF8.self)
                case .failure(let refusal): return .failure(refusal)
                }
            } else {
                current = ""
            }
            guard current == expected else { return .success(.stale(current: current)) }
        }
        let temp = ".coral-write-" + UUID().uuidString
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { return .failure(BrokerRefusal("the folder can't be written to", counts: false)) }
        var ok = fchmod(fd, mode & 0o666) == 0
        // Marked as come from elsewhere, as a download is: Gatekeeper asks before anything in it is opened as a program.
        if ok { ok = quarantine(fd) }
        if ok {
            ok = data.withUnsafeBytes { raw -> Bool in
                var offset = 0
                while offset < raw.count {
                    let count = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
        }
        if ok { ok = fsync(fd) == 0 }
        close(fd)
        guard ok, renameat(dir, temp, dir, name) == 0 else {
            unlinkat(dir, temp, 0)
            return .failure(BrokerRefusal("it can't be written", counts: false))
        }
        return .success(.written)
    }

    /// The quarantine mark macOS puts on what an app brought in (`com.apple.quarantine`), naming Coral Terminal.
    static func quarantine(_ fd: Int32) -> Bool {
        let value = String(format: "0081;%08x;Coral Terminal;", UInt32(Date().timeIntervalSince1970))
        return value.withCString { fsetxattr(fd, "com.apple.quarantine", $0, strlen($0), 0, 0) } == 0
    }

    struct Entry: Equatable {
        let parts: [String]
        let size: Int
        let modified: Date
    }

    /// The plain files under `dir` (which is `base` inside its folder) whose path from the folder matches `glob` and
    /// `allow`: never through a link, never into a hidden or denied part, at most `ModFileRules.listEntries`.
    static func list(_ dir: Int32, base: [String], glob: String, allow: ([String]) -> Bool) -> [Entry] {
        var found: [Entry] = []
        var visits = 0
        func walk(_ fd: Int32, _ here: [String]) {
            guard let stream = fdopendir(dup(fd)) else { return }
            defer { closedir(stream) }
            var names: [String] = []
            while let entry = readdir(stream) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
                names.append(name)
            }
            for name in names.sorted() {
                visits += 1
                guard visits <= ModFileRules.listVisits, found.count < ModFileRules.listEntries else { return }
                guard name != ".", name != "..", !name.hasPrefix("."), !ModFileRules.readDenied(name) else { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                let parts = here + [name]
                switch info.st_mode & S_IFMT {
                case S_IFREG:
                    if ModFileRules.matches(glob, parts), allow(parts) {
                        found.append(Entry(parts: parts, size: Int(info.st_size),
                                           modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))))
                    }
                case S_IFDIR:
                    guard parts.count < ModFileRules.listDepth else { continue }
                    let child = openat(fd, name, folderFlags)
                    guard child >= 0 else { continue }
                    walk(child, parts)
                    close(child)
                default: continue
                }
            }
        }
        walk(dir, base)
        return found
    }
}

// MARK: Picked folders (`mod_picked`)

/// The folders a person picked for each mod, by the mod's id, each picked id (`p1`) behind its author's mark when it has
/// one (`ModFiles.pickedRows`), so another author's mod given the same id later inherits nothing. Forgotten with the
/// mod, every author's (`ModPowerStore.forgetKept`, `forgetPicked`).
protocol ModPickedStore: AnyObject, Sendable {
    func picked(mod: String) -> [(id: String, path: String)]
    func setPicked(mod: String, id: String, path: String, at: Date)
    func forgetPicked(mod: String)
}

final class MemoryPickedStore: ModPickedStore, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [String: [(id: String, path: String)]] = [:]
    func picked(mod: String) -> [(id: String, path: String)] { lock.withLock { rows[mod] ?? [] } }
    func setPicked(mod: String, id: String, path: String, at: Date) {
        lock.withLock {
            rows[mod, default: []].removeAll { $0.id == id }
            rows[mod, default: []].append((id, path))
        }
    }
    func forgetPicked(mod: String) { lock.withLock { rows[mod] = nil } }
}

extension TerminalDatabase: ModPickedStore {
    func picked(mod: String) -> [(id: String, path: String)] {
        let rows = (try? writer.read { db in try Row.fetchAll(db, sql: "SELECT id, path FROM mod_picked WHERE mod = ? ORDER BY picked_at", arguments: [mod]) }) ?? []
        return rows.map { (id: $0["id"], path: $0["path"]) }
    }

    func setPicked(mod: String, id: String, path: String, at: Date) {
        try? writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO mod_picked (mod, id, path, picked_at) VALUES (?, ?, ?, ?)",
                           arguments: [mod, id, path, at.timeIntervalSince1970])
        }
    }

    func forgetPicked(mod: String) {
        try? writer.write { db in
            try db.execute(sql: "DELETE FROM mod_picked WHERE mod = ?", arguments: [mod])
        }
    }
}

// MARK: The broker's file side

/// A place resolved for one use: its folder's real path and, for the project, the grants that cover its files.
struct ModFileRoot: Sendable {
    struct Grants: Sendable {
        let reads: [String]
        let writes: [String]
    }

    let place: ModFilePlace
    let path: String
    /// The project's grants for files; nil for the other places, which need none.
    let grants: Grants?

    /// The parts of `path` inside this root that a read may use: a project's or a picked folder's links resolved and
    /// still inside (never for the data folder), each part checked against the deny list and the grant's glob, as
    /// given and as resolved. File work: call it off the main thread where it can be.
    func readable(_ path: String, folder: Bool = false) -> Result<[String], BrokerRefusal> {
        let given: [String]
        switch ModFileRules.parts(path, folder: folder) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let parts): given = parts
        }
        if let refusal = ModFileRules.refusal(given, writing: false) { return .failure(refusal) }
        if let grants, !ModFileRules.covers(grants.reads, given) {
            return .failure(BrokerRefusal("\(PartFinding.plain(path, limit: 120)) is outside the files this mod may read"))
        }
        guard place != .data else { return .success(given) }
        guard let real = RealPath.of(self.path + (given.isEmpty ? "" : "/" + given.joined(separator: "/"))) else {
            return .failure(BrokerRefusal("no such file", counts: false))
        }
        guard RealPath.isInside(real, self.path) else { return .failure(BrokerRefusal("it leads outside its folder")) }
        let resolved = real == self.path ? [] : real.dropFirst(self.path.count + 1).split(separator: "/").map(String.init)
        if let refusal = ModFileRules.refusal(resolved, writing: false) { return .failure(refusal) }
        if let grants, !ModFileRules.covers(grants.reads, resolved) {
            return .failure(BrokerRefusal("it leads outside the files this mod may read"))
        }
        return .success(resolved)
    }

    /// The text of `path`, at most 1 MB and at most `room` bytes (else `ModFileRules.overBudget`). File work.
    func load(_ path: String, room: Int) -> Result<Data, BrokerRefusal> {
        readable(path).flatMap { parts in
            guard let name = parts.last else { return .failure(BrokerRefusal("a folder is listed, not read", counts: false)) }
            guard let top = ModFileIO.open(self.path) else { return .failure(BrokerRefusal("its folder can't be opened", counts: false)) }
            defer { close(top) }
            return ModFileIO.walk(top, Array(parts.dropLast())).flatMap { dir in
                defer { close(dir) }
                return ModFileIO.read(dir, name, room: room)
            }
        }
    }

    /// The files of `glob` (`{ list: "docs/*.md" }`), within what the mod may read. File work.
    func list(_ glob: String) -> Result<[ModFileIO.Entry], BrokerRefusal> {
        let parts: [String]
        switch ModFileRules.parts(glob) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let given): parts = given
        }
        guard glob.utf8.count <= 200, glob.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_./*?".contains($0)) }),
              !parts.contains(where: { $0.hasPrefix(".") && ($0.contains("*") || $0.contains("?")) }) else {
            return .failure(BrokerRefusal("a list is a glob of letters, digits and - _ . / * ?, and a hidden part is written out"))
        }
        let base = Array(parts.prefix { !$0.contains("*") && !$0.contains("?") }.prefix(parts.count - 1))
        if let refusal = ModFileRules.refusal(base, writing: false) { return .failure(refusal) }
        guard let top = ModFileIO.open(path) else { return .failure(BrokerRefusal("its folder can't be opened", counts: false)) }
        defer { close(top) }
        let reads = grants?.reads
        return ModFileIO.walk(top, base).map { dir in
            defer { close(dir) }
            return ModFileIO.list(dir, base: base, glob: glob) { parts in reads.map { ModFileRules.covers($0, parts) } ?? true }
        }
    }
}

/// The app's file broker for mods (docs/39 section 6): `file.read`, `file.write`, `folder.pick`, drops and drags.
/// One per `PartsManager` (`of(_:)`); `ModFileFeed` reads through it.
@MainActor
final class ModFiles {
    typealias Root = ModFileRoot

    /// A file the person dropped on a node, as it was then: read again only while it is the same file.
    struct Dropped {
        let path: String
        let name: String
        let size: Int
        let device: dev_t
        let inode: ino_t
        let at: Date
    }

    private weak var manager: PartsManager?
    /// Where each mod's own data folder is made: `ModData` in the app's support folder.
    var dataRoot: URL = AgentGuard.appSupportFolder.appendingPathComponent("ModData", isDirectory: true)
    var home: String = RealPath.of(FileManager.default.homeDirectoryForCurrentUser.path) ?? FileManager.default.homeDirectoryForCurrentUser.path
    var picked: ModPickedStore = (TerminalSettings.shared.database as ModPickedStore?) ?? MemoryPickedStore()
    /// Folders never picked besides `ModFileRules.pickRefusal`'s own: the system's temporary folders. Tests clear it.
    var pickRefused = ["/private/var/folders"]
    var now: () -> Date = { Date() }
    /// Shows the system folder picker with `message`; nil when the person cancelled. Tests put their own here.
    var chooseFolder: @MainActor (_ message: String) async -> URL? = ModFiles.systemPicker

    private var dropped: [String: [String: Dropped]] = [:]
    private var droppedCount: [String: Int] = [:]
    private var bytesUsed: [String: [(at: Date, bytes: Int)]] = [:]
    private var picking: Set<String> = []

    private static let instances = NSMapTable<PartsManager, ModFiles>.weakToStrongObjects()

    init(manager: PartsManager?) {
        self.manager = manager
    }

    /// The file broker of `manager`.
    static func of(_ manager: PartsManager) -> ModFiles? { instances.object(forKey: manager) }

    static func register(_ manager: PartsManager) {
        let files = ModFiles(manager: manager)
        instances.setObject(files, forKey: manager)
        manager.handle("file.read") { [weak files] effect, context in files?.read(effect, context) ?? .refused("Coral is closing") }
        manager.handle("file.write") { [weak files] effect, context in files?.write(effect, context) ?? .refused("Coral is closing") }
        manager.handle("folder.pick") { [weak files] effect, context in files?.pick(effect, context) ?? .refused("Coral is closing") }
        manager.observeCopies { [weak files] change in
            if case .removed(let mod) = change { files?.forget(mod) }
        }
    }

    // MARK: Names

    /// What a mod's own folder and picked folders are kept under: its id, and a mark of its author when it has one, so a
    /// mod of another author installed later under the same id starts with nothing.
    nonisolated static func storageKey(_ manifest: PartManifest) -> String {
        guard let author = manifest.author else { return manifest.id }
        let digest = SHA256.hash(data: Data((author.name + "\u{0}" + (author.key ?? "")).utf8))
        return manifest.id + "~" + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The author's mark of `storageKey` ("" for a mod with no author).
    nonisolated static func authorMark(_ manifest: PartManifest) -> String {
        let key = storageKey(manifest)
        return key == manifest.id ? "" : String(key.dropFirst(manifest.id.count + 1))
    }

    /// The folders picked for this mod and author: `mod_picked` keeps the id in its `mod` column (so the launch's sweep
    /// of mods gone while Coral was closed knows it) and the author's mark in front of each picked id (`a1b2…/p1`).
    func pickedRows(_ manifest: PartManifest) -> [(id: String, path: String)] {
        let mark = Self.authorMark(manifest)
        return picked.picked(mod: manifest.id).compactMap { row in
            if mark.isEmpty { return row.id.contains("/") ? nil : row }
            return row.id.hasPrefix(mark + "/") ? (String(row.id.dropFirst(mark.count + 1)), row.path) : nil
        }
    }

    nonisolated static func isStorageKey(_ key: String) -> Bool {
        let parts = key.split(separator: "~", omittingEmptySubsequences: false).map(String.init)
        return PartFiles.isID(parts[0])
            && (parts.count == 1 || (parts.count == 2 && parts[1].count == 12 && parts[1].allSatisfy { $0.isHexDigit && !$0.isUppercase }))
    }

    /// Names Coral never shows as a mod's in its own words (the drop pill, VoiceOver): an app's, or Coral's own.
    nonisolated static let takenNames: Set<String> = ["finder", "coral", "coral terminal", "coral island", "coral hq", "system settings",
                                                       "system preferences", "apple", "macos", "terminal", "dock", "safari", "mail", "keychain access"]

    /// A mod's name as Coral says it: plain, at most 60 characters, and never an app's or Coral's ("a mod" then).
    nonisolated static func displayName(_ name: String) -> String {
        let plain = PartFinding.plain(name, limit: 60).trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = ModFileRules.fold(plain).components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
        guard !plain.isEmpty, !takenNames.contains(folded), !folded.hasPrefix("coral") else { return "a mod" }
        return plain
    }

    // MARK: Places

    /// Resolves `place` for `manifest` in its copy's project (`project`: the project's id): its folder's real path, or
    /// why it can't be used. Nothing while the mod is paused. The project needs `reads` or `writes: files`, the person's
    /// yes there, and a folder that is a project's (never the home folder, which Coral's Home project is, nor what holds
    /// it, `~/Library` or a system folder); a picked folder is checked again; the data folder is made when missing.
    func root(_ place: ModFilePlace, mod manifest: PartManifest, project: String?) -> Result<Root, BrokerRefusal> {
        if let broker = manager?.broker, broker.paused.contains(manifest.id) {
            return .failure(BrokerRefusal("the mod is paused after refusals", counts: false))
        }
        switch place {
        case .project:
            let powers = manifest.powers
            guard ModFileRules.namesFiles(powers.reads) || ModFileRules.namesFiles(powers.writes) else {
                return .failure(BrokerRefusal("reads or writes: files is not under powers in mod.json"))
            }
            guard let manager, let broker = manager.broker, let project, let folder = manager.projectFolder?(project),
                  let real = RealPath.of(folder) else {
                return .failure(BrokerRefusal("the copy shows no project with a folder", counts: false))
            }
            if let refusal = ModFileRules.rootRefusal(real, home: home) { return .failure(BrokerRefusal(refusal, counts: false)) }
            guard broker.validGrant(manifest, project: real) != nil else {
                return .failure(BrokerRefusal("the mod has no yes for these powers in this project", counts: false))
            }
            return .success(Root(place: place, path: real, grants: .init(reads: powers.reads, writes: powers.writes)))
        case .data:
            return dataFolder(Self.storageKey(manifest)).map { Root(place: place, path: $0, grants: nil) }
        case .picked(let id):
            guard let row = pickedRows(manifest).first(where: { $0.id == id }) else {
                return .failure(BrokerRefusal("no folder was picked as \(id) for this mod", counts: false))
            }
            // Its real path, again: a folder swapped for a link since, or moved, is not what the person picked.
            guard let real = RealPath.of(row.path), real == row.path else {
                return .failure(BrokerRefusal("the picked folder moved or became a link: pick it again", counts: false))
            }
            if let refusal = ModFileRules.pickRefusal(real, home: home, refused: pickRefused) { return .failure(BrokerRefusal(refusal)) }
            return .success(Root(place: place, path: real, grants: nil))
        case .dropped:
            return .failure(BrokerRefusal("a dropped file is read on its own, not as a folder", counts: false))
        }
    }

    /// `root(_:mod:project:)` for an act; a project that can't be used is written to the power log as refused.
    private func rootNoted(_ place: ModFilePlace, _ context: ModEffectContext, summary: String) -> Result<Root, BrokerRefusal> {
        let found = root(place, mod: context.manifest, project: context.project)
        if place == .project, case .failure(let refusal) = found {
            noteProject(mod: context.mod, power: summary.hasPrefix("write") ? "writes.files" : "reads.files", summary: summary, .failure(refusal))
        }
        return found
    }

    /// `ModData/<key>/`, 0700, made when missing; neither it nor the folder above it may be a link or another user's.
    func dataFolder(_ key: String) -> Result<String, BrokerRefusal> {
        guard Self.isStorageKey(key) else { return .failure(BrokerRefusal("not a mod's id")) }
        let base = dataRoot.path
        try? FileManager.default.createDirectory(atPath: (base as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        for path in [base, base + "/" + key] {
            if mkdir(path, 0o700) != 0, errno != EEXIST { return .failure(BrokerRefusal("the mod's folder can't be made", counts: false)) }
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == geteuid() else {
                return .failure(BrokerRefusal("the mod's folder is not a plain folder of yours"))
            }
            if info.st_mode & 0o777 != 0o700 { chmod(path, 0o700) }
        }
        guard let real = RealPath.of(base + "/" + key) else { return .failure(BrokerRefusal("the mod's folder can't be made", counts: false)) }
        return .success(real)
    }

    /// A mod's own folder holds at most this much, in this many files and folders.
    nonisolated static let dataFolderBytes = 64 << 20
    nonisolated static let dataFolderEntries = 2_000

    /// Why `adding` bytes would overfill a mod's own folder, if it would; never through a link.
    nonisolated static func dataFolderFull(_ path: String, adding: Int) -> BrokerRefusal? {
        var bytes = adding, entries = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isSymbolicLinkKey]
        guard let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys) else { return nil }
        for case let url as URL in walk {
            entries += 1
            bytes += (try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0
            if entries >= dataFolderEntries || bytes > dataFolderBytes {
                return BrokerRefusal("the mod's own folder is full (\(dataFolderBytes >> 20) MB, \(dataFolderEntries) files)", counts: false)
            }
        }
        return nil
    }

    /// The mod is gone: its own folders (every author's under the id) go with it, and so does every file dropped on it.
    func forget(_ mod: String) {
        dropped[mod] = nil
        droppedCount[mod] = nil
        bytesUsed[mod] = nil
        picked.forgetPicked(mod: mod)
        guard PartFiles.isID(mod) else { return }
        // removeItem takes a link away, never what it points at.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dataRoot.path)) ?? []
        for name in names where name == mod || name.hasPrefix(mod + "~") {
            try? FileManager.default.removeItem(at: dataRoot.appendingPathComponent(name, isDirectory: true))
        }
    }

    // MARK: Reading

    /// `root.readable`, kept for callers on the main actor.
    func readable(_ path: String, in root: Root, folder: Bool = false) -> Result<[String], BrokerRefusal> {
        root.readable(path, folder: folder)
    }

    /// The text of `path` in `root` for `mod`, counted against its minute's bytes and, in a project, written to the
    /// power log with its path and size. `scheduled`: a view's data entry read it, not the mod's act: its refusals never
    /// count toward the pause.
    func readText(_ path: String, in root: Root, mod: String, logged: Bool = true, scheduled: Bool = false) -> Result<Data, BrokerRefusal> {
        let result = root.load(path, room: roomLeft(mod))
        finishRead(path, in: root, mod: mod, result.map(\.count), logged: logged, scheduled: scheduled)
        return result
    }

    /// What `readText` does after the file work: the minute's bytes and the power log.
    func finishRead(_ path: String, in root: Root, mod: String, _ result: Result<Int, BrokerRefusal>, logged: Bool, scheduled: Bool) {
        spend((try? result.get()) ?? 0, for: mod)
        if logged { note(root, mod: mod, power: "reads.files", summary: "read " + path, result, scheduled: scheduled) }
    }

    /// A dropped file's text, while it is still the file that was dropped and its 10 minutes last.
    func readDropped(_ id: String, mod: String) -> Result<Data, BrokerRefusal> {
        if let broker = manager?.broker, broker.paused.contains(mod) { return .failure(BrokerRefusal("the mod is paused after refusals", counts: false)) }
        guard let file = dropped[mod]?[id] else { return .failure(BrokerRefusal("no file was dropped as \(id), or its 10 minutes are over", counts: false)) }
        guard now().timeIntervalSince(file.at) < ModFileRules.droppedFor else {
            dropped[mod]?[id] = nil
            return .failure(BrokerRefusal("no file was dropped as \(id), or its 10 minutes are over", counts: false))
        }
        let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(BrokerRefusal("the dropped file is gone", counts: false)) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == file.device, info.st_ino == file.inode else {
            return .failure(BrokerRefusal("the dropped file was replaced since"))
        }
        let result = ModFileIO.readOpen(fd, limit: ModFileRules.readBytes, room: roomLeft(mod))
        spend((try? result.get().count) ?? 0, for: mod)
        return result
    }

    /// `file.read` (`readFile(path, { in, parse, onResult })`): the text, parsed as a run entry's output is
    /// (`ModData.value`), comes back to `onResult` as `{ ok: true, path, value, size, truncated }`, or
    /// `{ ok: false, error }`. At most `resultBytes` of it, as JSON, rides in the event.
    func read(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let path = effect.args["path"]?.string ?? ""
        let onResult = effect.args["onResult"]?.string
        // K12a: herdr's `on`, this Mac only; another machine is answered with the words.
        if let other = ModMachine.refusal(effect.args["on"], key: "on") { return answer(context, onResult, .failure(BrokerRefusal(other, counts: false))) }
        guard let place = ModFilePlace(effect.args["in"]?.string ?? "project") else {
            return answer(context, onResult, .failure(BrokerRefusal("in is \"project\", \"data\", \"picked:<id>\" or \"dropped:<id>\"")))
        }
        guard let parse = ModData.Parse(rawValue: effect.args["parse"]?.string ?? "text") else {
            return answer(context, onResult, .failure(BrokerRefusal("parse is \"text\", \"json\" or \"lines\"")))
        }
        let result: Result<Data, BrokerRefusal>
        if case .dropped(let id) = place {
            result = readDropped(id, mod: context.mod)
        } else {
            result = rootNoted(place, context, summary: "read " + path).flatMap { readText(path, in: $0, mod: context.mod) }
        }
        let value = result.flatMap { data -> Result<JSONValue, BrokerRefusal> in
            Self.parsed(data, parse, cap: ModFileRules.resultBytes).map { value in
                .object(["ok": .bool(true), "path": .string(path), "value": value.value, "size": .number(Double(data.count)),
                         "truncated": .bool(value.truncated)])
            }
        }
        return answer(context, onResult, value)
    }

    /// Text as `parse` says, through `ModData.value` (so `lines` splits `\r\n` as a run entry's does), at most `cap`
    /// bytes as JSON: text and lines are cut on a character's edge until they fit; JSON is never cut.
    nonisolated static func parsed(_ data: Data, _ parse: ModData.Parse, cap: Int) -> Result<(value: JSONValue, truncated: Bool), BrokerRefusal> {
        var input = data
        var truncated = false
        for _ in 0..<16 {
            let size: Int
            switch ModData.value(of: input, as: parse) {
            case .success(let value):
                size = (try? JSONEncoder().encode(value).count) ?? .max
                if size <= cap { return .success((value, truncated)) }
                if parse == .json { return .failure(BrokerRefusal("the JSON is larger than \(cap / 1024) KB", counts: false)) }
            case .failure(let failure):
                if parse == .json { return .failure(BrokerRefusal(failure.reason.replacingOccurrences(of: "its output", with: "the file"), counts: false)) }
                size = max(input.count * 2, cap + 1)
            }
            // Cut to what should fit, with room for the escapes JSON adds, and to a character's edge.
            var cut = input.prefix(max(0, Int(Double(input.count) * Double(cap) / Double(size) * 0.9)))
            while String(data: cut, encoding: .utf8) == nil, !cut.isEmpty { cut = cut.dropLast() }
            input = Data(cut)
            truncated = true
        }
        return .failure(BrokerRefusal("the file can't be made small enough to hand over", counts: false))
    }

    // MARK: Writing

    /// `file.write` (`writeFile(path, text, { in, expected, onResult })`): to the project (with `writes: files` and a
    /// person's activation, which the dispatcher checked) or the mod's own data folder. A stale `expected` changes
    /// nothing and hands back `{ ok: false, error, current, truncated }`; `expected` needs a read grant over the file.
    func write(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let path = effect.args["path"]?.string ?? ""
        let onResult = effect.args["onResult"]?.string
        if let other = ModMachine.refusal(effect.args["on"], key: "on") { return answer(context, onResult, .failure(BrokerRefusal(other, counts: false))) }
        guard let place = ModFilePlace(effect.args["in"]?.string ?? "project"), place == .project || place == .data else {
            return answer(context, onResult, .failure(BrokerRefusal("a mod writes only to the project or its own folder (in: \"project\" or \"data\")")))
        }
        let text = effect.args["text"]?.string ?? ""
        let expected = effect.args["expected"]?.string
        let result = rootNoted(place, context, summary: "write " + path).flatMap { root in
            writeText(path, text, in: root, mod: context.mod, expected: expected)
        }
        return answer(context, onResult, result.map { written in
            switch written {
            case .written: .object(["ok": .bool(true), "path": .string(path)])
            case .stale(let current):
                // What it holds now, no more than an event carries.
                {
                    let cut = (try? Self.parsed(Data((current ?? "").utf8), .text, cap: ModFileRules.resultBytes).get()) ?? (.string(""), true)
                    return .object(["ok": .bool(false), "error": .string("the file changed since it was read"), "current": cut.value,
                                    "truncated": .bool(cut.truncated)])
                }()
            }
        })
    }

    func writeText(_ path: String, _ text: String, in root: Root, mod: String, expected: String?) -> Result<ModFileIO.Written, BrokerRefusal> {
        let data = Data(text.utf8)
        let result: Result<ModFileIO.Written, BrokerRefusal> = ModFileRules.parts(path).flatMap { parts in
            if let refusal = ModFileRules.refusal(parts, writing: true) { return .failure(refusal) }
            if let grants = root.grants, !ModFileRules.covers(grants.writes, parts) {
                return .failure(BrokerRefusal("\(PartFinding.plain(path, limit: 120)) is outside the files this mod may change"))
            }
            // `expected` compares with what the file holds: with no read grant over it, that would be a way to read it.
            if expected != nil, let grants = root.grants, !ModFileRules.covers(grants.reads, parts) {
                return .failure(BrokerRefusal("expected needs reads: files over \(PartFinding.plain(path, limit: 120))"))
            }
            guard data.count <= ModFileRules.writeBytes else { return .failure(BrokerRefusal("more than 1 MB in one write", counts: false)) }
            guard !data.contains(0) else { return .failure(BrokerRefusal("text only: no NUL", counts: false)) }
            guard let room = room(for: mod), data.count <= room else { return .failure(ModFileRules.overBudget) }
            if root.place == .data, let full = Self.dataFolderFull(root.path, adding: data.count) { return .failure(full) }
            guard let top = ModFileIO.open(root.path) else { return .failure(BrokerRefusal("its folder can't be opened", counts: false)) }
            defer { close(top) }
            // Folders missing on the way are made; none of them, nor the file, is ever reached through a link.
            return ModFileIO.walk(top, Array(parts.dropLast()), create: root.place == .data ? 0o700 : 0o755).flatMap { dir in
                defer { close(dir) }
                return ModFileIO.write(dir, parts.last!, data, expected: expected)
            }
        }
        switch result {
        case .success(.written): spend(data.count, for: mod)
        case .success(.stale(let current)): spend(current?.utf8.count ?? 0, for: mod)
        case .failure: spend(0, for: mod)
        }
        note(root, mod: mod, power: "writes.files", summary: "write " + path, result.map { $0 == .written ? data.count : 0 })
        return result
    }

    // MARK: Listing

    /// The files of `glob` in `root` (`{ list: "docs/*.md" }`): `[{ path, size, modified }]`, within what the mod may
    /// read.
    func list(_ glob: String, in root: Root, mod: String, logged: Bool = true, scheduled: Bool = false) -> Result<[ModFileIO.Entry], BrokerRefusal> {
        let result = root.list(glob)
        finishList(glob, in: root, mod: mod, result.map { _ in 0 }, logged: logged, scheduled: scheduled)
        return result
    }

    func finishList(_ glob: String, in root: Root, mod: String, _ result: Result<Int, BrokerRefusal>, logged: Bool, scheduled: Bool) {
        spend(0, for: mod)
        if logged { note(root, mod: mod, power: "reads.files", summary: "list " + glob, result, scheduled: scheduled) }
    }

    // MARK: Picking a folder

    /// `folder.pick` (`pickFolder({ prompt, onResult })`), after a press, a menu item, a command or a pointer down: the
    /// system picker, naming the mod. The folder comes back as `{ ok: true, id, name }` (read as `in: "picked:<id>"`),
    /// the same id when it was picked before; `/`, `~`, `~/Library`, home's hidden folders and system folders are
    /// refused with words.
    func pick(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let mod = context.mod, manifest = context.manifest
        if let broker = manager?.broker, broker.paused.contains(mod) { return .refused("the mod is paused after refusals") }
        guard !picking.contains(mod) else { return .refused("the folder picker is already up for this mod") }
        picking.insert(mod)
        let prompt = effect.args["prompt"]?.string.map { PartFinding.plain($0, limit: 120) }
        let message = "\(Self.displayName(context.manifest.name)) asks for a folder" + (prompt.map { ": " + $0 } ?? ".")
        let onResult = effect.args["onResult"]?.string
        Task { @MainActor in
            defer { self.picking.remove(mod) }
            guard let url = await self.chooseFolder(message) else {
                _ = self.answer(context, onResult, .failure(BrokerRefusal("cancelled", counts: false)))
                return
            }
            _ = self.answer(context, onResult, self.keepPicked(url.path, for: manifest))
        }
        return .done
    }

    /// The folder at `path` kept under `key` (`storageKey`) as `p<n>` (the same id when it was picked before), or why it
    /// isn't.
    func keepPicked(_ path: String, for manifest: PartManifest) -> Result<JSONValue, BrokerRefusal> {
        guard let real = RealPath.of(path) else { return .failure(BrokerRefusal("the folder is gone", counts: false)) }
        var info = stat()
        guard stat(real, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return .failure(BrokerRefusal("not a folder", counts: false)) }
        if let refusal = ModFileRules.pickRefusal(real, home: home, refused: pickRefused) { return .failure(BrokerRefusal(refusal, counts: false)) }
        let rows = pickedRows(manifest)
        let id = rows.first(where: { $0.path == real })?.id
            ?? "p\((rows.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1)"
        let mark = Self.authorMark(manifest)
        picked.setPicked(mod: manifest.id, id: mark.isEmpty ? id : mark + "/" + id, path: real, at: now())
        return .success(.object(["ok": .bool(true), "id": .string(id), "name": .string((real as NSString).lastPathComponent)]))
    }

    /// The system's folder picker, through the trust layer as every panel is: a sheet on the window in front, else its
    /// own window.
    static func systemPicker(_ message: String) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = message
        panel.prompt = "Choose"
        return await TrustSheets.run(panel, on: NSApp.keyWindow ?? NSApp.mainWindow) == .OK ? panel.url : nil
    }

    // MARK: Drop in, drag out

    /// Files the person dropped on a copy's node: kept (`keepDropped`), and the node's handler gets
    /// `{ files: [{ id, name, size }], payload? }` as a press. False when none was taken (nothing is sent).
    @discardableResult
    func drop(_ urls: [URL], copy: String, handler: String, payload: JSONValue?, surface: String?, window: AnyHashable?) -> Bool {
        guard let manager, let mod = manager.modCopy(copy)?.mod, PartsManager.isEventName(handler) else { return false }
        if let broker = manager.broker, broker.paused.contains(mod) { return false }
        let kept = keepDropped(urls, mod: mod)
        guard !kept.isEmpty else { return false }
        var object: [String: JSONValue] = ["files": .array(kept.map { .object(["id": .string($0.id), "name": .string($0.name), "size": .number(Double($0.size))]) })]
        if let payload { object["payload"] = payload }
        manager.receive(.event(handler, payload: .object(object)), from: copy, surface: surface, window: window, activation: .press)
        return true
    }

    /// Keeps each dropped plain file (no folder, no link, no hard link, nothing on the deny list, at most 1 MB) for 10
    /// minutes as `d<n>`, as the file it is now; at most 32 a drop and 64 kept a mod, the oldest going first.
    func keepDropped(_ urls: [URL], mod: String) -> [(id: String, name: String, size: Int)] {
        let time = now()
        dropped[mod] = dropped[mod]?.filter { time.timeIntervalSince($0.value.at) < ModFileRules.droppedFor }
        var kept: [(id: String, name: String, size: Int)] = []
        for url in urls.prefix(32) where url.isFileURL {
            var info = stat()
            let name = url.lastPathComponent
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink <= 1, info.st_size <= off_t(ModFileRules.readBytes),
                  let real = RealPath.of(url.path), !real.split(separator: "/").map(String.init).contains(where: ModFileRules.readDenied) else { continue }
            let number = (droppedCount[mod] ?? 0) + 1
            droppedCount[mod] = number
            let id = "d\(number)"
            dropped[mod, default: [:]][id] = Dropped(path: real, name: name, size: Int(info.st_size), device: info.st_dev, inode: info.st_ino, at: time)
            kept.append((id, name, Int(info.st_size)))
        }
        if let all = dropped[mod], all.count > 64 {
            for (id, _) in all.sorted(by: { $0.value.at < $1.value.at }).prefix(all.count - 64) { dropped[mod]?[id] = nil }
        }
        return kept
    }

    /// The file a node's `dragFile` names, for the person to drag out of the copy. `starting`: the drag begins now (a
    /// project file is written to the power log); else it is only looked up for Coral's preview.
    func dragURL(_ path: String, copy: String, starting: Bool) -> URL? {
        guard let manager, let copy = manager.modCopy(copy) else { return nil }
        let inData = path.hasPrefix("data:")
        let root = root(inData ? .data : .project, mod: copy.manifest, project: copy.project)
        guard let url = try? root.flatMap({ Self.dragURL(inData ? String(path.dropFirst(5)) : path, in: $0) }).get() else {
            if starting, !inData { noteProject(mod: copy.mod, power: "drags.files", summary: "drag out " + path, .failure(BrokerRefusal("not a file this mod may hand out"))) }
            return nil
        }
        if starting, !inData, case .success(let found) = root {
            note(found, mod: copy.mod, power: "drags.files", summary: "drag out " + path, .success(0))
        }
        return url
    }

    /// The file `path` names in `root`: a plain file the mod may read there (a project's needs `reads: files` over it and
    /// the person's yes, which `root` checked), never a hard link, never a kind that runs when opened.
    nonisolated static func dragURL(_ path: String, in root: Root) -> Result<URL, BrokerRefusal> {
        root.readable(path).flatMap { parts in
            guard !parts.isEmpty, !parts.contains(where: ModFileRules.runsOnOpen) else { return .failure(BrokerRefusal("not a file that may be dragged out")) }
            let real = root.path + "/" + parts.joined(separator: "/")
            var info = stat()
            guard lstat(real, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink <= 1 else {
                return .failure(BrokerRefusal("not a plain file", counts: false))
            }
            return .success(URL(fileURLWithPath: real))
        }
    }

    // MARK: Limits and the log

    /// Bytes `mod` may still read or write this minute; nil when none.
    func room(for mod: String) -> Int? {
        let time = now()
        let recent = (bytesUsed[mod] ?? []).filter { time.timeIntervalSince($0.at) < 60 }
        bytesUsed[mod] = recent
        let left = ModFileRules.minuteBytes - recent.reduce(0) { $0 + $1.bytes }
        return left > 0 ? left : nil
    }

    private func roomLeft(_ mod: String) -> Int { room(for: mod) ?? 0 }

    /// Every call costs at least 4 KB, so a stream of empty writes or refused reads is held to the same minute.
    func spend(_ bytes: Int, for mod: String) {
        bytesUsed[mod, default: []].append((now(), max(bytes, 4 * 1024)))
    }

    /// A project's read or write in the power log with its path and size, never what it held; a refusal through the
    /// broker, where it counts toward the pause unless `scheduled`. The data folder, picked folders and dropped files
    /// are the person's own choices and go to no log (docs/39 section 6.3).
    func note(_ root: Root, mod: String, power: String, summary: String, _ result: Result<Int, BrokerRefusal>, scheduled: Bool = false) {
        guard root.place == .project else { return }
        noteProject(mod: mod, power: power, summary: summary, result, scheduled: scheduled)
    }

    /// The same for an act on the project whose folder may not have resolved.
    func noteProject(mod: String, power: String, summary: String, _ result: Result<Int, BrokerRefusal>, scheduled: Bool = false) {
        manager?.broker?.noteFiles(mod, power: power, summary: summary, result, scheduled: scheduled)
    }

    /// Hands `result` to the copy's `onResult`, when it named one: `{ ok: false, error }` for a refusal. The outcome the
    /// dispatcher logs.
    private func answer(_ context: ModEffectContext, _ onResult: String?, _ result: Result<JSONValue, BrokerRefusal>) -> ModEffectOutcome {
        switch result {
        case .success(let value):
            if let onResult { _ = context.answer(onResult, value) }
            return .done
        case .failure(let refusal):
            if let onResult { _ = context.answer(onResult, .object(["ok": .bool(false), "error": .string(PartFinding.plain(refusal.reason, limit: 300))])) }
            return refusal.reason == "cancelled" ? .done : .refused(refusal.reason)
        }
    }
}
