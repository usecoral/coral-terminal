import CoralKit
import Foundation
import TerminalKit

/// A held ask from the session host (T3.4) as a card, and the card's answer as the bytes coral-hook prints. The
/// payload is coral-hook's envelope: `agent` ("codex"; absent for Claude Code) and `payload`, the agent's own hook
/// JSON. Mirrors Coral.app's inbox (`InboxItem.make(from:)`, `HookReply.permissionRequest`), so a card here reads
/// and answers the same as there. Pure: no I/O.
enum HeldAskCard {
    /// What a card needs from the envelope.
    struct Hook {
        /// coral-hook's `--agent`, nil for Claude Code.
        var agent: String?
        var tool: String
        var input: JSONValue
        var suggestions: [JSONValue]
        var cwd: String?
        /// Claude Code's mode when it asked ("auto" means its auto mode is on this Mac).
        var permissionMode: String?
        /// The hook's event: `PermissionRequest`, `PreToolUse` (a Codex question) or `Elicitation`.
        var event = "PermissionRequest"

        /// A Codex question held on `PreToolUse`, or an Antigravity `ask_question` (the host hands it over in Codex's
        /// shape, `AntigravityHooks.normalize`): answered by denying the tool with the answers as the reason.
        var isCodexQuestion: Bool { (agent == "codex" || agent == "antigravity") && tool == codexQuestionTool }
        /// Claude Code's MCP form (A5). `input` is the whole payload: `mcp_server_name`, `message`, `requested_schema`.
        var isElicitation: Bool { event == elicitationEvent }
    }

    /// Whether the agent's own screen asks too while the host holds this ask: Claude Code draws its dialog while a
    /// `PermissionRequest` hook waits, so the card can stay while the tab shows Terminal and either answer wins. Codex
    /// draws its prompt only once the hook returns, so its asks go back to it there, as does Claude's MCP form, which
    /// Claude draws only once its `Elicitation` hook returns.
    static func agentAsksToo(payload: [UInt8]) -> Bool {
        guard let hook = hook(payload: payload) else { return false }
        return hook.agent == nil && !hook.isCodexQuestion && !hook.isElicitation
    }

    static let elicitationEvent = "Elicitation"

