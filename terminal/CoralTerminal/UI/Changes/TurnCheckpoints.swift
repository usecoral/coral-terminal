import CryptoKit
import Darwin
import Foundation

/// docs/42 item 2: Undo turn. The tree `GitChanges.snapshot` saves when a prompt starts a turn is pinned to a hidden
/// ref, so `git gc` keeps it, and Undo turn puts the working tree back to it.
///
/// Pins are commits (author "Coral Terminal", no parent) under `refs/coral/checkpoints/<tab>/<ms>`: not a branch, not
/// the stash, and `git log --all` reads them as commits. The newest `kept` per tab stay; a closed tab's go.
///
/// A restore writes through Coral's own read folder (`GitChanges.ReadFolder`): the repository's config isn't read,
/// so no filter driver or hook it names runs, and the person's index is never touched. Only files the trees saw
/// change: ignored files (.env, node_modules) are in neither tree, so they stay as they are. A file the turn's start
/// had and the tree now lacks is put back only when it isn't on disk: still there, it was only too big or too many
/// to be read into the tree, and it stays. What a restore replaced is pinned first, so Redo puts it back.
enum TurnCheckpoints {
    static let prefix = "refs/coral/checkpoints/"
    /// Pins kept per tab.
    static let kept = 10

    /// What a restore did.
    struct Restore: Equatable, Sendable {
        /// Files written back, and files the turn added that went.
        var restored: [String]
        var removed: [String]
        /// Files left as they are: a link in the way, or a file the tree couldn't hold.
        var left: [String]
        /// The working tree's tree from just before, for Redo.
        var before: String
        var count: Int { restored.count + removed.count }
    }

