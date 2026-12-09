import CoralKit
import Foundation

/// Reads Grok CLI session logs (`~/.grok/sessions/<cwd>/<session>/updates.jsonl`): the same views Coral builds
/// from Claude Code transcripts, Codex rollouts, Copilot logs and OpenCode transcripts.
/// Lines are ACP session updates: `{"timestamp":<s>,"method":"session/update"|"_x.ai/session/update",
/// "params":{"update":{"sessionUpdate":"<type>",…},"_meta":{"agentTimestampMs":<ms>,…}}}`. A
/// `user_message_chunk` is the prompt, `agent_message_chunk`s the reply, `tool_call` / `tool_call_update`
/// (one `toolCallId`) a step, and `turn_completed` ends a turn. Thoughts, hooks and the rest are skipped.
public enum GrokTranscript {
    typealias Step = ConversationEntry.Step

    /// One thing in the log, with its time.
    struct Item {
        enum Event {
            case prompt(String)
            case reply(String)
            case step(Call)
            case end(End)
        }
        var at: Date?
        var event: Event
    }

    /// A tool call, merged from its `tool_call` and every `tool_call_update` with the same id.
    struct Call {
        /// `_meta["x.ai/tool"].name` ("read_file", "search_replace"…); nil for built-in searches.
        var name: String?
        /// `_meta["x.ai/tool"].kind` or the update's `kind` ("read", "edit", "execute"…).
        var kind: String?
        /// The newest non-empty title: the tool's name at first, then a human one ("Execute `ls`").
        var title = ""
        /// Every `rawInput` field seen; later lines win.
        var input: [String: JSONValue] = [:]
        /// Grok's own searches keep their query (or the page they opened) in `rawOutput` only.
        var query: String?
        var url: String?
    }

    /// A `turn_completed` line.
    struct End {
        var stopReason: String?
        var duration: TimeInterval?
        var costUSD: Double?
        var tokens: Int?
    }

    /// A step as the phone and Peek show it, and the absolute paths it edited.
    struct Described {
        var step: Step
        /// Peek's wording: "Read middle-out/api.ts", "Ran the tests".
        var line: String
        var edited: [String]
    }

    /// True when any line is an ACP session update.
    public static func matches(_ lines: [JSONValue]) -> Bool {
        lines.contains { update($0)?["sessionUpdate"]?.string != nil }
    }

    /// True when a prompt or a turn end is among the lines.
    public static func hasTurnStart(_ lines: [JSONValue]) -> Bool {
        lines.contains {
            let type = update($0)?["sessionUpdate"]?.string
            return type == "user_message_chunk" || type == "turn_completed"
        }
    }

    // MARK: Items

    /// The lines as prompts, replies, steps and turn ends, oldest first. Consecutive chunks of one message
    /// join (thoughts and hooks between them don't split it); a step sits where its id first shows up.
    static func items(_ lines: [JSONValue]) -> [Item] {
        var items: [Item] = []
        var calls: [String: Call] = [:]
        var callOrder: [Int: String] = [:]
        // The open message: which kind and turn, so the next chunk of it joins.
        var open: (reply: Bool, promptID: String?)?
        for line in lines {
            guard let u = update(line), let type = u["sessionUpdate"]?.string else { continue }
            let at = timestamp(line)
            switch type {
            case "user_message_chunk", "agent_message_chunk":
                guard u["content"]?["type"]?.string == "text", let text = u["content"]?["text"]?.string else { continue }
                let reply = type == "agent_message_chunk"
                let promptID = line["params"]?["_meta"]?["promptId"]?.string
                if let o = open, o.reply == reply, o.promptID == promptID, let i = items.indices.last {
                    switch items[i].event {
                    case .prompt(let t): items[i].event = .prompt(t + text)
                    case .reply(let t): items[i].event = .reply(t + text)
                    default: break
                    }
                    continue
                }
                items.append(Item(at: at, event: reply ? .reply(text) : .prompt(text)))
                open = (reply, promptID)
            case "tool_call", "tool_call_update":
                guard let id = u["toolCallId"]?.string, !id.isEmpty else { continue }
                if calls[id] == nil {
                    callOrder[items.count] = id
                    items.append(Item(at: at, event: .step(Call())))
                    open = nil
                }
                calls[id, default: Call()].merge(u, isCall: type == "tool_call")
            case "turn_completed":
                items.append(Item(at: at, event: .end(end(u))))
                open = nil
            default:
                continue
            }
        }
        for (i, id) in callOrder { if let call = calls[id] { items[i].event = .step(call) } }
        return items
    }

