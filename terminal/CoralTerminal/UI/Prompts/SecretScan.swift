import Foundation

/// SP4: finds text that looks like a key or token, so a saved prompt never holds one. Runs on this Mac only, on
/// every edit and again on save. Pure.
enum SecretScan {
    struct Finding: Equatable, Sendable {
        /// What it looks like, for "This looks like a Stripe live key".
        let kind: String
        /// Where it is in the text (UTF-16, for NSString and NSTextView).
        let range: NSRange
    }

    private struct Pattern {
        let kind: String
        let regex: NSRegularExpression
    }

    /// Named patterns, checked before the general one. More specific ones come first (Anthropic before OpenAI).
    private static let patterns: [Pattern] = [
        ("private key", #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#),
        ("Stripe live key", #"\b(?:sk|rk)_live_[0-9A-Za-z]{10,}"#),
        ("Stripe test key", #"\b(?:sk|rk)_test_[0-9A-Za-z]{10,}"#),
        ("Stripe webhook secret", #"\bwhsec_[0-9A-Za-z]{20,}"#),
        ("GitHub token", #"\b(?:gh[pousr]_[0-9A-Za-z]{30,}|github_pat_[0-9A-Za-z_]{40,})"#),
        ("AWS access key", #"\b(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{16}\b"#),
        ("Supabase key", #"\b(?:sbp_[0-9a-f]{40}|sb_secret_[0-9A-Za-z_-]{20,})"#),
        ("Anthropic key", #"\bsk-ant-[0-9A-Za-z_-]{20,}"#),
        ("OpenAI key", #"\bsk-(?:proj-|svcacct-|admin-)?[0-9A-Za-z_-]{20,}"#),
        ("token (JWT)", #"\beyJ[0-9A-Za-z_-]{8,}\.eyJ[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}"#),
    ].map { Pattern(kind: $0.0, regex: try! NSRegularExpression(pattern: $0.1)) }

    /// What a random-looking run is called, beside the named kinds.
    static let genericKind = "key or token"

    /// Long runs of key-like characters; each is then weighed by `looksRandom`.
    private static let longRun = try! NSRegularExpression(pattern: #"[0-9A-Za-z_+=-]{32,}"#)

    /// The first key-like thing in `text`, by position; nil when there is none.
    static func first(in text: String) -> Finding? {
        all(in: text).first
    }

    /// Every key-like thing in `text`, by position, none overlapping.
    static func all(in text: String) -> [Finding] {
        let whole = NSRange(location: 0, length: (text as NSString).length)
        var found: [Finding] = []
        for pattern in patterns {
            for match in pattern.regex.matches(in: text, range: whole) {
                found.append(Finding(kind: pattern.kind, range: match.range))
            }
        }
        let ns = text as NSString
        for match in longRun.matches(in: text, range: whole) where looksRandom(ns.substring(with: match.range)) {
            found.append(Finding(kind: genericKind, range: match.range))
        }
        // Named ones first, none overlapping; then a random-looking run only where no named one is; by position.
        var kept: [Finding] = []
        for finding in found where !kept.contains(where: { NSIntersectionRange($0.range, finding.range).length > 0 }) {
            kept.append(finding)
        }
        return kept.sorted { $0.range.location < $1.range.location }
    }

    /// A long string that reads as random: high entropy, mixed letters and digits. Plain hex up to 64 characters
    /// (commit and file hashes) and words joined by - or _ (long-branch-names_like_this) don't count.
    static func looksRandom(_ token: String) -> Bool {
        guard token.count >= 32 else { return false }
        let hex = token.allSatisfy { $0.isHexDigit }
        if hex && token.count <= 64 { return false }
        let parts = token.split(whereSeparator: { $0 == "-" || $0 == "_" })
        if parts.count > 1, parts.allSatisfy({ $0.count <= 12 && $0.allSatisfy(\.isLetter) }) { return false }
        let hasDigit = token.contains(where: \.isNumber)
        let hasLetter = token.contains(where: \.isLetter)
        guard hasDigit && hasLetter else { return false }
        return entropy(token) >= 3.8
    }

    /// Shannon entropy in bits per character.
    static func entropy(_ text: String) -> Double {
        var counts: [Character: Int] = [:]
        for ch in text { counts[ch, default: 0] += 1 }
        let n = Double(text.count)
        return counts.values.reduce(0) { sum, c in
            let p = Double(c) / n
            return sum - p * log2(p)
        }
    }

    /// `text` with `finding` taken out, and the extra space it leaves closed up. The rest stays as written.
    static func removing(_ finding: Finding, from text: String) -> String {
        let ns = text as NSString
        guard NSMaxRange(finding.range) <= ns.length else { return text }
        let out = NSMutableString(string: ns.replacingCharacters(in: finding.range, with: ""))
        let at = finding.range.location
        let space = " " as NSString
        if at > 0, at <= out.length - 1, out.substring(with: NSRange(location: at - 1, length: 1)) == space as String {
            let next = out.substring(with: NSRange(location: at, length: 1))
            if next == " " || next == "." || next == "," {
                out.deleteCharacters(in: NSRange(location: at - 1, length: 1))
            }
        }
        return out as String
    }
}
