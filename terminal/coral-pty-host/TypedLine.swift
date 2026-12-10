import Foundation
#if !TERMINALKIT_COMPILED_IN
import TerminalKit
#endif

/// T1.9: one cell of the cursor's row, as `ScreenModel.typedLine` reads it. `line` is pure, so the tests check it on
/// rows they build (compiled into them, like `ShellIntegration.swift`).
struct TypedCell: Equatable {
    /// The terminal tagged it as typed input (after the shell's 133;B mark).
    var input: Bool
    /// The second half of a wide character, which holds no text of its own.
    var spacer: Bool
    /// Its text; empty for a blank cell.
    var text: String

    /// The input cells from the first to the last that holds text, blanks between them as spaces. Spaces after the
    /// cursor that end the line are blank too: zle wipes a longer line it redraws by writing spaces over it, while a
    /// space the person typed sits before the cursor. The cursor is at the end when it sits right after that last cell (or anywhere past the prompt when nothing is typed yet), nothing
    /// that is input follows it, and the line fits in this one row.
    static func line(_ cells: [TypedCell], cursor: Int, prompt: UInt32, oneRow: Bool) -> ShellLine {
        guard let first = cells.firstIndex(where: \.input) else {
            return ShellLine(prompt: prompt, text: "", atEnd: false)
        }
        let cursorAt = min(max(cursor, 0), cells.count)
        func holdsText(_ i: Int) -> Bool { !cells[i].text.isEmpty && !(i >= cursorAt && cells[i].text == " ") }
        let last = cells.indices.last(where: { cells[$0].input && holdsText($0) })
        var text = ""
        if let last, last >= first {
            for cell in cells[first...last] where !cell.spacer {
                text += cell.text.isEmpty ? " " : cell.text
            }
        }
        var end = (last ?? (first - 1)) + 1
        // A wide character's spacer belongs to it.
        while end < cells.count, cells[end].spacer { end += 1 }
        let typedEnd = last == nil ? first : end
        // A right prompt past the cursor is tagged as prompt, not input, so it doesn't count.
        let restClear = (cursorAt..<cells.count).allSatisfy { !cells[$0].input || !holdsText($0) || cells[$0].spacer }
        let atEnd = oneRow && restClear && (last == nil ? cursor >= first : cursor == typedEnd)
        return ShellLine(prompt: prompt, text: text, atEnd: atEnd)
    }
}
