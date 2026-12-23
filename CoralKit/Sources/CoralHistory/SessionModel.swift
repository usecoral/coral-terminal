import CoralKit
import Foundation

/// The model a session runs on now and its effort, from the agent's own file: what Chat's header shows, whoever picked
/// the model (Coral's start card, the agent's own default, `/model` mid-session). Never a guess: nil when the file
/// doesn't say.
public struct SessionModel: Equatable, Sendable {
    /// As people know it: "Opus 5.6", "GPT-6.3-Astra", "Gemini 4 Carbon".
    public var name: String
    /// "medium", "xhigh"; nil when the file names none.
    public var effort: String?
    /// When the newest line that says either was written.
    public var at: Date?

    public init(name: String, effort: String? = nil, at: Date? = nil) {
        self.name = name
        self.effort = effort
        self.at = at
    }

    /// The model of the session file at `path`: its newest line that names one. nil when it can't be read or none does.
    public static func read(transcriptAt path: String) -> SessionModel? {
        // Mostly in the last lines; a pasted image or a long tool output can put megabytes after it.
        guard let found = Transcript.tail(path, minBytes: 64 << 10, maxBytes: 16 << 20, until: { read(lines: $0) != nil })
            .flatMap(read(lines:)) else { return nil }
        guard found.effort == nil else { return found }
        // pi names its level apart from its replies, when it changes: a little further back is worth it.
        return Transcript.tail(path, minBytes: 64 << 10, maxBytes: 1 << 20, until: { lines in
            !lines.contains(where: isPiModel) || read(lines: lines)?.effort != nil
        }).flatMap(read(lines:)) ?? found
    }

    /// The newest model the lines name, and the newest effort. A subagent's lines don't count.
    public static func read(lines: [JSONValue]) -> SessionModel? {
        var effort: String?
        var at: Date?
        for line in lines.reversed() where Transcript.isMainThread(line) {
            let said = say(line)
            effort = effort ?? said.effort
            if at == nil, said.name != nil || said.effort != nil { at = Transcript.timestamp(line) }
            guard let name = said.name else { continue }
            if effort == nil, isPiModel(line) {
                effort = lines.last { $0["type"]?.string == "thinking_level_change" }.flatMap { say($0).effort }
            }
            return SessionModel(name: name, effort: effort, at: at)
        }
        return nil
    }

    /// A line that names pi's model.
    private static func isPiModel(_ line: JSONValue) -> Bool {
        line["type"]?.string == "model_change"
            || line["type"]?.string == "message" && line["message"]?["role"]?.string == "assistant"
    }

    /// What one line says of the model and the effort.
    private static func say(_ line: JSONValue) -> (name: String?, effort: String?) {
        let payload = line["payload"]
        let message = line["message"]
        switch line["type"]?.string {
        // Claude Code's reply, with the effort beside it.
        case "assistant":
            return (label(message?["model"]?.string), word(line["effort"]?.string))
        // What Claude Code's own `/model` and `/effort` answered: newer than the last reply until the next one.
        case "user":
            return answered(message?["content"]?.string)
        case "system" where line["subtype"]?.string == "local_command":
            return answered(line["content"]?.string)
        // Codex, at each turn.
        case "turn_context":
            return (label(payload?["model"]?.string), word(payload?["effort"]?.string))
        // pi.
        case "message" where message?["role"]?.string == "assistant":
            return (label(message?["model"]?.string), nil)
        case "model_change":
            return (label(line["modelId"]?.string), nil)
        case "thinking_level_change":
            return (nil, word(line["thinkingLevel"]?.string))
        // Copilot's reply; its helper models (titles, checks) are in other events.
        case "assistant.message":
            return (label(line["data"]?["model"]?.string), nil)
        // Antigravity: the effort is the id's last word ("gemini-4-carbon-medium").
        case "PLANNER_RESPONSE":
            guard let id = line["model"]?.string else { return (nil, nil) }
            guard let dash = id.lastIndex(of: "-"), efforts.contains(String(id[id.index(after: dash)...]))
            else { return (label(id), nil) }
            return (label(String(id[..<dash])), String(id[id.index(after: dash)...]))
        default:
            return (nil, nil)
        }
    }

    private static let efforts: Set<String> = ["minimal", "low", "medium", "high", "xhigh", "max"]

    /// Claude Code's answer to `/model` ("Set model to `Fable 5.2` for this session only") or `/effort` ("Set effort
    /// level to xhigh (this session only): …"). "Kept model as" and "Cancelled" change nothing.
    private static func answered(_ content: String?) -> (name: String?, effort: String?) {
        let tag = "<local-command-stdout>"
        guard let content, content.hasPrefix(tag) else { return (nil, nil) }
        let said = content.dropFirst(tag.count)
        if let m = said.prefixMatch(of: /Set model to `([^`\n]+)`/) { return (clean(String(m.1)), nil) }
        if let m = said.prefixMatch(of: /Set effort level to ([a-z]+)/) { return (nil, String(m.1)) }
        return (nil, nil)
    }

    /// An id as people know it: "claude-opus-5-6" is "Opus 5.6", "gpt-6.3-astra" is "GPT-6.3-Astra",
    /// "gemini-4-carbon" is "Gemini 4 Carbon". Any other id stays as written.
    static func label(_ id: String?) -> String? {
        guard var id = id.flatMap(clean), id != "<synthetic>" else { return nil }
        if let bracket = id.firstIndex(of: "["), bracket != id.startIndex { id = String(id[..<bracket]) }
        var parts = id.split(separator: "-").map(String.init)
        guard parts.count > 1 else { return id }
        switch parts.removeFirst() {
        case "claude":
            // A date at the end isn't part of the name ("claude-haiku-4-5-20251001").
            if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
            let numbers = parts.filter { Int($0) != nil }
            let words = parts.filter { Int($0) == nil }
            guard !words.isEmpty else { return id }
            return (words.map(\.capitalized) + (numbers.isEmpty ? [] : [numbers.joined(separator: ".")])).joined(separator: " ")
        case "gpt":
            return (["GPT"] + parts.map(\.capitalized)).joined(separator: "-")
        case "gemini":
            return (["Gemini"] + parts.map(\.capitalized)).joined(separator: " ")
        default:
            return id
        }
    }

    /// One short line, or nil: the file is the agent's, and the name goes into the header.
    private static func clean(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 60,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
        else { return nil }
        return text
    }

    private static func word(_ text: String?) -> String? {
        guard let text, (1...16).contains(text.count), text.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return text
    }
}
