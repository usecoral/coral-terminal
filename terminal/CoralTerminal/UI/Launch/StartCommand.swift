import Foundation
import TerminalKit

/// How one agent starts: what `exec` runs, where the task goes, and what is exported first. The task itself is
/// never part of it; the start script adds it as one word.
struct StartCommand: Equatable, Sendable {
    /// Words before the task, unquoted: what `exec` runs. Starts with "/usr/bin/env" when variables are hidden
    /// (`PermissionLaunch.command`), else with the executable path.
    var words: [String]
    /// The flag the task goes after (Copilot "-i", OpenCode "--prompt"), or nil: the task is the last word.
    var promptFlag: String?
    /// Exported before exec: `PermissionLaunch.environment`, plus OpenCode's model merged in.
    var environment: [String: String]
    /// Claude Code: the session id Coral picked (lowercased UUID). Any agent resuming: the session it resumes.
    var sessionID: String?

    /// `id` when it can be a resume argument: an id hooks would report (letters, digits, "-" and "_"), not starting
    /// with "-", so neither the shell nor the agent reads more into it. Nil otherwise.
    static func resumable(_ id: String?) -> String? {
        guard let id, AgentSessionEvent.isValidID(id), !id.hasPrefix("-") else { return nil }
        return id
    }

    /// OpenCode reads its inline config from this variable.
    static let openCodeConfigVariable = "OPENCODE_CONFIG_CONTENT"
    /// Only a standalone OpenCode TUI reads the inline config.
    static let openCodeStandalone = "--standalone"

    /// The start for `kind` (never a Terminal tab): the executable, then the launch's arguments (right after the
    /// executable, as `PermissionLaunch` asks), then the kind's own flags. `model` that isn't a safe id is
    /// dropped (Default). `sessionID` (Claude Code only) is used when it is a UUID, else a fresh one is picked.
    /// `readDirs` (Claude Code only): folders outside the project it may read without asking, such as a hand off's
    /// history (T5.14); `--add-dir` takes several, so `--session-id` after it ends the list. `resume`: the agent's own
    /// session id to open again (Reopen, T4.3), in the agent's own way (`claude --resume`, `codex resume`, `copilot
    /// --resume`, `opencode --session`); an id hooks wouldn't report, or one starting with "-", starts fresh instead.
    static func make(kind: AgentKind, executable: URL, launch: PermissionLaunch, model: String?,
                     sessionID: String? = nil, readDirs: [String] = [], resume: String? = nil) -> StartCommand {
        precondition(kind != .shell, "A Terminal tab starts no agent")
        let model = model.flatMap { AgentModelLists.isSafeID($0) ? $0 : nil }
        let resume = resume.flatMap(Self.resumable)
        var argv = [executable.path] + launch.arguments
        var environment = launch.environment
        var promptFlag: String?
        var session: String?

        switch kind {
        case .claudeCode:
            if !readDirs.isEmpty { argv += ["--add-dir"] + readDirs }
            if let resume {
                session = resume
                argv += ["--resume", resume]
            } else {
                let id = (sessionID.flatMap { UUID(uuidString: $0) } ?? UUID()).uuidString.lowercased()
                session = id
                argv += ["--session-id", id]
            }
            if let model { argv += ["--model", model] }
        case .codex:
            if let model { argv += ["-m", model] }
            // A subcommand, last: the options before it still hold for the resumed run.
            if let resume {
                session = resume
                argv += ["resume", resume]
            }
        case .copilot:
            if let model { argv += ["--model", model] }
            if let resume {
                session = resume
                argv.append("--resume=\(resume)")
            }
            promptFlag = "-i"
        case .openCode:
            if let resume {
                session = resume
                argv += ["--session", resume]
            }
            // Exactly one, where the launch put it (else at the end).
            if let first = argv.firstIndex(of: openCodeStandalone) {
                argv = argv.enumerated().filter { $0.element != openCodeStandalone || $0.offset == first }.map(\.element)
            } else {
                argv.append(openCodeStandalone)
            }
            if let model {
                environment[openCodeConfigVariable] = openCodeConfig(environment[openCodeConfigVariable], model: model)
            }
            promptFlag = "--prompt"
        case .antigravity:
            if let model { argv += ["--model", model] }
            if let resume {
                session = resume
                argv += ["--conversation", resume]
            }
            promptFlag = "-i"
        case .pi:
            // "provider/id" ids: `isSafeID` keeps a "/" as for OpenCode. The task is the last word, as for Codex.
            if let model { argv += ["--model", model] }
            // `--session-id` opens the folder's session with that id, or starts it when pi never wrote it (a tab closed
            // before its first prompt); `--session` would fail on that, or ask to fork one from another folder.
            if let resume {
                session = resume
                argv += ["--session-id", resume]
            } else {
                // Coral picks the id, as for Claude Code, so Chat finds the session's file from the start.
                let id = (sessionID.flatMap { UUID(uuidString: $0) } ?? UUID()).uuidString.lowercased()
                session = id
                argv += ["--session-id", id]
            }
        case .shell:
            break
        }

        return StartCommand(words: PermissionLaunch.command(argv, unsetting: launch.unsetVariables),
                            promptFlag: promptFlag,
                            environment: environment.filter { GuardNames.isVariableName($0.key) },
                            sessionID: session)
    }

    /// `config` (OpenCode's inline JSON, or nil) with its "model" set: compact, sorted keys. A config that isn't a
    /// JSON object is kept as it is: its plugin and permissions matter more than the model.
    static func openCodeConfig(_ config: String?, model: String) -> String {
        var object: [String: Any] = [:]
        if let config {
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any] else {
                return config
            }
            object = parsed
        }
        object["model"] = model
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return config ?? "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
