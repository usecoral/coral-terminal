import CoralParts
import Darwin
import Foundation
import TerminalKit

/// Coral Terminal's guard folder (I2): the script each agent runs before every tool call, the files that hand
/// it to each agent, and one rules file per running agent. Everything lives in Coral Terminal's own folder;
/// no agent's or project's config is ever written.
struct AgentGuard: Sendable {
    /// Holds guard.sh, the agents' hook files and `agents/<agent id>/rules`.
    let folder: URL

    init(folder: URL) {
        self.folder = folder.standardizedFileURL
    }

    /// `~/Library/Application Support/Coral Terminal/guard`.
    static let `default` = AgentGuard(folder: appSupportFolder.appendingPathComponent("guard", isDirectory: true))

    /// `~/Library/Application Support/Coral Terminal`, or `Coral Terminal Dev/<tag>` for a tagged dev build (T0.11).
    static var appSupportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(DevBuild.supportFolderName(tag: devTag), isDirectory: true)
    }

    /// This build's dev tag. Release builds never have one, whatever the Info.plist says.
    static let devTag: String? = {
        #if DEBUG
        return DevBuild.tag(info: Bundle.main.infoDictionary)
        #else
        return nil
        #endif
    }()

    var scriptURL: URL { folder.appendingPathComponent("guard.sh") }
    /// Passed to Claude Code with `--settings`.
    var claudeSettingsURL: URL { folder.appendingPathComponent("claude-settings.json") }
    /// Passed to Copilot with `--plugin-dir`.
    var copilotFolder: URL { folder.appendingPathComponent("copilot", isDirectory: true) }
    /// Listed in OpenCode's `plugin` array.
    var openCodeFolder: URL { folder.appendingPathComponent("opencode", isDirectory: true) }
    /// Holds pi's guard extension, passed to pi with `-e`.
    var piFolder: URL { folder.appendingPathComponent("pi", isDirectory: true) }
    /// pi's guard: Coral's switches, and a yes before risky actions (`piGuard`).
    var piGuardURL: URL { piFolder.appendingPathComponent("guard.js") }
    var agentsFolder: URL { folder.appendingPathComponent("agents", isDirectory: true) }

    /// Where the guard reads one agent's rules. The id must pass `isValidAgentID`.
    func rulesURL(agentID: String) -> URL {
        agentsFolder.appendingPathComponent(agentID, isDirectory: true).appendingPathComponent("rules")
    }

    /// The hook command for one agent kind: `/bin/sh '<script>' claude`. The path is quoted, spaces and all.
    func hookCommand(_ kind: String) -> String {
        "/bin/sh \(GuardQuote.shell(scriptURL.path)) \(kind)"
    }

    /// MS2.4: the SessionStart command that answers with a step's brief (`briefURL`).
    func briefCommand(_ kind: String) -> String { hookCommand(kind) + " brief" }

    /// Claude Code's settings file as `install` writes it: the guard's hook, never any words.
    var claudeSettingsText: String {
        #"{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"#
            + GuardQuote.json(hookCommand("claude")) + #","timeout":30}]}],"#
            + #""SessionStart":[{"hooks":[{"type":"command","command":"# + GuardQuote.json(briefCommand("claude"))
            + #","timeout":10}]}]}}"#
    }

    /// SW: one Claude start's own settings file, beside its rules.
    func agentSettingsURL(agentID: String) -> URL {
        agentsFolder.appendingPathComponent(agentID, isDirectory: true).appendingPathComponent("claude-settings.json")
    }

    /// SW (docs/36 §6.2 1, review round 1): writes one Claude start's own settings file, `base` (the exact text of the
    /// file it would have used) with `spinnerVerbs` added, by the same rules as the rules file (folders 0700, the file
    /// 0600, atomic, refused when a link or someone else's). Throws, writing nothing, when the words add nothing (none
    /// left after cleaning, or the value couldn't be written): the start then uses the shared file as it is.
    @discardableResult
    func writeAgentSettings(agentID: String, base: String, spinner: SpinnerSetting,
                            serialize: ClaudeSpinner.Serialize = ClaudeSpinner.serialize) throws -> URL {
        guard Self.isValidAgentID(agentID) else { throw AgentGuardError.invalidAgentID }
        let text = ClaudeSpinner.adding(spinner, to: base, serialize: serialize)
        guard text != base else { throw AgentGuardError.unsafe("no words to add") }
        let url = agentSettingsURL(agentID: agentID)
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())
        _ = try SecureFiles.checkFile(url)
        try SecureFiles.ensureFolder(folder, createParents: true)
        try SecureFiles.ensureFolder(agentsFolder, createParents: false)
        try SecureFiles.ensureFolder(url.deletingLastPathComponent(), createParents: false)
        try SecureFiles.writeAtomically(Data(text.utf8), to: url)
        return url
    }

    /// Removes a start's own settings file left from an earlier start of the same agent. Nothing there is fine.
    func removeAgentSettings(agentID: String) {
        guard Self.isValidAgentID(agentID) else { return }
        let url = agentSettingsURL(agentID: agentID)
        guard (try? SecureFiles.checkFolderIfPresent(folder)) == true, (try? SecureFiles.checkFolderIfPresent(agentsFolder)) == true,
              (try? SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())) == true,
              (try? SecureFiles.checkFile(url)) == true else { return }
        unlink(url.path)
    }

    /// Every file `install` writes, by its path in the folder.
    var files: [(path: String, contents: String)] {
        let copilot = GuardQuote.json(hookCommand("copilot"))
        return [
            ("guard.sh", Self.script),
            ("claude-settings.json", claudeSettingsText),
            ("copilot/plugin.json",
             #"{"name":"coral-guard","version":"1.0.0","#
                + #""description":"Coral Terminal: blocks what you turned off for this agent"}"#),
            ("copilot/hooks.json",
             #"{"version":1,"hooks":{"preToolUse":[{"type":"command","bash":"# + copilot + #","timeoutSec":30}]}}"#),
            ("opencode/server.js", Self.openCodePlugin),
            ("pi/guard.js", Self.piGuard(guardFolder: folder.path)),
        ]
    }

    /// Writes the guard's files. The folder is made 0700 (missing parents too), each file 0600. A file is
    /// rewritten only when its content or mode differs, through a temp file and a rename. Throws, writing
    /// nothing, when the folder or anything in it is a symlink or someone else's.
    func install() throws {
        defer { sweepSeen() }
        let subfolders = [copilotFolder, openCodeFolder, piFolder, agentsFolder]
        // Check everything that is there before writing anything.
        try SecureFiles.checkFolderIfPresent(folder)
        for sub in subfolders { try SecureFiles.checkFolderIfPresent(sub) }
        let files = files.map { (url: folder.appendingPathComponent($0.path), data: Data($0.contents.utf8)) }
        for file in files { _ = try SecureFiles.checkFile(file.url) }

        try SecureFiles.ensureFolder(folder, createParents: true)
        for sub in subfolders { try SecureFiles.ensureFolder(sub, createParents: false) }
        for file in files where !SecureFiles.matches(file.url, file.data) {
            try SecureFiles.writeAtomically(file.data, to: file.url)
        }
    }

    /// Writes one agent's rules file, which the guard reads on its next call. Empty rules write an empty file.
    /// `servers`: the agent's own server names (`GuardRules.lines`).
    func writeRules(agentID: String, kind: AgentKind, rules: PermissionRules, servers: Set<String> = []) throws {
        guard Self.isValidAgentID(agentID) else { throw AgentGuardError.invalidAgentID }
        let url = rulesURL(agentID: agentID)
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())
        _ = try SecureFiles.checkFile(url)

        try SecureFiles.ensureFolder(folder, createParents: true)
        try SecureFiles.ensureFolder(agentsFolder, createParents: false)
        try SecureFiles.ensureFolder(url.deletingLastPathComponent(), createParents: false)
        let lines = GuardRules.lines(kind: kind, rules: rules, servers: servers)
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        try SecureFiles.writeAtomically(Data(text.utf8), to: url)
    }

    /// Deletes one agent's folder and its rules. Nothing there is fine.
    func removeAgent(_ agentID: String) throws {
        guard Self.isValidAgentID(agentID) else { throw AgentGuardError.invalidAgentID }
        let agentFolder = agentsFolder.appendingPathComponent(agentID, isDirectory: true)
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        guard try SecureFiles.checkFolderIfPresent(agentFolder) else { return }
        // Removing never follows a symlink inside the folder; it deletes the link itself.
        try FileManager.default.removeItem(at: agentFolder)
    }

    // MARK: Leads (Missions, MS2.3)

    /// There while the agent leads a mission: the guard then refuses its edits (`script`'s lead check).
    func leadURL(agentID: String) -> URL {
        agentsFolder.appendingPathComponent(agentID, isDirectory: true).appendingPathComponent("lead")
    }

    /// Whether the agent's lead file is there.
    func isLead(_ agentID: String) -> Bool {
        Self.isValidAgentID(agentID) && FileManager.default.fileExists(atPath: leadURL(agentID: agentID).path)
    }

    /// Makes the agents in `leads` leads and every other agent not, by the same rules as the rules file (folders
    /// 0700, files 0600, refused when a link or someone else's). Writes and removes only lead files. Throws at the
    /// first one it couldn't set; a lead that must hold is set before anything is removed.
    func setLeads(_ leads: Set<String>) throws {
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        for id in leads.sorted() {
            guard Self.isValidAgentID(id) else { throw AgentGuardError.invalidAgentID }
            let url = leadURL(agentID: id)
            try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())
            guard try !SecureFiles.checkFile(url) else { continue }
            try SecureFiles.ensureFolder(folder, createParents: true)
            try SecureFiles.ensureFolder(agentsFolder, createParents: false)
            try SecureFiles.ensureFolder(url.deletingLastPathComponent(), createParents: false)
            try SecureFiles.writeAtomically(Data("lead\n".utf8), to: url)
        }
        let present = (try? FileManager.default.contentsOfDirectory(atPath: agentsFolder.path)) ?? []
        for id in present where Self.isValidAgentID(id) && !leads.contains(id) {
            let url = leadURL(agentID: id)
            guard try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent()),
                  try SecureFiles.checkFile(url) else { continue }
            if unlink(url.path) != 0, errno != ENOENT { throw AgentGuardError.failed("unlink \(url.path)", errno) }
        }
    }

    /// A typed agent's folder holds only the guard's mark (`seen`): once it is a day old the session is long gone, and
    /// the folder goes. Folders with anything else (rules, lead, brief) are Coral's to keep or remove.
    func sweepSeen(olderThan age: TimeInterval = 86_400, now: Date = Date()) {
        guard (try? SecureFiles.checkFolderIfPresent(folder)) == true, (try? SecureFiles.checkFolderIfPresent(agentsFolder)) == true,
              let ids = try? FileManager.default.contentsOfDirectory(atPath: agentsFolder.path) else { return }
        for id in ids where Self.isValidAgentID(id) {
            let own = agentsFolder.appendingPathComponent(id, isDirectory: true)
            guard (try? SecureFiles.checkFolderIfPresent(own)) == true,
                  (try? FileManager.default.contentsOfDirectory(atPath: own.path)) == ["seen"],
                  !ranRecently(id, within: age, now: now) else { continue }
            unlink(seenURL(agentID: id).path)
            rmdir(own.path)
        }
    }

    /// MS2.3: the guard touches this on every call for the agent: proof that it runs for that agent.
    func seenURL(agentID: String) -> URL {
        agentsFolder.appendingPathComponent(agentID, isDirectory: true).appendingPathComponent("seen")
    }

    /// Whether the guard ran for this agent within `window` (a typed agent's: its terminal session's id). The agent's
    /// own folder and the mark must be this user's own, never a link. Short: the propose that asks has just gone
    /// through the guard, so an agent started since without it can't ride an old mark (the MS2 audit).
    func ranRecently(_ agentID: String, within window: TimeInterval = 120, now: Date = Date()) -> Bool {
        guard Self.isValidAgentID(agentID) else { return false }
        let url = seenURL(agentID: agentID)
        guard (try? SecureFiles.checkFolderIfPresent(folder)) == true, (try? SecureFiles.checkFolderIfPresent(agentsFolder)) == true,
              (try? SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())) == true,
              (try? SecureFiles.checkFile(url)) == true,
              let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return false }
        return now.timeIntervalSince(modified) <= window
    }

    // MARK: Briefs (Missions, MS2.4)

    /// A step's brief as SessionStart's whole answer: the guard prints it when the agent's session starts.
    func briefURL(agentID: String) -> URL {
        agentsFolder.appendingPathComponent(agentID, isDirectory: true).appendingPathComponent("brief.json")
    }

    /// SessionStart's answer that gives the agent `text` as context, for Claude Code and Codex alike.
    static func briefAnswer(_ text: String) -> Data {
        let object: [String: Any] = ["hookSpecificOutput": ["hookEventName": "SessionStart", "additionalContext": text]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Gives the agents in `briefs` (by agent id) their brief and takes every other agent's away, by the same rules as
    /// the rules file. Writes only a brief that changed; removes only brief files. Throws at the first it couldn't set.
    func setBriefs(_ briefs: [String: String]) throws {
        try SecureFiles.checkFolderIfPresent(folder)
        try SecureFiles.checkFolderIfPresent(agentsFolder)
        for (id, text) in briefs.sorted(by: { $0.key < $1.key }) {
            guard Self.isValidAgentID(id) else { throw AgentGuardError.invalidAgentID }
            let url = briefURL(agentID: id)
            let data = Self.briefAnswer(text)
            try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent())
            if try SecureFiles.checkFile(url), SecureFiles.matches(url, data) { continue }
            try SecureFiles.ensureFolder(folder, createParents: true)
            try SecureFiles.ensureFolder(agentsFolder, createParents: false)
            try SecureFiles.ensureFolder(url.deletingLastPathComponent(), createParents: false)
            try SecureFiles.writeAtomically(data, to: url)
        }
        let present = (try? FileManager.default.contentsOfDirectory(atPath: agentsFolder.path)) ?? []
        for id in present where Self.isValidAgentID(id) && briefs[id] == nil {
            let url = briefURL(agentID: id)
            guard try SecureFiles.checkFolderIfPresent(url.deletingLastPathComponent()),
                  try SecureFiles.checkFile(url) else { continue }
            if unlink(url.path) != 0, errno != ENOENT { throw AgentGuardError.failed("unlink \(url.path)", errno) }
        }
    }

    /// Letters, digits and "-", 1 to 64 of them. The guard skips any other id, and no path is built from one.
    static func isValidAgentID(_ id: String) -> Bool {
        let scalars = Array(id.unicodeScalars)
        guard (1...64).contains(scalars.count) else { return false }
        return scalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }
}

