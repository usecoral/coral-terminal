import Foundation

/// Whether git would commit a .env file (EV3).
enum EnvGitState: Equatable, Sendable {
    /// Not in a git repository (or git can't run): nothing to warn about.
    case noRepo
    case ignored
    /// Not ignored: the next `git add .` takes it.
    case notIgnored
    /// Already committed: .gitignore can't hide it any more.
    case tracked
}

/// Setting keys in a project's .env file, and keeping it out of git. Writes only inside the project's folder, after
/// links, never through a link that leads out of it; a new file is readable by its owner alone.
enum EnvWrites {
    enum SaveResult: Equatable, Sendable {
        case saved(added: [String], changed: [String])
        case failed(String)
    }

    /// Whether `path` is inside `root` with no link anywhere below the root: a link in the repo (`pub` → `public/`,
    /// `.env.local` → `config.js`) could send a secret into a served or tracked file even inside the project. No
    /// control characters either: a name with a newline would split a .gitignore line or the note to the agent.
    nonisolated static func inside(_ path: String, root: String) -> Bool {
        guard !hasControl(path) else { return false }
        let fm = FileManager.default
        let rootStd = URL(filePath: root).standardizedFileURL.path
        let rootReal = URL(filePath: root).resolvingSymlinksInPath().standardizedFileURL.path
        let url = URL(filePath: path).standardizedFileURL
        let relative: String
        if url.path.hasPrefix(rootReal + "/") {
            relative = String(url.path.dropFirst(rootReal.count + 1))
        } else if url.path.hasPrefix(rootStd + "/") {
            relative = String(url.path.dropFirst(rootStd.count + 1))
        } else {
            return false
        }
        guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else { return false }
        // The folder, links followed, must be exactly the folder named: no linked folder on the way.
        let parent = (relative as NSString).deletingLastPathComponent
        let expected = parent.isEmpty ? rootReal : rootReal + "/" + parent
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == expected else { return false }
        // The file itself is never a link, dangling or not.
        if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { return false }
        return true
    }

    nonisolated static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Sets `pairs` in the file at `path` (made if missing, in a folder that exists). Run off the main thread.
    nonisolated static func save(_ pairs: [(key: String, value: String)], to path: String, root: String) -> SaveResult {
        let fm = FileManager.default
        let name = (path as NSString).lastPathComponent
        guard pairs.allSatisfy({ EnvVars.isKeyName($0.key) }) else { return .failed("A key can hold only letters, digits and _") }
        guard inside(path, root: root) else { return .failed("\(name) is outside this project. Not saved.") }
        let url = URL(filePath: path).standardizedFileURL
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isFolder), isFolder.boolValue else {
            return .failed("\(url.deletingLastPathComponent().lastPathComponent)/ isn't there")
        }
        let real = url
        let exists = fm.fileExists(atPath: real.path)
        var loaded = FileEdits.Loaded(text: "", bom: false, crlf: false)
        var permissions: Any?
        if exists {
            guard let attributes = try? fm.attributesOfItem(atPath: real.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= EnvVars.maxEnvBytes,
                  let data = fm.contents(atPath: real.path), let read = FileEdits.load(data)
            else { return .failed("Coral can only change a plain text \(name) up to 256 KB") }
            loaded = read
            permissions = attributes[.posixPermissions]
        }
        let result = EnvVars.setting(pairs, in: loaded.text)
        guard !result.added.isEmpty || !result.changed.isEmpty else { return .saved(added: [], changed: []) }
        do {
            let bytes = FileEdits.bytes(result.text, like: loaded)
            if exists {
                try bytes.write(to: real, options: .atomic)
                try fm.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: real.path)
            } else {
                // A new .env holds secrets: made readable by its owner alone from the first byte, and never over
                // something that appeared meanwhile (O_EXCL).
                let fd = open(real.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { return .failed("Couldn't save \(name)") }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                try handle.write(contentsOf: bytes)
                try handle.close()
            }
        } catch {
            return .failed("Couldn't save \(name)")
        }
        return .saved(added: result.added, changed: result.changed)
    }

    // MARK: Git

