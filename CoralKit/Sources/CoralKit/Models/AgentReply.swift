import Foundation

/// An agent's last message (markdown, as `AgentMarkdown` renders it), taken apart for a card: the
/// opening that fits, and the links worth a chip. (`AgentMessage` is the phone's note to an agent.)
public enum AgentReply {
    /// A link found in the message, with a short label for its chip.
    public struct Link: Equatable, Sendable {
        public var url: URL
        public var label: String

        public init(url: URL, label: String) {
            self.url = url
            self.label = label
        }
    }

    /// A piece of the message laid out on its own. Inline markdown stays in the text (`AgentMarkdown`).
    public enum Block: Equatable, Sendable {
        /// Running text; single line breaks kept.
        case paragraph(String)
        /// A "#" heading, or a line that's bold all the way through, without its markers.
        case heading(String)
        /// Consecutive "- ", "* ", "+ ", "• " or "1. " lines, blank lines between them allowed.
        case list([Item])
        /// The lines inside a ``` fence, or a line that is one `code` span.
        case code(String)
        /// A "| a | b |" table with its "|---|" row.
        case table(Table)
    }

    /// A list item: "•", its number ("2.") or letter ("b."), its text, a command indented under it, and how deep
    /// it nests (0 at the left).
    public struct Item: Equatable, Sendable {
        public var marker: String
        public var text: String
        public var code: String?
        public var level: Int

        public init(marker: String, text: String, code: String? = nil, level: Int = 0) {
            self.marker = marker
            self.text = text
            self.code = code
            self.level = level
        }
    }

    /// A table's header cells and rows, every row as wide as the header. Cells keep inline markdown.
    public struct Table: Equatable, Sendable {
        public var header: [String]
        public var rows: [[String]]

        public init(header: [String], rows: [[String]]) {
            self.header = header
            self.rows = rows
        }
    }

    /// Whether `line` (trimmed) ends a block whose fence opened with `ticks` backticks: at least as many and nothing
    /// else, so a message in a longer fence keeps the blocks inside it.
    public static func closesFence(_ line: String, ticks: Int) -> Bool {
        line.count >= ticks && line.allSatisfy { $0 == "`" }
    }

