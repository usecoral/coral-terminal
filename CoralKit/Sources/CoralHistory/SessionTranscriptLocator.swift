import CoralKit
import Darwin
import Foundation

/// Coding agents supported across Coral's transcript readers and memory engine, including `pi`.
public enum TranscriptAgent: String, Codable, Sendable, Hashable, CaseIterable {
    case claudeCode
    case codex
    case copilot
    case openCode
    case grok
    case antigravity
    case pi

    public init?(agentKind: AgentKind) {
        switch agentKind {
        case .claudeCode: self = .claudeCode
        case .codex: self = .codex
        case .copilot: self = .copilot
        case .openCode: self = .openCode
        case .grok: self = .grok
        case .antigravity: self = .antigravity
        case .unknown: return nil
        }
    }

    public var agentKind: AgentKind {
        switch self {
        case .claudeCode: .claudeCode
        case .codex: .codex
        case .copilot: .copilot
        case .openCode: .openCode
        case .grok: .grok
        case .antigravity: .antigravity
        case .pi: .unknown
        }
    }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .copilot: "Copilot"
        case .openCode: "OpenCode"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .pi: "pi"
        }
    }

    /// Short provenance tag written into memory `[source: <tag>/<sid>; added: ...]` brackets.
    public var sourceName: String {
        switch self {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .copilot: "copilot"
        case .openCode: "opencode"
        case .grok: "grok"
        case .antigravity: "antigravity"
        case .pi: "pi"
        }
    }

    /// Vendor or routing description shown on consent choices.
    public var companyName: String {
        switch self {
        case .claudeCode: "Anthropic"
        case .codex: "OpenAI"
        case .copilot: "GitHub"
        case .openCode: "Its model provider"
        case .grok: "xAI"
        case .antigravity: "Google"
        case .pi: "Its model provider"
        }
    }
}

/// One transcript file discovered on disk for history import or first-run learning.
public struct DiscoveredTranscript: Equatable, Sendable {
    public let url: URL
    public let agent: TranscriptAgent
    public let modifiedAt: Date
    public let size: Int64

    public init(url: URL, agent: TranscriptAgent, modifiedAt: Date, size: Int64) {
        self.url = url
        self.agent = agent
        self.modifiedAt = modifiedAt
        self.size = size
    }
}

/// Read-only locator for agent session transcript files on disk across Claude Code, Codex, Copilot,
/// OpenCode, Antigravity, Grok, and pi.
public struct SessionTranscriptLocator: Sendable {
    public var home: URL
    public var claudeConfigRoot: URL
    public var claudeProjectsRoot: URL
    public var codexHomeRoot: URL
    public var codexSessionsRoot: URL
    public var copilotRoot: URL
    public var antigravityRoot: URL
    public var piAgentRoot: URL
    public var piSessionsRoot: URL
    public var openCodeRoots: [URL]
    public var environment: [String: String]

