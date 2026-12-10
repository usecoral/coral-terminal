import Foundation

/// Lines an agent's reply asks the person to put in a file (Figma FE1): "Add these to `.env`:" and the code block
/// after it. Add opens the file on the right with the lines at its end, unsaved; nothing is written until Save.
struct FileAdd: Equatable, Hashable, Sendable {
    /// The file as the reply names it: ".env", "config/.env.local", ".gitignore".
    let file: String
    /// The block's lines, as written, without blank lines at either end.
    let lines: [String]

    /// Add puts lines at the end of these only; any other file just opens (where to insert is a guess).
    var appends: Bool { FileAdds.appendable(file) }
}

/// Finding the lines a reply asks to add, the rows of the screen that show them, and what Add puts in the file.
/// Pure.
enum FileAdds {
    static let maxLines = 50

    nonisolated static func appendable(_ file: String) -> Bool {
        let name = (file as NSString).lastPathComponent.lowercased()
        return FileEdits.isEnvFile(name) || name == ".gitignore" || name == ".dockerignore"
    }

    /// Every ask in a reply: a line that says to add (or put, paste, append) something to a named file, and the
    /// fenced code block that follows it (its first non-blank line after). A shell block is a command to run, not
    /// lines for the file, and never counts.
    nonisolated static func adds(inReply text: String) -> [FileAdd] {
        let rows = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var found: [FileAdd] = []
        var i = 0
        while i < rows.count {
            guard let file = target(in: rows[i]) else {
                i += 1
                continue
            }
            var j = i + 1
            while j < rows.count, rows[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
            let fence = j < rows.count ? rows[j].trimmingCharacters(in: .whitespaces) : ""
            guard fence.hasPrefix("```") else {
                i += 1
                continue
            }
            let language = fence.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
            var body: [String] = []
            var k = j + 1
            while k < rows.count, !rows[k].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                body.append(rows[k])
                k += 1
            }
            while body.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { body.removeFirst() }
            while body.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { body.removeLast() }
            let shell = ["bash", "sh", "zsh", "shell", "console", "fish", "shellsession"].contains(language)
            if !shell || looksLikeContent(body, file: file), !body.isEmpty, body.count <= maxLines, k < rows.count,
               clean(body) {
                let add = FileAdd(file: file, lines: body)
                if !found.contains(add) { found.append(add) }
            }
            i = k + 1
        }
        return found
    }

    /// The file a line asks to add to: "Add these to `.env`:", "add the following to your .gitignore:", "Put this
    /// in config/.env.local". Nil when the line asks for nothing, or names no file.
    nonisolated static func target(in line: String) -> String? {
        let lower = line.lowercased()
        guard lower.range(of: #"\b(add|put|paste|append|set)\b"#, options: .regularExpression) != nil,
              let regex = try? NSRegularExpression(pattern: #"\b(?:to|in|into)\s+(?:your\s+|the\s+)?(`?)([\w./~-]+)`?"#,
                                                   options: .caseInsensitive) else { return nil }
        var named: [(word: String, quoted: Bool)] = []
        for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let range = Range(match.range(at: 2), in: line), let tick = Range(match.range(at: 1), in: line) else { continue }
            // Sentence marks after it go; a leading dot is the file's own (".env").
            var word = String(line[range])
            while let last = word.last, ":,.`".contains(last) { word.removeLast() }
            // A file name: a dot in it, inside the project (no home, absolute or parent paths).
            guard word.count > 1, word.contains("."), !word.hasPrefix("~"), !word.hasPrefix("/"),
                  !word.split(separator: "/").contains("..") else { continue }
            named.append((word, !line[tick].isEmpty))
        }
        // The file in backticks wins ("in Node.js, then add these to `.env`"); else the last one named.
        guard let word = (named.first { $0.quoted } ?? named.last)?.word else { return nil }
        // Claude Code's settings are the Allow card's (T5.19).
        if word.hasSuffix(".claude/settings.json") || word.hasSuffix(".claude/settings.local.json") { return nil }
        return word
    }

