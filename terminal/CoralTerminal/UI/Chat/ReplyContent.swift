import AppKit
import CoralKit

/// An agent reply taken apart for the Chat face: `AgentReply.blocks`, with each code block already sorted
/// into text, drawing, columns or diff. Built off the main thread when a page loads.
enum ReplyBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(String)
    case list([AgentReply.Item])
    case table(AgentReply.Table)
    case code(CodeContent)
    /// Text to paste elsewhere (`ReplyDraft`): a chat's replies only.
    case draft(ReplyDraft)

    /// `drafts`: `email` and `message` fences become copy cards; without it (a file, a plan, a mod) they stay code.
    static func make(_ text: String, drafts: Bool = false) -> [ReplyBlock] {
        let fences = CodeContent.fenceInfo(text)
        return AgentReply.blocks(text).map { block in
            switch block {
            case .paragraph(let s): .paragraph(s)
            case .heading(let s): .heading(s)
            case .list(let items): .list(items)
            case .table(let t): .table(t)
            case .code(let s):
                if drafts, let draft = ReplyDraft(s, info: fences[s]) { .draft(draft) } else { .code(CodeContent(s, info: fences[s])) }
            }
        }
    }
}

/// A code block and how to draw it.
struct CodeContent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Wraps like text.
        case text
        /// Never wraps: shrinks to fit, then scrolls sideways.
        case drawing
        case columns([CodeDiagram.Column], flows: Bool)
        /// "+" lines green, "-" lines red; never wraps.
        case diff(file: String?, added: Int, removed: Int)
    }

    /// Exactly as the agent wrote it; Copy copies this.
    let text: String
    let kind: Kind
    /// The fence's words as written ("swift", "diff README.md"): with `text`, all it takes to make this again, so a
    /// tree can carry a code block as plain values (`BlockValue.code`).
    let info: String?
    /// The fence's language ("swift", "bash"), shown in the block's head.
    let language: String?
    /// Plain code in its syntax colors (`CodeSyntax`), made once with the block rather than on every redraw.
    let colored: AttributedString?
    /// A long block's first `foldedLines` lines, colored: what it shows folded, so the rest is never laid out.
    let foldedColored: AttributedString?

    /// Blocks longer than this open folded to `foldedLines` lines, with "Show all N lines" under them.
    nonisolated static let longLines = 24
    nonisolated static let foldedLines = 12

    init(_ text: String, info: String? = nil) {
        self.text = text
        self.info = info
        let words = (info ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let language = words.first?.lowercased()
        self.language = language
        let fencedDiff = language == "diff" || language == "patch"
        if let diff = Self.diff(text, fenced: fencedDiff, fenceFile: words.dropFirst().first) {
            kind = diff
        } else if CodeSyntax.family(language) != nil {
            // Fenced as a language the colorer knows: code, even with columns lined up (a SQL table's types).
            kind = .text
        } else {
            switch CodeDiagram.classify(text) {
            case .columns(let columns, let flows): kind = .columns(columns, flows: flows)
            case .drawing: kind = .drawing
            case .text: kind = .text
            }
        }
        colored = kind == .text
            ? CodeSyntax.highlighted(text.replacingOccurrences(of: "\t", with: "    "), language: language,
                                     base: Theme.textPrimary)
            : nil
        if let colored, text.split(separator: "\n", omittingEmptySubsequences: false).count > Self.longLines {
            foldedColored = AttributedLines.split(colored).prefix(Self.foldedLines)
                .reduce(into: AttributedString()) { out, line in
                    if !out.characters.isEmpty { out.append(AttributedString("\n")) }
                    out.append(line)
                }
        } else {
            foldedColored = nil
        }
    }

    /// What the head of the block says: "README.md · +6 −1" for a diff, else the fence's language.
    var label: String? {
        if case .diff(let file, let added, let removed) = kind {
            let counts = "+\(added) \u{2212}\(removed)"
            return file.map { "\($0) · \(counts)" } ?? counts
        }
        return language
    }

    /// The text as shown: tabs become 4 spaces so columns keep their place (Copy keeps the tabs).
    var display: String { text.replacingOccurrences(of: "\t", with: "    ") }

    var lines: [Substring] { display.split(separator: "\n", omittingEmptySubsequences: false) }

    // MARK: Diffs

    /// A diff: the fence says so, or most lines start with "+", "-", " " or "@@" and at least one adds a line.
    /// A list of "- " lines alone isn't one (that's YAML or a list).
    static func diff(_ text: String, fenced: Bool, fenceFile: String?) -> Kind? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var added = 0, removed = 0, marked = 0, nonEmpty = 0, headers = 0
        var file = fenceFile
        for line in lines where !line.isEmpty {
            nonEmpty += 1
            if line.hasPrefix("+++ ") || line.hasPrefix("--- ") {
                headers += 1
                marked += 1
                let path = line.dropFirst(4).split(separator: "\t").first.map(String.init) ?? ""
                if path != "/dev/null", !path.isEmpty {
                    file = path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
                }
            } else if line.hasPrefix("diff --git ") || line.hasPrefix("index ") {
                headers += 1
                marked += 1
            } else if line.hasPrefix("@@") {
                headers += 1
                marked += 1
            } else if line.hasPrefix("+") {
                added += 1
                marked += 1
            } else if line.hasPrefix("-") {
                removed += 1
                marked += 1
            } else if line.hasPrefix(" ") {
                marked += 1
            }
        }
        guard nonEmpty > 0 else { return nil }
        let looksLikeOne = nonEmpty >= 2 && Double(marked) / Double(nonEmpty) >= 0.8 && (added > 0 || headers > 0)
            && added + removed > 0
        guard fenced || looksLikeOne else { return nil }
        return .diff(file: file, added: added, removed: removed)
    }

    /// Each fenced block's body (as `AgentReply.blocks` returns it) and the words after its opening fence.
    static func fenceInfo(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        var body: [Substring]?
        var info = ""
        var indent = 0
        var ticks = 3
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if body != nil {
                if AgentReply.closesFence(line, ticks: ticks) {
                    let joined = body!.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !info.isEmpty, !joined.isEmpty {
                        out[joined] = info
                        if indent > 0 { out[dedent(joined)] = info }
                    }
                    body = nil
                } else {
                    body!.append(raw)
                }
            } else if line.hasPrefix("```") {
                ticks = line.prefix { $0 == "`" }.count
                info = line.drop { $0 == "`" }.trimmingCharacters(in: .whitespaces)
                indent = raw.prefix(while: \.isWhitespace).count
                body = []
            }
        }
        return out
    }

    private static func dedent(_ body: String) -> String {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        let indent = lines.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        return lines.map { String($0.dropFirst(min(indent, $0.prefix(while: \.isWhitespace).count))) }.joined(separator: "\n")
    }

    // MARK: Drawings

    /// The size a drawing is set in: the largest of `start` (the code size, 12 at the default Chat text), then
    /// 1 pt steps down to 9, whose widest line fits `width`, and whether it is still too wide at 9 (then it
    /// scrolls sideways).
    static func drawingFit(_ text: String, width: CGFloat,
                           start: CGFloat = TypeScale.codeBaseSize) -> (size: CGFloat, scrolls: Bool) {
        let longest = text.split(separator: "\n", omittingEmptySubsequences: false).map(\.count).max() ?? 0
        guard longest > 0, width > 0 else { return (start, false) }
        for size in stride(from: start, through: 9, by: -1) where CGFloat(longest) * advance(size) <= width {
            return (size, false)
        }
        return (9, true)
    }

    /// One monospaced character's width at `size`, in the face SwiftUI's `.monospaced` design uses (SF Mono).
    static func advance(_ size: CGFloat) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        return width > 0 ? width : size * 0.6
    }
}

/// An attributed text cut into its lines (without the line breaks), keeping each piece's attributes.
enum AttributedLines {
    nonisolated static func split(_ text: AttributedString) -> [AttributedString] {
        var lines: [AttributedString] = []
        var start = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            if text.characters[i] == "\n" {
                lines.append(AttributedString(text[start..<i]))
                start = text.characters.index(after: i)
            }
            i = text.characters.index(after: i)
        }
        lines.append(AttributedString(text[start..<text.endIndex]))
        return lines
    }
}
