import Foundation
import TerminalKit

/// One agent start: the files Coral writes for it and the line it types into the tab's shell. The task never
/// reaches a command line: a one-time script reads it from a 0600 file into a variable, deletes both, and execs
/// the agent with "$prompt". A start with no task (a quick start) writes no task file and execs the agent bare,
/// so it opens on its own prompt. Status goes to a small file Coral polls.
struct StartScript: Equatable, Sendable {
    enum Status: String, Equatable, Sendable {
        case started, missing, noFolder = "nofolder", failed
        /// The worktree's setup command runs (docs/42 item 1); `started` follows when it ends, however it ends.
        case settingUp = "setup"
    }

    /// A new worktree's setup, run before the agent: the person said yes to this exact command for this repo.
    struct Setup: Equatable, Sendable {
        /// Shell words, run by the person's shell with `-c`.
        var command: String
        /// The worktree's top folder, where it runs.
        var folder: String
        /// The file it came from, for the line the tab shows ("conductor.json").
        var source: String
        /// Exported for it only (CORAL_ROOT_PATH and the tool's own name for it).
        var environment: [String: String] = [:]
    }

    /// 12 lowercase hex characters.
    let id: String
    /// ~/.coral/start (0700)
    let folder: URL

    var scriptURL: URL { folder.appendingPathComponent("\(id).sh") }
    var promptURL: URL { folder.appendingPathComponent("\(id).prompt") }
    var statusURL: URL { folder.appendingPathComponent("\(id).status") }

    static func folder(home: URL) -> URL { home.appendingPathComponent(".coral/start", isDirectory: true) }

    /// A fresh start in `home`'s start folder, with a random id.
    static func make(home: URL) -> StartScript {
        var generator = SystemRandomNumberGenerator()
        let id = (0..<6).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        return StartScript(id: id, folder: folder(home: home))
    }

    /// What Coral types, then Return. A leading space keeps it out of history where the shell ignores such lines.
    var typedLine: String { " sh " + Shell.quote(scriptURL.path) }

    /// The task as the agent gets it, as a message: a leading space when the CLI would read the word itself as
    /// something else. A task starting with "-" (a flag); a task of one word, which `claude` and `codex` take as their
    /// subcommand when it is one (`update`, `logout`, `mcp`, `exec`, `apply`, …), as the task is their positional word
    /// and the subcommand is matched on the word as it is; a task starting with "@", which pi reads as a file to include. A slash command ("/review") stays one: the person typed it.
    /// (Claude Code trims the message before it looks for "/", so a space would not stop one anyway; a mod's task can't
    /// start with "/", "!", "@" or "#": `ModStartRequest`.)
    static func promptText(_ task: String) -> String {
        let trimmed = task.trimmingCharacters(in: .whitespacesAndNewlines)
        let oneWord = !trimmed.isEmpty && !trimmed.contains(where: \.isWhitespace)
        return trimmed.hasPrefix("-") || trimmed.hasPrefix("@") || oneWord ? " " + trimmed : trimmed
    }

    /// Whether `task` is a task at all: nil or only spaces and new lines is a start with no task.
    static func hasTask(_ task: String?) -> Bool {
        task.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
    }