enum AgentGuardError: Error, Equatable {
    case invalidAgentID
    /// A symlink, someone else's file or folder, or the wrong kind of thing at that path.
    case unsafe(String)
    /// A system call failed: what it was doing and errno.
    case failed(String, Int32)
}

/// One agent's rules file, as the guard reads it.
enum GuardRules {
    /// `prefix <tool prefix> <server>` per tool that is off, `tool <tool name> <action>` per unchecked action of
    /// a tool that is on, `cli <name>` per CLI that is off, `secret <name lowercased>` per hidden shell secret
    /// (shell commands that name it are refused), and `all everything` when everything is off (F.8). Anything
    /// not switchable is left out. Sorted, so the same rules always write the same file. Empty for a shell.
    ///
    /// `servers`: the agent's own server names. A switch takes the spelling the agent's config gives it ("supabase"
    /// for a "Supabase" switch). The guard matches by prefix, so a server that is on and whose prefix starts like
    /// an off one ("github-enterprise-" under "github-") gets `keep <its prefix>`, unless an off prefix starts like
    /// its own: then its calls stay refused, never let through.
    static func lines(kind: AgentKind, rules: PermissionRules, servers: Set<String> = []) -> [String] {
        guard kind != .shell else { return [] }
        var lines: [String] = rules.blocksEverything ? ["all everything"] : []
        var offPrefixes: [String] = []
        for server in rules.offTools where GuardNames.isSwitchable(.tool(server)) {
            for name in GuardNames.spellings(server, in: servers) {
                guard let prefix = GuardNames.toolPrefix(kind: kind, server: name) else { continue }
                lines.append("prefix \(prefix) \(GuardNames.normalized(name))")
                offPrefixes.append(prefix.lowercased())
            }
        }
        for (server, action) in rules.offActionsOfToolsOn
        where GuardNames.isSwitchable(.action(server: server, name: action)) {
            for name in GuardNames.spellings(server, in: servers) {
                if let tool = GuardNames.toolName(kind: kind, server: name, action: action) {
                    lines.append("tool \(tool) \(GuardNames.normalized(action))")
                }
            }
        }
        for name in rules.offCLIs where GuardNames.isSwitchable(.cli(name)) {
            lines.append("cli \(name)")
        }
        for name in rules.offSecrets where GuardNames.isSwitchable(.secret(name)) {
            lines.append("secret \(name.lowercased())")
        }
        for server in servers where GuardNames.isSwitchable(.tool(server)) && rules.isToolOnIgnoringCase(server) {
            guard let prefix = GuardNames.toolPrefix(kind: kind, server: server) else { continue }
            let own = prefix.lowercased()
            guard offPrefixes.contains(where: { own.hasPrefix($0) }),
                  !offPrefixes.contains(where: { $0.hasPrefix(own) }) else { continue }
            lines.append("keep \(prefix)")
        }
        return Array(Set(lines)).sorted()
    }
}

