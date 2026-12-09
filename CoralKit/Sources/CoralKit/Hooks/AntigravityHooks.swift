import Foundation

/// Antigravity CLI (`agy`) hooks. Its payloads are camelCase and name their own event (`hookEventName`); they are
/// rewritten into the Claude Code shape on arrival, so the store, inbox, notes, rules and briefs handle them
/// unchanged, and replies go back in agy's shape. See terminal/docs/antigravity.md.
///
/// - `SessionStart` → `SessionStart`; `PreInvocation` #0 (each turn's first model call) → `UserPromptSubmit` with
///   `lastUserInput`; later `PreInvocation`s → `AntigravityStep`, a point mid-turn where notes ride in.
/// - `PreToolUse` / `PostToolUse` keep their names (`PostToolUseFailure` when `error` is set), with `toolCall.id`
///   as `tool_use_id` and the tool under its Claude Code name where there is one (`run_command` → `Bash`), so
///   cards and Coral's rules read it as they read Claude's. `ask_question` becomes a Codex `request_user_input`
///   question: Coral holds it and denies the call with the answer.
/// - `Stop` → `Stop`, `Interrupt` (`USER_CANCELED`) or `StopFailure` (`ERROR`).
/// - agy shows its own permission prompt with no hook: the notch app reads it from agy's log; Coral Terminal sees it on screen.
public enum AntigravityHooks {
    /// Set on a converted `run_command` that leaves agy's sandbox.
    public static let bypassKey = "bypass_sandbox"

    /// The call leaves agy's sandbox: agy asks about that even when the command itself is allowed, so a Coral rule
    /// for the command never answers it.
    public static func bypassesSandbox(_ input: JSONValue?) -> Bool { input?[bypassKey]?.bool == true }

    /// The event a later `PreInvocation` becomes: notes go out on it (agy reads no `PostToolUse` reply).
    public static let stepEvent = "AntigravityStep"

    /// Claude Code's names for agy's tools, with the input keys renamed.
    public static func claudeTool(_ name: String, _ args: [String: JSONValue]) -> (String, JSONValue) {
        func pick(_ pairs: [(String, String)]) -> JSONValue {
            var out: [String: JSONValue] = [:]
            for (from, to) in pairs { if let v = args[from] { out[to] = v } }
            return .object(out)
        }
        // agy's file tools name their file `Path` or `TargetFile`.
        func withPath(_ input: JSONValue) -> JSONValue {
            guard case .object(var o) = input else { return input }
            if o["file_path"] == nil, let target = args["TargetFile"] { o["file_path"] = target }
            return .object(o)
        }
        switch name {
        case "run_command":
            // A run outside agy's sandbox says so on the card, and no Coral rule approves it (`bypassesSandbox`).
            guard case .object(var o) = pick([("CommandLine", "command"), ("toolSummary", "description")]) else {
                return ("Bash", .object([:]))
            }
            if args["BypassSandbox"]?.bool == true {
                o[bypassKey] = .bool(true)
                o["description"] = .string("Runs outside Antigravity's sandbox"
                                           + (o["description"]?.string.map { ": " + $0 } ?? ""))
            }
            return ("Bash", .object(o))
        case "write_file", "create_file", "write_to_file":
            return ("Write", withPath(pick([("Path", "file_path"), ("Content", "content")])))
        case "edit_file", "replace_file_content", "multi_replace_file_content":
            return ("Edit", withPath(pick([("Path", "file_path"), ("Target", "old_string"), ("Replacement", "new_string")])))
        case "read_file", "view_file":
            return ("Read", withPath(pick([("Path", "file_path")])))
        case "ask_question":
            return ("request_user_input", .object(["questions": .array(questions(args))]))
        default:
            return (name, .object(args))
        }
    }

    /// `ask_question`'s questions (`{question, options: [String], is_multi_select}`) in Codex's shape, each with
    /// an id. A multi-select question keeps its options; the answer comes back as one line.
    public static func questions(_ args: [String: JSONValue]) -> [JSONValue] {
        (args["questions"]?.array ?? []).enumerated().compactMap { i, q in
            guard let text = q["question"]?.string, !text.isEmpty else { return nil }
            let options = (q["options"]?.array ?? []).compactMap { o -> JSONValue? in
                if let label = o.string { return .object(["label": .string(label)]) }
                if let label = o["label"]?.string { return .object(["label": .string(label)]) }
                return nil
            }
            return .object(["id": .string("q\(i + 1)"), "question": .string(text), "options": .array(options)])
        }
    }

