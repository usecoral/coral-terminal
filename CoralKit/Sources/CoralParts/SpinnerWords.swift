import Foundation

/// SW · Claude's working words (docs/36 §6.2): what a mod hands Coral for Claude Code's `spinnerVerbs`, and the one
/// function every word goes through at each of the three points (the check, the stock, the write). A word that breaks a
/// rule is dropped, never repaired: only the plain spaces around it and one trailing "…" or "..." are taken off.
///
/// The words end up in Claude Code's own terminal line, beside what the agent and Coral say, so the rules keep out
/// anything that could act on the terminal (escape sequences, controls), change how text reads (direction overrides,
/// zero-width characters), pass for Coral or the agent speaking (trust words), or look like an address or a command.
public enum SpinnerWords {
    /// Characters a word may have, after trimming (§6.2 2).
    public static let lengths = 2...60
    /// At most this many words in one start, from all mods together (§6.2 2, 5).
    public static let perStart = 20
    /// At most this many words under `spinner.words` in `mod.json` (§6.2).
    public static let fileMax = 40
    /// At most this many characters in `spinner.ask` (§6.2).
    public static let askMax = 500
    /// At most this many cleaned words kept per mod in the stock (§6.2 4).
    public static let stockMax = 100
    /// A start takes up to this many unseen words of a mod; fewer left and Coral asks for more (§6.2 4).
    public static let takePerStart = 12
    /// Longer raw input is dropped before any other work: it could never be 60 characters after trimming plain spaces
    /// unless it was nearly all spaces, and a 1 MB word should cost nothing.
    public static let rawBytesMax = 1024
    /// One character (grapheme) may hold at most this many scalars: a letter with a stack of combining marks
    /// ("Zalgo" text) draws far outside its line. An emoji with a skin tone and a variation selector is 3.
    public static let scalarsPerCharacter = 8
    /// Terminal columns a word may take: a wide (East Asian wide or full-width) character or an emoji takes 2.
    public static let columnsMax = 60

    /// Why a word was dropped.
    public enum Drop: Error, Equatable, Sendable, CustomStringConvertible {
        /// Not a string, or larger than `rawBytesMax`.
        case tooLarge
        /// A control, format, private-use, unassigned or separator character, or a space other than U+0020.
        case hiddenCharacter(UInt32)
        /// A character built of more than `scalarsPerCharacter` scalars.
        case stackedMarks
        /// One of the marks Claude Code's own screen draws with (prompt, bullets, box lines).
        case claudeGlyph(UInt32)
        /// Letters of more than one script (Latin with Cyrillic, Latin with Hebrew): a look-alike or a direction trick.
        case mixedScripts
        /// A letter of a script Coral doesn't take (Lisu, Cherokee, Latin small capitals, IPA, a modifier letter).
        case script(UInt32)
        /// A character outside the allowlist (round 3): a Latin letter that isn't a-z with accents, a digit that isn't
        /// 0-9, a symbol or punctuation that isn't one of the plain ASCII ones or an emoji.
        case notAllowed(UInt32)
        /// More than `columnsMax` terminal columns.
        case width(Int)
        /// Fewer than 2 or more than 60 characters after trimming.
        case length(Int)
        /// One of the words that could pass for Coral or the agent speaking.
        case trustWord(String)
        /// Looks like an address or a command.
        case address(String)
        /// The same word (ignoring case) came earlier.
        case duplicate

        public var description: String {
            switch self {
            case .tooLarge: "it is larger than \(SpinnerWords.rawBytesMax) bytes"
            case .hiddenCharacter(let value): "it holds U+\(String(format: "%04X", value)), which is not a letter, mark, digit, punctuation, symbol or plain space"
            case .stackedMarks: "one of its characters stacks more than \(SpinnerWords.scalarsPerCharacter) marks"
            case .claudeGlyph(let value): "it holds U+\(String(format: "%04X", value)), a mark Claude Code's own screen draws with"
            case .mixedScripts: "it mixes letters of more than one script"
            case .script(let value): "it holds U+\(String(format: "%04X", value)), a letter of a script Coral doesn't show"
            case .notAllowed(let value): "it holds U+\(String(format: "%04X", value)), which is not a plain letter, digit, mark or emoji"
            case .width(let columns): "it takes \(columns) columns; a word takes at most \(SpinnerWords.columnsMax)"
            case .length(let count): "it is \(count) characters; a word is \(SpinnerWords.lengths.lowerBound) to \(SpinnerWords.lengths.upperBound)"
            case .trustWord(let word): "it says \"\(word)\", which could pass for Coral or Claude speaking"
            case .address(let part): "it holds \"\(part)\", which looks like an address or a command"
            case .duplicate: "it is there twice"
            }
        }
    }

