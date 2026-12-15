import Foundation

// The agent face (T0.12 step 3): what an agent reads to know the state of every session in
// the fewest tokens. One line per session. The positional form (B) is the default:
//
//     41 c2 cc ask perm Bash "npm test" 3
//
// sequence, tab alias, agent, state, then for an ask: kind, tool, subject (JSON-quoted, at most 80 characters),
// number of options. The order is written once, in `coral-terminal help`, never repeated per line. The short-key JSON
// form (A, `--json`) is for scripts. A `secret` ask never carries a subject. Read only: nothing here answers anything.

public enum FaceAgent: String, Sendable {
    case claude = "cc", codex = "cx", opencode = "oc", copilot = "cp", grok = "gk", antigravity = "ag", pi = "pi", shell = "sh"

    /// The agent a session's foreground process is, from its executable name.
    public init(processName: String) {
        switch (processName as NSString).lastPathComponent.lowercased() {
        case "claude": self = .claude
        case "codex", "codex-aarch64-apple-darwin", "codex-x86_64-apple-darwin": self = .codex
        case "opencode": self = .opencode
        case "copilot": self = .copilot
        case "grok": self = .grok
        case "agy": self = .antigravity
        case "pi": self = .pi
        default: self = .shell
        }
    }

    /// From a fixture's or hook's own word for it.
    public init(name: String) {
        switch name.lowercased() {
        case "claude", "claude code": self = .claude
        case "codex": self = .codex
        case "opencode": self = .opencode
        case "copilot": self = .copilot
        case "grok": self = .grok
        case "antigravity", "agy": self = .antigravity
        case "pi": self = .pi
        default: self = .shell
        }
    }
}

public enum FaceState: String, Sendable {
    case run, idle, ask, done, err, gone
}

public enum FaceAskKind: String, Sendable {
    case perm, q, plan, form, net, secret
}

public struct FaceAsk: Sendable, Equatable {
    public var kind: FaceAskKind
    public var tool: String
    /// Nil for a secret ask, always.
    public var subject: String?
    public var options: Int

    public init(kind: FaceAskKind, tool: String, subject: String?, options: Int) {
        self.kind = kind
        self.tool = tool
        self.subject = kind == .secret ? nil : subject
        self.options = options
    }
}

public struct FaceLine: Sendable, Equatable {
    public var seq: UInt64
    public var alias: String
    public var agent: FaceAgent
    public var state: FaceState
    public var ask: FaceAsk?

    public init(seq: UInt64, alias: String, agent: FaceAgent, state: FaceState, ask: FaceAsk? = nil) {
        self.seq = seq
        self.alias = alias
        self.agent = agent
        self.state = state
        self.ask = state == .ask ? ask : nil
    }

    /// The most a subject keeps, in characters.
    public static let subjectLimit = 80

    /// Form B.
    public var positional: String {
        var words = ["\(seq)", alias, agent.rawValue, state.rawValue]
        if let ask {
            words += [ask.kind.rawValue, Self.bare(ask.tool), Self.quoted(ask.subject ?? ""), "\(ask.options)"]
        }
        return words.joined(separator: " ")
    }

    /// Form A.
    public var json: String {
        var fields = ["\"q\":\(seq)", "\"t\":\(Self.quoted(alias))", "\"a\":\"\(agent.rawValue)\"", "\"s\":\"\(state.rawValue)\""]
        if let ask {
            fields += ["\"k\":\"\(ask.kind.rawValue)\"", "\"n\":\(Self.quoted(ask.tool))"]
            if let subject = ask.subject { fields.append("\"c\":\(Self.quoted(subject))") }
            fields.append("\"o\":\(ask.options)")
        }
        return "{" + fields.joined(separator: ",") + "}"
    }

    /// A tool name as one word: anything that would split it, or that a terminal would act on (a control
    /// character, `isControl`), becomes `_`.
    static func bare(_ s: String) -> String {
        var out = ""
        for scalar in String(s.prefix(48)).unicodeScalars {
            out.unicodeScalars.append(Self.isControl(scalar) || scalar.properties.isWhitespace || scalar == "\"" ? "_" : scalar)
        }
        return out.isEmpty ? "-" : out
    }

    /// C0, DEL and C1: what a terminal reading the output could take as a command (U+009B is CSI to some).
    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// JSON-quoted, cut to `subjectLimit` characters, one line. Non-ASCII stays as UTF-8 (escapes cost tokens).
    static func quoted(_ s: String) -> String {
        let oneLine = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var cut = String(oneLine.prefix(subjectLimit))
        if oneLine.count > subjectLimit { cut += "…" }
        var out = "\""
        for scalar in cut.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\t": out += "\\t"
            case _ where Self.isControl(scalar): out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

/// What an agent's ask is about, from the payload its source holds (Claude Code's or Codex's hook stdin, or a Codex
/// app-server request). Nil for anything that isn't an ask.
public enum FaceAskSummary {
    /// From bytes: a payload, or coral-hook's envelope around one (what a held hook carries).
    public static func from(payload bytes: [UInt8]) -> FaceAsk? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any] else { return nil }
        if object["hook_event_name"] == nil, object["method"] == nil, let inner = object["payload"] as? [String: Any] {
            return from(payload: inner)
        }
        return from(payload: object)
    }