    private static func end(_ u: JSONValue) -> End {
        var e = End(stopReason: u["stop_reason"]?.string)
        if case .number(let ms)? = u["elapsed_ms"], ms.isFinite { e.duration = max(0, ms / 1000) }
        let usage = u["usage"]
        // xAI bills in ticks of 1e-10 USD.
        if case .number(let ticks)? = usage?["costUsdTicks"], ticks.isFinite, ticks > 0 { e.costUSD = ticks / 1e10 }
        func n(_ key: String) -> Int? {
            if case .number(let d)? = usage?[key], d.isFinite, d >= 0 { return Int(d) }
            return nil
        }
        // `inputTokens` includes cache reads; fresh tokens leave them out, as Claude's count does.
        if let input = n("inputTokens"), let output = n("outputTokens") {
            e.tokens = max(0, input - (n("cachedReadTokens") ?? 0)) + (n("cacheCreationTokens") ?? 0) + output
        }
        return e
    }

    // MARK: Done card

    /// The turn holding the newest reply or step: from its prompt (or the turn end before it) through the
    /// `turn_completed` after it, or the file's end while none came yet. Nil when there is none, or when a
    /// newer prompt has nothing after it yet.
    static func turnSummary(_ lines: [JSONValue]) -> TurnSummary? {
        let all = items(lines)
        guard let c = all.lastIndex(where: { $0.isContent }) else { return nil }
        if all[(c + 1)...].contains(where: { $0.isPrompt }) { return nil }
        let start = all[..<c].lastIndex { $0.isPrompt || $0.isEnd }
        let endIndex = all[(c + 1)...].firstIndex { $0.isEnd }
        let turn = all[((start ?? -1) + 1)...(endIndex ?? all.count - 1)]

        var raw: String?
        var files: [String] = []
        for item in turn {
            switch item.event {
            case .reply(let text):
                if !Transcript.tidy(text).isEmpty { raw = text }
            case .step(let call):
                for path in describe(call)?.edited ?? [] where !files.contains(path) { files.append(path) }
            default: break
            }
        }
        var end: End?
        if let endIndex, case .end(let e) = all[endIndex].event { end = e }
        var duration = end?.duration
        let first = start.flatMap { all[$0].isPrompt ? all[$0].at : nil } ?? turn.first?.at
        if duration == nil, let first, let last = turn.compactMap(\.at).last {
            duration = max(0, last.timeIntervalSince(first))
        }
        return TurnSummary(summary: raw.map { TurnSummaryReader.shorten(Transcript.tidy($0)) }, duration: duration,
                           filesChanged: files, costUSD: end?.costUSD, message: raw.map(TurnSummaryReader.message),
                           tokens: end?.tokens)
    }

    // MARK: Peek and brief

    /// Newest `limit` lines, oldest first.
    public static func peekLines(_ lines: [JSONValue], limit: Int) -> [PeekLine] {
        guard limit > 0 else { return [] }
        var out: [PeekLine] = []
        for item in items(lines) {
            switch item.event {
            case .prompt(let text):
                let text = TranscriptTail.clean(TranscriptTail.firstLine(text))
                if !text.isEmpty { out.append(PeekLine(kind: .prompt, text: text)) }
            case .reply(let text):
                let text = TranscriptTail.clean(TranscriptTail.firstLine(text))
                if !text.isEmpty { out.append(PeekLine(kind: .text, text: text)) }
            case .step(let call):
                if let d = describe(call) { out.append(PeekLine(kind: .step, text: TranscriptTail.clean(d.line))) }
            case .end: break
            }
        }
        return Array(out.suffix(limit))
    }

