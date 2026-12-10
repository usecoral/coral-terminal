import CryptoKit
import Foundation

/// A git worktree Coral made for one agent's task, on its own branch.
struct Worktree: Hashable, Sendable, Codable {
    /// The repo's top folder (`git rev-parse --show-toplevel` of the project folder).
    var repo: String
    /// ~/.coral/worktrees/<repoName>-<6 hex of SHA256(repo)>/<slug>
    var path: String
    /// "wt/<slug>"
    var branch: String
}

/// What removing a worktree left behind.
struct RemovedWorktree: Equatable, Sendable {
    /// The branch had commits that aren't merged (or isn't one Coral named), so it stays.
    var branchKept: Bool
}

/// Why a worktree couldn't be made or removed, in plain words.
struct WorktreeError: Error, Equatable, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Makes, reads and removes Coral's worktrees. Git always runs as /usr/bin/git with `-C <folder>`, every path its
/// own word, never through a shell.
enum Worktrees {
    static let git = URL(fileURLWithPath: "/usr/bin/git")
    static let timeout: Duration = .seconds(15)
    /// How many numbered tries ("-2" … "-50") a taken name gets.
    static let maxSuffix = 50

    /// ~/.coral/worktrees
    static func root(home: URL) -> URL { home.appendingPathComponent(".coral/worktrees", isDirectory: true) }

    /// The repo top for `folder`, or nil when it isn't in a git work tree.
    static func repoTop(_ folder: String) async -> String? {
        guard let run = await readGit(["-C", folder, "rev-parse", "--show-toplevel"]), run.status == 0 else {
            return nil
        }
        let top = run.out.trimmingCharacters(in: .newlines)
        return top.hasPrefix("/") ? top : nil
    }

    /// "main", or nil when HEAD is detached or `folder` isn't a repo.
    static func currentBranch(_ folder: String) async -> String? {
        guard let run = await readGit(["-C", folder, "symbolic-ref", "--quiet", "--short", "HEAD"]), run.status == 0
        else { return nil }
        let branch = run.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return branch.isEmpty ? nil : branch
    }

    /// Lowercase ascii letters and digits; runs of anything else become one "-"; at most 40, no "-" at either
    /// end; "task" when nothing is left.
    static func slug(_ text: String) -> String {
        slug(text, empty: "task")
    }

    /// Makes a worktree from HEAD on a new branch: `git -C repo worktree add -b <branch> <path> HEAD`. A branch
    /// or folder already taken gets "-2", "-3" … up to "-50". Parent folders are made 0700.
    static func create(repo: String, task: String, home: URL) async throws -> Worktree {
        let base = slug(task)
        let parent = root(home: home).appendingPathComponent("\(slug(repoName(repo), empty: "repo"))-\(hash(repo))",
                                                              isDirectory: true)
        try makePrivateFolders(parent, home: home)
        for n in 1...maxSuffix {
            let name = n == 1 ? base : "\(base)-\(n)"
            let branch = "wt/\(name)"
            let path = parent.appendingPathComponent(name).path
            var info = stat()
            if lstat(path, &info) == 0 { continue }
            guard let ref = await readGit(["-C", repo, "show-ref", "--verify", "--quiet", "refs/heads/\(branch)"]),
                  ref.status == 0 || ref.status == 1 else {
                throw WorktreeError(message: "Coral couldn't read the branches in \(repoName(repo)).")
            }
            if ref.status == 0 { continue }
            guard let add = await runGit(["-C", repo, "worktree", "add", "-b", branch, path, "HEAD"]) else {
                throw WorktreeError(message: "Git took too long to make the worktree.")
            }
            guard add.status == 0 else {
                throw WorktreeError(message: "Git couldn't make the worktree: \(firstLine(add.err))")
            }
            return Worktree(repo: repo, path: path, branch: branch)
        }
        throw WorktreeError(message: "Every worktree name for this task is taken.")
    }

    // MARK: A branch a mod names (K10, docs/39 section 12)

    /// The longest branch name a mod may give, in bytes.
    static let branchBytes = 80

