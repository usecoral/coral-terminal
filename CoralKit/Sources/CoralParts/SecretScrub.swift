import Foundation

/// Masks runs of text that look like secrets (docs/39 section 2.3, Lane A): token shapes (`ghp_`, `gho_`, `sk-`,
/// `xoxb-`, `AKIA…`, `glpat-`, `AIza…`, `xai-`, `npm_`, `hf_`, JWTs, a private key), a value after a secret's name (`DB_PASSWORD=…`, `GITHUB_TOKEN=…`,
/// `--password x`, `token: x` when `x` looks like one), the password in a URL (`https://user:pass@host`),
/// `Bearer …`, `Basic <user:pass in base64>`, and runs of 32 or more hex or random-looking base64 become `•••`. Every
/// tab title, tab name and notice a mod reads passes through it (`workspace`, `agents`, a header's `pane`, a notice).
/// A help, not a guard: a secret in a shape it doesn't know stays as it was, and ordinary words after "token" or
/// "basic" in a sentence stay too. Pure, and the same on every call.
public enum SecretScrub {
    /// What stands in for each run.
    public static let mask = "•••"

    /// When a match is masked, given the part that would go.
    enum Check: Sendable {
        /// Always.
        case always
        /// A long run that reads as random (`looksRandom`).
        case random
        /// A word that looks like a credential, not a word of a sentence (`looksSecret`).
        case secret
        /// Base64 of `user:password`.
        case basicAuth
    }

    private struct Shape: @unchecked Sendable {
        let regex: NSRegularExpression
        /// The match's first group stays (a name and its `=`); its second group, when present, stays too (an `@`).
        let keepsPrefix: Bool
        let check: Check
    }

    /// The name of a secret, anywhere in a word that ends in it: `password`, `DB_PASSWORD`, `GITHUB_TOKEN`, `api_key`.
    private static let names = #"(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|auth[_-]?token)"#

