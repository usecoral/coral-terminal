import CoralKit
import Foundation

/// Reads pi (pi.dev) session files (`~/.pi/agent/sessions/--<folder>--/<time>_<session id>.jsonl`, pi 1.10's
/// `docs/session-format.md`): the same views Coral builds from Claude Code transcripts and the other agents' logs.
/// A header line (`{"type":"session","version":3,"id":…,"cwd":…}`), then one entry per line, each with an `id` and a
/// `parentId`: entries form a tree, and the conversation is the branch that ends at the newest entry (`/tree` can
/// go back and branch). A `message` entry holds a `user` prompt (a string or text blocks), an `assistant` message
/// (text, thinking and `toolCall` blocks, its `usage` and a `stopReason`: `toolUse` while the turn goes on), or a
/// `toolResult`. pi's own system messages, model changes and extension entries are not part of the conversation.
public enum PiTranscript {
    typealias Step = ConversationEntry.Step

    /// One thing in the session, with its time.
    struct Item {
        enum Event {
            case prompt(String)
            case reply(String)
            case step(Call)
            /// The assistant stopped for good: done, cut off, failed or stopped by the person (Esc).
            case end(stop: String)
        }
        var at: Date?
        var event: Event
        /// An assistant message's tokens (`input` + `output`, cache reads left out), on its first item.
        var tokens: Int? = nil
        /// An assistant message's cost in dollars (`usage.cost.total`), on its first item.
        var costUSD: Double? = nil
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

    /// True when any line is a pi session header or message entry.
    public static func matches(_ lines: [JSONValue]) -> Bool {
        lines.contains { isHeader($0) || isMessage($0) }
    }

    /// True when a user prompt is among the lines.
    public static func hasTurnStart(_ lines: [JSONValue]) -> Bool {
        branch(lines).contains { role($0) == "user" }
    }

    // MARK: Items

    /// The lines of the conversation's current branch as prompts, replies, steps and ends, oldest first.
    static func items(_ lines: [JSONValue]) -> [Item] {
        var items: [Item] = []
        let lines = conversation(lines)
        for line in lines {
            guard let message = line["message"] else { continue }
            let at = timestamp(line)
            switch message["role"]?.string {
            case "user":
                let text = self.text(message["content"])
                if !Transcript.collapse(text).isEmpty { items.append(Item(at: at, event: .prompt(text))) }
            case "assistant":
                let first = items.count
                for block in message["content"]?.array ?? [] {
                    switch block["type"]?.string {
                    case "text":
                        if let text = block["text"]?.string, !Transcript.collapse(text).isEmpty {
                            items.append(Item(at: at, event: .reply(text)))
                        }
                    case "toolCall":
                        guard let name = block["name"]?.string, !name.isEmpty else { continue }
                        var args: [String: JSONValue] = [:]
                        if case .object(let o)? = block["arguments"] { args = o }
                        items.append(Item(at: at, event: .step(Call(name: name, args: args))))
                    default:
                        break
                    }
                }
                let stop = message["stopReason"]?.string ?? "stop"
                if !["toolUse", "pending", "deferred"].contains(stop) { items.append(Item(at: at, event: .end(stop: stop))) }
                let usage = message["usage"]
                let tokens = count(usage?["input"]).flatMap { i in count(usage?["output"]).map { i + $0 } }
                let cost = number(usage?["cost"]?["total"]).flatMap { $0.isFinite && $0 >= 0 && $0 < 1e6 ? $0 : nil }
                if tokens != nil || cost != nil {
                    if first < items.count {
                        items[first].tokens = tokens
                        items[first].costUSD = cost
                    } else {
                        items.append(Item(at: at, event: .reply(""), tokens: tokens, costUSD: cost))
                    }
                }
            default:
                break
            }
        }
        return items
    }

    /// Whether the newest turn ended, from the file alone: a prompt or a tool result starts or continues one; an
    /// assistant message ends it unless it stopped to use a tool. Nil when no message decides.
    public static func turnEnded(_ lines: [JSONValue]) -> Bool? {
        for line in conversation(lines).reversed() {
            guard let message = line["message"] else { continue }
            switch message["role"]?.string {
            case "user", "toolResult": return false
            case "assistant":
                let stop = message["stopReason"]?.string ?? "stop"
                return !["toolUse", "pending", "deferred"].contains(stop)
            default: continue
            }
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
        var cost: Double?
        for item in turn {
            if let t = item.tokens { tokens = (tokens ?? 0) + t }
            if let c = item.costUSD { cost = (cost ?? 0) + c }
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
                           filesChanged: files, costUSD: cost, message: raw.map(TurnSummaryReader.message),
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
            case .end: break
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
            case .end: break
            }
        }
        return input
    }

    // MARK: Steps

