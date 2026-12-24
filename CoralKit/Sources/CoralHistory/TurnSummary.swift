import CoralKit
import Foundation

/// What the agent's last turn did, read from its transcript when it stops.
public struct TurnSummary: Equatable, Sendable {
    /// The turn's last assistant text, markdown kept and tidied (`Transcript.tidy`), at most 240 characters
    /// (cut at a sentence end if one falls in 120…240, else at a word boundary, with "…"). Nil when the
    /// turn has no text.
    public var summary: String?
    /// From the prompt's timestamp to the last timestamped line of the turn. Nil if either is missing.
    public var duration: TimeInterval?
    /// Absolute paths edited in the turn (Edit, MultiEdit, Write: input.file_path; NotebookEdit:
    /// input.notebook_path), unique, in first-edit order.
    public var filesChanged: [String]
    /// API-equivalent cost of the turn's main-thread messages. Nil if any counted message has a model
    /// without a known price, or no usage at all.
    public var costUSD: Double?
    /// The same last assistant text in full, line breaks kept (`Transcript.tidyLines`, at most 20 000
    /// characters), for the done card's "Read all". Nil when the turn has no text.
    public var message: String? = nil
    /// Why the turn ended early (`StopFailure`: the model or API error), shown instead of a summary.
    public var failure: String? = nil
    /// Fresh tokens the turn used: input not read from cache + cache writes + output. Nil when unknown.
    public var tokens: Int? = nil
    /// How the agent's tool was paid for when the turn was stored (`UsageStore.billing(for:)`); nil when unknown.
    public var billing: Billing? = nil

    public init(summary: String?, duration: TimeInterval?, filesChanged: [String], costUSD: Double?,
                message: String? = nil, failure: String? = nil, tokens: Int? = nil, billing: Billing? = nil) {
        self.summary = summary
        self.duration = duration
        self.filesChanged = filesChanged
        self.costUSD = costUSD
        self.message = message
        self.failure = failure
        self.tokens = tokens
        self.billing = billing
    }
}

public enum TurnSummaryReader {
    static let maxBytes = 4 << 20

    /// Reads at most the last 4 MB of the file (skip the first, partial line if the read started
    /// mid-file). Nil when the file can't be read or has no assistant line after the last prompt.
    public static func read(transcriptAt path: String) -> TurnSummary? {
        guard let lines = Transcript.tail(path, minBytes: maxBytes, until: { lines in
            !lines.isEmpty && (CodexRollout.matches(lines) ? CodexRollout.hasTaskStart(lines)
                : CopilotEvents.matches(lines) ? CopilotEvents.hasTurnStart(lines)
                : OpenCodeTranscript.matches(lines) ? OpenCodeTranscript.hasTurnStart(lines)
                : GrokTranscript.matches(lines) ? GrokTranscript.hasTurnStart(lines)
                : AntigravityTranscript.matches(lines) ? AntigravityTranscript.hasTurnStart(lines)
                : PiTranscript.matches(lines) ? PiTranscript.hasTurnStart(lines) : true)
        }) else { return nil }
        return parse(lines)
    }

    public static func parse(_ data: Data) -> TurnSummary? {
        parse(Transcript.lines(data))
    }

    public static func parse(_ all: [JSONValue]) -> TurnSummary? {
        if CodexRollout.matches(all) { return CodexRollout.turnSummary(all) }
        if CopilotEvents.matches(all) { return CopilotEvents.turnSummary(all) }
        if OpenCodeTranscript.matches(all) { return OpenCodeTranscript.turnSummary(all) }
        if GrokTranscript.matches(all) { return GrokTranscript.turnSummary(all) }
        if AntigravityTranscript.matches(all) { return AntigravityTranscript.turnSummary(all) }
        if PiTranscript.matches(all) { return PiTranscript.turnSummary(all) }
        let lines = all.filter(Transcript.isMainThread)
        let promptIndex = lines.lastIndex(where: Transcript.isPrompt)
        let turn = promptIndex.map { Array(lines[($0 + 1)...]) } ?? lines
        guard turn.contains(where: { $0["type"]?.string == "assistant" }) else { return nil }

        var summary: String?
        var raw: String?
        var files: [String] = []
        // Usage per API message id; one message is often split over several lines.
        var usages: [String: (model: String?, usage: JSONValue)] = [:]
        var anonymous = 0
        for line in turn where line["type"]?.string == "assistant" {
            let message = line["message"]
            for block in message?["content"]?.array ?? [] {
                switch block["type"]?.string {
                case "text":
                    let text = Transcript.tidy(block["text"]?.string ?? "")
                    if !text.isEmpty { summary = text; raw = block["text"]?.string }
                case "tool_use":
                    if let path = editedPath(tool: block["name"]?.string, input: block["input"]),
                       !files.contains(path) {
                        files.append(path)
                    }
                default: break
                }
            }
            if let usage = message?["usage"] {
                let key: String
                if let id = message?["id"]?.string { key = id } else { anonymous += 1; key = "#\(anonymous)" }
                usages[key] = (message?["model"]?.string, usage)
            }
        }

        var duration: TimeInterval?
        if let promptIndex, let start = Transcript.timestamp(lines[promptIndex]),
           let end = turn.compactMap(Transcript.timestamp).last {
            duration = max(0, end.timeIntervalSince(start))
        }

        return TurnSummary(summary: summary.map(shorten), duration: duration, filesChanged: files,
                           costUSD: cost(usages.values.map { $0 }), message: raw.map(message),
                           tokens: tokens(usages.values.map { $0 }))
    }

