import Foundation

/// SP2: a saved prompt's text, read as plain words and `{ }` blanks. "Run {test}, find why it fails" has one
/// blank, "test". A blank's name is 1 to 40 letters, digits, spaces or `_ . / -`, starting with a letter or digit;
/// anything else in braces (code, JSON) stays text. Pure.
enum PromptTemplate {
    enum Part: Equatable, Sendable {
        case text(String)
        case blank(String)
    }

    private static let blank = try! NSRegularExpression(pattern: #"\{([\p{L}\p{N}][\p{L}\p{N} _./-]{0,39})\}"#)

    /// The text cut into words and blanks, in order. Adjacent text is joined.
    static func parts(_ text: String) -> [Part] {
        let ns = text as NSString
        var parts: [Part] = []
        var at = 0
        for match in blank.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > at {
                parts.append(.text(ns.substring(with: NSRange(location: at, length: match.range.location - at))))
            }
            let name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            parts.append(.blank(name))
            at = NSMaxRange(match.range)
        }
        if at < ns.length { parts.append(.text(ns.substring(from: at))) }
        return parts
    }

    /// The blanks' names in order, repeats kept.
    static func blanks(in text: String) -> [String] {
        parts(text).compactMap { if case .blank(let name) = $0 { name } else { nil } }
    }

    /// Ranges (UTF-16) of each `{name}` in `text`, braces included.
    static func blankRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        return blank.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
    }

    /// The text with every blank filled from `values`, in order. Nil when a value is missing or empty.
    static func filled(_ text: String, values: [String]) -> String? {
        var index = 0
        var out = ""
        for part in parts(text) {
            switch part {
            case .text(let words): out += words
            case .blank:
                guard index < values.count, !values[index].isEmpty else { return nil }
                out += values[index]
                index += 1
            }
        }
        return out
    }

    /// A `/` word from a name: lowercase letters, digits and "-", at most 32. "Review before merge" gives
    /// "review-before-merge".
    static func word(from name: String) -> String {
        var out = ""
        for ch in name.lowercased() {
            if (ch.isLetter || ch.isNumber) && ch.isASCII {
                out.append(ch)
            } else if !out.isEmpty && out.last != "-" {
                out.append("-")
            }
        }
        out = String(out.prefix(32))
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// Whether `word` (without its slash) is a usable `/` word: 1 to 32 of a-z, 0-9, "-" and "_", starting with a
    /// letter or digit.
    static func isValidWord(_ word: String) -> Bool {
        guard let first = word.first, word.count <= 32, first.isASCII, first.isLetter || first.isNumber else {
            return false
        }
        return word.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