    /// The step for a tool call, by pi's built-in tools (`read`, `write`, `edit`, `bash`, `grep`, `find`, `ls`);
    /// an MCP tool (`mcp__<server>__<tool>`) or one an extension added shows by its name.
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
        case "read":
            let path = R.shortPath(str("path") ?? "")
            return made(.read, path, path.isEmpty ? "Read a file" : "Read " + path)
        case "write":
            let full = str("path") ?? ""
            let path = R.shortPath(full)
            var d = made(.edit, path, "Wrote " + (path.isEmpty ? "a file" : path), edited: full.isEmpty ? [] : [full])
            d.step.added = call.args["content"]?.string.map(R.lineCount)
            return d
        case "edit":
            let full = str("path") ?? ""
            let path = R.shortPath(full)
            var d = made(.edit, path, "Edited " + (path.isEmpty ? "a file" : path), edited: full.isEmpty ? [] : [full])
            let edits = call.args["edits"]?.array ?? []
            if !edits.isEmpty {
                d.step.added = edits.reduce(0) { $0 + R.lineCount($1["newText"]?.string ?? "") }
                d.step.removed = edits.reduce(0) { $0 + R.lineCount($1["oldText"]?.string ?? "") }
            }
            return d
        case "bash", "powershell":
            let command = R.short(str("command") ?? "")
            return made(.command, command, command.isEmpty ? "Ran a command" : "Ran " + command)
        case "grep", "find":
            let query = R.short(str("pattern", "query") ?? "")
            return made(.search, query, query.isEmpty ? "Searched the code" : "Searched for \"\(query)\"")
        case "ls":
            let path = R.shortPath(str("path") ?? "")
            return made(.search, path, path.isEmpty ? "Listed files" : "Listed " + path)
        default:
            let name = R.short(call.name)
            return made(.other, name, "Used " + name)
        }
    }

    // MARK: Parsing

    static func isHeader(_ line: JSONValue) -> Bool {
        line["type"]?.string == "session" && number(line["version"]) != nil && line["cwd"]?.string != nil
    }

    static func isMessage(_ line: JSONValue) -> Bool {
        line["type"]?.string == "message" && line["id"]?.string != nil && line["message"]?["role"]?.string != nil
    }

    static func role(_ line: JSONValue) -> String? {
        isMessage(line) ? line["message"]?["role"]?.string : nil
    }

    /// The entries on the branch that ends at the newest one, oldest first. A branch reaching past the lines read
    /// (a file's tail) keeps every older line before where it was cut, since nothing tells them apart there.
    static func branch(_ lines: [JSONValue]) -> [JSONValue] {
        var parent: [String: String] = [:]
        var order: [String] = []
        for line in lines {
            guard let id = line["id"]?.string, line["type"]?.string != "session" else { continue }
            if parent[id] == nil { order.append(id) }
            parent[id] = line["parentId"]?.string ?? ""
        }
        guard let leaf = order.last else { return [] }
        var onBranch: Set<String> = []
        var id: String? = leaf
        var cutAt: String?
        for _ in 0..<order.count {
            guard let current = id, onBranch.insert(current).inserted else { break }
            let up = parent[current] ?? ""
            if up.isEmpty { break }
            if parent[up] == nil { cutAt = current; break }
            id = up
        }
        let firstKept = cutAt.flatMap { order.firstIndex(of: $0) }
        var out: [JSONValue] = []
        var index = 0
        for line in lines {
            guard let id = line["id"]?.string, line["type"]?.string != "session" else { continue }
            defer { index += 1 }
            if onBranch.contains(id) || (firstKept.map { index < $0 } ?? false) { out.append(line) }
        }
        return out
    }

    /// The branch without the messages pi took out of the context (a `context_edit` with no replacement): a failed
    /// reply pi retries (its auto-retry), so the retry, not the error, is what the turn shows.
    static func conversation(_ lines: [JSONValue]) -> [JSONValue] {
        let lines = branch(lines)
        var omitted: Set<String> = []
        for line in lines where line["type"]?.string == "context_edit" {
            if case .null? = line["replacement"], let target = line["targetId"]?.string { omitted.insert(target) }
        }
        guard !omitted.isEmpty else { return lines }
        return lines.filter { line in line["id"]?.string.map { !omitted.contains($0) } ?? true }
    }

    /// A message's text: the string itself, or its text blocks joined.
    static func text(_ content: JSONValue?) -> String {
        if let s = content?.string { return s }
        return (content?.array ?? []).compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }
            .joined(separator: "\n")
    }

    static func number(_ value: JSONValue?) -> Double? {
        if case .number(let d)? = value { return d }
        return nil
    }

    static func count(_ value: JSONValue?) -> Int? {
        guard let d = number(value), d.isFinite, d >= 0, d < 1e12 else { return nil }
        return Int(d)
    }

    private static let iso = Date.ISO8601FormatStyle()
    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func timestamp(_ line: JSONValue) -> Date? {
        guard let s = line["timestamp"]?.string else { return nil }
        return (try? isoFractional.parse(s)) ?? (try? iso.parse(s))
    }
}

private extension PiTranscript.Item {
    var isPrompt: Bool { if case .prompt = event { true } else { false } }
    var isContent: Bool {
        switch event {
        case .reply(let t): !Transcript.collapse(t).isEmpty
        case .step: true
        default: false
        }
    }
}
