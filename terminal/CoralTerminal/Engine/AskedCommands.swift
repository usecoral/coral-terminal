import Foundation

/// A shell command an agent asked the person to run (Figma AC1 to AC4): a line of its reply that is "! command", the
/// shell mode Claude Code and Codex both have. Run types it back with its "! " into the agent, which runs it and
/// reads the output.
struct AskedCommand: Equatable, Sendable {
    /// The command without its "! ", cleaned as a mod's text is (`AgentSendText.clean`: controls and characters that
    /// draw nothing taken out, stacks of marks cut short), so the card shows exactly what Run, Paste and Copy use.
    let text: String
    /// What it destroys, in plain words (AC2), or nil.
    let danger: String?
    /// The agent's text had characters that draw nothing (or reorder what shows), now taken out.
    let hadHidden: Bool
    /// When the reply that asked for it was written: a Run before that was for an earlier ask (AC4).
    let askedAt: Date?

    init(_ raw: String, askedAt: Date? = nil) {
        let cleaned = AgentSendText.clean(raw)
        // One line: a stray line break or a tab is a space, as the shell reads it.
        let clean = cleaned.text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        text = clean
        hadHidden = cleaned.removed > 0
        danger = AskedCommands.danger(clean)
        self.askedAt = askedAt
    }

    /// What goes into the agent: its shell mode's mark, then the command.
    var typed: String { "! " + text }
}

/// Finding "! command" lines: on the screen, row by row, and in the agent's own replies, which say what counts (a
/// file the agent printed may hold such a line too, and that one is never offered). Pure.
enum AskedCommands {
    /// The longest command offered: past this it is no command a person was asked to type.
    static let maxLength = 1000

    /// The command on a row of the screen and the columns from its "!" to its end: "! command" after the reply's
    /// indent or its first line's bullet ("●", "⏺", "•"). A "!" at the row's very start is the agent's own echo of a
    /// command already run, or its prompt in shell mode, and never counts. One character per cell, as for links.
    nonisolated static func find(in row: String) -> (text: String, columns: Range<Int>)? {
        let chars = Array(row)
        var at = 0
        while at < chars.count, chars[at] == " " { at += 1 }
        if at == 0 {
            guard chars.count > 1, "●⏺•".contains(chars[0]), chars[1] == " " else { return nil }
            at = 1
            while at < chars.count, chars[at] == " " { at += 1 }
        }
        guard at + 2 < chars.count, chars[at] == "!", chars[at + 1] == " " else { return nil }
        var end = chars.count
        while end > at, chars[end - 1].isWhitespace { end -= 1 }
        let text = String(chars[(at + 1)..<end]).trimmingCharacters(in: .whitespaces)
        guard offerable(text) else { return nil }
        return (text, at..<end)
    }

