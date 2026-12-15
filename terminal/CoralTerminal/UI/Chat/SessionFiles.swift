import Foundation
import TerminalKit

/// Finds agents' session files on this Mac, read only: Claude Code transcripts, Codex rollouts, and (T4.4) Copilot logs
/// and OpenCode transcripts. U shows the user's own newest sessions in the sample tabs with `-SampleRealSessions 1`
/// (Debug); a live tab (T5.1) finds its own by session id.
struct SessionFiles: Sendable {
    /// `~/.claude/projects`: one folder per project, `<session uuid>.jsonl` directly inside.
    var claudeRoot: URL
    /// `~/.codex/sessions`: `YYYY/MM/DD/rollout-*.jsonl`.
    var codexRoot: URL

    /// `~/.copilot/session-state`: `<session id>/events.jsonl`.
    var copilotRoot: URL
    /// Antigravity's conversations: `<id>/.system_generated/logs/transcript_full.jsonl`.
    var antigravityRoot: URL
    /// pi's sessions (`~/.pi/agent/sessions`): one folder per working folder (`--<path with "-">--`), each session
    /// `<time>_<session id>.jsonl` inside. pi may keep them elsewhere (`PiFolders`): `piEnvironment` says where.
    var piRoot: URL
    var home: URL
    /// pi's variables; nil reads them when a file is looked up, so one read after the login shell answered counts.
    var piEnvironment: [String: String]?
    /// Where Coral's OpenCode plugin writes `<session id>.jsonl`: this app's own folder (its hooks), then Coral
    /// Island's (when Coral Island's hooks run OpenCode instead).
    var openCodeRoots: [URL]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         openCodeRoots: [URL] = SessionFiles.defaultOpenCodeRoots, piEnvironment: [String: String]? = nil) {
        self.home = home
        self.piEnvironment = piEnvironment
        claudeRoot = home.appending(path: ".claude/projects", directoryHint: .isDirectory)
        codexRoot = home.appending(path: ".codex/sessions", directoryHint: .isDirectory)
        copilotRoot = home.appending(path: ".copilot/session-state", directoryHint: .isDirectory)
        antigravityRoot = home.appending(path: ".gemini/antigravity-cli/brain", directoryHint: .isDirectory)
        piRoot = home.appending(path: ".pi/agent/sessions", directoryHint: .isDirectory)
        self.openCodeRoots = openCodeRoots
    }

    static var defaultOpenCodeRoots: [URL] {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return [AgentGuard.appSupportFolder.appending(path: "opencode", directoryHint: .isDirectory),
                support.appending(path: "Coral/opencode", directoryHint: .isDirectory)]
    }

    /// The `count` newest Claude Code transcripts, newest first by modification date. Only files directly in a
    /// project folder: a session's `subagents/` folder holds its subagents, not sessions.
    func newestClaude(_ count: Int) -> [URL] {
        guard count > 0 else { return [] }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let projects = try? fm.contentsOfDirectory(at: claudeRoot, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles]) else { return [] }
        var found: [(url: URL, date: Date)] = []
        for project in projects where (try? project.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            guard let files = try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                found.append((file, values.contentModificationDate ?? .distantPast))
            }
        }
        found.sort { $0.date != $1.date ? $0.date > $1.date : $0.url.path < $1.url.path }
        return found.prefix(count).map(\.url)
    }

    /// The `count` newest Codex rollouts, newest first. Walks year, month and day folders from the newest and
    /// stops once it has enough, so years of history cost a few directory reads.
    func newestCodex(_ count: Int) -> [URL] {
        guard count > 0 else { return [] }
        var out: [URL] = []
        for year in Self.children(codexRoot, digits: 4) {
            for month in Self.children(year, digits: 2) {
                for day in Self.children(month, digits: 2) {
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: day.path)) ?? []
                    // "rollout-2026-10-11T09-20-04-<id>.jsonl": the name sorts by start time.
                    let rollouts = names.filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") }.sorted(by: >)
                    for name in rollouts {
                        let url = day.appending(path: name, directoryHint: .notDirectory)
                        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                        out.append(url)
                        if out.count == count { return out }
                    }
                }
            }
        }
        return out
    }

    /// T5.1: a live Claude Code tab's transcript, `<project>/<id>.jsonl` directly in a project folder (never a
    /// subagent's file). nil until Claude Code writes it (at the first message) or for an id that can't name a file.
    /// Looks first in the folder Claude Code names after `folder` (where it runs), then, if `scan`, in every
    /// project folder: a folder reached through a link can be named after where the link leads.
    func claudeFile(id: String, folder: String? = nil, scan: Bool = true) -> URL? {
        guard AgentSessionEvent.isValidID(id) else { return nil }
        if let folder {
            let file = claudeRoot.appending(path: Self.claudeProject(folder), directoryHint: .isDirectory)
                .appending(path: "\(id).jsonl", directoryHint: .notDirectory)
            if Self.isRegularFile(file) { return file }
        }
        guard scan else { return nil }
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: claudeRoot, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles]) else { return nil }
        for project in projects where (try? project.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let file = project.appending(path: "\(id).jsonl", directoryHint: .notDirectory)
            if Self.isRegularFile(file) { return file }
        }
        return nil
    }

    /// The project folder name Claude Code gives a working folder: every character but an ASCII letter or digit
    /// becomes "-" ("/Users/x/my.app" is "-Users-x-my-app").
    static func claudeProject(_ folder: String) -> String {
        String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// T5.1: a live Codex tab's rollout, `rollout-<start>-<id>.jsonl`, looked for in the `days` newest day folders.
    func codexFile(id: String, days: Int = 60) -> URL? {
        guard AgentSessionEvent.isValidID(id) else { return nil }
        let suffix = "-\(id).jsonl"
        var seen = 0
        for year in Self.children(codexRoot, digits: 4) {
            for month in Self.children(year, digits: 2) {
                for day in Self.children(month, digits: 2) {
                    seen += 1
                    if seen > days { return nil }
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: day.path)) ?? []
                    for name in names.sorted(by: >) where name.hasPrefix("rollout-") && name.hasSuffix(suffix) {
                        let url = day.appending(path: name, directoryHint: .notDirectory)
                        if Self.isRegularFile(url) { return url }
                    }
                }
            }
        }
        return nil
    }

    /// T4.4: a Copilot session's log, `<id>/events.jsonl`. nil until Copilot writes it or for an id that can't name a file.
    func copilotFile(id: String) -> URL? {
        guard AgentSessionEvent.isValidID(id) else { return nil }
        let file = copilotRoot.appending(path: id, directoryHint: .isDirectory)
            .appending(path: "events.jsonl", directoryHint: .notDirectory)
        return Self.isRegularFile(file) ? file : nil
    }

    /// T4.4: an OpenCode session's transcript as Coral's plugin writes it, `<id>.jsonl`, in the first folder that has it.
    func openCodeFile(id: String) -> URL? {
        guard AgentSessionEvent.isValidID(id) else { return nil }
        return openCodeRoots.lazy.map { $0.appending(path: "\(id).jsonl", directoryHint: .notDirectory) }
            .first(where: Self.isRegularFile)
    }

    /// An Antigravity conversation's transcript, by its conversation id.
    func antigravityFile(id: String) -> URL? {
        guard AgentSessionEvent.isValidID(id) else { return nil }
        let file = antigravityRoot.appending(path: id, directoryHint: .isDirectory)
            .appending(path: ".system_generated/logs/transcript_full.jsonl", directoryHint: .notDirectory)
        return Self.isRegularFile(file) ? file : nil
    }

    /// A pi session's file, by its id: in each place pi may keep it (`PiFolders.sessionRoots`), its own override
    /// first; in the folder-per-folder layout, its folder's own sessions folder first (pi names it after the folder,
    /// with "/", "\\" and ":" as "-"), and with `scan`, any of them. Only names ending "_<id>.jsonl", and only files.
    func piFile(id: String, folder: String?, scan: Bool = true) -> URL? {
        guard AgentSessionEvent.isValidID(id) else { return nil }
        let suffix = "_\(id).jsonl"
        func find(in dir: URL) -> URL? {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            return names.filter { $0.hasSuffix(suffix) }.sorted().last
                .map { dir.appending(path: $0, directoryHint: .notDirectory) }
                .flatMap { Self.isRegularFile($0) ? $0 : nil }
        }
        var roots = PiFolders.sessionRoots(folder: folder, environment: piEnvironment ?? PiFolders.environment(), home: home)
        if !roots.contains(where: { $0.url == piRoot.standardizedFileURL }) { roots.append(.init(url: piRoot, flat: false)) }
        for root in roots {
            if root.flat {
                if let file = find(in: root.url) { return file }
                continue
            }
            if let folder, let own = Self.piFolderName(folder),
               let file = find(in: root.url.appending(path: own, directoryHint: .isDirectory)) { return file }
            guard scan else { continue }
            let dirs = (try? FileManager.default.contentsOfDirectory(atPath: root.url.path)) ?? []
            for dir in dirs.sorted() where dir.hasPrefix("--") {
                if let file = find(in: root.url.appending(path: dir, directoryHint: .isDirectory)) { return file }
            }
        }
        return nil
    }

    /// pi's name for a working folder's sessions folder: "/Users/x/app" is "--Users-x-app--". Nil for a relative one.
    static func piFolderName(_ folder: String) -> String? {
        guard folder.hasPrefix("/") else { return nil }
        let inner = folder.dropFirst().map { "/\\:".contains($0) ? "-" : String($0) }.joined()
        return "--" + inner + "--"
    }

    /// Any agent's session file by its id; nil for a shell.
    func file(kind: AgentKind, id: String, folder: String?, scan: Bool = true) -> URL? {
        switch kind {
        case .claudeCode: claudeFile(id: id, folder: folder, scan: scan)
        case .codex: codexFile(id: id)
        case .copilot: copilotFile(id: id)
        case .openCode: openCodeFile(id: id)
        case .antigravity: antigravityFile(id: id)
        case .pi: piFile(id: id, folder: folder)
        case .shell: nil
        }
    }

    /// A regular file itself, not a folder or a link to one.
    private static func isRegularFile(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular
    }

    /// Sub-folders named by `digits` digits, newest (largest) first.
    private static func children(_ url: URL, digits: Int) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.filter { $0.count == digits && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
            .sorted(by: >)
            .map { url.appending(path: $0, directoryHint: .isDirectory) }
    }

    /// Which file each sample tab shows: the n-th Claude Code tab (in `tabs` order) gets the n-th newest Claude
    /// Code file, the same for Codex. Other agents and shells get none.
    static func assign(_ tabs: [(id: String, kind: AgentKind)], claude: [URL], codex: [URL]) -> [String: URL] {
        var out: [String: URL] = [:]
        var c = 0, x = 0
        for tab in tabs {
            switch tab.kind {
            case .claudeCode:
                if c < claude.count { out[tab.id] = claude[c] }
                c += 1
            case .codex:
                if x < codex.count { out[tab.id] = codex[x] }
                x += 1
            default:
                break
            }
        }
        return out
    }
}