    /// The tab's part of a ref name: 16 hex characters of its id, so any id makes a valid ref.
    static func tabKey(_ tab: String) -> String {
        SHA256.hash(data: Data(tab.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Pins `tree` for `tab` in `root`'s repository and lets the tab's oldest go past `kept`. The commit's id, or nil.
    @discardableResult
    static func pin(tree: String, root: String, tab: String, now: Date = Date()) async -> String? {
        guard GitChanges.isObjectID(tree) else { return nil }
        let who = ["GIT_AUTHOR_NAME": "Coral Terminal", "GIT_AUTHOR_EMAIL": "checkpoints@coral.invalid",
                   "GIT_COMMITTER_NAME": "Coral Terminal", "GIT_COMMITTER_EMAIL": "checkpoints@coral.invalid"]
        guard let made = await GitChanges.git(["commit-tree", "--no-gpg-sign", "-m", "Coral Terminal checkpoint", tree],
                                              in: root, environment: who),
              made.status == 0 else { return nil }
        let commit = made.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitChanges.isObjectID(commit) else { return nil }
        let ms = Int(now.timeIntervalSince1970 * 1000)
        let folder = prefix + tabKey(tab) + "/"
        guard await GitChanges.git(["update-ref", folder + String(ms), commit], in: root)?.status == 0 else { return nil }
        let refs = await list(root: root, tab: tab)
        for ref in refs.dropFirst(kept) { _ = await GitChanges.git(["update-ref", "-d", ref], in: root) }
        return commit
    }

    /// The tab's pins, newest first.
    static func list(root: String, tab: String) async -> [String] {
        guard let run = await GitChanges.git(["for-each-ref", "--format=%(refname)", prefix + tabKey(tab) + "/"], in: root),
              run.status == 0 else { return [] }
        let refs = run.out.split(separator: "\n").map(String.init).filter { $0.hasPrefix(prefix) }
        // Newest first by the number at the end (a plain sort of the names would put 9 after 10).
        return refs.sorted { stamp($0) > stamp($1) }
    }

    /// The milliseconds a pin's name ends in; 0 for anything else.
    private static func stamp(_ ref: String) -> Int {
        guard let last = ref.split(separator: "/").last else { return 0 }
        return Int(last) ?? 0
    }

    /// The tab closed: its pins go.
    static func unpinAll(root: String, tab: String) async {
        for ref in await list(root: root, tab: tab) { _ = await GitChanges.git(["update-ref", "-d", ref], in: root) }
    }

    /// Puts `folder`'s working tree back to `target` (a tree), file by file, as the class comment says. Nil when git
    /// can't read the repository or the tree. `tab`: whose pins the before goes to.
    ///
    /// `since`: when the turn started. A file the tree now has and the target lacks goes only when it was made after
    /// that (its birth time): an older one was only left out of the start's tree (past a cap), and stays.
    ///
    /// Only files under `folder` (the tab's own, in a bigger repository): another folder's files may be someone else's
    /// work. A file the target lacks never goes when git would ignore it under the rules put back (an agent can't
    /// un-ignore .env and have Coral delete it). A name that differs from one put back only in case or Unicode form is
    /// the same file on this Mac's disk: both stay.
    static func restore(folder: String, to target: String, tab: String, since: Date) async -> Restore? {
        guard GitChanges.isObjectID(target), let repo = await GitChanges.repo(folder),
              let now = await GitChanges.worktreeTree(repo) else { return nil }
        guard now != target else { return Restore(restored: [], removed: [], left: [], before: now) }
        await pin(tree: now, root: repo.root, tab: tab)
        guard let diff = await GitChanges.git(["diff-tree", "-r", "-z", "--no-renames", "--name-status", target, now],
                                              in: repo.root, cap: GitChanges.diffCap),
              diff.status == 0, !diff.outCut else { return nil }
        let within = subfolder(folder, of: repo.root)
        var put: [String] = [], added: [String] = [], gone: [String] = [], left: [String] = []
        for (status, path) in pairs(diff.out) {
            guard within.map({ path.hasPrefix($0 + "/") }) ?? true else { continue }
            switch status {
            case "A": added.append(path)
            case "D": gone.append(path)
            default: put.append(path)
            }
        }
        // A case-only (or Unicode-form-only) rename: one file on disk under either name. Both stay as they are.
        let folded = { (path: String) in path.precomposedStringWithCanonicalMapping.lowercased() }
        let renamed = Set(added.map(folded)).intersection(gone.map(folded))
        left += added.filter { renamed.contains(folded($0)) } + gone.filter { renamed.contains(folded($0)) }
        added.removeAll { renamed.contains(folded($0)) }
        for path in gone where !renamed.contains(folded(path)) {
            // Still on disk: it was only too big or too many for the tree, and stays.
            if absent(path, in: repo.root) { put.append(path) } else { left.append(path) }
        }
        var restored: [String] = []
        let index = FileManager.default.temporaryDirectory
            .appendingPathComponent("coral-terminal-undo-\(UUID().uuidString).index").path
        defer { try? FileManager.default.removeItem(atPath: index) }
        guard let read = await GitChanges.ReadFolder.make(repo, index: index) else { return nil }
        defer { try? FileManager.default.removeItem(atPath: read.path) }
        guard await read.run(["read-tree", target])?.status == 0 else { return nil }
        for chunk in chunks(put) {
            if await read.run(["checkout-index", "-f", "-q", "--"] + chunk)?.status == 0 {
                restored += chunk
            } else {
                left += chunk
            }
        }
        // With the ignore files put back, what git would ignore stays. A name git would print quoted (a line break,
        // a quote, a backslash or a control character in it) can't be matched in its answer: it stays too, and so
        // does every file of a check that failed.
        var ignored = Set(added.filter { path in
            path.unicodeScalars.contains { $0 == "\"" || $0 == "\\" || $0.properties.generalCategory == .control }
        })
        for chunk in chunks(added.filter { !ignored.contains($0) }) {
            guard let run = await read.run(["check-ignore", "--no-index", "--"] + chunk), run.status == 0 || run.status == 1
            else {
                ignored.formUnion(chunk)
                continue
            }
            ignored.formUnion(run.out.split(separator: "\n").map(String.init))
        }
        var removed: [String] = []
        for path in added {
            if !ignored.contains(path), remove(path, in: repo.root, bornSince: since) { removed.append(path) } else { left.append(path) }
        }
        return Restore(restored: restored, removed: removed, left: left, before: now)
    }

    /// `folder` relative to `root` ("web" in a monorepo), or nil when it is the root.
    static func subfolder(_ folder: String, of root: String) -> String? {
        let f = GitChanges.diskPath(folder), r = GitChanges.diskPath(root)
        guard f != r, f.hasPrefix(r + "/") else { return nil }
        return String(f.dropFirst(r.count + 1))
    }

    private static func chunks(_ paths: [String]) -> [[String]] {
        stride(from: 0, to: paths.count, by: 200).map { Array(paths[$0..<min($0 + 200, paths.count)]) }
    }

    /// `--name-status -z` output as (status, path) pairs.
    static func pairs(_ out: String) -> [(String, String)] {
        let parts = out.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var result: [(String, String)] = []
        var i = 0
        while i + 1 < parts.count {
            let status = parts[i], path = parts[i + 1]
            guard let letter = status.first, !path.isEmpty else { break }
            result.append((String(letter), path))
            i += 2
        }
        return result
    }

    /// Whether `path` is surely not under `root`: every folder on the way opened without following a link and the
    /// name missing. A link or anything unreadable on the way counts as there, so nothing is written through it.
    private static func absent(_ path: String, in root: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        var fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        for part in parts.dropLast() {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 { return errno == ENOENT }
            close(fd)
            fd = next
        }
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
    }

    /// Removes a file or link the turn added, its folders opened without following a link; then the folders it
    /// leaves empty, up to the root. False when it couldn't (a link in the way, a folder in its place).
    private static func remove(_ path: String, in root: String, bornSince since: Date) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last, !parts.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) else { return false }
        let parents = Array(parts.dropLast())
        guard let folder = WorktreeEnvFiles.openFolder(root, parents, make: false) else { return false }
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, (info.st_mode & S_IFMT) != S_IFDIR,
              Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9
                >= since.timeIntervalSince1970 - 1,
              unlinkat(folder, name, 0) == 0 else {
            close(folder)
            return false
        }
        close(folder)
        // Empty folders it leaves go too, deepest first, when the turn made them; one with anything in it stays
        // (rmdir refuses), and so does an empty one that was there before.
        for depth in stride(from: parents.count, to: 0, by: -1) {
            guard let up = WorktreeEnvFiles.openFolder(root, Array(parents.prefix(depth - 1)), make: false) else { break }
            var dir = stat()
            let made = fstatat(up, parents[depth - 1], &dir, AT_SYMLINK_NOFOLLOW) == 0
                && Double(dir.st_birthtimespec.tv_sec) >= since.timeIntervalSince1970 - 1
            let gone = made && unlinkat(up, parents[depth - 1], AT_REMOVEDIR) == 0
            close(up)
            if !gone { break }
        }
        return true
    }
}
