import CoralKit
import Foundation

/// Reads Antigravity CLI (`agy`) transcripts (`~/.gemini/antigravity-cli/brain/<conversation>/.system_generated/logs/
/// transcript_full.jsonl`): the same views Coral builds from Claude Code transcripts and the other agents' logs.
/// One step per line: `{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE",
/// "created_at":"2026-12-08T10:15:08Z","content":"<USER_REQUEST>\n…\n</USER_REQUEST>…"}`. A `USER_EXPLICIT`
/// `USER_INPUT` is the user's prompt (a hook's injected message is `SYSTEM_SDK`, never the user's); a `MODEL`
/// `PLANNER_RESPONSE` carries the reply (`content`), its `tool_calls` (`[{name, args}]`) and its tokens; `GENERIC`
/// steps are tool results, `CANCELED` when the user pressed Esc. agy writes no turn end: a turn runs to the next
/// prompt. See terminal/docs/antigravity.md.
public enum AntigravityTranscript {
    typealias Step = ConversationEntry.Step

    /// One thing in the transcript, with its time.
    struct Item {
        enum Event {
            case prompt(String)
            case reply(String)
            case step(Call)
            /// A tool result the user cancelled (Esc): the turn ended there.
            case cancelled
        }
        var at: Date?
        var event: Event
        /// A `PLANNER_RESPONSE`'s fresh tokens (`input_tokens` leaves out cache reads, `output_tokens`), on its
        /// first item.
        var tokens: Int? = nil
    }

    struct Call {
        var name: String
        var args: [String: JSONValue]
    }

    /// A step as the phone and Peek show it, and the absolute paths it edited.
    struct Described {
        var step: Step
        /// Peek's wording: "Read api.ts", "Ran npm test".
        var line: String
        var edited: [String]
    }

    /// True when any line is an agy transcript step.
    public static func matches(_ lines: [JSONValue]) -> Bool {
        lines.contains { isStep($0) }
    }

    /// True when a user prompt is among the lines.
    public static func hasTurnStart(_ lines: [JSONValue]) -> Bool {
        lines.contains { isPrompt($0) }
    }

    // MARK: Items

    /// The lines as prompts, replies, steps and cancels, oldest first.
    static func items(_ lines: [JSONValue]) -> [Item] {
        var items: [Item] = []
        for line in lines where isStep(line) {
            let at = timestamp(line)
            let type = line["type"]?.string
            if isPrompt(line) {
                let text = request(line["content"]?.string ?? "")
                if !text.isEmpty { items.append(Item(at: at, event: .prompt(text))) }
            } else if line["source"]?.string == "MODEL", type == "PLANNER_RESPONSE" {
                let first = items.count
                if let text = line["content"]?.string, !Transcript.collapse(text).isEmpty {
                    items.append(Item(at: at, event: .reply(text)))
                }
                for call in line["tool_calls"]?.array ?? [] {
                    guard let name = call["name"]?.string, !name.isEmpty else { continue }
                    var args: [String: JSONValue] = [:]
                    if case .object(let o)? = call["args"] { args = o }
                    items.append(Item(at: at, event: .step(Call(name: name, args: args))))
                }
                if let tokens = tokens(line) {
                    if first < items.count { items[first].tokens = tokens }
                    else { items.append(Item(at: at, event: .reply(""), tokens: tokens)) }
                }
            } else if line["status"]?.string == "CANCELED", type == "GENERIC" {
                items.append(Item(at: at, event: .cancelled))
            }
        }
        return items
    }

    /// Whether the newest turn ended, from the file alone (for a tab whose hooks never reach Coral): a prompt
    /// starts one; a reply with no tool calls, or a step the user cancelled, ends it. Nil when no line decides.
    public static func turnEnded(_ lines: [JSONValue]) -> Bool? {
        for line in lines.reversed() where isStep(line) {
            if isPrompt(line) { return false }
            let type = line["type"]?.string
            if line["status"]?.string == "CANCELED" { return true }
            guard line["source"]?.string == "MODEL", type == "PLANNER_RESPONSE" else { continue }
            return (line["tool_calls"]?.array ?? []).isEmpty
        }
        return nil
    }