    /// The Claude Code shaped payload for an agy hook's stdin.
    public static func normalize(_ raw: JSONValue) -> JSONValue {
        var out: [String: JSONValue] = [:]
        let conversation = raw["conversationId"]?.string
        let root = raw["rootConversationId"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? conversation
        // A subagent's conversation reports under its root session; its own turn starts and ends aren't the
        // session's.
        let isSubagent = root != nil && conversation != nil && root != conversation
        out["session_id"] = root.map(JSONValue.string)
        if let cwd = raw["cwd"]?.string, !cwd.isEmpty {
            out["cwd"] = .string(cwd)
        } else if let first = raw["workspacePaths"]?.array?.first?.string {
            out["cwd"] = .string(first)
        }
        if var path = raw["transcriptPath"]?.string, !path.isEmpty {
            if isSubagent, let conversation, let root { path = path.replacingOccurrences(of: conversation, with: root) }
            out["transcript_path"] = .string(path)
        }
        let event = raw["hookEventName"]?.string
        let name: String?
        switch event {
        case "SessionStart":
            name = isSubagent ? nil : "SessionStart"
            out["source"] = .string("startup")
        case "PreInvocation":
            // A subagent's model calls aren't the session's: notes wait for the root's next one.
            if isSubagent {
                name = nil
            } else if case .number(0)? = raw["invocationNum"] {
                name = "UserPromptSubmit"
                out["prompt"] = raw["lastUserInput"]
            } else {
                name = stepEvent
            }
        case "PreToolUse", "PostToolUse":
            let call = raw["toolCall"]
            var args: [String: JSONValue] = [:]
            if case .object(let o)? = call?["args"] { args = o }
            let (tool, input) = claudeTool(call?["name"]?.string ?? "", args)
            out["tool_name"] = .string(tool)
            out["tool_input"] = input
            out["tool_use_id"] = call?["id"]
            if event == "PostToolUse", let error = raw["error"]?.string, !error.isEmpty {
                name = "PostToolUseFailure"
                out["error"] = .string(error)
            } else {
                name = event
            }
        case "Stop":
            switch raw["terminationReason"]?.string {
            case "USER_CANCELED": name = isSubagent ? nil : "Interrupt"
            case "ERROR":
                name = isSubagent ? nil : "StopFailure"
                out["error_details"] = raw["error"]
            default: name = isSubagent ? nil : "Stop"
            }
        default:
            name = nil
        }
        // An event Coral doesn't follow keeps a name nothing reads, so it updates no state.
        out["hook_event_name"] = .string(name ?? "Antigravity" + (event ?? ""))
        return .object(out)
    }

    /// A Claude Code shaped reply in agy's shape, for the agy event `event` (its own name, before `normalize`):
    /// - added context (memory, a brief, notes) → `injectSteps` with one system message, on `SessionStart` and
    ///   `PreInvocation` (the only events that take it);
    /// - a `PreToolUse` deny → `{"decision":"deny","reason":…}`, an allow → `{"decision":"auto_approve"}`;
    /// - a `Stop` block → `{"decision":"continue","reason":…}`.
    /// Anything else → nil (agy's own policy decides).
    public static func reply(_ data: Data?, event: String?) -> Data? {
        guard let data, !data.isEmpty,
              case .object(let top)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        let inner = top["hookSpecificOutput"]
        var out: [String: JSONValue] = [:]
        switch event {
        case "SessionStart", "PreInvocation":
            guard let context = inner?["additionalContext"]?.string, !context.isEmpty else { return nil }
            out["injectSteps"] = .array([.object(["systemMessage": .object(["systemMessage": .string(context)])])])
        case "PreToolUse":
            let decision = inner?["permissionDecision"]?.string ?? inner?["decision"]?["behavior"]?.string
            switch decision {
            case "deny":
                out["decision"] = .string("deny")
                let reason = inner?["permissionDecisionReason"]?.string ?? inner?["decision"]?["message"]?.string
                if let reason, !reason.isEmpty { out["reason"] = .string(reason) }
            case "allow":
                out["decision"] = .string("auto_approve")
            default:
                return nil
            }
        case "Stop":
            guard top["decision"]?.string == "block", let reason = top["reason"]?.string, !reason.isEmpty else { return nil }
            out = ["decision": .string("continue"), "reason": .string(reason)]
        default:
            return nil
        }
        return try? sortedEncoder.encode(JSONValue.object(out))
    }

    private static var sortedEncoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    // MARK: The hooks file

    /// The key Coral owns in `~/.gemini/config/hooks.json`, shared by Coral for the notch and Coral Terminal: one
    /// `coral-hook` reaches both, so one entry serves both.
    public static let key = "coral"

    /// Coral's events and their timeouts in seconds. `PreToolUse` holds `ask_question` until it's answered (agy fails
    /// a hook that times out, which lets the call through). `PreInvocation` carries the prompt and notes.
    public static let events: [(name: String, timeout: Int, matcher: Bool)] = [
        ("SessionStart", 10, false), ("PreInvocation", 10, false), ("PreToolUse", 86_400, true),
        ("PostToolUse", 10, true), ("Stop", 10, false),
    ]

    /// Coral's entry, running `command` for every event: tool events in one `matcher: "*"` group, the others as a
    /// flat list of handlers.
    public static func entry(command: String) -> [String: Any] {
        var out: [String: Any] = [:]
        for event in events {
            let handler: [String: Any] = ["type": "command", "command": command, "timeout": event.timeout]
            out[event.name] = event.matcher ? [["matcher": "*", "hooks": [handler]] as [String: Any]] : [handler]
        }
        return out
    }

    /// Every `command` in an event's value, flat or inside matcher groups.
    public static func commands(in value: Any?) -> [String] {
        (value as? [Any] ?? []).flatMap { item -> [String] in
            guard let dict = item as? [String: Any] else { return [] }
            if let hooks = dict["hooks"] as? [Any] { return hooks.compactMap { ($0 as? [String: Any])?["command"] as? String } }
            return (dict["command"] as? String).map { [$0] } ?? []
        }
    }

    /// The hooks file's bytes with Coral's entry set to run `command`, every other key kept. `file` nil: a new file.
    /// Nil when `file` isn't a JSON object (left alone: it's the user's to fix).
    public static func merged(_ file: Data?, command: String) -> Data? {
        var object: [String: Any] = [:]
        if let file, !file.isEmpty {
            guard let parsed = (try? JSONSerialization.jsonObject(with: file)) as? [String: Any] else { return nil }
            object = parsed
        }
        object[key] = entry(command: command)
        return encoded(object)
    }

    /// The hooks file's bytes without Coral's entry; an empty `Data` when nothing else is left (the file can go). Nil
    /// when the file isn't a JSON object or has no entry.
    public static func removed(_ file: Data) -> Data? {
        guard var object = (try? JSONSerialization.jsonObject(with: file)) as? [String: Any], object[key] != nil
        else { return nil }
        object[key] = nil
        return object.isEmpty ? Data() : encoded(object)
    }

    /// Every command Coral's entry in the parsed file runs.
    public static func entryCommands(_ file: [String: Any]?) -> [String] {
        guard let entry = file?[key] as? [String: Any] else { return [] }
        return entry.values.flatMap { commands(in: $0) }
    }

    /// Coral's entry exactly as a Coral app writes it, for whichever app's coral-hook it names (either Coral app's,
    /// unchanged since): another Coral may put its own in its place. One the user changed doesn't count.
    public static func isAppEntry(_ file: [String: Any]?) -> Bool {
        guard let entry = file?[key] as? [String: Any], let command = entryCommands(file).first,
              command.contains("coral-hook\" --agent antigravity") else { return false }
        return NSDictionary(dictionary: entry).isEqual(to: Self.entry(command: command))
    }

    private static func encoded(_ object: [String: Any]) -> Data? {
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return data + Data("\n".utf8)
    }

    /// The parsed hooks file has Coral's entry, and every event runs coral-hook for Antigravity.
    public static func hasEntry(_ file: [String: Any]?) -> Bool {
        guard let entry = file?[key] as? [String: Any] else { return false }
        return events.allSatisfy { event in commands(in: entry[event.name]).contains { $0.contains("--agent antigravity") } }
    }
}
