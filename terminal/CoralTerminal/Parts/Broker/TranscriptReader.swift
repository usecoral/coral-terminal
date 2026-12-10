import AppKit
import CoralHistory
import CoralKit
import CoralParts
import Darwin
import Foundation
import TerminalKit

/// One agent tab as a conversation read sees it: its id, its project, its agent, and the session it runs.
struct TranscriptTab: Equatable, Sendable {
    let id: String
    let project: String
    let kind: AgentKind
    /// The agent's own session id; nil until it is known (a tab just started).
    let session: String?
    let folder: String?
    let working: Bool
}

/// One window's view of one project's agent tabs, and its open tab.
struct TranscriptListing {
    var tabs: [TranscriptTab]
    var open: (id: String, project: String)?
}

/// Where a read gets the project's live agent tabs. The app's reads the window that holds the copy (`live`); tests
/// hand in their own. Only the asked project's tabs are ever listed.
struct TranscriptSource {
    var listing: @MainActor (_ window: AnyHashable?, _ project: String) -> TranscriptListing?
}

/// One session a mod may be handed: a live tab's or a past one of the project, by the agent's own id.
struct TranscriptSession: Equatable, Sendable {
    let id: String
    let kind: AgentKind
    let path: String
    /// The live tab that runs it, when one does.
    var tab: String?
    var working = false
    var modified: Date?
    var size = 0
}

/// A project as a session read holds to it: its real folder, the names it goes by, and the projects inside it that are
/// their own (a session there is theirs alone).
struct ProjectScope: Equatable, Sendable {
    struct Nested: Equatable, Sendable {
        let real: String
        let aliases: [String]
    }

    let root: String
    /// The real folder and the folder as Coral names it, standardized (never resolved through today's links).
    let aliases: [String]
    let nested: [Nested]

    init(root: String, aliases: [String] = [], nested: [Nested] = []) {
        self.root = root
        self.aliases = Array(Set([root] + aliases)).sorted()
        self.nested = nested
    }

    /// Whether a folder a session or a tab names is this project's: as written (standardized, not resolved) it is the
    /// project's folder or inside it under one of its names; where it exists today, its real path is inside the real
    /// folder too; and it is in no other project inside this one.
    nonisolated func owns(_ folder: String) -> Bool {
        guard folder.hasPrefix("/"), !folder.utf8.contains(0) else { return false }
        let written = Self.lexical(folder)
        guard aliases.contains(where: { RealPath.isInside(written, $0) }) else { return false }
        let real = Self.resolved(written)
        if let real, !RealPath.isInside(real, root) { return false }
        for other in nested {
            if other.aliases.contains(where: { RealPath.isInside(written, $0) }) { return false }
            if let real, RealPath.isInside(real, other.real) { return false }
        }
        return true
    }
}

extension ProjectScope {
    /// The real path of the deepest part of `path` that exists today, with the rest put back as written: a link inside
    /// the project that leads out is judged where it leads, even below it in a folder that is gone.
    /// `path` with `.`, `..` and repeated slashes taken out by its words alone: no link is read, and nothing else is
    /// changed (Foundation's `standardizingPath` also drops `/private`, which is a real folder here).
    nonisolated static func lexical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    nonisolated static func resolved(_ path: String) -> String? {
        var head = path
        var rest: [String] = []
        while head != "/", !head.isEmpty {
            if let real = RealPath.of(head) { return rest.isEmpty ? real : real + "/" + rest.reversed().joined(separator: "/") }
            rest.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
        return nil
    }
}

/// A session file opened as itself: never through a link at its last part, only a regular file with one name (a hard
/// link could make any file look like a transcript).
enum SafeFile {
    struct Stamp: Equatable, Sendable {
        let size: Int
        let modified: Date
    }

    private static func open(_ path: String) -> (fd: Int32, stamp: Stamp)? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else {
            close(fd)
            return nil
        }
        let modified = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        return (fd, Stamp(size: Int(st.st_size), modified: modified))
    }

    private static func read(_ fd: Int32, at offset: Int, count: Int) -> Data {
        var data = Data(count: max(0, count))
        var done = 0
        data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while done < count {
                let n = pread(fd, base + done, count - done, off_t(offset + done))
                if n <= 0 { break }
                done += n
            }
        }
        return data.prefix(done)
    }

    /// The file's size and date, when it is a file this reads.
    static func stamp(_ path: String) -> Stamp? {
        guard let opened = open(path) else { return nil }
        close(opened.fd)
        return opened.stamp
    }

    /// The first `count` bytes.
    static func head(_ path: String, _ count: Int) -> Data? {
        guard let opened = open(path) else { return nil }
        defer { close(opened.fd) }
        return read(opened.fd, at: 0, count: min(count, opened.stamp.size))
    }

    /// The last `count` bytes from a line's start, and whether the read began past the file's start.
    static func tail(_ path: String, _ count: Int) -> (data: Data, cut: Bool)? {
        guard let opened = open(path) else { return nil }
        defer { close(opened.fd) }
        let size = opened.stamp.size
        let start = max(0, size - count)
        var data = read(opened.fd, at: start, count: size - start)
        if start > 0 {
            guard let newline = data.firstIndex(of: 0x0A) else { return (Data(), true) }
            data = Data(data[data.index(after: newline)...])
        }
        return (data, start > 0)
    }

    /// A real folder, not a link to one.
    static func isFolder(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    /// A regular file, not a link to one.
    static func isFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG
    }
}

