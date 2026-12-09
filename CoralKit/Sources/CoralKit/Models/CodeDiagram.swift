import Foundation

/// What a code block (`AgentReply.Block.code`) is, for a narrow screen: a column diagram to read column by
/// column, a drawing that must keep its line breaks, or text that can wrap.
public enum CodeDiagram: Equatable, Sendable {
    /// Side-by-side columns, each read top to bottom. `flows`: arrows ("──►", "→") lead from one to the next.
    case columns([Column], flows: Bool)
    /// Box drawing, trees, arrows or space-aligned text: wrapping would break it.
    case drawing
    /// Commands and other text that wraps fine.
    case text

    /// A column: its header and its items, wrapped lines joined back together.
    public struct Column: Equatable, Sendable {
        public var title: String
        public var items: [String]

        public init(title: String, items: [String]) {
            self.title = title
            self.items = items
        }
    }

    public static func classify(_ code: String) -> CodeDiagram {
        let lines = code.replacingOccurrences(of: "\t", with: "    ")
            .split(separator: "\n", omittingEmptySubsequences: false).map(Array.init)
        if let (columns, flows) = columns(lines) { return .columns(columns, flows: flows) }
        return isDrawing(lines) ? .drawing : .text
    }

    // MARK: Columns

    private static let ruleChars: Set<Character> = ["─", "━", "═", "-", "="]
    private static let arrowChars: Set<Character> = ["─", "━", "-", "=", "►", "▶", ">", "→", "⟶", "➜", "<", "◄", "←"]

    /// A header line, a rule line with a run of "───" under each column, then rows. Every piece of a row
    /// (text set apart by two or more spaces) belongs to the column it starts in.
    private static func columns(_ lines: [[Character]]) -> ([Column], Bool)? {
        guard let r = lines.firstIndex(where: isRule), r >= 1 else { return nil }
        let starts = segments(lines[r]).map(\.start)
        guard starts.count >= 2, lines[..<(r - 1)].allSatisfy({ String($0).allSatisfy(\.isWhitespace) }) else { return nil }
        func column(_ start: Int) -> Int {
            // The last column starting at or before the piece, with a little slack for a nudged header.
            starts.lastIndex { $0 <= start + 2 } ?? 0
        }

        var titles = Array(repeating: [String](), count: starts.count)
        for s in segments(lines[r - 1]) { titles[column(s.start)].append(s.text) }
        guard titles.allSatisfy({ !$0.isEmpty }) else { return nil }

        var cells = Array(repeating: [String](), count: starts.count)
        var flows = false
        for line in lines[(r + 1)...] {
            for s in segments(line) {
                if s.text.allSatisfy(arrowChars.contains) { flows = true; continue }
                cells[column(s.start)].append(s.text)
            }
        }
        guard cells.contains(where: { !$0.isEmpty }) else { return nil }
        let columns = zip(titles, cells).map { Column(title: $0.joined(separator: " "), items: join($1)) }
        return (columns, flows)
    }

    /// "───   ───────" with at least two runs, nothing else on the line.
    private static func isRule(_ line: [Character]) -> Bool {
        let ink = line.filter { !$0.isWhitespace }
        return ink.count >= 6 && ink.allSatisfy(ruleChars.contains) && segments(line).count >= 2
    }

    /// The line's pieces set apart by two or more spaces, with the column each starts at.
    private static func segments(_ line: [Character]) -> [(start: Int, text: String)] {
        var out: [(Int, String)] = []
        var i = 0
        while i < line.count {
            guard !line[i].isWhitespace else { i += 1; continue }
            let start = i
            var end = i
            while end < line.count {
                if line[end].isWhitespace, end + 1 >= line.count || line[end + 1].isWhitespace { break }
                end += 1
            }
            out.append((start, String(line[start..<end])))
            i = end
        }
        return out
    }

    /// A column's lines as items: a line continues the one above when that one ends in "," or both meet
    /// as plain words ("asks you" / "when unsure"); names like "add_extras" and capitalized lines start a new one.
    private static func join(_ lines: [String]) -> [String] {
        var items: [String] = []
        for line in lines {
            if let last = items.last, continues(last, line) {
                items[items.count - 1] = last + " " + line
            } else {
                items.append(line)
            }
        }
        return items
    }

    private static func continues(_ previous: String, _ next: String) -> Bool {
        if previous.hasSuffix(",") { return true }
        guard let first = next.first, first.isLowercase, previous.contains(" "),
              let before = previous.split(separator: " ").last, let after = next.split(separator: " ").first else { return false }
        return before.allSatisfy(\.isLetter) && after.allSatisfy(\.isLetter)
    }

    // MARK: Drawings

    /// Box drawing, tree and arrow characters, or two lines with text lined up after a wide gap.
    private static func isDrawing(_ lines: [[Character]]) -> Bool {
        let drawn = lines.contains { line in
            line.contains { c in
                c.unicodeScalars.contains { (0x2500...0x259F).contains($0.value) || (0x2190...0x21FF).contains($0.value) }
                    || "►▶◄▼▲".contains(c)
            }
        }
        if drawn { return true }
        let aligned = lines.filter { line in
            let text = String(line).trimmingCharacters(in: .whitespaces)
            return text.contains("   ") && !text.hasPrefix("#") && !text.hasPrefix("//")
        }
        return aligned.count >= 2
    }
}