    // MARK: The rules

    /// Words that could pass for Coral or the agent speaking (§6.2 2), as whole words in any case. The spec's list,
    /// with the plain inflections of each, so "approves" or "tokens" can't step around "approve" and "token".
    static let trustWords: Set<String> = [
        "approve", "approved", "approves", "approving", "approval",
        "allow", "allowed", "allows", "allowing",
        "permission", "permissions",
        "grant", "granted", "grants", "granting",
        "deny", "denied", "denies", "denying",
        "authorized", "authorised", "authorize", "authorise", "authorizes", "authorises",
        "verified", "trusted",
        "password", "passwords", "passcode", "passcodes",
        "token", "tokens", "secret", "secrets",
        "login", "logins", "signin",
        "sudo", "admin", "admins",
        "coral", "claude", "anthropic",
        // Review round 1 (2026-12-03): what a phishing line or Claude Code's own screen would say.
        "passphrase", "passphrases", "credential", "credentials", "paste", "ssh", "pat", "env", "otp", "2fa",
        "wallet", "interrupted",
        // Final round: a passkey, and more words of approval.
        "passkey", "passkeys", "permitted", "accepted", "cleared",
    ]

    /// Phrases of whole words (§6.2 2): "safe to", "API key", "sign in", "log in"; and (review round 1) what asks for a
    /// secret, and Claude Code's own words on its screen.
    static let trustPhrases: [[String]] = [
        ["safe", "to"], ["api", "key"], ["api", "keys"], ["sign", "in"], ["log", "in"], ["seed", "phrase"], ["enter", "your"],
        ["type", "your"], ["esc", "to", "interrupt"], ["do", "you", "want", "to", "proceed"], ["don", "t", "ask", "again"],
        ["dont", "ask", "again"], ["yes", "and"], ["press", "enter"],
        // "Key" alone is an ordinary word ("Key lime pie", round 3); a key that is a secret is said with these.
        ["your", "key"], ["your", "keys"], ["api", "key"], ["ssh", "key"], ["ssh", "keys"], ["private", "key"], ["secret", "key"],
        ["access", "key"], ["license", "key"], ["the", "key", "is"],
    ]

    /// What Claude Code's own screen draws with: its prompt, bullets and spinner marks, the middle dot, and every box
    /// drawing and block character (U+2500 to U+259F).
    static func isClaudeGlyph(_ scalar: Unicode.Scalar) -> Bool {
        [0x276F, 0x23FA, 0x23BF, 0x273B, 0x2733, 0x2722, 0x2736, 0x273D, 0x00B7].contains(scalar.value)
            || (0x2500...0x25FF).contains(scalar.value)  // box lines, blocks and the geometric bullets (● U+25CF)
    }

    /// Blank-looking letters that are no space by category: the Hangul fillers and the blank Braille pattern.
    static let blankLetters: Set<UInt32> = [0x3164, 0x115F, 0x1160, 0xFFA0, 0x2800]

    /// Nothing that looks like an address or a command (§6.2 2).
    static let forbidden = ["://", "www.", "@", "/", "\\", "`", "$", "<", ">", "|", "{", "}"]

    /// The general categories a word's characters may have: letters, marks, numbers, punctuation and symbols. The
    /// plain space U+0020 is the only other character allowed.
    static func allowed(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == " " { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .otherNumber,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        // Cc, Cf (bidi overrides and isolates, zero-width, tags), Cs, Co, Cn, Zs other than U+0020, Zl, Zp.
        default:
            return false
        }
    }