/// Quoting for the places Coral's names and paths end up: a shell command, JSON and TOML.
enum GuardQuote {
    /// Single quotes, each `'` written as `'\''`.
    static func shell(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// A JSON string, quotes included.
    static func json(_ text: String) -> String {
        "\"" + escaped(text) + "\""
    }

    /// A TOML basic string, quotes included.
    static func toml(_ text: String) -> String {
        "\"" + escaped(text) + "\""
    }

    /// A TOML key: bare when it is only `[A-Za-z0-9_-]`, else a basic string.
    static func tomlKey(_ key: String) -> String {
        let bare = !key.isEmpty && key.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
        return bare ? key : toml(key)
    }

    /// `\` and `"` escaped, and control characters as `\uXXXX` (JSON and TOML both need them escaped).
    private static func escaped(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += #"\\"#
            case "\"": out += #"\""#
            case "\n": out += #"\n"#
            case "\t": out += #"\t"#
            case "\r": out += #"\r"#
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// File work that never follows a symlink and keeps everything private: folders 0700, files 0600.
enum SecureFiles {
    /// Checks what is at `url`: nothing (false), or a folder owned by this user (true). Throws otherwise.
    @discardableResult
    static func checkFolderIfPresent(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw AgentGuardError.failed("lstat \(url.path)", errno)
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw AgentGuardError.unsafe(url.path)
        }
        return true
    }

    /// Checks what is at `url`: nothing (false), or a plain file owned by this user (true). Throws otherwise.
    @discardableResult
    static func checkFile(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw AgentGuardError.failed("lstat \(url.path)", errno)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else {
            throw AgentGuardError.unsafe(url.path)
        }
        return true
    }

    /// Makes `url` a folder of this user's with mode 0700. `createParents`: missing parents are made too, each
    /// 0700; parents that exist are left as they are.
    static func ensureFolder(_ url: URL, createParents: Bool) throws {
        if try checkFolderIfPresent(url) {
            try setMode(url, 0o700)
            return
        }
        if createParents {
            var missing: [URL] = []
            var parent = url.deletingLastPathComponent()
            var info = stat()
            while parent.path != "/", stat(parent.path, &info) != 0 {
                guard errno == ENOENT else { throw AgentGuardError.failed("stat \(parent.path)", errno) }
                missing.append(parent)
                parent = parent.deletingLastPathComponent()
            }
            for dir in missing.reversed() where mkdir(dir.path, 0o700) != 0 && errno != EEXIST {
                throw AgentGuardError.failed("mkdir \(dir.path)", errno)
            }
        }
        if mkdir(url.path, 0o700) != 0, errno != EEXIST {
            throw AgentGuardError.failed("mkdir \(url.path)", errno)
        }
        guard try checkFolderIfPresent(url) else { throw AgentGuardError.unsafe(url.path) }
        try setMode(url, 0o700)
    }

    /// Whether the file at `url` is ours, 0600 and holds exactly `data`.
    static func matches(_ url: URL, _ data: Data) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o7777 == 0o600, info.st_size == off_t(data.count) else { return false }
        return read(url) == data
    }

    /// The file's bytes, never through a symlink.
    static func read(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try? handle.readToEnd() ?? Data()
    }

    /// Writes `data` to a new 0600 file next to `url`, then renames it over `url`. Throws, writing nothing,
    /// when `url` is a symlink or someone else's.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        _ = try checkFile(url)
        let dir = url.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentGuardError.failed("open \(temp.path)", errno) }
        var ok = fchmod(fd, 0o600) == 0
        var code = ok ? 0 : errno
        if ok {
            ok = data.withUnsafeBytes { buffer -> Bool in
                var offset = 0
                while offset < buffer.count {
                    let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        code = errno
                        return false
                    }
                    offset += written
                }
                return true
            }
        }
        if close(fd) != 0, ok {
            ok = false
            code = errno
        }
        if ok, rename(temp.path, url.path) != 0 {
            ok = false
            code = errno
        }
        if !ok {
            unlink(temp.path)
            throw AgentGuardError.failed("write \(url.path)", code)
        }
    }

    private static func setMode(_ url: URL, _ mode: mode_t) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw AgentGuardError.failed("lstat \(url.path)", errno) }
        guard info.st_mode & 0o7777 != mode else { return }
        // Checked above that this is no symlink.
        if chmod(url.path, mode) != 0 { throw AgentGuardError.failed("chmod \(url.path)", errno) }
    }
}