    /// user ≤ 1500 chars, claude ≤ 600 chars (`limits`), steps as in Peek; the plan from `todo_write`.
    static func briefInput(_ lines: [JSONValue], limits: BriefInput.Limits = .brief) -> BriefInput {
        var input = BriefInput()
        var plan: [(id: String, item: BriefInput.PlanItem)]?
        for item in items(lines) {
            switch item.event {
            case .prompt(let text):
                let text = limits.fitUser(text)
                if !text.isEmpty { input.lines.append(.user(text)) }
            case .reply(let text):
                let text = limits.fitReply(text)
                if !text.isEmpty { input.lines.append(.claude(text)) }
            case .step(let call):
                if call.name == "todo_write", let todos = call.input["todos"]?.array {
                    plan = merged(plan ?? [], todos, merge: call.input["merge"]?.bool == true)
                } else if let d = describe(call) {
                    input.lines.append(.step(TranscriptTail.clean(d.line)))
                }
            case .end: break
            }
        }
        input.plan = plan?.map(\.item)
        return input
    }

    /// `todo_write` todos (`id`, `content`, `status`): with `merge` they update items by id, else replace.
    private static func merged(_ old: [(id: String, item: BriefInput.PlanItem)], _ todos: [JSONValue],
                               merge: Bool) -> [(id: String, item: BriefInput.PlanItem)] {
        var out = merge ? old : []
        for todo in todos {
            let id = todo["id"]?.string ?? ""
            let content = todo["content"]?.string
            let status = todo["status"]?.string
            if let i = out.firstIndex(where: { !id.isEmpty && $0.id == id }) {
                out[i].item = BriefInput.PlanItem(content: content ?? out[i].item.content, status: status ?? out[i].item.status)
            } else if let content, !content.isEmpty {
                out.append((id, BriefInput.PlanItem(content: content, status: status ?? "pending")))
            }
        }
        return out
    }

    // MARK: Steps