/// T5.1: one live tab's look for its own file, run again on each refresh until it finds one (every 2 s, and on each
/// state change). Kept cheap for an idle tab: Claude Code's own project folder each time and the scan of every
/// folder at most once per `scanEvery`; Codex's 60 newest day folders the first time, then the 2 newest (a new
/// session's rollout lands in today's).
final class LiveLookup: @unchecked Sendable {
    static let scanEvery: TimeInterval = 20
    static let firstCodexDays = 60
    static let laterCodexDays = 2

    let files: SessionFiles
    let kind: AgentKind
    let id: String
    let folder: String?
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var lastScan: Date?
    private var looked = false

    /// T4.4: Copilot and OpenCode files are looked for too. Chat and the turn watch follow Claude Code and Codex only.
    let allKinds: Bool

    init(files: SessionFiles, kind: AgentKind, id: String, folder: String?, allKinds: Bool = false) {
        self.files = files
        self.kind = kind
        self.id = id
        self.folder = folder
        self.allKinds = allKinds
    }

    func find(now: Date = Date()) -> URL? {
        if kind == .codex {
            let first = lock.withLock { () -> Bool in
                defer { looked = true }
                return !looked
            }
            return files.codexFile(id: id, days: first ? Self.firstCodexDays : Self.laterCodexDays)
        }
        if allKinds, kind != .claudeCode, kind != .pi { return files.file(kind: kind, id: id, folder: folder) }
        let scan = lock.withLock { () -> Bool in
            if let lastScan, now.timeIntervalSince(lastScan) < Self.scanEvery { return false }
            lastScan = now
            return true
        }
        // pi writes its file only at the first prompt: between scans, only its own folder's sessions are looked in.
        if kind == .pi { return files.piFile(id: id, folder: folder, scan: scan) }
        return files.claudeFile(id: id, folder: folder, scan: scan)
    }
}