    private static let shapes: [Shape] = [
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)"#, false, Check.always),
        // GitHub, Slack, OpenAI and Anthropic, Stripe, Supabase, AWS key ids, JWTs.
        (#"(?<![A-Za-z0-9])(?:gh[pousr]_[0-9A-Za-z_]{8,}|github_pat_[0-9A-Za-z_]{8,})"#, false, .always),
        (#"(?<![A-Za-z0-9])xox[abprs]-[0-9A-Za-z-]{6,}"#, false, .always),
        (#"(?<![A-Za-z0-9])sk-[0-9A-Za-z_-]{8,}"#, false, .secret),
        (#"(?<![A-Za-z0-9])(?:(?:sk|rk|pk)_(?:live|test)_[0-9A-Za-z]{8,}|whsec_[0-9A-Za-z]{8,})"#, false, .always),
        (#"(?<![A-Za-z0-9])(?:sbp_[0-9a-f]{16,}|sb_secret_[0-9A-Za-z_-]{8,})"#, false, .always),
        (#"(?<![A-Za-z0-9])(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{12,}"#, false, .always),
        (#"(?<![A-Za-z0-9])eyJ[0-9A-Za-z_-]{6,}\.[0-9A-Za-z_-]{6,}\.[0-9A-Za-z_-]{6,}"#, false, .always),
        // GitLab, Google API keys, xAI, npm and Hugging Face (O1.6e): short enough to slip under the long-run rules.
        (#"(?<![A-Za-z0-9])(?:glpat-[0-9A-Za-z_-]{16,}|gl(?:dt|rt|ptt|ft|cbt|imt|agent|oas|soat)-[0-9A-Za-z_-]{16,})"#, false, .always),
        (#"(?<![A-Za-z0-9])AIza[0-9A-Za-z_-]{30,}"#, false, .always),
        (#"(?<![A-Za-z0-9])xai-[0-9A-Za-z]{20,}"#, false, .always),
        (#"(?<![A-Za-z0-9])npm_[0-9A-Za-z]{30,}"#, false, .always),
        (#"(?<![A-Za-z0-9])hf_[0-9A-Za-z]{30,}"#, false, .always),
        // A URL's password: the user and the host stay.
        (#"([A-Za-z][A-Za-z0-9+.-]*://[^/\s:@]+:)[^@\s/]+(?=@)"#, true, .always),
        // `Bearer x` when x looks like a token; `Basic x` only when x is base64 of `user:password`.
        (#"(?i)((?<![A-Za-z0-9])bearer\s+)[^\s"'<>]{8,}"#, true, .secret),
        (#"(?i)((?<![A-Za-z0-9])basic\s+)[A-Za-z0-9+/]{8,}={0,2}"#, true, .basicAuth),
        // `--password x`, `--token=x`.
        ("(?i)((?<![A-Za-z0-9])--?" + names + #"(?:=|\s+))[^\s"'&;,]+"#, true, .always),
        // `NAME=value`: config and environment, any value. `NAME: value`: only one that looks like a credential.
        ("(?i)((?<![A-Za-z0-9])[A-Za-z0-9_]*" + names + #"\s*=\s*)["']?[^\s"'&;,]+"#, true, .always),
        ("(?i)((?<![A-Za-z0-9])[A-Za-z0-9_]*" + names + #"\s*:\s*)["']?[^\s"'&;,]+"#, true, .secret),
        // Long runs: 32 or more hex (a 40-character SHA too), or base64 that reads as random.
        (#"[0-9A-Fa-f]{32,}"#, false, .always),
        (#"[0-9A-Za-z+/_-]{32,}={0,2}"#, false, .random),
    ].map { Shape(regex: try! NSRegularExpression(pattern: $0.0), keepsPrefix: $0.1, check: $0.2) }

    /// `text` with every run that looks like a secret replaced by `mask`.
    public static func scrub(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text
        for shape in shapes {
            let ns = out as NSString
            let matches = shape.regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let result = NSMutableString(string: out)
            // From the end, so the ranges before stay where they are.
            for match in matches.reversed() {
                var range = match.range
                if shape.keepsPrefix, match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                    let kept = match.range(at: 1).length
                    range = NSRange(location: range.location + kept, length: range.length - kept)
                }
                guard range.length > 0 else { continue }
                var value = ns.substring(with: range)
                // A quote that opened the value stays: only what is inside goes.
                if value.hasPrefix("\"") || value.hasPrefix("'") {
                    range = NSRange(location: range.location + 1, length: range.length - 1)
                    value = String(value.dropFirst())
                }
                guard range.length > 0, value != mask, passes(shape.check, value) else { continue }
                result.replaceCharacters(in: range, with: mask)
            }
            out = result as String
        }
        return out
    }

    private static func passes(_ check: Check, _ value: String) -> Bool {
        switch check {
        case .always: true
        case .random: looksRandom(value)
        case .secret: looksSecret(value)
        case .basicAuth:
            Data(base64Encoded: value).map { String(decoding: $0, as: UTF8.self) }.map { $0.contains(":") && !$0.contains("\u{FFFD}") } ?? false
        }
    }

    /// A word that reads as a credential, not as a word of a sentence: 8 or more characters with a digit in them, or
    /// 16 or more of letters, digits and `-_.+/=` with both letter cases.
    static func looksSecret(_ value: String) -> Bool {
        guard value.count >= 8 else { return false }
        if value.contains(where: \.isNumber) { return true }
        let plain = value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.+/=".contains($0)) }
        return plain && value.count >= 16 && value.contains(where: \.isUppercase) && value.contains(where: \.isLowercase)
    }

    /// A long run that reads as a key: letters and digits mixed, both letter cases, and no piece between `/`, `-`
    /// or `_` shorter than a key would have (a path or a branch of words has short pieces).
    static func looksRandom(_ run: String) -> Bool {
        guard run.contains(where: \.isNumber), run.contains(where: \.isUppercase), run.contains(where: \.isLowercase) else { return false }
        // An AWS secret key: 40 of base64 with `/` or `+` in it, whose pieces can be short.
        if run.count == 40, run.contains(where: { $0 == "/" || $0 == "+" }), !run.contains("-"), !run.contains("_") { return true }
        let longest = run.split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == "_" }).map(\.count).max() ?? 0
        return longest >= 20
    }

    /// Whether `text` holds anything `scrub` would mask.
    public static func finds(_ text: String) -> Bool { scrub(text) != text }

    // MARK: Kept

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [String: String] = [:]
    /// The most texts `cached` keeps; past it, it starts over.
    static let keptLimit = 4096

    /// `scrub`, kept per text: a title drawn again (each status tick, each redraw) is scrubbed once.
    public static func cached(_ text: String) -> String {
        if text.isEmpty { return text }
        if let found = lock.withLock({ kept[text] }) { return found }
        let scrubbed = scrub(text)
        lock.withLock {
            if kept.count >= keptLimit { kept.removeAll(keepingCapacity: true) }
            kept[text] = scrubbed
        }
        return scrubbed
    }
}
