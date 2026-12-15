import CryptoKit
import Darwin
import Foundation

/// A new worktree's setup (docs/42 item 1): the command a repo names for it, asked about before it ever runs, and the
/// repo's own `node_modules` cloned in first so the install has little left to do.
///
/// The command comes from a file in the repo, which anyone who can push to it (or an agent working in it) can write:
/// it runs only after the person said yes to that exact command for that repo (`approval`), and a changed command
/// asks again. It runs in the agent's tab, before the agent, where the person sees it (`StartScript.Setup`).
enum WorktreeSetup {
    /// The files a setup is read from, first found wins: Coral's own, then the ones other worktree tools keep in a repo
    /// (verified 2026-12-15 against T3 Code's source and real repos' files).
    enum Source: String, CaseIterable, Sendable {
        /// `{"worktree": {"setup": "pnpm install"}}`
        case coral = ".coral.json"
        /// `{"scripts": [{"command": "pnpm install", "runOnWorktreeCreate": true}]}`: the first one flagged.
        case t3 = "t3.json"
        /// `{"setup": ["pnpm install", "…"]}`: one command a line.
        case superset = ".superset/config.json"
        /// `{"scripts": {"setup": "pnpm install"}}`
        case conductor = "conductor.json"

        /// The variables the tool's own scripts expect, for the main checkout and the new worktree.
        func environment(root: String, worktree: String) -> [String: String] {
            var env = ["CORAL_ROOT_PATH": root, "CORAL_WORKTREE_PATH": worktree]
            switch self {
            case .coral: break
            case .t3: env["T3CODE_PROJECT_ROOT"] = root; env["T3CODE_WORKTREE_PATH"] = worktree
            case .superset: env["SUPERSET_ROOT_PATH"] = root
            case .conductor: env["CONDUCTOR_ROOT_PATH"] = root; env["CONDUCTOR_WORKSPACE_PATH"] = worktree
            }
            return env
        }

        /// The command in a file of this kind, cleaned; nil when it names none.
        func command(in data: Data) -> String? {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            switch self {
            case .coral:
                return WorktreeSetup.clean((json["worktree"] as? [String: Any])?["setup"] as? String)
            case .t3:
                let scripts = (json["scripts"] as? [[String: Any]]) ?? []
                let first = scripts.first { ($0["runOnWorktreeCreate"] as? Bool) == true }
                return WorktreeSetup.clean(first?["command"] as? String)
            case .superset:
                let lines = (json["setup"] as? [Any])?.compactMap { $0 as? String } ?? []
                return WorktreeSetup.clean(lines.joined(separator: "\n"))
            case .conductor:
                return WorktreeSetup.clean((json["scripts"] as? [String: Any])?["setup"] as? String)
            }
        }
    }

    /// The command and where it came from.
    struct Found: Equatable, Sendable {
        var command: String
        var source: Source
    }

    /// The repo's setup: the first file of `Source.allCases` that names a command. Nil when none does.
    static func find(repo: String) -> Found? {
        for source in Source.allCases {
            let parts = source.rawValue.split(separator: "/").map(String.init)
            guard let data = readFile(parts, in: repo) else { continue }
            if let command = source.command(in: data) { return Found(command: command, source: source) }
        }
        return nil
    }

    /// The longest command Coral runs, in bytes.
    static let maxCommandBytes = 4096
    /// The biggest config file read.
    static let maxFileBytes = 64 * 1024

    // MARK: Approval