    /// Native OpenCode SQLite database (`XDG_DATA_HOME/opencode/opencode.db` or `~/.local/share/opencode/opencode.db`).
    public var openCodeDatabaseURL: URL {
        if let xdg = Self.cleanPath(environment["XDG_DATA_HOME"], home: home), xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("opencode/opencode.db", isDirectory: false)
        }
        return home.appendingPathComponent(".local/share/opencode/opencode.db", isDirectory: false)
    }

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        openCodeRoots: [URL]? = nil
    ) {
        self.home = home
        self.environment = environment

        if let claudeDir = Self.cleanPath(environment["CLAUDE_CONFIG_DIR"], home: home), claudeDir.hasPrefix("/") {
            claudeConfigRoot = URL(fileURLWithPath: claudeDir, isDirectory: true)
        } else {
            claudeConfigRoot = home.appendingPathComponent(".claude", isDirectory: true)
        }
        claudeProjectsRoot = claudeConfigRoot.appendingPathComponent("projects", isDirectory: true)

        if let codexDir = Self.cleanPath(environment["CODEX_HOME"], home: home), codexDir.hasPrefix("/") {
            codexHomeRoot = URL(fileURLWithPath: codexDir, isDirectory: true)
        } else {
            codexHomeRoot = home.appendingPathComponent(".codex", isDirectory: true)
        }
        codexSessionsRoot = codexHomeRoot.appendingPathComponent("sessions", isDirectory: true)

        if let cpDir = Self.cleanPath(environment["COPILOT_HOME"], home: home), cpDir.hasPrefix("/") {
            copilotRoot = URL(fileURLWithPath: cpDir, isDirectory: true)
                .appendingPathComponent("session-state", isDirectory: true)
        } else {
            copilotRoot = home.appendingPathComponent(".copilot/session-state", isDirectory: true)
        }
        antigravityRoot = home.appendingPathComponent(".gemini/antigravity-cli/brain", isDirectory: true)

        piAgentRoot = Self.piAgentDirectory(environment: environment, home: home)
        piSessionsRoot = piAgentRoot.appendingPathComponent("sessions", isDirectory: true)

        if let openCodeRoots {
            self.openCodeRoots = openCodeRoots
        } else {
            let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
            if let tag = environment["CORAL_DEV_TAG"], Self.isValidDevTag(tag) {
                let devRoot = support
                    .appendingPathComponent("Coral Terminal Dev", isDirectory: true)
                    .appendingPathComponent(tag, isDirectory: true)
                self.openCodeRoots = [
                    devRoot.appendingPathComponent("guard/opencode", isDirectory: true),
                    devRoot.appendingPathComponent("opencode", isDirectory: true),
                ]
            } else {
                self.openCodeRoots = [
                    support.appendingPathComponent("Coral Terminal/guard/opencode", isDirectory: true),
                    support.appendingPathComponent("Coral Terminal/opencode", isDirectory: true),
                    support.appendingPathComponent("Coral/opencode", isDirectory: true),
                ]
            }
        }
    }

    /// Validates `CORAL_DEV_TAG` (`1...24` chars of `[a-z0-9-]`, starting with `[a-z0-9]`).
    public static func isValidDevTag(_ tag: String) -> Bool {
        guard let first = tag.unicodeScalars.first, tag.unicodeScalars.count <= 24 else { return false }
        func allowed(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("0"..."9").contains(c) }
        return allowed(first) && tag.unicodeScalars.allSatisfy { allowed($0) || $0 == "-" }
    }

    // MARK: - Single Session Lookup

    /// Safe session identifier check: prevents path traversal, control chars, or hidden-dot lookups.
    public static func isValidSessionID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, id != ".", id != ".." else { return false }
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    /// Resolves a session's transcript file by agent and session ID.
    public func file(agent: TranscriptAgent, id: String, folder: String? = nil, scan: Bool = true) -> URL? {
        switch agent {
        case .claudeCode: return claudeFile(id: id, folder: folder, scan: scan)
        case .codex: return codexFile(id: id)
        case .copilot: return copilotFile(id: id)
        case .openCode: return openCodeFile(id: id)
        case .antigravity: return antigravityFile(id: id)
        case .pi: return piFile(id: id, folder: folder, scan: scan)
        case .grok: return nil
        }
    }

    public func claudeFile(id: String, folder: String? = nil, scan: Bool = true) -> URL? {
        guard Self.isValidSessionID(id) else { return nil }
        if let folder, !folder.isEmpty {
            let candidate = claudeProjectsRoot
                .appendingPathComponent(Self.claudeProjectSlug(folder), isDirectory: true)
                .appendingPathComponent("\(id).jsonl", isDirectory: false)
            if Self.isRegularFile(candidate) { return candidate }
        }
        guard scan else { return nil }
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(
            at: claudeProjectsRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for project in projects {
            let values = try? project.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            let candidate = project.appendingPathComponent("\(id).jsonl", isDirectory: false)
            if Self.isRegularFile(candidate) { return candidate }
        }
        return nil
    }

    public func codexFile(id: String, days: Int = 60) -> URL? {
        guard Self.isValidSessionID(id) else { return nil }
        let suffix = "-\(id).jsonl"
        var seen = 0
        for year in Self.numericChildren(codexSessionsRoot, digits: 4) {
            for month in Self.numericChildren(year, digits: 2) {
                for day in Self.numericChildren(month, digits: 2) {
                    seen += 1
                    if seen > days { return nil }
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: day.path)) ?? []
                    for name in names.sorted(by: >) where name.hasPrefix("rollout-") && name.hasSuffix(suffix) {
                        let candidate = day.appendingPathComponent(name, isDirectory: false)
                        if Self.isRegularFile(candidate) { return candidate }
                    }
                }
            }
        }
        return nil
    }

    public func copilotFile(id: String) -> URL? {
        guard Self.isValidSessionID(id) else { return nil }
        let dirFile = copilotRoot
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent("events.jsonl", isDirectory: false)
        if Self.isRegularFile(dirFile) { return dirFile }
        let flatFile = copilotRoot.appendingPathComponent("\(id).jsonl", isDirectory: false)
        return Self.isRegularFile(flatFile) ? flatFile : nil
    }

    public func openCodeFile(id: String) -> URL? {
        guard Self.isValidSessionID(id) else { return nil }
        for root in openCodeRoots {
            let candidate = root.appendingPathComponent("\(id).jsonl", isDirectory: false)
            if Self.isRegularFile(candidate) { return candidate }
        }
        return nil
    }

    public func antigravityFile(id: String) -> URL? {
        guard Self.isValidSessionID(id) else { return nil }
        let candidate = antigravityRoot
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent(".system_generated/logs/transcript_full.jsonl", isDirectory: false)
        return Self.isRegularFile(candidate) ? candidate : nil
    }

    public func piFile(id: String, folder: String? = nil, scan: Bool = true) -> URL? {
        guard Self.isValidSessionID(id) else { return nil }
        let suffix = "_\(id).jsonl"
        func find(in dir: URL) -> URL? {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            guard let match = names.filter({ $0.hasSuffix(suffix) }).sorted().last else { return nil }
            let candidate = dir.appendingPathComponent(match, isDirectory: false)
            return Self.isRegularFile(candidate) ? candidate : nil
        }

        let roots = piSessionRoots()
        for root in roots {
            if root.flat {
                if let found = find(in: root.url) { return found }
                continue
            }
            if let folder, let own = Self.piFolderName(folder),
               let found = find(in: root.url.appendingPathComponent(own, isDirectory: true)) {
                return found
            }
            guard scan else { continue }
            let dirs = (try? FileManager.default.contentsOfDirectory(atPath: root.url.path)) ?? []
            for dir in dirs.sorted() where dir.hasPrefix("--") {
                if let found = find(in: root.url.appendingPathComponent(dir, isDirectory: true)) {
                    return found
                }
            }
        }
        return nil
    }

    // MARK: - Discovery Across History

    /// Lists transcript `.jsonl` files across `agents` modified at or after `cutoff` (nil = all), newest first.
    /// Excludes Claude Code `/subagents/` files and non-regular files/symlinks.
    public func recentFiles(
        agents: Set<TranscriptAgent> = [.claudeCode, .codex, .copilot, .openCode, .antigravity, .pi],
        cutoff: Date? = nil
    ) -> [DiscoveredTranscript] {
        var found: [DiscoveredTranscript] = []
        if agents.contains(.claudeCode) {
            let rootStd = claudeProjectsRoot.standardizedFileURL
            found += enumerateJSONL(under: claudeProjectsRoot, agent: .claudeCode, cutoff: cutoff) { url in
                !url.path.contains("/subagents/")
                    && url.deletingLastPathComponent().standardizedFileURL != rootStd
            }
        }
        if agents.contains(.codex) {
            found += enumerateJSONL(under: codexSessionsRoot, agent: .codex, cutoff: cutoff) { url in
                url.lastPathComponent.hasPrefix("rollout-")
            }
        }
        if agents.contains(.copilot) {
            found += enumerateJSONL(under: copilotRoot, agent: .copilot, cutoff: cutoff) { url in
                url.lastPathComponent == "events.jsonl" || url.deletingLastPathComponent().standardizedFileURL == copilotRoot.standardizedFileURL
            }
        }
        if agents.contains(.openCode) {
            var seenIDs = Set<String>()
            for root in openCodeRoots {
                for item in enumerateJSONL(under: root, agent: .openCode, cutoff: cutoff) {
                    if seenIDs.insert(item.url.lastPathComponent).inserted {
                        found.append(item)
                    }
                }
            }
        }
        if agents.contains(.antigravity) {
            found += enumerateAntigravity(cutoff: cutoff)
        }
        if agents.contains(.pi) {
            var seenPaths = Set<String>()
            for root in piSessionRoots() {
                for item in enumerateJSONL(under: root.url, agent: .pi, cutoff: cutoff) {
                    if seenPaths.insert(item.url.standardizedFileURL.path).inserted {
                        found.append(item)
                    }
                }
            }
        }
        return found.sorted {
            $0.modifiedAt != $1.modifiedAt ? $0.modifiedAt > $1.modifiedAt : $0.url.path < $1.url.path
        }
    }

    // MARK: - Path Naming Rules

    /// Claude Code project directory encoding: every non-ASCII-alphanumeric character becomes "-".
    public static func claudeProjectSlug(_ folder: String) -> String {
        String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// pi working-directory encoding: "/Users/x/app" -> "--Users-x-app--".
    public static func piFolderName(_ folder: String) -> String? {
        guard folder.hasPrefix("/") else { return nil }
        let inner = folder.dropFirst().map { "/\\:".contains($0) ? "-" : String($0) }.joined()
        return "--" + inner + "--"
    }

    // MARK: - pi Folder Helpers

    private struct PiRoot: Equatable {
        let url: URL
        let flat: Bool
    }

    public static func cleanPath(_ raw: String?, home: URL) -> String? {
        guard var raw, !raw.isEmpty, !raw.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
        if raw == "~" {
            raw = home.path
        } else if raw.hasPrefix("~/") {
            raw = home.path + raw.dropFirst()
        }
        return raw
    }

    private static func piAgentDirectory(environment: [String: String], home: URL) -> URL {
        if let dir = cleanPath(environment["PI_CODING_AGENT_DIR"], home: home), dir.hasPrefix("/") {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return home.appendingPathComponent(".pi/agent", isDirectory: true)
    }

    /// Resolves trusted user-level `pi` session directories only (never untrusted repo `.pi/settings.json`).
    private func piSessionRoots() -> [PiRoot] {
        var roots: [PiRoot] = []
        func add(_ url: URL, flat: Bool) {
            let std = url.standardizedFileURL
            if !roots.contains(where: { $0.url == std }) {
                roots.append(PiRoot(url: std, flat: flat))
            }
        }
        if let dir = Self.cleanPath(environment["PI_CODING_AGENT_SESSION_DIR"], home: home), dir.hasPrefix("/") {
            add(URL(fileURLWithPath: dir, isDirectory: true), flat: true)
        }
        let userSettings = piAgentRoot.appendingPathComponent("settings.json")
        if let dir = Self.cleanPath(Self.piSessionDir(in: userSettings, trustedBase: piAgentRoot), home: home),
           dir.hasPrefix("/") {
            add(URL(fileURLWithPath: dir, isDirectory: true), flat: true)
        }
        add(piSessionsRoot, flat: false)
        add(home.appendingPathComponent(".pi/agent/sessions", isDirectory: true), flat: false)
        return roots
    }

    /// Reads `sessionDir` only from a small regular file owned by the current user, without following symlinks.
    private static func piSessionDir(in file: URL, trustedBase: URL) -> String? {
        // Ensure `trustedBase` itself is not a symlink.
        var baseSt = stat()
        guard lstat(trustedBase.path, &baseSt) == 0, (baseSt.st_mode & S_IFMT) == S_IFDIR else { return nil }

        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid() || st.st_uid == 0,
              st.st_size >= 0,
              st.st_size <= 64 * 1024 else {
            return nil
        }
        let count = Int(st.st_size)
        guard count > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: count)
        let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, count) }
        guard n > 0,
              let obj = (try? JSONSerialization.jsonObject(with: Data(buf.prefix(n)))) as? [String: Any] else {
            return nil
        }
        return obj["sessionDir"] as? String
    }

    // MARK: - File Enumeration Helpers

    private func enumerateJSONL(
        under root: URL,
        agent: TranscriptAgent,
        cutoff: Date?,
        accept: (URL) -> Bool = { _ in true }
    ) -> [DiscoveredTranscript] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]
        ) else { return [] }
        var out: [DiscoveredTranscript] = []
        for case let url as URL in walk {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                walk.skipDescendants()
                continue
            }
            guard url.pathExtension == "jsonl",
                  accept(url),
                  Self.isRegularFile(url),
                  let mtime = values?.contentModificationDate,
                  cutoff.map({ mtime >= $0 }) ?? true else { continue }
            out.append(DiscoveredTranscript(
                url: url,
                agent: agent,
                modifiedAt: mtime,
                size: Int64(values?.fileSize ?? 0)
            ))
        }
        return out
    }

    private func enumerateAntigravity(cutoff: Date?) -> [DiscoveredTranscript] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(atPath: antigravityRoot.path) else { return [] }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var out: [DiscoveredTranscript] = []
        for id in dirs where Self.isValidSessionID(id) {
            let convDir = antigravityRoot.appendingPathComponent(id, isDirectory: true)
            var dirSt = stat()
            guard lstat(convDir.path, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else { continue }
            let file = convDir.appendingPathComponent(".system_generated/logs/transcript_full.jsonl", isDirectory: false)
            guard Self.isRegularFile(file),
                  let values = try? file.resourceValues(forKeys: keys),
                  let mtime = values.contentModificationDate,
                  cutoff.map({ mtime >= $0 }) ?? true else { continue }
            out.append(DiscoveredTranscript(
                url: file,
                agent: .antigravity,
                modifiedAt: mtime,
                size: Int64(values.fileSize ?? 0)
            ))
        }
        return out
    }

    /// Trusted user-home transcript root directories for `agent` (never repo-local folders).
    public func trustedRoots(for agent: TranscriptAgent) -> [URL] {
        switch agent {
        case .claudeCode: return [claudeProjectsRoot]
        case .codex: return [codexSessionsRoot]
        case .copilot: return [copilotRoot]
        case .openCode: return openCodeRoots
        case .antigravity: return [antigravityRoot]
        case .pi: return piSessionRoots().map(\.url)
        case .grok: return []
        }
    }

    /// Verifies `path` is a `.jsonl` transcript inside `trustedRoots(for: agent)` with no NUL/control bytes or symlink leaf.
    public func isTrustedTranscriptPath(_ path: String, for agent: TranscriptAgent) -> Bool {
        guard !path.isEmpty,
              path.hasPrefix("/"),
              path.hasSuffix(".jsonl"),
              !path.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else {
            return false
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains("..") else { return false }

        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_uid == getuid() || st.st_uid == 0 else {
                return false
            }
        } else if errno != ENOENT {
            return false
        }

        let fileURL = URL(fileURLWithPath: path, isDirectory: false)
        let parentCanon = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let candidateCanon = (parentCanon as NSString).appendingPathComponent(fileURL.lastPathComponent)

        for root in trustedRoots(for: agent) {
            var rootSt = stat()
            if lstat(root.path, &rootSt) == 0, (rootSt.st_mode & S_IFMT) == S_IFLNK {
                continue
            }
            let rootCanon = root.resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = rootCanon.hasSuffix("/") ? rootCanon : rootCanon + "/"
            if candidateCanon.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    /// True only when `url` is a regular file (never a symlink, FIFO, socket, or device) owned by the current user or root.
    public static func isRegularFile(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid() || st.st_uid == 0 else {
            return false
        }
        return true
    }

    private static func numericChildren(_ url: URL, digits: Int) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names
            .filter { $0.count == digits && $0.allSatisfy { $0.isASCII && $0.isNumber } }
            .sorted(by: >)
            .map { url.appendingPathComponent($0, isDirectory: true) }
    }
}