extension AgentGuard {
    /// The guard each agent runs before every tool call (Claude Code and Codex `PreToolUse`, Copilot
    /// `preToolUse`). Tested on its own with real payloads; change it only with those tests.
    static let script = #"""
#!/bin/sh
# Coral Terminal guard (I2). Each agent Coral starts runs this before every tool call (Claude Code and Codex
# PreToolUse, Copilot preToolUse). It refuses what the user switched off for that one agent in Connections.
# Usage: guard.sh <claude|codex|copilot>, hook JSON on stdin, agent id in CORAL_GUARD_AGENT.
# Rules: <this folder>/agents/<agent id>/rules, read on every call, one per line, "<verb> <match> [<label>]":
#   prefix <tool name prefix>   a whole tool (MCP server), e.g. "prefix mcp__supabase__ supabase"
#   keep <tool name prefix>     another tool that is on whose prefix starts like an off one ("github-enterprise-"
#                               under "github-"): its calls never match a prefix line
#   tool <tool name>            one action, e.g. "tool mcp__supabase__execute_sql execute_sql"
#   cli <name>                  a command line program in shell commands, e.g. "cli gh"
#   secret <name>               a shell variable hidden from this agent: shell commands that name it, e.g.
#                               "secret gemini_api_key" refuses "echo $GEMINI_API_KEY"
#   all <label>                 every call, e.g. "all everything" (a company's rules Coral couldn't read)
# Names match ignoring case. The label names it in the refusal; without one, the match does.
# Lead (Missions, MS2.3): while <this folder>/agents/<agent id>/lead is there, the agent leads a mission and changes
# no file itself: edit tools are refused, and a shell command goes on only when every part of it only reads (`lead`).
# No agent id, or no rules file and no lead file: the call goes on. A call it can't read while any rule is set, or
# while it leads: refused.
PATH=/usr/bin:/bin
LC_ALL=C
export LC_ALL
kind=$1
agent=$CORAL_GUARD_AGENT
case $agent in '' | *[!A-Za-z0-9-]*) exit 0 ;; esac
own="$(dirname "$0")/agents/$agent"
# SessionStart (Missions, MS2.4): `guard.sh <kind> brief` answers with the step's brief, which Coral wrote as the
# hook's whole answer, at every start, resume, clear and compaction. Nothing there: no answer.
# Every other call leaves its mark (`seen`): Coral's proof that this agent runs its guard (a typed agent's, MS2.3).
[ "$2" = brief ] || { [ -d "$own" ] || mkdir -m 700 "$own"; touch "$own/seen"; } 2>/dev/null
if [ "$2" = brief ]; then
	cat >/dev/null
	brief="$own/brief.json"
	if [ -f "$brief" ] && [ ! -L "$brief" ]; then
		head -c 65536 "$brief"
	elif [ "$kind" = codex ]; then
		# How to mark an email or message for its card in Chat (`FaceDraft.guide`): Codex shows its model no MCP
		# server's instructions, and `-c developer_instructions` would replace the person's own.
		cat <<'CORAL_CARDS'
\#(String(decoding: briefAnswer(FaceDraft.guide), as: UTF8.self))
CORAL_CARDS
	fi
	exit 0
fi
lead=
[ -e "$own/lead" ] && lead=1
rules=
[ -r "$own/rules" ] && rules=$(tr 'A-Z' 'a-z' <"$own/rules")
[ -n "$lead" ] || [ -n "$(printf '%s' "$rules" | tr -d ' \t\n')" ] || exit 0

deny() {
	if [ "$2" = lead ]; then
		# What it was, in words that can't break the JSON: a tool's name, or what in a command doesn't only read.
		what=$(printf '%s' "$1" | tr -cd 'A-Za-z0-9 _.:/=-' | cut -c 1-80)
		reason="Blocked by Coral: you lead a mission, so you change no files yourself (${what:-this call}). Put the change in a step of your plan, and start the step. Shell commands that only read still work: git status, log, diff and show, ls, cat, head, grep, rg, find."
		case $kind in
		copilot) printf '{"permissionDecision":"deny","permissionDecisionReason":"%s"}\n' "$reason" ;;
		*) printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$reason" ;;
		esac
		exit 0
	fi
	case $1 in *[!a-z0-9_.-]* | '') name="this call" ;; *) name=$1 ;; esac
	reason="Blocked by Coral: $name is turned off for this agent in Coral Terminal. Don't try another way; tell the user it's off."
	[ "$name" = "this call" ] && reason="Blocked by Coral: Coral Terminal couldn't check this call against what is turned off for this agent."
	[ "$2" = all ] && reason="Blocked by Coral: Coral Terminal can't read the company's settings, so every call is off until they're fixed. Don't try another way; tell the user."
	case $kind in
	copilot) printf '{"permissionDecision":"deny","permissionDecisionReason":"%s"}\n' "$reason" ;;
	*) printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$reason" ;;
	esac
	exit 0
}