    /// Why `name` isn't a branch name (or a ref to start from) a mod may give; nil when it is. ASCII letters, digits and
    /// `. _ / -` only; 1 to `branchBytes` bytes; no part empty or starting with `.` or `-`, none ending in `.lock`; no
    /// `..`, `//`, `@{` or `\`; not ending in `/` or `.`; not `HEAD`. Git's own `check-ref-format` is asked after this.
    static func branchProblem(_ name: String) -> String? {
        guard !name.isEmpty, name.utf8.count <= branchBytes else { return "a branch is 1 to \(branchBytes) characters" }
        guard name.unicodeScalars.allSatisfy({ s in
            s.isASCII && (("a"..."z").contains(s) || ("A"..."Z").contains(s) || ("0"..."9").contains(s) || ".-_/".unicodeScalars.contains(s))
        }) else { return "a branch takes only ASCII letters, digits and . _ / -" }
        if name == "HEAD" || name == "@" { return "HEAD is not a branch to make" }
        for bad in ["..", "//", "@{", "\\"] where name.contains(bad) { return "a branch has no \(bad)" }
        if name.hasSuffix("/") || name.hasSuffix(".") { return "a branch doesn't end in / or ." }
        for part in name.split(separator: "/", omittingEmptySubsequences: false) {
            guard let first = part.first else { return "a branch has no empty part" }
            if first == "." || first == "-" { return "no part of a branch starts with . or -" }
            if part.hasSuffix(".lock") { return "no part of a branch ends in .lock" }
        }
        return nil
    }

    /// Whether git itself takes `name` as a branch name: `git check-ref-format --branch <name>`, its own argv word,
    /// no shell, only after `branchProblem` said nothing (so it never starts with `-`).
    static func gitTakesBranch(_ name: String) async -> Bool {
        guard branchProblem(name) == nil, let run = await readGit(["check-ref-format", "--branch", name]) else { return false }
        return run.status == 0
    }

    /// The commit `ref` names in `repo`, as its full hash: `git rev-parse --verify --quiet --end-of-options <ref>^{commit}`.
    /// Nil when it names none, or isn't a name a mod may give. Only this hash ever reaches `worktree add`.
    static func resolveCommit(_ ref: String, repo: String) async -> String? {
        guard branchProblem(ref) == nil || ref == "HEAD",
              let run = await readGit(["-C", repo, "rev-parse", "--verify", "--quiet", "--end-of-options", ref + "^{commit}"]),
              run.status == 0 else { return nil }
        let hash = run.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return isHash(hash) ? hash : nil
    }

