import Darwin
import Foundation

/// Paths as the file system really has them: links followed, `.` and `..` gone.
enum RealPath {
    /// `realpath(3)`: nil when any part of the path is missing.
    static func of(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether `path` is `root` or inside it. Both must already be real paths.
    static func isInside(_ path: String, _ root: String) -> Bool {
        if root == "/" { return true }
        return path == root || path.hasPrefix(root + "/")
    }
}

/// Where a mod's program is found and kept (docs/36 §7.3). When the person says yes, the name a `runs` entry starts
/// with (`gh`) is looked up once through their PATH, and that full path is what the broker runs from then on, never
/// the name: otherwise a project could put its own `gh` first.
enum ProgramPin {
    /// The full path of `name` in the first folder of `searchPath` that has it as a file anyone may run and no one
    /// but its owner may change. Folders that are not absolute, and folders or programs that are (with links
    /// followed) inside any of `projects`, are skipped. Nil when none has it.
    /// - Parameter projects: every project folder Coral knows, real paths.
    static func find(_ name: String, searchPath: [String], projects: [String]) -> String? {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        for folder in searchPath {
            guard folder.hasPrefix("/") else { continue }
            guard let realFolder = RealPath.of(folder), !projects.contains(where: { RealPath.isInside(realFolder, $0) }),
                  !projects.contains(where: { RealPath.isInside(folder, $0) }) else { continue }
            let candidate = (folder.hasSuffix("/") ? folder : folder + "/") + name
            if runnable(candidate, outside: projects) != nil { return candidate }
        }
        return nil
    }

    /// Whether the pinned `path` may still run, checked again right before every run: it resolves (links followed) to
    /// a regular file that is executable, owned by the person or root, in a folder of the same kind, neither writable
    /// by group or others, and not inside any of `projects`. When it isn't,
    /// the mod asks again (§7.3: "If the file at that path is gone, the Part asks again"). Returns the file's real
    /// path, which is what is spawned: a link changed after this check changes nothing.
    static func runnable(_ path: String, outside projects: [String]) -> String? {
        // No `=` anywhere: a command tab's `env -i` would read the word as a variable, not the program.
        guard path.hasPrefix("/"), !path.contains("="), let real = RealPath.of(path), !real.contains("=") else { return nil }
        guard !isShim(path), !isShim(real) else { return nil }
        guard !projects.contains(where: { RealPath.isInside(real, $0) || RealPath.isInside(path, $0) }) else { return nil }
        var info = stat()
        guard stat(real, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard info.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH) != 0, safe(info) else { return nil }
        // Nor may anyone else replace it in its folder.
        var folder = stat()
        guard stat((real as NSString).deletingLastPathComponent, &folder) == 0, safe(folder) else { return nil }
        return access(real, X_OK) == 0 ? real : nil
    }

    /// A version manager's shim: asdf, mise, rtx, nodenv, rbenv, pyenv, goenv, jenv and volta put one in a `shims`
    /// folder (volta: its `bin`, linked to `volta-shim`), and corepack's are scripts in its folder. A shim picks the
    /// real program from files in the folder it runs in (`.tool-versions`, `.python-version`, `package.json`), so the
    /// project would pick it. Refused: the person can pin the program itself.
    static func isShim(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        if parts.contains("shims") || parts.contains(".volta") || parts.contains("corepack") { return true }
        if parts.last == "volta-shim" { return true }
        // A small script that hands off to a version manager.
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
        guard head.hasPrefix("#!") else { return false }
        return ["asdf exec", "mise x", "mise exec", "rtx exec", "pyenv exec", "rbenv exec", "nodenv exec", "goenv exec",
                "jenv exec", "volta run", "corepack"].contains { head.contains($0) }
    }

    /// Owned by the person or by root, and writable by neither its group nor others.
    private static func safe(_ info: stat) -> Bool {
        (info.st_uid == getuid() || info.st_uid == 0) && info.st_mode & (S_IWGRP | S_IWOTH) == 0
    }
}