# Whether a shell command only reads (a lead's): "ok", or what in it doesn't. Quotes and escapes are read as the
# shell reads them; with -v argv=1 the input is an argument list, its words split by \001, never read as shell text.
# Only what is listed goes on, never "all but what is known to write" (the MS2 audit): a command named as itself (or
# by /bin or /usr/bin), these commands, and for some only the options listed: ls cat head tail wc grep egrep fgrep
# rg (no --pre) pwd echo printf which type stat du df date whoami uname true false test [ basename dirname realpath
# readlink cut tr jq nl diff cmp comm column cd; find without -delete, -exec, -ok or -fprint; sort with only its
# plain ordering flags; coral-terminal's agent and mission verbs; git's reading commands, with no -c, no --exec-path
# or --config-env, and no option that is (a prefix of) --output, --open-files-in-pager or --ext-diff, nor -O.
# Refused too: a redirect to anything but /dev/null, a command or process substitution, $'...' and $"...", a
# variable set before a command, and an unclosed quote.
reads='
function word() { if (inword) { words[nw++] = w } w = ""; inword = 0 }
function isopt(x) { return substr(x, 1, 1) == "-" }
# A long option, or a prefix of it (git and getopt take a unique prefix), at least `least` letters long.
function prefixof(x, long, least,   name) {
	if (substr(x, 1, 2) != "--") return 0
	name = substr(x, 3)
	sub(/=.*/, "", name)
	return length(name) >= least && index(long, name) == 1
}
function part(   k, c, a, sub_, j, x, listing) {
	if (nw == 0) return ""
	c = words[0]
	if (c ~ /^[A-Za-z_][A-Za-z0-9_]*=/) return "a variable set before a command"
	if (index(c, "/") > 0) {
		if (c !~ /^\/(usr\/)?bin\/[a-z[]+$/) return "a program run by its path"
		sub(/.*\//, "", c)
	}
	if (index(plain, " " c " ") == 0 && c != "find" && c != "sort" && c != "git" && c != "rg" && c != "coral-terminal") return c
	for (k = 1; k < nw; k++) {
		a = words[k]
		if (c == "find" && a ~ /^-(delete|exec|execdir|ok|okdir|fprint|fprint0|fprintf|fls)$/) return "find " a
		if (c == "rg" && prefixof(a, "pre", 2)) return "rg " a
		if (c == "sort" && isopt(a) && a != "-" && a !~ /^-[bdfghiMnrRsuVz]+$/) {
			if (a ~ /^-[kt]$/) { k++; continue }
			if (a !~ /^-[kt]./) return "sort " a
		}
	}
	if (c == "coral-terminal") {
		x = (nw > 1) ? words[1] : ""
		if (index(" start send wait read stop list group mission help ", " " x " ") > 0) return ""
		return "coral-terminal " x
	}
	if (c != "git") return ""
	for (k = 1; k < nw; k++) {
		a = words[k]
		if (a == "-C") { k++; continue }
		if (a == "-c" || prefixof(a, "exec-path", 2) || prefixof(a, "config-env", 2)) return "git " a
		if (isopt(a)) continue
		break
	}
	if (k >= nw) return ""
	sub_ = words[k]
	for (j = k + 1; j < nw; j++) {
		x = words[j]
		if (x ~ /^-O/ || prefixof(x, "output-directory", 1) || prefixof(x, "open-files-in-pager", 1) || prefixof(x, "ext-diff", 2)) return "git " sub_ " " x
	}
	if (index(" status log diff show ls-files ls-tree rev-parse rev-list blame grep describe shortlog cat-file merge-base show-ref for-each-ref whatchanged name-rev count-objects check-ignore help version ", " " sub_ " ") > 0) return ""
	x = (k + 1 < nw) ? words[k + 1] : ""
	if (sub_ == "branch" || sub_ == "tag") {
		# A name after --list, -l or a filter is a pattern, not a new branch or tag.
		listing = 0
		for (j = k + 1; j < nw; j++) if (words[j] ~ /^(-l|--list|--contains|--no-contains|--merged|--no-merged|--points-at)$/) listing = 1
		for (j = k + 1; j < nw; j++) {
			x = words[j]
			if ((!isopt(x) && !listing) || x ~ /^-(d|D|m|M|c|C|f|u)$/ || (sub_ == "tag" && x ~ /^-(a|s|e|F)$/) || x ~ /^--(delete|move|copy|force|set-upstream|unset-upstream|edit|track|no-track|annotate|sign|message|file)/) return "git " sub_ " " x
		}
		return ""
	}
	if (sub_ == "remote" && (x == "" || x == "-v" || x == "--verbose" || x == "show" || x == "get-url")) return ""
	if ((sub_ == "worktree" || sub_ == "stash") && x == "list") return ""
	if (sub_ == "stash" && x == "show") return ""
	if (sub_ == "config") {
		for (j = k + 1; j < nw; j++) if (words[j] ~ /^(--get|--get-all|--get-regexp|--list|-l)$/) return ""
	}
	return "git " sub_
}
function cut_(   why) { word(); why = part(); nw = 0; if (why != "") { print why; done = 1 } }
BEGIN {
	plain = " ls cat head tail wc grep egrep fgrep pwd echo printf which type stat du df date whoami uname true false test [ basename dirname realpath readlink cut tr jq nl diff cmp comm column cd "
}
{ s = s (NR > 1 ? "\n" : "") $0 }
END {
	if (argv) {
		nw = split(s, list, "\001")
		for (k = 1; k <= nw; k++) words[k - 1] = list[k]
		why = part()
		print (why == "" ? "ok" : why)
		exit
	}
	n = length(s); q = ""; w = ""; inword = 0; nw = 0; done = 0
	for (i = 1; i <= n && !done; i++) {
		c = substr(s, i, 1)
		if (q == "\047") { if (c == "\047") q = ""; else w = w c; continue }
		if (q == "\"") {
			if (c == "\\") { i++; w = w substr(s, i, 1); continue }
			if (c == "\"") { q = ""; continue }
			if (c == "`" || (c == "$" && substr(s, i + 1, 1) == "(")) { print "a command substitution"; exit }
			w = w c; continue
		}
		if (c == "\\") { i++; w = w substr(s, i, 1); inword = 1; continue }
		if (c == "$" && (substr(s, i + 1, 1) == "\047" || substr(s, i + 1, 1) == "\"")) { print "a dollar quote"; exit }
		if (c == "\047" || c == "\"") { q = c; inword = 1; continue }
		if (c == "`" || (c == "$" && substr(s, i + 1, 1) == "(")) { print "a command substitution"; exit }
		if ((c == "<" || c == ">") && substr(s, i + 1, 1) == "(") { print "a process substitution"; exit }
		if (c == ">") {
			if (substr(s, i + 1, 1) == "&" && substr(s, i + 2, 1) ~ /[0-9-]/) { i += 2; continue }
			j = i + 1
			if (substr(s, j, 1) == ">" || substr(s, j, 1) == "|") j++
			while (substr(s, j, 1) == " " || substr(s, j, 1) == "\t") j++
			if (substr(s, j, 9) == "/dev/null" && (j + 9 > n || substr(s, j + 9, 1) ~ /[ \t;&|)\n]/)) { i = j + 8; continue }
			print "a redirect into a file"; exit
		}
		if (c == " " || c == "\t") { word(); continue }
		if (c == ";" || c == "|" || c == "&" || c == "\n" || c == "(" || c == ")" || c == "{" || c == "}") { cut_(); continue }
		w = w c; inword = 1
	}
	if (done) exit
	if (q != "") { print "an unclosed quote"; exit }
	cut_()
	if (!done) print "ok"
}
'

limit=16777216
input=$(head -c $((limit + 1)))
[ ${#input} -gt $limit ] && deny ""
# A string as it is; anything else (a command sent as an argument list) as its JSON text, since plutil's raw
# form of an array is only its length.
get() {
	case $(printf '%s' "$input" | plutil -type "$1" - 2>/dev/null) in
	string) printf '%s' "$input" | plutil -extract "$1" raw -o - - 2>/dev/null ;;
	'') ;;
	*) printf '%s' "$input" | plutil -extract "$1" json -o - - 2>/dev/null ;;
	esac
}
case $kind in
claude | codex) tool_key=tool_name command_key=tool_input.command ;;
copilot) tool_key=toolName command_key=toolArgs.command ;;
*) exit 0 ;;
esac
tool=$(get $tool_key)
command=$(get $command_key)
if [ -z "$command" ] && [ "$kind" = copilot ]; then
	# toolArgs can arrive as a JSON string.
	command=$(get toolArgs | plutil -extract command raw -o - - 2>/dev/null)
fi
# Codex's long-running shell names its command `cmd`.
if [ -z "$command" ] && [ "$kind" = codex ]; then
	command_key=tool_input.cmd
	command=$(get $command_key)
fi
if [ -z "$tool" ]; then
	# plutil refuses some valid JSON (deep nesting, \u0000, lone surrogates). Tool names have no escapes, so read
	# the name from the text; the command can't be trusted then, so any CLI rule refuses a call that has one.
	tool=$(printf '%s' "$input" | sed -n "s/.*\"$tool_key\"[[:space:]]*:[[:space:]]*\"\\([A-Za-z0-9_.:-]*\\)\".*/\\1/p" | head -n 1)
	[ -n "$tool" ] || deny ""
	case $input in *'"command"'* | *'"cmd"'*) [ -n "$lead" ] && deny "a command Coral couldn't read" lead ;; esac
	case $input in *'"command"'*) printf '%s\n' "$rules" | grep -Eq '^(cli|secret) ' && deny "" ;; esac
fi
tool=$(printf '%s' "$tool" | tr 'A-Z' 'a-z')