    private static func editedPath(tool: String?, input: JSONValue?) -> String? {
        let path: String?
        switch tool {
        case "Edit", "MultiEdit", "Write": path = input?["file_path"]?.string
        case "NotebookEdit": path = input?["notebook_path"]?.string
        default: path = nil
        }
        return path?.isEmpty == false ? path : nil
    }

    /// Sum over messages; `<synthetic>` messages (written by Claude Code, not the API) are skipped.
    static func cost(_ messages: [(model: String?, usage: JSONValue)]) -> Double? {
        var total = 0.0
        var counted = 0
        for m in messages where m.model != "<synthetic>" {
            guard let model = m.model, let price = Pricing.forModel(model) else { return nil }
            total += price.cost(of: m.usage)
            counted += 1
        }
        return counted > 0 ? total : nil
    }

    /// Fresh tokens over messages: input + cache writes + output (missing fields count 0; cache reads excluded).
    /// `<synthetic>` messages are skipped. Nil when no counted message had usage.
    static func tokens(_ messages: [(model: String?, usage: JSONValue)]) -> Int? {
        var total = 0
        var counted = 0
        for m in messages where m.model != "<synthetic>" {
            total += freshTokens(m.usage)
            counted += 1
        }
        return counted > 0 ? total : nil
    }

    /// One Claude `usage` object's fresh tokens: `input_tokens + cache_creation_input_tokens + output_tokens`.
    static func freshTokens(_ usage: JSONValue) -> Int {
        func n(_ v: JSONValue?) -> Int {
            if case .number(let d) = v, d.isFinite, d > 0 { return Int(d) }
            return 0
        }
        return n(usage["input_tokens"]) + n(usage["cache_creation_input_tokens"]) + n(usage["output_tokens"])
    }

    /// The full message kept for the done card: `Transcript.tidyLines`, at most 20 000 characters.
    public static func message(_ raw: String) -> String {
        let text = Transcript.tidyLines(raw)
        return text.count > 20_000 ? String(text.prefix(20_000)) + "…" : text
    }

    /// At most 240 characters: a sentence end in 120…240 if there is one, else a word boundary plus "…".
    public static func shorten(_ text: String) -> String {
        let chars = Array(text)
        guard chars.count > 240 else { return text }
        var sentenceEnd: Int?
        for i in 119..<240 where ".!?".contains(chars[i]) && chars[i + 1].isWhitespace {
            sentenceEnd = i + 1
        }
        if let sentenceEnd { return String(chars[..<sentenceEnd]) }
        let space = chars[..<240].lastIndex(where: \.isWhitespace) ?? 239
        let cut = String(chars[..<min(space, 239)]).trimmingCharacters(in: .whitespaces)
        return cut + "…"
    }
}

/// Prices per million tokens. Cache writes cost 1.25× input (5-minute) or 2× input (1-hour); reads
/// have their own rate.
public struct Pricing: Equatable, Sendable {
    let input: Double, output: Double, cacheRead: Double

    public init(input: Double, output: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
    }

