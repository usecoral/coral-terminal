import CoralKit
import Foundation
import SwiftUI

/// Which way a piece of agent text reads: the first strong letter decides (UAX #9 rules P2 and P3), so a
/// Hebrew sentence with `search.ts` in it reads right to left and an English one with a Hebrew word doesn't.
/// Markdown code spans don't count: "`notes.txt` נוצר" is Hebrew.
enum TextDirection {
    static func isRightToLeft(_ text: String) -> Bool {
        var inCode = false
        for scalar in text.unicodeScalars {
            if scalar == "`" { inCode.toggle(); continue }
            if inCode { continue }
            if isStrongRTL(scalar) { return true }
            if isLetter(scalar) { return false }
        }
        return false
    }

    static func layout(_ text: String) -> LayoutDirection { isRightToLeft(text) ? .rightToLeft : .leftToRight }

    /// Hebrew, Arabic, Syriac, Thaana, NKo and their presentation forms: letters only. Points and marks are
    /// alphabetic in Unicode (Other_Alphabetic) but not strong, and digits aren't either.
    static func isStrongRTL(_ s: Unicode.Scalar) -> Bool {
        guard isLetter(s) else { return false }
        switch s.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return true
        default: return false
        }
    }

    static func containsRTL(_ text: String) -> Bool { text.unicodeScalars.contains(where: isStrongRTL) }

    /// The text as drawn in a place laid out `direction`. Text draws in the direction of its first letter, code
    /// included, so a Hebrew line that opens with `notes.txt` gets a right-to-left mark in front. In a right-to-left
    /// place, a line with any right-to-left letter reads right to left too ("p95 181 ms, תוספת של 40 MB" keeps
    /// "40 MB" together). Display only: Copy buttons copy the agent's text, never this; a hand selection of such a
    /// line does carry the invisible mark.
    static func shown(_ text: String, in direction: LayoutDirection) -> String {
        needsMark(text, in: direction) ? "\u{200F}" + text : text
    }

    /// `AgentMarkdown.attributed(text)` with the same mark, put in front after parsing so a leading `**` still
    /// opens bold. With `links` off a link is left as its words: nothing to press.
    static func markdown(_ text: String, in direction: LayoutDirection, links: Bool = true) -> AttributedString {
        var out = AgentMarkdown.attributed(text)
        if !links { out.link = nil }
        if needsMark(text, in: direction) { out.insert(AttributedString("\u{200F}"), at: out.startIndex) }
        return out
    }

    private static func needsMark(_ text: String, in direction: LayoutDirection) -> Bool {
        let rtl = isRightToLeft(text) || (direction == .rightToLeft && containsRTL(text))
        return rtl && !startsRightToLeft(text)
    }

    /// Whether the first letter, code spans included, is a right-to-left one: the direction text takes by itself.
    private static func startsRightToLeft(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first(where: isLetter) else { return false }
        return isStrongRTL(first)
    }

    /// A letter (the L* general categories), never a combining point or mark.
    private static func isLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }
}

extension View {
    /// Lays the view out in `direction`; nil keeps the direction it is in. Always the same modifier, so a block
    /// whose direction changes keeps its state and animates.
    func readingDirection(_ direction: LayoutDirection?) -> some View {
        modifier(ReadingDirection(direction: direction))
    }

    /// Lays the view out right to left when `text` reads that way; otherwise leaves it as it is.
    func readingDirection(of text: String) -> some View {
        readingDirection(TextDirection.isRightToLeft(text) ? .rightToLeft : nil)
    }
}

private struct ReadingDirection: ViewModifier {
    let direction: LayoutDirection?
    @Environment(\.layoutDirection) private var inherited

    func body(content: Content) -> some View {
        content.environment(\.layoutDirection, direction ?? inherited)
    }
}
