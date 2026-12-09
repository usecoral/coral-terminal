import Foundation

/// What a permission card says for a tool call: shared by Coral.app's inbox and the server relay, so a request
/// reads the same on the phone whichever of them holds it.
public struct PermissionPrompt: Equatable, Sendable {
    /// "Allow this command?", "Allow edit to middleware.ts?"
    public var title: String
    /// Shown in the monospace block: the command, file path, URL, or compact input.
    public var detail: String?
    /// MCP and other tools: the whole input as indented JSON. `detail` is the compact form, cut for the Mac's
    /// cards; the phone gets this one, since it allows without the terminal beside it.
    public var wholeDetail: String?
    /// "Always allow `npm install:*`" style label, nil when there are no suggestions.
    public var alwaysLabel: String?

    /// What the phone shows, before `PhoneAnswerPolicy.phoneDetail` cuts it.
    public var phoneDetail: String? { wholeDetail ?? detail }

    /// `autoMode`: Claude Code's auto mode is available, so a plan offers "Yes, and use auto mode".
    public init(tool: String, input: JSONValue, suggestions: [JSONValue], autoMode: Bool = false) {
        func name(_ path: String?) -> String { path.map { NSString(string: $0).lastPathComponent } ?? "a file" }
        let file = input["file_path"]?.string ?? input["notebook_path"]?.string
        // Copilot's file tools name the file `file_path` (permission requests) or `path`; OpenCode's, `filePath`.
        let copilotFile = input["file_path"]?.string ?? input["filePath"]?.string ?? input["path"]?.string
        switch tool {
        case "Bash", "bash":
            title = "Allow this command?"
            detail = input["command"]?.string
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            title = "Allow edit to \(name(file))?"
            detail = file
        case "edit", "create", "write":
            title = "Allow edit to \(name(copilotFile))?"
            detail = copilotFile
        case "view", "read":
            title = "Allow reading \(name(copilotFile))?"
            detail = copilotFile
        case "Read":
            title = "Allow reading \(name(file))?"
            detail = file
        case "WebFetch", "webfetch":
            let url = input["url"]?.string
            title = "Allow fetching from \(url.flatMap { URL(string: $0)?.host } ?? "the web")?"
            detail = url
        case PlanApproval.tool:
            // The plan is the card: whole, never cut.
            title = PlanApproval.title
            detail = PlanApproval.plan(input)
            wholeDetail = nil
        case "external_directory":
            // OpenCode, for a path outside the project.
            title = "Allow access outside the project?"
            detail = input["path"]?.string
        default:
            // MCP tools are named mcp__<server>__<tool>.
            let parts = tool.components(separatedBy: "__")
            title = parts.count >= 3 && parts[0] == "mcp"
                ? "Allow \(parts[2...].joined(separator: "__")) from \(parts[1])?"
                : "Allow \(tool)?"
            detail = Self.compact(input)
            wholeDetail = Self.indented(input)
        }
        alwaysLabel = tool == PlanApproval.tool ? PlanApproval.fastLabel(autoMode: autoMode) : Self.alwaysLabel(suggestions)
    }

    /// Mirrors the terminal's second option: a rule ("Always allow npm install:*") or a mode
    /// ("Always allow edits this session").
    public static func alwaysLabel(_ suggestions: [JSONValue]) -> String? {
        guard let first = suggestions.first else { return nil }
        if first["type"]?.string == "setMode", first["mode"]?.string == "acceptEdits" {
            return "Always allow edits this session"
        }
        if let rule = first["rules"]?.array?.first, let content = rule["ruleContent"]?.string, !content.isEmpty {
            return "Always allow \(content)"
        }
        return "Always allow"
    }

    /// The input as one line of sorted JSON, cut to 400 characters; nil for an empty or non-object input.
    public static func compact(_ input: JSONValue) -> String? {
        guard case .object(let o) = input, !o.isEmpty,
              let data = try? JSONValue.hookEncoder().encode(input),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text.count > 400 ? String(text.prefix(399)) + "…" : text
    }

    /// The whole input as sorted, indented JSON; nil for an empty or non-object input.
    public static func indented(_ input: JSONValue) -> String? {
        guard case .object(let o) = input, !o.isEmpty else { return nil }
        let encoder = JSONValue.hookEncoder()
        encoder.outputFormatting.insert(.prettyPrinted)
        guard let data = try? encoder.encode(input) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension QueueItem.Question {
    /// A Claude Code `AskUserQuestion` question: text and at least one option.
    public init?(json: JSONValue) {
        guard let text = json["question"]?.string, !text.isEmpty else { return nil }
        let options = (json["options"]?.array ?? []).compactMap { o -> QueueItem.Option? in
            guard let label = o["label"]?.string else { return nil }
            return QueueItem.Option(label: label, description: o["description"]?.string, preview: o["preview"]?.string)
        }
        guard !options.isEmpty else { return nil }
        self.init(text: text, header: json["header"]?.string, options: options,
                  multiSelect: json["multiSelect"]?.bool ?? false)
    }

    /// A Codex `request_user_input` question: text required, options optional.
    public init?(codexJSON json: JSONValue) {
        guard let text = json["question"]?.string, !text.isEmpty else { return nil }
        let options = (json["options"]?.array ?? []).compactMap { o -> QueueItem.Option? in
            guard let label = o["label"]?.string else { return nil }
            return QueueItem.Option(label: label, description: o["description"]?.string)
        }
        self.init(text: text, header: json["header"]?.string, options: options, multiSelect: false)
    }
}
