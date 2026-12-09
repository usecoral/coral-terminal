import CoralKit
import Foundation

/// About and Last for a session, without a model (Coral Terminal T4.4): what the session is about (the agent's own
/// title, else the first prompt) and where it stopped (the first sentence of the newest reply). Read from the same
/// session files `ConversationReader` reads: Claude Code transcripts, Codex rollouts, Copilot logs, OpenCode
/// transcripts and Grok logs.
public struct SessionStory: Equatable, Sendable {
    /// "Make /search answer under 200 ms". Nil when the session has no title and no prompt yet.
    public var about: String?
    /// "The badge renders on web and tests pass." Nil when no reply has come yet.
    public var last: String?
    /// When `last` was said (the reply's or failure's time); nil when the file has no time for it.
    public var lastAt: Date?

    public init(about: String? = nil, last: String? = nil, lastAt: Date? = nil) {
        self.about = about
        self.last = last
        self.lastAt = lastAt
    }

    /// `about` is cut here, at a word boundary, with "…".
    public static let aboutMax = 90
    /// `last` is cut here when its first sentence runs longer, at a word boundary, with "…".
    public static let lastMax = 160
    /// How much of the file's start is read for the first prompt (a Codex rollout's first lines carry its whole
    /// instructions, so a few hundred KB).
    static let headBytes = 512 << 10
    /// How much of the file's end is read first for the title and the newest reply, and the most it grows to.
    static let tailBytes = 1 << 20
    static let maxTailBytes = 8 << 20

    /// Reads the file's end, and its start too when the end doesn't reach it. `working`: the agent's newest turn is
    /// still going, so a turn with no reply yet isn't one that stopped. Nil when the file can't be read.
    public static func read(transcriptAt path: String, working: Bool = false) -> SessionStory? {
        // The end, doubling until it holds something said or reaches the file's start.
        var window = tailBytes
        var tail: [JSONValue] = []
        var reachedStart = false
        while true {
            guard let slice = Transcript.tailSlice(path, maxBytes: window) else { return nil }
            tail = Transcript.lines(slice.data)
            reachedStart = slice.start == 0
            let said = ConversationReader.entries(lines: tail, working: working)
                .contains { $0.kind == .reply || $0.kind == .failure }
            if said || reachedStart || window >= maxTailBytes { break }
            window = min(window * 2, maxTailBytes)
        }
        return story(head: reachedStart ? nil : head(path), tail: tail, working: working)
    }

    /// The story from parsed lines: `head` from the file's start (nil when `tail` already starts there), `tail` from
    /// its end. `working` as in `read`.
    public static func story(head: [JSONValue]?, tail: [JSONValue], working: Bool = false) -> SessionStory {
        let newest = ConversationReader.entries(lines: tail, working: working)
        let first = head.map { ConversationReader.entries(lines: $0) } ?? newest
        let title = latestTitle(tail) ?? head.flatMap(latestTitle)
        // A slash command ("/clear", "/model sonnet") says what was run, not what the session is about.
        let prompts = first.filter { $0.kind == .prompt && !$0.text.isEmpty }
        let prompt = (prompts.first { !$0.text.hasPrefix("/") } ?? prompts.first)?.text
        let said = newest.last { ($0.kind == .reply || $0.kind == .failure) && !$0.text.isEmpty }
        return SessionStory(about: (title ?? prompt).flatMap(about), last: said.flatMap { sentence($0.text) },
                            lastAt: said?.at)
    }

    /// The session's first prompt, a slash command only when nothing else was asked yet. Read from the file's start;
    /// nil when it has none yet or can't be read.
    public static func firstPrompt(transcriptAt path: String) -> String? {
        guard let lines = head(path) else { return nil }
        let prompts = ConversationReader.entries(lines: lines).filter { $0.kind == .prompt && !$0.text.isEmpty }
        return (prompts.first { !$0.text.hasPrefix("/") } ?? prompts.first)?.text
    }

    /// The agent's own title for the session: Claude Code's, as its file's end has it now (`latestTitle`), or
    /// Antigravity's from its summaries database. Nil for none yet.
    public static func sessionTitle(transcriptAt path: String) -> String? {
        if AntigravityTitles.conversation(transcriptAt: path) != nil { return AntigravityTitles.title(transcriptAt: path) }
        return Transcript.tailSlice(path, maxBytes: tailBytes).flatMap { latestTitle(Transcript.lines($0.data)) }
    }

