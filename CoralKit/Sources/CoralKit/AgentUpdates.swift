import Foundation

// Agent CLI updates, shared by Coral's Agents window and Coral Terminal's Updates button (Figma UP1–UP4): how to
// compare versions, which command updates a CLI where it lives, and where npm says what's out. Pure: nothing here
// runs a process or touches the network.

/// A semantic version: numeric core, optional prerelease. "0.162.0-alpha.17.2" sorts after "0.161.9" and
/// before "0.162.0".
public struct SemVer: Comparable, Equatable, Sendable {
    public let core: [Int]
    public let prerelease: [String]

    /// Parses the first version-looking token in `text` ("2.1.4 (Claude Code)", "codex-cli 0.137.0").
    public init?(_ text: String) {
        guard let token = Self.token(in: text) else { return nil }
        let parts = token.split(separator: "-", maxSplits: 1)
        core = parts[0].split(separator: ".").compactMap { Int($0) }
        prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
    }

    /// The first "1.2", "1.2.3" or "1.2.3-beta.1" in `text`, not glued to digits or dots before it.
    public static func token(in text: String) -> String? {
        let pattern = #"(?<![\d.])\d+\.\d+(?:\.\d+)?(?:-[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*)?"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    public static func < (a: SemVer, b: SemVer) -> Bool {
        for i in 0..<max(a.core.count, b.core.count) {
            let (x, y) = (i < a.core.count ? a.core[i] : 0, i < b.core.count ? b.core[i] : 0)
            if x != y { return x < y }
        }
        // Same core: a prerelease comes before the release.
        switch (a.prerelease.isEmpty, b.prerelease.isEmpty) {
        case (true, true), (true, false): return false
        case (false, true): return true
        case (false, false): break
        }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (m?, n?): return m < n
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }

    public static func == (a: SemVer, b: SemVer) -> Bool { !(a < b) && !(b < a) }
}

/// The command that updates a tool where it is installed.
public struct AgentUpdate: Equatable, Sendable {
    public enum Via: Equatable, Sendable { case brew, npm, native }
    public let via: Via
    public let command: String

    public init(via: Via, command: String) {
        self.via = via
        self.command = command
    }
}

public enum AgentUpdates {
    /// The npm package whose `latest` tag says what's out; nil for an agent Coral doesn't offer updates for.
    public static func npmPackage(_ kind: AgentKind) -> String? {
        switch kind {
        case .claudeCode: "@anthropic-ai/claude-code"
        case .codex: "@openai/codex"
        case .copilot: "@github/copilot"
        case .openCode: "opencode-ai"
        // `agy` isn't on npm: it updates itself (`agy update`).
        case .grok, .antigravity, .unknown: nil
        }
    }

    /// True when `latest` is a newer version than `installed`.
    public static func isNewer(_ latest: String, than installed: String) -> Bool {
        guard let have = SemVer(installed), let out = SemVer(latest) else { return false }
        return out > have
    }

    /// Picks the update command from where the executable really lives (`resolved`, symlinks followed):
    /// Homebrew's Cellar or Caskroom → `brew upgrade <name>`; an npm global (`/lib/node_modules/` or under
    /// `npmPrefix`) → `npm install -g <package>@latest`; Claude Code's native install → `claude update`.
    /// `brew` and `npm` next to the executable are used by path, so the same install is updated.
    /// nil anywhere else (bun, Volta, a hand-copied binary).
    public static func updateCommand(npmPackage: String?, isClaudeCode: Bool, executable: String, resolved: String,
                                     home: String, npmPrefix: String?, isExecutable: (String) -> Bool) -> AgentUpdate? {
        let folder = (executable as NSString).deletingLastPathComponent
        func sibling(_ name: String) -> String {
            let path = folder + "/" + name
            return isExecutable(path) ? shellQuote(path) : name
        }
        let parts = resolved.split(separator: "/").map(String.init)
        for root in ["Cellar", "Caskroom"] {
            if let i = parts.firstIndex(of: root), i + 1 < parts.count {
                return AgentUpdate(via: .brew, command: "\(sibling("brew")) upgrade \(shellWord(parts[i + 1]))")
            }
        }
        if let npmPackage {
            let prefix = npmPrefix.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
            if resolved.contains("/lib/node_modules/") || prefix.map(resolved.hasPrefix) == true {
                return AgentUpdate(via: .npm, command: "\(sibling("npm")) install -g \(npmPackage)@latest")
            }
        }
        if isClaudeCode, resolved.hasPrefix(home + "/.local/share/claude/") || resolved.hasPrefix(home + "/.claude/local/") {
            return AgentUpdate(via: .native, command: "\(shellQuote(executable)) update")
        }
        return nil
    }

    /// True when the npm prefix could matter: nothing else in `resolved` says how it was installed.
    public static func needsNpmPrefix(npmPackage: String?, isClaudeCode: Bool, resolved: String, home: String) -> Bool {
        npmPackage != nil && updateCommand(npmPackage: npmPackage, isClaudeCode: isClaudeCode, executable: resolved,
                                           resolved: resolved, home: home, npmPrefix: nil, isExecutable: { _ in false }) == nil
    }

    /// `https://registry.npmjs.org/@openai/codex/latest` (the scope's slash stays, as npm serves it).
    public static func registryURL(_ package: String) -> URL? {
        URL(string: "https://registry.npmjs.org/\(package)/latest")
    }

    /// The `version` field of a registry document, if it looks like a version.
    public static func parseLatest(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String, SemVer.token(in: version) == version else { return nil }
        return version
    }

    /// `name` as it is when it is plain (letters, digits, `._+@-`), else quoted: a formula name from a path.
    public static func shellWord(_ name: String) -> String {
        name.range(of: #"^[A-Za-z0-9._+@-]+$"#, options: .regularExpression) != nil ? name : shellQuote(name)
    }

    /// One shell word: `'it'\''s'`.
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
