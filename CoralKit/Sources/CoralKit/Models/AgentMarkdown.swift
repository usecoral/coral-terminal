import Foundation

/// Agent text (a turn summary) for display: **bold**, *italic*, `code` and links render; "- ", "* "
/// and "+ " lines become "• " bullets; "#" heading marks and ``` fence lines are dropped. A `**` or
/// `` ` `` left unpaired by a cut is removed rather than shown. Line breaks are kept.
public enum AgentMarkdown {
    public static func attributed(_ text: String) -> AttributedString {
        let source = balanced(lines(text))
        #if canImport(Darwin)
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard var result = try? AttributedString(markdown: source, options: options) else { return AttributedString(source) }
        // Only web links stay tappable: agent text must not open coral://, shortcuts:// or other apps' schemes.
        for run in result.runs {
            guard let url = run.link else { continue }
            let scheme = url.scheme?.lowercased()
            if scheme != "http" && scheme != "https" { result[run.range].link = nil }
        }
        return result
        #else
        // No Markdown parser in Linux Foundation: the text stays as written.
        return AttributedString(source)
        #endif
    }

    /// The same text without markup, on one line (for single-line rows).
    public static func plain(_ text: String) -> String {
        String(attributed(text).characters).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    static func lines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { raw -> String? in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { return nil }
            if let hashes = line.firstIndex(where: { $0 != "#" }), hashes != line.startIndex,
               line[hashes] == " " {
                line = String(line[line.index(after: hashes)...])
            }
            for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
                line = "• " + line.dropFirst(2)
            }
            return line
        }
        .joined(separator: "\n")
    }

    /// Drops the last `**` and the last `` ` `` when there is an odd number of them.
    static func balanced(_ text: String) -> String {
        var s = text
        for marker in ["**", "`"] {
            let ranges = s.ranges(of: marker)
            if ranges.count % 2 == 1, let last = ranges.last { s.removeSubrange(last) }
        }
        return s
    }
}
