import CoralKit
import CoralParts
import Darwin
import Foundation

/// K14 · how Coral asks the person's own Claude Code one question for a mod (docs/39 section 18): headless, with no
/// tools, no hooks, no MCP server, no settings or CLAUDE.md, nothing saved as a session, in an empty folder of its own,
/// with a minimal environment. The mod's words go on stdin, never in argv, and nothing runs through a shell. Blocking:
/// call `run` off the main actor.
///
/// The flags are read from the installed CLI (Fact, 2026-11-16): Claude Code 2.1.312's `--help`, its `initialize` model
/// list (`haiku` is Haiku 5.5) and its binary (`CLAUDE_CODE_DISABLE_CLAUDE_MDS`, `CLAUDE_CODE_DISABLE_AUTO_MEMORY`).
/// Claude Code only (the user, 2026-11-16): Codex puts the person's `~/.codex/AGENTS.md` and skill lists in the model's
/// context whatever its flags (`codex debug prompt-input`, codex-cli 0.167.0), so a mod could have them repeated back.
nonisolated enum AgentAsk {
    /// What the card and the answer call the agent.
    static let agentName = "Claude"

    struct Limits: Sendable, Equatable {
        /// The prompt and the system text together, UTF-8.
        var inputBytes = 16 * 1024
        /// The answer handed back, UTF-8, cut at a character's edge.
        var answerBytes = 64 * 1024
        /// What the CLI may print at most; more ends it.
        var rawBytes = 1024 * 1024
        var seconds: Double = 60
    }

    /// Coral's own words for the model, always the same (never the mod's).
    static let instructions = "You answer one request from a small app inside Coral Terminal. You have no tools and see nothing but this text. Reply with the answer only."

    /// One run, made whole before it starts.
    struct Invocation: Sendable, Equatable {
        /// The real path of the CLI.
        var executable: String
        /// argv[0] included. Only Coral's words: never the mod's.
        var argv: [String]
        var environment: [String: String]
        var model: String?
        /// What goes on stdin: the mod's system text and prompt.
        var input: Data
    }

    // MARK: Arguments

    /// `claude -p` as asked: JSON out, the small model, no tool, no MCP server, no settings file (so no hook of the
    /// person's or Coral's), hooks off again by the settings Coral passes, no slash command, nothing saved, no Chrome,
    /// Coral's system prompt in place of Claude Code's.
    static func claudeArguments(model: String) -> [String] {
        ["claude", "-p", "--output-format", "json", "--model", model, "--tools", "",
         "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#, "--setting-sources", "",
         "--settings", #"{"disableAllHooks":true}"#, "--disable-slash-commands", "--no-session-persistence", "--no-chrome",
         "--system-prompt", instructions]
    }

    /// What goes on stdin: the mod's system text, then its prompt (Coral's own words are the system prompt).
    static func input(system: String?, prompt: String) -> Data {
        var parts: [String] = []
        if let system, !system.isEmpty { parts.append(system) }
        parts.append(prompt)
        return Data(parts.joined(separator: "\n\n").utf8)
    }

    // MARK: Environment

    /// The variables the child gets, and nothing else of Coral's: no `CLAUDE_CODE_*` a parent session left behind
    /// (`CLAUDE_CODE_CHILD_SESSION` would change what it saves), no socket of Coral's. `TMPDIR` is the ask's own folder.
    /// Claude Code's own config folder is passed only when Coral's environment names an absolute one.
    static func environment(home: String, path: [String], folder: String, inherited: [String: String]) -> [String: String] {
        var seen = Set<String>()
        let search = path.filter { $0.hasPrefix("/") && !$0.contains(":") && seen.insert($0).inserted }
        var environment: [String: String] = [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(),
            "PATH": search.isEmpty ? "/usr/bin:/bin:/usr/sbin:/sbin" : search.joined(separator: ":"),
            "LANG": "en_US.UTF-8", "TERM": "dumb", "NO_COLOR": "1", "TMPDIR": folder,
        ]
        environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
        environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        environment["DISABLE_AUTOUPDATER"] = "1"
        if let config = inherited["CLAUDE_CONFIG_DIR"], config.hasPrefix("/") { environment["CLAUDE_CONFIG_DIR"] = config }
        return environment
    }

    // MARK: Which model

    static let claudeSmallModel = "haiku"

    // MARK: The executable

    /// The CLI's real path when it may run: a regular executable file owned by the person or root, it and its folder
    /// writable by no one else. A version manager's shim is allowed: it runs in the ask's empty folder, so no project
    /// picks the version.
    static func runnable(_ path: String) -> String? {
        guard path.hasPrefix("/"), let real = RealPath.of(path) else { return nil }
        func safe(_ info: stat) -> Bool { (info.st_uid == getuid() || info.st_uid == 0) && info.st_mode & (S_IWGRP | S_IWOTH) == 0 }
        var info = stat(), folder = stat()
        guard stat(real, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, safe(info),
              stat((real as NSString).deletingLastPathComponent, &folder) == 0, safe(folder), access(real, X_OK) == 0 else { return nil }
        return real
    }

    // MARK: Running

    enum Failure: Error, Equatable, Sendable {
        /// Said to the mod as is.
        case said(String)
        case timedOut
        case cancelled
    }

    struct Reply: Sendable, Equatable {
        var text: String
        var cut: Bool
        /// What the CLI printed, in bytes, before it was read.
        var raw: Int
    }

    /// Makes the ask's own folder (0700, in the system's temporary folder), runs the CLI there with the mod's words on
    /// stdin, stops its whole process group at the time limit or when `cancel` fires, and removes the folder after.
    /// What a failure printed goes to `note` (for the mod's `.log` only), never to the mod.
    static func run(_ invocation: Invocation, limits: Limits, cancel: CommandSpawn.Cancel,
                    note: (String) -> Void = { _ in }) -> Result<Reply, Failure> {
        guard let folder = invocation.environment["TMPDIR"] else { return .failure(.said("Coral couldn't make a folder to ask in")) }
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var spawnLimits = CommandSpawn.Limits()
        spawnLimits.seconds = limits.seconds
        spawnLimits.outputBytes = limits.rawBytes
        spawnLimits.errorBytes = 4 * 1024
        spawnLimits.cancel = cancel
        guard let output = CommandSpawn.run(executable: invocation.executable, argv: invocation.argv, directory: folder,
                                            environment: invocation.environment, input: invocation.input, limits: spawnLimits) else {
            return .failure(.said("\(agentName) couldn't be started"))
        }
        let name = agentName
        switch output.end {
        case .cancelled: return .failure(.cancelled)
        case .timedOut: return .failure(.timedOut)
        case .tooLarge: return .failure(.said("\(name)'s answer was larger than \(limits.rawBytes / 1024) KB"))
        case .signaled:
            note("\(name) ended on a signal")
            return .failure(.said("\(name) couldn't answer"))
        case .exited(let status):
            let errors = String(decoding: output.stderr, as: UTF8.self)
            switch answer(stdout: output.stdout, status: status) {
            case .success(let text):
                let (kept, cut) = clean(text, limit: limits.answerBytes)
                return .success(Reply(text: kept, cut: cut, raw: output.stdout.count))
            case .failure(let reason):
                let printed = ScreenReader.plain(errors).split(separator: "\n").suffix(3).joined(separator: " · ")
                note("\(name) couldn't answer (exit \(status)): \(reason)\(printed.isEmpty ? "" : " · " + printed)")
                return .failure(.said("\(name) couldn't answer"))
            }
        }
    }

    /// The answer in what Claude Code printed: its JSON `result`, unless it is an error. The reason for `.failure` is for
    /// the `.log`.
    static func answer(stdout: Data, status: Int32) -> Result<String, Failure> {
        guard let object = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else {
            return .failure(.said("its output was not Claude Code's JSON"))
        }
        let result = object["result"] as? String
        if object["is_error"] as? Bool == true || status != 0 || result == nil {
            return .failure(.said(PartFinding.plain(result ?? (object["subtype"] as? String) ?? "an error", limit: 200)))
        }
        return .success(result!)
    }

    /// Text only (escape sequences and controls out, but line breaks and tabs), at most `limit` bytes of UTF-8, cut at a
    /// character's edge.
    static func clean(_ text: String, limit: Int) -> (String, Bool) {
        let plain = ScreenReader.plain(text)
        guard plain.utf8.count > limit else { return (plain, false) }
        var kept = String.UnicodeScalarView(), size = 0
        for scalar in plain.unicodeScalars {
            let width = String(scalar).utf8.count
            guard size + width <= limit else { break }
            kept.append(scalar)
            size += width
        }
        return (String(kept), true)
    }

    /// The answer read as JSON for `parse: "json"`: the text, or the inside of one fenced block (```json … ```).
    static func json(_ text: String) -> JSONValue? {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```"), body.hasSuffix("```"), body.count >= 6 {
            body = String(body.dropFirst(3).dropLast(3))
            if let newline = body.firstIndex(of: "\n") { body = String(body[body.index(after: newline)...]) }
        }
        return try? JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
    }

    /// The ask's own folder: new, 0700, under `base`. Nil when it couldn't be made.
    static func makeFolder(in base: String) -> String? {
        let path = (base as NSString).appendingPathComponent("coral-ask-\(UUID().uuidString)")
        guard mkdir(path, 0o700) == 0 else { return nil }
        return RealPath.of(path)
    }
}
