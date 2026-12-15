import CoralKit
import Foundation

/// R.3: what changed in a tab's folder, read with git, without touching the repository's index, HEAD or files.
///
/// Read the way Coral Island's `DiffEngine` reads it (app/Coral/Agents/DiffEngine.swift, which lives in the app and
/// isn't shared): both sides are trees. The start is a tree saved earlier (when the turn started, when you last
/// looked), the last commit, or where the branch left the default one; the end is the working tree now, written
/// through a temporary copy of the index. Comparing trees catches the agent's commits and new files too.
///
/// Git runs as /usr/bin/git with `-C`, never in a shell, and runs nothing the repository names: an agent can write
/// `.git/config`, and Coral Terminal runs outside its sandbox. So no fsmonitor, no hooks, every filter driver emptied,
/// diffs with `--no-ext-diff --no-textconv`. Paths and lines from the repository are data, never a command or a
/// file Coral Terminal opens. Nothing here runs on the main thread.
enum GitChanges {
    static let timeout: Duration = .seconds(20)
    /// One scope's diff, whole files and all. Past it the diff is read again with 3 lines around each change.
    static let diffCap = 8 * 1024 * 1024
    /// New files bigger than this stay out of the tree: a video or a build left untracked would cost a long hash
    /// and its size again in the repository's objects on every read (as Coral Island).
    static let untrackedMaxBytes = 1_000_000
    /// New files taken in all, by count and bytes: past them the rest stay out, so a folder of thousands of new
    /// files never costs a read its whole size again.
    static let untrackedMaxFiles = 5_000
    static let untrackedMaxTotal = 64 * 1_000_000
    /// Binary files whose sizes are looked up; past them a binary row says only that it changed.
    static let maxSized = 30

    /// A saved tree: the start of "This turn" or "Since you last looked". Sha and folder only, never contents.
    struct Snapshot: Codable, Equatable, Sendable {
        var root: String
        var tree: String
        var at: Date
    }

    /// One read of a folder: its repository, the working tree's tree, and every scope it could show.
    struct Read: Equatable, Sendable {
        var root: String
        /// The repository's own folders when they aren't `<root>/.git` (a linked worktree's, and the one its branches
        /// live in), so a commit there is seen too.
        var gitDirs: [String] = []
        /// The working tree as a tree, for "Since you last looked" when the changes close.
        var tree: String
        var sets: [ChangeScope: ChangeSet]
    }

    /// The repository a folder is in, and the config overrides every run in it gets.
    struct Repo: Equatable, Sendable {
        var root: String
        var filters: [String]
    }

    // MARK: Running git