    private nonisolated static func git(_ args: [String], in folder: String) async -> CLIResult? {
        let safe = ["-c", "core.quotePath=false", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", folder]
        return await ConnectionsReader.runCLI(Worktrees.git, safe + args, .seconds(5),
                                              environment: ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"], cap: 64 * 1024)
    }

    /// Whether git would commit the file at `path` (it need not exist yet).
    nonisolated static func gitState(_ path: String) async -> EnvGitState {
        let folder = (path as NSString).deletingLastPathComponent
        guard await GitChanges.available.value, FileManager.default.fileExists(atPath: folder),
              let top = await git(["rev-parse", "--show-toplevel"], in: folder), top.status == 0 else { return .noRepo }
        if let tracked = await git(["ls-files", "--error-unmatch", "--", path], in: folder), tracked.status == 0 {
            return .tracked
        }
        // In a repository, anything but a clear "ignored" warns: git can't vouch for it (a path beyond a link
        // exits 128).
        guard let ignored = await git(["check-ignore", "-q", "--", path], in: folder) else { return .notIgnored }
        return ignored.status == 0 ? .ignored : .notIgnored
    }

    /// Adds the file to its repository's top .gitignore, anchored ("/dashboard/.env.local"). Nil when it went in;
    /// else what to tell the person.
    nonisolated static func ignore(_ path: String, root project: String) async -> String? {
        let folder = (path as NSString).deletingLastPathComponent
        guard let top = await git(["rev-parse", "--show-toplevel"], in: folder), top.status == 0 else {
            return "This project isn't in a git repository"
        }
        let rootPath = top.out.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = URL(filePath: rootPath).resolvingSymlinksInPath().standardizedFileURL.path
        guard !hasControl(path), !hasControl(root) else { return "Coral can't add that name to .gitignore" }
        // A real repository's top has its own .git: a planted .git with core.worktree pointing elsewhere doesn't.
        guard FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) else {
            return "Coral can't find where this repository starts"
        }
        let real = URL(filePath: folder).resolvingSymlinksInPath().standardizedFileURL
            .appending(path: (path as NSString).lastPathComponent).path
        guard real.hasPrefix(root + "/") else { return "Coral can't find where this repository starts" }
        // The .gitignore written is inside the project: the repository's top, or the project's own folder when the
        // repository starts above it (a home-folder dotfiles repo, a monorepo); the deeper of the two.
        let projectReal = URL(filePath: project).resolvingSymlinksInPath().standardizedFileURL.path
        let base = projectReal.count > root.count && projectReal.hasPrefix(root + "/") ? projectReal : root
        guard real.hasPrefix(base + "/"), base == projectReal || base.hasPrefix(projectReal + "/") else {
            return "Coral only changes a .gitignore inside this project"
        }
        let relative = String(real.dropFirst(base.count + 1))
        // Characters .gitignore reads as patterns are escaped, so it names this one file.
        var pattern = "/"
        for c in relative {
            if "*?[]!#\\ ".contains(c) { pattern.append("\\") }
            pattern.append(c)
        }
        let ignoreURL = URL(filePath: base).appending(path: ".gitignore")
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: ignoreURL.path)) != nil { return ".gitignore is a link. Not changed." }
        var loaded = FileEdits.Loaded(text: "", bom: false, crlf: false)
        var permissions: Any?
        if fm.fileExists(atPath: ignoreURL.path) {
            guard let data = fm.contents(atPath: ignoreURL.path), let read = FileEdits.load(data) else {
                return "Coral can't read .gitignore"
            }
            loaded = read
            permissions = (try? fm.attributesOfItem(atPath: ignoreURL.path))?[.posixPermissions]
        }
        var text = loaded.text
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !lines.contains(pattern) {
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += pattern + "\n"
            do {
                try FileEdits.bytes(text, like: loaded).write(to: ignoreURL, options: .atomic)
                if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: ignoreURL.path) }
            } catch {
                return "Couldn't change .gitignore"
            }
        }
        return await gitState(path) == .ignored ? nil : ".gitignore didn't take it. Check its other lines."
    }
}