    /// The script. `agentName` ("Claude Code") and `folderShown` ("~/code/app") are for its one-line messages.
    /// Without `withTask` it reads no task file and execs the agent's words alone.
    func text(command: StartCommand, workingFolder: String, agentName: String, folderShown: String,
              withTask: Bool = true, setup: Setup? = nil) -> String {
        let q = Shell.quote
        let status = { (s: Status) in "printf '\(s.rawValue)\\n' > \(q(statusURL.path))" }
        let say = { (line: String) in "printf '%s\\n' \(q(line))" }
        let exe = command.words.first { $0.hasPrefix("/") && $0 != "/usr/bin/env" } ?? command.words.last ?? ""
        let exeName = (exe as NSString).lastPathComponent
        var lines = [
            "#!/bin/sh",
            "# Coral Terminal: starts one agent, once.",
            // Clears the line Coral typed (the cursor sits just below it).
            "[ -t 1 ] && printf '\\033[1A\\r\\033[2K'",
            "rm -f \(q(scriptURL.path))",
        ]
        if withTask {
            lines += [
                "prompt=$(cat \(q(promptURL.path))) || { rm -f \(q(promptURL.path)); \(status(.failed)); exit 1; }",
                "rm -f \(q(promptURL.path))",
            ]
        }
        lines += [
            "cd \(q(workingFolder)) 2>/dev/null || { \(status(.noFolder)); \(say("Coral: \(folderShown) is gone, so \(agentName) didn't start.")); exit 1; }",
            "[ -x \(q(exe)) ] || { \(status(.missing)); \(say("Coral: \(exeName) isn't on this Mac anymore, so \(agentName) didn't start.")); exit 127; }",
            "unset \(StartScript.inheritedClaudeVariables.joined(separator: " "))",
        ]
        if let setup {
            // In a subshell, so its folder and variables stay its own; the agent starts whatever it ends with.
            let exports = setup.environment.keys.sorted().map { "export \($0)=\(q(setup.environment[$0]!)); " }.joined()
            // ⌃C stops the setup, not this script: the subshell gets ⌃C as usual, and the agent still starts.
            lines += [
                status(.settingUp),
                say("Coral: setting up the worktree (\(setup.source)). ⌃C skips it."),
                "trap : INT",
                "( cd \(q(setup.folder)) && \(exports)exec \"${SHELL:-/bin/zsh}\" -c \(q(setup.command)) ) "
                    + "|| \(say("Coral: the setup didn't finish. Starting \(agentName) anyway."))",
                "trap - INT",
            ]
        }
        for key in command.environment.keys.sorted() {
            lines.append("export \(key)=\(q(command.environment[key]!))")
        }
        lines.append(status(.started))
        var exec = "exec " + command.words.map(q).joined(separator: " ")
        if withTask {
            if let flag = command.promptFlag { exec += " " + q(flag) }
            exec += " \"$prompt\""
        }
        lines.append(exec)
        return lines.joined(separator: "\n") + "\n"
    }

    /// Variables a Claude Code that started Coral (or this shell) leaves behind; a child Claude reading them saves
    /// no transcript (CLAUDE_CODE_CHILD_SESSION) or talks to the wrong parent.
    static let inheritedClaudeVariables = [
        "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT", "CLAUDE_CODE_CHILD_SESSION",
        "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_MESSAGING_SOCKET",
        "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_CODE_EXECPATH", "CLAUDE_PID",
    ]

    // MARK: Files

    /// Writes the task file, then the script. The folder is made 0700 (and tightened when it is looser); it and
    /// `~/.coral` must be real folders the user owns. Each file is new (never an existing one, never through a
    /// link) and 0600. On any failure nothing written stays. No task (nil, or only spaces): no task file, and a
    /// script that starts the agent on its own prompt.
    func write(command: StartCommand, workingFolder: String, agentName: String, folderShown: String,
               task: String?, setup: Setup? = nil) throws {
        let withTask = Self.hasTask(task)
        let script = text(command: command, workingFolder: workingFolder, agentName: agentName,
                          folderShown: folderShown, withTask: withTask, setup: setup)
        let dir = try Self.openPrivateFolder(folder)
        defer { close(dir) }
        let prompt = "\(id).prompt"
        if withTask, let task { try Self.writeNew(Data(Self.promptText(task).utf8), named: prompt, in: dir) }
        do {
            try Self.writeNew(Data(script.utf8), named: "\(id).sh", in: dir)
        } catch {
            if withTask { unlinkat(dir, prompt, 0) }
            throw error
        }
    }

    /// A script that only prints `note` in the tab and removes itself, so a skipped resume says why inside the tab
    /// (T4.2): never a silent plain shell. The note is one quoted word to printf; nothing else runs. Control
    /// characters go first: a tab's title can come from a program in the tab, and printf would pass its escapes on
    /// to the terminal.
    func noteText(_ note: String) -> String {
        let q = Shell.quote
        let note = String(String.UnicodeScalarView(note.unicodeScalars.filter { $0.properties.generalCategory != .control }))
        return [
            "#!/bin/sh",
            "# Coral Terminal: says why an agent didn't resume here.",
            "[ -t 1 ] && printf '\\033[1A\\r\\033[2K'",
            "rm -f \(q(scriptURL.path))",
            "printf '%s\\n' \(q(note))",
        ].joined(separator: "\n") + "\n"
    }