/// K8 · agents' transcripts and usage for mods (docs/39 section 14): the conversations and token use of the granted
/// project's agents, read from the files Coral already reads for Chat, the hover card and the context meter. Never a
/// login token, never a credentials file, never another project's session.
///
/// `admit` checks, in the app, before anything is read: the mod declares the power (`transcripts`, or `usage` for token
/// use only), there is a power log, it has the person's yes in the project (`hasYes`: also no while paused, off or
/// Don't allow), and the project's folder is no root Lane E refuses (the home folder, `~/Library`, a system folder).
/// A session is the project's only when its own file says it ran there (`ProjectScope.owns`), a live tab's too: its
/// folder and its file's recorded working folder are inside the project's, and inside no other project nested in it.
/// Text only: prompts, replies, each tool step's one line with secret shapes masked (never its output), turn ends; no
/// picture's bytes, no subagent's file, no `!` shell output. Every read is in the power log with counts and sizes; a
/// search's words are logged as their length only. Files are opened without following links, one name only.
@MainActor
final class TranscriptReader {
    /// What a data entry reads: the project's agent tabs, the window's open tab, or one tab by its id.
    enum Which: Equatable, Sendable {
        case agents, open
        case tab(String)

        init?(_ field: String) {
            switch field {
            case "agents": self = .agents
            case "open": self = .open
            default:
                guard field.count == 36, UUID(uuidString: field) != nil else { return nil }
                self = .tab(field)
            }
        }

        var name: String {
            switch self {
            case .agents: "agents"
            case .open: "open"
            case .tab: "a tab"
            }
        }
    }

    struct Limits {
        /// Tabs one data read looks at.
        var tabs = 16
        /// Entries a data entry may ask for per tab, and a `readSession` per call.
        var entries = 1...100
        var pageEntries = 1...200
        /// Sessions `listSessions` hands over at most, and a search looks in.
        var sessions = 1...100
        var searchSessions = 50
        var hits = 1...50
        /// A search's words, in characters.
        var query = 2...200
        /// One entry's text is cut here (characters); one entry lists this many steps.
        var entryText = 4_000
        var steps = 30
        /// What one tab's value may take in a view's data, and one answer, as JSON.
        var tabBytes = 64 * 1024
        var answerBytes = ModFileRules.resultBytes
        /// How much of a session file's end a conversation is read from, and its token use.
        var tailBytes = 8 << 20
        var usageBytes = 16 << 20
        /// How much of a file's start is read first to find its folder (more only while no whole line names it).
        var headBytes = 256 << 10
        /// A search reads at most this much of all the files together.
        var searchBytes = 64 << 20
        /// Every read of every mod together, in a minute: what is past it waits.
        var bytesPerMinute = 512 << 20
        /// Past sessions whose head is read for a listing, newest first: Claude Code's and Codex's each their own.
        var claudeScanned = 300
        var codexScanned = 200
        /// Files looked at (by name and date only) before the newest are picked.
        var candidates = 5_000
        /// Codex day folders looked in.
        var codexDays = 60
        /// Acts one mod may have at once and in a minute; searches among them.
        var atOnce = 2
        var perMinute = 30
        var searchesPerMinute = 6
        /// A data entry's read's line in the power log comes at once; the reads after it are counted and written as one
        /// line at most this many seconds later.
        var quiet: Double = 60
    }

    enum Words {
        static let noPower = "the mod has no \"transcripts\" under powers.reads"
        static let noUsagePower = "the mod has no \"usage\" or \"transcripts\" under powers.reads"
        static let noYes = "the mod has no yes for this project"
        static let noFolder = "the project's folder is gone"
        static let noLog = "nothing keeps the power log here"
        static let otherProject = "another project's tab"
        static let notInProject = "not a tab of this project"
        static let notAgent = "not an agent's tab"
        static let noSession = "no conversation yet"
        static let unknownSession = "no session of this project has this id"
        static let unknownEntry = "no entry with this id in what Coral reads of this session"
        static let busy = "too many reads just now; it reads again soon"
        static let gone = "the yes for this project was taken back"
    }

