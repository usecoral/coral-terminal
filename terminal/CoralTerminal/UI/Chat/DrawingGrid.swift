import SwiftUI

/// A drawing that holds right-to-left words, set as a grid of monospaced cells. As one Text it breaks: the mono
/// face has no Hebrew, so those letters come from a wider fallback and push the borders after them, and the bidi
/// algorithm reads `│ בקשה │ → │ מטמון │` as one right-to-left run and swaps the boxes. Here each line is cut
/// into pieces (every border or arrow alone, words between them), and each piece is drawn at its own column, so
/// borders stay in their columns and every word reads its own way. Lines stack with no gap so strokes meet.
struct DrawingGrid: View {
    /// The drawing as shown (`CodeContent.display`: tabs already spaces).
    let text: String
    let size: CGFloat

    /// Draws as a grid only when the drawing holds a right-to-left letter; others stay one Text.
    nonisolated static func usesGrid(_ text: String) -> Bool { TextDirection.containsRTL(text) }

    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let advance = CodeContent.advance(size)
        let width = CGFloat(lines.map(\.count).max() ?? 0) * advance
        let font = TypeScale.mono(size)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                // A blank cell sets the line's height in the mono face; the pieces sit on its baseline.
                Text(" ")
                    .font(font)
                    .hidden()
                    .frame(width: width, alignment: .leading)
                    .overlay(alignment: Self.baseline) {
                        ZStack(alignment: Self.baseline) {
                            ForEach(Array(Self.pieces(line).enumerated()), id: \.offset) { _, piece in
                                Text(piece.text)
                                    .font(font)
                                    .fixedSize()
                                    .readingDirection(of: piece.text)
                                    .offset(x: CGFloat(piece.column) * advance)
                            }
                        }
                    }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private static let baseline = Alignment(horizontal: .leading, vertical: .firstTextBaseline)

    /// One line cut into pieces, each with the column it starts in (one Character is one column). Borders,
    /// blocks, arrows and shapes are pieces of their own; other characters join into a piece until two spaces
    /// in a row end it. Spaces at a piece's edges are dropped: they only move the column.
    nonisolated static func pieces(_ line: Substring) -> [(column: Int, text: String)] {
        var out: [(column: Int, text: String)] = []
        var start: Int?
        var piece = ""
        var spaces = 0
        func flush() {
            if let start { out.append((start, piece)) }
            start = nil
            piece = ""
            spaces = 0
        }
        for (column, character) in line.enumerated() {
            if isSeparator(character) {
                flush()
                out.append((column, String(character)))
            } else if character == " " {
                guard start != nil else { continue }
                spaces += 1
                if spaces >= 2 { flush() }
            } else {
                if start == nil { start = column } else if spaces == 1 { piece.append(" ") }
                spaces = 0
                piece.append(character)
            }
        }
        flush()
        return out
    }

    nonisolated static func pieces(_ line: String) -> [(column: Int, text: String)] { pieces(Substring(line)) }

    /// Box drawing and blocks (U+2500 to U+259F), arrows (U+2190 to U+21FF), shapes (U+25A0 to U+25FF).
    nonisolated static func isSeparator(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let s = character.unicodeScalars.first else { return false }
        switch s.value {
        case 0x2500...0x259F, 0x2190...0x21FF, 0x25A0...0x25FF: return true
        default: return false
        }
    }
}