    /// Claude Code's newest `ai-title` or `custom-title` among the lines.
    static func latestTitle(_ lines: [JSONValue]) -> String? {
        for line in lines.reversed() {
            let title: String? = switch line["type"]?.string {
            case "ai-title": line["aiTitle"]?.string
            case "custom-title": line["customTitle"]?.string ?? line["title"]?.string
            default: nil
            }
            if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return nil
    }

    /// One line, at most `aboutMax` characters. Nil when nothing is left.
    public static func about(_ text: String) -> String? {
        let line = Transcript.collapse(plain(firstParagraph(Transcript.unwrapPastes(text))))
        return line.isEmpty ? nil : cut(line, max: aboutMax)
    }

    /// The first sentence of the first paragraph, markdown marks dropped, at most `lastMax` characters. Nil when
    /// nothing is left.
    public static func sentence(_ text: String) -> String? {
        let line = Transcript.collapse(plain(firstParagraph(text)))
        guard !line.isEmpty else { return nil }
        var end = line.endIndex
        var i = line.startIndex
        while i < line.endIndex {
            let next = line.index(after: i)
            // ". " ends a sentence; "1.5", "e.g." mid-word and a path's dot don't.
            if ".!?".contains(line[i]), next == line.endIndex || line[next] == " " {
                if line[i] != "." || !endsAbbreviation(line[..<i]) {
                    end = next
                    break
                }
            }
            i = next
        }
        return cut(String(line[..<end]), max: lastMax)
    }

    // MARK: Helpers

    /// The text up to its first blank line, skipping blank lines, headings and code blocks at the start (a reply that
    /// opens with code is told by the words after it; with none, the code's first line). A list item is a paragraph of
    /// its own: the next item ends it, and a lead line ending in ":" keeps only the first.
    static func firstParagraph(_ text: String) -> String {
        var out: [Substring] = []
        var inFence = false
        var firstCode: Substring?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !out.isEmpty { break }
                inFence.toggle()
                continue
            }
            if inFence {
                if firstCode == nil, !trimmed.isEmpty { firstCode = line }
                continue
            }
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                if out.isEmpty { continue }
                break
            }
            if !out.isEmpty, isListItem(trimmed) {
                // "Here is what changed:" says nothing alone: its first item goes with it.
                if out.count == 1, out[0].trimmingCharacters(in: .whitespaces).hasSuffix(":") { out.append(line) }
                break
            }
            out.append(line)
        }
        return out.isEmpty ? String(firstCode ?? "") : out.joined(separator: "\n")
    }

    private static func isListItem(_ line: String) -> Bool {
        if ["- ", "* ", "+ "].contains(where: line.hasPrefix) { return true }
        let digits = line.prefix(while: \.isNumber)
        return !digits.isEmpty && line.dropFirst(digits.count).hasPrefix(". ")
    }

    /// Markdown marks a reader doesn't see: a heading's or list item's lead, bold and italic stars, code ticks,
    /// a link's brackets (its text stays).
    static func plain(_ text: String) -> String {
        var lines: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            for lead in ["#### ", "### ", "## ", "# ", "> ", "- ", "* ", "+ "] where line.hasPrefix(lead) {
                line.removeFirst(lead.count)
                break
            }
            let digits = line.prefix(while: \.isNumber)
            if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") { line.removeFirst(digits.count + 2) }
            lines.append(line)
        }
        var text = lines.joined(separator: "\n")
        text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        // [text](url) → text
        if let link = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]*\)"#) {
            text = link.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
        }
        return text
    }

    /// Whether the word before a "." is one a sentence doesn't end on ("e.g", "i.e", "etc", "vs", a single letter).
    private static func endsAbbreviation(_ before: Substring) -> Bool {
        let word = before.split(separator: " ").last.map(String.init)?.lowercased() ?? ""
        return ["e.g", "i.e", "etc", "vs", "approx"].contains(word) || (word.count == 1 && word.first?.isLetter == true)
    }

    /// At most `max` characters: whole when it fits, else cut at the last space before `max` (or at `max`) plus "…".
    static func cut(_ text: String, max: Int) -> String {
        guard text.count > max else { return text }
        let hard = text.prefix(max - 1)
        let soft = hard.lastIndex(of: " ").map { hard[..<$0] } ?? hard
        let kept = soft.count >= max / 2 ? soft : hard
        // Only the end loses spaces and punctuation: a lead like "/search", "#217" or "[WIP]" stays.
        let trailing = CharacterSet.whitespaces.union(.punctuationCharacters.subtracting(.init(charactersIn: ")\"'")))
        var end = kept.endIndex
        while end > kept.startIndex, let scalar = kept[kept.index(before: end)].unicodeScalars.first,
              trailing.contains(scalar) {
            end = kept.index(before: end)
        }
        return String(kept[..<end]) + "…"
    }

    /// The first `headBytes` of the file, parsed; a cut last line is skipped.
    private static func head(_ path: String) -> [JSONValue]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: headBytes), !data.isEmpty else { return nil }
        // Up to the last newline: a line the read cut in two isn't whole.
        let whole = data.lastIndex(of: 0x0A).map { data[..<$0] } ?? data[...]
        return Transcript.lines(Data(whole))
    }
}