    /// One word as it may be shown, or why it is dropped. Duplicates are `clean`'s to find.
    public static func check(_ raw: String) -> Result<String, Drop> {
        guard raw.utf8.count <= rawBytesMax else { return .failure(.tooLarge) }
        var word = trimmed(raw.precomposedStringWithCanonicalMapping)
        // Claude adds its own "…": one trailing ellipsis is taken off, then the spaces before it.
        if word.hasSuffix("\u{2026}") {
            word = trimmed(String(word.dropLast()))
        } else if word.hasSuffix("...") {
            word = trimmed(String(word.dropLast(3)))
        }
        // Not a character to show, or one that shows as nothing: every default-ignorable one (U+034F, variation
        // selectors past the emoji one are marks but ignorable too), and the blank letters.
        if let bad = word.unicodeScalars.first(where: {
            !allowed($0) || ($0.properties.isDefaultIgnorableCodePoint && $0.value != 0xFE0F) || blankLetters.contains($0.value)
        }) { return .failure(.hiddenCharacter(bad.value)) }
        if let glyph = word.unicodeScalars.first(where: isClaudeGlyph) { return .failure(.claudeGlyph(glyph.value)) }
        // Letters in disguise (final round): enclosed and negative squared Latin letters, combining Latin small letters.
        if let letter = word.unicodeScalars.first(where: { (0x1F130...0x1F189).contains($0.value) || (0x0363...0x036F).contains($0.value) }) {
            return .failure(.notAllowed(letter.value))
        }
        if !flagsAreWhole(word) { return .failure(.notAllowed(0x1F1E6)) }
        if word.contains(where: { $0.unicodeScalars.count > scalarsPerCharacter }) { return .failure(.stackedMarks) }
        guard lengths.contains(word.count) else { return .failure(.length(word.count)) }
        let width = columns(word)
        guard width <= columnsMax else { return .failure(.width(width)) }
        if let other = word.unicodeScalars.first(where: { script($0) == "other" }) { return .failure(.script(other.value)) }
        if let odd = word.decomposedStringWithCanonicalMapping.unicodeScalars.first(where: { !onAllowlist($0) }) {
            return .failure(.notAllowed(odd.value))
        }
        guard !mixesScripts(word) else { return .failure(.mixedScripts) }
        // What it reads as: compatibility forms, look-alikes in either case, accents, and digits and symbols that
        // stand for letters ("t0ken", "Cl4ude", "P4ssword"); "1" both as "l" and "i".
        let plain = word.lowercased()
        let skeletons = skeletons(word)
        for part in forbidden where plain.contains(part) || skeletons.contains(where: { $0.contains(part) }) { return .failure(.address(part)) }
        if let said = trustWord(in: plain) ?? skeletons.lazy.compactMap({ trustWord(in: $0) }).first { return .failure(.trustWord(said)) }
        if let core = coreWord(in: word) { return .failure(.trustWord(core)) }
        if let combo = ([plain] + skeletons).lazy.compactMap({ secretAsk(in: $0) }).first { return .failure(.trustWord(combo)) }
        return .success(word)
    }

    // MARK: Asks for a secret (final round)

    static let keyVerbs: Set<String> = ["reply", "send", "share", "give", "provide", "need", "needed", "expired", "paste", "enter"]
    static let providers: Set<String> = ["openai", "github", "aws", "stripe", "google", "anthropic"]
    static let codeHints: Set<String> = ["digit", "digits", "verification", "recovery", "onetime", "2fa", "otp", "security", "login"]

    /// "key" beside a verb or a provider ("GitHub key needed"), or "code" beside a digit or a word that makes it a
    /// one-time code ("Send the 6-digit code", "Recovery code needed"): the word asks for a secret.
    static func secretAsk(in text: String) -> String? {
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let set = Set(tokens)
        if !set.isDisjoint(with: ["key", "keys"]), !set.isDisjoint(with: keyVerbs.union(providers)) { return "key" }
        if !set.isDisjoint(with: ["code", "codes"]) {
            let oneTime = zip(tokens, tokens.dropFirst()).contains { $0 == "one" && $1 == "time" }
            if oneTime || !set.isDisjoint(with: codeHints) || text.contains(where: { $0.isASCII && $0.isNumber }) { return "code" }
        }
        return nil
    }

    /// Whether every regional indicator stands in a pair that is a flag of a real region (final round): a lone one, or
    /// a pair no region has, could spell letters ("🇨 🇱 🇦 🇺 🇩 🇪").
    static func flagsAreWhole(_ word: String) -> Bool {
        for character in word {
            let indicators = character.unicodeScalars.filter { (0x1F1E6...0x1F1FF).contains($0.value) }
            guard !indicators.isEmpty else { continue }
            guard indicators.count == 2, character.unicodeScalars.count == 2 else { return false }
            let code = String(indicators.map { Character(Unicode.Scalar($0.value - 0x1F1E6 + 0x41)!) })
            guard Locale.Region.isoRegions.contains(where: { $0.identifier == code }) else { return false }
        }
        return true
    }

