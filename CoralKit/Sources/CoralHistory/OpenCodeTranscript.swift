import CoralKit
import Foundation

/// Reads the transcripts Coral's OpenCode plugin writes (`~/Library/Application Support/Coral/opencode/<session>.jsonl`):
/// the same views Coral builds from Claude Code transcripts, Codex rollouts and Copilot logs.
/// Lines are `{"oc":1,"ts":<ms>,"type":"user"|"tool"|"assistant"|"stop",…}`; `stop` ends a turn.
public enum OpenCodeTranscript {
    /// True when any line has `oc` 1 and a string `type`.
    public static func matches(_ lines: [JSONValue]) -> Bool {
        lines.contains { line in
            guard case .number(1)? = line["oc"], line["type"]?.string != nil else { return false }
            return true
        }
    }

    /// True when a `user` or `stop` line is among the lines.
    public static func hasTurnStart(_ lines: [JSONValue]) -> Bool {
        lines.contains { $0["type"]?.string == "user" || $0["type"]?.string == "stop" }
    }

    // MARK: Done card

    /// The turn is the lines after the second-to-last `stop`, through the last `stop`. Without any `stop`
    /// it is everything after the last `user`. A turn Coral started itself has no `user` line.
    public static func turnSummary(_ lines: [JSONValue]) -> TurnSummary? {
        let stops = lines.indices.filter { lines[$0]["type"]?.string == "stop" }
        let turn: [JSONValue]
        if let last = stops.last {
            turn = Array(lines[(stops.count >= 2 ? stops[stops.count - 2] + 1 : 0)...last])
        } else if let user = lines.lastIndex(where: { $0["type"]?.string == "user" }) {
            turn = Array(lines[(user + 1)...])
        } else {
            turn = lines
        }
        guard turn.contains(where: { $0["type"]?.string == "assistant" }) else { return nil }

        var summary: String?
        var raw: String?
        var files: [String] = []
        var cost = 0.0
        for line in turn {
            switch line["type"]?.string {
            case "assistant":
                let text = Transcript.tidy(line["text"]?.string ?? "")
                if !text.isEmpty { summary = text; raw = line["text"]?.string }
                if case .number(let c)? = line["cost"], c > 0 { cost += c }
            case "tool":
                for path in line["files"]?.array?.compactMap({ $0.string }) ?? [] where !path.isEmpty && !files.contains(path) {
                    files.append(path)
                }
            default: break
            }
        }

        var duration: TimeInterval?
        let first = turn.first { $0["type"]?.string == "user" } ?? turn.first
        if let start = first.flatMap(timestamp), let end = turn.last.flatMap(timestamp) {
            duration = max(0, end.timeIntervalSince(start))
        }
        return TurnSummary(summary: summary.map(TurnSummaryReader.shorten), duration: duration,
                           filesChanged: files, costUSD: cost > 0 ? cost : nil, message: raw.map(TurnSummaryReader.message))
    }

    // MARK: Peek and brief

    /// Newest `limit` lines, oldest first.
    public static func peekLines(_ lines: [JSONValue], limit: Int) -> [PeekLine] {
        guard limit > 0 else { return [] }
        var out: [PeekLine] = []
        for line in lines {
            switch line["type"]?.string {
            case "user":
                let text = TranscriptTail.clean(TranscriptTail.firstLine(line["text"]?.string ?? ""))
                if !text.isEmpty { out.append(PeekLine(kind: .prompt, text: text)) }
            case "assistant":
                let text = TranscriptTail.clean(TranscriptTail.firstLine(line["text"]?.string ?? ""))
                if !text.isEmpty { out.append(PeekLine(kind: .text, text: text)) }
            case "tool":
                if let step = step(tool: line["tool"]?.string ?? "", title: line["title"]?.string ?? "") {
                    out.append(PeekLine(kind: .step, text: TranscriptTail.clean(step)))
                }
            default: break
            }
        }
        return Array(out.suffix(limit))
    }

    /// user ≤ 1500 chars, claude ≤ 600 chars (`limits`), steps as in Peek. No plan.
    public static func briefInput(_ lines: [JSONValue], limits: BriefInput.Limits = .brief) -> BriefInput {
        var input = BriefInput()
        for line in lines {
            switch line["type"]?.string {
            case "user":
                let text = limits.fitUser(line["text"]?.string ?? "")
                if !text.isEmpty { input.lines.append(.user(text)) }
            case "assistant":
                let text = limits.fitReply(line["text"]?.string ?? "")
                if !text.isEmpty { input.lines.append(.claude(text)) }
            case "tool":
                if let step = step(tool: line["tool"]?.string ?? "", title: line["title"]?.string ?? "") {
                    input.lines.append(.step(TranscriptTail.clean(step)))
                }
            default: break
            }
        }
        return input
    }

    // MARK: Parsing

    static func timestamp(_ line: JSONValue) -> Date? {
        guard case .number(let ms)? = line["ts"] else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    /// The step text for a `tool` line, or nil when it isn't a step.
    private static func step(tool: String, title: String) -> String? {
        let title = TranscriptTail.firstLine(title)
        func named(_ verb: String) -> String {
            let name = (title as NSString).lastPathComponent
            return name.isEmpty ? verb + " a file" : verb + " " + name
        }
        switch tool {
        case "question": return nil
        case "bash": return title.isEmpty ? "Ran a command" : "Ran " + title
        case "read": return named("Read")
        case "edit", "write", "apply_patch": return named("Edit")
        case "glob", "grep": return title.isEmpty ? "Search" : "Search " + title
        case "task": return title.isEmpty ? "Started a subagent" : "Started a subagent: " + title
        default:
            if tool.isEmpty { return title.isEmpty ? "Used a tool" : title }
            let label = tool.prefix(1).uppercased() + tool.dropFirst()
            return title.isEmpty ? label : label + ": " + title
        }
    }
}