    var source: TranscriptSource
    var limits = Limits()
    /// Where agents keep their session files. Tests point it at a temp home.
    var files = SessionFiles()
    var hasYes: @MainActor (_ mod: String, _ project: String) -> Bool = { _, _ in false }
    /// A project's real folder by its id, the folder as Coral names it, every project's folder, and the home folder.
    var projectRoot: @MainActor (_ project: String) -> String? = { _ in nil }
    var projectFolder: @MainActor (_ project: String) -> String? = { _ in nil }
    var projectFolders: @MainActor () -> [String] = { [] }
    var home: @MainActor () -> String = { RealPath.of(NSHomeDirectory()) ?? NSHomeDirectory() }
    var store: @MainActor () -> ModPowerStore? = { nil }
    /// The broker, for refusals that count toward the pause.
    var broker: @MainActor () -> PartBroker? = { nil }
    var now: () -> Date = { Date() }
    var sleep: @MainActor (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    private var inFlight: [String: Int] = [:]
    private var startedAt: [String: [Date]] = [:]
    private var searchedAt: [String: [Date]] = [:]
    /// Bytes read by every mod together, by when.
    private var spent: [(at: Date, bytes: Int)] = []
    /// Each live session's look for its file, by kind, id and folder: Claude Code's scan of every folder at most once
    /// per `LiveLookup.scanEvery`, Codex's two newest days after the first look.
    private var lookups: [String: LiveLookup] = [:]
    /// Live files whose recorded folder was read, by path: whether it is the project's root's.
    private var verified: [String: String] = [:]
    /// The past sessions of a project, by its real folder, for a few seconds: one listing serves the calls after it.
    private var pastCache: [String: (at: Date, scope: ProjectScope, sessions: [TranscriptSession])] = [:]
    private struct Pending {
        var since: Date
        var reads = 0
        var tabs = 0
        var bytes = 0
        let mod: String
        let power: String
        let summary: String
    }
    private var pending: [String: Pending] = [:]
    private var timer: Task<Void, Never>?
    private var refusedAt: [String: Date] = [:]
    private var quitObserver: NSObjectProtocol?

    init(source: TranscriptSource = .live) {
        self.source = source
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    isolated deinit {
        timer?.cancel()
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    }

    // MARK: Each manager's reader

    private static var readers: [ObjectIdentifier: TranscriptReader] = [:]

    static func register(_ manager: PartsManager) {
        let reader = TranscriptReader()
        reader.hasYes = { [weak manager] mod, project in manager?.hasYes(mod, project: project) ?? false }
        reader.store = { [weak manager] in manager?.broker?.store }
        reader.broker = { [weak manager] in manager?.broker }
        reader.projectRoot = { [weak manager] project in manager?.projectFolder?(project).flatMap(RealPath.of) }
        reader.projectFolder = { [weak manager] project in manager?.projectFolder?(project) }
        reader.projectFolders = { [weak manager] in manager?.broker?.projectFolders() ?? [] }
        reader.home = { [weak manager] in
            let home = manager?.broker?.home ?? NSHomeDirectory()
            return RealPath.of(home) ?? home
        }
        readers[ObjectIdentifier(manager)] = reader
    }

    static func of(_ manager: PartsManager) -> TranscriptReader? { readers[ObjectIdentifier(manager)] }

    // MARK: Admitting

    /// The power a read needs: the conversations, or their token use alone.
    enum Power: String {
        case transcripts, usage

        var log: String { "reads.\(rawValue)" }

        func declared(in powers: PartPowers) -> Bool {
            powers.reads.contains("transcripts") || (self == .usage && powers.reads.contains("usage"))
        }
    }

    /// Why the mod may not read this project's conversations (or usage) now, if it may not.
    func admit(_ manifest: PartManifest, project: String, place: String, power: Power = .transcripts) -> String? {
        let reason: String?
        if !power.declared(in: manifest.powers) {
            reason = power == .usage ? Words.noUsagePower : Words.noPower
        } else if store() == nil {
            reason = Words.noLog
        } else if !hasYes(manifest.id, project) {
            reason = Words.noYes
        } else if let root = projectRoot(project) {
            reason = ModFileRules.rootRefusal(root, home: home())
        } else {
            reason = Words.noFolder
        }
        if let reason { refused(manifest.id, power: power, place: place, reason) }
        return reason
    }

    /// Whether the mod still has its yes here and isn't paused: checked again before an answer goes, and between files.
    func stillAllowed(_ mod: String, project: String) -> Bool {
        hasYes(mod, project) && !(broker()?.paused.contains(mod) ?? false)
    }

    /// The project as reads hold to it; nil when its folder is gone.
    func scope(_ project: String) -> ProjectScope? {
        guard let root = projectRoot(project) else { return nil }
        let standard = ProjectScope.lexical
        var aliases = [root]
        if let given = projectFolder(project), given.hasPrefix("/") { aliases.append(standard(given)) }
        var nested: [ProjectScope.Nested] = []
        for folder in projectFolders() where folder.hasPrefix("/") {
            guard let real = RealPath.of(folder), real != root, RealPath.isInside(real, root) else { continue }
            nested.append(.init(real: real, aliases: Array(Set([real, standard(folder)])).sorted()))
        }
        return ProjectScope(root: root, aliases: aliases, nested: nested)
    }

    /// Whether every mod together may read about `bytes` more now; counted when it may.
    func spend(_ bytes: Int) -> Bool {
        let time = now()
        spent.removeAll { time.timeIntervalSince($0.at) >= 60 }
        guard spent.reduce(0, { $0 + $1.bytes }) < limits.bytesPerMinute else { return false }
        spent.append((time, bytes))
        return true
    }

    /// Runs `work` off the main thread; cancelling the caller cancels it (each file loop checks).
    nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let task = Task.detached(priority: .utility, operation: work)
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: Data entries

    /// The tabs one data entry reads, in the window that holds the copy, held to the project; and the errors for the
    /// ones it may not. Nil for a copy no window holds.
    func tabs(project: String, window: AnyHashable?, which: Which) -> (tabs: [TranscriptTab], errors: [String: JSONValue])? {
        guard let listing = source.listing(window, project) else { return nil }
        let own = listing.tabs.filter { $0.project == project }
        var errors: [String: JSONValue] = [:]
        var tabs: [TranscriptTab] = []
        switch which {
        case .agents: tabs = own
        case .open:
            if let open = listing.open {
                if open.project == project, let tab = own.first(where: { $0.id == open.id }) { tabs = [tab] } else if open.project != project {
                    errors["open"] = Self.error(Words.otherProject)
                } else {
                    errors[open.id] = Self.error(Words.notAgent)
                }
            }
        case .tab(let id):
            if let tab = own.first(where: { $0.id == id }) { tabs = [tab] } else { errors[id] = Self.error(Words.notInProject) }
        }
        return (Array(tabs.prefix(limits.tabs)), errors)
    }

    /// Each live tab's session, when it is the project's: the tab's folder is inside the project, its file is found (a
    /// file not there yet is looked for again as `LiveLookup` allows), and the folder the file itself records is inside
    /// the project too. A tab whose file names no folder yet gets nothing.
    func sessions(of tabs: [TranscriptTab], scope: ProjectScope) async -> [String: TranscriptSession] {
        var keys = Set<String>()
        let wanted = tabs.compactMap { tab -> (TranscriptTab, String, LiveLookup)? in
            guard let id = tab.session, let folder = tab.folder, scope.owns(folder) else { return nil }
            let key = [tab.kind.rawValue, id, folder].joined(separator: "\u{0}")
            let lookup = lookups[key] ?? LiveLookup(files: files, kind: tab.kind, id: id, folder: folder, allKinds: true)
            lookups[key] = lookup
            keys.insert(key)
            return (tab, id, lookup)
        }
        if lookups.count > 512 { lookups = lookups.filter { keys.contains($0.key) } }
        let known = verified
        let headBytes = limits.headBytes
        let located = await Self.offMain { () -> [(tab: String, session: TranscriptSession, cwd: String?)] in
            wanted.compactMap { tab, id, lookup in
                guard !Task.isCancelled, let path = lookup.find()?.path, let stamp = SafeFile.stamp(path) else { return nil }
                var cwd = known[path]
                if cwd == nil { cwd = SessionHead.read(maxBytes: headBytes) { SafeFile.head(path, $0) }?.cwd }
                let session = TranscriptSession(id: id, kind: tab.kind, path: path, tab: tab.id, working: tab.working, modified: stamp.modified,
                                                size: stamp.size)
                return (tab.id, session, cwd)
            }
        }
        var out: [String: TranscriptSession] = [:]
        for item in located {
            guard let cwd = item.cwd else { continue }
            verified[item.session.path] = cwd
            if scope.owns(cwd) { out[item.tab] = item.session }
        }
        if verified.count > 1024 { verified = [:] }
        return out
    }

    /// What a file gave last, by what was asked of it: read again only when the file changed (its size or its date) or
    /// the tab's work started or stopped. Data entries read every few seconds; most of the time nothing moved.
    struct Stamp: Equatable, Sendable {
        let file: SafeFile.Stamp
        let working: Bool
    }
    private var cache: [String: (stamp: Stamp, value: JSONValue)] = [:]

    /// One data entry's read of its tabs' conversations: the last `entries` of each, off the main thread.
    func readConversations(mod: String, project: String, place: String, window: AnyHashable?, which: Which, entries asked: Int) async -> [String: JSONValue]? {
        let limits = limits
        let entries = min(max(asked, limits.entries.lowerBound), limits.entries.upperBound)
        // The count asked is in the cache's key: two entries of other sizes never share a value.
        guard let out = await read(project: project, window: window, which: which, kind: "t\(entries)", cap: limits.tailBytes,
                                   { Self.conversation($0, entries: entries, limits: limits) })
        else { return nil }
        note(mod: mod, power: .transcripts, project: project, summary: "conversations of \(which.name) in \(place)", tabs: out.read,
             bytes: out.bytes)
        return out.values
    }

    /// One data entry's read of its tabs' token use.
    func readUsage(mod: String, project: String, place: String, window: AnyHashable?, which: Which) async -> [String: JSONValue]? {
        let limits = limits
        guard let out = await read(project: project, window: window, which: which, kind: "u", cap: limits.usageBytes, { Self.usage($0, limits: limits) })
        else { return nil }
        note(mod: mod, power: .usage, project: project, summary: "usage of \(which.name) in \(place)", tabs: out.read, bytes: out.bytes)
        return out.values
    }

    /// Each tab's value by `make`, off the main thread, from the cache when its file hasn't changed. Nil when nothing may
    /// be read now (no window, no folder, every mod's minute spent).
    private func read(project: String, window: AnyHashable?, which: Which, kind: String, cap: Int,
                      _ make: @escaping @Sendable (TranscriptSession) -> JSONValue) async -> (values: [String: JSONValue], read: Int, bytes: Int)? {
        guard let scope = scope(project), let (tabs, errors) = tabs(project: project, window: window, which: which) else { return nil }
        let sessions = await sessions(of: tabs, scope: scope)
        let stale = sessions.values.filter { session in
            cache[kind + "\u{0}" + session.path].map { $0.stamp != Stamp(file: SafeFile.Stamp(size: session.size, modified: session.modified ?? .distantPast), working: session.working) } ?? true
        }
        guard spend(stale.reduce(0) { $0 + min($1.size, cap) }) else { return nil }
        let known = cache
        let made = await Self.offMain { () -> [(tab: String, key: String?, stamp: Stamp?, value: JSONValue)] in
            tabs.compactMap { tab in
                guard !Task.isCancelled else { return nil }
                guard let session = sessions[tab.id], let file = SafeFile.stamp(session.path) else { return (tab.id, nil, nil, Self.error(Words.noSession)) }
                let key = kind + "\u{0}" + session.path
                let stamp = Stamp(file: file, working: session.working)
                if let hit = known[key], hit.stamp == stamp { return (tab.id, key, stamp, hit.value) }
                return (tab.id, key, stamp, make(session))
            }
        }
        guard !Task.isCancelled else { return nil }
        var out = errors
        var keys = Set<String>()
        for item in made {
            out[item.tab] = item.value
            if let key = item.key, let stamp = item.stamp {
                cache[key] = (stamp, item.value)
                keys.insert(key)
            }
        }
        // Kept for the files read now and a few hundred more at most.
        if cache.count > 256 { cache = cache.filter { keys.contains($0.key) } }
        return (out, made.count, made.reduce(0) { $0 + Self.size($1.value) })
    }

    // MARK: Acts (listSessions, readSession, searchSessions)

    /// Takes one act of the mod's, or says which limit holds it back.
    func take(_ mod: String, search: Bool) -> String? {
        let time = now()
        var recent = (startedAt[mod] ?? []).filter { time.timeIntervalSince($0) < 60 }
        let searches = (searchedAt[mod] ?? []).filter { time.timeIntervalSince($0) < 60 }
        guard inFlight[mod, default: 0] < limits.atOnce else { return "\(limits.atOnce) session reads at once at most; wait for one to end" }
        guard recent.count < limits.perMinute else { return "\(limits.perMinute) session reads a minute at most" }
        if search {
            guard searches.count < limits.searchesPerMinute else { return "\(limits.searchesPerMinute) searches a minute at most" }
            searchedAt[mod] = searches + [time]
        }
        recent.append(time)
        startedAt[mod] = recent
        inFlight[mod, default: 0] += 1
        return nil
    }

    func done(_ mod: String) {
        inFlight[mod] = max(0, inFlight[mod, default: 0] - 1)
    }

    /// The mod's acts still reading (tests read it).
    func reading(_ mod: String) -> Int { inFlight[mod] ?? 0 }

    /// The project's sessions, newest first: its live agent tabs' (in the copy's window) and the past ones that ran in
    /// it. Nil when every mod's minute of reading is spent.
    func projectSessions(project: String, scope: ProjectScope, window: AnyHashable?) async -> [TranscriptSession]? {
        let tabs = source.listing(window, project)?.tabs.filter { $0.project == project } ?? []
        let live = await sessions(of: tabs, scope: scope)
        let past: [TranscriptSession]
        if let cached = pastCache[scope.root], cached.scope == scope, now().timeIntervalSince(cached.at) < 10 {
            past = cached.sessions
        } else {
            let files = files, limits = limits
            guard spend((limits.claudeScanned + limits.codexScanned) * 64 * 1024) else { return nil }
            past = await Self.offMain { Self.pastSessions(scope: scope, files: files, limits: limits) }
            guard !Task.isCancelled else { return nil }
            pastCache = pastCache.filter { now().timeIntervalSince($0.value.at) < 10 }
            pastCache[scope.root] = (now(), scope, past)
        }
        var byPath: [String: TranscriptSession] = [:]
        for session in past { byPath[session.path] = session }
        for session in live.values { byPath[session.path] = session }
        return byPath.values.sorted {
            ($0.modified ?? .distantPast) != ($1.modified ?? .distantPast) ? ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) : $0.path < $1.path
        }
    }

    /// A search over the sessions, a file at a time off the main thread: between files the yes is checked again, the
    /// shared minute is spent, and a cancel stops it. Nil when the yes went (nothing is answered then).
    func search(_ query: String, in sessions: [TranscriptSession], limit: Int, mod: String, project: String) async -> JSONValue? {
        var hits: [JSONValue] = []
        var read = 0, searched = 0, cut = false
        let limits = limits
        for session in sessions.prefix(limits.searchSessions) {
            guard !Task.isCancelled, stillAllowed(mod, project: project) else { return nil }
            let size = min(session.size, limits.tailBytes)
            guard read + size <= limits.searchBytes, spend(size) else {
                cut = true
                break
            }
            read += size
            searched += 1
            let left = limit - hits.count
            let found = await Self.offMain { Self.searchOne(query, in: session, limit: left, limits: limits) }
            hits += found
            if hits.count >= limit {
                cut = true
                break
            }
        }
        guard !Task.isCancelled, stillAllowed(mod, project: project) else { return nil }
        return .object(["ok": .bool(true), "hits": .array(hits), "searched": .number(Double(searched)), "cut": .bool(cut)])
    }

    /// Writes one act's line in the power log: what was asked and how much came back, never what.
    func noteAct(mod: String, place: String, summary: String, bytes: Int) {
        guard let store = store() else { return }
        store.log(PowerUse(mod: mod, power: Power.transcripts.log, summary: PartFinding.plain("\(summary) in \(place)", limit: 300), outcome: .ran,
                           reason: nil, bytes: bytes, exitCode: nil, time: now()))
    }

    /// An act refused for what the mod asked (`counts`: toward the pause), or for a limit.
    func refuseAct(mod: String, summary: String, _ refusal: BrokerRefusal) -> String {
        if let broker = broker() { return broker.refuseRead(mod, power: Power.transcripts.log, summary: summary, refusal).reason }
        return refusal.reason
    }

    // MARK: Reading files (off the main thread)

    /// A session of the file at `path`, with its size and date as it is now.
    nonisolated static func session(id: String, kind: AgentKind, path: String) -> TranscriptSession {
        let stamp = SafeFile.stamp(path)
        return TranscriptSession(id: id, kind: kind, path: path, modified: stamp?.modified, size: stamp?.size ?? 0)
    }

    /// The parsed lines of a session file's last `bytes`, and whether the read began past its start.
    nonisolated static func lines(_ path: String, bytes: Int) -> (lines: [JSONValue], cut: Bool)? {
        guard let tail = SafeFile.tail(path, bytes) else { return nil }
        return (Transcript.lines(tail.data), tail.cut)
    }

    /// Past Claude Code and Codex sessions that ran in the project, by each file's own head. Claude Code keeps a
    /// folder's sessions under that folder's name (a subfolder's, or a sibling's whose name starts the same, under a
    /// longer one: `/` and `-` both become `-`, so a name can't tell them apart and each file's own folder decides). Its
    /// files are taken newest first by date, at most `claudeScanned` heads read; Codex's rollouts newest first by name,
    /// at most `codexScanned`, in the `codexDays` newest day folders. Linked folders and files are never followed.
    nonisolated static func pastSessions(scope: ProjectScope, files: SessionFiles, limits: Limits) -> [TranscriptSession] {
        let fm = FileManager.default
        var out: [TranscriptSession] = []
        let names = Set(scope.aliases.map(SessionFiles.claudeProject))
        var candidates: [(path: String, id: String, stamp: SafeFile.Stamp)] = []
        let claudeRoot = files.claudeRoot.path
        if SafeFile.isFolder(claudeRoot), let folders = try? fm.contentsOfDirectory(atPath: claudeRoot) {
            outer: for folder in folders.sorted() where names.contains(where: { folder == $0 || folder.hasPrefix($0 + "-") }) {
                let dir = claudeRoot + "/" + folder
                guard SafeFile.isFolder(dir), let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for file in entries where file.hasSuffix(".jsonl") {
                    guard !Task.isCancelled, candidates.count < limits.candidates else { break outer }
                    let id = String(file.dropLast(".jsonl".count))
                    let path = dir + "/" + file
                    guard AgentSessionEvent.isValidID(id), SafeFile.isFile(path), let stamp = SafeFile.stamp(path) else { continue }
                    candidates.append((path, id, stamp))
                }
            }
        }
        candidates.sort { $0.stamp.modified != $1.stamp.modified ? $0.stamp.modified > $1.stamp.modified : $0.path < $1.path }
        for candidate in candidates.prefix(limits.claudeScanned) {
            guard !Task.isCancelled else { return out }
            guard let head = SessionHead.read(maxBytes: limits.headBytes, start: { SafeFile.head(candidate.path, $0) }), let cwd = head.cwd,
                  !head.isCodex, scope.owns(cwd) else { continue }
            out.append(TranscriptSession(id: candidate.id, kind: .claudeCode, path: candidate.path, modified: candidate.stamp.modified,
                                         size: candidate.stamp.size))
        }
        var days = 0, scanned = 0
        outer: for year in children(files.codexRoot.path, digits: 4) {
            for month in children(year, digits: 2) {
                for day in children(month, digits: 2) {
                    days += 1
                    if days > limits.codexDays { break outer }
                    let names = (try? fm.contentsOfDirectory(atPath: day)) ?? []
                    for file in names.sorted(by: >) where file.hasPrefix("rollout-") && file.hasSuffix(".jsonl") {
                        guard !Task.isCancelled, scanned < limits.codexScanned else { break outer }
                        let path = day + "/" + file
                        guard SafeFile.isFile(path), let stamp = SafeFile.stamp(path) else { continue }
                        scanned += 1
                        guard let head = SessionHead.read(maxBytes: limits.headBytes, start: { SafeFile.head(path, $0) }), head.isCodex,
                              let cwd = head.cwd, let id = head.id, AgentSessionEvent.isValidID(id), scope.owns(cwd) else { continue }
                        out.append(TranscriptSession(id: id, kind: .codex, path: path, modified: stamp.modified, size: stamp.size))
                    }
                }
            }
        }
        return out
    }

    /// Sub-folders named by `digits` digits, newest (largest) first; real folders only, never links.
    nonisolated private static func children(_ path: String, digits: Int) -> [String] {
        guard SafeFile.isFolder(path) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.filter { $0.count == digits && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
            .sorted(by: >)
            .map { path + "/" + $0 }
            .filter(SafeFile.isFolder)
    }

    /// The agent's kind as a mod reads it.
    nonisolated static func agent(_ kind: AgentKind) -> JSONValue { .string(kind.rawValue) }

    /// A listing's line for one session: its id, agent, tab, title, times and size.
    nonisolated static func listed(_ session: TranscriptSession, limits: Limits) -> JSONValue {
        let head = SafeFile.head(session.path, 512 << 10).map { data -> [JSONValue] in
            let whole = data.count == 512 << 10 ? (data.lastIndex(of: 0x0A).map { data[..<$0] } ?? data[data.startIndex..<data.startIndex]) : data[...]
            return Transcript.lines(Data(whole))
        }
        let tail = lines(session.path, bytes: 1 << 20)?.lines ?? []
        let story = head == nil && tail.isEmpty ? nil : SessionStory.story(head: head, tail: tail)
        let title = story?.about.map { cut(Transcript.collapse($0), 120).text }
        let started = head.flatMap { SessionHead.read(lines: $0)?.startedAt }
        return .object([
            "id": .string(session.id), "agent": agent(session.kind), "tab": session.tab.map(JSONValue.string) ?? .null,
            "title": title.map(JSONValue.string) ?? .null, "startedAt": started.map { .string(ModData.iso($0)) } ?? .null,
            "updatedAt": session.modified.map { .string(ModData.iso($0)) } ?? .null, "size": .number(Double(session.size)),
            "working": .bool(session.working),
        ])
    }

    /// A session's entries as Chat reads them, from the file's last `tailBytes`; whether the read began past its start.
    nonisolated static func entries(_ session: TranscriptSession, limits: Limits) -> (entries: [ConversationEntry], cut: Bool)? {
        guard let read = lines(session.path, bytes: limits.tailBytes) else { return nil }
        return (ConversationReader.entries(lines: read.lines, working: session.working), read.cut)
    }

    /// The `limit` entries before `before` (the newest when nil). `hasOlder`: there are entries before them in what was
    /// read; `cut`: they reach the start of what was read and the file goes on before it. An unknown `before` is an
    /// error, never an empty end.
    nonisolated static func slice(_ all: [ConversationEntry], before: String?, limit: Int, truncated: Bool)
        -> Result<(entries: ArraySlice<ConversationEntry>, hasOlder: Bool, cut: Bool), BrokerRefusal> {
        var end = all.count
        if let before {
            guard let index = all.firstIndex(where: { $0.id == before }) else { return .failure(BrokerRefusal(Words.unknownEntry, counts: false)) }
            end = index
        }
        let start = max(0, end - max(0, limit))
        return .success((all[start..<end], start > 0, truncated && start == 0))
    }

    /// One tab's conversation for a data entry: its last `entries`, then as many as fit in `tabBytes`.
    nonisolated static func conversation(_ session: TranscriptSession, entries count: Int, limits: Limits) -> JSONValue {
        guard let read = entries(session, limits: limits), case .success(let page) = slice(read.entries, before: nil, limit: count, truncated: read.cut)
        else { return error(Words.noSession) }
        let (kept, dropped) = fit(page.entries.compactMap { entry($0, limits: limits) }, bytes: limits.tabBytes)
        let now = session.working ? ConversationReader.nowLine(read.entries).map { cut(SecretScrub.scrub($0), 200).text } : nil
        return .object([
            "agent": agent(session.kind), "session": .string(session.id), "entries": .array(kept),
            "hasOlder": .bool(page.hasOlder || dropped), "cut": .bool(page.cut && !dropped), "now": now.map(JSONValue.string) ?? .null,
            "at": .string(ModData.iso(Date())),
        ])
    }

    /// One session's page for `readSession`.
    nonisolated static func page(_ session: TranscriptSession, before: String?, entries count: Int, limits: Limits) -> JSONValue {
        guard let read = entries(session, limits: limits) else { return failure(Words.noSession) }
        switch slice(read.entries, before: before, limit: count, truncated: read.cut) {
        case .failure(let refusal): return failure(refusal.reason)
        case .success(let page):
            let (kept, dropped) = fit(page.entries.compactMap { entry($0, limits: limits) }, bytes: limits.answerBytes - 512)
            return .object([
                "ok": .bool(true), "session": .string(session.id), "agent": agent(session.kind), "entries": .array(kept),
                "hasOlder": .bool(page.hasOlder || dropped), "cut": .bool(page.cut && !dropped),
            ])
        }
    }

    /// One session's token use.
    nonisolated static func usage(_ session: TranscriptSession, limits: Limits) -> JSONValue {
        guard let read = lines(session.path, bytes: limits.usageBytes), var usage = SessionUsageReader.read(lines: read.lines) else {
            return error(Words.noSession)
        }
        usage.cut = usage.cut || read.cut
        var context: JSONValue = .null
        // Only an agent that writes its window (Codex): Claude Code compacts at a point it picks and moves per
        // session, which its file doesn't name (`ContextUse`), so a share of the model's window would mislead.
        if let tokens = usage.contextTokens, let window = usage.contextWindow, window > 0 {
            context = .number(min(1, Double(tokens) / Double(window)))
        }
        return .object([
            "agent": agent(session.kind), "session": .string(session.id), "model": usage.model.map { .string(cut($0, 80).text) } ?? .null,
            "input": .number(Double(usage.input)), "output": .number(Double(usage.output)), "cacheRead": .number(Double(usage.cacheRead)),
            "cacheWrite": .number(Double(usage.cacheWrite)), "total": .number(Double(usage.total)),
            "costUSD": usage.costUSD.map { .number(($0 * 10_000).rounded() / 10_000) } ?? .null, "turns": .number(Double(usage.turns)),
            "context": context, "cut": .bool(usage.cut), "at": .string(ModData.iso(Date())),
        ])
    }

    /// The hits in one session, newest entries first: the words anywhere in a prompt, a reply, a failure or a step's
    /// line (its secret shapes masked first), ignoring case and accents. One hit an entry.
    nonisolated static func searchOne(_ query: String, in session: TranscriptSession, limit: Int, limits: Limits) -> [JSONValue] {
        guard limit > 0, let read = entries(session, limits: limits) else { return [] }
        var hits: [JSONValue] = []
        for entry in read.entries.reversed() {
            guard !Task.isCancelled else { return hits }
            let texts: [String]
            switch entry.kind {
            case .prompt, .reply, .failure: texts = [entry.text]
            case .steps: texts = entry.steps.map { SecretScrub.scrub($0.text) }
            default: continue
            }
            for text in texts {
                guard let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                hits.append(.object([
                    "session": .string(session.id), "agent": agent(session.kind), "entry": .string(entry.id),
                    "kind": .string(entry.kind.rawValue), "at": entry.at.map { .string(ModData.iso($0)) } ?? .null,
                    "text": .string(snippet(text, around: range)),
                ]))
                break
            }
            if hits.count >= limit { break }
        }
        return hits
    }

    /// About 200 characters of `text` around `range`, on one line.
    nonisolated static func snippet(_ text: String, around range: Range<String.Index>) -> String {
        let start = text.index(range.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
        let words = Transcript.collapse(String(text[start..<end]))
        return (start > text.startIndex ? "…" : "") + ScreenReader.plain(words) + (end < text.endIndex ? "…" : "")
    }

    /// One entry as a mod reads it: text only, a step's line with its secret shapes masked (`SecretScrub`: a command or a
    /// search is often written with a token in it). Nil for a kind Coral doesn't know.
    nonisolated static func entry(_ e: ConversationEntry, limits: Limits) -> JSONValue? {
        guard e.kind != .unknown else { return nil }
        var fields: [String: JSONValue] = ["id": .string(e.id), "kind": .string(e.kind.rawValue), "at": e.at.map { .string(ModData.iso($0)) } ?? .null]
        let text = cut(e.kind == .steps ? SecretScrub.scrub(e.text) : e.text, limits.entryText)
        fields["text"] = .string(text.text)
        if text.cut { fields["cut"] = .bool(true) }
        if e.kind == .steps {
            fields["steps"] = .array(e.steps.prefix(limits.steps).map { step in
                var s: [String: JSONValue] = ["kind": .string(step.kind.rawValue), "text": .string(cut(SecretScrub.scrub(step.text), 200).text)]
                if let added = step.added { s["added"] = .number(Double(added)) }
                if let removed = step.removed { s["removed"] = .number(Double(removed)) }
                return .object(s)
            })
            if e.steps.count > limits.steps { fields["moreSteps"] = .number(Double(e.steps.count - limits.steps)) }
        }
        if let duration = e.duration { fields["duration"] = .number(duration.rounded()) }
        if let files = e.filesChanged { fields["filesChanged"] = .number(Double(files)) }
        if let cost = e.costUSD { fields["costUSD"] = .number((cost * 10_000).rounded() / 10_000) }
        return .object(fields)
    }

    /// `text`'s first `max` characters, with only plain text: control and format characters but `\n` and `\t` out.
    nonisolated static func cut(_ text: String, _ max: Int) -> (text: String, cut: Bool) {
        let plain = ScreenReader.plain(text)
        guard plain.count > max else { return (plain, false) }
        return (String(plain.prefix(max)), true)
    }

    /// The newest entries that fit in `bytes` as JSON, oldest first; whether any were left out.
    nonisolated static func fit(_ entries: [JSONValue], bytes: Int) -> (kept: [JSONValue], dropped: Bool) {
        var total = 0
        var kept: [JSONValue] = []
        for entry in entries.reversed() {
            let size = Self.size(entry) + 1
            guard total + size <= bytes else { return (kept.reversed(), true) }
            total += size
            kept.append(entry)
        }
        return (kept.reversed(), false)
    }

    nonisolated static func size(_ value: JSONValue) -> Int { (try? JSONEncoder().encode(value).count) ?? 0 }

    nonisolated static func error(_ words: String) -> JSONValue { .object(["error": .string(words)]) }
    nonisolated static func failure(_ words: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(PartFinding.plain(words, limit: 300))]) }

    // MARK: The power log

    /// A data entry's read: one line when none was written for it within `quiet`; else counted for the next.
    private func note(mod: String, power: Power, project: String, summary: String, tabs: Int, bytes: Int) {
        guard let store = store() else { return }
        let key = [mod, project, power.rawValue, summary].joined(separator: "\u{0}")
        let time = now()
        if var waiting = pending[key], time.timeIntervalSince(waiting.since) < limits.quiet {
            waiting.reads += 1
            waiting.tabs += tabs
            waiting.bytes += bytes
            pending[key] = waiting
            startTimer()
            return
        }
        write(key, store)
        let line = PartFinding.plain(summary, limit: 200)
        store.log(PowerUse(mod: mod, power: power.log, summary: line + Self.counts(tabs: tabs), outcome: .ran, reason: nil, bytes: bytes,
                           exitCode: nil, time: time))
        pending[key] = Pending(since: time, mod: mod, power: power.log, summary: line)
    }

    /// "· 3 tabs", or for reads held back "· 12 more reads · 36 tabs".
    nonisolated static func counts(more reads: Int? = nil, tabs: Int) -> String {
        let more = reads.map { " · \($0) more \($0 == 1 ? "read" : "reads")" } ?? ""
        return more + " · \(tabs) \(tabs == 1 ? "tab" : "tabs")"
    }

    private func write(_ key: String, _ store: ModPowerStore) {
        guard var waiting = pending[key] else { return }
        if waiting.reads > 0 {
            store.log(PowerUse(mod: waiting.mod, power: waiting.power, summary: waiting.summary + Self.counts(more: waiting.reads, tabs: waiting.tabs),
                               outcome: .ran, reason: nil, bytes: waiting.bytes, exitCode: nil, time: now()))
        }
        waiting.reads = 0
        waiting.tabs = 0
        waiting.bytes = 0
        waiting.since = now()
        pending[key] = waiting
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.limits.quiet else { return }
                do { try await self?.sleep(wait) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.flushDue()
                if !self.pending.values.contains(where: { $0.reads > 0 }) {
                    self.timer = nil
                    return
                }
            }
        }
    }

