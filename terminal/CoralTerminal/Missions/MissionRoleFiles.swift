#if MISSIONS
import Darwin
import Foundation
import Observation

/// Reads and writes role files (missions-plan.md 4.0). The repo's are read from the project's checked-out commit
/// through git (a regular file only, never a link, at most `MissionRoles.maxFileBytes`), so what a step changes on
/// its branch never reaches its own rules. The person's are read from `~/.coral/roles/`. Saving a rule writes the
/// file through a fresh temp file and a rename, in real folders only: agents can write in the repo and the home
/// folder, so a link planted at `.coral`, `roles` or the file is refused, never written through.
enum MissionRoleFiles {
    enum Target: String, Sendable { case yours, repo }

    struct Failure: Error, Equatable, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static func yoursFolder(home: URL) -> URL { home.appendingPathComponent(".coral/roles", isDirectory: true) }

    static func yoursFile(_ role: MissionRole, home: URL) -> URL {
        yoursFolder(home: home).appendingPathComponent(role.fileName)
    }

    // MARK: Reading

    /// What one project holds for every role, and the branch its commit is on ("main"), or nil outside a repo.
    struct Project: Equatable, Sendable {
        var found: [MissionRole: MissionRoles.Found]
        var branch: String?
        var repo: String?
    }

    static func read(projectFolder: String?, home: URL) async -> Project {
        var found: [MissionRole: MissionRoles.Found] = [:]
        for role in MissionRole.allCases { found[role] = MissionRoles.Found(yours: readYours(role, home: home)) }
        guard let folder = projectFolder, let repo = await Worktrees.repoTop(folder) else {
            return Project(found: found, branch: nil, repo: nil)
        }
        let branch = await Worktrees.currentBranch(repo)
        // The project folder on one of Coral's step branches (the person trying a step's work): its commit is the
        // step's, so its repo rules would be the step's own. None are read until it is back on its own branch.
        if branch.map(isStepBranch) ?? false { return Project(found: found, branch: branch, repo: repo) }
        guard let head = await Worktrees.readGit(["-C", repo, "rev-parse", "--verify", "HEAD^{commit}"]), head.status == 0
        else { return Project(found: found, branch: branch, repo: repo) }
        let commit = head.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard commit.count >= 40, commit.allSatisfy(\.isHexDigit) else { return Project(found: found, branch: branch, repo: repo) }
        let paths = MissionRole.allCases.map(MissionRoles.repoPath) + MissionRoles.sharedFiles
        // Read at that one commit, so a ref moving between reads can't mix two versions.
        let blobs = await readCommitted(paths, repo: repo, commit: commit)
        for role in MissionRole.allCases {
            found[role]?.roleFile = blobs[MissionRoles.repoPath(role)]
            for file in MissionRoles.sharedFiles { found[role]?.shared[file] = blobs[file] }
            found[role]?.commit = commit
        }
        return Project(found: found, branch: branch, repo: repo)
    }

    /// `coral/<mission>/<key>`, the branches Coral makes for steps (`MissionTools.branch`).
    static func isStepBranch(_ branch: String) -> Bool {
        branch.hasPrefix("coral/") && branch.split(separator: "/").count == 3
    }

