import CoralKit
import Foundation

/// K8 · a session's token use, read from its own transcript: what Coral already reads for the context meter and the
/// done card's cost, summed over the whole session. Never from a login token or a credentials file.
public struct SessionUsage: Equatable, Sendable {
    /// The newest model the session used ("claude-opus-4-8", "gpt-5-codex"); nil when the file names none.
    public var model: String?
    /// Input not read from cache, output, cache reads and cache writes, over every main-thread reply.
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    /// What those cost at API prices (Claude Code only, every model priced); nil otherwise.
    public var costUSD: Double?
    /// Prompts the person (or Coral) sent.
    public var turns = 0
    /// The newest reply's context: tokens in it, and the window when the file says (Codex). Nil when unknown.
    public var contextTokens: Int?
    public var contextWindow: Int?
    /// The read started past the file's beginning: the sums are of its end only.
    public var cut = false

    public init() {}

    public var total: Int { input + output + cacheRead + cacheWrite }
}

public enum SessionUsageReader {
    /// How much of a transcript's end is read at most.
    public static let maxBytes = 16 << 20

    /// The usage of the session file at `path`; nil when it can't be read or holds nothing Coral knows.
    public static func read(transcriptAt path: String, maxBytes: Int = maxBytes) -> SessionUsage? {
        guard let tail = Transcript.tailSlice(path, maxBytes: maxBytes) else { return nil }
        var usage = read(lines: Transcript.lines(tail.data))
        if tail.start > 0 { usage?.cut = true }
        return usage
    }

    /// The usage of a Claude Code transcript's or a Codex rollout's lines; nil for anything else.
    public static func read(lines: [JSONValue]) -> SessionUsage? {
        CodexRollout.matches(lines) ? codex(lines) : claude(lines)
    }

    private static func n(_ v: JSONValue?) -> Int {
        if case .number(let d) = v, d.isFinite, d > 0, d < 1e15 { return Int(d) }
        return 0
    }

    /// Claude Code writes a reply's usage on each of its content lines: one message id counts once (its last line).
    static func claude(_ lines: [JSONValue]) -> SessionUsage? {
        var out = SessionUsage()
        var seen = false
        // One list in the order the replies were written; a message id written again moves to its newest line.
        var written: [(model: String?, usage: JSONValue)?] = []
        var at: [String: Int] = [:]
        for line in lines where Transcript.isMainThread(line) {
            switch line["type"]?.string {
            case "user":
                if Transcript.isPrompt(line) {
                    out.turns += 1
                    seen = true
                }
            case "assistant":
                guard let message = line["message"], let usage = message["usage"], case .object = usage else { continue }
                let model = message["model"]?.string
                guard model != "<synthetic>" else { continue }
                seen = true
                if let id = message["id"]?.string {
                    if let old = at[id] { written[old] = nil }
                    at[id] = written.count
                }
                written.append((model, usage))
            default: continue
            }
        }
        guard seen else { return nil }
        let messages = written.compactMap { $0 }
        var priced = !messages.isEmpty
        var cost = 0.0
        for m in messages {
            out.input += n(m.usage["input_tokens"])
            out.output += n(m.usage["output_tokens"])
            out.cacheRead += n(m.usage["cache_read_input_tokens"])
            out.cacheWrite += n(m.usage["cache_creation_input_tokens"])
            if let price = m.model.flatMap(Pricing.forModel) { cost += price.cost(of: m.usage) } else { priced = false }
        }
        out.costUSD = priced ? cost : nil
        if let last = messages.last {
            out.model = last.model
            let tokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"].reduce(0) { $0 + n(last.usage[$1]) }
            out.contextTokens = tokens > 0 ? tokens : nil
        }
        return out
    }