    /// Whether git can run without macOS offering to install the developer tools: `/usr/bin/git` is a stand-in that
    /// asks when they aren't there, and a read in the background must never put that in front of the person.
    static let available: Task<Bool, Never> = Task {
        await ConnectionsReader.runCLI(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"], .seconds(5))?.status == 0
    }

    private static func run(_ args: [String], in root: String, filters: [String] = [], index: String? = nil,
                            environment: [String: String] = [:],
                            cap: Int = ConnectionsReader.outputCap) async -> CLIResult? {
        var env = environment.merging(["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"]) { a, _ in a }
        if let index { env["GIT_INDEX_FILE"] = index }
        let safe = ["-c", "core.quotePath=false", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                    "-C", root]
        return await ConnectionsReader.runCLI(Worktrees.git, safe + filters + args, timeout, environment: env, cap: cap)
    }

    /// A run with the same safe options in `root`, for `TurnCheckpoints`: git's own plumbing that runs nothing the
    /// repository names (no filter, hook, pager or signing program).
    static func git(_ args: [String], in root: String, environment: [String: String] = [:],
                    cap: Int = ConnectionsReader.outputCap) async -> CLIResult? {
        await run(args, in: root, environment: environment, cap: cap)
    }

    private static func run(_ args: [String], _ repo: Repo, index: String? = nil,
                            cap: Int = ConnectionsReader.outputCap) async -> CLIResult? {
        await run(args, in: repo.root, filters: repo.filters, index: index, cap: cap)
    }

    private static func trimmed(_ r: CLIResult?) -> String? {
        guard let r, r.status == 0 else { return nil }
        let out = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? nil : out
    }

    /// The repository `folder` is in; nil when it isn't in one, or git can't run.
    static func repo(_ folder: String) async -> Repo? {
        guard !folder.isEmpty, await available.value,
              let root = trimmed(await run(["rev-parse", "--show-toplevel"], in: folder)), root.hasPrefix("/"),
              contains(root, folder),
              // A work tree the config moved has no `.git` of its own: refused above the folder too (`/`).
              FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git"))
        else { return nil }
        guard let config = await run(["config", "--get-regexp", #"^filter\..+\."#], in: root),
              config.status == 0 || config.status == 1, !config.outCut,
              let filters = filterOverrides(config: config.out) else { return nil }
        return Repo(root: root, filters: filters)
    }

    /// T5.13: the files under `folder` that git tracks or would add (`.gitignore` followed), from `folder`; nil when
    /// it isn't in a repository. Past the cap (a huge folder), the ones read so far.
    static func projectFiles(_ folder: String) async -> [String]? {
        guard let repo = await repo(folder),
              let listed = await run(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "."],
                                     in: folder, filters: repo.filters, cap: 16 << 20),
              listed.status == 0 else { return nil }
        var paths = listed.out.split(separator: "\0").map(String.init)
        // A cut list ends in a cut name.
        if listed.outCut, !paths.isEmpty { paths.removeLast() }
        return paths
    }

    /// The work tree git names holds the tab's folder. A `core.worktree` the repository sets can point anywhere, and
    /// reading it would copy files from there into the repository's objects, where the agent could read them.
    /// Compared as the disk spells them, so a folder typed in another case is the same folder on a case-insensitive
    /// disk.
    static func contains(_ root: String, _ folder: String) -> Bool {
        let r = diskPath(root), f = diskPath(folder)
        return f == r || f.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// The folder's path as the disk has it: links resolved, each name in its stored case.
    static func diskPath(_ path: String) -> String {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd >= 0 {
            defer { close(fd) }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(fd, F_GETPATH, &buffer) == 0 { return String(cString: buffer) }
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// `git config --get-regexp` lines ("filter.lfs.clean git-lfs clean -- %f") → `-c filter.<name>.clean=` (and
    /// smudge, process, required=false) for each driver, so reading the working tree runs none of them. Nil when a
    /// driver can't be emptied (a name holding "=", which `-c` splits at): then nothing is read at all.
    static func filterOverrides(config: String) -> [String]? {
        var drivers: [String] = []
        for line in config.split(separator: "\n") {
            let key = line.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            guard key.hasPrefix("filter."), let dot = key.lastIndex(of: "."), dot > key.index(key.startIndex, offsetBy: 7)
            else { continue }
            let name = String(key[key.index(key.startIndex, offsetBy: 7)..<dot])
            // "-c" splits at the first "=": a name holding one can't be emptied, and git would run it.
            if name.contains("=") { return nil }
            if !drivers.contains(name) { drivers.append(name) }
        }
        return drivers.flatMap { name in
            ["clean=", "smudge=", "process=", "required=false"].flatMap { ["-c", "filter.\(name).\($0)"] }
        }
    }

    // MARK: Trees

    /// The working tree as it is now: tracked changes, plus new files git doesn't ignore up to `untrackedMaxBytes`
    /// each, written through a temporary copy of the index. Nil when git fails.
    static func worktreeTree(_ repo: Repo) async -> String? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("coral-terminal-changes-\(UUID().uuidString).index").path
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        // Starting from a copy of the real index keeps git's stat cache, so unchanged files aren't hashed again.
        if let indexPath = trimmed(await run(["rev-parse", "--path-format=absolute", "--git-path", "index"], repo)),
           FileManager.default.fileExists(atPath: indexPath) {
            try? FileManager.default.copyItem(atPath: indexPath, toPath: tmp)
        }
        guard let folder = await ReadFolder.make(repo, index: tmp) else { return nil }
        defer { try? FileManager.default.removeItem(atPath: folder.path) }
        if await !addChanges(folder) {
            // The copy may have been caught mid-write by the agent's own git: start again from HEAD.
            try? FileManager.default.removeItem(atPath: tmp)
            let head = await headTree(repo)
            guard await folder.run(["read-tree", head ?? "--empty"])?.status == 0,
                  await addChanges(folder) else { return nil }
        }
        return trimmed(await folder.run(["write-tree"])).flatMap { isObjectID($0) ? $0 : nil }
    }

    /// A git folder of Coral Terminal's own for reading the working tree (as Coral Island's `DiffEngine.ReadFolder`):
    /// it points at the repository's objects, the work tree and the temporary index, so git reads files without
    /// reading the repository's config. An agent can rewrite `.git/config` between the look at it (`repo`) and the
    /// read, and a filter driver added in that moment would run outside its sandbox (12 of 40 reads, 2026-11-14).
    /// Only plain values that change how files hash are copied over, and the exclude file. System and personal config
    /// still apply, their filters emptied.
    struct ReadFolder {
        let path: String
        let root: String
        let environment: [String: String]
        let filters: [String]

        static let copiedKeys =
            #"^core\.(autocrlf|eol|safecrlf|ignorecase|precomposeunicode|filemode|symlinks|trustctime|checkstat)$"#

        static func make(_ repo: Repo, index: String) async -> ReadFolder? {
            guard let objects = trimmed(await GitChanges.run(["rev-parse", "--path-format=absolute", "--git-path",
                                                              "objects"], repo)), objects.hasPrefix("/"),
                  let format = trimmed(await GitChanges.run(["rev-parse", "--show-object-format"], repo)),
                  format == "sha1" || format == "sha256",
                  let values = await GitChanges.run(["config", "-z", "--get-regexp", copiedKeys], repo),
                  values.status == 0 || values.status == 1, !values.outCut else { return nil }
            var config = "[core]\n\trepositoryformatversion = 1\n\tbare = false\n"
            for entry in values.out.split(separator: "\0") {
                let parts = entry.split(separator: "\n", maxSplits: 1)
                guard parts.count == 2, let key = parts[0].split(separator: ".").last else { continue }
                // Plain words only: nothing that could end the line or start a section.
                guard !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { continue }
                config += "\t\(key) = \(parts[1])\n"
            }
            config += "[extensions]\n\tobjectFormat = \(format)\n"

            let fm = FileManager.default
            let path = fm.temporaryDirectory.appendingPathComponent("coral-terminal-changes-\(UUID().uuidString).git").path
            let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            do {
                try fm.createDirectory(atPath: path + "/refs", withIntermediateDirectories: true, attributes: owner)
                try fm.createDirectory(atPath: path + "/info", withIntermediateDirectories: true, attributes: owner)
                try Data("ref: refs/heads/coral\n".utf8).write(to: URL(fileURLWithPath: path + "/HEAD"))
                try Data(config.utf8).write(to: URL(fileURLWithPath: path + "/config"))
                // The repository's own ignore list, read as a file (never followed through a link).
                if let exclude = trimmed(await GitChanges.run(["rev-parse", "--path-format=absolute", "--git-path",
                                                               "info/exclude"], repo)),
                   let attrs = try? fm.attributesOfItem(atPath: exclude), attrs[.type] as? FileAttributeType == .typeRegular,
                   (attrs[.size] as? Int ?? .max) <= untrackedMaxBytes, let data = fm.contents(atPath: exclude) {
                    try data.write(to: URL(fileURLWithPath: path + "/info/exclude"))
                }
            } catch {
                try? fm.removeItem(atPath: path)
                return nil
            }
            let environment = ["GIT_DIR": path, "GIT_WORK_TREE": repo.root, "GIT_OBJECT_DIRECTORY": objects,
                               "GIT_INDEX_FILE": index, "GIT_COMMON_DIR": path]
            guard let config = await GitChanges.run(["config", "--get-regexp", #"^filter\..+\."#], in: repo.root,
                                                    environment: environment),
                  config.status == 0 || config.status == 1, !config.outCut,
                  let filters = filterOverrides(config: config.out) else {
                try? fm.removeItem(atPath: path)
                return nil
            }
            return ReadFolder(path: path, root: repo.root, environment: environment, filters: filters)
        }

        func run(_ args: [String], cap: Int = ConnectionsReader.outputCap) async -> CLIResult? {
            await GitChanges.run(args, in: root, filters: filters, environment: environment, cap: cap)
        }
    }

    /// Stages into the read folder's index every tracked change, then the new files `worktreeTree` takes.
    private static func addChanges(_ folder: ReadFolder) async -> Bool {
        guard await folder.run(["add", "-u", "--", "."])?.status == 0 else { return false }
        guard let others = await folder.run(["ls-files", "-z", "--others", "--exclude-standard"], cap: diffCap),
              others.status == 0 else { return false }
        // Past the cap (a huge folder nobody ignored), new files stay out: the tracked changes still read.
        guard !others.outCut else { return true }
        var paths: [String] = []
        var total = 0
        for path in others.out.split(separator: "\0").map(String.init) {
            // Not followed through a link: a link is stored as the link.
            let full = (folder.root as NSString).appendingPathComponent(path)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: full) else { continue }
            let size = attrs[.size] as? Int ?? .max
            guard size <= untrackedMaxBytes else { continue }
            guard paths.count < untrackedMaxFiles, total + size <= untrackedMaxTotal else { break }
            paths.append(path)
            total += size
        }
        guard !paths.isEmpty else { return true }
        let list = FileManager.default.temporaryDirectory
            .appendingPathComponent("coral-terminal-changes-\(UUID().uuidString).paths").path
        defer { try? FileManager.default.removeItem(atPath: list) }
        guard FileManager.default.createFile(atPath: list, contents: Data(paths.joined(separator: "\0").utf8),
                                             attributes: [.posixPermissions: 0o600]) else { return false }
        return await folder.run(["--literal-pathspecs", "add", "--pathspec-from-file=\(list)",
                                 "--pathspec-file-nul"])?.status == 0
    }

    /// HEAD's tree, nil before the first commit.
    static func headTree(_ repo: Repo) async -> String? {
        trimmed(await run(["rev-parse", "--verify", "--quiet", "HEAD^{tree}"], repo))
    }

    /// Git's empty tree, for a repository with no commits yet.
    private static func emptyTree(_ repo: Repo) async -> String? {
        trimmed(await run(["hash-object", "-t", "tree", "/dev/null"], repo))
    }

    /// 40 or 64 lowercase hex characters: a sha, never an option or a ref name.
    static func isObjectID(_ s: String) -> Bool {
        (s.count == 40 || s.count == 64) && s.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// A saved tree still there: the repository may have been cleaned since (`git gc` drops trees nothing holds).
    private static func isTree(_ sha: String, _ repo: Repo) async -> Bool {
        guard isObjectID(sha) else { return false }
        return trimmed(await run(["cat-file", "-t", sha], repo)) == "tree"
    }

    /// The tree where this branch left the default branch; nil on the default branch itself, on a detached HEAD, or
    /// when there is no default branch to compare with.
    private static func branchBase(_ repo: Repo) async -> String? {
        guard let branch = trimmed(await run(["symbolic-ref", "--quiet", "--short", "HEAD"], repo)),
              let base = await defaultBranch(repo), base != branch else { return nil }
        for ref in ["refs/heads/\(base)", "refs/remotes/origin/\(base)"] {
            if let mb = trimmed(await run(["merge-base", "HEAD", ref], repo)), isObjectID(mb),
               let tree = trimmed(await run(["rev-parse", "--verify", "--quiet", "\(mb)^{tree}"], repo)) {
                return tree
            }
        }
        return nil
    }

    /// origin's HEAD, else main or master when one exists (as Coral Island's `DoneActions.defaultBranch`).
    private static func defaultBranch(_ repo: Repo) async -> String? {
        if let name = trimmed(await run(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], repo)) {
            let short = name.hasPrefix("origin/") ? String(name.dropFirst("origin/".count)) : name
            if !short.isEmpty, !short.hasPrefix("-") { return short }
        }
        for candidate in ["main", "master"] {
            for ref in ["refs/heads/\(candidate)", "refs/remotes/origin/\(candidate)"] {
                if await run(["rev-parse", "--verify", "--quiet", ref], repo)?.status == 0 { return candidate }
            }
        }
        return nil
    }

    // MARK: Reading

    /// Every scope a tab's folder can show now. This turn and Since you last looked need their saved trees (and only
    /// count in the repository they were saved in); This branch needs a branch that isn't the default one. Nil when
    /// the folder isn't in a repository git can read.
    static func read(folder: String, turn: Snapshot?, looked: Snapshot?) async -> Read? {
        guard let repo = await repo(folder), let to = await worktreeTree(repo), !Task.isCancelled else { return nil }
        var starts: [ChangeScope: String] = [:]
        if let turn, turn.root == repo.root, await isTree(turn.tree, repo) { starts[.thisTurn] = turn.tree }
        if let looked, looked.root == repo.root, await isTree(looked.tree, repo) { starts[.sinceLastLooked] = looked.tree }
        if let head = await headTree(repo) {
            starts[.uncommitted] = head
        } else if let empty = await emptyTree(repo) {
            starts[.uncommitted] = empty
        }
        if let base = await branchBase(repo) { starts[.branch] = base }
        var sets: [ChangeScope: ChangeSet] = [:]
        // Scopes that start at the same tree (a turn that began on a clean tree, and the last commit) are read once.
        var byStart: [String: [ChangedFile]] = [:]
        for scope in ChangeScope.allCases {
            guard let from = starts[scope], !Task.isCancelled else { continue }
            if let files = byStart[from] {
                sets[scope] = ChangeSet(scope: scope, files: files)
            } else if let files = await files(repo, from: from, to: to) {
                byStart[from] = files
                sets[scope] = ChangeSet(scope: scope, files: files)
            }
        }
        guard !Task.isCancelled else { return nil }
        var gitDirs: [String] = []
        for flag in ["--absolute-git-dir", "--git-common-dir"] {
            guard let dir = trimmed(await run(["rev-parse", "--path-format=absolute", flag], repo)), dir.hasPrefix("/"),
                  dir != repo.root + "/.git", !dir.hasPrefix(repo.root + "/"), !gitDirs.contains(dir) else { continue }
            gitDirs.append(dir)
        }
        return Read(root: repo.root, gitDirs: gitDirs, tree: to, sets: sets)
    }

    /// The working tree as a tree now, for a snapshot. Nil when `folder` isn't in a repository git can read.
    static func snapshot(folder: String, at now: Date = Date()) async -> Snapshot? {
        guard let repo = await repo(folder), let tree = await worktreeTree(repo) else { return nil }
        return Snapshot(root: repo.root, tree: tree, at: now)
    }

    /// The files changed between two trees, in git's order, counted as `git diff --numstat` counts them. Nil when
    /// git fails.
    static func files(_ repo: Repo, from: String, to: String) async -> [ChangedFile]? {
        guard from != to else { return [] }
        // The same rename detection and order in every run, whatever the config says, so the runs line up file by file.
        let common = ["-M", "-O/dev/null", "--no-relative", "--no-ext-diff", "--no-textconv", from, to]
        guard let numstat = await run(["diff", "--numstat", "-z"] + common, repo, cap: diffCap),
              numstat.status == 0, !numstat.outCut else { return nil }
        let rows = DiffParser.numstat(numstat.out)
        guard !rows.isEmpty else { return [] }
        let statuses = nameStatus(await run(["diff", "--name-status", "-z"] + common, repo, cap: diffCap)?.out ?? "")
        let generated = await generatedPaths(rows.map(\.path), repo)

        // Whole files first, so a gap opens on its real lines; 3 lines around each change when that's too much.
        var chunks: [String] = []
        var whole = false
        for context in ["-U1000000", "-U3"] {
            guard let patch = await run(["diff", context, "--no-color"] + common, repo, cap: diffCap),
                  patch.status == 0 else {
                // Whole files that took too long: 3 lines around each change is much less to make.
                if context == "-U1000000" { continue }
                return nil
            }
            chunks = splitFiles(patch.out)
            // A cut run's last file is cut too.
            if patch.outCut { chunks = Array(chunks.dropLast()) } else { whole = context == "-U1000000"; break }
        }
        // One chunk per file, in the same order; a run whose files don't line up shows counts only.
        if chunks.count > rows.count { chunks = [] }

        var sized = 0
        var out: [ChangedFile] = []
        for (i, row) in rows.enumerated() {
            let status = statuses[row.path] ?? (row.oldPath != nil ? .renamed : .modified)
            var file = ChangedFile(path: row.path, status: changedStatus(status, oldPath: row.oldPath), segments: [])
            file.counted = ChangedFile.Counts(added: row.added ?? 0, removed: row.removed ?? 0)
            let fold = DiffRules.fold(path: row.path, status: status, oldPath: row.oldPath, added: row.added,
                                      removed: row.removed, whitespaceOnly: false,
                                      generatedByAttr: generated.contains(row.path))
            if fold == .binary {
                sized += 1
                var what = "changed"
                if sized <= maxSized { what = await sizes(repo, from: from, to: to, row: row, status: status) }
                file.fold = .binary(what)
                out.append(file)
                continue
            }
            if i < chunks.count {
                file.segments = segments(DiffParser.parse(chunks[i], path: row.path), whole: whole)
            }
            let shown = file.hunks.reduce(0) { $0 + $1.added + $1.removed }
            if shown != (row.added ?? 0) + (row.removed ?? 0) {
                // Git counted lines this read didn't get (cut, or a file that doesn't line up): counts only.
                file.segments = []
                file.fold = .unshown
            } else {
                switch fold {
                case .lockfile?: file.fold = .lockfile
                case .generated?: file.fold = .generated
                default: if file.added + file.removed > ChangedFile.largeLines { file.fold = .large }
                }
            }
            out.append(file)
        }
        return out
    }

    // MARK: Parsing (pure)

    /// `git diff` output for many files → each file's part, in order: each begins at its "diff --git" line. A line
    /// of a hunk always starts with " ", "+", "-" or "\", so it never looks like one.
    static func splitFiles(_ output: String) -> [String] {
        var chunks: [String] = []
        var current: [Substring] = []
        // "\r\n" is one Character in Swift: a CRLF file's lines split there too, and lose their "\r".
        for line in output.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            if line.hasPrefix("diff --git ") || line.hasPrefix("diff --cc ") {
                if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
                current = [line]
            } else if !current.isEmpty {
                current.append(line)
            }
        }
        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
        return chunks
    }

    /// One file's parsed patch → the view's segments. `whole`: the patch holds every line of the file (all of it as
    /// context), so hunks get 3 lines around each change and real gaps between, as `LineDiff` makes them. Else git's
    /// own 3-line hunks, one after the other.
    static func segments(_ patch: DiffPatch, whole: Bool) -> [FileSegment] {
        func line(_ l: CoralKit.DiffLine) -> DiffLine {
            let kind: DiffLine.Kind = switch l.kind {
            case .added: .added
            case .removed: .removed
            case .context: .context
            }
            return DiffLine(kind: kind, old: l.old, new: l.new, text: l.text)
        }
        if whole {
            let ops = patch.hunks.flatMap { $0.lines.map(line) }
            let old = ops.filter { $0.kind != .added }.map(\.text)
            return LineDiff.segments(ops: ops, old: old)
        }
        return patch.hunks.map { hunk in
            let lines = LineDiff.highlighted(hunk.lines.map(line))
            let number = lines.first?.new ?? lines.first?.old ?? hunk.newStart
            let header = hunk.context.map { "Line \(number) \u{00B7} \($0.prefix(60))" } ?? "Line \(number)"
            return .hunk(Hunk(header: header, lines: lines))
        }
    }

    /// `--name-status -z`: "M\0path\0", "R100\0old\0new\0" → each (new) path's status.
    static func nameStatus(_ output: String) -> [String: DiffFile.Status] {
        var out: [String: DiffFile.Status] = [:]
        var fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let code = fields.popFirst()?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard let letter = code.first else { continue }
            switch letter {
            case "R", "C":
                _ = fields.popFirst()
                if let new = fields.popFirst() { out[new] = letter == "R" ? .renamed : .added }
            default:
                guard let path = fields.popFirst() else { break }
                out[path] = letter == "A" ? .added : letter == "D" ? .deleted : .modified
            }
        }
        return out
    }

    static func changedStatus(_ status: DiffFile.Status, oldPath: String?) -> ChangedFile.Status {
        switch status {
        case .added: .added
        case .deleted: .deleted
        case .renamed: oldPath.map { .moved(from: $0) } ?? .modified
        case .modified: .modified
        }
    }

    /// Whether a change under `root` (an FSEvents path) can change what git reads: anything in the work tree, and in
    /// the repository only what moves HEAD, a branch or the index. Git's own objects, logs and locks don't, and
    /// reading writes objects itself.
    static func matters(_ path: String, root: String, gitDirs: [String] = []) -> Bool {
        let own = root.hasSuffix("/") ? root + ".git" : root + "/.git"
        guard let git = ([own] + gitDirs).first(where: { path == $0 || path.hasPrefix($0 + "/") }) else {
            return gitDirs.isEmpty || path == root || path.hasPrefix(root + "/")
        }
        let inside = path.dropFirst(git.count)
        return inside == "/HEAD" || inside == "/index" || inside == "/packed-refs" || inside.hasPrefix("/refs/")
    }

    /// The work-tree paths among `paths` git doesn't ignore: writes to a build folder or `node_modules` read
    /// nothing again. Nil when git can't say (then they all count). Paths in the repository's own folders count.
    static func unignored(_ paths: [String], root: String, filters: [String] = []) async -> [String]? {
        let work = paths.filter { $0.hasPrefix(root + "/") && !$0.hasPrefix(root + "/.git/") && $0 != root + "/.git" }
        guard !work.isEmpty, work.count <= 500 else { return work.isEmpty ? paths : nil }
        // Exit 1: none ignored. 0: the ignored ones are listed. A tracked file is never ignored.
        // Without -z (it needs --stdin): one path a line, as given. A name holding a newline isn't matched, and counts.
        guard let r = await run(["check-ignore", "--"] + work, in: root, filters: filters),
              r.status == 0 || r.status == 1 else { return nil }
        let ignored = Set(r.out.split(separator: "\n").map(String.init))
        return paths.filter { !ignored.contains($0) }
    }

    // MARK: Helpers

    /// Paths `.gitattributes` marks `linguist-generated`.
    private static func generatedPaths(_ paths: [String], _ repo: Repo) async -> Set<String> {
        var out: Set<String> = []
        // Batched so a huge change doesn't hit the argument limit.
        for start in stride(from: 0, to: paths.count, by: 500) {
            let chunk = Array(paths[start..<min(start + 500, paths.count)])
            guard let r = await run(["check-attr", "-z", "linguist-generated", "--"] + chunk, repo), r.status == 0
            else { continue }
            let f = r.out.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            // Records of three: path, attribute, value.
            var i = 0
            while i + 2 < f.count {
                if f[i + 2] == "true" || f[i + 2] == "set" { out.insert(f[i]) }
                i += 3
            }
        }
        return out
    }

    /// "48 KB → 51 KB"; one size for an added or deleted file.
    private static func sizes(_ repo: Repo, from: String, to: String, row: (path: String, oldPath: String?, added: Int?,
                              removed: Int?), status: DiffFile.Status) async -> String {
        func size(_ tree: String, _ path: String) async -> String? {
            trimmed(await run(["cat-file", "-s", "\(tree):\(path)"], repo)).flatMap(Int64.init)
                .map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        }
        let new = status == .deleted ? nil : await size(to, row.path)
        let old = status == .added ? nil : await size(from, row.oldPath ?? row.path)
        switch (old, new) {
        case let (old?, new?): return "\(old) \u{2192} \(new)"
        case let (nil, new?): return new
        case let (old?, nil): return old
        default: return "changed"
        }
    }
}