    /// The person's file. A link is followed (their dotfiles may live elsewhere), but what is read is what was
    /// checked: one open that never blocks (a FIFO can't hang the main actor), then fstat on that descriptor.
    static func readYours(_ role: MissionRole, home: URL) -> String? {
        let fd = open(yoursFile(role, home: home).path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= MissionRoles.maxFileBytes
        else { return nil }
        return String(decoding: readAll(fd, size: Int(info.st_size)), as: UTF8.self)
    }

    /// A regular file, not a link (to an app or a `.command`) or anything else: the only kind Open hands to an app.
    static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// The files at HEAD that are regular blobs (mode 100644 or 100755) small enough to read, by path.
    static func readCommitted(_ paths: [String], repo: String, commit: String = "HEAD") async -> [String: String] {
        guard let list = await Worktrees.readGit(["-C", repo, "ls-tree", "-l", "-z", commit, "--"] + paths),
              list.status == 0 else { return [:] }
        var out: [String: String] = [:]
        for entry in committedEntries(list.out) where paths.contains(entry.path) {
            guard let blob = await Worktrees.readGit(["-C", repo, "cat-file", "blob", entry.hash]), blob.status == 0,
                  !blob.outCut else { continue }
            out[entry.path] = blob.out
        }
        return out
    }

    /// `ls-tree -l -z` lines ("<mode> <type> <hash> <size>\t<path>") for regular blobs within the size cap.
    static func committedEntries(_ text: String) -> [(path: String, hash: String)] {
        text.split(separator: "\0").compactMap { line in
            guard let tab = line.firstIndex(of: "\t") else { return nil }
            let fields = line[..<tab].split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count == 4, ["100644", "100755"].contains(fields[0]), fields[1] == "blob",
                  fields[2].allSatisfy(\.isHexDigit), let size = Int(fields[3]), size <= MissionRoles.maxFileBytes
            else { return nil }
            return (String(line[line.index(after: tab)...]), String(fields[2]))
        }
    }

    // MARK: Writing

    /// Adds the person's rule to their file or the repo's (in the working tree: it reaches agents once the person
    /// commits it). Returns the file it wrote.
    @discardableResult
    static func save(_ offer: MissionRoles.Offer, role: MissionRole, to target: Target, repo: String?,
                     home: URL) throws(Failure) -> URL {
        guard offer.isComplete else { throw Failure(message: "A rule needs a When and a Then.") }
        let file = try fileURL(role, target: target, repo: repo, home: home)
        let existing = try readOwn(file)
        try write(MissionRoles.adding(offer, to: existing, role: role), to: file, private: target == .yours)
        return file
    }

    /// Makes the role's file with its header when it isn't there yet (Make on the Roles page).
    @discardableResult
    static func make(_ role: MissionRole, to target: Target, repo: String?, home: URL) throws(Failure) -> URL {
        let file = try fileURL(role, target: target, repo: repo, home: home)
        if try readOwn(file) == nil { try write(MissionRoles.header(role), to: file, private: target == .yours) }
        return file
    }

    /// The rules already in the file a save would write to, for the conflict check.
    static func existingRules(_ role: MissionRole, target: Target, repo: String?, home: URL) -> [String] {
        guard let file = try? fileURL(role, target: target, repo: repo, home: home),
              let text = try? readOwn(file) else { return [] }
        return MissionRoles.rules(in: text)
    }

    static func fileURL(_ role: MissionRole, target: Target, repo: String?, home: URL) throws(Failure) -> URL {
        switch target {
        case .yours: return yoursFile(role, home: home)
        case .repo:
            guard let repo else { throw Failure(message: "This project isn't a git repo.") }
            return URL(fileURLWithPath: repo).appendingPathComponent(MissionRoles.repoPath(role))
        }
    }

    /// The file's text, nil when it isn't there. A link, at the file or at `.coral` or `roles` above it, or anything
    /// not a regular file is refused: every part is opened from the one above it, never following a link.
    private static func readOwn(_ file: URL) throws(Failure) -> String? {
        guard let roles = try openRoles(file, create: false, private: false) else { return nil }
        defer { close(roles) }
        let fd = openat(roles, file.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure(message: "\(file.lastPathComponent) is a link or not a file, so Coral leaves it alone.")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw Failure(message: "\(file.lastPathComponent) is a link or not a file, so Coral leaves it alone.")
        }
        guard Int(info.st_size) <= MissionRoles.maxFileBytes else {
            throw Failure(message: "\(file.lastPathComponent) is too big to add to.")
        }
        return String(decoding: readAll(fd, size: Int(info.st_size)), as: UTF8.self)
    }

    /// Opens `<base>/.coral/roles` for `file` (`<base>/.coral/roles/<name>`): each folder opened from the one above
    /// it with O_DIRECTORY | O_NOFOLLOW (made first when `create`), so a link swapped in at any point is refused, not
    /// followed. Nil when it isn't there and `create` is false.
    private static func openRoles(_ file: URL, create: Bool, private isPrivate: Bool) throws(Failure) -> Int32? {
        let rolesURL = file.deletingLastPathComponent()
        let coralURL = rolesURL.deletingLastPathComponent()
        var dir = open(coralURL.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        guard dir >= 0 else { throw Failure(message: "Coral couldn't open \(coralURL.deletingLastPathComponent().lastPathComponent).") }
        for name in [coralURL.lastPathComponent, rolesURL.lastPathComponent] {
            if create, mkdirat(dir, name, isPrivate ? 0o700 : 0o755) != 0, errno != EEXIST {
                close(dir)
                throw Failure(message: "Coral couldn't make \(name).")
            }
            let next = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            let failed = errno
            close(dir)
            guard next >= 0 else {
                if failed == ENOENT, !create { return nil }
                throw Failure(message: "\(name) is a link or not a folder, so Coral writes nothing there.")
            }
            dir = next
        }
        return dir
    }

    private static func readAll(_ fd: Int32, size: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: size)
        var got = 0
        while got < size {
            let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, size - got) }
            guard n > 0 else { break }
            got += n
        }
        return Array(bytes.prefix(got))
    }

    /// Writes through a temp file made with O_EXCL | O_NOFOLLOW in the opened `roles` folder and a `renameat` there,
    /// which replaces a link planted at the name rather than writing through it.
    private static func write(_ text: String, to file: URL, private isPrivate: Bool) throws(Failure) {
        guard let roles = try openRoles(file, create: true, private: isPrivate) else {
            throw Failure(message: "Coral couldn't make roles.")
        }
        defer { close(roles) }
        let name = file.lastPathComponent
        let temp = ".\(name).\(UUID().uuidString).tmp"
        let fd = openat(roles, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, isPrivate ? 0o600 : 0o644)
        guard fd >= 0 else { throw Failure(message: "Coral couldn't write \(name).") }
        let bytes = Array(text.utf8)
        let wrote = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard wrote == bytes.count, renameat(roles, temp, roles, name) == 0 else {
            unlinkat(roles, temp, 0)
            throw Failure(message: "Coral couldn't write \(name).")
        }
    }
}