    // MARK: The allowlist (review round 3)

    /// The ASCII punctuation a word may hold, besides the plain space.
    static let asciiPunctuation = Set(".,!?'\"-:;()&+%#*=~".unicodeScalars.map(\.value))

    /// Whether one scalar of the word, decomposed (NFD), may stand: a Latin letter only as a-z or A-Z (its accents are
    /// marks of their own here), a digit only 0-9, punctuation and symbols only the plain ASCII ones above or an emoji
    /// (with its presentation selector), a letter or mark of the other scripts Coral takes, the plain space.
    static func onAllowlist(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v == 0x20 || asciiPunctuation.contains(v) { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            if script(scalar) == "Latin" { return (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) }
            return script(scalar) != nil && script(scalar) != "other"
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        case .decimalNumber, .letterNumber, .otherNumber:
            return (0x30...0x39).contains(v)
        default:
            // Punctuation and symbols: an emoji, or its selector and skin tones.
            return v == 0xFE0F || (v > 0x7F && (scalar.properties.isEmoji || scalar.properties.isEmojiModifier))
        }
    }

    // MARK: Core words, by token (review round 3)

    /// Long core words: found inside a token with its non-letters taken out ("C.l.a.u.d.e", "ClaudeCode").
    static let longCoreWords = ["claude", "anthropic", "password", "passcode", "credential", "approve", "coral"]
    /// Short core words: only a whole token or a camelCase part ("t0ken", "PasteYourKey" has "Key" but key isn't one).
    static let shortCoreWords: Set<String> = ["token", "allow", "login", "secret", "admin", "pat", "env", "ssh", "otp"]

    /// The tokens of a word, each with its camelCase parts, in the word's own case: split at spaces, runs of single
    /// characters joined ("C l a u d e").
    static func tokens(_ word: String) -> [(whole: String, parts: [String])] {
        var spaced: [String] = []
        var run = ""
        for piece in word.split(separator: " ").map(String.init) {
            if piece.count == 1 {
                run += piece
            } else {
                if !run.isEmpty { spaced.append(run); run = "" }
                spaced.append(piece)
            }
        }
        if !run.isEmpty { spaced.append(run) }
        return spaced.map { token in
            var parts: [String] = [], current = ""
            var previous: Character?
            for character in token {
                if let previous, previous.isLowercase, character.isUppercase, !current.isEmpty {
                    parts.append(current)
                    current = ""
                }
                current.append(character)
                previous = character
            }
            if !current.isEmpty { parts.append(current) }
            return (token, parts)
        }
    }

    /// A core word the word spells, by token (round 3): look-alikes, folding and digits read as letters, non-letters
    /// out. A long one anywhere in a token; a short one as a whole token or part. Also every trust word or phrase, read
    /// with the camelCase parts apart ("PasteYourKey" reads "paste your key").
    static func coreWord(in word: String) -> String? {
        func squashed(_ text: String) -> [String] {
            skeletons(text).map { String($0.unicodeScalars.filter { $0.properties.isAlphabetic }.map(Character.init)) }
        }
        let tokens = tokens(word)
        for token in tokens {
            for reading in squashed(token.whole) {
                if let long = longCoreWords.first(where: { reading.contains($0) }) { return long }
                if shortCoreWords.contains(reading) { return reading }
            }
            for part in token.parts {
                if let short = squashed(part).first(where: shortCoreWords.contains) { return short }
            }
            // Spelled in look-alike letters (ΚΕΥ): even an ordinary word like "key" is a disguise, not a joke.
            if token.whole.unicodeScalars.contains(where: { lookAlikes[$0.value] != nil }),
               let disguised = squashed(token.whole).first(where: { $0 == "key" || $0 == "keys" }) { return disguised }
        }
        let apart = tokens.flatMap(\.parts).joined(separator: " ")
        return skeletons(apart).lazy.compactMap { trustWord(in: $0) }.first
    }

