import Foundation

/// "[Image #N]" in a row of terminal text (T5.7), by cell: what Claude Code and Codex print where an image was
/// pasted. Only that exact form is read, so prose that looks nearly like it is never taken for one. Whether a
/// number names an image is asked elsewhere (`WorkspaceUI.pastedImage`); this only finds the text.
enum ImagePlaceholders {
    struct Found: Equatable, Sendable {
        /// N, as the agent wrote it.
        let number: Int
        /// The cells it covers, brackets included, counted from 0.
        let columns: Range<Int>
    }

    /// What every placeholder starts with: a screen without it has none.
    nonisolated static let marker = "[Image #"
    /// The most digits read. No agent counts that far, and the number always fits.
    nonisolated static let maxDigits = 9

    /// Every placeholder in a row, left to right. The number is ASCII digits in its plain form ("7", never "07"
    /// or "７"). Columns count cells, so a wide character earlier in the row moves what follows by two; once a
    /// character's width can't be told (`cells`), nothing after it is found rather than found in the wrong place.
    nonisolated static func find(in row: String) -> [Found] {
        guard row.contains(marker) else { return [] }
        let chars = Array(row)
        let head = Array(marker)
        var found: [Found] = []
        var column = 0
        var i = 0
        while i < chars.count {
            if chars[i] == "[", let (number, length) = placeholder(chars, at: i, head: head) {
                found.append(Found(number: number, columns: column..<column + length))
                column += length
                i += length
                continue
            }
            guard let width = cells(chars[i]) else { break }
            column += width
            i += 1
        }
        return found
    }

    /// The placeholder that starts at `chars[i]`: its number and how many characters (each one cell) it is long.
    private nonisolated static func placeholder(_ chars: [Character], at i: Int, head: [Character]) -> (Int, Int)? {
        guard i + head.count < chars.count, chars[i..<i + head.count].elementsEqual(head) else { return nil }
        var end = i + head.count
        var number = 0
        while end < chars.count, let digit = chars[end].asciiValue, (48...57).contains(digit) {
            number = number * 10 + Int(digit - 48)
            end += 1
            guard end - i - head.count <= maxDigits else { return nil }
        }
        let digits = end - i - head.count
        guard digits > 0, end < chars.count, chars[end] == "]" else { return nil }
        // "07" is not how an agent writes 7.
        guard digits == 1 || chars[i + head.count] != "0" else { return nil }
        return (number, end + 1 - i)
    }

    /// How many cells a character takes in the terminal: 1, or 2 for the wide ones (CJK, full-width forms, emoji).
    /// nil when it can't be told from the character alone: a control character, or one made of several code points
    /// (a letter with a combining mark, a flag, a joined emoji), which terminals lay out each their own way.
    nonisolated static func cells(_ character: Character) -> Int? {
        let scalars = character.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        let value = scalar.value
        if value < 0x7F { return value >= 0x20 ? 1 : nil }
        switch scalar.properties.generalCategory {
        case .control, .format, .nonspacingMark, .enclosingMark, .surrogate, .unassigned: return nil
        default: break
        }
        if scalar.properties.isEmojiPresentation { return 2 }
        if wide.contains(where: { $0.contains(value) }) { return 2 }
        if value < 0x1100 || narrow.contains(where: { $0.contains(value) }) { return 1 }
        return nil
    }

    /// East Asian wide and full-width ranges, and the emoji blocks.
    private nonisolated static let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
        0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF00...0xFF60,
        0xFFE0...0xFFE6, 0x1B000...0x1B2FF, 0x1F200...0x1F2FF, 0x1F300...0x1F64F, 0x1F900...0x1F9FF,
        0x20000...0x3FFFD,
    ]

    /// Past the alphabets, the blocks agents draw their screens with, one cell each: punctuation, arrows, math,
    /// box lines, shapes, symbols and dingbats ("❯", "●", "✻"), braille spinners, and a font's own icons.
    private nonisolated static let narrow: [ClosedRange<UInt32>] = [
        0x2000...0x206F, 0x2190...0x23FF, 0x2500...0x27BF, 0x2800...0x28FF, 0xE000...0xF8FF,
    ]
}