/// The rules each project's roles get, read in the background and kept for the briefs, which are built where no
/// await fits (a step's start, a session that starts again). A missing read hands over Coral's own text only.
@MainActor @Observable
final class MissionRoleCache {
    static let shared = MissionRoleCache()

    private(set) var projects: [String: MissionRoleFiles.Project] = [:]
    @ObservationIgnored var home = FileManager.default.homeDirectoryForCurrentUser
    /// The handed text per role and folder, made once per read (a guard sync builds every busy step's brief).
    @ObservationIgnored private var handedMemo: [String: String] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    /// Reads the project's role files again. Called when a lead reads usage or proposes, when the Roles page opens,
    /// and the first time a brief needs a folder not read since launch.
    func refresh(_ folder: String) async {
        reading.insert(folder)
        defer { reading.remove(folder) }
        projects[folder] = await MissionRoleFiles.read(projectFolder: folder, home: home)
        handedMemo = handedMemo.filter { !$0.key.hasSuffix("|" + folder) }
    }

    /// Whether `folder` still needs its first read (none done and none under way).
    func needsRead(_ folder: String) -> Bool { projects[folder] == nil && !reading.contains(folder) }

    func set(_ role: MissionRole, folder: String?) -> MissionRoles.RuleSet {
        let found = folder.flatMap { projects[$0]?.found[role] }
            ?? MissionRoles.Found(yours: MissionRoleFiles.readYours(role, home: home))
        return MissionRoles.set(role, found: found)
    }

    /// `MissionRoles.handed` for the role and folder, kept until the folder is read again.
    func handed(_ role: MissionRole, folder: String?, maxBytes: Int = MissionRoles.handedBytes) -> String {
        guard let folder, projects[folder] != nil else { return MissionRoles.handed(set(role, folder: folder), maxBytes: maxBytes) }
        let key = "\(role.rawValue)|\(maxBytes)|\(folder)"
        if let text = handedMemo[key] { return text }
        let text = MissionRoles.handed(set(role, folder: folder), maxBytes: maxBytes)
        handedMemo[key] = text
        return text
    }
}
#endif