    private static let table: [(prefix: String, price: Pricing)] = {
        let rows: [([String], Pricing)] = [
            (["claude-fable-5-1", "claude-mythos-5-1"], Pricing(input: 10, output: 50, cacheRead: 0.25)),
            (["claude-fable-5", "claude-mythos-5"], Pricing(input: 10, output: 50, cacheRead: 1.00)),
            (["claude-opus-5-5"], Pricing(input: 4, output: 20, cacheRead: 0.20)),
            (["claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5"],
             Pricing(input: 5, output: 25, cacheRead: 0.50)),
            (["claude-opus-4-1", "claude-opus-4"], Pricing(input: 15, output: 75, cacheRead: 1.50)),
            (["claude-sonnet-5-5", "claude-sonnet-5"], Pricing(input: 2, output: 10, cacheRead: 0.20)),
            (["claude-sonnet-4-6", "claude-sonnet-4-5", "claude-sonnet-4", "claude-3-7-sonnet"],
             Pricing(input: 3, output: 15, cacheRead: 0.30)),
            (["claude-haiku-5-5"], Pricing(input: 0.10, output: 0.50, cacheRead: 0.01)),
            (["claude-haiku-4-5"], Pricing(input: 1, output: 5, cacheRead: 0.10)),
            (["claude-3-5-haiku"], Pricing(input: 0.8, output: 4, cacheRead: 0.08)),
        ]
        return rows.flatMap { ids, p in ids.map { ($0, p) } }.sorted { $0.prefix.count > $1.prefix.count }
    }()

    /// Longest-prefix match on the model id after stripping a "[1m]" suffix, e.g.
    /// "claude-opus-4-8-20260101" → claude-opus-4-8. Nil when unknown.
    public static func forModel(_ id: String) -> Pricing? {
        let id = id.hasSuffix("[1m]") ? String(id.dropLast(4)) : id
        for (prefix, price) in table where id.hasPrefix(prefix) {
            if validSuffix(id.dropFirst(prefix.count)) { return price }
        }
        return nil
    }

    /// End, "[…", or "-" plus an 8-digit date (optionally followed by "[…"). Keeps "claude-opus-5"
    /// from matching "claude-opus-5-6".
    private static func validSuffix(_ rest: Substring) -> Bool {
        if rest.isEmpty || rest.first == "[" { return true }
        guard rest.first == "-" else { return false }
        let date = rest.dropFirst().prefix(8)
        guard date.count == 8, date.allSatisfy(\.isASCII), date.allSatisfy(\.isNumber) else { return false }
        let after = rest.dropFirst(9)
        return after.isEmpty || after.first == "["
    }

    /// One API message's cost in USD from its `usage` object.
    func cost(of usage: JSONValue) -> Double {
        func n(_ v: JSONValue?) -> Double {
            if case .number(let d) = v { return d }
            return 0
        }
        let cache5m: Double, cache1h: Double
        if let breakdown = usage["cache_creation"], case .object = breakdown {
            cache5m = n(breakdown["ephemeral_5m_input_tokens"])
            cache1h = n(breakdown["ephemeral_1h_input_tokens"])
        } else {
            cache5m = n(usage["cache_creation_input_tokens"])
            cache1h = 0
        }
        var total = n(usage["input_tokens"]) * input
            + cache5m * input * 1.25
            + cache1h * input * 2
            + n(usage["cache_read_input_tokens"]) * cacheRead
            + n(usage["output_tokens"]) * output
        if usage["speed"]?.string == "fast" { total *= 2 }
        return total / 1e6
    }
}

public enum StatFormat {
    /// "42s", "6m 12s", "1h 04m".
    public static func duration(_ s: TimeInterval) -> String {
        let total = max(0, Int(s.isFinite ? s : 0))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h " + String(format: "%02dm", (total % 3600) / 60)
    }

    /// "No files", "1 file", "4 files".
    public static func files(_ n: Int) -> String {
        switch n {
        case ...0: "No files"
        case 1: "1 file"
        default: "\(n) files"
        }
    }

    /// nil → "—"; under a cent → "<$0.01"; under $100 → "$0.38"; else "$140".
    public static func cost(_ usd: Double?) -> String {
        guard let usd, usd.isFinite else { return "—" }
        if usd < 0.01 { return "<$0.01" }
        if usd < 100 { return String(format: "$%.2f", usd) }
        return String(format: "$%.0f", usd)
    }
}

/// Shared helpers for reading Claude Code JSONL transcripts.
public enum Transcript {
    /// The last `maxBytes` of the file. When the read starts mid-file, the first (partial) line is dropped.
    static func tail(_ path: String, maxBytes: Int) -> Data? {
        tailSlice(path, maxBytes: maxBytes)?.data
    }