    /// What the person's yes is kept as: SHA-256 of the repo's folder, the command, and the contents of each file in
    /// `worktree` the command names (`./setup.sh`, `sh bootstrap`, the Makefile `make` reads), in hex. Read from the
    /// worktree because that is where the setup runs: a worktree made from another commit is checked as it is. A
    /// changed command, or a changed script it runs, asks again. Nil when a word names something Coral can't pin (a
    /// link, a folder, a file past `maxScriptBytes`): such a setup never runs. What an installer itself runs from the
    /// repo (a package's postinstall) is the installer's, as when the person runs it by hand.
    static func approval(repo: String, worktree: String, command: String) -> String? {
        var hasher = SHA256()
        hasher.update(data: Data((Worktrees.canonical(repo) + "\0" + command).utf8))
        for path in namedFiles(command) {
            switch pin(path.split(separator: "/").map(String.init), in: worktree) {
            case .absent: continue
            case .unpinnable: return nil
            case .file(let data):
                hasher.update(data: Data("\0\(path)\0".utf8))
                hasher.update(data: Data(SHA256.hash(data: data)))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The biggest script whose contents go into an approval.
    static let maxScriptBytes = 1_000_000

    /// Every word of `command` that could be a path in the repo (no leading "/", "-", "$" or "~", no "..", no "="),
    /// plus the files `make` and `just` read when a line runs them. Sorted, each once, at most 64: the ones that turn
    /// out to be files are pinned.
    static func namedFiles(_ command: String) -> [String] {
        let words = command.components(separatedBy: CharacterSet(charactersIn: " \t\n;&|()<>'\"`"))
        var files = Set(words.compactMap { word -> String? in
            var path = word
            while path.hasPrefix("./") { path.removeFirst(2) }
            while path.hasSuffix("/") { path.removeLast() }
            guard !path.isEmpty, path.utf8.count <= 255, !path.contains(".."), !path.contains("="),
                  !["/", "-", "$", "~"].contains(where: { path.hasPrefix($0) }) else { return nil }
            return path
        })
        let firstWords = command.split(separator: "\n").compactMap { $0.split(whereSeparator: \.isWhitespace).first }
        if firstWords.contains("make") { files.formUnion(["Makefile", "makefile", "GNUmakefile"]) }
        if firstWords.contains("just") { files.formUnion(["justfile", "Justfile", ".justfile"]) }
        return Array(files.sorted().prefix(64))
    }

    enum Pin: Equatable { case absent, file(Data), unpinnable }

    /// `parts` under `folder`, never through a link: not there, a small plain file, or something else.
    static func pin(_ parts: [String], in folder: String) -> Pin {
        guard let name = parts.last else { return .absent }
        guard var fd = Optional(open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)), fd >= 0 else { return .unpinnable }
        for part in parts.dropLast() {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let missing = next < 0 && (errno == ENOENT || errno == ENOTDIR)
            close(fd)
            guard next >= 0 else { return missing ? .absent : .unpinnable }
            fd = next
        }
        defer { close(fd) }
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT ? .absent : .unpinnable }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(maxScriptBytes),
              let data = readFile([name], in: folder, parent: fd, maxBytes: maxScriptBytes) else { return .unpinnable }
        return .file(data)
    }

    // MARK: Reading the repo's file

    /// The command a file holds, or nil (no such key, not text, empty, too long, or a control character other than a
    /// line break or tab, which would hide part of the command from the card that shows it).
    static func clean(_ command: String?) -> String? {
        guard let command else { return nil }
        // Blank lines go (nothing runs on them), so every line the card shows is one that runs.
        let trimmed = command.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxCommandBytes,
              // Nor a format character (a right-to-left override, a zero-width space): the card would show
              // different words from the ones that run.
              !trimmed.unicodeScalars.contains(where: { scalar in
                  let category = scalar.properties.generalCategory
                  return (category == .control && scalar != "\n" && scalar != "\t") || category == .format
                      || category == .lineSeparator || category == .paragraphSeparator
              })
        else { return nil }
        return trimmed
    }

    /// The repo's file at `parts`, read without following a link at any step, when it is a small plain file.
    static func readFile(_ parts: [String], in repo: String, maxBytes: Int = maxFileBytes) -> Data? {
        guard let name = parts.last,
              let folder = WorktreeEnvFiles.openFolder(repo, Array(parts.dropLast()), make: false) else { return nil }
        defer { close(folder) }
        return readFile([name], in: repo, parent: folder, maxBytes: maxBytes)
    }

    /// `parts.last` in the open folder `parent`, read without following a link, when it is a small plain file.
    static func readFile(_ parts: [String], in repo: String, parent folder: Int32, maxBytes: Int) -> Data? {
        guard let name = parts.last else { return nil }
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(maxBytes) else { return nil }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, Int(info.st_size)) }
        return count == Int(info.st_size) ? data : nil
    }

    // MARK: Seeding dependencies

    /// The `node_modules` folders git ignores in `repo`, relative to it (folded: never walked inside), at most 20.
    static func dependencyFolders(repo: String) async -> [String] {
        guard let run = await Worktrees.readGit(["-C", repo, "ls-files", "-z", "--others", "--ignored", "--exclude-standard",
                                                 "--directory", "--", ":(glob)**/node_modules/"]),
              run.status == 0 else { return [] }
        let folders = run.out.split(separator: "\0").map(String.init).filter { path in
            guard path.hasSuffix("node_modules/") else { return false }
            let parts = path.dropLast().split(separator: "/", omittingEmptySubsequences: false)
            // Only the outermost: one inside another is cloned with it.
            return !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." } && parts.filter { $0 == "node_modules" }.count == 1
        }
        return Array(folders.map { String($0.dropLast()) }.sorted().prefix(20))
    }

    /// Clones each folder from `repo` into the same place in `worktree` with APFS `clonefile(2)`: one call per folder,
    /// no second copy on disk. Never through a link on either side, never over something already there, and nothing
    /// when the two aren't on one APFS volume (a plain copy of thousands of files would hold the start up). Returns
    /// the ones cloned.
    static func seed(_ folders: [String], from repo: String, to worktree: String) -> [String] {
        var cloned: [String] = []
        for relative in folders {
            let parts = relative.split(separator: "/").map(String.init)
            guard let name = parts.last, name == "node_modules",
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { continue }
            let parents = Array(parts.dropLast())
            guard let from = WorktreeEnvFiles.openFolder(repo, parents, make: false) else { continue }
            defer { close(from) }
            var info = stat()
            guard fstatat(from, name, &info, AT_SYMLINK_NOFOLLOW) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                  let into = WorktreeEnvFiles.openFolder(worktree, parents, make: false) else { continue }
            defer { close(into) }
            if clonefileat(from, name, into, name, UInt32(CLONE_NOFOLLOW)) == 0 { cloned.append(relative) }
        }
        return cloned
    }
}
