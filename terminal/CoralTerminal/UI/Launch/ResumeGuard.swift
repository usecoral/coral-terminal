import Darwin
import Foundation

/// Before an agent resumes a session (Restore after restart, T4.2): is that session already running somewhere, and
/// may this start take it? From cmux's restore (ideas only): a session found running is never started twice, one Coral
/// can't tell about is left alone (unknown stays unknown, never "not running"), and a 60 s claim on (agent, session)
/// keeps two windows or two Coral apps from starting it at once.
struct ResumeGuard: Sendable {
    enum Check: Equatable, Sendable {
        case free
        /// Running in that process (nil: Codex's writer lock is held, by a process Coral doesn't name).
        case running(pid_t?)
        /// The processes couldn't be read.
        case unknown
    }

    /// The home folder the agents keep their files in (`~/.claude/sessions`, `~/.codex/thread-writer-locks`).
    var home: URL
    /// Where claims are kept, shared by every Coral app of this user (`~/.coral/claims`, 0700).
    var claims: URL
    /// This user's processes; nil when they can't be listed.
    var processes: @Sendable () -> [pid_t]? = ResumeGuard.userProcesses
    var arguments: @Sendable (pid_t) -> [String] = { ListeningPorts.arguments(of: $0) }
    var isAgent: @Sendable (pid_t) -> Bool = { ListeningPorts.isAgent($0) }
    var isLive: @Sendable (pid_t) -> Bool = { ListeningPorts.isLive($0) }
    /// How long a held Codex writer lock is tried again before the thread counts as running.
    var codexLockWait: Duration = .milliseconds(3_500)

    static let claimLife: TimeInterval = 60

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, claims: URL? = nil) {
        self.home = home
        self.claims = claims ?? home.appending(path: ".coral/claims", directoryHint: .isDirectory)
    }

    // MARK: Running

    /// Whether `id` runs now. Any agent process whose words name the session counts; so does Claude Code's own record
    /// of a live process on it (`~/.claude/sessions/<pid>.json`, kept while it runs), and Codex's writer lock on the
    /// thread (`~/.codex/thread-writer-locks/<id>.lock`, held by whichever Codex has it open, the ChatGPT app's too),
    /// tried again for `codexLockWait` in case a Codex is just closing it. Call it off the main actor.
    func check(kind: AgentKind, id: String) async -> Check {
        guard let pids = processes() else { return .unknown }
        for pid in pids where pid != getpid() && isAgent(pid) {
            let words = arguments(pid)
            if words.contains(where: { Self.names(id, word: $0) }) { return .running(pid) }
        }
        switch kind {
        case .claudeCode:
            if let pid = claudeRecord(of: id) { return .running(pid) }
        case .codex:
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: codexLockWait)
            while codexLockHeld(id) {
                guard clock.now < deadline else { return .running(nil) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        default:
            break
        }
        return .free
    }

    /// Whether `word` names the session: the id itself, or an option carrying it (`--resume=<id>`, `--session=<id>`).
    static func names(_ id: String, word: String) -> Bool {
        word == id || word.hasSuffix("=" + id)
    }

    /// The live process Claude Code records as running `id`, if any.
    private func claudeRecord(of id: String) -> pid_t? {
        let folder = home.appending(path: ".claude/sessions", directoryHint: .isDirectory)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        for name in names where name.hasSuffix(".json") {
            guard let pid = pid_t(name.dropLast(5)), pid > 0, isLive(pid), isAgent(pid) else { continue }
            let url = folder.appending(path: name)
            // Small files; anything else isn't one of these.
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 64 * 1024,
                  let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["sessionId"] as? String == id else { continue }
            return pid
        }
        return nil
    }

    /// Whether a Codex holds the thread's writer lock. The file is only opened to test the lock, never made: a thread
    /// with no lock file has no writer.
    private func codexLockHeld(_ id: String) -> Bool {
        guard StartCommand.resumable(id) != nil else { return false }
        let path = home.appending(path: ".codex/thread-writer-locks/\(id).lock").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
        flock(fd, LOCK_UN)
        return false
    }

    nonisolated static func userProcesses() -> [pid_t]? {
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), UInt32(getuid()), nil, 0)
        guard bytes > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.stride + 64)
        let filled = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), UInt32(getuid()), $0.baseAddress, Int32($0.count))
        }
        guard filled > 0 else { return nil }
        return pids.prefix(Int(filled) / MemoryLayout<pid_t>.stride).filter { $0 > 1 }
    }

    // MARK: Claims

    enum Claim: Equatable, Sendable {
        case taken
        /// Another start took it less than a minute ago.
        case heldElsewhere
        /// No claim could be written (the folder can't be made, an id that isn't one).
        case unavailable
    }

    /// Takes the 60 s claim on (`kind`, `id`). A claim is a file made with O_EXCL, so two apps can't both take it; an
    /// old one is replaced.
    func claim(kind: AgentKind, id: String, now: Date = Date()) -> Claim {
        guard StartCommand.resumable(id) != nil else { return .unavailable }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: claims, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .unavailable
        }
        let path = claims.appending(path: "\(kind.rawValue)-\(id)").path
        for _ in 0..<2 {
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd >= 0 {
                let line = "\(getpid())\n"
                _ = line.withCString { write(fd, $0, strlen($0)) }
                close(fd)
                return .taken
            }
            guard errno == EEXIST else { return .unavailable }
            let made = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            // Taken within the last minute (a date ahead of now counts as fresh too).
            if let made, abs(now.timeIntervalSince(made)) < Self.claimLife { return .heldElsewhere }
            unlink(path)
        }
        return .heldElsewhere
    }

    /// Claims older than a minute go (once a launch); a claim only matters while it is fresh.
    func sweepClaims(now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: claims.path) else { return }
        for name in names {
            let path = claims.appending(path: name).path
            let made = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if let made, now.timeIntervalSince(made) > Self.claimLife { unlink(path) }
        }
    }
}
