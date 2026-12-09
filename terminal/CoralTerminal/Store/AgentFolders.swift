import Foundation

/// A folder an agent worked in, as the first launch lists it (empty state B).
struct AgentFolder: Hashable, Sendable {
    /// Absolute, links resolved.
    var path: String
    var agent: AgentKind
    var lastUsed: Date
}

/// The folders the person's agents worked in lately, read from their own history on this Mac (the first launch's
/// list, Figma "First launch · empty state", B, picked 2026-11-08). Only the folder each session ran in is read,
/// never a message: Claude Code writes it as `cwd` in a session's first lines (`~/.claude/projects/<folder>/*.jsonl`),
/// Codex in each session file's first line (`~/.codex/sessions/YYYY/MM/DD/*.jsonl`, `payload.cwd`). Nothing leaves
/// the Mac.
enum AgentFolders {
    /// Sessions older than this are left out.
    static let maxAge: TimeInterval = 30 * 24 * 3600
    /// The most folders listed.
    static let limit = 8
    /// The most bytes read from a Claude Code session looking for its folder, and from a Codex session's first line
    /// (which carries Codex's instructions too).
    static let claudeReadLimit = 256 * 1024
    static let codexReadLimit = 512 * 1024

    /// The most Codex sessions looked at, newest started first.
    static let codexSessions = 200
    /// The most Claude Code sessions tried per project folder when the newest names no folder.
    static let claudeTries = 3

    /// Newest first, one row per folder (its latest session decides the agent and the time), at most `limit`. Left
    /// out: the home folder and `/`; scratch places (`~/Library`, the temp folders); hidden folders under home
    /// (`~/.codex/worktrees`, a repo's `.claude/worktrees`), which are agents' throwaway copies; and folders that
    /// are gone. `environment` gives `CLAUDE_CONFIG_DIR` and `CODEX_HOME`.
    nonisolated static func scan(home: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
                                 now: Date = Date()) -> [AgentFolder] {
        var files = SessionFiles(home: home)
        if let dir = environment["CLAUDE_CONFIG_DIR"], dir.hasPrefix("/") {
            files.claudeRoot = URL(fileURLWithPath: dir).appending(path: "projects", directoryHint: .isDirectory)
        }
        files.codexRoot = AgentModelLists.codexHome(home: home, environment: environment)
            .appending(path: "sessions", directoryHint: .isDirectory)
        var latest: [String: AgentFolder] = [:]
        for found in claude(files.claudeRoot, now: now) + codex(files, now: now) {
            guard let path = usable(found.path, home: home) else { continue }
            if let seen = latest[path], seen.lastUsed >= found.lastUsed { continue }
            latest[path] = AgentFolder(path: path, agent: found.agent, lastUsed: found.lastUsed)
        }
        return latest.values.sorted { ($0.lastUsed, $1.path) > ($1.lastUsed, $0.path) }.prefix(limit).map { $0 }
    }

    /// The folder as a project would hold it, or nil when it isn't one to offer. A folder under Documents, Desktop,
    /// Downloads or `/Volumes` is taken as written, never looked up: touching it before the person asked would make
    /// macOS ask for access in Coral Terminal's name.
    nonisolated static func usable(_ path: String, home: URL) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let homePath = Worktrees.canonical(home.path)
        var written = URL(fileURLWithPath: path).standardized.path
        // Home as the history may spell it (a link, or /var for /private/var), put back to its resolved form.
        let spelled = URL(fileURLWithPath: home.path).standardized.path
        if spelled != homePath, written == spelled || written.hasPrefix(spelled + "/") {
            written = homePath + written.dropFirst(spelled.count)
        }
        let guarded = ["Documents", "Desktop", "Downloads"].map { homePath + "/" + $0 + "/" } + ["/Volumes/"]
        let untouched = guarded.contains { (written + "/").hasPrefix($0) }
        let canonical = untouched ? written : Worktrees.canonical(path)
        // A scratch place that holds the home folder itself (a test's temp home) doesn't count as scratch.
        let scratch = [homePath + "/Library/", "/private/tmp/", "/tmp/", "/private/var/folders/", "/var/folders/"]
        let isScratch = scratch.contains { (canonical + "/").hasPrefix($0) && !(homePath + "/").hasPrefix($0) }
        guard canonical != "/", canonical != homePath, !isScratch else { return nil }
        if canonical.hasPrefix(homePath + "/"),
           canonical.dropFirst(homePath.count + 1).split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            return nil
        }
        if untouched { return canonical }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &directory), directory.boolValue
        else { return nil }
        return canonical
    }

    /// Claude Code: for each project folder, the newest sessions within `maxAge` (up to `claudeTries`) until one names
    /// its folder.
    nonisolated static func claude(_ root: URL, now: Date) -> [AgentFolder] {
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var found: [AgentFolder] = []
        for folder in folders {
            for session in newestSessions(in: folder, now: now).prefix(claudeTries) {
                guard let cwd = claudeFolder(in: session.url) else { continue }
                found.append(AgentFolder(path: cwd, agent: .claudeCode, lastUsed: session.date))
                break
            }
        }
        return found
    }

    /// Codex: the `codexSessions` newest started sessions (`SessionFiles.newestCodex`, which stops walking once it
    /// has them) changed within `maxAge`, each with the `payload.cwd` of its first line. A session started earlier
    /// and resumed lately is missed; reading every older rollout to find it isn't worth a first launch's time.
    nonisolated static func codex(_ files: SessionFiles, now: Date) -> [AgentFolder] {
        files.newestCodex(codexSessions).compactMap { url in
            guard let date = modified(url), now.timeIntervalSince(date) <= maxAge,
                  let cwd = codexFolder(in: url) else { return nil }
            return AgentFolder(path: cwd, agent: .codex, lastUsed: date)
        }
    }

    /// The `.jsonl` files in `folder` changed within `maxAge`, newest first.
    nonisolated private static func newestSessions(in folder: URL, now: Date) -> [(url: URL, date: Date)] {
        guard let names = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return [] }
        return names.compactMap { url -> (url: URL, date: Date)? in
            guard url.pathExtension == "jsonl", let date = modified(url), now.timeIntervalSince(date) <= maxAge
            else { return nil }
            return (url, date)
        }.sorted { $0.date > $1.date }
    }

    nonisolated private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// The first `cwd` in a Claude Code session's first `claudeReadLimit` bytes.
    nonisolated static func claudeFolder(in url: URL) -> String? {
        var found: String?
        eachLine(of: url, limit: claudeReadLimit) { line in
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let cwd = object["cwd"] as? String, !cwd.isEmpty else { return true }
            found = cwd
            return false
        }
        return found
    }

    /// `payload.cwd` of a Codex session's first line (`session_meta`).
    nonisolated static func codexFolder(in url: URL) -> String? {
        var found: String?
        eachLine(of: url, limit: codexReadLimit) { line in
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               let payload = object["payload"] as? [String: Any], let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                found = cwd
            }
            return false
        }
        return found
    }

    /// Calls `line` with each whole line of the file, read in small chunks, until it returns false or `limit` bytes
    /// were read (a line still open at the limit is dropped).
    nonisolated private static func eachLine(of url: URL, limit: Int, _ line: (Data) -> Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        var pending = Data()
        var read = 0
        while read < limit, let chunk = try? handle.read(upToCount: min(16 * 1024, limit - read)), !chunk.isEmpty {
            read += chunk.count
            pending.append(chunk)
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let whole = pending[pending.startIndex..<newline]
                pending = pending[(newline + 1)...]
                if !whole.isEmpty, !line(Data(whole)) { return }
            }
        }
    }
}