    /// `text` (or a `lead`) as blocks: blank lines end a paragraph; lists, headings, tables and code
    /// fences stand alone. Indented lines under a list item belong to it: a fence or a line that is one
    /// `code` span becomes its command, other text joins its text. An unclosed fence runs to the end.
    public static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        var items: [Item] = []
        /// Each open item's indent in columns, for its `level`.
        var indents: [Int] = []
        var code: [String]?
        var codeInItem = false
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !items.isEmpty { out.append(.list(items)) }
            paragraph = []
            items = []
            indents = []
        }
        func addItemCode(_ body: String) {
            let old = items[items.count - 1].code
            items[items.count - 1].code = old.map { $0 + "\n" + body } ?? body
        }
        /// The open fence's length.
        var ticks = 3
        func closeCode() {
            let body = (code ?? []).joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !body.isEmpty {
                if codeInItem, !items.isEmpty { addItemCode(dedent(body)) } else { out.append(.code(body)) }
            }
            code = nil
            codeInItem = false
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)
            let underItem = !items.isEmpty && raw.first?.isWhitespace == true
            i += 1
            if code != nil {
                if closesFence(line, ticks: ticks) { closeCode() } else { code?.append(String(raw)) }
            } else if line.hasPrefix("```") {
                if underItem {
                    if !paragraph.isEmpty { flush() }
                    codeInItem = true
                } else {
                    flush()
                }
                code = []
                ticks = line.prefix { $0 == "`" }.count
            } else if line.isEmpty {
                // A list stays open across blank lines; what comes next decides.
                if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))) }
                paragraph = []
            } else if var item = listItem(line) {
                if !paragraph.isEmpty { flush() }
                // Nesting: deeper than the item above is one level in; back out returns to that indent's level.
                let indent = raw.prefix(while: \.isWhitespace).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                while let last = indents.last, indent < last { indents.removeLast() }
                if indents.isEmpty || indent > indents.last! { indents.append(indent) }
                item.level = indents.count - 1
                items.append(item)
            } else if let span = codeSpan(line) {
                if underItem { addItemCode(span) } else { flush(); out.append(.code(span)) }
            } else if underItem, paragraph.isEmpty {
                items[items.count - 1].text += "\n" + line
            } else if i < lines.count, let table = table(header: line, separator: lines[i]) {
                flush()
                var table = table
                i += 1
                while i < lines.count, let row = cells(lines[i]) {
                    table.rows.append(fit(row, to: table.header.count))
                    i += 1
                }
                out.append(.table(table))
            } else if let title = heading(line) {
                flush()
                out.append(.heading(title))
            } else {
                if !items.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        if code != nil { closeCode() }
        flush()
        return out
    }

    /// "`npm test`" alone on its line → "npm test".
    private static func codeSpan(_ line: String) -> String? {
        guard line.count > 2, line.hasPrefix("`"), line.hasSuffix("`"), !line.hasPrefix("``") else { return nil }
        let inner = line.dropFirst().dropLast()
        guard !inner.contains("`"), !inner.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return String(inner)
    }

    /// Removes the indent every line of `body` shares.
    private static func dedent(_ body: String) -> String {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        let indent = lines.filter { !$0.allSatisfy(\.isWhitespace) }
            .map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        return lines.map { String($0.dropFirst(min(indent, $0.prefix(while: \.isWhitespace).count))) }
            .joined(separator: "\n")
    }

    // MARK: Tables

    /// A table's start: a header row, then a "|---|:--:|" row with as many columns.
    private static func table(header: String, separator: Substring) -> Table? {
        guard header.contains("|"), let head = cells(Substring(header)), let marks = cells(separator),
              marks.count == head.count,
              marks.allSatisfy({ m in m.contains("-") && m.allSatisfy { "-:".contains($0) } }) else { return nil }
        return Table(header: head, rows: [])
    }

    /// The cells of "| a | `b|c` | d \| e |", trimmed; nil for a line without "|". A "|" inside `code`
    /// or escaped as "\|" stays in its cell.
    private static func cells(_ raw: Substring) -> [String]? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        guard line.contains("|") else { return nil }
        if line.hasPrefix("|") { line.removeFirst() }
        if line.hasSuffix("|"), !line.hasSuffix("\\|") { line.removeLast() }
        var out: [String] = []
        var cell = ""
        var inCode = false
        var escaped = false
        for c in line {
            if escaped {
                cell.append(c == "|" ? "|" : "\\\(c)")
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "`" {
                inCode.toggle()
                cell.append(c)
            } else if c == "|", !inCode {
                out.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(c)
            }
        }
        if escaped { cell.append("\\") }
        out.append(cell.trimmingCharacters(in: .whitespaces))
        return out
    }

    private static func fit(_ row: [String], to count: Int) -> [String] {
        row.count >= count ? Array(row.prefix(count)) : row + Array(repeating: "", count: count - row.count)
    }

    private static func listItem(_ line: String) -> Item? {
        for bullet in ["- ", "* ", "+ ", "• "] where line.hasPrefix(bullet) {
            return Item(marker: "•", text: line.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        if let letter = line.first, ("a"..."z").contains(letter),
           line.dropFirst().hasPrefix(". ") || line.dropFirst().hasPrefix(") ") {
            let text = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return Item(marker: "\(letter).", text: text) }
        }
        let digits = line.prefix(while: \.isNumber)
        guard (1...3).contains(digits.count) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return Item(marker: digits + ".", text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    /// "## Title" → "Title"; "**Title:**" or "**Title**:" → "Title:".
    private static func heading(_ line: String) -> String? {
        if let hashes = line.firstIndex(where: { $0 != "#" }), hashes != line.startIndex,
           line.distance(from: line.startIndex, to: hashes) <= 6, line[hashes] == " " {
            return line[hashes...].trimmingCharacters(in: .whitespaces)
        }
        guard line.hasPrefix("**") else { return nil }
        let colon = line.hasSuffix("**:")
        guard colon || line.hasSuffix("**") else { return nil }
        let inner = line.dropFirst(2).dropLast(colon ? 3 : 2)
        guard !inner.isEmpty, !inner.contains("**") else { return nil }
        return inner.trimmingCharacters(in: .whitespaces) + (colon ? ":" : "")
    }

    /// The opening of `text` for a collapsed card: whole lines (paragraphs), then whole sentences, up to
    /// `limit` characters and `maxLines` lines. When something is left out, a trailing sentence or line
    /// ending in ":" goes too (it introduces what's hidden). A first sentence over the limit is cut at a
    /// word boundary with "…". Links, inline code and bare URLs are never split. `isCut`: anything left out.
    public static func lead(_ text: String, limit: Int = 220, maxLines: Int = 3) -> (text: String, isCut: Bool) {
        let full = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard full.count > limit || full.split(separator: "\n").count > maxLines else { return (full, false) }

        // Each unit carries the separator before it.
        var units: [String] = []
        var length = 0
        var lines = 0
        var blank = false
        var complete = true
        func add(_ unit: String) {
            units.append(unit)
            length += unit.count
        }
        scan: for raw in full.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { blank = true; continue }
            // A fence or table never shows in part.
            if line.hasPrefix("```") || line.hasPrefix("|") || lines == maxLines { complete = false; break }
            let sep = units.isEmpty ? "" : blank ? "\n\n" : "\n"
            blank = false
            lines += 1
            if length + sep.count + line.count <= limit {
                add(sep + line)
                continue
            }
            for (k, sentence) in sentences(line).enumerated() {
                let piece = (k == 0 ? sep : " ") + sentence
                guard length + piece.count <= limit else { complete = false; break scan }
                add(piece)
            }
            complete = false
            break
        }
        if complete { return (units.joined(), false) }

        // A trailing "…:" line or a heading introduces what's hidden.
        while units.count > 1, let last = units.last,
              endsWithColon(last) || heading(last.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
            units.removeLast()
        }
        guard !units.isEmpty else {
            let first = full.split(separator: "\n").first { !$0.hasPrefix("```") && !$0.hasPrefix("|") }.map(String.init) ?? full
            return (wordCut(sentences(first).first ?? first, limit: limit), true)
        }
        return (units.joined().trimmingCharacters(in: .whitespacesAndNewlines), true)
    }

    /// The http(s) links in `text` (markdown links and bare URLs), in order, without repeats, at most 3.
    public static func links(_ text: String) -> [Link] {
        var seen: Set<URL> = []
        var out: [Link] = []
        for range in text.ranges(of: bareURL) {
            guard let url = URL(string: trimURL(String(text[range]))), let host = url.host(), !host.isEmpty,
                  !seen.contains(url) else { continue }
            seen.insert(url)
            out.append(Link(url: url, label: label(url)))
            if out.count == 3 { break }
        }
        return out
    }

    // MARK: Lead

    /// `[label](url)`, `` `code` `` and bare URLs: never cut inside one.
    nonisolated(unsafe) private static let protected = try! Regex(#"\[[^\]\n]*\]\([^)\s]*\)|`[^`\n]*`|https?://[^\s<>\[\]`]+"#)
    nonisolated(unsafe) private static let bareURL = try! Regex(#"https?://[^\s<>\[\]()`"]+(?:\([^\s<>()`"]*\)[^\s<>\[\]()`"]*)*"#)
    private static let closers: Set<Character> = [")", "\"", "'", "*", "_", "”", "’"]

    /// The line's sentences, trimmed. A sentence ends at ".", "!" or "?" (plus closing marks) before a
    /// space, outside links, code and URLs, and not after "e.g" or "i.e".
    static func sentences(_ line: String) -> [String] {
        let guarded = line.ranges(of: protected)
        var out: [String] = []
        var start = line.startIndex
        var i = line.startIndex
        while i < line.endIndex {
            let c = line[i]
            if ".!?".contains(c), !guarded.contains(where: { $0.contains(i) }), !isAbbreviation(line[start..<i]) {
                var end = line.index(after: i)
                while end < line.endIndex, closers.contains(line[end]) { end = line.index(after: end) }
                if end < line.endIndex, line[end].isWhitespace {
                    out.append(line[start..<end].trimmingCharacters(in: .whitespaces))
                    start = end
                    i = end
                    continue
                }
            }
            i = line.index(after: i)
        }
        let rest = line[start...].trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    private static func isAbbreviation(_ before: Substring) -> Bool {
        let word = before.split(whereSeparator: \.isWhitespace).last?.lowercased() ?? ""
        return ["e.g", "i.e", "(e.g", "(i.e", "vs"].contains(word)
    }

    /// Ends in ":" once closing markup is ignored, e.g. "**Three things share:**".
    private static func endsWithColon(_ unit: String) -> Bool {
        unit.trimmingCharacters(in: CharacterSet(charactersIn: "*_` ").union(.whitespacesAndNewlines))
            .hasSuffix(":")
    }

    /// At most `limit` characters plus "…", cut at a space outside links, code and URLs. A link that
    /// starts the text and runs past the limit is kept whole.
    static func wordCut(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let guarded = text.ranges(of: protected)
        let end = text.index(text.startIndex, offsetBy: limit)
        var cut: String.Index?
        var i = end
        while i > text.startIndex {
            if text[i].isWhitespace, !guarded.contains(where: { $0.contains(i) }) { cut = i; break }
            i = text.index(before: i)
        }
        if cut == nil {
            // No space before the limit: keep an opening link whole, else cut hard.
            if let link = guarded.first(where: { $0.lowerBound == text.startIndex }) {
                cut = text[link.upperBound...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            } else {
                cut = end
            }
        }
        let head = text[..<cut!].trimmingCharacters(in: CharacterSet(charactersIn: ",;:—–-").union(.whitespaces))
        return head.count < text.count ? head + "…" : text
    }

    // MARK: Links

    /// Drops sentence punctuation after a bare URL, and a ")" it didn't open.
    private static func trimURL(_ s: String) -> String {
        var s = Substring(s)
        while let last = s.last {
            if ".,;:!?'\"*_".contains(last) {
                s = s.dropLast()
            } else if last == ")", s.filter({ $0 == "(" }).count < s.filter({ $0 == ")" }).count {
                s = s.dropLast()
            } else {
                break
            }
        }
        return String(s)
    }

    /// "Artifact", "Figma", "PR #12", "Issue #7", or the host without "www.".
    static func label(_ url: URL) -> String {
        let host = (url.host() ?? "").lowercased()
        let parts = url.pathComponents.filter { $0 != "/" }
        if host == "claude.ai", parts.first == "artifact" || parts.starts(with: ["code", "artifact"]) {
            return "Artifact"
        }
        if host == "github.com" || host == "www.github.com", parts.count >= 4, Int(parts[3]) != nil {
            if parts[2] == "pull" { return "PR #\(parts[3])" }
            if parts[2] == "issues" { return "Issue #\(parts[3])" }
        }
        if host == "figma.com" || host == "www.figma.com" { return "Figma" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