# A lead changes no file. Only listed tools go on (the MS2 audit): Coral's own, tools that read, another server's
# actions named for reading, and a shell command once `reads` finds it only reads. Everything else is refused.
if [ -n "$lead" ]; then
	case $tool in
	mcp__coral-terminal__*) ;;
	mcp__*)
		case ${tool##*__} in
		get_* | list_* | search_* | read_* | fetch_* | view_* | find_* | describe_* | show_*) ;;
		*) deny "$tool" lead ;;
		esac
		;;
	read | grep | glob | ls | webfetch | websearch | web_search | todowrite | todoread | update_plan | task | agent | \
		toolsearch | skill | askuserquestion | exitplanmode | enterplanmode | view | view_image | bashoutput | killshell | \
		list_mcp_resources | list_mcp_resource_templates | read_mcp_resource | bash | shell | local_shell | exec_command | \
		unified_exec | container.exec) ;;
	*) deny "$tool" lead ;;
	esac
	if [ -z "$command" ]; then
		case $tool in bash | shell | local_shell | exec_command | unified_exec | container.exec)
			deny "a command Coral couldn't read" lead ;;
		esac
	elif [ "$(printf '%s' "$input" | plutil -type "$command_key" - 2>/dev/null)" = array ]; then
		# An argument list runs as it is, no shell: a shell's -c script is read as shell text, any other list word by
		# word, never joined into text.
		count=$(printf '%s' "$input" | plutil -extract "$command_key" raw -o - - 2>/dev/null)
		case $count in '' | *[!0-9]*) deny "a command Coral couldn't read" lead ;; esac
		[ "$count" -ge 1 ] && [ "$count" -le 256 ] || deny "a command Coral couldn't read" lead
		soh=$(printf '\001')
		list=
		i=0
		while [ "$i" -lt "$count" ]; do
			[ "$(printf '%s' "$input" | plutil -type "$command_key.$i" - 2>/dev/null)" = string ] || deny "a command Coral couldn't read" lead
			word=$(printf '%s' "$input" | plutil -extract "$command_key.$i" raw -o - - 2>/dev/null)
			case $word in *"$soh"*) deny "a command Coral couldn't read" lead ;; esac
			[ "$i" = 0 ] && first=$word
			[ "$i" = 1 ] && flag=$word
			[ "$i" = 2 ] && script=$word
			list=$list${list:+$soh}$word
			i=$((i + 1))
		done
		case ${first##*/}:${flag-}:$count in
		bash:-c:3 | bash:-lc:3 | sh:-c:3 | zsh:-c:3 | zsh:-lc:3) why=$(printf '%s' "$script" | awk "$reads") ;;
		*) why=$(printf '%s' "$list" | awk -v argv=1 "$reads") ;;
		esac
		[ -n "$why" ] || why="a command Coral couldn't read"
		[ "$why" = ok ] || deny "$why" lead
	else
		why=$(printf '%s' "$command" | awk "$reads")
		[ -n "$why" ] || why="a command Coral couldn't read"
		[ "$why" = ok ] || deny "$why" lead
	fi
fi

kept=
while read -r verb value label; do
	[ "$verb" = keep ] && [ -n "$value" ] && case $tool in "$value"*) kept=1 ;; esac
done <<EOF
$rules
EOF
while read -r verb value label; do
	[ -n "$value" ] || continue
	case $verb in
	all) deny "$value" all ;;
	prefix) [ -z "$kept" ] && case $tool in "$value"*) deny "${label:-$value}" ;; esac ;;
	tool) [ "$tool" = "$value" ] && deny "${label:-$value}" ;;
	cli)
		case $value in *[!a-z0-9_-]*) continue ;; esac
		[ -n "$command" ] || continue
		# The name as a word anywhere in the command: "gh", "env gh", "bash -c 'gh'", "/opt/homebrew/bin/gh".
		if printf '%s\n' "$command" | grep -Eqi "(^|[^A-Za-z0-9_.-])$value(\$|[^A-Za-z0-9_.-])"; then
			deny "${label:-$value}"
		fi
		;;
	secret)
		case $value in *[!a-z0-9_]*) continue ;; esac
		[ -n "$command" ] || continue
		# The variable's name anywhere a shell or a program can use it: "$GEMINI_API_KEY", "${GEMINI_API_KEY}",
		# "process.env.GEMINI_API_KEY", "$GEMINI_API_KEY-x". Only letters, digits and _ continue a name.
		if printf '%s\n' "$command" | grep -Eqi "(^|[^A-Za-z0-9_])$value(\$|[^A-Za-z0-9_])"; then
			deny "${label:-$value}"
		fi
		;;
	esac
done <<EOF
$rules
EOF
exit 0

"""#

    /// The same guard as an OpenCode plugin, reading the same rules file.
    static let openCodePlugin = #"""
// Coral Terminal guard for OpenCode (I2): refuses what the user switched off for this one agent in Connections.
// Same rules file and lines as guard.sh ("<all|prefix|keep|tool|cli|secret> <match> [<label>]", names matched ignoring
// case), read on every call; the agent id comes from CORAL_GUARD_AGENT. No agent id or no rules file: every
// call goes on.
import { readFileSync } from "node:fs"

const agent = process.env.CORAL_GUARD_AGENT ?? ""
const rulesURL = /^[A-Za-z0-9-]+$/.test(agent) ? new URL(`../agents/${agent}/rules`, import.meta.url) : null

function rules() {
  if (!rulesURL) return []
  try {
    return readFileSync(rulesURL, "utf8").toLowerCase().split("\n").map((line) => line.trim().split(/\s+/))
      .filter((r) => r.length === 2 || r.length === 3)
  } catch {
    return []
  }
}

function blocked(tool, input) {
  const all = rules()
  const command = typeof input?.command === "string" ? input.command
    : input?.command === undefined ? "" : JSON.stringify(input.command)
  const kept = all.some(([verb, value]) => verb === "keep" && tool.startsWith(value))
  for (const [verb, value, label] of all) {
    const name = label && /^[a-z0-9_.-]+$/.test(label) ? label : value
    if (verb === "all") return { all: true }
    if (verb === "prefix" && !kept && tool.startsWith(value)) return name
    if (verb === "tool" && tool === value) return name
    if (verb === "cli" && /^[a-z0-9_-]+$/.test(value) && command &&
        new RegExp(`(^|[^A-Za-z0-9_.-])${value}($|[^A-Za-z0-9_.-])`, "im").test(command)) return name
    // A variable's name: only letters, digits and _ continue it ("process.env.KEY" and "$KEY-x" count).
    if (verb === "secret" && /^[a-z0-9_]+$/.test(value) && command &&
        new RegExp(`(^|[^A-Za-z0-9_])${value}($|[^A-Za-z0-9_])`, "im").test(command)) return name
  }
  return null
}

async function setup(ctx) {
  await ctx.tool.hook("execute.before", async (event) => {
    const name = blocked(String(event.tool ?? "").toLowerCase(), event.input)
    if (name?.all) {
      throw new Error("Blocked by Coral: Coral Terminal can't read the company's settings, so every call is off " +
        "until they're fixed. Don't try another way; tell the user.")
    }
    if (name) {
      throw new Error(`Blocked by Coral: ${name} is turned off for this agent in Coral Terminal. ` +
        "Don't try another way; tell the user it's off.")
    }
  })
}

export default { id: "coral-guard", setup }

"""#

    /// pi's guard as its extension (`piGuardTemplate`), reading the rules from `guardFolder`.
    static func piGuard(guardFolder: String) -> String {
        piGuardTemplate.replacingOccurrences(of: piFolderPlaceholder, with: GuardQuote.json(guardFolder))
    }

    /// Stands for the guard folder's path in `piGuardTemplate`, put in as a JSON string literal.
    static let piFolderPlaceholder = "\"__CORAL_GUARD__\""

    /// The guard as a pi extension (pi 1.10, `pi.on("tool_call")`), loaded with `pi -e` on each start, never put in
    /// pi's own folder. pi asks before nothing, so besides the switches (the same rules file and lines as guard.sh) it
    /// stops before risky actions (`risky`) until the person says yes: in pi's own dialog, and on Coral's card when
    /// Coral's hooks are on (the `coral.pi.ask` function `AgentHooks.piExtension` sets). The first answer wins; no
    /// one to ask (no dialog, no card) is a no. Tested with node (`PiGuardTests`).
    static let piGuardTemplate = #"""