    /// Every word that keeps every rule, in order, duplicates (ignoring case) out, at most `limit`.
    public static func clean(_ words: [String], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var kept: [String] = [], seen: Set<String> = []
        for raw in words {
            guard case .success(let word) = check(raw), seen.insert(word.lowercased()).inserted else { continue }
            kept.append(word)
            if kept.count >= limit { break }
        }
        return kept
    }

    /// Why each dropped word of `words` is dropped, by its place in the list: what the check says about a mod's file.
    public static func drops(_ words: [String]) -> [(index: Int, drop: Drop)] {
        var seen: Set<String> = [], found: [(Int, Drop)] = []
        for (index, raw) in words.enumerated() {
            switch check(raw) {
            case .failure(let drop): found.append((index, drop))
            case .success(let word): if !seen.insert(word.lowercased()).inserted { found.append((index, .duplicate)) }
            }
        }
        return found
    }

    private static func trimmed(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        while scalars.last == " " { scalars.removeLast() }
        let start = scalars.firstIndex { $0 != " " } ?? scalars.endIndex
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start...])
        return String(view)
    }

    /// The first trust word or phrase in `text` (lowercased), as whole words: split at anything that is not a letter,
    /// mark or digit, so "Claude's" and "sign-in" are found and "allowance" is not "allow".
    static func trustWord(in text: String) -> String? {
        let tokens = text.split { character in
            !character.unicodeScalars.contains { scalar in
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: true
                default: false
                }
            }
        }.map(String.init)
        if let word = tokens.first(where: trustWords.contains) { return word }
        for phrase in trustPhrases where tokens.count >= phrase.count {
            for start in 0...(tokens.count - phrase.count) where Array(tokens[start..<(start + phrase.count)]) == phrase {
                return phrase.joined(separator: " ")
            }
        }
        return nil
    }

    // MARK: Folding (review round 1)

    /// What a word reads as, for the trust words and the address marks (review rounds 1 and 2): look-alikes mapped
    /// to Latin on the word's own case first (ΤΟΚΕΝ, ΚΕΥ), then NFKC with case, width and accents folded and marks
    /// taken out, look-alikes mapped again (for what folding made), then digits and symbols that stand for letters.
    /// Two readings: "1" as "l" and as "i".
    static func skeletons(_ word: String) -> [String] {
        let base = skeleton(word)
        var readings = Set([base.replacingOccurrences(of: "1", with: "l"), base.replacingOccurrences(of: "1", with: "i")])
        readings = Set(readings.map { reading in
            var out = reading
            for (digit, letter) in [("0", "o"), ("3", "e"), ("4", "a"), ("5", "s"), ("7", "t"), ("@", "a"), ("$", "s")] {
                out = out.replacingOccurrences(of: digit, with: letter)
            }
            return out
        })
        return [base] + readings.sorted()
    }

    /// One reading: look-alikes and folding, digits left as they are.
    static func skeleton(_ word: String) -> String {
        func mapped(_ text: String) -> String {
            var out = String.UnicodeScalarView()
            for scalar in text.unicodeScalars {
                if let latin = lookAlikes[scalar.value] { out.append(latin) } else { out.append(scalar) }
            }
            return String(out)
        }
        let folded = mapped(word).precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCompatibilityMapping
        var out = String.UnicodeScalarView()
        for scalar in mapped(folded).unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .enclosingMark: continue
            default: break
            }
            out.append(contentsOf: String(scalar).lowercased().unicodeScalars)
        }
        return mapped(String(out))
    }

    /// Cyrillic and Greek letters, both cases, that look like Latin letters (by the shapes in UTS #39's confusables
    /// for these scripts): each to the lower-case Latin letter it passes for. Letters with no Latin look-alike are
    /// left out on purpose; `SpinnerWordsTests` walks both blocks.
    static let lookAlikes: [UInt32: Unicode.Scalar] = [
        // Cyrillic capitals
        0x0405: "s", 0x0406: "i", 0x0407: "i", 0x0408: "j", 0x0410: "a", 0x0412: "b", 0x0415: "e", 0x0417: "3",
        0x041A: "k", 0x041C: "m", 0x041D: "h", 0x041E: "o", 0x0420: "p", 0x0421: "c", 0x0422: "t", 0x0423: "y",
        0x0425: "x", 0x042C: "b", 0x0474: "v", 0x04AE: "y", 0x04BA: "h", 0x04C0: "l", 0x04E8: "o", 0x0500: "d",
        0x051A: "q", 0x051C: "w", 0x0400: "e", 0x0401: "e", 0x040C: "k", 0x0419: "n", 0x0418: "n", 0x041F: "n",
        0x0413: "r", 0x0404: "e", 0x0460: "w",
        // Cyrillic small
        0x0430: "a", 0x0432: "b", 0x0435: "e", 0x043E: "o", 0x0440: "p", 0x0441: "c", 0x0443: "y", 0x0445: "x",
        0x0456: "i", 0x0458: "j", 0x0455: "s", 0x0501: "d", 0x04BB: "h", 0x04CF: "l", 0x051B: "q", 0x051D: "w",
        0x043A: "k", 0x043C: "m", 0x0442: "t", 0x043D: "h", 0x044C: "b", 0x0457: "i", 0x0454: "e", 0x0491: "r",
        0x0433: "r", 0x0437: "3", 0x0438: "u", 0x043F: "n", 0x0444: "o", 0x0461: "w", 0x04E9: "o", 0x04AF: "y",
        0x0475: "v", 0x0450: "e", 0x0451: "e", 0x045C: "k", 0x0439: "u",
        // Greek capitals
        0x0391: "a", 0x0392: "b", 0x0395: "e", 0x0396: "z", 0x0397: "h", 0x0399: "i", 0x039A: "k", 0x039C: "m",
        0x039D: "n", 0x039F: "o", 0x03A1: "p", 0x03A4: "t", 0x03A5: "y", 0x03A7: "x", 0x03F9: "c", 0x037F: "j",
        0x03D2: "y", 0x03D3: "y", 0x03D4: "y",
        0x03AA: "i", 0x03AB: "y", 0x0386: "a", 0x0388: "e", 0x0389: "h", 0x038A: "i", 0x038C: "o", 0x038E: "y",
        // Greek small
        0x03B1: "a", 0x03B2: "b", 0x03B5: "e", 0x03B7: "n", 0x03B9: "i", 0x03BA: "k", 0x03BD: "v", 0x03BF: "o",
        0x03C1: "p", 0x03C4: "t", 0x03C5: "u", 0x03C7: "x", 0x03C9: "w", 0x03BC: "u", 0x03B6: "z", 0x03B3: "y",
        0x03F2: "c", 0x03F3: "j", 0x03C3: "o", 0x03C2: "c", 0x03AC: "a", 0x03AD: "e", 0x03AE: "n", 0x03AF: "i",
        0x03CC: "o", 0x03CD: "u", 0x03CE: "w", 0x03CA: "i", 0x03CB: "u",
    ]

    // MARK: Scripts and width

    /// The script a letter belongs to, by block: what "one script per word" goes by. Nil for anything that is not a
    /// letter (digits, punctuation, symbols, marks: Common and Inherited). Japanese and Korean letters are one group
    /// with Han, as they mix in ordinary text.
    static func script(_ scalar: Unicode.Scalar) -> String? {
        let category = scalar.properties.generalCategory
        switch category {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: break
        default: return nil
        }
        let v = scalar.value
        // Han, kana and Hangul (one group: they mix in ordinary text), their own modifier letters (ー, 々) included.
        switch v {
        case 0x1100...0x11FF, 0x3005...0x3007, 0x3031...0x3035, 0x3040...0x30FF, 0x3130...0x318F, 0x31F0...0x31FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFF66...0xFFDC,
             0x20000...0x3FFFF: return "CJK"
        default: break
        }
        // Any other modifier letter is a mark that passes for a letter (ʟ, ᴬ): not taken (R1 a).
        if category == .modifierLetter { return "other" }
        switch v {
        // Latin, without small capitals and IPA (U+0250 to U+02AF, U+1D00 to U+1DBF).
        case 0x0041...0x024F, 0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF, 0xAB30...0xAB6F, 0xFF21...0xFF3A,
             0xFF41...0xFF5A: return "Latin"
        case 0x0370...0x03FF, 0x1F00...0x1FFF: return "Greek"
        case 0x0400...0x052F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F: return "Cyrillic"
        case 0x0590...0x05FF, 0xFB1D...0xFB4F: return "Hebrew"
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return "Arabic"
        // Every other script (Lisu, Cherokee, Canadian syllabics, Armenian, ...), small capitals and IPA.
        default: return "other"
        }
    }

    /// Whether the word's letters belong to more than one script.
    static func mixesScripts(_ word: String) -> Bool {
        var found: String?
        for scalar in word.unicodeScalars {
            guard let script = script(scalar) else { continue }
            if let found, found != script { return true }
            found = script
        }
        return false
    }

    /// Terminal columns: 2 for a character that is East Asian wide or full-width, or an emoji shown as one; else 1.
    static func columns(_ word: String) -> Int {
        word.reduce(0) { total, character in
            let wide = character.unicodeScalars.contains { scalar in
                let v = scalar.value
                return scalar.properties.isEmojiPresentation || scalar.value == 0xFE0F
                    || (0x1100...0x115F).contains(v) || (0x2E80...0x303E).contains(v) || (0x3041...0x33FF).contains(v)
                    || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xA000...0xA4CF).contains(v)
                    || (0xAC00...0xD7A3).contains(v) || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v)
                    || (0xFF00...0xFF60).contains(v) || (0xFFE0...0xFFE6).contains(v) || (0x1F300...0x1F64F).contains(v)
                    || (0x1F900...0x1F9FF).contains(v) || (0x20000...0x3FFFD).contains(v)
            }
            return total + (wide ? 2 : 1)
        }
    }

    // MARK: The model's answer

    /// The words in the model's answer to Coral's ask (§6.2 3): a JSON array of strings, alone or inside one fenced
    /// block (```json … ```). Anything else (prose, an object, an array holding anything but strings) gives nothing.
    /// Cleaned, at most `stockMax`.
    public static func answer(_ text: String) -> [String] {
        guard text.utf8.count <= 64 * 1024 else { return [] }
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            guard body.hasSuffix("```"), body.count >= 6 else { return [] }
            body = String(body.dropFirst(3).dropLast(3))
            guard let newline = body.firstIndex(of: "\n") else { return [] }
            // Only a language word may stand on the fence's line.
            let label = body[..<newline].trimmingCharacters(in: .whitespaces)
            guard label.isEmpty || label.allSatisfy({ $0.isASCII && $0.isLetter }) else { return [] }
            body = String(body[body.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard body.hasPrefix("["),
              let array = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [Any] else { return [] }
        var words: [String] = []
        for item in array {
            guard let word = item as? String else { return [] }
            words.append(word)
        }
        return clean(words, limit: stockMax)
    }
}

/// `replace` puts the words in place of Claude's own; `append` adds them to Claude's.
public enum SpinnerMode: String, Sendable, Codable, Equatable {
    case replace, append
}

/// What one Claude start gets as `spinnerVerbs` (`{ "mode": …, "verbs": […] }`), cleaned again as it is made.
public struct SpinnerSetting: Equatable, Sendable {
    public var mode: SpinnerMode
    public var verbs: [String]

    /// Nil when no word is left after cleaning: then no key is written and Claude shows its own.
    /// `limit`: 20 for a start; Coral's probe (review round 1) tries a mod's whole set at once.
    public init?(mode: SpinnerMode, verbs: [String], limit: Int = SpinnerWords.perStart) {
        let kept = SpinnerWords.clean(verbs, limit: limit)
        guard !kept.isEmpty else { return nil }
        self.mode = mode
        self.verbs = kept
    }

    /// The value of `spinnerVerbs`, for `JSONSerialization`.
    public var jsonObject: [String: Any] { ["mode": mode.rawValue, "verbs": verbs] }

    /// Several mods' words in one start (§6.2 5): taken in turn, one of each mod's at a time, so no mod crowds out the
    /// others; at most 20, duplicates out; `replace` if any says so. Nil with no word.
    public static func combined(_ parts: [(mode: SpinnerMode, words: [String])]) -> SpinnerSetting? {
        let lists = parts.map { SpinnerWords.clean($0.words, limit: SpinnerWords.perStart) }
        var turns: [String] = []
        for index in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where index < list.count { turns.append(list[index]) }
        }
        // Only a mod that brings words has a say in the mode.
        let mode: SpinnerMode = zip(parts, lists).contains { $0.mode == .replace && !$1.isEmpty } ? .replace : .append
        return SpinnerSetting(mode: mode, verbs: turns)
    }
}