    static let questionTool = "AskUserQuestion"
    static let codexQuestionTool = "request_user_input"
    private static let shellTools: Set<String> = ["Bash", "bash", "shell", "exec", "exec_command", "local_shell",
                                                  "shell_command", "run_shell_command"]
    private static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]
    /// The most diff lines a card holds; the card folds to five anyway.
    static let maxDiffLines = 2_000
    /// The most characters of one diff line, and of a command.
    static let maxDiffLineLength = 2_000
    static let maxCommandLength = 4_000

    /// The envelope's hook, when it is a `PermissionRequest` from an agent whose replies Coral Terminal writes
    /// (Claude Code or Codex, as the host holds them), Codex's question on `PreToolUse`, or Claude Code's
    /// `Elicitation`. Nil otherwise.
    static func hook(payload: [UInt8]) -> Hook? {
        guard let envelope = try? JSONDecoder().decode(JSONValue.self, from: Data(payload)),
              case .object = envelope else { return nil }
        let agent = envelope["agent"]?.string
        guard agent == nil || agent == "codex" || agent == "antigravity" || agent == "pi" else { return nil }
        let inner = envelope["payload"] ?? envelope
        let event = inner["hook_event_name"]?.string
        if agent == nil, event == elicitationEvent {
            return Hook(agent: nil, tool: "", input: inner, suggestions: [], cwd: inner["cwd"]?.string,
                        permissionMode: nil, event: elicitationEvent)
        }
        guard let tool = inner["tool_name"]?.string, !tool.isEmpty,
              event == "PermissionRequest" && agent != "antigravity"
                || (agent == "codex" || agent == "antigravity") && event == "PreToolUse" && tool == codexQuestionTool
        else { return nil }
        return Hook(agent: agent, tool: tool, input: inner["tool_input"] ?? .object([:]),
                    suggestions: inner["permission_suggestions"]?.array ?? [], cwd: inner["cwd"]?.string,
                    permissionMode: inner["permission_mode"]?.string)
    }

    /// A held file change worked out against the file on disk, read only inside the agent's folder (`ChangeDisk`).
    /// Nil for any other ask, or when there is nothing more to show than what the agent sent.
    static func placedChange(payload: [UInt8], disk: ChangeDisk? = nil) async -> AskContent? {
        guard let hook = hook(payload: payload), editTools.contains(hook.tool) || hook.tool == "apply_patch"
        else { return nil }
        let always = alwaysLabel(hook.suggestions).map { line($0) }
        guard let change = await ProposedChange.build(tool: hook.tool, input: hook.input, cwd: hook.cwd,
                                                      alwaysTitle: always,
                                                      agent: hook.agent == "codex" ? "Codex" : hook.agent == "pi" ? "pi" : "Claude",
                                                      disk: disk ?? .live(folder: hook.cwd))
        else { return nil }
        return .fileChange(change)
    }

    /// The card for a held ask; nil for one Coral Terminal doesn't show (a secret or unreadable question, a plan
    /// with no text, Copilot's `ask_user`, not a `PermissionRequest`, unreadable bytes). Every string the agent sent
    /// goes through `displaySafe` first. `autoMode`: Claude Code's auto mode is on this Mac (the plan's first choice).
    static func request(payload: [UInt8], autoMode: Bool = false) -> AskContent? {
        guard let hook = hook(payload: payload), hook.tool != "ask_user" else { return nil }
        if hook.isElicitation { return form(hook.input).map(AskContent.form) }
        if hook.tool == questionTool || hook.isCodexQuestion {
            return questions(hook).map(AskContent.questions)
        }
        if hook.tool == PlanApproval.tool {
            // Without its text (the plan file couldn't be written) Claude's own dialog is a bare Yes / No: it answers.
            guard hook.agent == nil, let plan = PlanApproval.plan(hook.input) else { return nil }
            return .plan(PlanAsk(markdown: displaySafe(plan, multiline: true, maxRun: nil, limit: maxPlanLength),
                                 autoMode: autoMode || hook.permissionMode == "auto"))
        }
        let prompt = PermissionPrompt(tool: hook.tool, input: hook.input, suggestions: hook.suggestions)
        let tool = hook.tool
        let input = hook.input
        let title = line(prompt.title)
        let always = alwaysLabel(hook.suggestions).map { line($0) }
        if shellTools.contains(tool) {
            let command = input["command"]?.string
                ?? input["command"]?.array.map { $0.compactMap(\.string).joined(separator: " ") }
            return .command(QueueItem.Permission(
                title: title, detail: (command ?? prompt.detail).map(commandText), alwaysLabel: always,
                folder: folderName(hook.cwd).map { line($0) },
                reason: nonEmpty(input["description"]?.string).map { line($0, limit: 300) }))
        }
        if editTools.contains(tool) {
            let path = input["file_path"]?.string ?? input["notebook_path"]?.string
            return .fileChange(FileChangeAsk(file: shownPath(path, cwd: hook.cwd).map { line($0) } ?? "a file",
                                             diff: editDiff(tool: tool, input: input), alwaysTitle: always))
        }
        if tool == "apply_patch", let patch = input["command"]?.string ?? input["patch"]?.string,
           let change = patchChange(patch, cwd: hook.cwd) {
            // A delete is one at a time: no Always, from the first frame.
            let files = ProposedChange.parsePatch(patch)
            let oneDelete = files.count == 1 && files[0].op == .delete
            var card = FileChangeAsk(file: line(change.file), diff: change.diff, alwaysTitle: oneDelete ? nil : always)
            if oneDelete { card.action = .delete }
            return .fileChange(card)
        }
        if tool == "WebFetch" || tool == "webfetch" {
            return .website(QueueItem.Permission(title: title,
                                                 detail: (input["url"]?.string ?? prompt.detail).map { line($0, limit: 2_000) },
                                                 alwaysLabel: always))
        }
        let parts = tool.components(separatedBy: "__")
        if parts.count >= 3, parts[0] == "mcp" {
            return .tool(ToolAsk(server: line(parts[1], limit: 80), tool: line(parts[2...].joined(separator: "__"), limit: 80),
                                 fields: fields(input), code: nil, production: false, alwaysTitle: always))
        }
        let detail = compact(input)
        return .command(QueueItem.Permission(title: title, detail: detail ?? title, alwaysLabel: always,
                                             reason: detail == nil ? nil : title))
    }

    /// "Always" names what it grants. Claude Code's suggestions can grant several rules, folders or modes at once,
    /// and the label (`PermissionPrompt.alwaysLabel`) names only the first: so with more than one there is no Always.
    static func alwaysLabel(_ suggestions: [JSONValue]) -> String? {
        let grants = suggestions.reduce(0) { sum, s in
            sum + max(1, s["rules"]?.array?.count ?? 0, s["directories"]?.array?.count ?? 0)
        }
        return grants == 1 ? PermissionPrompt.alwaysLabel(suggestions) : nil
    }

    /// The questions as the card shows them: each text, header and option through `displaySafe`, in the agent's
    /// order. A note field when any option has a sketch (Claude Code's own dialog takes notes there).
    private static func questions(_ hook: Hook) -> QuestionAsk? {
        guard let raw = AgentHookReply.questions(tool: hook.isCodexQuestion ? codexQuestionTool : hook.tool,
                                                 input: hook.input) else { return nil }
        let shown = raw.map { q in
            QueueItem.Question(text: displaySafe(q.text, multiline: true, limit: 1_000),
                               header: q.header.map { line($0, limit: 60) },
                               options: q.options.map { o in
                                   QueueItem.Option(label: line(o.label),
                                                    description: o.description.map { displaySafe($0, multiline: true, limit: 600) },
                                                    preview: o.preview.map { displaySafe($0, multiline: true, maxRun: nil,
                                                                                         limit: maxPreviewLength) })
                               },
                               multiSelect: q.multiSelect)
        }
        let sketches = raw.contains { $0.options.contains { $0.preview != nil } }
        return QuestionAsk(questions: shown, ownWordsRow: true,
                           notePlaceholder: sketches ? "Add a note for Claude (optional)" : nil)
    }

    static let maxPlanLength = 60_000
    static let maxPreviewLength = 8_000

    /// The bytes coral-hook prints for `answer`, as Coral.app's inbox writes them: Allow once a plain allow,
    /// Always echoes the agent's suggestions (a plain allow with none), Deny with no words Coral's default message.
    /// Questions and plans as `questionsReply` and `planReply` write them; `shown` is the card the answer came from
    /// (a plan's first choice is the mode it named). Nil for an answer the card never gives, or a payload that isn't
    /// a held ask.
    static func reply(_ answer: AskAnswer, payload: [UInt8], shown: AskContent? = nil) -> Data? {
        guard let hook = hook(payload: payload) else { return nil }
        // Antigravity reads its own shape (`{"decision":"deny","reason":…}`): coral-hook prints the bytes as they are.
        if hook.agent == "antigravity" {
            guard case .questions(let answers) = answer else { return nil }
            return AntigravityHooks.reply(questionsReply(answers, hook: hook), event: "PreToolUse")
        }
        switch answer {
        case .questions(let answers): return questionsReply(answers, hook: hook)
        case .plan(let choice, let note):
            guard case .plan(let plan)? = shown else { return nil }
            return planReply(choice, note: note, autoMode: plan.autoMode, hook: hook)
        case .permission(let choice): return permissionReply(choice, hook: hook)
        case .form(let form):
            guard hook.isElicitation, case .form(let shown)? = shown else { return nil }
            return formReply(form, shown: shown)
        case .secret: return nil
        }
    }

    // MARK: Forms (A5)

    /// The most fields a form card shows; a bigger form is Claude's own.
    static let maxFormFields = 20
    private static let maxChoices = 50

    /// Claude Code's MCP form as a card: required fields first, in the schema's `required` order, then the rest by
    /// name (the schema's own order doesn't survive decoding). Nil, so Claude draws its own form, for a URL form, a
    /// field that could be a secret (the agent face's rule), a field kind the card has no control for (lists,
    /// objects), or more than `maxFormFields`.
    static func form(_ payload: JSONValue) -> FormAsk? {
        guard (payload["mode"]?.string ?? "form") == "form",
              let schema = payload["requested_schema"] ?? payload["requestedSchema"],
              case .object(let properties)? = schema["properties"], properties.count <= maxFormFields
        else { return nil }
        guard let data = try? JSONEncoder().encode(payload),
              FaceAskSummary.from(payload: Array(data))?.kind != .secret else { return nil }
        let required = (schema["required"]?.array ?? []).compactMap(\.string)
        var order: [String] = []
        for key in required where properties[key] != nil && !order.contains(key) { order.append(key) }
        order += properties.keys.filter { !order.contains($0) }.sorted()
        var fields: [FormAsk.Field] = []
        for key in order {
            guard let field = formField(key: key, schema: properties[key] ?? .null, required: required.contains(key))
            else { return nil }
            fields.append(field)
        }
        let server = nonEmpty(payload["mcp_server_name"]?.string).map { line($0, limit: 80) } ?? "A connected tool"
        return FormAsk(server: server,
                       message: nonEmpty(payload["message"]?.string).map { displaySafe($0, multiline: true, limit: 1_000) },
                       fields: fields)
    }

    private static func formField(key: String, schema: JSONValue, required: Bool) -> FormAsk.Field? {
        let label = line(nonEmpty(schema["title"]?.string) ?? key, limit: 80)
        let hint = nonEmpty(schema["description"]?.string).map { line($0, limit: 120) } ?? ""
        let type = schema["type"]?.string
        switch type {
        case "boolean":
            return FormAsk.Field(label: label, kind: .toggle, value: .flag(schema["default"]?.bool ?? false), key: key,
                                 required: required)
        case "number", "integer":
            let number: FormAsk.Field.Number = type == "integer" ? .integer : .decimal
            var start = ""
            // A default the field can send back as is: an integer only when whole and exact (else the field starts
            // empty rather than showing a rounded or unsendable value).
            if case .number(let n)? = schema["default"], n.isFinite {
                switch number {
                case .integer: if n == n.rounded(), abs(n) <= 9_007_199_254_740_992 { start = String(Int64(n)) }
                case .decimal: start = String(n)
                }
            }
            return FormAsk.Field(label: label, kind: .text(placeholder: hint), value: .text(start), key: key,
                                 required: required, number: number)
        case "string", nil:
            if let choices = choices(schema) {
                guard !choices.isEmpty, choices.count <= maxChoices else { return nil }
                // The names shown must tell the choices apart, or a pick couldn't be sent back.
                let shown = choices.map { line($0.shown, limit: 80) }
                guard Set(shown).count == shown.count else { return nil }
                let start = schema["default"]?.string.flatMap { d in choices.firstIndex { $0.value == d } } ?? 0
                return FormAsk.Field(label: label, kind: .choice(shown), value: .choice(shown[start]), key: key,
                                     choiceValues: choices.map(\.value), required: required)
            }
            guard type == "string" else { return nil }
            return FormAsk.Field(label: label, kind: .text(placeholder: hint),
                                 value: .text(schema["default"]?.string ?? ""), key: key, required: required)
        default:
            return nil
        }
    }

    /// A string field's choices, each as shown and as sent: `enum` with optional `enumNames`, or `oneOf` of
    /// `{const, title}`. Nil when it has none; empty when they can't be read.
    private static func choices(_ schema: JSONValue) -> [(shown: String, value: String)]? {
        if let values = schema["enum"]?.array {
            let strings = values.compactMap(\.string)
            guard strings.count == values.count else { return [] }
            let names = schema["enumNames"]?.array?.compactMap(\.string)
            let usable = names?.count == strings.count ? names : nil
            return strings.enumerated().map { i, value in (usable?[i] ?? value, value) }
        }
        if let options = schema["oneOf"]?.array {
            let read = options.compactMap { o in o["const"]?.string.map { (o["title"]?.string ?? $0, $0) } }
            return read.count == options.count ? read : []
        }
        return nil
    }

    /// The bytes Claude Code reads from a held `Elicitation` hook: accept with each field as the schema wants it
    /// (empty optional ones left out), or decline. Nil when a required field has nothing to send (the card never
    /// sends that) or a value isn't one of the card's fields.
    static func formReply(_ reply: FormReply, shown: FormAsk) -> Data? {
        var output: [String: JSONValue] = ["hookEventName": .string(elicitationEvent)]
        switch reply {
        case .declined:
            output["action"] = .string("decline")
        case .sent(let values):
            let keys = Set(shown.fields.map(\.replyKey))
            guard values.keys.allSatisfy(keys.contains) else { return nil }
            var content: [String: JSONValue] = [:]
            for field in shown.fields {
                guard let value = values[field.replyKey].flatMap(field.reply) else {
                    if field.required { return nil }
                    continue
                }
                content[field.replyKey] = value
            }
            output["action"] = .string("accept")
            output["content"] = .object(content)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(JSONValue.object(["hookSpecificOutput": .object(output)]))
    }

    /// Answers by question text, from the agent's own texts (the card showed safe copies): picks as their labels
    /// joined with ", " (as Claude's dialog does for several), your own words after them. Claude Code gets them in
    /// `updatedInput` with any note in `annotations`; Codex gets its tool denied with the answers as the reason (what
    /// Coral.app writes). Nil when an answer is missing or names an option that isn't there.
    static func questionsReply(_ answers: [QuestionAnswer], hook: Hook) -> Data? {
        let tool = hook.isCodexQuestion ? codexQuestionTool : hook.tool
        guard tool == questionTool || hook.isCodexQuestion,
              let questions = AgentHookReply.questions(tool: tool, input: hook.input),
              answers.count == questions.count else { return nil }
        var texts: [String: String] = [:]
        var annotations: [String: JSONValue] = [:]
        for (question, answer) in zip(questions, answers) {
            guard answer.picks.allSatisfy(question.options.indices.contains) else { return nil }
            var parts = answer.picks.map { question.options[$0].label }
            if let words = answer.ownWords, !words.isEmpty { parts.append(words) }
            guard !parts.isEmpty else { return nil }
            texts[question.text] = parts.joined(separator: ", ")
            if let note = answer.note, !note.isEmpty {
                var annotation: [String: JSONValue] = ["notes": .string(note)]
                if let first = answer.picks.first, let preview = question.options[first].preview {
                    annotation["preview"] = .string(preview)
                }
                annotations[question.text] = .object(annotation)
            }
        }
        if hook.isCodexQuestion {
            return AgentHookReply.questionAnswers(texts, questions: questions.map(\.text),
                                                  ids: AgentHookReply.questionIDs(tool: tool, input: hook.input))
        }
        return AgentHookReply.answers(texts, toolInput: hook.input, annotations: annotations)
    }

    /// A plan approved with its input and a mode (a bare allow is ignored for a plan): auto mode where the card
    /// offered it, else auto-accept edits; "ask before edits" the default mode. Keep planning denies with the note,
    /// which Claude reads as what to change (word for word), or with no note `PlanApproval.keepPlanningMessage`. Nil
    /// for a payload that isn't Claude Code's plan.
    static func planReply(_ choice: PlanChoice, note: String?, autoMode: Bool, hook: Hook) -> Data? {
        guard hook.agent == nil, hook.tool == PlanApproval.tool else { return nil }
        switch choice {
        case .autoMode: return PlanApproval.approve(mode: PlanApproval.fastMode(autoMode: autoMode), toolInput: hook.input)
        case .askBeforeEdits: return PlanApproval.approve(mode: PlanApproval.manualMode, toolInput: hook.input)
        case .keepPlanning:
            let words = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AgentHookReply.deny(words.isEmpty ? PlanApproval.keepPlanningMessage : note ?? "")
        }
    }

    private static func permissionReply(_ choice: PermissionChoice, hook: Hook) -> Data? {
        guard hook.tool != questionTool, hook.tool != PlanApproval.tool, !hook.isCodexQuestion, !hook.isElicitation
        else { return nil }
        switch choice {
        case .allowOnce: return AgentHookReply.allow
        // The card offers Always only for one grant; it never sends more than it named.
        case .always:
            guard hook.suggestions.isEmpty || alwaysLabel(hook.suggestions) != nil else { return nil }
            return AgentHookReply.allowAlways(suggestions: hook.suggestions)
        case .deny: return AgentHookReply.userDeny("")
        case .allowForTask: return nil
        }
    }

    // MARK: Pieces

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    private static func folderName(_ cwd: String?) -> String? {
        guard let cwd = nonEmpty(cwd) else { return nil }
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    /// A path inside the agent's folder as relative ("src/app.ts"); any other whole. Both are standardized first
    /// ("src/../../etc/x" is "/etc/x", relative to the folder), so a path can't look as if it stays inside.
    static func shownPath(_ path: String?, cwd: String?) -> String? {
        guard let path = nonEmpty(path) else { return nil }
        let folder = nonEmpty(cwd).map { URL(fileURLWithPath: $0, isDirectory: true).standardized }
        guard path.hasPrefix("/") || folder != nil else { return path }
        let full = URL(fileURLWithPath: path, relativeTo: folder).absoluteURL.standardized.path
        if let folder {
            let base = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
            if full.hasPrefix(base), full.count > base.count { return String(full.dropFirst(base.count)) }
        }
        return full
    }

    /// Any other tool's input as one line of sorted JSON, at most 400 characters and how many more.
    private static func compact(_ input: JSONValue) -> String? {
        guard case .object(let o) = input, !o.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let text = (try? encoder.encode(input)).flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        return line(text, limit: 400)
    }

    /// Lines of `text`, without the empty one after a final newline.
    private static func lines(_ text: String) -> [Substring] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        return text.isEmpty ? [] : lines
    }

    /// The change as `FileChangeAsk` diff lines: an edit's old and new strings around their shared first and last
    /// lines, a write's or a notebook cell's whole new text as added lines. Empty when the input has none.
    static func editDiff(tool: String, input: JSONValue) -> String {
        switch tool {
        case "Write":
            return lines(input["content"]?.string ?? "").map { "+" + $0 }.joined(separator: "\n")
        case "NotebookEdit":
            return lines(input["new_source"]?.string ?? "").map { "+" + $0 }.joined(separator: "\n")
        case "MultiEdit":
            return (input["edits"]?.array ?? []).map { edit in
                replace(old: edit["old_string"]?.string ?? "", new: edit["new_string"]?.string ?? "")
            }.filter { !$0.isEmpty }.joined(separator: "\n")
        default:
            return replace(old: input["old_string"]?.string ?? "", new: input["new_string"]?.string ?? "")
        }
    }

    /// One replacement: shared leading and trailing lines unchanged, the rest removed then added.
    static func replace(old: String, new: String) -> String {
        let a = lines(old), b = lines(new)
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        var out: [String] = a[..<head].map { " " + $0 }
        out += a[head..<(a.count - tail)].map { "-" + $0 }
        out += b[head..<(b.count - tail)].map { "+" + $0 }
        out += a[(a.count - tail)...].map { " " + $0 }
        return out.joined(separator: "\n")
    }

    /// A Codex `apply_patch` ("*** Begin Patch / *** Add File: README.md / +# Demo / *** End Patch"): its first
    /// file ("README.md and 2 more" for several), as `shownPath` shows it in `cwd`, and its lines. Nil when it names
    /// no file.
    static func patchChange(_ patch: String, cwd: String? = nil) -> (file: String, diff: String)? {
        let headers = ["*** Add File: ", "*** Update File: ", "*** Delete File: "]
        var files: [String] = []
        var out: [String] = []
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if let header = headers.first(where: { line.hasPrefix($0) }) {
                files.append(String(line.dropFirst(header.count)).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("***") || line.hasPrefix("@@") {
                continue
            } else if !files.isEmpty, let sign = line.first, sign == "+" || sign == "-" || sign == " " {
                out.append(String(line))
            }
        }
        guard let first = files.first.flatMap({ shownPath($0, cwd: cwd) }) else { return nil }
        let file = files.count == 1 ? first : "\(first) and \(files.count - 1) more"
        return (file, out.joined(separator: "\n"))
    }

    /// An MCP tool's input as named fields ("reason" → "Reason"), in key order; values that aren't text as one
    /// line of JSON. Each value at most 400 characters and how many more.
    static func fields(_ input: JSONValue) -> [ToolAsk.Field] {
        guard case .object(let o) = input else { return [] }
        return o.keys.sorted().map { key in
            let value: String
            switch o[key] ?? .null {
            case .string(let s): value = s
            case .bool(let b): value = b ? "Yes" : "No"
            case .number(let n): value = n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
            case .null: value = "none"
            case let other:
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                value = (try? encoder.encode(other)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            }
            let label = key.replacingOccurrences(of: "_", with: " ")
            return ToolAsk.Field(label: line(label.prefix(1).uppercased() + label.dropFirst(), limit: 60),
                                 value: displaySafe(value, multiline: true, maxRun: 8, limit: 400))
        }
    }

    // MARK: Showing what the agent sent

    /// Characters a card never shows as they are: they reorder, hide or join text, so the line on screen could differ
    /// from what runs. Bidi embeddings, overrides and isolates, zero-width and invisible marks, the soft hyphen.
    private static func isHidden(_ v: UInt32) -> Bool {
        switch v {
        case 0x00AD, 0x061C, 0x180E, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF: true
        default: false
        }
    }

    /// Space that isn't a line break: tabs, spaces, and the Unicode spaces that look the same.
    private static func isSpace(_ v: UInt32) -> Bool {
        switch v {
        case 0x09, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: true
        default: false
        }
    }

    /// `text` as a card shows it, so what you read is what the agent sent. Control characters (C0, C1, and line
    /// breaks unless `multiline`) and `isHidden` ones become visible escapes ("\u{202E}"). A run of more than `maxRun`
    /// spaces (nil: any run) shows as "⟨400 spaces⟩", and with `multiline` more than two empty lines in a row as
    /// "⟨30 empty lines⟩", so neither can push the rest out of sight. Past `limit` characters the rest is counted
    /// ("… +1200 more"), never cut silently.
    static func displaySafe(_ text: String, multiline: Bool = false, maxRun: Int? = 4, limit: Int = 400) -> String {
        var out = String.UnicodeScalarView()
        var run = String.UnicodeScalarView()
        func flush() {
            if let maxRun, run.count > maxRun {
                out.append(contentsOf: "\u{27E8}\(run.count) spaces\u{27E9}".unicodeScalars)
            } else {
                out.append(contentsOf: run)
            }
            run = String.UnicodeScalarView()
        }
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isSpace(v) {
                run.append(scalar)
                continue
            }
            flush()
            if v == 0x0A && multiline {
                out.append(scalar)
            } else if v < 0x20 || (0x7F...0x9F).contains(v) || isHidden(v) {
                out.append(contentsOf: "\\u{\(String(v, radix: 16, uppercase: true))}".unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        flush()
        var shown = String(out)
        if multiline, maxRun != nil { shown = foldingEmptyLines(shown) }
        guard shown.count > limit else { return shown }
        return String(shown.prefix(limit)) + "\u{2026} +\(shown.count - limit) more"
    }

    /// More than two empty (or space only) lines in a row as one line that counts them.
    private static func foldingEmptyLines(_ text: String) -> String {
        var out: [Substring] = []
        var empty = 0
        func flush() {
            if empty > 2 {
                out.append(Substring("\u{27E8}\(empty) empty lines\u{27E9}"))
            } else {
                out += Array(repeating: "", count: empty)
            }
            empty = 0
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy(\.isWhitespace) {
                empty += 1
            } else {
                flush()
                out.append(line)
            }
        }
        flush()
        return out.joined(separator: "\n")
    }

    /// One line of a card: a title, a name, an address.
    private static func line(_ text: String, limit: Int = 200) -> String {
        displaySafe(text, limit: limit)
    }

    /// A command as its box shows it: its own lines, long space runs counted.
    private static func commandText(_ text: String) -> String {
        displaySafe(text, multiline: true, maxRun: 16, limit: maxCommandLength)
    }
}

/// Whether Claude Code's auto mode is on this Mac, so a plan card offers "Yes, auto mode" as Claude's own dialog does.
/// Coral.app learns it the first time a session reports `permission_mode: "auto"` (its `ClaudeAutoMode`); a plan's own
/// payload in auto mode says so too (`HeldAskCard.request`). Until then plans offer "Yes, auto-accept edits".
enum ClaudeAutoMode {
    static var isAvailable: Bool {
        UserDefaults(suiteName: CoralAppStatus.bundleID)?.bool(forKey: "claudeAutoModeSeen") ?? false
    }
}