    /// Every command in a reply's text (its Markdown, as the agent wrote it), in order: a line that is "! command" or
    /// "!command", after any indent, list mark, quote mark or code backticks around the whole line.
    nonisolated static func commands(inReply text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var s = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
            for mark in ["> ", "- ", "* ", "+ "] where s.hasPrefix(mark) {
                s = s.dropFirst(mark.count)
                break
            }
            if let dot = s.firstIndex(of: "."), s[..<dot].allSatisfy(\.isNumber), !s[..<dot].isEmpty,
               s[s.index(after: dot)...].hasPrefix(" ") {
                s = s[s.index(dot, offsetBy: 2)...]
            }
            s = s.drop(while: { $0 == " " })
            if s.hasPrefix("`"), s.hasSuffix("`"), s.count > 2 {
                s = s.dropFirst().dropLast()
            }
            guard s.hasPrefix("!") else { return nil }
            let command = s.dropFirst().trimmingCharacters(in: .whitespaces)
            return offerable(command) ? command : nil
        }
    }

    /// Short enough to read whole, with something to run, and no long run of blanks that could push its end out of
    /// sight on the card.
    private nonisolated static func offerable(_ command: String) -> Bool {
        guard !command.isEmpty, command.count <= maxLength, command.contains(where: { $0.isLetter }) else { return false }
        var blanks = 0
        for c in command {
            blanks = c.isWhitespace ? blanks + 1 : 0
            if blanks >= 8 { return false }
        }
        return true
    }

    /// The reply's command that a row of the screen shows: the newest one equal to it. A row that is the start of a
    /// longer one counts only when the agent wrapped it there: the command goes on, after a space, with what the next
    /// row (`next`) shows. So a short line never stands for a longer command the person hasn't seen. Spaces count as
    /// one.
    nonisolated static func match(_ shown: String, next: String? = nil, among commands: [String]) -> String? {
        let want = squeezed(shown)
        guard !want.isEmpty else { return nil }
        if let same = commands.last(where: { squeezed($0) == want }) { return same }
        let following = next.map(squeezed) ?? ""
        guard !following.isEmpty else { return nil }
        return commands.last { command in
            let full = squeezed(command)
            guard full.hasPrefix(want + " ") else { return false }
            let rest = String(full.dropFirst(want.count + 1))
            return rest.hasPrefix(following) || following.hasPrefix(rest)
        }
    }

    private nonisolated static func squeezed(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: What a command destroys (AC2)

    /// What the command throws away, in plain words, or nil: the first of its parts (split at `&&`, `||`, `;` and
    /// `|`) that deletes files, edits, branches, history on the remote or a database's data, a script piped in from
    /// the internet, and the same inside `$(…)`, backticks, `sh -c` and `eval`. A list, so a command it doesn't name
    /// gets no warning; the card always shows the whole command and only a click runs it.
    nonisolated static func danger(_ command: String, depth: Int = 0) -> String? {
        guard depth < 4 else { return nil }
        let lower = command.lowercased()
        if lower.range(of: #"\bdrop\s+(table|database|schema)\b"#, options: .regularExpression) != nil
            || lower.range(of: #"\btruncate\s+(table\s+)?\w"#, options: .regularExpression) != nil {
            return "Deletes data in a database."
        }
        if lower.range(of: #"\b(curl|wget)\b[^;&]*\|\s*(sudo\s+)?(ba|z|da|k)?sh\b"#, options: .regularExpression) != nil {
            return "Runs a script from the internet."
        }
        for nested in nestedCommands(command) {
            if let words = danger(nested, depth: depth + 1) { return words }
        }
        for part in parts(command) {
            if let words = danger(words: part, depth: depth) { return words }
        }
        return nil
    }

    /// What `$(…)` and backticks hold (one level; a nested one is found when that text is checked in turn).
    private nonisolated static func nestedCommands(_ command: String) -> [String] {
        var found: [String] = []
        for pattern in [#"\$\(([^()]*)\)"#, #"`([^`]*)`"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(command.startIndex..., in: command)
            for match in regex.matches(in: command, range: range) {
                if let r = Range(match.range(at: 1), in: command) { found.append(String(command[r])) }
            }
        }
        return found
    }

    /// Words that only start the program after them, with the options of theirs that take a value.
    private nonisolated static let launchers: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-C", "-D", "-h", "-p", "-r", "-t", "-U"], "doas": ["-u", "-C"],
        "env": ["-u", "-C", "-S"], "xargs": ["-I", "-n", "-L", "-P", "-s", "-d", "-E", "-a"],
        "timeout": ["-s", "-k"], "nice": ["-n"], "nohup": [], "time": [], "command": [], "exec": [], "builtin": [],
        "caffeinate": [], "(": [], "{": [], "then": [], "do": [], "else": [], "!": [],
    ]

    private nonisolated static func danger(words: [String], depth: Int) -> String? {
        var words = words
        // A variable set for the program, and what only launches it (sudo, env, xargs and the like).
        while let first = words.first {
            if first.contains("="), !first.hasPrefix("-") {
                words.removeFirst()
            } else if let valued = launchers[first] {
                words.removeFirst()
                if first == "timeout", let next = words.first, next.first?.isNumber == true { words.removeFirst() }
                while let flag = words.first, flag.hasPrefix("-") {
                    words.removeFirst()
                    if valued.contains(flag), !words.isEmpty { words.removeFirst() }
                }
            } else {
                break
            }
        }
        guard var program = words.first else { return nil }
        // `\rm` skips an alias; it is still rm.
        if program.hasPrefix("\\") { program.removeFirst() }
        program = (program.trimmingCharacters(in: CharacterSet(charactersIn: "({")) as NSString).lastPathComponent
        let args = Array(words.dropFirst())
        switch program {
        case "rm", "shred", "srm":
            return "Deletes files for good."
        case "find":
            if args.contains("-delete") { return "Deletes files for good." }
            if let exec = args.firstIndex(where: { $0 == "-exec" || $0 == "-execdir" || $0 == "-ok" }) {
                return danger(words: Array(args[(exec + 1)...]).filter { $0 != "{}" && $0 != ";" && $0 != "+" },
                              depth: depth)
            }
            return nil
        case "sh", "bash", "zsh", "dash", "ksh", "fish":
            guard let c = args.firstIndex(where: { $0 == "-c" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c")) }),
                  c + 1 < args.count else { return nil }
            return danger(args[c + 1], depth: depth + 1)
        case "eval":
            return danger(args.joined(separator: " "), depth: depth + 1)
        case "git":
            return git(args)
        default:
            return nil
        }
    }

    private nonisolated static func git(_ all: [String]) -> String? {
        // Options before the subcommand; these take the next word as their value.
        var i = 0
        while i < all.count, all[i].hasPrefix("-") {
            i += ["-C", "-c", "--git-dir", "--work-tree", "--namespace"].contains(all[i]) ? 2 : 1
        }
        guard i < all.count else { return nil }
        let sub = all[i]
        let args = Array(all[(i + 1)...])
        let flags = args.filter { $0.hasPrefix("-") && $0 != "--" }
        func short(_ letter: Character) -> Bool {
            flags.contains { !$0.hasPrefix("--") && $0.dropFirst().contains(letter) }
        }
        switch sub {
        case "checkout", "restore":
            if sub == "restore", short("S") || flags.contains("--staged"), !(short("W") || flags.contains("--worktree")) {
                return nil
            }
            let paths: [String]
            if let dash = args.firstIndex(of: "--") {
                paths = Array(args[(dash + 1)...])
            } else if sub == "restore" {
                paths = args.filter { !$0.hasPrefix("-") }
            } else {
                // `git checkout <branch>` only moves; a "." , files after a branch or a forced switch throw edits away.
                // A new branch (`-b name start`) names no files.
                if short("b") || short("B") || flags.contains("--orphan") { return nil }
                let named = args.filter { !$0.hasPrefix("-") }
                // One name with a file's extension (`src/app.ts`) is a file, not a branch.
                let file = named.count == 1 && named[0].range(of: #"\.[A-Za-z]{1,6}$"#, options: .regularExpression) != nil
                paths = named.contains(".") ? ["."] : file ? named : Array(named.dropFirst())
                if paths.isEmpty, short("f") || flags.contains("--force") { return "Throws away your uncommitted edits." }
            }
            guard !paths.isEmpty else { return nil }
            if paths.contains(where: { $0 == "." || $0 == ":/" || $0.contains("*") }) {
                return "Throws away your uncommitted edits."
            }
            return paths.count == 1 ? "Throws away your edits to 1 file." : "Throws away your edits to \(paths.count) files."
        case "switch" where short("f") || flags.contains("--force") || flags.contains("--discard-changes"):
            return "Throws away your uncommitted edits."
        case "reset" where flags.contains("--hard"):
            return "Throws away every uncommitted edit."
        case "clean" where (short("f") || flags.contains("--force")) && !(short("n") || flags.contains("--dry-run")):
            return "Deletes untracked files for good."
        case "push":
            if flags.contains(where: { ["--delete", "-d"].contains($0) }) || args.contains(where: { $0.hasPrefix(":") }) {
                return "Deletes a branch on the remote."
            }
            if short("f") || flags.contains(where: { $0.hasPrefix("--force") || $0 == "--mirror" })
                || args.contains(where: { $0.hasPrefix("+") }) {
                return "Overwrites history on the remote."
            }
            return nil
        case "branch" where short("D") || (flags.contains("--delete") && (short("f") || flags.contains("--force"))):
            return "Deletes a branch, merged or not."
        case "stash" where args.first == "drop" || args.first == "clear":
            return "Deletes stashed edits."
        default:
            return nil
        }
    }

    /// The command's simple parts, each as its words: split at `&&`, `||`, `;`, `|` and new lines outside quotes,
    /// quotes taken off. Enough to read program names and flags; nothing here runs or expands anything.
    nonisolated static func parts(_ command: String) -> [[String]] {
        var parts: [[String]] = []
        var words: [String] = []
        var word = ""
        var quote: Character?
        var inWord = false
        func endWord() {
            if inWord { words.append(word) }
            word = ""
            inWord = false
        }
        func endPart() {
            endWord()
            if !words.isEmpty { parts.append(words) }
            words = []
        }
        var chars = Array(command)[...]
        while let c = chars.popFirst() {
            if let q = quote {
                if c == q { quote = nil } else { word.append(c) }
                continue
            }
            switch c {
            case "'", "\"":
                quote = c
                inWord = true
            case " ", "\t":
                endWord()
            case ";", "|", "&", "\n":
                endPart()
                if (c == "|" || c == "&"), chars.first == c { chars.removeFirst() }
            default:
                word.append(c)
                inWord = true
            }
        }
        endPart()
        return parts
    }
}
