import Foundation

/// Editing a file in the pane on the right (Figma FE2 to FE4): which lines changed, merging the person's edits with
/// the agent's when both changed the file, keeping the file's own line endings and byte order mark, hiding the values
/// of secret-looking keys in a `.env`, and the line that tells the agent what changed (names only). Pure.
enum FileEdits {
    /// The 0-based lines of `mine` that are new or changed against `base`: they get the green bar. Empty when the
    /// diff is too big to work out (`LineDiff.maxMiddle`).
    nonisolated static func changedLines(base: String, mine: String) -> Set<Int> {
        guard base != mine else { return [] }
        let old = LineDiff.lines(base), new = LineDiff.lines(mine)
        guard old.count <= LineDiff.maxLines, new.count <= LineDiff.maxLines,
              let ops = LineDiff.script(old: old, new: new) else { return [] }
        return Set(ops.compactMap { $0.kind == .added ? $0.new.map { $0 - 1 } : nil })
    }

    // MARK: Keep both (FE3)

    /// One change against the base: base lines `start..<end` become `lines`.
    struct Change: Equatable {
        var start: Int
        var end: Int
        var lines: [String]
    }

    nonisolated static func changes(base: [String], new: [String]) -> [Change]? {
        guard let ops = LineDiff.script(old: base, new: new) else { return nil }
        var changes: [Change] = []
        var at = 0
        var open: Change?
        for op in ops {
            switch op.kind {
            case .context:
                if let change = open { changes.append(change) }
                open = nil
                at += 1
            case .removed:
                if open == nil { open = Change(start: at, end: at, lines: []) }
                at += 1
                open?.end = at
            case .added:
                if open == nil { open = Change(start: at, end: at, lines: []) }
                open?.lines.append(op.text)
            }
        }
        if let change = open { changes.append(change) }
        return changes
    }

    /// The person's edits and the agent's put together, line by line, when they don't touch the same lines (or
    /// both made the very same change). Nil when they clash, or when the files are too big to compare; then the
    /// person picks one. Line endings follow `mine`.
    nonisolated static func merge(base: String, mine: String, theirs: String) -> String? {
        if mine == base { return theirs }
        if theirs == base || theirs == mine { return mine }
        let b = LineDiff.lines(base), m = LineDiff.lines(mine), t = LineDiff.lines(theirs)
        guard let ours = changes(base: b, new: m), let others = changes(base: b, new: t) else { return nil }
        var all: [Change] = []
        var i = 0, j = 0
        while i < ours.count || j < others.count {
            let a = i < ours.count ? ours[i] : nil
            let c = j < others.count ? others[j] : nil
            if let a, let c {
                if a == c {
                    all.append(a)
                    i += 1
                    j += 1
                    continue
                }
                // Two changes touching the same lines, or both adding at the same place: a clash.
                let overlap = a.start < c.end && c.start < a.end
                let samePoint = a.start == c.start && (a.start == a.end || c.start == c.end)
                if overlap || samePoint { return nil }
                if a.start < c.start {
                    all.append(a)
                    i += 1
                } else {
                    all.append(c)
                    j += 1
                }
            } else if let a {
                all.append(a)
                i += 1
            } else if let c {
                all.append(c)
                j += 1
            }
        }
        var out: [String] = []
        var at = 0
        for change in all {
            out.append(contentsOf: b[at..<change.start])
            out.append(contentsOf: change.lines)
            at = change.end
        }
        out.append(contentsOf: b[at...])
        let ending = mine.contains("\r\n") ? "\r\n" : "\n"
        // "\r\n" is one Character, so hasSuffix("\n") alone misses it.
        let ends = { (text: String) in text.hasSuffix("\n") || text.hasSuffix("\r\n") }
        let finalBreak = ends(mine) || (mine.isEmpty && ends(theirs))
        return out.joined(separator: ending) + (finalBreak && !out.isEmpty ? ending : "")
    }

    // MARK: Bytes on disk

    /// A file's text as the editor gets it, and what saving needs to give back the same kind of file.
    struct Loaded: Equatable {
        var text: String
        /// The file started with a UTF-8 byte order mark: it goes back on save.
        var bom: Bool
        /// Every line break was "\r\n": new lines typed in the editor get it too.
        var crlf: Bool
    }