    /// 40 (SHA-1) or 64 (SHA-256) lowercase hex characters.
    static func isHash(_ text: String) -> Bool {
        (text.utf8.count == 40 || text.utf8.count == 64) && text.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Makes a worktree on a new branch a mod named (K10): `git -C repo worktree add -b <branch> <path> <hash>`, where
    /// the hash is `from` resolved (HEAD when nil). New branches only: a name that is taken (`branchTaken`: any branch
    /// that equals it ignoring case, or that it would sit inside or over, since a case-insensitive disk keeps loose
    /// refs as files) gets "-2" … "-50", so no branch that is there is ever moved. The folder is Coral's own, never the
    /// branch as a path: `modFolderName` (a slug and a hash of the whole name), so a folder clash never renames the
    /// branch. Parent folders are made 0700.
    static func create(repo: String, branch: String, from: String?, home: URL) async throws -> Worktree {
        if let problem = branchProblem(branch) { throw WorktreeError(message: "Not a branch Coral makes: \(problem).") }
        guard await gitTakesBranch(branch) else { throw WorktreeError(message: "Git doesn't take that branch name.") }
        guard let commit = await resolveCommit(from ?? "HEAD", repo: repo) else {
            throw WorktreeError(message: from == nil ? "\(repoName(repo)) has no commit to start from." : "There is no commit by that name in \(repoName(repo)).")
        }
        guard let existing = await branches(repo) else { throw WorktreeError(message: "Coral couldn't read the branches in \(repoName(repo)).") }
        let parent = root(home: home).appendingPathComponent("\(slug(repoName(repo), empty: "repo"))-\(hash(repo))",
                                                              isDirectory: true)
        try makePrivateFolders(parent, home: home)
        for n in 1...maxSuffix {
            let name = n == 1 ? branch : "\(branch)-\(n)"
            guard branchProblem(name) == nil else { break }
            if branchTaken(name, by: existing) { continue }
            guard let path = freeFolder(in: parent, for: name) else { continue }
            guard let add = await runGit(["-C", repo, "worktree", "add", "-b", name, path, commit]) else {
                throw WorktreeError(message: "Git took too long to make the worktree.")
            }
            guard add.status == 0 else {
                throw WorktreeError(message: "Git couldn't make the worktree: \(firstLine(add.err))")
            }
            return Worktree(repo: repo, path: path, branch: name)
        }
        throw WorktreeError(message: "Every worktree name for that branch is taken.")
    }

    /// Every local branch, by name: `git for-each-ref --format=%(refname) refs/heads/` (packed ones too). Nil when git
    /// fails.
    static func branches(_ repo: String) async -> [String]? {
        guard let run = await readGit(["-C", repo, "for-each-ref", "--format=%(refname)", "refs/heads/"]), run.status == 0 else { return nil }
        return run.out.split(whereSeparator: \.isNewline).compactMap { line in
            line.hasPrefix("refs/heads/") ? String(line.dropFirst("refs/heads/".count)) : nil
        }
    }

    /// Whether making `name` could touch a branch that is there: one equal to it ignoring case, or one it would sit
    /// inside or over ("fix" and "fix/a"), part by part ignoring case. On a case-insensitive disk `-b Main` writes over a
    /// packed `main`; git's own check, case-sensitive for packed refs, doesn't see it.
    static func branchTaken(_ name: String, by existing: [String]) -> Bool {
        let parts = name.lowercased().split(separator: "/", omittingEmptySubsequences: false)
        return existing.contains { other in
            let theirs = other.lowercased().split(separator: "/", omittingEmptySubsequences: false)
            let shared = min(parts.count, theirs.count)
            return Array(parts.prefix(shared)) == Array(theirs.prefix(shared))
        }
    }

    /// Coral's folder for a mod's branch: its slug (at most 40) and 6 hex of SHA256 of the whole name, so two names
    /// never share one; "-2" … when even that is on disk (a leftover), compared ignoring case. Nil when none is free.
    static func freeFolder(in parent: URL, for name: String) -> String? {
        let base = "\(slug(name, empty: "agent"))-\(hash(name))"
        let taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []).map { $0.lowercased() })
        for n in 1...maxSuffix {
            let folder = n == 1 ? base : "\(base)-\(n)"
            var info = stat()
            let path = parent.appendingPathComponent(folder).path
            if taken.contains(folder.lowercased()) || lstat(path, &info) == 0 { continue }
            return path
        }
        return nil
    }

    /// How many of Coral's worktrees of the project's repo are on disk: `git worktree list --porcelain` entries inside
    /// Coral's folder for that repo. What K10's "8 a project" counts, across launches and whoever made them.
    static func coralWorktreeCount(projectFolder: String, home: URL) async -> Int {
        guard let top = await repoTop(projectFolder),
              let run = await readGit(["-C", top, "worktree", "list", "--porcelain"]), run.status == 0 else { return 0 }
        let parent = canonical(root(home: home).appendingPathComponent("\(slug(repoName(top), empty: "repo"))-\(hash(top))").path)
        return run.out.split(whereSeparator: \.isNewline).filter { line in
            line.hasPrefix("worktree ") && canonical(String(line.dropFirst("worktree ".count))).hasPrefix(parent + "/")
        }.count
    }

    /// The folder an agent should start in: the worktree's path plus the project folder's path inside the repo
    /// (a project that is a subfolder of the repo keeps its subfolder), when that subfolder exists in the
    /// worktree; else the worktree's path.
    static func workingFolder(project: String, worktree: Worktree) -> String {
        let top = canonical(worktree.repo)
        let folder = canonical(project)
        guard folder.hasPrefix(top + "/") else { return worktree.path }
        let inside = String(folder.dropFirst(top.count + 1))
        let candidate = URL(fileURLWithPath: worktree.path, isDirectory: true).appendingPathComponent(inside).path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue else {
            return worktree.path
        }
        return candidate
    }

    /// How many paths in the worktree are changed or untracked; nil when git fails.
    /// Runs with the repo's code-running settings off (O1.6d): it runs on its own when the Overview board shows, and a
    /// repo unpacked from an archive brings its own `.git/config`. A repo whose own config names a filter or diff
    /// driver, an include or another work tree isn't counted at all.
    static func uncommittedCount(_ worktree: Worktree) async -> Int? {
        guard let listed = await readGit(["-C", worktree.path, "config", "--list", "--null", "--show-scope", "--includes"]),
              listed.status == 0, case .drivers(let drivers)? = CommandRisk.config(Data(listed.out.utf8)) else { return nil }
        guard let run = await readGit(["-C", worktree.path, "status", "--porcelain=v1", "-z", "--untracked-files=normal"],
                                      drivers: drivers), run.status == 0 else { return nil }
        return countStatusEntries(run.out)
    }

    /// Entries in `git status --porcelain=v1 -z` output. A rename or copy is followed by its old path, which
    /// isn't counted.
    static func countStatusEntries(_ output: String) -> Int {
        var count = 0
        var skipNext = false
        for field in output.split(separator: "\0", omittingEmptySubsequences: true) {
            if skipNext {
                skipNext = false
                continue
            }
            count += 1
            let codes = field.prefix(2)
            if codes.contains("R") || codes.contains("C") { skipNext = true }
        }
        return count
    }

    /// Removes the worktree (after the user said yes) and deletes its branch when nothing on it is unmerged:
    /// `git worktree remove --force`, then `git branch -d`. Refuses any path that isn't inside Coral's worktree
    /// folder. Returns whether the branch was kept.
    static func remove(_ worktree: Worktree, home: URL) async throws -> RemovedWorktree {
        let folder = canonical(root(home: home).path)
        let path = canonical(worktree.path)
        guard path.hasPrefix(folder + "/"), path != folder else {
            throw WorktreeError(message: "That folder isn't one of Coral's worktrees, so Coral won't remove it.")
        }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard let run = await runGit(["-C", worktree.repo, "worktree", "remove", "--force", path]) else {
                throw WorktreeError(message: "Git took too long to remove the worktree.")
            }
            guard run.status == 0 else {
                throw WorktreeError(message: "Git couldn't remove the worktree: \(firstLine(run.err))")
            }
        } else {
            // Already gone from disk: only git's record of it is left.
            _ = await runGit(["-C", worktree.repo, "worktree", "prune"])
        }
        // Only a branch Coral named; a safe delete keeps one with commits that aren't merged.
        guard worktree.branch.hasPrefix("wt/") else { return RemovedWorktree(branchKept: true) }
        let delete = await runGit(["-C", worktree.repo, "branch", "-d", worktree.branch])
        return RemovedWorktree(branchKept: delete?.status != 0)
    }

    // MARK: Private

    private static func runGit(_ arguments: [String]) async -> CLIResult? {
        await ConnectionsReader.runCLI(git, arguments, timeout)
    }

    /// A read that runs on its own, with git's code-running settings off (`CommandRisk.quietGitOptions`) and the
    /// named drivers too.
    static func readGit(_ arguments: [String], drivers: CommandRisk.Drivers = .init()) async -> CLIResult? {
        await ConnectionsReader.runCLI(git, readArguments(arguments, drivers: drivers), timeout,
                                       environment: CommandRisk.quietGitEnvironment, cap: ConnectionsReader.outputCap)
    }

    static func readArguments(_ arguments: [String], drivers: CommandRisk.Drivers = .init()) -> [String] {
        CommandRisk.quietGitOptions + CommandRisk.driverOptions(drivers) + arguments
    }

    static func slug(_ text: String, empty: String) -> String {
        var out = ""
        for ch in text.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
            } else if !out.isEmpty && out.last != "-" {
                out.append("-")
            }
        }
        out = String(out.prefix(40))
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? empty : out
    }

    private static func repoName(_ repo: String) -> String {
        (repo as NSString).lastPathComponent
    }

    /// 6 hex characters of SHA256(repo), so two repos with one name get their own folders.
    private static func hash(_ repo: String) -> String {
        SHA256.hash(data: Data(repo.utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? "no reason given." : String(line.prefix(200))
    }

    /// `path` standardized with every link resolved; a part that doesn't exist yet is kept as written.
    static func canonical(_ path: String) -> String {
        let standard = (path as NSString).standardizingPath
        if let resolved = realpath(standard, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let parent = (standard as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != standard else { return standard }
        return (canonical(parent) as NSString).appendingPathComponent((standard as NSString).lastPathComponent)
    }

    /// `~/.coral`, `~/.coral/worktrees` and `folder` (inside it), each made 0700 when missing; each must be a real
    /// folder this user owns. The ones under `.coral` are tightened to 0700.
    private static func makePrivateFolders(_ folder: URL, home: URL) throws {
        let coral = home.appendingPathComponent(".coral", isDirectory: true)
        for (index, dir) in [coral, root(home: home), folder].enumerated() {
            if mkdir(dir.path, 0o700) != 0, errno != EEXIST {
                throw WorktreeError(message: "Coral couldn't make \(dir.lastPathComponent) (\(String(cString: strerror(errno)))).")
            }
            var info = stat()
            guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
                throw WorktreeError(message: "\(dir.path) isn't a plain folder you own, so Coral won't use it.")
            }
            if index > 0, info.st_mode & 0o077 != 0, chmod(dir.path, 0o700) != 0 {
                throw WorktreeError(message: "Coral couldn't make \(dir.lastPathComponent) private.")
            }
        }
    }
}
