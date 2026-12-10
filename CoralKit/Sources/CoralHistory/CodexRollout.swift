import CoralKit
import Foundation

/// Reads Codex rollout files (`~/.codex/sessions/…/rollout-*.jsonl`): the same views Coral builds from
/// Claude Code transcripts.
public enum CodexRollout {
    private static let topTypes: Set<String> = ["session_meta", "event_msg", "response_item", "turn_context"]

    /// True when the lines look like a rollout: any line whose top-level "type" is "session_meta",
    /// "event_msg", "response_item" or "turn_context".
    public static func matches(_ lines: [JSONValue]) -> Bool {
        lines.contains { line in line["type"]?.string.map(topTypes.contains) ?? false }
    }

    /// True when a `task_started` event is among the lines.
    public static func hasTaskStart(_ lines: [JSONValue]) -> Bool {
        lines.contains { eventType($0) == "task_started" }
    }

    // MARK: Done card

    /// The turn is everything after the last `task_started` (all lines if the tail cut it off).
    public static func turnSummary(_ lines: [JSONValue]) -> TurnSummary? {
        let startIndex = lines.lastIndex { eventType($0) == "task_started" }
        let turn = startIndex.map { Array(lines[($0 + 1)...]) } ?? lines

        var complete: JSONValue?
        var finalAnswer: String?
        var lastAgent: String?
        var files: [String] = []
        for line in turn {
            let payload = line["payload"]
            switch eventType(line) {
            case "task_complete":
                complete = payload
            case "item_completed":
                guard let item = payload?["item"] else { continue }
                switch item["type"]?.string {
                case "AgentMessage":
                    let text = contentText(item["content"])
                    guard !Transcript.collapse(text).isEmpty else { continue }
                    lastAgent = text
                    if item["phase"]?.string == "final_answer" { finalAnswer = text }
                case "FileChange":
                    if case .object(let changes) = item["changes"] {
                        for path in changes.keys.sorted() where !files.contains(path) { files.append(path) }
                    }
                default: break
                }
            default: break
            }
        }
        guard complete != nil || lastAgent != nil else { return nil }

        var raw = complete?["last_agent_message"]?.string
        if raw.map(Transcript.tidy)?.isEmpty != false { raw = finalAnswer ?? lastAgent }
        let text = raw.map(Transcript.tidy)
        let summary = text?.isEmpty == false ? text : nil

        var duration: TimeInterval?
        if case .number(let ms)? = complete?["duration_ms"] {
            duration = max(0, ms / 1000)
        } else if let startIndex, let start = Transcript.timestamp(lines[startIndex]),
                  let end = lines[startIndex...].compactMap(Transcript.timestamp).last {
            duration = max(0, end.timeIntervalSince(start))
        }
        return TurnSummary(summary: summary.map(TurnSummaryReader.shorten), duration: duration,
                           filesChanged: files, costUSD: nil,
                           message: summary == nil ? nil : raw.map(TurnSummaryReader.message), tokens: tokens(turn))
    }

    /// Fresh tokens over the `token_count` events among `lines` (`info.last_token_usage`):
    /// (input − cached input) + output, each clamped to ≥ 0. Nil when there is none.
    public static func tokens(_ lines: [JSONValue]) -> Int? {
        var total: Int?
        for line in lines where eventType(line) == "token_count" {
            guard let fresh = freshTokens(line["payload"]?["info"]?["last_token_usage"]) else { continue }
            total = (total ?? 0) + fresh
        }
        return total
    }

    /// One `last_token_usage` object's fresh tokens; nil when it isn't an object.
    static func freshTokens(_ usage: JSONValue?) -> Int? {
        guard let usage, case .object = usage else { return nil }
        func n(_ v: JSONValue?) -> Int {
            if case .number(let d) = v, d.isFinite, d > 0 { return Int(d) }
            return 0
        }
        return max(0, n(usage["input_tokens"]) - n(usage["cached_input_tokens"])) + n(usage["output_tokens"])
    }

    // MARK: Peek and brief

    /// Newest `limit` lines, oldest first.
    public static func peekLines(_ lines: [JSONValue], limit: Int) -> [PeekLine] {
        guard limit > 0 else { return [] }
        var out: [PeekLine] = []
        for item in items(lines) {
            switch item["type"]?.string {
            case "UserMessage":
                let text = TranscriptTail.clean(firstLine(userText(item)))
                if !text.isEmpty { out.append(PeekLine(kind: .prompt, text: text)) }
            case "AgentMessage":
                let text = TranscriptTail.clean(firstLine(contentText(item["content"])))
                if !text.isEmpty { out.append(PeekLine(kind: .text, text: text)) }
            default:
                if let step = step(item) { out.append(PeekLine(kind: .step, text: TranscriptTail.clean(step))) }
            }
        }
        return Array(out.suffix(limit))
    }

