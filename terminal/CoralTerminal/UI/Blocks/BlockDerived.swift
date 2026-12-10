import os
import SwiftUI

/// What a block draws from its plain inputs, made once and kept: a file's lines in syntax colors, a Markdown file's
/// blocks, a code block sorted into text, drawing, columns or diff. A tree carries only text (docs/36 §8.2), so the
/// same text arrives on every redraw; the few most recent of each are remembered here. A source that already made one
/// off the main thread (`FileDoc.refresh`) hands it over with `remember` each time it builds its tree
/// (`FileSource`), so drawing a file never does the work again.
enum BlockDerived {
    private struct Entry<Value: Sendable>: Sendable {
        let text: String
        let extra: String?
        let value: Value
    }

    private struct Kept: Sendable {
        var lines: [Entry<[AttributedString]>] = []
        var markdown: [Entry<[ReplyBlock]>] = []
        var code: [Entry<CodeContent>] = []
    }

    private static let kept = OSAllocatedUnfairLock(initialState: Kept())

    /// The entry for `text`, moved to the front; made (outside the lock) and kept when there is none. Looked up by
    /// comparing, which for the same string in memory (the usual case) costs nothing whatever its size.
    private static func find<Value: Sendable>(_ list: WritableKeyPath<Kept, [Entry<Value>]> & Sendable, _ text: String,
                                              _ extra: String?, keep: Int, make: () -> Value) -> Value {
        let found: Value? = kept.withLock { kept in
            guard let index = kept[keyPath: list].firstIndex(where: { $0.extra == extra && $0.text == text }) else { return nil }
            if index > 0 { kept[keyPath: list].insert(kept[keyPath: list].remove(at: index), at: 0) }
            return kept[keyPath: list][0].value
        }
        if let found { return found }
        let value = make()
        kept.withLock { kept in
            kept[keyPath: list].insert(Entry(text: text, extra: extra, value: value), at: 0)
            if kept[keyPath: list].count > keep { kept[keyPath: list].removeLast(kept[keyPath: list].count - keep) }
        }
        return value
    }

    /// A file's text by line, in syntax colors when `language` (its extension) names one the colorer knows.
    static func lines(_ text: String, language: String?) -> [AttributedString] {
        find(\.lines, text, language, keep: 6) { makeLines(text, language: language) }
    }

    static func markdown(_ text: String) -> [ReplyBlock] {
        find(\.markdown, text, nil, keep: 6) { ReplyBlock.make(text) }
    }

    /// A code block as the chat sorts it; `info` is its fence's words ("swift", "diff README.md").
    static func code(_ text: String, info: String?) -> CodeContent {
        find(\.code, text, info, keep: 32) { CodeContent(text, info: info) }
    }

    static func remember(lines: [AttributedString], of text: String, language: String?) {
        _ = find(\.lines, text, language, keep: 6) { lines }
    }

    static func remember(markdown blocks: [ReplyBlock], of text: String) {
        _ = find(\.markdown, text, nil, keep: 6) { blocks }
    }

    static func remember(_ code: CodeContent) {
        _ = find(\.code, code.text, code.info, keep: 32) { code }
    }

    /// The work behind `lines`, for a source to do off the main thread. Tabs become 4 spaces; code past
    /// `FileDoc.colorLimit` stays plain. A file's last line break ends its last line; it doesn't start another
    /// (editors count it the same way).
    nonisolated static func makeLines(_ text: String, language: String?) -> [AttributedString] {
        let display = text.replacingOccurrences(of: "\t", with: "    ")
        let colored = language.map {
            CodeSyntax.highlighted(display, language: $0, base: Theme.textPrimary, limit: FileDoc.colorLimit)
        } ?? AttributedString(display)
        var lines = AttributedLines.split(colored)
        if lines.count > 1, lines.last?.characters.isEmpty == true { lines.removeLast() }
        return lines
    }
}