    /// Codex writes running totals in each `token_count` event: the newest one is the session's.
    static func codex(_ lines: [JSONValue]) -> SessionUsage? {
        var out = SessionUsage()
        var seen = false
        for line in lines {
            switch line["type"]?.string {
            case "turn_context":
                if let model = line["payload"]?["model"]?.string { out.model = model }
            case "session_meta":
                seen = true
            case "event_msg":
                let payload = line["payload"]
                switch payload?["type"]?.string {
                case "user_message":
                    out.turns += 1
                    seen = true
                case "token_count":
                    guard let info = payload?["info"], case .object = info else { continue }
                    seen = true
                    if let total = info["total_token_usage"], case .object = total {
                        let cached = n(total["cached_input_tokens"])
                        out.input = max(0, n(total["input_tokens"]) - cached)
                        out.cacheRead = cached
                        out.output = n(total["output_tokens"])
                        out.cacheWrite = 0
                    }
                    if let last = info["last_token_usage"], case .object = last {
                        let tokens = n(last["total_tokens"]) - n(last["reasoning_output_tokens"])
                        out.contextTokens = tokens > 0 ? tokens : nil
                    }
                    let window = n(info["model_context_window"])
                    out.contextWindow = window > 0 ? window : nil
                default: continue
                }
            default: continue
            }
        }
        return seen ? out : nil
    }
}

/// K8 · a session file's first lines: the folder it ran in and when it began, so Coral can tell which project a past
/// session belongs to before any of it is handed over.
public struct SessionHead: Equatable, Sendable {
    /// The working folder the file names (Claude Code's `cwd`, Codex's `session_meta.cwd`); nil when it names none.
    public var cwd: String?
    public var startedAt: Date?
    /// The agent's own session id, as the file names it.
    public var id: String?
    public var isCodex = false

    public init(cwd: String? = nil, startedAt: Date? = nil, id: String? = nil, isCodex: Bool = false) {
        self.cwd = cwd
        self.startedAt = startedAt
        self.id = id
        self.isCodex = isCodex
    }

    /// How much of a file's start is read.
    public static let headBytes = 256 << 10

    /// The most of a file's start read to find its folder: a first line can hold a pasted picture.
    public static let headMax = 16 << 20

    /// The head of the file at `path`; nil when it can't be read or names nothing. Reads `maxBytes` first, then twice
    /// as much each time until a whole line names the folder, up to `headMax`.
    public static func read(_ path: String, maxBytes: Int = headBytes) -> SessionHead? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        return read(maxBytes: maxBytes) { count in
            try? handle.seek(toOffset: 0)
            return try? handle.read(upToCount: count)
        }
    }

    /// The same, with the file's first `count` bytes from `start` (fewer at its end).
    public static func read(maxBytes: Int = headBytes, start: (Int) -> Data?) -> SessionHead? {
        var window = max(1, maxBytes)
        while true {
            guard let data = start(window), !data.isEmpty else { return nil }
            let atEnd = data.count < window
            // A read that stopped mid-line leaves that line out.
            var whole = data[...]
            if !atEnd { whole = data.lastIndex(of: 0x0A).map { data[..<$0] } ?? data[data.startIndex..<data.startIndex] }
            let head = read(lines: Transcript.lines(Data(whole)))
            if head?.cwd != nil || atEnd || window >= headMax { return head }
            window = min(window * 2, headMax)
        }
    }

    public static func read(lines: [JSONValue]) -> SessionHead? {
        var head = SessionHead()
        for line in lines {
            if head.startedAt == nil { head.startedAt = Transcript.timestamp(line) }
            if line["type"]?.string == "session_meta" {
                head.isCodex = true
                head.cwd = head.cwd ?? line["payload"]?["cwd"]?.string
                head.id = head.id ?? line["payload"]?["id"]?.string
                if head.startedAt == nil { head.startedAt = Transcript.timestamp(line) }
            } else if line["type"]?.string == "session.start", let cwd = line["data"]?["context"]?["cwd"]?.string {
                // Copilot's log.
                head.cwd = head.cwd ?? cwd
            } else if head.cwd == nil, let cwd = line["cwd"]?.string, Transcript.isMainThread(line) {
                head.cwd = cwd
                head.id = head.id ?? line["sessionId"]?.string
            }
            if head.cwd != nil, head.startedAt != nil { break }
        }
        return head.cwd == nil && head.startedAt == nil ? nil : head
    }
}