    /// `tail`, and where its first byte sits in the file, so a line can be found again later (`ConversationImage`).
    static func tailSlice(_ path: String, maxBytes: Int) -> (data: Data, start: UInt64)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              var data = try? handle.read(upToCount: maxBytes) else { return start == 0 ? (Data(), 0) : nil }
        if start > 0 {
            guard let newline = data.firstIndex(of: 0x0A) else { return (Data(), start) }
            start += UInt64(newline - data.startIndex) + 1
            data = data[data.index(after: newline)...]
        }
        return (Data(data), start)
    }

    /// Whether the last `lastBytes` of the file contain `needle` (raw bytes, so any agent's format works).
    public static func contains(_ path: String, _ needle: String, lastBytes: Int) -> Bool {
        guard let data = tail(path, maxBytes: lastBytes) else { return false }
        return data.range(of: Data(needle.utf8)) != nil
    }

    /// The parsed lines of the last `minBytes` of the file. While `until` is false and the window hasn't
    /// reached the start of the file, the window doubles (up to `maxBytes`) and the read is retried: a
    /// single rollout line can be several MB. Returns what the last read gave. Nil when unreadable.
    public static func tail(_ path: String, minBytes: Int, maxBytes: Int = 64 << 20,
                            until: ([JSONValue]) -> Bool) -> [JSONValue]? {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
        var window = minBytes
        while true {
            guard let data = tail(path, maxBytes: window) else { return nil }
            let lines = lines(data)
            if until(lines) || window >= maxBytes || size.map({ window >= $0 }) ?? true { return lines }
            window = min(window * 2, maxBytes)
        }
    }

    /// Every line that parses as a JSON object; malformed or partial lines are skipped. A line over 256 KB
    /// that starts as a rollout `response_item` (huge base64 payloads, never needed) is not decoded.
    public static func lines(_ data: Data) -> [JSONValue] {
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { line in
            if isHugeResponseItem(line) { return nil }
            guard let v = try? decoder.decode(JSONValue.self, from: line), case .object = v else { return nil }
            return v
        }
    }

    private static let responseItem = Data(#""type":"response_item""#.utf8)
    private static let userRole = Data(#""role":"user""#.utf8)

    private static func isHugeResponseItem(_ line: Data) -> Bool {
        line.count > 256 << 10 && line.prefix(256).range(of: responseItem) != nil
    }

    /// `lines`, each with where it sits in the file (`start` is where `data` begins there). One difference: a huge
    /// rollout `response_item` that is a user's message is decoded too, since pasted images make it huge.
    static func locatedLines(_ data: Data, start: UInt64) -> (lines: [JSONValue], spans: [LineSpan]) {
        let decoder = JSONDecoder()
        var lines: [JSONValue] = []
        var spans: [LineSpan] = []
        for line in data.split(separator: 0x0A) {
            if isHugeResponseItem(line), line.prefix(512).range(of: userRole) == nil { continue }
            guard let v = try? decoder.decode(JSONValue.self, from: line), case .object = v else { continue }
            lines.append(v)
            spans.append(LineSpan(offset: start + UInt64(line.startIndex - data.startIndex), length: line.count))
        }
        return (lines, spans)
    }

    /// Where one line sits in its file, in bytes.
    struct LineSpan: Equatable, Sendable {
        var offset: UInt64
        var length: Int
    }

    public static func isMainThread(_ line: JSONValue) -> Bool {
        line["isSidechain"]?.bool != true
    }

    /// What a block of an assistant `line` says to the user: a text block's text, or a progress update. Claude Code
    /// saves some updates as `thinking` blocks on a line marked `thinkingDisplay: "updates"` and shows them like any
    /// reply. Nil for other blocks, and for thinking without that mark, which it doesn't show as said.
    static func saidText(_ block: JSONValue, in line: JSONValue) -> String? {
        switch block["type"]?.string {
        case "text": return block["text"]?.string
        case "thinking" where line["thinkingDisplay"]?.string == "updates": return block["thinking"]?.string
        default: return nil
        }
    }

    /// A user prompt (typed text or a slash command), as opposed to tool results, meta lines, local
    /// command output, or interrupt markers.
    static func isPrompt(_ line: JSONValue) -> Bool {
        guard line["type"]?.string == "user", line["isMeta"]?.bool != true, isMainThread(line) else { return false }
        return promptText(line) != nil
    }

    /// The prompt's raw text, or nil when the line isn't a prompt.
    public static func promptText(_ line: JSONValue) -> String? {
        let text: String?
        switch line["message"]?["content"] {
        case .string(let s):
            text = s
        case .array(let blocks):
            if blocks.contains(where: { $0["type"]?.string == "tool_result" }) { return nil }
            text = blocks.first { $0["type"]?.string == "text" }?["text"]?.string
        default:
            text = nil
        }
        guard let text else { return nil }
        let trimmed = unwrapPastes(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed.contains("<command-name>") { return trimmed }
        // A background task's "<task-notification>" arrives as a user line, but the user never wrote it.
        // Claude Code's `!` shell mode writes what was run and what it printed as user lines (`<bash-input>`,
        // `<bash-stdout>`, `<bash-stderr>`): none of it is a prompt (`bashInput` reads the command as a step).
        for prefix in ["<local-command-stdout>", "<local-command-caveat>", "[Request interrupted by user", "<task-notification>",
                       "<bash-input>", "<bash-stdout>", "<bash-stderr>"]
        where trimmed.hasPrefix(prefix) {
            return nil
        }
        return trimmed
    }

    /// A `!` shell-mode command's text (Claude Code writes `<bash-input>cat .env</bash-input>` as a user line); nil for
    /// anything else. Its output (`<bash-stdout>`) is never read as anything.
    public static func bashInput(_ line: JSONValue) -> String? {
        guard line["type"]?.string == "user" else { return nil }
        let text: String?
        switch line["message"]?["content"] {
        case .string(let s): text = s
        case .array(let blocks): text = blocks.first { $0["type"]?.string == "text" }?["text"]?.string
        default: text = nil
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), trimmed.hasPrefix("<bash-input>") else { return nil }
        let inner = trimmed.dropFirst("<bash-input>".count)
        let command = (inner.range(of: "</bash-input>").map { inner[..<$0.lowerBound] } ?? inner)
        return String(command).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The prompt with Claude Code's paste markup dropped and the pasted text kept: a paste reaches the
    /// transcript and hooks as `<pasted_content id="6125">\n…\n</pasted_content>`.
    public static func unwrapPastes(_ s: String) -> String {
        guard s.contains("pasted_content") else { return s }
        return s.replacingOccurrences(of: #"</?pasted_content(\s[^>]*)?>"#, with: "", options: .regularExpression)
    }

    private static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWhole = Date.ISO8601FormatStyle()

    static func timestamp(_ line: JSONValue) -> Date? {
        guard let s = line["timestamp"]?.string else { return nil }
        return (try? iso.parse(s)) ?? (try? isoWhole.parse(s))
    }

    /// Trims and collapses every whitespace run (newlines included) to one space.
    public static func collapse(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Like `collapse`, but markdown line structure survives: a blank line, list item ("- ", "* ", "+ ",
    /// "1. "), heading, quote or fence starts a new line; other wrapped lines join with a space.
    public static func tidy(_ s: String) -> String {
        var out = ""
        var breakNext = false
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = collapse(String(raw))
            if line.isEmpty { breakNext = true; continue }
            if !out.isEmpty { out += breakNext || startsBlock(line) ? "\n" : " " }
            out += line
            breakNext = line.hasPrefix("#") || line.hasPrefix("```")
        }
        return out
    }

    /// Like `tidy`, but every line break stays: spaces collapse within a line, blank-line runs become one
    /// blank line, and lines inside ``` fences are kept as they are (trailing spaces dropped). A line's
    /// indent stays (as spaces) after the first line, so a command indented under a list item stays with it.
    public static func tidyLines(_ s: String) -> String {
        var out: [String] = []
        var fenced = false
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = collapse(String(raw))
            if line.hasPrefix("```") {
                fenced.toggle()
                out.append(line)
            } else if fenced {
                out.append(String(raw.reversed().drop(while: \.isWhitespace).reversed()))
            } else if !line.isEmpty {
                let indent = out.isEmpty ? 0 : raw.prefix(while: \.isWhitespace).count
                out.append(String(repeating: " ", count: indent) + line)
            } else if out.last?.isEmpty == false {
                out.append("")
            }
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }

    /// The session's current title: the latest `ai-title` or `custom-title` line of a transcript tail.
    /// The first line may be cut off; a line that isn't a whole JSON object is skipped.
    public static func latestTitle(transcriptTail: String) -> String? {
        let lines = transcriptTail.split(separator: "\n")
        for line in lines.reversed() where line.contains("-title\"") && line.hasPrefix("{") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let title: Any?
            switch obj["type"] as? String {
            case "ai-title": title = obj["aiTitle"]
            case "custom-title": title = obj["customTitle"] ?? obj["title"]
            default: continue
            }
            if let t = (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return nil
    }

    private static func startsBlock(_ line: String) -> Bool {
        if ["- ", "* ", "+ ", "#", ">", "```"].contains(where: line.hasPrefix) { return true }
        let digits = line.prefix(while: \.isNumber)
        return !digits.isEmpty && line.dropFirst(digits.count).hasPrefix(". ")
    }
}
