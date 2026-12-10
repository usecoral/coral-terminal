import CGit2
import CryptoKit
import Darwin
import Foundation

/// P3.6 (docs/36 §14.1): History's git. One folder's private history as a real git repository, kept by
/// libgit2 built into the app (vendor/LIBGIT2.md), so it works on a Mac with no developer tools and nothing the
/// person's or the repository's git config names is ever run.
///
/// What it rests on:
/// - **The git dir is Coral's own and never inside the work tree.** It is walked before it is opened, by open folder
///   and without following a link: anything in it that is not a plain file with one name or a real folder, of this
///   user's, is refused, and so is anything a git other than this one left there (a pack, `packed-refs`, a reflog, a
///   file that points at another folder). A `.git` inside the work tree is someone else's: never opened, never
///   recorded, never removed.
/// - **libgit2 only reads and writes loose objects.** It is given an object store with no pack reader and no
///   alternates, and an empty config in place of the repository's own. The branch is one file, `refs/heads/main`,
///   that this file reads and writes itself: libgit2's refs, reflogs, index, checkout, diff, attributes and filters
///   are never called. `HEAD` and `config` are put back as Coral writes them before every open.
/// - **libgit2 never sees the work tree.** The repository is opened as a bare one. This file reads and writes the
///   work tree itself, the way `PartFiles` does: every step by an open folder, never through a link, plain files only.
/// - **No config from outside the repository.** Before a repository is opened, libgit2 is told to look nowhere for
///   the system, XDG, global and ProgramData files, and this libgit2 has no code that starts a program.
/// - **Everything read is measured first.** An object's size comes from its header before it is loaded, and a commit
///   or a restore over its limits stops before it writes.
///
/// An actor: its work is file reading and hashing, and never runs on the main thread. Nothing here is atomic across
/// files: a restore checks all it can before its first change, but a disk error half way leaves the files it had
/// written, so commit first and nothing is lost.
actor GitStore {
    struct Problem: Error, Equatable, Sendable, CustomStringConvertible {
        let description: String
        /// For a path-level undo or redo that met a file changed since: that file's path.
        var changedAgain: String? = nil
        /// For a restore that met something History never held in the way (V1.2): its path. Words for a person name
        /// only its plain last name (`PartHistory.plainName`), never the whole description.
        var inTheWay: String? = nil
        init(_ description: String, changedAgain: String? = nil, inTheWay: String? = nil) {
            self.description = description
            self.changedAgain = changedAgain
            self.inTheWay = inTheWay
        }
    }

    /// Which paths of the work tree belong to history. Everything else is never read, written or removed. Fixed for
    /// a store's life, and written into each commit, so a restore only manages the places its commit kept.
    struct Paths: Sendable {
        /// Names at the top of the work tree: a folder with all that is under it, or one file.
        var roots: Set<String>
        /// Paths under the roots that history leaves alone, as `parts/clock/error.txt`. Asked for every file and
        /// every folder (a folder it names is left alone whole), with the path in the form the Mac's disk compares
        /// names by: composed (NFC) and lowercased. So `parts/clock/ERROR.TXT` is asked as `parts/clock/error.txt`.
        var except: @Sendable (String) -> Bool = { _ in false }

        fileprivate func checkedRoots() throws(Problem) -> [String] {
            // With none, a commit would record that everything is gone.
            guard !roots.isEmpty else { throw Problem("History has no place to keep") }
            for root in roots {
                let plain = GitStore.isPlainName(root) && !GitStore.isTemp(root)
                    && !root.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || CharacterSet.newlines.contains($0) }
                guard plain else { throw Problem("\(root) can't be a place History keeps") }
            }
            guard Set(roots.map(GitStore.fold)).count == roots.count else {
                throw Problem("History can't keep two places a Mac reads as one")
            }
            return roots.sorted()
        }
    }

    /// Something in an owned path that history doesn't hold, and why.
    struct Skipped: Hashable, Sendable {
        enum Reason: String, Sendable {
            /// A symbolic link.
            case link
            /// A file with more than one name.
            case hardLink
            /// A pipe, a socket, a device.
            case notAFile
            case tooLarge
            /// Another user's file or folder.
            case notYours
            /// A plain file or folder of this user's that can't be opened. A commit stops at one; a restore leaves it.
            case unreadable
            /// A name git won't store, `.git` in any spelling among them.
            case name
            /// More than `depthLimit` folders down.
            case tooDeep
        }

        let path: String
        let reason: Reason
    }

    /// One commit, as the list shows it. What it changed is `changes(of:)`, asked for one commit at a time.
    struct Entry: Equatable, Sendable {
        let id: String
        let time: Date
        /// The message's first paragraph on one line.
        let subject: String
        /// The trailers Coral wrote under the message. Nothing in the message's own text is ever read as one.
        let trailers: [String: String]
        /// Its first parent's id; nil for the first commit (V1.2: the first can't be undone).
        var parent: String? = nil
    }

    /// The paths one commit changed, against the one before it.
    struct Changes: Equatable, Sendable {
        var added: [String] = []
        var modified: [String] = []
        var deleted: [String] = []
    }

    /// A file larger than this stays out of history unless the caller says otherwise.
    static let sizeLimit = 2 * 1024 * 1024
    /// All the files of one commit, or of one restore, together.
    static let totalLimit = 256 * 1024 * 1024
    /// More files and folders than this in one commit, or entries in the trees one call reads, is a problem, not a
    /// longer wait.
    static let fileLimit = 20_000
    static let depthLimit = 32
    static let author = (name: "Coral", email: "coral@localhost")

    nonisolated let gitDir: URL
    nonisolated let workTree: URL
    private let paths: Paths
    private let roots: [String]
    private let fileLimit: Int
    private let handles: Handles
    private var repo: OpaquePointer { handles.repo }
    private var odb: OpaquePointer { handles.odb }
    private var probe: OpaquePointer { handles.probe }

    /// libgit2's own, freed together when the store goes. Only ever used from inside the actor.
    private final class Handles: @unchecked Sendable {
        let repo: OpaquePointer
        /// Loose objects only: no pack reader, no alternates, no commit graph.
        let odb: OpaquePointer
        /// An empty tree builder kept to ask libgit2 whether it would store a name.
        let probe: OpaquePointer

        init(repo: OpaquePointer, odb: OpaquePointer, probe: OpaquePointer) {
            self.repo = repo
            self.odb = odb
            self.probe = probe
        }

        deinit {
            git_treebuilder_free(probe)
            git_odb_free(odb)
            git_repository_free(repo)
        }
    }

    // MARK: Opening

    /// Opens the repository in `gitDir`, or makes one there (the folder itself is made when missing, its parent is
    /// not). `workTree` is the folder whose files are kept. Neither may be inside the other: the two are only ever
    /// joined here, never by git's config.
    init(gitDir: URL, workTree: URL, paths: Paths, fileLimit: Int = GitStore.fileLimit) async throws(Problem) {
        try self.init(gitDir: gitDir, workTree: workTree, paths: paths, fileLimit: fileLimit, globalConfig: "")
    }

    #if DEBUG
    /// For tests alone, and not in a Release build: `globalConfigFolder` is a folder libgit2 reads a `.gitconfig`
    /// from, to show that one changes nothing. The setting is the whole process's, set again by every `init`.
    init(gitDir: URL, workTree: URL, paths: Paths, globalConfigFolder: URL) async throws(Problem) {
        try self.init(gitDir: gitDir, workTree: workTree, paths: paths, fileLimit: GitStore.fileLimit,
                      globalConfig: globalConfigFolder.path)
    }
    #endif

    private init(gitDir: URL, workTree: URL, paths: Paths, fileLimit: Int, globalConfig: String) throws(Problem) {
        let git = gitDir.standardizedFileURL, tree = workTree.standardizedFileURL
        self.gitDir = git
        self.workTree = tree
        self.paths = paths
        self.fileLimit = fileLimit
        let roots = try paths.checkedRoots()
        self.roots = roots
        try Self.checkApart(gitDir: git.path, workTree: tree.path)

        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard Self.started else { throw Problem("History's git can't start") }
        for level in Self.configLevels {
            #if DEBUG
            let path = level == GIT_CONFIG_LEVEL_GLOBAL ? globalConfig : ""
            #else
            let path = ""
            #endif
            guard coral_git_set_search_path(level.rawValue, path) == 0 else { throw Problem("History's git can't be set up") }
        }
        let folder = try Self.openGitDir(git.path, making: true)
        defer { close(folder) }
        // Before libgit2 is given the path: it follows links and waits on pipes, and this walk does neither.
        try Self.inspect(folder, path: "")
        try Self.putInOrder(folder)
        let opened = try Self.open(git.path)
        for root in roots where !Self.storable(root, probe: opened.probe) {
            throw Problem("\(root) can't be a place History keeps")
        }
        handles = opened
    }

    /// The newest commit's id, or nil before the first (or when the branch can't be read).
    var head: String? {
        guard let id = try? tip() else { return nil }
        return Self.hex(id)
    }

    // MARK: Commit

    /// Records the owned paths as they are now: one commit by Coral, `message` and under it one `Key: value` line per
    /// trailer. Returns its id, or nil when nothing changed since the last one, and what was left out. Only plain
    /// files go in: a link, a file with a second name, a pipe, another user's file or one over `sizeLimit` is
    /// skipped, and so is a folder that holds nothing else. A path the last commit had that is skipped now is
    /// recorded as gone. Every file is recorded as an ordinary one: history doesn't keep the executable bit.
    ///
    /// Stops with nothing committed when a file of the person's can't be read (it is never recorded as gone), when
    /// a folder can't be listed whole, and when there are more than the store's file limit of files and folders or
    /// more than `totalLimit` bytes. The limits are checked on a first pass that only measures, so over them nothing
    /// is written at all.
    @discardableResult
    func commit(message: String, trailers: [String: String] = [:], sizeLimit: Int = GitStore.sizeLimit,
                totalLimit: Int = GitStore.totalLimit) throws(Problem) -> (id: String?, skipped: [Skipped]) {
        let text = try Self.text(message, trailers, roots: roots)
        let (draft, skipped) = try draft(sizeLimit: sizeLimit, totalLimit: totalLimit)
        guard let draft else { return (nil, skipped) }
        return (try commit(draft, text: text), skipped)
    }

    /// The owned paths as they are now, written as a tree but not yet a commit, and what differs from the newest
    /// commit (V1.1): History words its message from what changed before it commits. Nil when nothing changed (or,
    /// before the first commit, when there is no file at all). The same rules and limits as `commit`.
    struct Draft: Equatable, Sendable {
        /// The tree's id.
        let tree: String
        /// The commit it was compared with: the newest when it was made. Nil before the first.
        let parent: String?
        let changes: Changes
        /// Which draft this is: a commit made from the newest draft, with nothing written in between, doesn't walk
        /// the git dir a second time.
        let token: UUID
    }

    /// The newest draft's token, until anything here writes.
    private var freshDraft: UUID?

    func draft(sizeLimit: Int = GitStore.sizeLimit, totalLimit: Int = GitStore.totalLimit) throws(Problem) -> (draft: Draft?, skipped: [Skipped]) {
        try checkGitDir()
        let root = try openWorkTree()
        defer { close(root) }

        var measure = Walk(limit: sizeLimit, total: totalLimit, writes: false)
        for name in roots { _ = try record(name, in: root, path: name, depth: 0, walk: &measure) }

        var walk = Walk(limit: sizeLimit, total: totalLimit, writes: true)
        var builder: OpaquePointer?
        try check(git_treebuilder_new(&builder, repo, nil), "History can't be written")
        defer { git_treebuilder_free(builder) }
        for name in roots {
            guard var made = try record(name, in: root, path: name, depth: 0, walk: &walk) else { continue }
            try check(git_treebuilder_insert(nil, builder, name, &made.id, made.mode), "History can't be written")
        }
        var treeID = git_oid()
        try check(git_treebuilder_write(&treeID, builder), "History can't be written")

        let last = try tip()
        var parent: OpaquePointer?
        if let last { parent = try commitObject(last) }
        defer { git_commit_free(parent) }
        var budget = 0
        var before: OpaquePointer?
        defer { git_tree_free(before) }
        if let parent {
            if git_oid_equal(&treeID, git_commit_tree_id(parent)) != 0 { return (nil, walk.skipped) }
            if let was = git_commit_tree_id(parent)?.pointee { before = try treeObject(was, entries: &budget, cap: 2 * fileLimit) }
        } else if walk.files == 0 {
            return (nil, walk.skipped)
        }
        let tree = try treeObject(treeID, entries: &budget, cap: 2 * fileLimit)
        defer { git_tree_free(tree) }
        var changes = Changes()
        try compare(before, tree, prefix: "", depth: 0, only: nil, budget: &budget, into: &changes)
        let made = Draft(tree: Self.hex(treeID), parent: last.map(Self.hex), changes: changes, token: UUID())
        freshDraft = made.token
        return (made, walk.skipped)
    }

    /// Makes a draft the newest commit: Coral's, with `message` and the trailers. Refused when another commit came
    /// after the one the draft was compared with, so a message never names changes it doesn't hold.
    @discardableResult
    func commit(_ draft: Draft, message: String, trailers: [String: String] = [:]) throws(Problem) -> String {
        try commit(draft, text: try Self.text(message, trailers, roots: roots))
    }

    private func commit(_ draft: Draft, text: String) throws(Problem) -> String {
        // The draft walked the git dir just now, and nothing was written here since.
        if draft.token != freshDraft { try checkGitDir() }
        freshDraft = nil
        guard let treeID = Self.oid(draft.tree) else { throw Problem("that is not a version's id") }
        let last = try tip()
        guard last.map(Self.hex) == draft.parent else { throw Problem("History moved on since this change was read") }
        var parent: OpaquePointer?
        if let last { parent = try commitObject(last) }
        defer { git_commit_free(parent) }

        var none = 0
        let tree = try treeObject(treeID, entries: &none, cap: fileLimit)
        defer { git_tree_free(tree) }
        var signature: UnsafeMutablePointer<git_signature>?
        let now = Date()
        try check(git_signature_new(&signature, Self.author.name, Self.author.email, git_time_t(now.timeIntervalSince1970),
                                    Int32(TimeZone.current.secondsFromGMT(for: now) / 60)), "History can't be written")
        defer { git_signature_free(signature) }
        var id = git_oid()
        var parents: [OpaquePointer?] = parent.map { [$0] } ?? []
        // libgit2 writes the commit object as given and moves no ref (none is named): it reads no commit.gpgsign,
        // runs no hook, and makes no signature (a signed commit is only ever one whose signature the caller hands
        // it, which this file never does).
        try check(git_commit_create(&id, repo, nil, signature, signature, nil, text, tree, parents.count, &parents),
                  "History can't be written")
        try setTip(id)
        return Self.hex(id)
    }

    /// What one walk of the work tree carries along. The first walk of a commit only measures.
    private struct Walk {
        let limit: Int
        let total: Int
        let writes: Bool
        var files = 0
        var entries = 0
        var bytes = 0
        var skipped: [Skipped] = []

        mutating func skip(_ path: String, _ reason: Skipped.Reason) {
            skipped.append(Skipped(path: path, reason: reason))
        }
    }

    /// The blob or tree for one name in an open folder, written to the object store. Nil when there is nothing to
    /// record: no such name, something skipped, a folder with no file under it, or a walk that only measures.
    private func record(_ name: String, in folder: Int32, path: String, depth: Int,
                        walk: inout Walk) throws(Problem) -> (id: git_oid, mode: git_filemode_t)? {
        // A file a restore was writing when it was cut short is not the person's.
        if Self.isTemp(name) || paths.except(Self.fold(path)) { return nil }
        guard Self.storable(name, probe: probe) else {
            walk.skip(path, .name)
            return nil
        }
        switch Self.look(name, in: folder, limit: walk.limit) {
        case .missing:
            return nil
        case .skipped(.unreadable):
            throw Problem("\(path) can't be read, so nothing was recorded")
        case .skipped(let reason):
            walk.skip(path, reason)
            return nil
        case .file(let fd, let size):
            defer { close(fd) }
            try count(path, in: &walk)
            walk.files += 1
            guard walk.writes else {
                walk.bytes += size
                guard walk.bytes <= walk.total else { throw Problem("History keeps at most \(Self.size(walk.total)) at a time") }
                return nil
            }
            let data: Data
            switch Self.read(fd, limit: walk.limit) {
            case .data(let read): data = read
            case .tooLarge:
                walk.skip(path, .tooLarge)
                return nil
            case .failed:
                throw Problem("\(path) can't be read, so nothing was recorded")
            }
            walk.bytes += data.count
            guard walk.bytes <= walk.total else { throw Problem("History keeps at most \(Self.size(walk.total)) at a time") }
            var id = git_oid()
            var none: UInt8 = 0
            let code = data.isEmpty ? git_blob_create_from_buffer(&id, repo, &none, 0)
                : data.withUnsafeBytes { git_blob_create_from_buffer(&id, repo, $0.baseAddress, $0.count) }
            try check(code, "History can't be written")
            return (id, GIT_FILEMODE_BLOB)
        case .folder(let fd):
            defer { close(fd) }
            guard depth < Self.depthLimit else {
                walk.skip(path, .tooDeep)
                return nil
            }
            try count(path, in: &walk)
            let children = try Self.names(in: fd, limit: fileLimit, of: path).sorted()
            guard walk.writes else {
                for child in children { _ = try record(child, in: fd, path: path + "/" + child, depth: depth + 1, walk: &walk) }
                return nil
            }
            var builder: OpaquePointer?
            try check(git_treebuilder_new(&builder, repo, nil), "History can't be written")
            defer { git_treebuilder_free(builder) }
            var any = false
            for child in children {
                guard var made = try record(child, in: fd, path: path + "/" + child, depth: depth + 1, walk: &walk) else { continue }
                try check(git_treebuilder_insert(nil, builder, child, &made.id, made.mode), "History can't be written")
                any = true
            }
            guard any else { return nil }
            var id = git_oid()
            try check(git_treebuilder_write(&id, builder), "History can't be written")
            return (id, GIT_FILEMODE_TREE)
        }
    }

    private func count(_ path: String, in walk: inout Walk) throws(Problem) {
        walk.entries += 1
        guard walk.entries <= fileLimit else { throw Problem("History keeps at most \(fileLimit) files and folders") }
    }

    private static let rootsKey = "Coral-Roots"

    /// The message as git stores it: the words, a blank line, then Coral's own block, which is always the last
    /// paragraph: the trailers in the order of their names and, last, the places this store keeps. Every line of
    /// the block is one line, so nothing in `message` can end up in it or after it.
    private static func text(_ message: String, _ trailers: [String: String], roots: [String]) throws(Problem) -> String {
        let body = message.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw Problem("a change needs a message") }
        var lines: [String] = []
        for key in trailers.keys.sorted() {
            guard isKey(key), !key.lowercased().hasPrefix("coral-") else {
                throw Problem("a trailer's name takes letters, digits and dashes, and can't start with Coral-: \(key)")
            }
            let value = (trailers[key] ?? "").replacingOccurrences(of: "\0", with: "").components(separatedBy: .newlines).joined(separator: " ")
            lines.append("\(key): \(value)")
        }
        lines.append("\(rootsKey): \(roots.joined(separator: "/"))")
        return body + "\n\n" + lines.joined(separator: "\n") + "\n"
    }

    private static func isKey(_ key: String) -> Bool {
        let letter = { (c: Unicode.Scalar) in ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
        guard let first = key.unicodeScalars.first, letter(first) else { return false }
        return key.unicodeScalars.allSatisfy { letter($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// Coral's block of a message: its last paragraph, and only when that ends with the line of kept places. Nil for
    /// a commit some other git made, which then has no trailers History trusts.
    private static func block(of message: String) -> (trailers: [String: String], roots: Set<String>)? {
        var text = message[...]
        while text.hasSuffix("\n") { text = text.dropLast() }
        guard let gap = text.range(of: "\n\n", options: .backwards) else { return nil }
        let lines = text[gap.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
        guard let last = lines.last, last.hasPrefix(rootsKey + ": ") else { return nil }
        var trailers: [String: String] = [:]
        for line in lines.dropLast() {
            guard let colon = line.range(of: ": "), isKey(String(line[..<colon.lowerBound])) else { return nil }
            trailers[String(line[..<colon.lowerBound])] = String(line[colon.upperBound...])
        }
        return (trailers, Set(last.dropFirst(rootsKey.count + 2).split(separator: "/").map(String.init)))
    }

    // MARK: Reading

    /// The newest commits first, at most `limit` of them: each one's first parent from the branch on. Only those
    /// commits are read, not the history behind them. `after`: start at that commit's first parent instead of the
    /// branch (V1.2's "Show older"); nothing when it has none. `from`: start at that commit itself.
    func log(limit: Int = 100, after: String? = nil, from: String? = nil) throws(Problem) -> [Entry] {
        var entries: [Entry] = []
        var next: git_oid?
        if let from {
            guard let id = Self.oid(from) else { throw Problem("that is not a version's id") }
            next = id
        } else if let after {
            guard let id = Self.oid(after) else { throw Problem("that is not a version's id") }
            let commit = try commitObject(id)
            next = git_commit_parentcount(commit) > 0 ? git_commit_parent_id(commit, 0)?.pointee : nil
            git_commit_free(commit)
        } else {
            next = try tip()
        }
        while entries.count < limit, let id = next {
            let commit = try commitObject(id)
            defer { git_commit_free(commit) }
            let message = git_commit_message(commit).map { String(cString: $0) } ?? ""
            next = git_commit_parentcount(commit) > 0 ? git_commit_parent_id(commit, 0)?.pointee : nil
            entries.append(Entry(id: Self.hex(id), time: Date(timeIntervalSince1970: TimeInterval(git_commit_time(commit))),
                                 subject: git_commit_summary(commit).map { String(cString: $0) } ?? "",
                                 trailers: Self.block(of: message)?.trailers ?? [:], parent: next.map(Self.hex)))
        }
        return entries
    }

    /// Whether History holds this commit (V1.2: a mod's kept version is only followed while it does).
    func knows(_ commit: String) -> Bool {
        guard let id = Self.oid(commit), let object = try? commitObject(id) else { return false }
        git_commit_free(object)
        return true
    }

    /// The plain files one commit holds under `prefix` (a folder's path, as `mods/clock`), by their paths inside it
    /// (V1.2: an old version of a mod, drawn). Only that subtree is walked: a link or anything else that is no plain
    /// file is left out, never followed, and so is a file over `sizeLimit`. More entries than the store's file limit
    /// or files of more than `totalLimit` bytes together is a problem. Empty when the commit has no such folder.
    func files(under prefix: String, at commit: String, sizeLimit: Int = GitStore.sizeLimit,
               totalLimit: Int = GitStore.totalLimit, count: Int = GitStore.fileLimit) throws(Problem) -> [String: Data] {
        guard let id = Self.oid(commit) else { throw Problem("that is not a version's id") }
        let object = try commitObject(id)
        let root = git_commit_tree_id(object)?.pointee
        git_commit_free(object)
        guard var next = root else { throw Problem("this version can't be read") }
        let names = prefix.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !names.isEmpty, names.allSatisfy(Self.isPlainName) else { throw Problem("\(prefix) is no folder History keeps") }
        var seen = 0
        // Down to the folder, through folders only.
        for name in names {
            let tree = try treeObject(next, entries: &seen, cap: fileLimit)
            defer { git_tree_free(tree) }
            guard let entry = git_tree_entry_byname(tree, name), let found = git_tree_entry_id(entry)?.pointee,
                  git_tree_entry_filemode_raw(entry).rawValue == Self.folderMode else { return [:] }
            next = found
        }
        var out: [String: Data] = [:]
        var bytes = 0
        func walk(_ treeID: git_oid, _ path: String, _ depth: Int) throws(Problem) {
            guard depth <= Self.depthLimit else { throw Problem("this version's folders go too deep") }
            let tree = try treeObject(treeID, entries: &seen, cap: fileLimit)
            defer { git_tree_free(tree) }
            for index in 0..<git_tree_entrycount(tree) {
                guard let entry = git_tree_entry_byindex(tree, index), let raw = git_tree_entry_name(entry),
                      let child = git_tree_entry_id(entry)?.pointee, let name = String(validatingCString: raw),
                      Self.isPlainName(name) else { continue }
                let mode = git_tree_entry_filemode_raw(entry).rawValue
                let inside = path.isEmpty ? name : path + "/" + name
                if mode == Self.folderMode {
                    try walk(child, inside, depth + 1)
                } else if Self.fileModes.contains(mode) {
                    guard let found = header(child), found.type == GIT_OBJECT_BLOB, found.size <= sizeLimit else { continue }
                    bytes += found.size
                    guard bytes <= totalLimit else { throw Problem("this version holds more than \(Self.size(totalLimit))") }
                    guard out.count < count else { throw Problem("this version holds more than \(count) files there") }
                    out[inside] = try blob(child, limit: sizeLimit, path: prefix + "/" + inside)
                }
                // A link or another repository: left out, never followed.
            }
        }
        try walk(next, "", names.count)
        return out
    }

    /// The id of the folder `path` in one commit's tree, nil when the commit has no folder there (V1.2): two commits
    /// whose ids for a folder are equal hold exactly the same files under it, every file and its bytes, read from
    /// the trees alone.
    func folderID(_ path: String, at commit: String) throws(Problem) -> String? {
        guard let id = Self.oid(commit) else { throw Problem("that is not a version's id") }
        let object = try commitObject(id)
        let root = git_commit_tree_id(object)?.pointee
        git_commit_free(object)
        guard let root else { throw Problem("this version can't be read") }
        let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !names.isEmpty, names.allSatisfy(Self.isPlainName) else { throw Problem("\(path) is no folder History keeps") }
        var seen = 0
        return try subtree(names, from: root, seen: &seen).map(Self.hex)
    }

    /// The tree at `names` under a root tree, through folders only; nil when it isn't there. Anything else in the
    /// way (a file, a link) is no folder: nil too.
    private func subtree(_ names: [String], from root: git_oid, seen: inout Int) throws(Problem) -> git_oid? {
        var next = root
        for name in names {
            let tree = try treeObject(next, entries: &seen, cap: fileLimit)
            defer { git_tree_free(tree) }
            guard let entry = git_tree_entry_byname(tree, name), let found = git_tree_entry_id(entry)?.pointee,
                  git_tree_entry_filemode_raw(entry).rawValue == Self.folderMode else { return nil }
            next = found
        }
        return next
    }

    /// A plain file's size in one commit, from its object's header alone: what the list says of a file too large
    /// to read (V1.2). Nil when it is no plain file there.
    func fileSize(_ path: String, at commit: String) -> Int? {
        guard let id = Self.oid(commit), let object = try? commitObject(id) else { return nil }
        let root = git_commit_tree_id(object)?.pointee
        git_commit_free(object)
        guard let root, let blob = entryID(path, in: root), let found = header(blob), found.type == GIT_OBJECT_BLOB else { return nil }
        return found.size
    }

    /// The paths one commit changed, against its first parent (every path, for the first commit), in the order of
    /// their names.
    func changes(of commit: String) throws(Problem) -> Changes {
        guard let id = Self.oid(commit) else { throw Problem("that is not a version's id") }
        let object = try commitObject(id)
        defer { git_commit_free(object) }
        var budget = 0
        var tree: OpaquePointer?, before: OpaquePointer?
        defer {
            git_tree_free(tree)
            git_tree_free(before)
        }
        if let now = git_commit_tree_id(object)?.pointee { tree = try treeObject(now, entries: &budget, cap: 2 * fileLimit) }
        if git_commit_parentcount(object) > 0, let parentID = git_commit_parent_id(object, 0)?.pointee {
            let parent = try commitObject(parentID)
            defer { git_commit_free(parent) }
            if let was = git_commit_tree_id(parent)?.pointee { before = try treeObject(was, entries: &budget, cap: 2 * fileLimit) }
        }
        // A place this commit didn't keep is not a place it emptied (a store that keeps fewer places made it).
        let kept = Self.block(of: git_commit_message(object).map { String(cString: $0) } ?? "")?.roots
        var changes = Changes()
        try compare(before, tree, prefix: "", depth: 0, only: kept, budget: &budget, into: &changes)
        return changes
    }

    /// The paths that differ between two trees (either may be missing). Trees are only compared here, by this code:
    /// libgit2's diff, which reads attributes and drivers, is never called.
    private func compare(_ old: OpaquePointer?, _ new: OpaquePointer?, prefix: String, depth: Int, only: Set<String>?,
                         budget: inout Int, into changes: inout Changes) throws(Problem) {
        guard depth <= Self.depthLimit else { throw Problem("this version's folders go too deep") }
        let before = entries(old), after = entries(new)
        for name in Set(before.keys).union(after.keys).sorted() {
            if let only, !only.contains(name) { continue }
            let path = prefix + name
            let was = before[name], now = after[name]
            if var a = was?.id, var b = now?.id, was?.mode == now?.mode, git_oid_equal(&a, &b) != 0 { continue }
            let wasTree = was?.mode == Self.folderMode, nowTree = now?.mode == Self.folderMode
            if wasTree || nowTree {
                var oldTree: OpaquePointer?, newTree: OpaquePointer?
                defer {
                    git_tree_free(oldTree)
                    git_tree_free(newTree)
                }
                if let was, wasTree { oldTree = try treeObject(was.id, entries: &budget, cap: 2 * fileLimit) }
                if let now, nowTree { newTree = try treeObject(now.id, entries: &budget, cap: 2 * fileLimit) }
                // A file that became a folder, or the other way round, is one path gone and others new.
                if was != nil, !wasTree { changes.deleted.append(path) }
                if now != nil, !nowTree { changes.added.append(path) }
                try compare(oldTree, newTree, prefix: path + "/", depth: depth + 1, only: nil, budget: &budget, into: &changes)
            } else if was == nil {
                changes.added.append(path)
            } else if now == nil {
                changes.deleted.append(path)
            } else {
                changes.modified.append(path)
            }
        }
    }

    private func entries(_ tree: OpaquePointer?) -> [String: (id: git_oid, mode: UInt32)] {
        guard let tree else { return [:] }
        var found: [String: (id: git_oid, mode: UInt32)] = [:]
        for index in 0..<git_tree_entrycount(tree) {
            guard let entry = git_tree_entry_byindex(tree, index), let name = git_tree_entry_name(entry),
                  let id = git_tree_entry_id(entry)?.pointee else { continue }
            found[String(cString: name)] = (id, git_tree_entry_filemode_raw(entry).rawValue)
        }
        return found
    }

    /// A file's bytes as one commit has them. Nil when the commit or the path isn't there, when the path is not a
    /// plain file in that commit (a folder, a link), or when it is larger than `sizeLimit`.
    func data(_ path: String, at commit: String, sizeLimit: Int = GitStore.sizeLimit) -> Data? {
        guard let id = Self.oid(commit), let object = try? commitObject(id) else { return nil }
        defer { git_commit_free(object) }
        guard let tree = git_commit_tree_id(object)?.pointee else { return nil }
        return data(path, from: tree, sizeLimit: sizeLimit)
    }

    /// A file's bytes as a draft's tree has them (`Draft.tree`), by the same rules.
    func data(_ path: String, inTree tree: String, sizeLimit: Int = GitStore.sizeLimit) -> Data? {
        guard let id = Self.oid(tree) else { return nil }
        return data(path, from: id, sizeLimit: sizeLimit)
    }

    private func data(_ path: String, from tree: git_oid, sizeLimit: Int) -> Data? {
        var next = tree
        var budget = 0
        let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for (index, name) in names.enumerated() {
            guard !name.isEmpty, let tree = try? treeObject(next, entries: &budget, cap: fileLimit) else { return nil }
            defer { git_tree_free(tree) }
            guard let entry = git_tree_entry_byname(tree, name), let id = git_tree_entry_id(entry)?.pointee else { return nil }
            let mode = git_tree_entry_filemode_raw(entry).rawValue
            if index == names.count - 1 {
                guard Self.fileModes.contains(mode) else { return nil }
                return try? blob(id, limit: sizeLimit, path: path)
            }
            guard mode == Self.folderMode else { return nil }
            next = id
        }
        return nil
    }

    // MARK: Objects, measured

    /// An object's kind and size, from its header alone: nothing else of it is read or unpacked. Every read of an
    /// object starts here, and here its file is looked at first without being opened: libgit2 would wait for ever on
    /// a pipe put in its place since the store was opened, and read through a link.
    private func header(_ id: git_oid) -> (type: git_object_t, size: Int)? {
        let name = Self.hex(id)
        var info = stat()
        guard lstat(gitDir.path + "/objects/" + name.prefix(2) + "/" + name.dropFirst(2), &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid() else { return nil }
        var id = id
        var size = 0
        var type = GIT_OBJECT_INVALID
        guard git_odb_read_header(&size, &type, odb, &id) == 0 else { return nil }
        return (type, size)
    }

    /// A commit, loaded only when its header says it is one of a sane size. The caller frees it.
    private func commitObject(_ id: git_oid) throws(Problem) -> OpaquePointer {
        guard let found = header(id), found.type == GIT_OBJECT_COMMIT else { throw Problem("History has no version \(Self.hex(id).prefix(8))") }
        guard found.size <= Self.commitLimit else { throw Problem("version \(Self.hex(id).prefix(8)) is too large to read") }
        var id = id
        var commit: OpaquePointer?
        guard git_commit_lookup(&commit, repo, &id) == 0, let commit else {
            throw Problem("version \(Self.hex(id).prefix(8)) can't be read (\(Self.lastError()))")
        }
        return commit
    }

    /// A tree, loaded only when its header says it can't hold more than `cap` entries, and counted: `entries` is
    /// the running count of one call's whole walk, and over `cap` is a problem. The caller frees it.
    private func treeObject(_ id: git_oid, entries: inout Int, cap: Int) throws(Problem) -> OpaquePointer {
        // An entry is at most a mode, a name of 255 bytes and an id.
        guard let found = header(id), found.type == GIT_OBJECT_TREE, found.size <= cap * 283 else {
            throw Problem("this version holds a folder that can't be read or is too large")
        }
        var id = id
        var tree: OpaquePointer?
        guard git_tree_lookup(&tree, repo, &id) == 0, let tree else { throw Problem("this version can't be read (\(Self.lastError()))") }
        entries += git_tree_entrycount(tree)
        guard entries <= cap else {
            git_tree_free(tree)
            throw Problem("this version holds more than \(cap) files and folders")
        }
        return tree
    }

    /// A blob's bytes, measured before it is loaded.
    private func blob(_ id: git_oid, limit: Int, path: String) throws(Problem) -> Data {
        guard let found = header(id), found.type == GIT_OBJECT_BLOB else { throw Problem("this version's \(path) can't be read") }
        guard found.size <= limit else { throw Problem("this version's \(path) is larger than \(Self.size(limit))") }
        var id = id
        var blob: OpaquePointer?
        try check(git_blob_lookup(&blob, repo, &id), "this version's \(path) can't be read")
        defer { git_blob_free(blob) }
        let count = Int(git_blob_rawsize(blob))
        guard count <= limit else { throw Problem("this version's \(path) is larger than \(Self.size(limit))") }
        guard count > 0, let bytes = git_blob_rawcontent(blob) else { return Data() }
        return Data(bytes: bytes, count: count)
    }

    // MARK: Restore

    /// Makes the owned paths of the work tree equal one commit's: writes its files (only those whose bytes differ, so
    /// a file that didn't change keeps its date), and takes away files there that the commit doesn't have. The
    /// branch stays where it is: commit afterwards to record the restore. Nothing outside the owned paths is
    /// touched, and of the store's places only those the commit itself kept are managed: a place added to history
    /// after that commit is left as it is.
    ///
    /// Refused whole, with nothing changed:
    /// - when the commit's tree holds anything but plain files and folders anywhere (a link, another repository), a
    ///   name git or the Mac would not take as written (`.git`, `..`, a kept place in other letters), more entries
    ///   than the store's file limit, an owned file over `sizeLimit`, or owned files of more than `totalLimit` bytes
    ///   together (a blob named twice counts twice);
    /// - when something in the work tree that history never held sits where one of the commit's folders goes, or a
    ///   folder that would not end up empty sits where one of its files goes. A link in the way is not such a thing:
    ///   it is taken away, never followed.
    ///
    /// Written with the checks reading has: folder by folder, never through a link, each file as a new file renamed
    /// into place, with the permissions of the plain file it replaces (0600 when there was none). What a commit
    /// would never have recorded stays as it is, and what stays in a managed place is returned: a link, a file with a
    /// second name, one too large, a name git won't store. Folders that were already empty and half-written files
    /// of an earlier restore stay too.
    @discardableResult
    func restore(_ commit: String, sizeLimit: Int = GitStore.sizeLimit, totalLimit: Int = GitStore.totalLimit) throws(Problem) -> [Skipped] {
        try restore(commit, only: nil, sizeLimit: sizeLimit, totalLimit: totalLimit)
    }

    /// The same, for the folders `prefixes` alone (V1.2: one mod put back as the person kept it, `mods/<id>` and
    /// `mods/<id>.previous`): every guarantee of `restore` holds (the whole commit is checked, conflicts are found
    /// before anything is removed, the size caps, no link followed), and nothing outside the prefixes is written or
    /// taken away. A prefix the commit has no folder for is emptied of what History would have kept there.
    @discardableResult
    func restore(_ commit: String, under prefixes: [String], sizeLimit: Int = GitStore.sizeLimit,
                 totalLimit: Int = GitStore.totalLimit) throws(Problem) -> [Skipped] {
        guard !prefixes.isEmpty else { return [] }
        return try restore(commit, only: prefixes, sizeLimit: sizeLimit, totalLimit: totalLimit)
    }

    private func restore(_ commit: String, only prefixes: [String]?, sizeLimit: Int, totalLimit: Int) throws(Problem) -> [Skipped] {
        freshDraft = nil
        guard let id = Self.oid(commit) else { throw Problem("that is not a version's id") }
        let object = try commitObject(id)
        defer { git_commit_free(object) }
        // A commit some other git made names no places: every place of the store is managed then.
        let kept = Self.block(of: git_commit_message(object).map { String(cString: $0) } ?? "")?.roots
        let managed = roots.filter { kept?.contains($0) ?? true }
        // Each prefix: a folder under a place the commit kept, every name one History stores, none left alone.
        let only = try prefixes?.map { prefix throws(Problem) -> [String] in
            let names = prefix.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard names.count > 1, managed.contains(names[0]), names.allSatisfy({ Self.storable($0, probe: probe) }),
                  !leftAlone(prefix) else { throw Problem("\(prefix) is no folder History puts back") }
            return names
        }
        var plan = Plan(limit: sizeLimit, total: totalLimit, managed: Set(managed))
        guard let rootID = git_commit_tree_id(object)?.pointee else { throw Problem("this version can't be read") }
        let tree = try treeObject(rootID, entries: &plan.seen, cap: fileLimit)
        defer { git_tree_free(tree) }
        if let only {
            // Only each prefix's own folder is walked, checked and counted: what else the commit holds can't refuse it.
            for names in only {
                guard let folder = try subtree(names, from: rootID, seen: &plan.seen) else { continue }
                let sub = try treeObject(folder, entries: &plan.seen, cap: fileLimit)
                defer { git_tree_free(sub) }
                try collect(sub, prefix: names.joined(separator: "/") + "/", owned: true, depth: names.count, plan: &plan)
            }
        } else {
            try collect(tree, prefix: "", owned: nil, depth: 0, plan: &plan)
        }
        for path in plan.wanted.keys {
            var folder = path[...]
            while let slash = folder.lastIndex(of: "/") {
                folder = folder[..<slash]
                plan.folders.insert(String(folder))
            }
        }

        let root = try openWorkTree()
        defer { close(root) }
        // What is pruned: every managed place, or each prefix inside the folder above it (none there, nothing to prune).
        func pruneAll(_ plan: inout Plan) throws(Problem) {
            guard let only else {
                for name in managed { try prune(name, in: root, path: name, depth: 0, clearing: false, plan: &plan) }
                return
            }
            for names in only {
                guard let above = Self.enter(Array(names.dropLast()), from: root, making: false) else { continue }
                defer { close(above) }
                try prune(names[names.count - 1], in: above, path: names.joined(separator: "/"), depth: names.count - 1,
                          clearing: false, plan: &plan)
            }
        }
        // First as a rehearsal that changes nothing: what would stop the restore half way stops it here.
        var rehearsal = plan
        rehearsal.changes = false
        try pruneAll(&rehearsal)
        if let conflict = rehearsal.conflicts.first {
            throw Problem("\(conflict) is in the way and History never held it: nothing was put back", inTheWay: conflict)
        }
        try pruneAll(&plan)

        for path in plan.wanted.keys.sorted() {
            guard let id = plan.wanted[path] else { continue }
            let data = try blob(id, limit: sizeLimit, path: path)
            var names = path.split(separator: "/").map(String.init)
            let name = names.removeLast()
            guard let folder = Self.enter(names, from: root) else { throw Problem("\(path) can't be put back: its folder can't be made") }
            defer { close(folder) }
            var mode: mode_t = 0o600
            switch Self.look(name, in: folder, limit: sizeLimit) {
            case .file(let fd, let size):
                var info = stat()
                if fstat(fd, &info) == 0 { mode = info.st_mode & 0o777 }
                let same = size == data.count && Self.read(fd, limit: sizeLimit) == .data(data)
                close(fd)
                if same { continue }
            case .folder(let fd):
                close(fd)
                guard unlinkat(folder, name, AT_REMOVEDIR) == 0 else { throw Problem("\(path) can't be put back: a folder is in its place") }
            case .missing, .skipped:
                break
            }
            guard Self.replace(name, in: folder, with: data, mode: mode) else { throw Problem("\(path) can't be put back") }
        }
        return plan.left
    }

    private struct Plan {
        let limit: Int
        let total: Int
        /// The store's places that the commit kept too.
        let managed: Set<String>
        /// False for the rehearsal.
        var changes = true
        /// The commit's owned files, by path.
        var wanted: [String: git_oid] = [:]
        /// Every folder one of them is in.
        var folders: Set<String> = []
        var seen = 0
        var bytes = 0
        var left: [Skipped] = []
        var conflicts: [String] = []
    }

    /// Walks a commit's whole tree, refusing anything but plain files and folders, and notes the owned files.
    /// `owned` is nil at the top, where the roots decide.
    private func collect(_ tree: OpaquePointer, prefix: String, owned: Bool?, depth: Int, plan: inout Plan) throws(Problem) {
        guard depth <= Self.depthLimit else { throw Problem("this version's folders go too deep") }
        var names: Set<String> = []
        for index in 0..<git_tree_entrycount(tree) {
            guard let entry = git_tree_entry_byindex(tree, index), let raw = git_tree_entry_name(entry),
                  let id = git_tree_entry_id(entry)?.pointee else { throw Problem("this version can't be read") }
            guard let name = String(validatingCString: raw), Self.storable(name, probe: probe) else {
                throw Problem("this version holds a name History won't write, in \(prefix.isEmpty ? "its top folder" : prefix)")
            }
            let path = prefix + name
            // Two names in one folder that a Mac's disk reads as one would be written over each other.
            guard names.insert(Self.fold(name)).inserted else { throw Problem("this version holds two files a Mac can't tell apart: \(path)") }
            let mine: Bool
            if let owned {
                mine = owned && !paths.except(Self.fold(path))
            } else if roots.contains(name) {
                mine = plan.managed.contains(name)
            } else {
                // `PARTS` is not the place `parts`, and on a Mac's disk it would be written into it all the same.
                guard !roots.contains(where: { Self.fold($0) == Self.fold(name) }) else {
                    throw Problem("this version spells a place History keeps another way: \(name)")
                }
                mine = false
            }
            let mode = git_tree_entry_filemode_raw(entry).rawValue
            if mode == Self.folderMode {
                let child = try treeObject(id, entries: &plan.seen, cap: fileLimit)
                defer { git_tree_free(child) }
                try collect(child, prefix: path + "/", owned: mine, depth: depth + 1, plan: &plan)
            } else if Self.fileModes.contains(mode) {
                guard mine else { continue }
                guard let found = header(id), found.type == GIT_OBJECT_BLOB else { throw Problem("this version's \(path) can't be read") }
                guard found.size <= plan.limit else { throw Problem("this version's \(path) is larger than \(Self.size(plan.limit))") }
                plan.bytes += found.size
                guard plan.bytes <= plan.total else { throw Problem("this version holds more than \(Self.size(plan.total))") }
                plan.wanted[path] = id
            } else {
                throw Problem("this version holds \(path), a link or another repository: History only puts back plain files")
            }
        }
    }

    /// Takes away, under one owned name, the files a commit would have recorded that the plan has no place for, and
    /// the folders that leaves empty. Everything else stays and is noted. True when the name is gone afterwards (in
    /// the rehearsal: would be).
    ///
    /// `clearing` is set inside a folder that sits where the commit has a file: there everything has to go, and what
    /// can't is a conflict, as is anything history never held that sits where the commit has a folder.
    @discardableResult
    private func prune(_ name: String, in folder: Int32, path: String, depth: Int, clearing: Bool, plan: inout Plan) throws(Problem) -> Bool {
        // Not the person's to lose and not history's to take: a half-written file of an earlier restore, a path the
        // store leaves alone, a name git would not have stored (a commit would have skipped it too).
        if Self.isTemp(name) || paths.except(Self.fold(path)) {
            if clearing { plan.conflicts.append(path) }
            return false
        }
        guard Self.storable(name, probe: probe) else {
            if clearing { plan.conflicts.append(path) }
            plan.left.append(Skipped(path: path, reason: .name))
            return false
        }
        switch Self.look(name, in: folder, limit: plan.limit) {
        case .missing:
            return true
        case .skipped(let reason):
            // Where the commit has a file, the rename replaces whatever this is. Where it has a folder, a link is
            // taken away when the folder is made, and anything else can't be.
            if plan.wanted[path] != nil { return false }
            if plan.folders.contains(path) {
                if reason != .link { plan.conflicts.append(path) }
                return false
            }
            if clearing { plan.conflicts.append(path) }
            plan.left.append(Skipped(path: path, reason: reason))
            return false
        case .file(let fd, _):
            close(fd)
            if plan.wanted[path] != nil { return false }
            return !plan.changes || unlinkat(folder, name, 0) == 0
        case .folder(let fd):
            defer { close(fd) }
            let inTheWay = plan.wanted[path] != nil
            guard depth < Self.depthLimit else {
                if clearing || inTheWay { plan.conflicts.append(path) }
                plan.left.append(Skipped(path: path, reason: .tooDeep))
                return false
            }
            var took = false, empty = true
            for child in try Self.names(in: fd, limit: fileLimit, of: path) {
                if try prune(child, in: fd, path: path + "/" + child, depth: depth + 1, clearing: clearing || inTheWay, plan: &plan) {
                    took = true
                } else {
                    empty = false
                }
            }
            if plan.folders.contains(path) { return false }
            guard empty else {
                if inTheWay, !clearing { plan.conflicts.append(path) }
                return false
            }
            // A folder that was empty before is not history's to take, unless it sits where a file goes.
            guard took || inTheWay || clearing else { return false }
            return !plan.changes || unlinkat(folder, name, AT_REMOVEDIR) == 0
        }
    }

    // MARK: One commit at a time (V1.1)

    /// What a path-level undo or redo wrote: each path, with its bytes now, nil where the file was taken away.
    typealias Written = [String: Data?]

    /// Takes back one commit path by path, or puts it back again (`undoing` false): for each path it changed, the
    /// file must still be as the commit left it (as it was before it, for a redo); then it is written as it was before
    /// (after), or taken away where there was none. Changes to other files since stay. Refused whole, with nothing
    /// written, when one of them changed again: the problem names it (`changedAgain`). A commit with nothing before it
    /// can't be taken back. Nothing outside the kept places, and nothing History leaves alone, is touched.
    func putBack(_ commit: String, undoing: Bool, sizeLimit: Int = GitStore.sizeLimit) throws(Problem) -> Written {
        freshDraft = nil
        guard let id = Self.oid(commit) else { throw Problem("that is not a version's id") }
        let object = try commitObject(id)
        let parent: git_oid? = git_commit_parentcount(object) > 0 ? git_commit_parent_id(object, 0)?.pointee : nil
        let tree = git_commit_tree_id(object)?.pointee
        git_commit_free(object)
        guard let parent, let tree else { throw Problem("nothing came before it") }
        let parentObject = try commitObject(parent)
        let parentTree = git_commit_tree_id(parentObject)?.pointee
        git_commit_free(parentObject)
        guard let parentTree else { throw Problem("this version can't be read") }
        let changes = try changes(of: commit)
        let paths = Set(changes.added + changes.modified + changes.deleted).sorted()
        let (from, to) = undoing ? (tree, parentTree) : (parentTree, tree)

        let root = try openWorkTree()
        defer { close(root) }
        var plan: [(path: String, data: Data?)] = []
        for path in paths {
            let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard roots.contains(names[0]), !leftAlone(path),
                  names.allSatisfy({ Self.storable($0, probe: probe) }) else {
                throw Problem("this version holds a path History won't write: \(path)")
            }
            let expected = entryID(path, in: from)
            guard try current(names, in: root, limit: sizeLimit) == expected.map(Self.hex) else {
                throw Problem("\(path) changed again since", changedAgain: path)
            }
            var wanted: Data?
            if let blobID = entryID(path, in: to) { wanted = try blob(blobID, limit: sizeLimit, path: path) }
            plan.append((path, wanted))
        }
        var written: Written = [:]
        for (path, data) in plan {
            var names = path.split(separator: "/").map(String.init)
            let name = names.removeLast()
            if let data {
                guard let folder = Self.enter(names, from: root) else { throw Problem("\(path) can't be put back: its folder can't be made") }
                defer { close(folder) }
                var mode: mode_t = 0o600
                if case .file(let fd, _) = Self.look(name, in: folder, limit: .max) {
                    var info = stat()
                    if fstat(fd, &info) == 0 { mode = info.st_mode & 0o777 }
                    close(fd)
                }
                guard Self.replace(name, in: folder, with: data, mode: mode) else { throw Problem("\(path) can't be put back") }
            } else if let folder = Self.enter(names, from: root, making: false) {
                defer { close(folder) }
                guard unlinkat(folder, name, 0) == 0 || errno == ENOENT else { throw Problem("\(path) can't be taken away") }
                // The folders it leaves empty go too, up to the kept place itself.
                for depth in stride(from: names.count, to: 1, by: -1) {
                    guard let above = Self.enter(Array(names.prefix(depth - 1)), from: root, making: false) else { break }
                    let gone = unlinkat(above, names[depth - 1], AT_REMOVEDIR) == 0
                    close(above)
                    if !gone { break }
                }
            }
            written[path] = .some(data)
        }
        return written
    }

    private func leftAlone(_ path: String) -> Bool { paths.except(Self.fold(path)) }

    /// The blob id of one plain file in a tree; nil when it isn't one there.
    private func entryID(_ path: String, in tree: git_oid) -> git_oid? {
        var next = tree
        var budget = 0
        let names = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for (index, name) in names.enumerated() {
            guard !name.isEmpty, let tree = try? treeObject(next, entries: &budget, cap: fileLimit) else { return nil }
            defer { git_tree_free(tree) }
            guard let entry = git_tree_entry_byname(tree, name), let id = git_tree_entry_id(entry)?.pointee else { return nil }
            let mode = git_tree_entry_filemode_raw(entry).rawValue
            if index == names.count - 1 { return Self.fileModes.contains(mode) ? id : nil }
            guard mode == Self.folderMode else { return nil }
            next = id
        }
        return nil
    }

    /// The blob ids of plain files in a draft's tree, by path; a path that is no file there is left out.
    func blobIDs(_ paths: [String], inTree tree: String) -> [String: String] {
        guard let id = Self.oid(tree) else { return [:] }
        var found: [String: String] = [:]
        for path in paths { if let blob = entryID(path, in: id) { found[path] = Self.hex(blob) } }
        return found
    }

    /// The git blob id of a file in the work tree as it is now, read by the same rules as a commit; nil when there
    /// is none. Anything else in its place (a folder, a link, a file too large) is never the commit's file.
    private func current(_ names: [String], in root: Int32, limit: Int) throws(Problem) -> String? {
        guard let folder = Self.enter(Array(names.dropLast()), from: root, making: false) else { return nil }
        defer { close(folder) }
        switch Self.look(names[names.count - 1], in: folder, limit: limit) {
        case .missing:
            return nil
        case .file(let fd, _):
            defer { close(fd) }
            guard case .data(let data) = Self.read(fd, limit: limit) else { return "unreadable" }
            return Self.blobID(data)
        case .folder(let fd):
            close(fd)
            return "folder"
        case .skipped:
            return "skipped"
        }
    }

    /// The id git gives a file of these bytes: the SHA-1 of `blob <size>`, a zero byte and the bytes. Writes nothing.
    nonisolated static func blobID(_ data: Data) -> String {
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(data.count)\0".utf8))
        hash.update(data: data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The bytes History's folder holds in objects: what its cap is measured by.
    func size() -> Int {
        guard let folder = try? Self.openGitDir(gitDir.path, making: false) else { return 0 }
        defer { close(folder) }
        guard let objects = Self.enter(["objects"], from: folder, making: false) else { return 0 }
        defer { close(objects) }
        var total = 0
        for name in (try? Self.names(in: objects, limit: .max, of: "objects")) ?? [] {
            var info = stat()
            guard fstatat(objects, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  let sub = Self.enter([name], from: objects, making: false) else { continue }
            for file in (try? Self.names(in: sub, limit: .max, of: name)) ?? [] where fstatat(sub, file, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                total += Int(info.st_size)
            }
            close(sub)
        }
        return total
    }

    /// History starts over: every version goes, and the work tree as it is now is the first commit. Nothing in the
    /// work tree changes. The branch goes first, so a start over cut short is a History with no version, which the
    /// next commit begins again.
    @discardableResult
    func startOver(message: String, trailers: [String: String] = [:]) throws(Problem) -> String? {
        let text = try Self.text(message, trailers, roots: roots)
        freshDraft = nil
        try checkGitDir()
        let folder = try Self.openGitDir(gitDir.path, making: false)
        defer { close(folder) }
        if let heads = Self.enter(["refs", "heads"], from: folder, making: false) {
            let gone = unlinkat(heads, "main", 0) == 0 || errno == ENOENT
            close(heads)
            guard gone else { throw Problem("History can't start over") }
        }
        if let objects = Self.enter(["objects"], from: folder, making: false) {
            defer { close(objects) }
            for name in try Self.names(in: objects, limit: .max, of: "objects") where name.utf8.count == 2 {
                guard let sub = Self.enter([name], from: objects, making: false) else { continue }
                for file in (try? Self.names(in: sub, limit: .max, of: name)) ?? [] { unlinkat(sub, file, 0) }
                close(sub)
                unlinkat(objects, name, AT_REMOVEDIR)
            }
        }
        let (draft, _) = try draft()
        guard let draft else { return nil }
        return try commit(draft, text: text)
    }

    // MARK: The branch

    /// The commit `refs/heads/main` names, read by this file: nil before the first commit.
    private func tip() throws(Problem) -> git_oid? {
        let heads = try openHeads()
        defer { close(heads) }
        switch Self.look("main", in: heads, limit: 64) {
        case .missing:
            return nil
        case .file(let fd, _):
            defer { close(fd) }
            guard case .data(let data) = Self.read(fd, limit: 64),
                  let id = Self.oid(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)) else {
                throw Problem("History's branch can't be read")
            }
            return id
        case .folder(let fd):
            close(fd)
            throw Problem("History's branch can't be read")
        case .skipped:
            throw Problem("History's branch can't be read")
        }
    }

    /// Moves the branch: a new file renamed into place, as every write here is. No reflog, no lock file.
    private func setTip(_ id: git_oid) throws(Problem) {
        let heads = try openHeads()
        defer { close(heads) }
        guard Self.replace("main", in: heads, with: Data((Self.hex(id) + "\n").utf8)) else { throw Problem("History can't be written") }
    }

    private func openHeads() throws(Problem) -> Int32 {
        let folder = try Self.openGitDir(gitDir.path, making: false)
        defer { close(folder) }
        guard let heads = Self.enter(["refs", "heads"], from: folder, making: false) else { throw Problem("History's folder is not as Coral left it") }
        return heads
    }

    /// Before a commit writes: the git dir walked again, whole, as it was before it was opened. libgit2 writes
    /// objects by path, and touches the file of one that is already there.
    private func checkGitDir() throws(Problem) {
        let folder = try Self.openGitDir(gitDir.path, making: false)
        defer { close(folder) }
        try Self.inspect(folder, path: "")
    }

    // MARK: For tests

    /// What libgit2 reads for a config name in this repository. Nothing in the app asks: tests use it to show that
    /// no file is read, in the repository or outside it.
    func configValue(_ name: String) -> String? {
        var config: OpaquePointer?
        guard git_repository_config_snapshot(&config, repo) == 0 else { return nil }
        defer { git_config_free(config) }
        var value: UnsafePointer<CChar>?
        guard git_config_get_string(&value, config, name) == 0, let value else { return nil }
        return String(cString: value)
    }

    /// Where libgit2 looks for config files outside a repository, one entry per level (ProgramData, system, XDG,
    /// global). All empty once a store has been opened the way the app opens one.
    static var configSearchPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        guard started else { return [] }
        return configLevels.map { level in
            var buffer = git_buf()
            defer { git_buf_dispose(&buffer) }
            guard coral_git_get_search_path(level.rawValue, &buffer) == 0, let text = buffer.ptr else { return "?" }
            return String(cString: text)
        }
    }

    // MARK: libgit2

    private static let lock = NSLock()
    private static let started = git_libgit2_init() > 0
    private static let configLevels = [GIT_CONFIG_LEVEL_PROGRAMDATA, GIT_CONFIG_LEVEL_SYSTEM, GIT_CONFIG_LEVEL_XDG, GIT_CONFIG_LEVEL_GLOBAL]
    private static let folderMode: UInt32 = 0o040000
    /// A plain file, an executable one, and the group-writable mode old gits wrote.
    private static let fileModes: Set<UInt32> = [0o100644, 0o100755, 0o100664]
    private static let commitLimit = 1024 * 1024

    private func check(_ code: Int32, _ what: String) throws(Problem) {
        guard code < 0 else { return }
        throw Problem("\(what) (\(Self.lastError()))")
    }

    private static func size(_ bytes: Int) -> String {
        bytes >= 1024 * 1024 ? "\(bytes / (1024 * 1024)) MB" : bytes >= 1024 ? "\(bytes / 1024) KB" : "\(bytes) bytes"
    }

    private static func lastError() -> String {
        guard let error = git_error_last(), let message = error.pointee.message else { return "no reason given" }
        return String(cString: message)
    }

    /// The repository in exactly this folder: no search upwards, no `.git` added, and bare whatever a config says.
    /// Then its config is replaced by an empty one held in memory, and its object store by one that only knows
    /// loose objects in this folder.
    private static func open(_ path: String) throws(Problem) -> Handles {
        var repo: OpaquePointer?
        let flags = GIT_REPOSITORY_OPEN_NO_SEARCH.rawValue | GIT_REPOSITORY_OPEN_NO_DOTGIT.rawValue | GIT_REPOSITORY_OPEN_BARE.rawValue
        guard git_repository_open_ext(&repo, path, flags, nil) == 0, let repo else { throw Problem("History can't be opened (\(lastError()))") }
        var config: OpaquePointer?, odb: OpaquePointer?, probe: OpaquePointer?
        var backend: OpaquePointer?
        let ready = git_config_new(&config) == 0 && git_repository_set_config(repo, config) == 0
            && git_odb_new(&odb) == 0 && git_odb_backend_loose(&backend, path + "/objects", -1, 0, 0, 0) == 0
            && git_odb_add_backend(odb, backend, 1) == 0 && git_repository_set_odb(repo, odb) == 0
            && git_treebuilder_new(&probe, repo, nil) == 0
        git_config_free(config)
        guard ready, let odb, let probe else {
            let reason = lastError()
            git_treebuilder_free(probe)
            git_odb_free(odb)
            git_repository_free(repo)
            throw Problem("History can't be opened (\(reason))")
        }
        // The name a reflog line would carry, were one ever written: never the person's.
        git_repository_set_ident(repo, author.name, author.email)
        return Handles(repo: repo, odb: odb, probe: probe)
    }

    private static func oid(_ text: String) -> git_oid? {
        let hex = { (c: UInt8) in (48...57).contains(c) || (97...102).contains(c) }
        guard text.utf8.count == 40, text.utf8.allSatisfy(hex) else { return nil }
        var id = git_oid()
        return git_oid_fromstr(&id, text) == 0 ? id : nil
    }

    private static func hex(_ id: git_oid) -> String {
        var id = id
        return String(cString: git_oid_tostr_s(&id))
    }

    // MARK: The git dir

    private static let headText = "ref: refs/heads/main\n"
    private static let configText = "[core]\n\trepositoryformatversion = 0\n\tbare = true\n"

    /// Neither folder inside the other, by their real paths: history is not one of the files it keeps, and the work
    /// tree is not something a git dir walk should meet.
    private static func checkApart(gitDir: String, workTree: String) throws(Problem) {
        func real(_ path: String) -> String? {
            guard let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return fold(String(cString: resolved))
        }
        guard let work = real(workTree) else { throw Problem("the folder History keeps can't be opened") }
        let url = URL(fileURLWithPath: gitDir)
        // Not made yet: its parent's real path and its own name.
        guard let git = real(gitDir) ?? real(url.deletingLastPathComponent().path).map({ $0 + "/" + fold(url.lastPathComponent) }) else {
            throw Problem("History's folder can't be made")
        }
        guard git != work, !git.hasPrefix(work + "/"), !work.hasPrefix(git + "/") else {
            throw Problem("History's folder and the folder it keeps can't be inside each other")
        }
    }

    /// The git dir itself, opened without following a link: a real folder of this user's. Made (0700) when asked.
    private static func openGitDir(_ path: String, making: Bool) throws(Problem) -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = Darwin.open(path, flags)
        if fd < 0, errno == ENOENT, making {
            guard mkdir(path, 0o700) == 0 else { throw Problem("History's folder can't be made") }
            fd = Darwin.open(path, flags)
        }
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            if fd >= 0 { close(fd) }
            throw Problem("History's folder is not a real folder of yours")
        }
        return fd
    }

    /// Walks the git dir by open folders. Nothing is opened but folders, and those without following a link, so a
    /// pipe planted there is never waited on. Refuses:
    /// - anything that is not a plain file with one name or a real folder, of this user's (libgit2 would write
    ///   through a link to a file, a folder or an object);
    /// - what only another git leaves, and libgit2 would follow or map into memory: `commondir`, `gitdir`,
    ///   `packed-refs`, `shallow`, `info/grafts`, a `logs` folder, and anything at all in `objects/pack` or
    ///   `objects/info` (packs and their indexes, a multi-pack index, a commit graph, alternates).
    private static func inspect(_ folder: Int32, path: String, depth: Int = 0) throws(Problem) {
        guard depth <= 8 else { throw Problem("History's folder is not as Coral left it (\(path))") }
        for name in try names(in: folder, limit: .max, of: "History's folder") {
            let here = path.isEmpty ? name : path + "/" + name
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Problem("History's folder can't be read (\(here))") }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || (kind == S_IFREG && info.st_nlink == 1), info.st_uid == geteuid() else {
                throw Problem("History's folder holds something that is not a plain file or folder of yours (\(here))")
            }
            let foreign = ["commondir", "gitdir", "packed-refs", "shallow", "logs", "info/grafts"].contains(here)
                || ((path == "objects/pack" || path == "objects/info") && name != ".DS_Store")
            guard !foreign else { throw Problem("History's folder was changed by another git (\(here)): Coral only opens what it wrote") }
            guard kind == S_IFDIR else { continue }
            let fd = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Problem("History's folder can't be read (\(here))") }
            defer { close(fd) }
            try inspect(fd, path: here, depth: depth + 1)
        }
    }

    /// What libgit2 needs to call a folder a repository, made by this file rather than by libgit2's own init (which
    /// reads a template and writes a config through whatever is there): the two folders, and `HEAD` and `config`
    /// as Coral writes them, put back when they say anything else. So the config libgit2 reads while opening is
    /// never one somebody edited.
    private static func putInOrder(_ folder: Int32) throws(Problem) {
        for name in ["objects", "refs", "refs/heads"] {
            guard mkdirat(folder, name, 0o755) == 0 || errno == EEXIST else { throw Problem("History can't be started") }
        }
        for (name, text) in [("HEAD", headText), ("config", configText)] {
            let wanted = Data(text.utf8)
            var same = false
            switch look(name, in: folder, limit: 4096) {
            case .file(let fd, _):
                same = read(fd, limit: 4096) == .data(wanted)
                close(fd)
            case .folder(let fd):
                close(fd)
                throw Problem("History's folder is not as Coral left it (\(name))")
            case .missing, .skipped:
                break
            }
            guard same || replace(name, in: folder, with: wanted) else { throw Problem("History can't be started") }
        }
    }

    // MARK: Names

    /// A name a file can safely have here: one path component, not `.`, `..` or `.git`.
    fileprivate static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".." && !name.contains("/") && !name.contains("\0") && !isGitName(name)
    }

    /// `.git` as a Mac's file systems may read it: in any case, with the invisible marks HFS+ skips taken out.
    private static func isGitName(_ name: String) -> Bool {
        let ignored = { (c: Unicode.Scalar) in
            (0x200C...0x200F).contains(c.value) || (0x202A...0x202E).contains(c.value) || (0x206A...0x206F).contains(c.value) || c.value == 0xFEFF
        }
        var plain = String.UnicodeScalarView()
        plain.append(contentsOf: name.unicodeScalars.filter { !ignored($0) })
        return String(plain).lowercased() == ".git"
    }

    /// A name or path as a Mac's disk compares it: composed and lowercased. `ERROR.TXT` and `error.txt` are one file
    /// there, so they are one path to `Paths.except` and to the roots.
    fileprivate static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Whether history stores a name: this file's own rules, then libgit2's, asked of libgit2 itself (an entry put
    /// in a tree builder that is emptied again), so a commit and a restore can never disagree about them. A name
    /// that is not storable is skipped by a commit and so is never removed by a restore.
    fileprivate static func storable(_ name: String, probe: OpaquePointer) -> Bool {
        guard isPlainName(name), !isTemp(name) else { return false }
        // Any id will do: for an entry of this mode libgit2 checks the name and nothing else.
        var id = git_oid()
        id.id.0 = 1
        defer { git_treebuilder_clear(probe) }
        return git_treebuilder_insert(nil, probe, name, &id, GIT_FILEMODE_COMMIT) == 0
    }

    // MARK: Checked handles

    private enum Found {
        case missing
        /// Open; the caller closes it.
        case folder(Int32)
        /// A plain file of this user's with one name, no larger than the limit: open for reading, with its size.
        case file(Int32, Int)
        case skipped(Skipped.Reason)
    }

    private enum Bytes: Equatable {
        case data(Data)
        /// It grew past the limit after it was measured.
        case tooLarge
        case failed
    }

    private func openWorkTree() throws(Problem) -> Int32 {
        let fd = Darwin.open(workTree.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Problem("the folder History keeps can't be opened") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            close(fd)
            throw Problem("the folder History keeps is not a folder of yours")
        }
        return fd
    }

    /// What a name in an open folder is. Looked at first without opening it (a pipe or a device is never opened),
    /// then opened without following a link and asked again of the open file, which is the answer that counts.
    private static func look(_ name: String, in folder: Int32, limit: Int) -> Found {
        func reason(_ info: stat) -> Skipped.Reason? {
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK { return .link }
            if kind != S_IFDIR && kind != S_IFREG { return .notAFile }
            if info.st_uid != geteuid() { return .notYours }
            if kind == S_IFDIR { return nil }
            // A hard link is a second name for a file that lives somewhere else too: as refused as a link.
            if info.st_nlink != 1 { return .hardLink }
            return info.st_size > limit ? .tooLarge : nil
        }
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT ? .missing : .skipped(.unreadable) }
        if let reason = reason(info) { return .skipped(reason) }
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            switch errno {
            case ENOENT: return .missing
            case ELOOP: return .skipped(.link)
            default: return .skipped(.unreadable)
            }
        }
        guard fstat(fd, &info) == 0 else {
            close(fd)
            return .skipped(.unreadable)
        }
        if let reason = reason(info) {
            close(fd)
            return .skipped(reason)
        }
        return info.st_mode & S_IFMT == S_IFDIR ? .folder(fd) : .file(fd, Int(info.st_size))
    }

    /// Every name in an open folder. A folder that can't be listed to its end, or holds more than `limit` names, is
    /// a problem and never a shorter list: what a caller doesn't see it would record as gone, or leave half pruned.
    private static func names(in folder: Int32, limit: Int, of path: String) throws(Problem) -> [String] {
        let copy = dup(folder)
        guard copy >= 0, let dir = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            throw Problem("\(path) can't be listed")
        }
        defer { closedir(dir) }
        rewinddir(dir)
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                guard errno == 0 else { throw Problem("\(path) can't be listed") }
                return names
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name == "." || name == ".." { continue }
            guard names.count < limit else { throw Problem("\(path) holds more than \(limit) files") }
            names.append(name)
        }
    }

    /// An open file's bytes.
    private static func read(_ fd: Int32, limit: Int) -> Bytes {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                return .failed
            }
            if n == 0 { return .data(data) }
            data.append(contentsOf: buffer[..<n])
            guard data.count <= limit else { return .tooLarge }
        }
    }

    /// The folder at the end of `names`, each one opened inside the one before, never through a link. With `making`,
    /// a missing one is made (0700) and a link where one goes is taken away first: the link itself, never what it
    /// points at. Anything else in the way stops it. The caller closes the result.
    private static func enter(_ names: [String], from root: Int32, making: Bool = true) -> Int32? {
        var folder = dup(root)
        for name in names {
            guard folder >= 0 else { return nil }
            let next = subfolder(name, in: folder, making: making)
            close(folder)
            folder = next
        }
        return folder >= 0 ? folder : nil
    }

    private static func subfolder(_ name: String, in base: Int32, making: Bool) -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var info = stat()
        var fd = openat(base, name, flags)
        if fd < 0, making {
            if errno != ENOENT {
                guard fstatat(base, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFLNK,
                      unlinkat(base, name, 0) == 0 else { return -1 }
            }
            guard mkdirat(base, name, 0o700) == 0 || errno == EEXIST else { return -1 }
            fd = openat(base, name, flags)
        }
        guard fd >= 0 else { return -1 }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            close(fd)
            return -1
        }
        return fd
    }

    /// The name `replace` writes under before the rename.
    fileprivate static func isTemp(_ name: String) -> Bool {
        name.hasPrefix(".coral-") && name.hasSuffix(".tmp")
    }

    /// A new file renamed over `name`: whatever was there, a link among it, is replaced, never written through.
    /// 0600 unless the caller hands on the permissions of the plain file it replaces.
    private static func replace(_ name: String, in folder: Int32, with data: Data, mode: mode_t = 0o600) -> Bool {
        let temp = ".coral-\(UUID().uuidString).tmp"
        let fd = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let written = fchmod(fd, mode) == 0 && data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        let closed = close(fd) == 0
        if written, closed, renameat(folder, temp, folder, name) == 0 { return true }
        unlinkat(folder, temp, 0)
        return false
    }
}
