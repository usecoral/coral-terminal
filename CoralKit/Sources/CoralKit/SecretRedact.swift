import Darwin
import Foundation

/// Masks credentials, API keys, tokens, and secret assignments in text before it is stored or sent to a model.
/// Replacement uses "…" (`SecretRedact.mask`) so `LearnGuard` and `CleanupGuard` can reject lines that held secrets.
public enum SecretRedact {
    public static let mask = "…"

    private enum Check: Sendable {
        case always
        case credentialValue
        case secretWord
        case basicAuth
        case highEntropy
    }

    private struct Shape: @unchecked Sendable {
        let regex: NSRegularExpression
        let keepsPrefix: Bool
        let check: Check
    }

    private static let explicitCredentialKeys = #"(?:password|passwd|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|auth[_-]?token)"#
    private static let broadSecretNames = #"(?:secret|token|pwd|[A-Za-z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD)[A-Za-z0-9_]*)"#
    private static let valueToken = #"(?:"(?:\\.|[^"\\])*"|'[^']*'|[^\s"'&;,}\]]+)"#

    private static let shapes: [Shape] = [
        // PEM and PGP private keys.
        (#"-----BEGIN [A-Z ]*PRIVATE KEY(?: BLOCK)?-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|$)"#, false, Check.always),
        // GitHub, GitLab, Slack, Stripe, Supabase, AWS access keys, Google, xAI, npm, Hugging Face, JWTs.
        (#"(?<![A-Za-z0-9])(?:gh[pousr]_[0-9A-Za-z_]{8,}|github_pat_[0-9A-Za-z_]{8,})"#, false, .always),
        (#"(?<![A-Za-z0-9])(?:glpat-[0-9A-Za-z_-]{16,}|gl(?:dt|rt|ptt|ft|cbt|imt|agent|oas|soat)-[0-9A-Za-z_-]{16,})"#, false, .always),
        (#"(?<![A-Za-z0-9])xox[abprs]-[0-9A-Za-z-]{6,}"#, false, .always),
        (#"(?<![A-Za-z0-9])sk-ant-[0-9A-Za-z_-]{8,}"#, false, .always),
        (#"(?<![A-Za-z0-9])sk-[0-9A-Za-z_-]{8,}"#, false, .secretWord),
        (#"(?<![A-Za-z0-9])(?:(?:sk|rk|pk)_(?:live|test)_[0-9A-Za-z]{8,}|whsec_[0-9A-Za-z]{8,})"#, false, .always),
        (#"(?<![A-Za-z0-9])(?:sbp_[0-9a-f]{16,}|sb_secret_[0-9A-Za-z_-]{8,})"#, false, .always),
        (#"(?<![A-Za-z0-9])(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{12,}"#, false, .always),
        (#"(?<![A-Za-z0-9])AIza[0-9A-Za-z_-]{30,}"#, false, .always),
        (#"(?<![A-Za-z0-9])xai-[0-9A-Za-z_-]{20,}"#, false, .always),
        (#"(?<![A-Za-z0-9])npm_[0-9A-Za-z]{30,}"#, false, .always),
        (#"(?<![A-Za-z0-9])hf_[0-9A-Za-z]{30,}"#, false, .always),
        (#"(?<![A-Za-z0-9])eyJ[0-9A-Za-z_-]{6,}\.[0-9A-Za-z_-]{6,}\.[0-9A-Za-z_-]{6,}"#, false, .always),
        // URL user:password@host (preserves scheme://user: and @host).
        (#"([A-Za-z][A-Za-z0-9+.-]*://[^/\s:@]+:)[^@\s/]+(?=@)"#, true, .always),
        // Authorization headers.
        (#"(?i)((?<![A-Za-z0-9])bearer\s+)[A-Za-z0-9._~+/=-]{6,}"#, true, .always),
        (#"(?i)((?<![A-Za-z0-9])basic\s+)[A-Za-z0-9+/]{8,}={0,2}"#, true, .basicAuth),
        // CLI flags: --token xyz, --token "xyz", --api-key=xyz, -password xyz.
        ("(?i)((?<![A-Za-z0-9])--?(?:password|passwd|pwd|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|auth[_-]?token|secret)(?:=|\\s+))" + valueToken, true, .always),
        // Environment / .env assignments: FOO_KEY="bar" or API_TOKEN=bar -> FOO_KEY=… (excludes shell PWD/OLDPWD).
        (#"(?i)(\b[A-Za-z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD)[A-Za-z0-9_]*\s*=\s*)"# + valueToken, true, .always),
        // Explicit JSON / YAML / header credential keys ("password": "...", api_key: "...").
        ("(?i)((?<![A-Za-z0-9])" + explicitCredentialKeys + #"["']?\s*:\s*)"# + valueToken, true, .credentialValue),
        // Broader YAML / JSON / header secret names when the value looks like a credential.
        ("(?i)((?<![A-Za-z0-9])" + broadSecretNames + #"["']?\s*:\s*)"# + valueToken, true, .secretWord),
        // High-entropy random runs (e.g., 40-char AWS secret keys), skipping plain hex <= 64 chars (git SHAs) and word slugs.
        (#"[0-9A-Za-z+/_-]{32,}={0,2}"#, false, .highEntropy),
    ].map { Shape(regex: try! NSRegularExpression(pattern: $0.0), keepsPrefix: $0.1, check: $0.2) }

    /// Returns `text` with any detected secret replaced by `mask` ("…").
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text
        for shape in shapes {
            let ns = out as NSString
            let matches = shape.regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let result = NSMutableString(string: out)
            for match in matches.reversed() {
                var range = match.range
                if shape.keepsPrefix, match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                    let kept = match.range(at: 1).length
                    range = NSRange(location: range.location + kept, length: range.length - kept)
                }
                guard range.length > 0 else { continue }
                var raw = ns.substring(with: range)
                // If an unmatched opening quote was captured without a closing quote, leave the quote in place.
                if (raw.hasPrefix("\"") && !raw.hasSuffix("\"")) || (raw.hasPrefix("'") && !raw.hasSuffix("'")) {
                    range = NSRange(location: range.location + 1, length: range.length - 1)
                    guard range.length > 0 else { continue }
                    raw = String(raw.dropFirst())
                }
                let unquoted = stripMatchingQuotes(raw)
                guard !unquoted.isEmpty, unquoted != mask, passes(shape.check, unquoted) else { continue }
                result.replaceCharacters(in: range, with: mask)
            }
            out = result as String
        }
        return out
    }

    /// True when `text` contains any secret that `redact` would mask.
    public static func containsSecret(_ text: String) -> Bool {
        redact(text) != text
    }

    private static func stripMatchingQuotes(_ s: String) -> String {
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            return String(s.dropFirst().dropLast())
        }
        return s
    }

    private static let nonSecretLiterals: Set<String> = [
        "true", "false", "null", "none", "nil", "empty", "required", "optional", "string", "redacted",
    ]

    private static func passes(_ check: Check, _ value: String) -> Bool {
        switch check {
        case .always:
            return true
        case .credentialValue:
            let lower = value.lowercased()
            guard value.count >= 6, !nonSecretLiterals.contains(lower), !value.hasPrefix("/") else { return false }
            return true
        case .secretWord:
            return looksSecretWord(value)
        case .basicAuth:
            guard let decoded = Data(base64Encoded: value).map({ String(decoding: $0, as: UTF8.self) }) else {
                return false
            }
            return decoded.contains(":") && !decoded.contains("\u{FFFD}")
        case .highEntropy:
            return looksHighEntropyKey(value)
        }
    }

    static func looksSecretWord(_ value: String) -> Bool {
        guard value.count >= 8 else { return false }
        if value.contains(where: \.isNumber) { return true }
        let plain = value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.+/=~".contains($0)) }
        return plain && value.count >= 16 && value.contains(where: \.isUppercase) && value.contains(where: \.isLowercase)
    }

    /// High-entropy mixed-case + digit key runs; leaves commit/file hex hashes (<= 64 chars) and paths/slugs untouched.
    static func looksHighEntropyKey(_ token: String) -> Bool {
        guard token.count >= 32 else { return false }
        if token.allSatisfy(\.isHexDigit), token.count <= 64 { return false }
        guard token.contains(where: \.isNumber),
              token.contains(where: \.isUppercase),
              token.contains(where: \.isLowercase) else { return false }
        // 40-char base64 AWS secret keys often contain `/` or `+`.
        if token.count == 40, token.contains(where: { $0 == "/" || $0 == "+" }),
           !token.contains("-"), !token.contains("_") {
            return entropy(token) >= 3.5
        }
        // Reject file paths and hyphen/underscore word identifiers.
        let parts = token.split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == "_" })
        if (parts.map(\.count).max() ?? 0) < 20 { return false }
        return entropy(token) >= 3.8
    }

    static func entropy(_ text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var counts: [Character: Int] = [:]
        for ch in text { counts[ch, default: 0] += 1 }
        let n = Double(text.count)
        return counts.values.reduce(0) { sum, c in
            let p = Double(c) / n
            return sum - p * log2(p)
        }
    }
}

/// Resolves a working folder to its canonical git repository root so linked worktrees share one project.
public enum ProjectRoot {
    /// Live filesystem resolution: refuses symlinked `.git` files, newlines, and unverified worktree `gitdir:` pointers.
    public static func resolve(for cwd: String) -> String {
        var dir = cwd
        while true {
            let git = (dir as NSString).appendingPathComponent(".git")
            var st = stat()
            if lstat(git, &st) == 0 {
                let kind = st.st_mode & S_IFMT
                if kind == S_IFDIR { return dir }
                if kind == S_IFREG,
                   let text = readSmallRegularFile(at: git)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let main = verifiedWorktreeMainRoot(gitFileContent: text, worktreeDir: dir, worktreeGitFile: git) {
                    return main
                }
                return dir
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent.isEmpty { return cwd }
            dir = parent
        }
    }

    /// Testable overload accepting custom filesystem closures.
    public static func resolve(
        for cwd: String,
        fileExists: (String) -> Bool,
        readFile: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }
    ) -> String {
        var dir = cwd
        while true {
            let git = (dir as NSString).appendingPathComponent(".git")
            if fileExists(git) {
                let marker = "/.git/worktrees/"
                if let text = readFile(git)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   text.hasPrefix("gitdir:") {
                    let rawTarget = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                    if !rawTarget.contains(where: { $0.isNewline || $0 == "\0" }),
                       let range = rawTarget.range(of: marker) {
                        let main = String(rawTarget[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                        if main.hasPrefix("/") { return main }
                    }
                }
                return dir
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent.isEmpty { return cwd }
            dir = parent
        }
    }

    private static func verifiedWorktreeMainRoot(
        gitFileContent text: String,
        worktreeDir: String,
        worktreeGitFile: String
    ) -> String? {
        guard text.hasPrefix("gitdir:") else { return nil }
        let raw = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, !raw.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        let gitDir = raw.hasPrefix("/")
            ? (raw as NSString).standardizingPath
            : ((worktreeDir as NSString).appendingPathComponent(raw) as NSString).standardizingPath
        let marker = "/.git/worktrees/"
        guard let range = gitDir.range(of: marker) else { return nil }
        let main = String(gitDir[..<range.lowerBound])
        guard main.hasPrefix("/"), !main.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        // Verify `<worktreeGitDir>/gitdir` points back to this worktree's `.git` file.
        let backPointerFile = (gitDir as NSString).appendingPathComponent("gitdir")
        guard let backRaw = readSmallRegularFile(at: backPointerFile)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !backRaw.isEmpty, !backRaw.contains(where: { $0.isNewline || $0 == "\0" }) else {
            return nil
        }
        let resolvedBack = backRaw.hasPrefix("/")
            ? (backRaw as NSString).standardizingPath
            : ((gitDir as NSString).appendingPathComponent(backRaw) as NSString).standardizingPath
        let expectedGit = canonicalPath(worktreeGitFile)
        let expectedDir = canonicalPath(worktreeDir)
        let actualBack = canonicalPath(resolvedBack)
        guard actualBack == expectedGit || actualBack == expectedDir else { return nil }
        return main
    }

    private static func readSmallRegularFile(at path: String, maxBytes: Int = 4096) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes) else { return nil }
        let count = Int(st.st_size)
        guard count > 0 else { return "" }
        var buf = [UInt8](repeating: 0, count: count)
        let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, count) }
        guard n >= 0 else { return nil }
        return String(decoding: buf.prefix(n), as: UTF8.self)
    }

    private static func canonicalPath(_ path: String) -> String {
        if let c = Darwin.realpath(path, nil) {
            defer { free(c) }
            return String(cString: c)
        }
        return (path as NSString).standardizingPath
    }
}
