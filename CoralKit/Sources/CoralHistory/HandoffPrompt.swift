import Foundation

/// Hand off's texts: what Coral asks the old session for, the note it falls back to, and the first prompt of
/// the new session.
public enum HandoffPrompt {
    /// Sent to the old session (as a note while it works, else as its next prompt).
    public static let request = """
        Coral is handing this work to a fresh session. If you're in the middle of a change, finish it and leave \
        the code building first. Then reply with only a handoff note in Markdown: a first line `# ` with a title of \
        two to five words naming the work, then a body with these sections:
        ## Done
        ## Decisions
        ## Open issues
        ## Next step
        Be specific: file paths, commands, and what's verified. Don't change any files for the note.
        """

    /// The note when the session ended, timed out or couldn't be asked before it wrote one.
    public static func fallback(task: String, lastMessage: String?) -> String {
        let last = lastMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        return "## Done\n\(task): the session ended without writing a handoff note.\n\n## Its last message\n"
            + ((last?.isEmpty ?? true) ? "(none)" : last!)
    }

    /// The new session's first prompt, pointing to the history file (`HandoffHistory`) when there is one.
    public static func continuePrompt(note: String, history: String? = nil) -> String {
        let prompt = "Continue the work from this handoff note, written by the previous session in this folder:\n\n---\n"
            + note.trimmingCharacters(in: .whitespacesAndNewlines) + "\n---"
        guard let history else { return prompt }
        return prompt + "\n\nThe previous session's whole conversation is in `\(history)`: its prompts and replies in "
            + "full, one line per tool step, no tool output. Search it when you need something the note doesn't say. "
            + "Don't read it whole."
    }

    /// Whether a prompt is Coral's note request (`request`), as a transcript shows it.
    public static func isRequest(_ prompt: String) -> Bool {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(requestLead)
    }

    /// The history file a new session's first prompt points to (`continuePrompt(note:history:)`), nil for any other
    /// prompt. Its sentence comes after the note, so the last match is it, whatever the note says.
    public static func historyPath(inContinuePrompt prompt: String) -> String? {
        guard prompt.hasPrefix(continueLead), let start = prompt.range(of: historyLead, options: .backwards),
              let end = prompt.range(of: "`", range: start.upperBound..<prompt.endIndex) else { return nil }
        let path = String(prompt[start.upperBound..<end.lowerBound])
        return path.isEmpty ? nil : path
    }

    static let requestLead = "Coral is handing this work to a fresh session."
    static let continueLead = "Continue the work from this handoff note"
    static let historyLead = "The previous session's whole conversation is in `"

    /// The user's own handoff command: any slash command whose name contains "handoff" (`/handoff`,
    /// `/handoff tests next`, `/my-skills:handoff`), at the start of the prompt.
    public static func isUserCommand(_ prompt: String) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.range(of: #"^/[\w:-]*handoff[\w:-]*(\s|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A Markdown file the agent wrote for the user's command: `.md`, "handoff" in its name. macOS
    /// `mktemp -t handoff-XXXXXX.md` adds its random part after the name: "handoff-XXXXXX.md.5H3D64CH3U".
    public static func isNoteFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name.contains("handoff") && (name.hasSuffix(".md") || name.contains(".md."))
    }

    // MARK: The new session's name

    /// The note a new session's first prompt carries (`continuePrompt(note:history:)`), nil for any other prompt.
    public static func note(inContinuePrompt prompt: String) -> String? {
        guard prompt.hasPrefix(continueLead), let start = prompt.range(of: "\n---\n"),
              let end = prompt.range(of: "\n---", options: .backwards), end.lowerBound >= start.upperBound
        else { return nil }
        return String(prompt[start.upperBound..<end.lowerBound])
    }

    /// The note file the user's own handoff command left, as a session's first prompt names it
    /// ("continue /tmp/handoff-ab12.md", "read @~/notes/HANDOFF.md"): the first absolute or `~` path to one.
    public static func noteFile(inPrompt prompt: String) -> String? {
        let edges = CharacterSet(charactersIn: "\"'`()[]<>,;:").union(.whitespaces)
        for word in prompt.split(whereSeparator: \.isWhitespace) {
            var path = word.trimmingCharacters(in: edges)
            if path.hasPrefix("@") { path.removeFirst() }
            while path.hasSuffix(".") && !path.lowercased().hasSuffix(".md") { path.removeLast() }
            guard path.hasPrefix("/") || path.hasPrefix("~/"), isNoteFile(path) else { continue }
            return (path as NSString).expandingTildeInPath
        }
        return nil
    }

    /// The tab name a note gives the session that continues it: its opening `# ` title, a "Handoff:" lead dropped, at
    /// most six words. Nil when it opens with no title, or one that only says "Handoff" or a date.
    public static func title(fromNote note: String) -> String? {
        var lines = note.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // A front matter block before it.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines.removeSubrange(...end) }
        guard let first = lines.first(where: { !$0.isEmpty }), first.hasPrefix("# ") else { return nil }
        var text = String(first.dropFirst(2)).filter { !"*_`".contains($0) }
        let lead = #"^(\w+ )?hand ?offs?( notes?| document| doc)?\s*([:|\u{00B7}\u{2013}\u{2014}-]\s*|$)"#
        if let range = text.range(of: lead, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        // "Handoff 2026-11-16" names a day, not the work.
        let words = text.replacingOccurrences(of: #"hand ?offs?"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard words.contains(where: \.isLetter) else { return nil }
        return shortTitle(text)
    }

    /// A tab name from a title: one line, at most six words and 40 characters, no trailing punctuation but a closing
    /// bracket or quote, first letter capitalized unless the first word has capitals of its own ("iOS"). Control and format characters (a right-to-left override) go: the name is read from a file.
    /// Nil when nothing is left.
    public static func shortTitle(_ text: String) -> String? {
        let shown = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
        }))
        var words = shown.split(whereSeparator: \.isWhitespace).prefix(6).map(String.init)
        while words.count > 1, words.joined(separator: " ").count > 40 { words.removeLast() }
        var title = words.joined(separator: " ")
        if title.count > 40 { title = String(title.prefix(39)) + "\u{2026}" }
        let trailing = CharacterSet.punctuationCharacters.subtracting(.init(charactersIn: ")]\"'\u{2019}\u{201D}\u{2026}"))
        while let last = title.unicodeScalars.last, trailing.contains(last) { title.unicodeScalars.removeLast() }
        guard let head = title.first else { return nil }
        let firstWord = title.prefix { !$0.isWhitespace }
        return firstWord.dropFirst().contains(where: \.isUppercase) ? title : head.uppercased() + title.dropFirst()
    }
}