// Coral Terminal guard for pi: refuses what the user switched off for this agent in Connections, and stops before
// risky actions until the person says yes. Loaded by Coral with `pi -e` for each start; never in pi's own folder.
// Rules: the same file and lines as guard.sh ("<all|prefix|keep|tool|cli|secret> <match> [<label>]"), read on every
// call; the agent id comes from CORAL_GUARD_AGENT. No agent id or no rules file: only the risky check runs.
// While the agent leads a mission (its `lead` file), guard.sh itself decides each call, by its own lead rules.
import { execFile } from "node:child_process"
import { closeSync, constants, existsSync, futimesSync, lstatSync, mkdirSync, openSync, readFileSync, realpathSync } from "node:fs"
import { homedir } from "node:os"
import { basename, dirname, isAbsolute, join, relative, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const GUARD = "__CORAL_GUARD__"
const agent = process.env.CORAL_GUARD_AGENT ?? ""
const own = /^[A-Za-z0-9-]+$/.test(agent) ? `${GUARD}/agents/${agent}` : null
const rulesPath = own ? `${own}/rules` : null

// Coral's proof that this agent runs its guard, as guard.sh leaves it (`seen`): a pi typed in a tab may then lead.
// Coral reads it as fresh for 120 s, so once every 30 s is enough.
let seenAt = 0
function markSeen() {
  if (!own || Date.now() - seenAt < 30000) return
  seenAt = Date.now()
  if (!existsSync(own)) try { mkdirSync(own, { mode: 0o700 }) } catch {}
  try {
    const fd = openSync(`${own}/seen`, constants.O_WRONLY | constants.O_CREAT | constants.O_NOFOLLOW, 0o600)
    try { futimesSync(fd, new Date(), new Date()) } finally { closeSync(fd) }
  } catch {}
}

// A call as guard.sh's lead check reads it, by Claude Code's names: pi's find is its glob, and Coral's own server keeps
// its "-" (pi names it coral_terminal). Only a shell command goes along; the lead check needs nothing else.
export function leadCall(tool, input) {
  const name = tool === "find" ? "glob"
    : tool.startsWith("mcp__coral_terminal__") ? "mcp__coral-terminal__" + tool.slice("mcp__coral_terminal__".length) : tool
  const command = tool === "bash" ? (typeof input?.command === "string" ? input.command : "") : undefined
  return { tool_name: name, tool_input: command === undefined ? {} : { command } }
}

// What a lead may call at all: pi's built-ins that read, bash (guard.sh reads the command) and MCP tools (guard.sh's
// rules by name). Never another name from guard.sh's list, which is Claude Code's and Codex's: in pi a "task" or
// "agent" is some extension's tool, which may write.
const LEAD_TOOLS = new Set(["read", "grep", "find", "ls", "bash"])
export const leadMayCall = (tool) => LEAD_TOOLS.has(tool) || /^mcp__[a-z0-9_]+__[a-z0-9_]+$/.test(tool)

// While this agent leads a mission: guard.sh's answer for the call (the same rules as Claude Code's and Codex's: edit
// tools refused, a shell command only when it only reads). The reason to refuse it, or null. Anything that goes
// wrong refuses it.
function leadRefusal(tool, input) {
  if (!own || !existsSync(`${own}/lead`)) return Promise.resolve(null)
  const cantCheck = "Blocked by Coral: you lead a mission, and Coral couldn't check this call. Put the change in a step of your plan."
  if (!leadMayCall(tool)) {
    return Promise.resolve(`Blocked by Coral: you lead a mission, so you change no files yourself (${tool.replace(/[^a-z0-9_.:-]/g, "").slice(0, 80) || "this call"}). ` +
      "Put the change in a step of your plan, and start the step. Shell commands that only read still work: git status, log, diff and show, ls, cat, head, grep, rg, find.")
  }
  return new Promise((resolve) => {
    let child
    try {
      child = execFile("/bin/sh", [`${GUARD}/guard.sh`, "claude"], { timeout: 30000, maxBuffer: 1 << 16 }, (error, stdout) => {
        if (error) return resolve(cantCheck)
        const out = String(stdout).trim()
        if (!out) return resolve(null)
        try {
          const answer = JSON.parse(out)?.hookSpecificOutput
          resolve(answer?.permissionDecision === "deny" && typeof answer.permissionDecisionReason === "string"
            ? answer.permissionDecisionReason : cantCheck)
        } catch {
          resolve(cantCheck)
        }
      })
    } catch {
      return resolve(cantCheck)
    }
    child.stdin.on("error", () => {})
    child.stdin.end(JSON.stringify(leadCall(tool, input)))
  })
}

// A mission step's brief (guard.sh's SessionStart answer), which Coral writes for this agent: the context it adds.
export function brief() {
  if (!own) return null
  try {
    const path = `${own}/brief.json`
    const info = lstatSync(path)
    if (!info.isFile() || info.size > 65536) return null
    const text = JSON.parse(readFileSync(path, "utf8"))?.hookSpecificOutput?.additionalContext
    return typeof text === "string" && text ? text : null
  } catch {
    return null
  }
}

export function rules() {
  if (!rulesPath) return []
  try {
    return readFileSync(rulesPath, "utf8").toLowerCase().split("\n").map((line) => line.trim().split(/\s+/))
      .filter((r) => r.length === 2 || r.length === 3)
  } catch {
    return []
  }
}

// pi's MCP tool names (pi-mcp `createMcpToolName`): every character outside [A-Za-z0-9_] becomes "_", and a name
// longer than 64 is cut to 55 and given "_" and a hash. Rules and tool names are compared that way.
const piName = (name) => name.replace(/[^a-z0-9_]/g, "_")

export function blocked(tool, input, all = rules()) {
  tool = piName(tool)
  const command = typeof input?.command === "string" ? input.command
    : input?.command === undefined ? "" : JSON.stringify(input.command)
  const kept = all.some(([verb, value]) => verb === "keep" && tool.startsWith(piName(value)))
  for (const [verb, value, label] of all) {
    const name = label && /^[a-z0-9_.-]+$/.test(label) ? label : value
    if (verb === "all") return { all: true }
    if (verb === "prefix" && !kept && tool.startsWith(piName(value))) return name
    if (verb === "tool" && (tool === piName(value) ||
        (piName(value).length > 64 && tool.length === 64 && tool.startsWith(piName(value).slice(0, 55) + "_")))) return name
    if (verb === "cli" && /^[a-z0-9_-]+$/.test(value) && command &&
        new RegExp(`(^|[^A-Za-z0-9_.-])${value}($|[^A-Za-z0-9_.-])`, "im").test(command)) return name
    if (verb === "secret" && /^[a-z0-9_]+$/.test(value) && command &&
        new RegExp(`(^|[^A-Za-z0-9_])${value}($|[^A-Za-z0-9_])`, "im").test(command)) return name
  }
  return null
}

// Shell commands that can lose work, reach past the project or run code from the internet. A list can miss things:
// it is a second line behind Coral's switches, not a sandbox. Each pattern stays inside one command (no ; & | past
// it), and a program may be named by its path (/bin/rm).
const START = String.raw`(^|[\s;&|(\x60/])`
const ARGS = String.raw`([^\s;&|]+\s+)*`
const GIT = String.raw`\bgit(\s+(-[Cc]\s+[^\s;&|]+|--?[A-Za-z][\w-]*(=[^\s;&|]+)?))*\s+`
const RISKY = [
  [new RegExp(START + String.raw`(sudo|doas)(\s|$)`), "sudo"],
  [new RegExp(START + String.raw`rm\s+` + ARGS + String.raw`-(-recursive|[A-Za-z]*[rR][A-Za-z]*)(\s|$)`), "rm -rf"],
  [new RegExp(GIT + String.raw`push\b`), "git push"],
  [new RegExp(GIT + String.raw`reset\b[^;&|\n]*--hard\b`), "git reset --hard"],
  [new RegExp(GIT + String.raw`clean\b[^;&|\n]*\s(-[A-Za-z]*f|--force\b)`), "git clean -f"],
  [new RegExp(GIT + String.raw`branch\b[^;&|\n]*\s(-D\b|--delete\b[^;&|\n]*--force\b|--force\b[^;&|\n]*--delete\b)`), "git branch -D"],
  [/\b(curl|wget)\b[^;&\n]*\|\s*(sudo\s+)?((ba|z|da|k)?sh|python3?|node|ruby|perl)\b/, "a script from the internet"],
  [/\b(mkfs|newfs_\w+)\b|\bdiskutil\s+(erase|partition|zero)|\bdd\s[^;&|\n]*\bof=/, "a disk command"],
  [new RegExp(String.raw`\b(chmod|chown)\s+` + ARGS + String.raw`-[A-Za-z]*R`), "a recursive chmod"],
  [/\b(npm|pnpm|yarn|cargo|gem|twine)\s+publish\b/, "a publish"],
  [/\b(drop\s+(table|database|schema)|truncate\s+table)\b/i, "dropping data"],
]

// A path as pi itself reads it (`resolveToCwd`): one leading "@" dropped, a file:// URL and "~" turned into paths.
export function normalize(path, cwd) {
  if (typeof path !== "string" || !path) return null
  let p = path.startsWith("@") ? path.slice(1) : path
  if (p.startsWith("file://")) {
    try { p = fileURLToPath(p) } catch { return null }
  }
  if (p === "~" || p.startsWith("~/")) p = homedir() + p.slice(1)
  p = p.replace(/^\$\{?HOME\}?(?=\/|$)/, homedir())
  return resolve(cwd, p)
}

// `path` with symlinks followed as far as it exists (a link in the project can point out of it).
function real(path) {
  let head = path
  const rest = []
  for (let i = 0; i < 256; i++) {
    try {
      return join(realpathSync(head), ...rest.reverse())
    } catch {
      const up = dirname(head)
      if (up === head) return path
      rest.push(basename(head))
      head = up
    }
  }
  return path
}

function outside(path, cwd) {
  const normal = normalize(path, cwd)
  if (!normal) return false
  const full = real(normal)
  cwd = real(cwd)
  const rel = relative(cwd, full)
  return rel === ".." || rel.startsWith("../") || isAbsolute(rel)
}

// Why `tool` with `input` needs a yes, in a few words; null when it runs as it is.
export function risky(tool, input, cwd) {
  if (tool === "bash") {
    const command = typeof input?.command === "string" ? input.command : ""
    // Every reason, so a second risky part of a long command is named too.
    const whys = RISKY.filter(([pattern]) => pattern.test(command)).map(([, why]) => why)
    if (whys.length) return [...new Set(whys)].join(", ")
    // A redirect (>, >>, 2>, &>) into a file past the project. Not a copy of a descriptor (2>&1), the terminal or a
    // standard stream, the temp folders, or a variable other than HOME.
    for (const m of command.matchAll(/(?:^|[^<>])(?:\d+|&)?>>?(?!&)\s*("[^"]+"|'[^']+'|[^\s;&|<>]+)/g)) {
      const target = m[1].replace(/^["']|["']$/g, "")
      if (/^\/(dev\/(null|stdout|stderr|tty|fd\/\d+)$|tmp\/|private\/tmp\/|var\/folders\/)/.test(target)) continue
      if (target.startsWith("$") && !/^\$\{?HOME\}?(\/|$)/.test(target)) continue
      if (outside(target, cwd)) return "a write outside the project"
    }
    return null
  }
  if ((tool === "write" || tool === "edit") && outside(input?.path, cwd)) return "a write outside the project"
  return null
}

// The call as Claude Code names it, for Coral's card: its Bash, Write and MultiEdit cards show it, every edit.
function cardCall(tool, input, cwd) {
  const file = normalize(input?.path, cwd) ?? String(input?.path ?? "")
  if (tool === "bash") return { tool_name: "Bash", tool_input: { command: String(input?.command ?? "") } }
  if (tool === "write") return { tool_name: "Write", tool_input: { file_path: file, content: String(input?.content ?? "") } }
  if (tool === "edit") {
    const edits = Array.isArray(input?.edits) ? input.edits : []
    return { tool_name: "MultiEdit", tool_input: { file_path: file,
      edits: edits.map((e) => ({ old_string: String(e?.oldText ?? ""), new_string: String(e?.newText ?? "") })) } }
  }
  return { tool_name: tool, tool_input: input ?? {} }
}

// The call in pi's dialog: runs of spaces and new lines as one space, and a long one as its start and its end, so a
// risky part can't hide past the cut.
function summary(tool, input) {
  const text = (tool === "bash" ? String(input?.command ?? "") : `${tool} ${String(input?.path ?? "")}`).replace(/\s+/g, " ")
  return text.length > 400 ? `${text.slice(0, 200)} … (${text.length - 380} more) … ${text.slice(-180)}` : text
}

// pi's own session id, so the tab can reopen it; nil when pi doesn't say.
function sessionID(ctx) {
  try {
    const id = ctx.sessionManager?.getSessionId?.()
    return typeof id === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(id) ? id : undefined
  } catch {
    return undefined
  }
}

// The person's yes or no, from pi's dialog or Coral's card, whichever comes first. With no dialog (pi -p, json or
// rpc), a card Coral didn't answer is a no; no one to ask at all is a no. pi stopping the turn calls off both.
async function ask(ctx, event, why) {
  const stop = new AbortController()
  const off = () => stop.abort()
  ctx.signal?.addEventListener?.("abort", off, { once: true })
  const card = globalThis[Symbol.for("coral.pi.ask")]
  const pending = new Promise(() => {})
  const waits = []
  if (typeof card === "function") {
    waits.push(Promise.resolve(card({ ...cardCall(event.toolName, event.input, ctx.cwd ?? process.cwd()),
      tool_use_id: event.toolCallId, cwd: ctx.cwd, why, session_id: sessionID(ctx) }, stop.signal))
      .then((v) => (v === true || v === false ? v : ctx.hasUI ? pending : false))
      .catch(() => (ctx.hasUI ? pending : false)))
  }
  if (ctx.hasUI) {
    waits.push(ctx.ui.confirm(`Coral: allow ${why}?`, summary(event.toolName, event.input), { signal: stop.signal, blockedKind: "permission" })
      .then((v) => v === true).catch(() => false))
  }
  if (ctx.signal) waits.push(new Promise((r) => (ctx.signal.aborted ? r(false) : ctx.signal.addEventListener("abort", () => r(false), { once: true }))))
  if (waits.length === 0) return false
  try {
    return await Promise.race(waits)
  } finally {
    ctx.signal?.removeEventListener?.("abort", off)
    stop.abort()
  }
}

export default function (pi) {
  // A step's brief, as a section of pi's system prompt on every run: it holds past /compact, as Claude Code's comes
  // back. A section, never a forced prompt, which would drop the ones pi's own extensions add.
  pi.on("before_agent_start", (event) => {
    const text = brief()
    const sections = event.systemPromptOptions?.sections
    if (text && sections) sections["coral-brief"] = text
  })
  pi.on("tool_call", async (event, ctx) => {
    markSeen()
    const tool = String(event.toolName ?? "").toLowerCase()
    const name = blocked(tool, event.input)
    if (name?.all) {
      return { block: true, reason: "Blocked by Coral: Coral Terminal can't read the company's settings, so every call is off " +
        "until they're fixed. Don't try another way; tell the user." }
    }
    if (name) {
      return { block: true, reason: `Blocked by Coral: ${name} is turned off for this agent in Coral Terminal. ` +
        "Don't try another way; tell the user it's off." }
    }
    const lead = await leadRefusal(tool, event.input)
    if (lead) return { block: true, reason: lead }
    const why = risky(tool, event.input, ctx.cwd ?? process.cwd())
    if (!why) return
    if (await ask(ctx, event, why)) return
    return { block: true, reason: `The person said no to ${why} (Coral). Don't try another way; ask them what to do.` }
  })
}

"""#
}