    /// Writes `noteText` as a new 0600 file, as `write` does.
    func writeNote(_ note: String) throws {
        let dir = try Self.openPrivateFolder(folder)
        defer { close(dir) }
        try Self.writeNew(Data(noteText(note).utf8), named: "\(id).sh", in: dir)
    }

    /// What the script said, or nil when it hasn't yet (or wrote something else). Never runs or shows the file.
    func readStatus() -> Status? {
        let fd = open(statusURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 32)
        let count = read(fd, &buffer, buffer.count)
        guard count > 0 else { return nil }
        let text = String(decoding: buffer[..<count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Status(rawValue: text)
    }

    /// Removes the script, task and status files; ones already gone are fine.
    func cleanUp() {
        for url in [scriptURL, promptURL, statusURL] { unlink(url.path) }
    }

    /// Removes leftover start files (`*.sh`, `*.prompt`, `*.status`) older than `olderThan`, for app launch: a
    /// start whose shell never ran the line leaves them behind.
    static func sweep(home: URL, olderThan: TimeInterval = 24 * 3600) {
        let folder = folder(home: home)
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let cutoff = Date().addingTimeInterval(-olderThan).timeIntervalSince1970
        for name in names where [".sh", ".prompt", ".status"].contains(where: name.hasSuffix) {
            let path = folder.appendingPathComponent(name).path
            var file = stat()
            guard lstat(path, &file) == 0, file.st_mode & S_IFMT != S_IFDIR,
                  Double(file.st_mtimespec.tv_sec) < cutoff else { continue }
            unlink(path)
        }
    }

    // MARK: Private

    /// `folder` opened as a directory: its parent (`~/.coral`) and it are made when missing (0700), must be real
    /// folders (not links) owned by this user, and `folder` is tightened to 0700. Opened without following a link,
    /// so the checks hold for the folder the files go in.
    private static func openPrivateFolder(_ folder: URL) throws -> Int32 {
        let parent = folder.deletingLastPathComponent()
        let parentFD = try openOwnedFolder(parent.path, name: "~/.coral", tighten: false)
        defer { close(parentFD) }
        let name = folder.lastPathComponent
        if mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST {
            throw StartScriptError.folder("Coral couldn't make its start folder (\(String(cString: strerror(errno)))).")
        }
        let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw StartScriptError.folder("Coral's start folder isn't a plain folder.") }
        do {
            try checkOwned(fd, tighten: true)
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    private static func openOwnedFolder(_ path: String, name: String, tighten: Bool) throws -> Int32 {
        if mkdir(path, 0o700) != 0, errno != EEXIST {
            throw StartScriptError.folder("Coral couldn't make \(name) (\(String(cString: strerror(errno)))).")
        }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw StartScriptError.folder("\(name) isn't a plain folder, so Coral won't use it.") }
        do {
            try checkOwned(fd, tighten: tighten)
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    /// A folder this user owns; with `tighten`, made 0700 when others could read or write it.
    private static func checkOwned(_ fd: Int32, tighten: Bool) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            throw StartScriptError.folder("Coral's start folder belongs to someone else, so Coral won't use it.")
        }
        if tighten, info.st_mode & 0o077 != 0, fchmod(fd, 0o700) != 0 {
            throw StartScriptError.folder("Coral couldn't make its start folder private.")
        }
    }

    /// Creates `name` in `dir` (never an existing file, never through a link), 0600, with `data`. Removes it again
    /// when the write fails.
    private static func writeNew(_ data: Data, named name: String, in dir: Int32) throws {
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw StartScriptError.write("Coral couldn't write its start file (\(String(cString: strerror(errno)))).")
        }
        let ok = fchmod(fd, 0o600) == 0 && data.withUnsafeBytes { raw -> Bool in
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
        guard ok, closed else {
            unlinkat(dir, name, 0)
            throw StartScriptError.write("Coral couldn't write its start file.")
        }
    }
}

/// Why a start's files couldn't be written, in plain words.
enum StartScriptError: Error, Equatable, LocalizedError {
    case folder(String)
    case write(String)

    var errorDescription: String? {
        switch self {
        case .folder(let message), .write(let message): message
        }
    }
}
