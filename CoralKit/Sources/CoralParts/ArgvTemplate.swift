import Foundation

/// One element of a command a Part may run (docs/36 §7.3): a fixed word, or a `{name:type}` slot that fills the whole
/// element. A slot never shares an element with fixed text (`--limit={n}` is refused), so a value can only ever be
/// one argument and never part of an option's name.
public enum ArgvElement: Hashable, Sendable {
    case fixed(String)
    case slot(ArgvSlot)
}

/// A place in a command that may change, with the only values it takes.
public struct ArgvSlot: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case int(ClosedRange<Int>)
        case oneOf([String])
        /// A git branch name.
        case branch
        /// A path that, with links followed, is still inside the project. The broker resolves it; here only its form.
        case pathInProject
        /// Words a person typed or the Part wrote, of a length in the range. Always one argument.
        case text(ClosedRange<Int>)
    }

    public var name: String
    public var kind: Kind
    /// A text slot that sits after a real `--` (or is a run's stdin), where the program reads no options: only there
    /// may its value start with "-".
    public var afterDashes = false

    public init(name: String, kind: Kind, afterDashes: Bool = false) {
        self.name = name
        self.kind = kind
        self.afterDashes = afterDashes
    }

    /// Why `value` can't fill the slot, or nil when it can. A value that starts with "-" never can: the program would
    /// read it as an option (`--output=…`, git's `--upload-pack=…`). The one exception is a text slot after a real
    /// `--`. Lengths count Unicode scalars, so a length is also a bound on bytes (four per scalar at most).
    public func refusal(of value: String) -> String? {
        if value.unicodeScalars.contains(where: { $0.value == 0 }) { return "\(name) holds a NUL byte" }
        if value.hasPrefix("-"), !afterDashes { return "\(name) may not start with -" }
        switch kind {
        case .text(let length):
            guard length.contains(value.unicodeScalars.count) else {
                return "\(name) must be \(length.lowerBound) to \(length.upperBound) characters"
            }
        case .int(let range):
            // No leading zero: some programs would read 010 as eight.
            guard value.count <= 16, value.allSatisfy(\.isASCIIDigit), value == "0" || !value.hasPrefix("0"),
                  let n = Int(value), range.contains(n) else {
                return "\(name) must be a number from \(range.lowerBound) to \(range.upperBound)"
            }
        case .oneOf(let choices):
            guard choices.contains(value) else { return "\(name) must be one of \(choices.joined(separator: ", "))" }
        case .branch:
            guard ArgvSlot.isBranchName(value) else { return "\(name) is not a branch name" }
        case .pathInProject:
            // One plain path: no git pathspec magic (":/", ":(glob)") and no pattern a program would expand itself.
            guard !value.isEmpty, value.unicodeScalars.count <= 1024, !value.hasPrefix(":"),
                  !value.contains(where: { "*?[".contains($0) }), !value.contains(where: { ArgvSlot.shellWords.contains($0) && $0 != "$" }),
                  !ArgvTemplate.hasHiddenCharacters(value) else {
                return "\(name) is not a plain path"
            }
        }
        return nil
    }

    /// Characters a shell reads as code: `;`, `$`, a backtick, `|`, `<`, `>`. With no shell they are only
    /// characters (P2.4), but no real branch needs them, and a value that holds one is refused rather than trusted to
    /// stay out of a shell further on (a script the program runs, a hook). A path keeps `$` (Remix and TanStack
    /// routes are named `$postId.tsx`) and the rest are refused there too. Text slots keep them all: words.
    static let shellWords: Set<Character> = [";", "$", "`", "|", "<", ">"]

    /// The rules of `git check-ref-format --branch`, without running git, plus no character a shell reads as code
    /// (`shellWords`, and `&`, quotes, brackets, `!`).
    static func isBranchName(_ name: String) -> Bool {
        guard !name.contains(where: { shellWords.contains($0) || "&'\"(){}!".contains($0) }) else { return false }
        return isRefFormat(name)
    }

    /// The rules of `git check-ref-format --branch`, without running git.
    static func isRefFormat(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 250, name != "@", name != "HEAD" else { return false }
        // "+main" is a valid ref name and, to `git push`, an order to force.
        guard !name.hasPrefix("-"), !name.hasPrefix("+"), !name.hasPrefix("/"), !name.hasSuffix("/"), !name.hasSuffix("."),
              !name.hasSuffix(".lock") else {
            return false
        }
        for bad in ["..", "//", "@{", "/.", ".lock/"] where name.contains(bad) { return false }
        if name.hasPrefix(".") { return false }
        return name.unicodeScalars.allSatisfy { c in
            c.value > 0x20 && c.value != 0x7F && !" ~^:?*[\\".unicodeScalars.contains(c)
        }
    }
}

/// A command as a fixed argv with typed slots. The broker fills it and spawns it with no shell (P2.4); this type only
/// says what the template is and whether it is well formed.
public struct ArgvTemplate: Hashable, Sendable, Codable {
    public var elements: [ArgvElement]

