import CoralKit
import Foundation

/// The last few things an agent did, for Peek. Built from the transcript's main thread.
public struct PeekLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case prompt, step, text }
    public let kind: Kind
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public enum TranscriptTail {
    static let maxBytes = 512 << 10
    static let maxLength = 120

    /// Reads the last 512 KB and returns up to `limit` newest lines, oldest first.
    public static func lines(transcriptAt path: String, limit: Int = 4) -> [PeekLine] {
        guard limit > 0, let all = Transcript.tail(path, minBytes: maxBytes, until: { lines in
            !lines.isEmpty && (CodexRollout.matches(lines) ? CodexRollout.peekLines(lines, limit: limit).count >= limit
                : CopilotEvents.matches(lines) ? CopilotEvents.peekLines(lines, limit: limit).count >= limit
                : OpenCodeTranscript.matches(lines) ? OpenCodeTranscript.hasTurnStart(lines)
                : GrokTranscript.matches(lines) ? GrokTranscript.peekLines(lines, limit: limit).count >= limit
                : AntigravityTranscript.matches(lines) ? AntigravityTranscript.peekLines(lines, limit: limit).count >= limit
                : PiTranscript.matches(lines) ? PiTranscript.peekLines(lines, limit: limit).count >= limit : true)
        }) else { return [] }
        return lines(from: all, limit: limit)
    }

    public static func lines(from data: Data, limit: Int = 4) -> [PeekLine] {
        lines(from: Transcript.lines(data), limit: limit)
    }

    public static func lines(from all: [JSONValue], limit: Int = 4) -> [PeekLine] {
        guard limit > 0 else { return [] }
        if CodexRollout.matches(all) { return CodexRollout.peekLines(all, limit: limit) }
        if CopilotEvents.matches(all) { return CopilotEvents.peekLines(all, limit: limit) }
        if OpenCodeTranscript.matches(all) { return OpenCodeTranscript.peekLines(all, limit: limit) }
        if GrokTranscript.matches(all) { return GrokTranscript.peekLines(all, limit: limit) }
        if AntigravityTranscript.matches(all) { return AntigravityTranscript.peekLines(all, limit: limit) }
        if PiTranscript.matches(all) { return PiTranscript.peekLines(all, limit: limit) }
        var out: [PeekLine] = []
        for line in all where Transcript.isMainThread(line) {
            switch line["type"]?.string {
            case "user":
                guard line["isMeta"]?.bool != true, let raw = Transcript.promptText(line) else { continue }
                out.append(PeekLine(kind: .prompt, text: clean(promptLabel(raw))))
            case "assistant":
                for block in line["message"]?["content"]?.array ?? [] {
                    switch block["type"]?.string {
                    case "text", "thinking":
                        let text = clean(firstLine(Transcript.saidText(block, in: line) ?? ""))
                        if !text.isEmpty { out.append(PeekLine(kind: .text, text: text)) }
                    case "tool_use":
                        let text = clean(describe(tool: block["name"]?.string ?? "", input: block["input"] ?? .null))
                        out.append(PeekLine(kind: .step, text: text))
                    default: break
                    }
                }
            default: break
            }
        }
        return Array(out.suffix(limit))
    }

    /// "• Read emails/OrderConfirmation.tsx"-style label for one tool call (without the bullet).
    public static func describe(tool: String, input: JSONValue) -> String {
        func str(_ key: String) -> String? {
            guard let s = input[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        func path(_ key: String) -> String? {
            str(key).map { $0.split(separator: "/").suffix(2).joined(separator: "/") }.flatMap { $0.isEmpty ? nil : $0 }
        }
        switch tool {
        case "Bash":
            if let d = str("description") { return d }
            return str("command").map { "Ran " + firstLine($0) } ?? "Ran a command"
        case "Read": return path("file_path").map { "Read " + $0 } ?? "Read a file"
        case "Edit", "MultiEdit": return path("file_path").map { "Edited " + $0 } ?? "Edited a file"
        case "Write": return path("file_path").map { "Wrote " + $0 } ?? "Wrote a file"
        case "NotebookEdit": return path("notebook_path").map { "Edited " + $0 } ?? "Edited a notebook"
        case "Grep": return str("pattern").map { "Searched for \"\($0)\"" } ?? "Searched the code"
        case "Glob": return str("pattern").map { "Listed " + $0 } ?? "Listed files"
        case "WebFetch":
            return str("url").flatMap { URL(string: $0)?.host }.map { "Fetched " + $0 } ?? "Fetched a page"
        case "WebSearch": return str("query").map { "Searched the web for \"\($0)\"" } ?? "Searched the web"
        case "Task", "Agent":
            return str("description").map { "Started a subagent: " + $0 } ?? "Started a subagent"
        case "TodoWrite": return "Updated the plan"
        case "AskUserQuestion": return "Asked a question"
        default:
            // MCP tools are named mcp__<server>__<tool>.
            let parts = tool.components(separatedBy: "__")
            if parts.count >= 3, parts[0] == "mcp" {
                return "Used \(parts[2...].joined(separator: "__")) from \(parts[1])"
            }
            return tool.isEmpty ? "Used a tool" : "Used \(tool)"
        }
    }

    /// A slash command shows as its name ("/review"); anything else as its first non-empty line.
    private static func promptLabel(_ raw: String) -> String {
        commandName(raw) ?? firstLine(raw)
    }

    /// "/review" for a slash-command prompt (its `<command-name>`), else nil.
    public static func commandName(_ raw: String) -> String? {
        guard let open = raw.range(of: "<command-name>"),
              let close = raw.range(of: "</command-name>", range: open.upperBound..<raw.endIndex) else { return nil }
        let name = raw[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return nil }
        return name.hasPrefix("/") ? name : "/" + name
    }

    static func firstLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(String.init) ?? ""
    }

    /// Trimmed, whitespace collapsed, at most 120 characters with "…".
    static func clean(_ s: String) -> String {
        let text = Transcript.collapse(s)
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