    func flushDue() {
        guard let store = store() else { return }
        let time = now()
        for (key, waiting) in pending where waiting.reads > 0 && time.timeIntervalSince(waiting.since) >= limits.quiet { write(key, store) }
    }

    /// Writes every count held back (of one mod, or all), and forgets them; a gone mod's limits and found files too.
    func flush(mod: String? = nil) {
        let store = store()
        for key in pending.keys.sorted() where mod == nil || pending[key]?.mod == mod {
            if let store { write(key, store) }
            pending[key] = nil
        }
        if pending.isEmpty {
            timer?.cancel()
            timer = nil
        }
    }

    /// The mod is gone: its counts are written and its rate windows forgotten. Hiding and showing a copy keep them, so a
    /// mod can't start its minute over by hiding itself.
    func forget(mod: String) {
        flush(mod: mod)
        startedAt[mod] = nil
        searchedAt[mod] = nil
        inFlight[mod] = nil
    }

    private func refused(_ mod: String, power: Power, place: String, _ reason: String) {
        let key = [mod, place, power.rawValue, reason].joined(separator: "\u{0}"), time = now()
        guard refusedAt[key].map({ time.timeIntervalSince($0) >= 60 }) ?? true, let store = store() else { return }
        refusedAt[key] = time
        store.log(PowerUse(mod: mod, power: power.log, summary: PartFinding.plain("\(power == .usage ? "usage" : "conversations") in \(place)", limit: 300),
                           outcome: .refused, reason: PartFinding.plain(reason, limit: 300), bytes: 0, exitCode: nil, time: time))
    }
}

// MARK: The app's windows

extension TranscriptSource {
    /// The window that holds the copy: its model's agent tabs of the project, each with the session its hover card
    /// reads (`TabStories.locate`). A copy no window holds lists nothing live.
    @MainActor static var live: TranscriptSource {
        TranscriptSource(listing: { window, project in
            guard let window, let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == window })
            else { return nil }
            let model = controller.actions.workspace
            let tabs = model.sidebarOrder(project).filter { $0.projectID == project && $0.isAgent }.map { tab in
                let target = controller.ui.stories.locate(tab.id)
                return TranscriptTab(id: tab.id, project: tab.projectID, kind: tab.kind, session: target?.id, folder: target?.folder,
                                     working: target?.working ?? false)
            }
            let open = model.selectedTab.map { (id: $0.id, project: $0.projectID) }
            return TranscriptListing(tabs: tabs, open: open)
        })
    }
}
