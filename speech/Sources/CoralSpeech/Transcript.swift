import Foundation

/// The text heard so far, built from pieces. An engine fills one piece per stretch of audio: the old recognizer one
/// per request (it starts a new one before its limit), `SpeechAnalyzer` one per finalized result, plus the live tail
/// that may still change. Pure.
public struct Transcript: Equatable, Sendable {
    /// Settled pieces, in order. A piece may still be rewritten by its own source until that source is final.
    public private(set) var pieces: [String] = []
    /// What is being heard right now; replaced by every update, cleared when it settles.
    public private(set) var live = ""

    public init() {}

    /// The whole text: pieces and the live tail, joined by single spaces, trimmed.
    public var text: String {
        (pieces + [live])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Sets piece `index`, growing the list with empty pieces when needed.
    public mutating func set(_ text: String, at index: Int) {
        guard index >= 0 else { return }
        while pieces.count <= index { pieces.append("") }
        pieces[index] = text
    }

    /// The live tail (a volatile result).
    public mutating func setLive(_ text: String) { live = text }

    /// A final result: appended as a new piece, and the live tail it replaces is cleared.
    public mutating func settle(_ text: String) {
        pieces.append(text)
        live = ""
    }
}

/// Which locale to listen in.
public enum SpeechLocale {
    /// The person's locale when the engine supports it; else a supported one with the same language ("en-US" first
    /// for English, then by identifier); else en-US. e.g. en_IL → en-US, he_IL → he-IL when supported.
    public static func pick(current: Locale, supported: [String]) -> Locale {
        func norm(_ id: String) -> String { id.replacingOccurrences(of: "_", with: "-").lowercased() }
        let currentID = norm(current.identifier)
        if let exact = supported.first(where: { norm($0) == currentID }) { return Locale(identifier: exact) }
        let language = current.language.languageCode?.identifier.lowercased()
            ?? String(currentID.split(separator: "-").first ?? "")
        let same = supported.filter { norm($0).split(separator: "-").first.map(String.init) == language }
        if language == "en", let us = same.first(where: { norm($0) == "en-us" }) { return Locale(identifier: us) }
        let regional = same.filter { norm($0).contains("-") }.sorted { norm($0) < norm($1) }
        if let pick = regional.first ?? same.sorted().first { return Locale(identifier: pick) }
        return Locale(identifier: "en-US")
    }

    /// The language's name for messages, e.g. "English".
    public static func name(of locale: Locale) -> String {
        let code = locale.language.languageCode?.identifier ?? "en"
        return Locale.current.localizedString(forLanguageCode: code) ?? "this language"
    }
}

/// Words the recognizer should expect: file names, agent names, CLI words. Both Apple engines take them as
/// contextual strings. Pure.
public enum Vocabulary {
    /// Apple's guidance for `contextualStrings` is "about 100 phrases"; more only slows recognition down.
    public static let limit = 100
    public static let maxLength = 60

    /// The coding agents Coral works with, as people say them.
    public static let agents = ["Claude Code", "Codex", "Copilot", "OpenCode", "Antigravity", "pi", "Coral"]
    /// Words developers say to agents that dictation gets wrong ("PNPM" for pnpm).
    public static let developer = ["pnpm", "npm", "bun", "bunx", "git", "worktree", "README", "CLAUDE.md", "AGENTS.md",
                                   "SwiftUI", "TypeScript", "JSON", "YAML", "localhost", "env", ".env", "CLI", "MCP"]
    /// Most project and file names one vocabulary takes: the rest of the budget is for the fixed words.
    public static let maxNames = 60

    /// For talking to coding agents: the agents' names and developer words, then up to `maxNames` of `names`
    /// (project names, file paths; most relevant first). Folders ("docs/") are skipped. Both apps use this.
    public static func coding(_ names: [String]) -> [String] {
        clean(agents + developer + names.filter { !$0.hasSuffix("/") }.prefix(maxNames))
    }

    /// `terms` in order, trimmed, without blanks, overlong strings or repeats (ignoring case), at most `limit`.
    /// A file name also adds its name without the extension ("SurfaceView.swift" adds "SurfaceView"), which is
    /// what people say.
    public static func clean(_ terms: [String], limit: Int = Vocabulary.limit) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        func add(_ term: String) {
            let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t.count <= maxLength, out.count < limit, seen.insert(t.lowercased()).inserted else { return }
            out.append(t)
        }
        for term in terms {
            let name = (term as NSString).lastPathComponent
            add(name)
            let stem = (name as NSString).deletingPathExtension
            if stem != name, !stem.isEmpty, !stem.hasPrefix(".") { add(stem) }
        }
        return out
    }
}