    private static let bomBytes: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// Nil when the bytes aren't UTF-8 text (or hold a NUL): the pane then stays read-only.
    nonisolated static func load(_ data: Data) -> Loaded? {
        var body = data
        let bom = data.starts(with: bomBytes)
        if bom { body = data.dropFirst(3) }
        guard !body.contains(0), let text = String(data: body, encoding: .utf8) else { return nil }
        let breaks = text.components(separatedBy: "\n").count - 1
        let crlf = breaks > 0 && text.components(separatedBy: "\r\n").count - 1 == breaks
        return Loaded(text: text, bom: bom, crlf: crlf)
    }

    /// The bytes to write: the file's own line breaks and byte order mark kept.
    nonisolated static func bytes(_ text: String, like loaded: Loaded) -> Data {
        var text = text
        if loaded.crlf {
            text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        }
        return (loaded.bom ? Data(bomBytes) : Data()) + Data(text.utf8)
    }

    // MARK: Secrets in a .env (FE4)

    /// A `.env`, `.env.local`, `prod.env` and the like.
    nonisolated static func isEnvFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env")
    }

    private static let secretWords = ["KEY", "SECRET", "TOKEN", "PASSWORD", "PASSWD", "PASS", "PRIVATE", "CREDENTIAL",
                                      "AUTH", "SIGNATURE", "SALT", "DSN"]

    /// The key of a `.env` line ("STRIPE_SECRET_KEY" from `export STRIPE_SECRET_KEY=sk_…`), or nil for a comment or
    /// a line that sets nothing.
    nonisolated static func envKey(_ line: String) -> String? {
        var s = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
        guard !s.hasPrefix("#") else { return nil }
        if s.hasPrefix("export ") { s = s.dropFirst(7).drop(while: { $0 == " " }) }
        guard let eq = s.firstIndex(of: "=") else { return nil }
        let key = s[..<eq].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" })
        else { return nil }
        return key
    }

    nonisolated static func isSecretKey(_ key: String) -> Bool {
        let upper = key.uppercased()
        return secretWords.contains { upper.contains($0) }
    }

    /// The line with its value shown as dots when its key looks secret and it has a value; else nil. The value's
    /// first few characters stay ("sk_test_••••••••") only when they are a known, public prefix.
    nonisolated static func masked(_ line: String) -> String? {
        guard let key = envKey(line), isSecretKey(key), let eq = line.firstIndex(of: "=") else { return nil }
        let value = line[line.index(after: eq)...]
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let prefixes = ["sk_test_", "sk_live_", "pk_test_", "pk_live_", "rk_test_", "rk_live_", "whsec_", "ghp_",
                        "github_pat_", "xoxb-", "xoxp-", "sk-ant-", "sk-"]
        let unquoted = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        let kept = prefixes.first { unquoted.hasPrefix($0) && unquoted.count > $0.count + 4 } ?? ""
        return String(line[...eq]) + kept + String(repeating: "•", count: 10)
    }

    // MARK: Telling the agent (FE4)

    /// What to tell the agent after a save: in a `.env`, the keys the person set or changed, never their values;
    /// elsewhere, the file and the lines. Nil when nothing changed.
    nonisolated static func note(path: String, shown: String, base: String, saved: String) -> String? {
        guard base != saved else { return nil }
        let changed = changedLines(base: base, mine: saved).sorted()
        let lines = LineDiff.lines(saved)
        if isEnvFile(path) {
            let keys = changed.compactMap { $0 < lines.count ? envKey(lines[$0]) : nil }
                .reduce(into: [String]()) { list, key in if !list.contains(key) { list.append(key) } }
            if !keys.isEmpty {
                return "I filled \(list(keys)) in \(shown)."
            }
        }
        guard !changed.isEmpty else { return "I edited \(shown)." }
        return "I edited \(shown), \(ranges(changed))."
    }

    /// "A", "A and B", "A, B and C".
    private nonisolated static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    /// "line 4", "lines 3 to 5", "lines 3 to 5 and 9" from 0-based lines.
    private nonisolated static func ranges(_ changed: [Int]) -> String {
        var runs: [(Int, Int)] = []
        for line in changed {
            if let last = runs.last, last.1 + 1 == line { runs[runs.count - 1].1 = line } else { runs.append((line, line)) }
        }
        let words = runs.prefix(4).map { $0.0 == $0.1 ? "\($0.0 + 1)" : "\($0.0 + 1) to \($0.1 + 1)" }
        let more = runs.count > 4 ? " and more" : ""
        let one = runs.count == 1 && runs[0].0 == runs[0].1
        return (one ? "line " : "lines ") + list(Array(words)) + more
    }
}