    /// user ≤ 1500 chars, claude ≤ 600 chars (`limits`), steps as in Peek. No plan.
    public static func briefInput(_ lines: [JSONValue], limits: BriefInput.Limits = .brief) -> BriefInput {
        var input = BriefInput()
        for item in items(lines) {
            switch item["type"]?.string {
            case "UserMessage":
                let text = limits.fitUser(userText(item))
                if !text.isEmpty { input.lines.append(.user(text)) }
            case "AgentMessage":
                let text = limits.fitReply(contentText(item["content"]))
                if !text.isEmpty { input.lines.append(.claude(text)) }
            default:
                if let step = step(item) { input.lines.append(.step(TranscriptTail.clean(step))) }
            }
        }
        return input
    }

    // MARK: Parsing

    static func eventType(_ line: JSONValue) -> String? {
        guard line["type"]?.string == "event_msg" else { return nil }
        return line["payload"]?["type"]?.string
    }

    /// The `item` of every `item_completed` event, in order.
    private static func items(_ lines: [JSONValue]) -> [JSONValue] {
        lines.compactMap { eventType($0) == "item_completed" ? $0["payload"]?["item"] : nil }
    }

    /// Text parts joined with "\n"; a plain string content is taken as is.
    static func contentText(_ content: JSONValue?) -> String {
        switch content {
        case .string(let s)?: return s
        case .array(let parts)?:
            return parts.compactMap { part -> String? in
                if case .string(let s) = part { return s }
                return part["text"]?.string
            }.joined(separator: "\n")
        default: return ""
        }
    }

    private static func firstLine(_ s: String) -> String { TranscriptTail.firstLine(s) }

    /// The prompt text; when Codex prepended a "# Files mentioned by the user:" block, only what follows
    /// the "## My request:" line. The text parts Codex puts around a pasted image (`CodexImageTag`) are left out.
    static func userText(_ item: JSONValue) -> String {
        var content = item["content"]
        if case .array(let parts)? = content {
            content = .array(parts.filter { part in !(part["text"]?.string.map(CodexImageTag.isWrapper) ?? false) })
        }
        let text = contentText(content)
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let marker = rows.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## My request:" })
        else { return text }
        return rows[(marker + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The images of a user's `response_item` (`pasted`) when they are this `UserMessage` item's: the item lists
    /// an image in each one's place, and a local one has the same path. Otherwise none: that line was another
    /// message's.
    static func images(_ pasted: [ConversationImage], of item: JSONValue) -> [ConversationImage] {
        guard !pasted.isEmpty else { return [] }
        let listed = (item["content"]?.array ?? []).filter { ["local_image", "image"].contains($0["type"]?.string ?? "") }
        for image in pasted {
            guard image.index < listed.count else { return [] }
            if listed[image.index]["type"]?.string == "local_image", listed[image.index]["path"]?.string != image.path {
                return []
            }
        }
        return pasted
    }

    static func fileName(_ path: String) -> String {
        var p = path
        if p.hasPrefix("file://") { p = String(p.dropFirst(7)) }
        p = p.removingPercentEncoding ?? p
        return (p as NSString).lastPathComponent
    }

    /// The step text for a non-message item, or nil when the item isn't a step.
    private static func step(_ item: JSONValue) -> String? {
        switch item["type"]?.string {
        case "CommandExecution":
            if let cmd = item["parsed_cmd"]?.array?.compactMap({ $0["cmd"]?.string })
                .first(where: { !firstLine($0).isEmpty }) {
                return "Ran " + firstLine(cmd)
            }
            let raw: String?
            switch item["command"] {
            case .string(let s)?: raw = s
            case .array(let a)?: raw = a.last?.string
            default: raw = nil
            }
            if let raw, !firstLine(raw).isEmpty { return "Ran " + firstLine(raw) }
            return "Ran a command"
        case "FileChange":
            guard case .object(let changes)? = item["changes"], !changes.isEmpty else { return "Edited a file" }
            let paths = changes.keys.sorted()
            let first = paths[0]
            let verb: String
            switch changes[first]?["type"]?.string {
            case "add": verb = "Created"
            case "delete": verb = "Deleted"
            default: verb = "Edited"
            }
            let name = fileName(first)
            return paths.count > 1 ? "Edited \(name) and \(paths.count - 1) more" : "\(verb) \(name)"
        case "ImageView":
            guard let path = item["path"]?.string, !fileName(path).isEmpty else { return "Viewed an image" }
            return "Viewed " + fileName(path)
        case "McpToolCall":
            let parts = [item["server"]?.string, item["tool"]?.string].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? "Used a tool" : parts.joined(separator: " ")
        case "Extension":
            guard let path = item["savedPath"]?.string, !fileName(path).isEmpty else { return nil }
            return "Generated " + fileName(path)
        default:
            return nil
        }
    }
}