    public struct Malformed: Error, Equatable, CustomStringConvertible {
        public var description: String
    }

    /// Per program, the fixed options whose value is words for people (a commit message, a comment), so a text slot
    /// right after one is not something the program opens or runs. A list per program, because the same letter means
    /// other things elsewhere: `-F` is "read this file" to git, gh, curl and ssh, `-m` is "run this module" to python.
    /// Any other program takes text only after `--`.
    static let valueOptions: [String: Set<String>] = [
        "git": ["-m", "--message"],
        "gh": ["--body", "--title", "--notes"],
    ]

    /// The only programs that take a text slot or `stdin` (P2.4 security review: a list of the programs that run what
    /// they are given always has holes: tmux, watch, sqlite3, a versioned python3.12…). Each was read for what it does
    /// with words after `--` and after its value options: git and gh treat them as data. Any other program with a
    /// text slot is refused when the manifest is read.
    static let takesText: Set<String> = ["git", "gh"]

    /// git's subcommands that never read an argument as a path, so a branch there can't be taken for one. Anywhere
    /// else in git a branch slot needs a real `--` after it (`git checkout src` restores the folder `src`; `git
    /// switch` is the way to change branches).
    static let gitNoPathspec: Set<String> = ["switch", "branch", "push", "fetch", "pull", "merge", "rebase", "cherry-pick",
                                             "revert", "tag", "worktree", "rev-parse", "merge-base"]

