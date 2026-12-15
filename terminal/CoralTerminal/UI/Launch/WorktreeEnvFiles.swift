import Darwin
import Foundation

/// The `.env` files a new worktree gets from its repo (docs/42 item 1). Git leaves them out of a worktree, as they
/// are ignored or untracked, so an agent's first test or dev server there fails on a missing variable.
///
/// Found with git (`ls-files --others`, quiet as every Coral git read, ignored folders such as node_modules never
/// walked), kept only when the name starts with ".env" and the file is a plain file, small, and not behind a link.
/// Copied with APFS `clonefile(2)` (instant, no second copy on disk until one side changes), else `copyfile(3)`,
/// both keeping the file's mode (0600 stays 0600). Never overwrites, never writes outside the worktree.
enum WorktreeEnvFiles {
    /// The most files one worktree gets.
    static let maxFiles = 50
    /// Bigger files aren't settings files; they stay out.
    static let maxBytes = 256 * 1024
    /// Folders a `.env` file inside is never taken from: dependencies and caches carry their own.
    static let skippedFolders: Set<String> = [".git", "node_modules", ".venv", "venv", "vendor", "Pods", ".build",
                                              "build", "dist", ".next", "target", "DerivedData"]

    /// Whether a path git listed is one to copy: its name starts with ".env", it isn't a folder git folded, and none
    /// of its folders is one to skip. Pure, so tests pin the rules.
    static func wanted(_ relative: String) -> Bool {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasSuffix("/") else { return false }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard let name = parts.last, name.hasPrefix(".env") else { return false }
        for part in parts.dropLast() {
            if part.isEmpty || part == "." || part == ".." || skippedFolders.contains(String(part)) { return false }
        }
        return true
    }

    /// The `.env` files git ignores in `repo`'s working tree, as paths relative to `repo`, sorted, at most `maxFiles`.
    /// Empty when git can't say. Only ignored ones: an untracked `.env` nobody ignored would be one `git add -A` away
    /// from a commit in the worktree. A folder ignored whole is folded to one line and never walked (node_modules), so
    /// a `.env` inside one stays out.
    static func list(repo: String) async -> [String] {
        guard let run = await Worktrees.readGit(["-C", repo, "ls-files", "-z", "--others", "--ignored", "--exclude-standard",
                                                 "--directory", "--no-empty-directory", "--", ":(glob)**/.env*"]),
              run.status == 0 else { return [] }
        let found = Set(run.out.split(separator: "\0").map(String.init).filter(wanted))
        let root = URL(fileURLWithPath: repo)
        return Array(found.sorted().filter { isPlainSmallFile(root.appendingPathComponent($0).path) }.prefix(maxFiles))
    }

    /// Copies each of `paths` (relative, from `list`) from `repo` into the same place in `worktree`. Returns the ones
    /// copied. A file already there is left as it is; a path whose folder would land outside the worktree (a link in
    /// the checkout) is skipped.
    ///
    /// Every folder on both sides is opened one at a time from the repo's and the worktree's own folder, never following
    /// a link, and the file is cloned from that open file into that open folder: a folder swapped for a link while
    /// Coral works (an agent in the repo racing it) can't send a read or a write outside either tree.
    static func copy(_ paths: [String], from repo: String, to worktree: String) -> [String] {
        var copied: [String] = []
        for relative in paths.prefix(maxFiles) where wanted(relative) {
            let parts = relative.split(separator: "/").map(String.init)
            guard let name = parts.last else { continue }
            let folders = Array(parts.dropLast())
            guard let from = openFolder(repo, folders, make: false) else { continue }
            defer { close(from) }
            let source = openat(from, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard source >= 0 else { continue }
            defer { close(source) }
            var info = stat()
            guard fstat(source, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(maxBytes),
                  let into = openFolder(worktree, folders, make: true) else { continue }
            defer { close(into) }
            if fclonefileat(source, into, name, 0) == 0 {
                copied.append(relative)
                continue
            }
            guard errno != EEXIST else { continue }
            // Not APFS (or across volumes): a plain copy into a file made here, never one already there.
            let target = openat(into, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, info.st_mode & 0o777)
            guard target >= 0 else { continue }
            if fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 {
                copied.append(relative)
            } else {
                unlinkat(into, name, 0)
            }
            close(target)
        }
        return copied
    }

    /// `folders` under `root`, each opened without following a link; with `make`, a missing one is made 0700. The
    /// caller closes it. Nil when any step is a link, not a folder, or can't be opened.
    static func openFolder(_ root: String, _ folders: [String], make: Bool) -> Int32? {
        var fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        for folder in folders {
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var next = openat(fd, folder, flags)
            if next < 0, errno == ENOENT, make, mkdirat(fd, folder, 0o700) == 0 || errno == EEXIST {
                next = openat(fd, folder, flags)
            }
            close(fd)
            guard next >= 0 else { return nil }
            fd = next
        }
        return fd
    }

    /// A plain file (not a link, not a folder) of at most `maxBytes`.
    static func isPlainSmallFile(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG && info.st_size <= off_t(maxBytes)
    }

    /// "2 .env files" / ".env.local".
    static func shortList(_ paths: [String]) -> String {
        if paths.count == 1, let one = paths.first { return one }
        return "\(paths.count) .env files"
    }
}