    // MARK: Done card

    /// The turn holding the newest reply or step: from its prompt to the file's end (or the next prompt). Nil when
    /// there is none, or when a newer prompt has nothing after it yet.
    static func turnSummary(_ lines: [JSONValue]) -> TurnSummary? {
        let all = items(lines)
        guard let c = all.lastIndex(where: { $0.isContent }) else { return nil }
        if all[(c + 1)...].contains(where: { $0.isPrompt }) { return nil }
        let start = all[..<c].lastIndex { $0.isPrompt }
        let turn = all[((start ?? -1) + 1)...]
        var raw: String?
        var files: [String] = []
        var tokens: Int?
        for item in turn {
            if let t = item.tokens { tokens = (tokens ?? 0) + t }
            switch item.event {
            case .reply(let text):
                if !Transcript.tidy(text).isEmpty { raw = text }
            case .step(let call):
                for path in describe(call)?.edited ?? [] where !files.contains(path) { files.append(path) }
            default: break
            }
        }
        var duration: TimeInterval?
        if let first = start.flatMap({ all[$0].at }) ?? turn.first?.at, let last = turn.compactMap(\.at).last {
            duration = max(0, last.timeIntervalSince(first))
        }
        return TurnSummary(summary: raw.map { TurnSummaryReader.shorten(Transcript.tidy($0)) }, duration: duration,
                           filesChanged: files, costUSD: nil, message: raw.map(TurnSummaryReader.message),
                           tokens: tokens)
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
            case .cancelled: break
            }
        }
        return Array(out.suffix(limit))
    }

    /// user ≤ 1500 chars, agent ≤ 600 chars (`limits`), steps as in Peek.
    static func briefInput(_ lines: [JSONValue], limits: BriefInput.Limits = .brief) -> BriefInput {
        var input = BriefInput()
        for item in items(lines) {
            switch item.event {
            case .prompt(let text):
                let text = limits.fitUser(text)
                if !text.isEmpty { input.lines.append(.user(text)) }
            case .reply(let text):
                let text = limits.fitReply(text)
                if !text.isEmpty { input.lines.append(.claude(text)) }
            case .step(let call):
                if let d = describe(call) { input.lines.append(.step(TranscriptTail.clean(d.line))) }
            case .cancelled: break
            }
        }
        return input
    }

    // MARK: Steps

    /// The step for a tool call; nil for questions and agy's own bookkeeping tools.
    static func describe(_ call: Call) -> Described? {
        typealias R = ConversationReader
        func str(_ keys: String...) -> String? {
            for key in keys {
                if let s = call.args[key]?.string, !TranscriptTail.firstLine(s).isEmpty { return s }
            }
            return nil
        }
        func made(_ kind: Step.Kind, _ text: String, _ line: String, edited: [String] = []) -> Described {
            Described(step: Step(kind: kind, text: text), line: line, edited: edited)
        }
        switch call.name {
        case "ask_question", "ask_permission", "notify_user", "task_boundary":
            return nil
        case "read_file", "view_file", "view_code_item", "view_content_chunk":
            let path = R.shortPath(str("Path", "AbsolutePath", "File") ?? "")
            return made(.read, path, path.isEmpty ? "Read a file" : "Read " + path)
        case "write_file", "create_file", "write_to_file":
            let full = str("Path", "TargetFile") ?? ""
            let path = R.shortPath(full)
            var d = made(.edit, path, "Wrote " + (path.isEmpty ? "a file" : path), edited: full.isEmpty ? [] : [full])
            d.step.added = call.args["Content"]?.string.map(R.lineCount)
            return d
        case "edit_file", "replace_file_content", "multi_replace_file_content":
            let full = str("Path", "TargetFile") ?? ""
            let path = R.shortPath(full)
            var d = made(.edit, path, "Edited " + (path.isEmpty ? "a file" : path), edited: full.isEmpty ? [] : [full])
            if let old = call.args["Target"]?.string, let new = call.args["Replacement"]?.string {
                (d.step.added, d.step.removed) = (R.lineCount(new), R.lineCount(old))
            }
            return d
        case "delete_file":
            let full = str("Path") ?? ""
            let path = R.shortPath(full)
            return made(.edit, path, "Deleted " + (path.isEmpty ? "a file" : path), edited: full.isEmpty ? [] : [full])
        case "run_command":
            let command = R.short(str("CommandLine") ?? "")
            let line = str("toolSummary").map(TranscriptTail.firstLine) ?? (command.isEmpty ? "Ran a command" : "Ran " + command)
            return made(.command, command, line)
        case "command_status", "read_terminal", "send_command_input":
            return nil
        case "grep_search", "find_by_name", "codebase_search":
            let query = R.short(str("Query", "Pattern", "SearchPattern") ?? "")
            return made(.search, query, query.isEmpty ? "Searched the code" : "Searched for \"\(query)\"")
        case "list_dir":
            let path = R.shortPath(str("DirectoryPath", "Path") ?? "")
            return made(.search, path, path.isEmpty ? "Listed files" : "Listed " + path)
        case "search_web":
            let query = R.short(str("query", "Query") ?? "")
            return made(.web, query, query.isEmpty ? "Searched the web" : "Searched the web for \"\(query)\"")
        case "read_url_content":
            let url = str("Url", "url") ?? ""
            let host = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? R.short(url)
            return made(.web, host, host.isEmpty ? "Fetched a page" : "Fetched " + host)
        default:
            let name = R.short(call.name)
            if call.name.hasPrefix("browser_") { return made(.web, name, "Used the browser") }
            return made(.other, name, "Used " + name)
        }
    }

    // MARK: Parsing

    static func isStep(_ line: JSONValue) -> Bool {
        line["step_index"] != nil && line["source"]?.string != nil && line["type"]?.string != nil
    }

    static func isPrompt(_ line: JSONValue) -> Bool {
        line["source"]?.string == "USER_EXPLICIT" && line["type"]?.string == "USER_INPUT"
    }

    /// The text inside `<USER_REQUEST>…</USER_REQUEST>`, else the whole content, trimmed.
    static func request(_ content: String) -> String {
        guard let open = content.range(of: "<USER_REQUEST>"),
              let close = content.range(of: "</USER_REQUEST>", range: open.upperBound..<content.endIndex)
        else { return content.trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(content[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// agy 1.5 writes the counts as strings (`"input_tokens":"18510"`, seen 2026-12-08); numbers count too.
    static func tokens(_ line: JSONValue) -> Int? {
        func n(_ key: String) -> Int? {
            switch line[key] {
            case .number(let d)? where d.isFinite && d >= 0 && d < 1e12: return Int(d)
            case .string(let s)?: return Int(s).flatMap { $0 >= 0 && $0 < 1_000_000_000_000 ? $0 : nil }
            default: return nil
            }
        }
        guard let input = n("input_tokens"), let output = n("output_tokens") else { return nil }
        return input + output
    }

    private static let iso = Date.ISO8601FormatStyle()
    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func timestamp(_ line: JSONValue) -> Date? {
        guard let s = line["created_at"]?.string else { return nil }
        return (try? iso.parse(s)) ?? (try? isoFractional.parse(s))
    }
}

private extension AntigravityTranscript.Item {
    var isPrompt: Bool { if case .prompt = event { true } else { false } }
    var isContent: Bool {
        switch event {
        case .reply(let t): !Transcript.collapse(t).isEmpty
        case .step: true
        default: false
        }
    }
}