    public init(_ argv: [String]) throws {
        guard let program = argv.first, !program.isEmpty else { throw Malformed(description: "a command needs a program") }
        guard argv.count <= 64 else { throw Malformed(description: "a command takes at most 64 arguments") }
        // The program is a name looked up when the user grants (§7.3), never a path the Part picks and never a slot.
        guard !program.hasPrefix("-"), !program.hasPrefix("."), program.count <= 64,
              program.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }) else {
            throw Malformed(description: "the program must be a plain name, not \"\(program)\"")
        }
        var elements: [ArgvElement] = []
        var names: Set<String> = []
        var afterDashes = false
        for (index, word) in argv.enumerated() {
            // Nothing the card could show differently from what is run: no control, bidi or zero-width characters.
            guard !ArgvTemplate.hasHiddenCharacters(word), word.utf8.count <= 4096 else {
                throw Malformed(description: "argument \(index) is not plain text")
            }
            // A slot is a whole argument shaped {name:type …} with one of the five types. Other braces are plain text
            // (a jq filter, a format string). A slot inside a longer word is refused, never read as text.
            guard let found = word.firstRange(of: ArgvTemplate.slotShape) else {
                elements.append(.fixed(word))
                // A real "--": not the value of the option before it (`git grep -e -- …` searches for "--").
                if word == "--", !argv[index - 1].hasPrefix("-") { afterDashes = true }
                continue
            }
            guard index > 0, found == word.startIndex..<word.endIndex else {
                throw Malformed(description: "\"\(word)\": a slot fills a whole argument, as {name:type}")
            }
            var slot = try ArgvTemplate.slot(String(word.dropFirst().dropLast()))
            guard names.insert(slot.name).inserted else { throw Malformed(description: "the slot \(slot.name) is there twice") }
            if program == "git" {
                // A path for git comes after a real `--`, where nothing reads it as a revision or an option.
                if slot.kind == .pathInProject, !afterDashes {
                    throw Malformed(description: "the path slot \(slot.name) must come after -- for git")
                }
                // A branch where git could read it as a path must have a real `--` after it.
                if slot.kind == .branch, !afterDashes, !(argv.count > 1 && ArgvTemplate.gitNoPathspec.contains(argv[1])) {
                    let rest = argv[(index + 1)...]
                    let dashes = rest.indices.contains { argv[$0] == "--" && !argv[$0 - 1].hasPrefix("-") }
                    guard dashes else {
                        throw Malformed(description: "the branch slot \(slot.name) needs -- after it here, or git could read it as a path (use git switch to change branches)")
                    }
                }
            }
            if case .text = slot.kind {
                guard ArgvTemplate.takesText.contains(program) else {
                    throw Malformed(description: "\(program) takes no text slot: only \(ArgvTemplate.takesText.sorted().joined(separator: " and ")) do")
                }
                // After a value option the option itself must be real too: not the value of one before it
                // (`git log --format -m {x}`), so the word before it may not be an option.
                let afterValueOption = index >= 2 && ArgvTemplate.valueOptions[program]?.contains(argv[index - 1]) == true
                    && !argv[index - 2].hasPrefix("-")
                guard afterDashes || afterValueOption else {
                    throw Malformed(description: "the text slot \(slot.name) must come after --, or right after an option of \(program) that takes words (git -m, gh --body)")
                }
                slot.afterDashes = afterDashes
            }
            elements.append(.slot(slot))
        }
        self.elements = elements
    }

    nonisolated(unsafe) static let slotShape = /\{[A-Za-z][A-Za-z0-9_]*:(int|text|enum|branch|path-in-project)( [^{}]*)?\}/

    static func slot(_ body: String) throws -> ArgvSlot {
        let halves = body.split(separator: ":", maxSplits: 1).map(String.init)
        guard halves.count == 2, isName(halves[0]) else { throw Malformed(description: "{\(body)}: a slot is {name:type}") }
        let name = halves[0]
        let words = halves[1].split(separator: " ", maxSplits: 1).map(String.init)
        let kind: ArgvSlot.Kind
        switch (words.first, words.count) {
        case ("int", 2):
            // From zero up: a negative number starts with "-", which no slot value may. Up to the largest whole number
            // a view's JavaScript holds exactly (GitHub Actions run and job ids are about 1e11).
            guard let range = range(words[1], within: 0...ArgvTemplate.intMax) else {
                throw Malformed(description: "{\(body)}: int needs a range from 0 up, as int 1..100")
            }
            kind = .int(range)
        case ("text", 2):
            guard let range = range(words[1], within: 0...100_000) else {
                throw Malformed(description: "{\(body)}: text needs a length range, as text 1..2000")
            }
            kind = .text(range)
        case ("enum", 2):
            let choices = words[1].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard choices.count >= 2, choices.count <= 64, Set(choices).count == choices.count,
                  choices.allSatisfy({ isChoice($0) && !$0.hasPrefix("-") }) else {
                throw Malformed(description: "{\(body)}: enum needs two or more choices, as enum open|closed")
            }
            kind = .oneOf(choices)
        case ("branch", 1): kind = .branch
        case ("path-in-project", 1): kind = .pathInProject
        default: throw Malformed(description: "{\(body)}: the types are int, enum, branch, path-in-project and text")
        }
        return ArgvSlot(name: name, kind: kind)
    }

    /// 2^53 - 1: the largest whole number a JavaScript number holds exactly.
    public static let intMax = 9_007_199_254_740_991

    static func range(_ text: String, within limits: ClosedRange<Int>) -> ClosedRange<Int>? {
        guard let dots = text.range(of: ".."), let low = Int(text[..<dots.lowerBound]), let high = Int(text[dots.upperBound...]),
              low <= high, limits.contains(low), limits.contains(high) else { return nil }
        return low...high
    }

    /// Control characters and Unicode's format characters (bidi overrides, zero-width marks).
    static func hasHiddenCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0.properties.generalCategory == .format }
    }

    static func isName(_ text: String) -> Bool {
        guard let first = text.first, first.isASCII, first.isLetter, text.count <= 32 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// The words up to the first slot (`gh pr list --json …`): how a mod names the command.
    public var fixedStart: [String] {
        elements.prefix { if case .fixed = $0 { true } else { false } }.compactMap { if case .fixed(let word) = $0 { word } else { nil } }
    }

    public var program: String {
        if case .fixed(let name) = elements[0] { return name }
        return ""
    }

    public var slots: [ArgvSlot] {
        elements.compactMap { if case .slot(let slot) = $0 { slot } else { nil } }
    }

    /// The argv with every slot filled, or the first reason a value is refused. Path slots still need the broker's
    /// own check against the project folder. `others` names values that belong elsewhere (a run's stdin).
    public func filled(with values: [String: String], besides others: Set<String> = []) -> Result<[String], Malformed> {
        var argv: [String] = []
        for element in elements {
            switch element {
            case .fixed(let word): argv.append(word)
            case .slot(let slot):
                guard let value = values[slot.name] else { return .failure(Malformed(description: "\(slot.name) is missing")) }
                if let refusal = slot.refusal(of: value) { return .failure(Malformed(description: refusal)) }
                argv.append(value)
            }
        }
        let known = Set(slots.map(\.name))
        if let extra = values.keys.sorted().first(where: { !known.contains($0) && !others.contains($0) }) {
            return .failure(Malformed(description: "\(extra) is not a slot of this command"))
        }
        return .success(argv)
    }

    /// The words as the manifest has them.
    public var words: [String] {
        elements.map { element in
            switch element {
            case .fixed(let word): word
            case .slot(let slot): "{\(slot.name):\(ArgvTemplate.typeText(slot.kind))}"
            }
        }
    }

    public static func typeText(_ kind: ArgvSlot.Kind) -> String {
        switch kind {
        case .int(let r): "int \(r.lowerBound)..\(r.upperBound)"
        case .text(let r): "text \(r.lowerBound)..\(r.upperBound)"
        case .oneOf(let choices): "enum " + choices.joined(separator: "|")
        case .branch: "branch"
        case .pathInProject: "path-in-project"
        }
    }

    public init(from decoder: Decoder) throws {
        let argv = try decoder.singleValueContainer().decode([String].self)
        do {
            try self.init(argv)
        } catch let error as Malformed {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: error.description))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(words)
    }
}