    /// A block fenced as shell that still holds the file's own lines ("```bash" around KEY=value), not a command
    /// that writes them ("echo KEY=x >> .env").
    nonisolated static func looksLikeContent(_ lines: [String], file: String) -> Bool {
        let env = FileEdits.isEnvFile(file)
        let commands = ["echo ", "printf ", "cat ", "cp ", "mv ", "touch ", "sed ", "tee ", "npm ", "git ", "cd "]
        return lines.allSatisfy { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { return true }
            if line.contains(">") || line.contains("|") || commands.contains(where: line.hasPrefix) { return false }
            return env ? FileEdits.envKey(line) != nil : !line.contains(" ")
        }
    }

    /// Nothing that draws nothing or reorders what shows: the card shows exactly what Add puts in.
    private nonisolated static func clean(_ lines: [String]) -> Bool {
        !lines.contains { line in
            line.unicodeScalars.contains {
                $0.properties.generalCategory == .format || ($0.properties.generalCategory == .control && $0 != "\t")
            }
        }
    }

    // MARK: On the screen

    /// Where the screen shows an add's lines (FE1): runs of rows, after the reply's indent, that hold its lines in
    /// order, all of them. A lone row that happens to read "dist" (a listing) is never one; nor is anything at
    /// the row's very start (a shell's output, not the reply). `rows`: the screen's text, row by row. Each hit is
    /// the add, its first row and each row's columns.
    nonisolated static func blocks(in rows: [String], among adds: [FileAdd]) -> [(add: FileAdd, row: Int, columns: [Range<Int>])] {
        var hits: [(FileAdd, Int, [Range<Int>])] = []
        let shown = rows.map { row -> (text: String, columns: Range<Int>)? in
            let chars = Array(row)
            var start = 0
            while start < chars.count, chars[start] == " " { start += 1 }
            var end = chars.count
            while end > start, chars[end - 1].isWhitespace { end -= 1 }
            guard start >= 2, end > start else { return nil }
            return (String(chars[start..<end]), start..<end)
        }
        for add in adds {
            let want = add.lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !want.isEmpty, want.contains(where: { $0.count >= 3 && $0.contains(where: \.isLetter) }) else { continue }
            var row = 0
            while row + want.count <= shown.count {
                let run = shown[row..<(row + want.count)]
                if zip(run, want).allSatisfy({ $0?.text == $1 }) {
                    hits.append((add, row, run.compactMap { $0?.columns }))
                    row += want.count
                } else {
                    row += 1
                }
            }
        }
        return hits
    }

    /// The add a row shows a line of, when that row is in one of `blocks`' runs.
    nonisolated static func find(in row: String, among adds: [FileAdd]) -> (add: FileAdd, columns: Range<Int>)? {
        guard let hit = blocks(in: [row], among: adds.filter { $0.lines.filter { !$0.isEmpty }.count == 1 }).first
        else { return nil }
        return (hit.add, hit.columns[0])
    }

    // MARK: What Add puts in

    /// The file's text with the lines at its end, on a line of their own; lines already there are left out (in a
    /// `.env`, a key already set is too). Line breaks follow the file's own.
    nonisolated static func appended(_ lines: [String], to text: String, envFile: Bool) -> (text: String, added: [String]) {
        let have = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        let keys: Set<String> = envFile ? Set(have.compactMap { FileEdits.envKey($0) }) : []
        let new = lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, have.contains(trimmed) { return false }
            if envFile, let key = FileEdits.envKey(line), keys.contains(key) { return false }
            return true
        }
        guard !new.isEmpty else { return (text, []) }
        let crlf = text.contains("\r\n")
        let br = crlf ? "\r\n" : "\n"
        var out = text
        if !out.isEmpty, !(out.hasSuffix("\n") || out.hasSuffix("\r\n")) { out += br }
        out += new.joined(separator: br) + br
        return (out, new)
    }
}
