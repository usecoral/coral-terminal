import Foundation

/// How full the agent's context is (R.2). Tokens come from the newest usage in the agent's own transcript. The
/// limit they are measured against comes from the agent itself, never from a guess:
/// - Codex writes its window next to each token count.
/// - Claude Code compacts at its own auto-compact point, which it picks per session (a setting, an env var or a
///   server experiment) and moves even within one session (**Fact**, 2026-12-04: one session compacted at 282k, then
///   450k; Opus 5.5 sessions compacted anywhere from 206k to 771k). It writes neither the point nor its window, so
///   the share is only Claude's own line on screen ("2% until auto-compact"), read from the tab's terminal.
/// Pure apart from the reads.
enum ContextUse {
    /// What Coral knows of one session's context.
    struct Reading: Equatable, Sendable {
        /// Tokens in the context now: the newest reply's input, cache and output.
        var tokens: Int
        /// 0...1 of the agent's real limit: Codex's window, or Claude's own readout. nil when the agent says none.
        var used: Double?
    }

    /// The tails read for the newest usage, each larger than the last: a pasted image or a big tool output can put
    /// megabytes after it.
    static let tails = [512 * 1024, 4 * 1024 * 1024, 16 * 1024 * 1024]

    /// The reading for the session file at `url`, read off the main thread; nil when it says nothing usable.
    static func read(_ url: URL, kind: AgentKind) async -> Reading? {
        let path = url.path
        return await Task.detached(priority: .utility) { () -> Reading? in
            guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            for tail in tails {
                let start = size > UInt64(tail) ? size - UInt64(tail) : 0
                try? handle.seek(toOffset: start)
                guard let data = try? handle.readToEnd() else { return nil }
                // A cut tail starts mid-line (maybe mid-character): that first piece is dropped.
                var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
                if start > 0, !lines.isEmpty { lines.removeFirst() }
                if let reading = reading(lines: lines.map(String.init), kind: kind) { return reading }
                if start == 0 { return nil }
            }
            return nil
        }.value
    }

    /// The newest line that tells: a Claude Code reply's usage (tokens only), or Codex's token count and window.
    static func reading(lines: [String], kind: AgentKind) -> Reading? {
        for line in lines.reversed() {
            switch kind {
            case .claudeCode:
                // A subagent's reply (sidechain) has its own, smaller context.
                guard line.contains("\"usage\""), let json = object(line),
                      json["type"] as? String == "assistant", json["isSidechain"] as? Bool != true,
                      let message = json["message"] as? [String: Any],
                      let model = message["model"] as? String, model != "<synthetic>",
                      let usage = message["usage"] as? [String: Any] else { continue }
                // The reply goes into the next request too.
                let tokens = claudeTokens(usage)
                return tokens > 0 ? Reading(tokens: tokens, used: nil) : nil
            case .codex:
                guard line.contains("\"token_count\""), let json = object(line),
                      let info = (json["payload"] as? [String: Any])?["info"] as? [String: Any],
                      let window = (info["model_context_window"] as? NSNumber)?.intValue, window > 0,
                      let last = info["last_token_usage"] as? [String: Any],
                      let total = (last["total_tokens"] as? NSNumber)?.intValue else { continue }
                // Reasoning isn't kept in the context, as Codex counts it.
                let tokens = max(0, total - ((last["reasoning_output_tokens"] as? NSNumber)?.intValue ?? 0))
                return Reading(tokens: tokens, used: min(1, Double(tokens) / Double(window)))
            default:
                return nil
            }
        }
        return nil
    }

    /// A Claude Code reply's context: input, both cache counts and output.
    static func claudeTokens(_ usage: [String: Any]) -> Int {
        ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
            .reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
    }

    /// What Claude Code's screen says of its context.
    enum Screen: Equatable, Sendable {
        /// Its prompt box isn't drawn (an ask or a list over it, or it hasn't started): the screen says nothing.
        case noBox
        /// Its prompt box is drawn, with its context line as 0...1 used, or none (the context isn't near its limit).
        case box(used: Double?)
    }

    /// Claude Code's screen: whether its prompt box is drawn and, if so, its own context line. Claude draws the line
    /// only once the context nears its limit (its warning level), next to its prompt box (**Fact**, Claude Code
    /// 2.1.326): "N% until auto-compact", "auto-compact is next", "N% context used" (compaction off or not enforced)
    /// or "Context low (N% remaining)", each maybe followed by " · …". Only the rows just above the box's top border
    /// and those under its bottom one are read, so the same words in the conversation or a draft don't count.
    static func claudeScreen(_ screen: String) -> Screen {
        let rows = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(40)
        let borders = rows.indices.filter { ChatLive.isBorder(rows[$0]) }
        guard borders.count >= 2, let bottom = borders.last else { return .noBox }
        let top = borders[borders.count - 2]
        let near = Array(rows[max(rows.startIndex, top - 3)..<top]) + Array(rows[(bottom + 1)...])
        for row in near.reversed() {
            if let used = claudeReadout(row) { return .box(used: used) }
        }
        return .box(used: nil)
    }

    /// One row's readout, as 0...1 used. Claude draws it right-aligned: alone on its row, or after a wide gap from a
    /// hint on the left; a reply that quotes the words mid-sentence (one space before them) doesn't count.
    static func claudeReadout(_ row: String) -> Double? {
        func share(_ digits: Substring) -> Double? {
            guard let n = Int(digits), (0...100).contains(n) else { return nil }
            return Double(n) / 100
        }
        if let m = row.firstMatch(of: /(?:^|\s{2})(\d{1,3})% until auto-compact(?: · .*)?$/), let left = share(m.1) { return 1 - left }
        if row.firstMatch(of: /(?:^|\s{2})auto-compact is next(?: · .*)?$/) != nil { return 1 }
        if let m = row.firstMatch(of: /(?:^|\s{2})(\d{1,3})% context used(?: · .*)?$/), let used = share(m.1) { return used }
        if let m = row.firstMatch(of: /(?:^|\s{2})Context low \((\d{1,3})% remaining\)(?: · .*)?$/), let left = share(m.1) { return 1 - left }
        return nil
    }

    /// The share a Claude Code tab's meter shows, from the screen read every check. Claude's line is kept while its box
    /// is hidden for a moment (an ask drawn over it), and dropped when the box shows without it (a compaction or
    /// /compact brought the context down), when the file's tokens shrink, or for another session file (/clear).
    struct ClaudeShare: Equatable, Sendable {
        private var file: URL?
        private var held: (used: Double, tokens: Int)? {
            get { heldUsed.map { ($0, heldTokens) } }
            set { heldUsed = newValue?.used; heldTokens = newValue?.tokens ?? 0 }
        }
        private var heldUsed: Double?
        private var heldTokens = 0

        init() {}

        /// The share now; nil when Claude says none. `screen` is nil when the tab has no terminal to read.
        mutating func next(file: URL?, tokens: Int, screen: Screen?) -> Double? {
            if file != self.file {
                self.file = file
                held = nil
            }
            if let h = held, tokens < h.tokens { held = nil }
            if case .box(let used)? = screen { held = used.map { ($0, tokens) } }
            return held?.used
        }
    }

    /// A file's size and modification date, to tell when it moved on.
    struct Stamp: Equatable { let size: Int; let modified: Date? }

    static func stamp(_ url: URL) -> Stamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return Stamp(size: (a[.size] as? NSNumber)?.intValue ?? 0, modified: a[.modificationDate] as? Date)
    }

    private static func object(_ line: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }
}