    /// The step for a tool call; nil for the plan and questions.
    static func describe(_ call: Call) -> Described? {
        typealias R = ConversationReader
        func str(_ key: String) -> String? {
            guard let s = call.input[key]?.string, !TranscriptTail.firstLine(s).isEmpty else { return nil }
            return s
        }
        func made(_ kind: Step.Kind, _ text: String, _ line: String, edited: [String] = []) -> Described {
            Described(step: Step(kind: kind, text: text), line: line, edited: edited)
        }
        // After "Web search: " in a title.
        let titleRest: String = {
            guard let colon = call.title.firstIndex(of: ":") else { return "" }
            return R.short(String(call.title[call.title.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
        }()
        let name = call.name ?? ""
        switch name {
        case "todo_write", "ask_user_question":
            return nil
        case "read_file":
            let path = R.shortPath(str("target_file") ?? "")
            return made(.read, path, path.isEmpty ? "Read a file" : "Read " + path)
        case "search_replace", "write":
            let full = str("file_path") ?? ""
            let path = R.shortPath(full)
            let verb = name == "write" ? "Wrote" : "Edited"
            var d = made(.edit, path, verb + " " + (path.isEmpty ? "a file" : path), edited: full.isEmpty ? [] : [full])
            if name == "write" {
                d.step.added = call.input["content"]?.string.map(R.lineCount)
            } else if let old = call.input["old_string"]?.string, let new = call.input["new_string"]?.string,
                      call.input["replace_all"]?.bool != true {
                (d.step.added, d.step.removed) = (R.lineCount(new), R.lineCount(old))
            }
            return d
        case "run_terminal_command":
            let command = R.short(str("command") ?? "")
            let line = str("description").map(TranscriptTail.firstLine) ?? (command.isEmpty ? "Ran a command" : "Ran " + command)
            return made(.command, command, line)
        case "grep":
            let pattern = R.short(str("pattern") ?? "")
            return made(.search, pattern, pattern.isEmpty ? "Searched the code" : "Searched for \"\(pattern)\"")
        case "list_dir":
            let path = R.shortPath(str("target_directory") ?? "")
            return made(.search, path, path.isEmpty ? "Listed files" : "Listed " + path)
        case "web_fetch":
            let url = str("url") ?? ""
            let host = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? R.short(url)
            return made(.web, host, host.isEmpty ? "Fetched a page" : "Fetched " + host)
        case "workflow":
            let what = str("source").map(R.short) ?? titleRest
            return made(.agent, what, what.isEmpty ? "Started a workflow" : "Started a workflow: " + what)
        case "use_tool":
            // MCP tools come as "<server>__<tool>".
            let tool = str("tool_name") ?? ""
            let parts = tool.components(separatedBy: "__")
            let text = R.short(parts.count >= 2 ? parts[0] + " " + parts[1...].joined(separator: "__") : tool)
            let line = parts.count >= 2 ? "Used \(parts[1...].joined(separator: "__")) from \(parts[0])"
                : tool.isEmpty ? "Used a tool" : "Used " + tool
            return made(.other, text.isEmpty ? "use_tool" : text, line)
        case "":
            // Grok's own searches have no tool name ("Web search:", "X search:"); the query comes with the result.
            if call.title.hasPrefix("Web search") || call.title.hasPrefix("X search") || call.kind == "search" {
                if let url = call.url, call.query == nil {
                    let host = URL(string: url)?.host ?? R.short(url)
                    return made(.web, host, host.isEmpty ? "Fetched a page" : "Fetched " + host)
                }
                let query = call.query.map(R.short) ?? titleRest
                let web = call.title.hasPrefix("X search") ? "X" : "the web"
                return made(.web, query, query.isEmpty ? "Searched \(web)" : "Searched \(web) for \"\(query)\"")
            }
            // Only updates, their `tool_call` before the read: nothing to show.
            if call.title.isEmpty, call.kind == nil, call.input.isEmpty { return nil }
            let title = R.short(call.title)
            return made(.other, title, title.isEmpty ? "Used a tool" : "Used " + title)
        default:
            // Unknown tools by their kind; the name is the text.
            let kind: Step.Kind = switch call.kind {
            case "read": .read
            case "edit": .edit
            case "execute": .command
            case "search": .search
            case "fetch": .web
            default: .other
            }
            let text = R.short(name)
            return made(kind, text, "Used " + text)
        }
    }

    // MARK: Parsing

    /// `params.update`, when the line is a session update.
    static func update(_ line: JSONValue) -> JSONValue? {
        guard let method = line["method"]?.string, method == "session/update" || method == "_x.ai/session/update"
        else { return nil }
        return line["params"]?["update"]
    }

    /// `_meta.agentTimestampMs`, else the line's `timestamp` in seconds.
    static func timestamp(_ line: JSONValue) -> Date? {
        if case .number(let ms)? = line["params"]?["_meta"]?["agentTimestampMs"], ms.isFinite {
            return Date(timeIntervalSince1970: ms / 1000)
        }
        if case .number(let s)? = line["timestamp"], s.isFinite { return Date(timeIntervalSince1970: s) }
        return nil
    }
}

private extension GrokTranscript.Item {
    var isPrompt: Bool { if case .prompt = event { true } else { false } }
    var isEnd: Bool { if case .end = event { true } else { false } }
    var isContent: Bool {
        switch event {
        case .reply(let t): !Transcript.collapse(t).isEmpty
        case .step: true
        default: false
        }
    }
}

private extension GrokTranscript.Call {
    /// Takes what a `tool_call` or `tool_call_update` adds. A `tool_call`'s title is the tool's name.
    mutating func merge(_ u: JSONValue, isCall: Bool) {
        let tool = u["_meta"]?["x.ai/tool"]
        if let n = tool?["name"]?.string, !n.isEmpty { name = n }
        if let k = tool?["kind"]?.string ?? u["kind"]?.string, !k.isEmpty { kind = k }
        if let t = u["title"]?.string, !t.isEmpty, !(isCall && !title.isEmpty) { title = t }
        if case .object(let fields)? = u["rawInput"] {
            for (key, value) in fields { input[key] = value }
        }
        guard name == nil, let output = u["rawOutput"] else { return }
        // Web search: `{"action":{"query":…}}` or `{"action":{"url":…}}`. X search: `{"input":"<JSON args>"}`.
        if let action = output["action"] {
            if let q = action["query"]?.string, !q.isEmpty { query = q }
            if let link = action["url"]?.string, !link.isEmpty { url = link }
        } else if let args = output["input"]?.string, args.utf8.count < 16 << 10,
                  let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(args.utf8)) {
            if let q = parsed["query"]?.string, !q.isEmpty { query = q }
        }
    }
}