    public static func from(payload p: [String: Any]) -> FaceAsk? {
        if let method = p["method"] as? String { return codexRequest(method, p["params"] as? [String: Any] ?? [:]) }
        switch p["hook_event_name"] as? String {
        case "PermissionRequest":
            return permission(tool: p["tool_name"] as? String ?? "", input: p["tool_input"] as? [String: Any] ?? [:],
                              suggestions: (p["permission_suggestions"] as? [Any])?.count ?? 0)
        case "Elicitation":
            let schema = p["requested_schema"] as? [String: Any] ?? p["requestedSchema"] as? [String: Any] ?? [:]
            return form(tool: p["mcp_server_name"] as? String ?? "mcp", message: p["message"] as? String, schema: schema)
        default:
            return nil
        }
    }

    private static func permission(tool: String, input: [String: Any], suggestions: Int) -> FaceAsk {
        switch tool {
        case "AskUserQuestion":
            return question(tool: tool, questions: input["questions"] as? [[String: Any]] ?? [])
        case "ExitPlanMode":
            let plan = (input["plan"] as? String ?? "").split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces)) }
                .first { !$0.isEmpty }
            return FaceAsk(kind: .plan, tool: tool, subject: plan, options: 3)
        case "WebFetch", "WebSearch":
            return FaceAsk(kind: .net, tool: tool, subject: input["url"] as? String ?? input["query"] as? String, options: 3)
        default:
            // Only fields whose meaning is known: any other value could be a secret the tool was handed (a token
            // for a vault tool, say), and the face is read by other programs.
            let subject = Self.subjectKeys.lazy.compactMap { input[$0] as? String }.first
            return FaceAsk(kind: .perm, tool: tool, subject: subject, options: suggestions > 0 ? 3 : 2)
        }
    }

    /// The tool input fields a perm ask's subject may come from, in order.
    static let subjectKeys = ["command", "file_path", "notebook_path", "url", "pattern", "path", "query"]

    private static func question(tool: String, questions: [[String: Any]]) -> FaceAsk {
        let first = questions.first ?? [:]
        if first["isSecret"] as? Bool == true { return FaceAsk(kind: .secret, tool: tool, subject: nil, options: 0) }
        let options = (first["options"] as? [Any])?.count ?? 0
        return FaceAsk(kind: .q, tool: tool, subject: first["question"] as? String, options: options)
    }

    private static func form(tool: String, message: String?, schema: [String: Any]) -> FaceAsk {
        let properties = schema["properties"] as? [String: Any] ?? [:]
        let secretWords = ["password", "secret", "token", "apikey", "api_key", "api-key", "passphrase"]
        let secret = properties.contains { name, value in
            let field = value as? [String: Any] ?? [:]
            let words = [name, field["title"] as? String ?? "", field["description"] as? String ?? ""].joined(separator: " ")
                .lowercased()
            return field["format"] as? String == "password" || field["writeOnly"] as? Bool == true
                || secretWords.contains { words.contains($0) }
        }
        return FaceAsk(kind: secret ? .secret : .form, tool: tool, subject: message, options: properties.count)
    }

    private static func codexRequest(_ method: String, _ params: [String: Any]) -> FaceAsk? {
        let decisions = (params["availableDecisions"] as? [Any])?.count
        switch method {
        case "item/commandExecution/requestApproval":
            let command = params["command"] as? String ?? (params["command"] as? [String])?.joined(separator: " ")
            let network = params["kind"] as? String == "network"
            return FaceAsk(kind: network ? .net : .perm, tool: "exec", subject: command ?? params["reason"] as? String,
                           options: decisions ?? 3)
        case "item/fileChange/requestApproval":
            return FaceAsk(kind: .perm, tool: "apply_patch", subject: params["reason"] as? String, options: decisions ?? 3)
        case "item/permissions/requestApproval":
            let permissions = params["permissions"] as? [String: Any] ?? [:]
            let network = (permissions["network"] as? [String: Any])?["enabled"] as? Bool == true
            return FaceAsk(kind: network ? .net : .perm, tool: "permissions",
                           subject: params["reason"] as? String ?? params["cwd"] as? String, options: decisions ?? 3)
        case "item/tool/requestUserInput":
            return question(tool: "request_user_input", questions: params["questions"] as? [[String: Any]] ?? [])
        case "mcpServer/elicitation/request":
            return form(tool: params["serverName"] as? String ?? "mcp", message: params["message"] as? String,
                        schema: params["requestedSchema"] as? [String: Any] ?? [:])
        default:
            return nil
        }
    }
}

/// What a face asks the host (`Message.faceRequest`).
public struct FaceRequest: Sendable, Equatable {
    public var since: UInt64
    public var timeoutMs: UInt32
    /// Form A instead of B.
    public var json: Bool
    /// Each alias with its session id instead of the state lines.
    public var ids: Bool

    public init(since: UInt64, timeoutMs: UInt32, json: Bool = false, ids: Bool = false) {
        self.since = since
        self.timeoutMs = timeoutMs
        self.json = json
        self.ids = ids
    }
}