/// Fixes what the recognizer heard against the words it was told to expect. Apple's newer engine
/// (`SpeechTranscriber`) doesn't use contextual strings (seen 2026-12-21: "PNPM", "walk tree"), so the words are
/// also applied after recognition: a term with its own spelling ("pnpm", "SurfaceView.swift", "JSON") replaces a
/// match that differs only in case, and a few known mishearings become the term ("walk tree" → "worktree"). Plain
/// words ("git", a project called "web") are left alone, so a capital at the start of a sentence stays. Pure.
public struct Polish {
    /// Known mishearings of terms in `Vocabulary.coding`, applied only when that term is in the vocabulary.
    public static let misheard: [String: [String]] = [
        "worktree": ["walk tree", "work tree", "walktree", "work-tree"],
        "pnpm": ["p n p m", "p.n.p.m."],
        "Claude Code": ["cloud code", "clawed code"],
        "CLAUDE.md": ["claude dot md", "cloud dot md", "claude md", "cloud.md", "cloud md"],
        "AGENTS.md": ["agents dot md", "agents md"],
        "bunx": ["bun x"],
        "SwiftUI": ["swift ui", "swift you i"],
        "TypeScript": ["type script"],
        "localhost": ["local host"],
        "Copilot": ["co-pilot", "co pilot"],
        ".env": ["dot env"],
    ]
    /// Mishearings of package tools that are ordinary words or times ("p.m."), so they're fixed only when a
    /// command word follows: "p.m. test" is pnpm, "3 p.m." stays.
    public static let misheardBeforeCommand: [String: [String]] = [
        "pnpm": ["p.m.", "p.m", "pm", "p m", "pmpm", "pm pm", "pnp m", "p and pm"],
        "npm": ["n p m", "n.p.m.", "and pm"],
        "bunx": ["bun ex", "bonnets"],
    ]
    /// Mishearings that are also names or words, fixed only before one of their words: "Jason config" is JSON,
    /// Jason the person stays.
    public static let misheardBeforeWords: [String: (heard: [String], before: [String])] = [
        "JSON": (["jason", "jay son"], ["config", "configs", "file", "files", "schema", "output", "object", "objects",
                                        "response", "payload", "format", "data", "body", "blob", "string", "parse"]),
    ]
    /// What follows a package tool when it's one: its subcommands.
    public static let commandWords = ["install", "i", "add", "remove", "rm", "run", "test", "dev", "build", "start",
                                      "exec", "dlx", "lint", "update", "up", "ci", "why", "outdated", "publish", "init"]

    /// Terms written all in lowercase that still have one right spelling (a capital is wrong even first in a line).
    public static let lowercaseTerms: Set<String> = ["pnpm", "npm", "bunx", "worktree", "localhost", ".env"]

    /// One pattern with a group per fix, longest first: each stretch of text is matched once, so a fix is never
    /// fixed again ("Claude Code" doesn't turn into "CLAUDE Code" through the stem of CLAUDE.md).
    private let regex: NSRegularExpression?
    private let replacements: [String]

    public init(terms: [String]) {
        var pairs: [(phrase: String, term: String)] = []
        let known = Set(terms)
        for (term, heard) in Self.misheard where known.contains(term) {
            pairs += heard.map { ($0, term) }
        }
        for term in terms where Self.hasOwnSpelling(term) {
            pairs += Self.spoken(term).map { ($0, term) }
        }
        var guarded: [(phrase: String, term: String, pattern: String)] = pairs.map { ($0.phrase, $0.term, Self.body($0.phrase)) }
        for (term, heard) in Self.misheardBeforeCommand where known.contains(term) {
            let command = Self.before(Self.commandWords)
            guarded += heard.map { ($0, term, Self.body($0) + command) }
        }
        for (term, rule) in Self.misheardBeforeWords where known.contains(term) {
            let words = Self.before(rule.before)
            guarded += rule.heard.map { ($0, term, Self.body($0) + words) }
        }
        guarded.sort { $0.phrase.count > $1.phrase.count }
        replacements = guarded.map(\.term)
        let groups = guarded.map { "(" + $0.pattern + ")" }
        regex = groups.isEmpty ? nil : try? NSRegularExpression(
            pattern: "(?<![A-Za-z0-9_])(?:" + groups.joined(separator: "|") + ")(?![A-Za-z0-9_])",
            options: [.caseInsensitive])
    }

    public func apply(_ text: String) -> String {
        guard let regex, !text.isEmpty else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let group = (1..<match.numberOfRanges).first(where: { match.range(at: $0).location != NSNotFound })
            else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += replacements[group - 1]
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// A term whose spelling isn't plain lowercase or Capitalized ("SurfaceView", "JSON", "CLAUDE.md", "v2"), or a
    /// known all-lowercase one.
    static func hasOwnSpelling(_ term: String) -> Bool {
        if lowercaseTerms.contains(term) { return true }
        if term.contains(where: { $0 == "." || $0.isNumber }) { return true }
        let lower = term.lowercased()
        let capitalized = term.prefix(1).uppercased() + term.dropFirst().lowercased()
        return term != lower && term != capitalized
    }

    /// How a term comes out of the recognizer when said aloud: as written, its camel-case parts apart
    /// ("surface view.swift" for SurfaceView.swift), and "dot" for a dot ("surface view dot swift"). Only file
    /// names (with a dot) get the other forms: "surface view" alone is ordinary words.
    static func spoken(_ term: String) -> [String] {
        guard term.contains(".") else { return [term] }
        var apart = ""
        var previous: Character?
        for c in term {
            if let p = previous, p.isLowercase, c.isUppercase { apart.append(" ") }
            apart.append(c)
            previous = c
        }
        let forms = [term, apart, term.replacingOccurrences(of: ".", with: " dot "),
                     apart.replacingOccurrences(of: ".", with: " dot ")]
        var seen = Set<String>()
        return forms.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// A lookahead: one of `words` comes next, after spaces.
    private static func before(_ words: [String]) -> String {
        "(?=\\s+(?:" + words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")(?![A-Za-z0-9_]))"
    }

    /// `phrase` as a pattern, any case; a space matches any run of spaces.
    private static func body(_ phrase: String) -> String {
        phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s+")
    }
}

/// Input loudness for meters.
public enum Loudness {
    /// RMS of `samples` mapped to 0...1: −50 dB is silent, −10 dB is full.
    public static func level(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        let rms = (sum / Float(samples.count)).squareRoot()
        let db = 20 * log10(max(rms, 1e-7))
        return min(max((db + 50) / 40, 0), 1)
    }
}
