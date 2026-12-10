#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
#if os(macOS)
import Security
#endif

/// How a socket reaches Coral: the Mac's own socket, a link Coral.app forwards over ssh to a server, or the server's
/// own relay daemon (`coral-relay --serve`, relay mode) while no link answers.
enum Route { case local, link, relay }

struct SocketCandidate {
    let path: String
    let via: Route
}

private let typeMask: UInt32 = 0o170000
private let typeDirectory: UInt32 = 0o040000
private let typeSocket: UInt32 = 0o140000

func homeDirectory() -> String? {
    if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty { return home }
    guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
    return String(cString: dir)
}

private func modificationTime(_ st: stat) -> Double {
    #if canImport(Darwin)
    return Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    #else
    return Double(st.st_mtim.tv_sec) + Double(st.st_mtim.tv_nsec) / 1e9
    #endif
}

/// True when `path` is a real directory (not a symlink) of this user that group and world can't touch at all.
func isPrivateDirectory(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0 && UInt32(st.st_mode) & typeMask == typeDirectory && st.st_uid == getuid()
        && UInt32(st.st_mode) & 0o077 == 0
}

/// The relay daemon's socket name in `~/.coral/run`. Never a link, and never removed by the hook.
let relaySocketName = "relay.sock"

/// `~/.coral/run` when it and `~/.coral` are both ours and private (mode 0700 or tighter), else nil.
private func privateRunDirectory() -> String? {
    guard let home = homeDirectory() else { return nil }
    let dir = home + "/.coral/run"
    guard isPrivateDirectory(home + "/.coral"), isPrivateDirectory(dir) else { return nil }
    return dir
}

/// The link sockets Coral.app's ssh forwards made in `~/.coral/run`, newest first. `~/.coral` and its `run`
/// must both be ours and private (mode 0700 or tighter); otherwise links are ignored.
private func linkSockets() -> [String] {
    guard let dir = privateRunDirectory(),
          let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
    var found: [(path: String, mtime: Double)] = []
    for name in names where name.hasSuffix(".sock") && name != relaySocketName {
        let path = dir + "/" + name
        var st = stat()
        guard lstat(path, &st) == 0, UInt32(st.st_mode) & typeMask == typeSocket, st.st_uid == getuid() else { continue }
        found.append((path, modificationTime(st)))
    }
    return found.sorted { $0.mtime > $1.mtime }.map(\.path)
}

/// The relay daemon's socket, when it's a socket of this user in the private `~/.coral/run`.
func relaySocket() -> String? {
    guard let dir = privateRunDirectory() else { return nil }
    let path = dir + "/" + relaySocketName
    var st = stat()
    guard lstat(path, &st) == 0, UInt32(st.st_mode) & typeMask == typeSocket, st.st_uid == getuid() else { return nil }
    return path
}

/// Where to send, in order: `CORAL_SOCKET` alone when set (tests), else the links, then the relay daemon. On a Mac,
/// Coral's own socket and Coral Terminal's come last (`coralAppCandidates`, `terminalCandidates`), after the hook had
/// its chance to start the daemon.
func socketCandidates() -> [SocketCandidate] {
    if let path = ProcessInfo.processInfo.environment["CORAL_SOCKET"], !path.isEmpty {
        return [SocketCandidate(path: path, via: .local)]
    }
    var candidates = linkSockets().map { SocketCandidate(path: $0, via: .link) }
    if let relay = relaySocket() { candidates.append(SocketCandidate(path: relay, via: .relay)) }
    return candidates
}

/// On a Mac, Coral.app's own socket. None elsewhere, or with `CORAL_SOCKET` set.
func coralAppCandidates() -> [SocketCandidate] {
    #if os(macOS)
    if let path = ProcessInfo.processInfo.environment["CORAL_SOCKET"], !path.isEmpty { return [] }
    // $HOME first, like the links: Claude Code and Codex read their own settings from there too.
    let home = homeDirectory() ?? FileManager.default.homeDirectoryForCurrentUser.path
    return [SocketCandidate(path: home + "/Library/Application Support/Coral/coral.sock", via: .local)]
    #else
    return []
    #endif
}

/// On a Mac, Coral Terminal's hook sockets (`terminalSockets`), one per session host. None elsewhere, or with
/// `CORAL_SOCKET` set.
func terminalCandidates() -> [SocketCandidate] {
    #if os(macOS)
    if let path = ProcessInfo.processInfo.environment["CORAL_SOCKET"], !path.isEmpty { return [] }
    // `$HOME` first, like Coral's own socket; then the account's own home, where Coral Terminal's hosts always listen,
    // for an agent run with another HOME (a wrapper, a dev shell).
    var homes: [String] = []
    for home in [homeDirectory(), accountHome()].compactMap({ $0 }) where !homes.contains(home) { homes.append(home) }
    return homes.flatMap(terminalSockets(home:)).map { SocketCandidate(path: $0, via: .local) }
    #else
    return []
    #endif
}

#if os(macOS)
private let terminalRunFolder = "/Library/Application Support/Coral Terminal/run"

/// The account's home folder from the password database, whatever `$HOME` says.
private func accountHome() -> String? {
    guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
    return String(cString: dir)
}

/// What a Coral Terminal hook listener must be: our team's `coral-pty-host`. A Debug coral-hook also takes an ad-hoc
/// one with that identifier (dev hosts are ad-hoc signed), which any same-user program could fake: Debug only.
#if DEBUG
private let terminalHostRequirement = #"identifier "app.usecoral.Terminal.pty-host""#
#else
private let terminalHostRequirement =
    #"anchor apple generic and certificate leaf[subject.OU] = "L5LZ6NU65K" and identifier "app.usecoral.Terminal.pty-host""#
#endif

/// What Coral's own listener of `coral.sock` (Coral Island) and a link's bridge (`coral-hook --bridge`) must be: code
/// signed by our team. Any requirement in a Debug coral-hook, whose tests listen with their own processes.
#if DEBUG
private let teamRequirement: String? = nil
#else
private let teamRequirement: String? = #"anchor apple generic and certificate leaf[subject.OU] = "L5LZ6NU65K""#
#endif
/// What else may listen at a link: Apple's own sshd, which makes the socket of an `ssh -R` forward.
private let appleSSHDRequirement = #"anchor apple and (identifier "com.apple.sshd-session" or identifier "com.apple.sshd")"#

/// Whether the process listening on `fd` satisfies one of `requirements`, by its audit token (the pid's version, so a
/// process that exits or execs in between fails), and made or last used its socket as the program it runs now
/// (`peerRunsItsSocketsBinary`). Every hook goes to every terminal socket (T0.14), so a same-user program listening at
/// a hook name would otherwise read every agent's hooks and could answer their asks.
private func listenerSatisfies(_ fd: Int32, _ requirements: [String]) -> Bool {
    var token = audit_token_t()
    var size = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0, peerRunsItsSocketsBinary(fd, token) else {
        return false
    }
    guard !requirements.isEmpty else { return true }
    let data = withUnsafeBytes(of: &token) { Data($0) }
    var code: SecCode?
    guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code)
            == errSecSuccess, let code else { return false }
    return requirements.contains { text in
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            return false
        }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

/// libproc's `PROC_PIDUNIQIDENTIFIERINFO` (`struct proc_uniqidentifierinfo`, not in the public headers; its layout has
/// held since macOS 10.8). TerminalKit's `HostSocket.peerRunsItsSocketsBinary` reads it the same way.
private struct UniqueIdentifierInfo {
    var uuid = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var uniqueID: UInt64 = 0
    var parentUniqueID: UInt64 = 0
    var idVersion: Int32 = 0
    var originalParentIDVersion: Int32 = 0
    var reserved2: UInt64 = 0
    var reserved3: UInt64 = 0
}

/// Whether the listener made or last used its socket as the program it runs now (O1.6a). The audit token names the
/// process that last used the socket as it is when asked: a same-user process could listen, start a copy of itself
/// that keeps the socket, then exec one of our signed binaries, suspended, and pass the signature check while its copy
/// reads every hook. The kernel keeps the Mach-O UUID of the binary that last used the socket, from that moment
/// (`LOCAL_PEERUUID`): after such an exec it is the first program's, not the one the token names.
private func peerRunsItsSocketsBinary(_ fd: Int32, _ token: audit_token_t) -> Bool {
    var last = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var size = socklen_t(MemoryLayout<uuid_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERUUID, &last, &size) == 0, size == MemoryLayout<uuid_t>.size else { return false }
    var info = UniqueIdentifierInfo()
    let infoSize = Int32(MemoryLayout<UniqueIdentifierInfo>.size)
    guard infoSize == 56, proc_pidinfo(pid_t(bitPattern: token.val.5), 17, 0, &info, infoSize) == infoSize,
          info.idVersion == Int32(bitPattern: token.val.7) else { return false }
    return withUnsafeBytes(of: last) { a in withUnsafeBytes(of: info.uuid) { b in a.elementsEqual(b) } }
}

/// Whether the process listening on `fd` is one of Coral Terminal's hosts (`terminalHostRequirement`).
private func isCoralTerminalHost(_ fd: Int32) -> Bool {
    #if DEBUG
    // The routing tests' stand-in listeners (HookRoutingTests); never in a Release coral-hook.
    if ProcessInfo.processInfo.environment["CORAL_HOOK_TEST_ANY_TERMINAL"] == "1" { return true }
    #endif
    return listenerSatisfies(fd, [terminalHostRequirement])
}

/// Whether `name` is a Coral Terminal hook socket's: `hook.sock` (before T0.14) or `hook-<host>.sock`.
func isTerminalHookName(_ name: String) -> Bool {
    name == "hook.sock" || (name.hasPrefix("hook-") && name.hasSuffix(".sock") && name.count > "hook-.sock".count)
}

/// Coral Terminal's hook sockets (`HostSocket.hookPath` in TerminalKit), one per session host (T0.14: the launchd
/// agent's and the app's socket host can run at once, each owning its own sessions), when its `run` folder is ours
/// and private and each path is a socket of this user. Anything else is skipped and never removed: unlike a link,
/// nothing here is a leftover the hook may clean up.
private func terminalSockets(home: String) -> [String] {
    let dir = home + terminalRunFolder
    guard isPrivateDirectory(dir), let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
    return names.filter(isTerminalHookName).sorted().compactMap { name in
        let path = dir + "/" + name
        var st = stat()
        guard lstat(path, &st) == 0, UInt32(st.st_mode) & typeMask == typeSocket, st.st_uid == getuid() else { return nil }
        return path
    }
}

/// Whether the process listening on `fd` is one the hook may tell what the agent does (O1.6c), by what `candidate`
/// is. The file checks before it (a private folder, a socket of this user) can't see who is on the other end. A Coral
/// Terminal hook socket: one of its hosts. Coral's own `coral.sock`: our team's code. A link: Apple's sshd or our
/// team's bridge. The relay daemon is the hook's own `~/.coral/bin/coral-relay`, started here: not checked.
func isTrustedListener(_ candidate: SocketCandidate, _ fd: Int32) -> Bool {
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return false }
    let name = (candidate.path as NSString).lastPathComponent
    let folder = (candidate.path as NSString).deletingLastPathComponent
    if folder.hasSuffix(terminalRunFolder), isTerminalHookName(name) { return isCoralTerminalHost(fd) }
    switch candidate.via {
    case .relay: return true
    case .link: return listenerSatisfies(fd, teamRequirement.map { [$0, appleSSHDRequirement] } ?? [])
    case .local:
        // `CORAL_SOCKET` (tests, a person's own setup) names its listener itself.
        if let path = ProcessInfo.processInfo.environment["CORAL_SOCKET"], !path.isEmpty { return true }
        return listenerSatisfies(fd, teamRequirement.map { [$0] } ?? [])
    }
}
#endif

// MARK: - Relay mode

/// How long the hook waits for a daemon it started to listen.
let relayStartWait: Double = 2

/// Starts `~/.coral/bin/coral-relay --serve` when this server is set up for relay mode (`~/.coral/relay-identity.json`)
/// and no link or daemon answered, then waits up to `relayStartWait` for its socket. Detached in its own session,
/// stdin and stdout on /dev/null, stderr appended to `~/.coral/relay.log` (cut once past 1 MB). Nil when relay mode
/// is off or the daemon didn't come up in time; the hook then fails open.
func startRelay() -> Int32? {
    guard let home = homeDirectory(), privateRunDirectory() != nil else { return nil }
    let binary = home + "/.coral/bin/coral-relay"
    var st = stat()
    guard lstat(home + "/.coral/relay-identity.json", &st) == 0, st.st_uid == getuid(),
          access(binary, X_OK) == 0 else { return nil }
    let log = home + "/.coral/relay.log"
    if lstat(log, &st) == 0, st.st_size > 1 << 20 { _ = truncate(log, 0) }
    guard spawnDetached([binary, "--serve"], stderrPath: log) else { return nil }
    let deadline = Date().timeIntervalSinceReferenceDate + relayStartWait
    while Date().timeIntervalSinceReferenceDate < deadline {
        if let path = relaySocket(), let fd = connectUnix(path) { return fd }
        usleep(50_000)
    }
    return nil
}

/// posix_spawn with a new session, so the daemon outlives the hook and its terminal.
private func spawnDetached(_ argv: [String], stderrPath: String) -> Bool {
    #if canImport(Darwin)
    var actions: posix_spawn_file_actions_t? = nil
    var attr: posix_spawnattr_t? = nil
    #else
    var actions = posix_spawn_file_actions_t()
    var attr = posix_spawnattr_t()
    #endif
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attr)
    defer {
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attr)
    }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, stderrPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for sig in [SIGPIPE, SIGTERM, SIGHUP, SIGINT, SIGCHLD] { sigaddset(&defaults, sig) }
    var noMask = sigset_t()
    sigemptyset(&noMask)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    posix_spawnattr_setsigmask(&attr, &noMask)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    let cEnv: [UnsafeMutablePointer<CChar>?] =
        ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { for p in cArgs + cEnv { free(p) } }
    var pid: pid_t = 0
    return posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv) == 0
}

/// A connected stream socket, or nil with `errno` from the failed call.
func connectUnix(_ path: String) -> Int32? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8CString)  // includes NUL
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count <= capacity else { errno = ENAMETOOLONG; return nil }
    withUnsafeMutablePointer(to: &addr.sun_path) {
        $0.withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
            for (i, c) in pathBytes.enumerated() { dst[i] = c }
        }
    }

    #if canImport(Darwin) || canImport(Musl)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    guard fd >= 0 else { return nil }
    #if canImport(Darwin)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    #endif
    // Bounds connect() and, until changed, every blocking write. Linux: a stream connect to a Unix socket
    // whose backlog is full sleeps for SO_SNDTIMEO (forever when unset) and then fails with EAGAIN.
    // Darwin: that connect fails at once with ECONNREFUSED, so the timeout only matters for writes. On both,
    // a blocking write past SO_SNDTIMEO returns the bytes it did send, or -1 with EAGAIN/EWOULDBLOCK.
    setSendTimeout(fd, connectTimeout)

    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        // EAGAIN (Linux, timed out), ETIMEDOUT, EINPROGRESS, EINTR…: all failures; the caller moves on.
        let saved = errno
        close(fd)
        errno = saved
        return nil
    }
    return fd
}

/// How long one connect, and the envelope write after it, may block.
let connectTimeout: Double = 3

/// How long the envelope write to Coral Terminal may block while Coral.app is the first listener.
let secondListenerTimeout: Double = 0.3

/// How long a routine hook waits for Coral Terminal's hosts to close their ends (`readFirstReply`): a busy host checks
/// the sender before it reads, and a sender that already exited fails that check, so the hook is lost.
let routineCloseWait: Double = 0.5

/// SO_SNDTIMEO: a blocking write (or, on Linux, connect) gives up after `seconds`; 0 means never.
func setSendTimeout(_ fd: Int32, _ seconds: Double) {
    let whole = seconds.rounded(.down)
    var tv = timeval()
    tv.tv_sec = .init(whole)
    tv.tv_usec = .init(((seconds - whole) * 1_000_000).rounded(.down))
    if seconds > 0, tv.tv_sec == 0, tv.tv_usec == 0 { tv.tv_usec = 1 }  // 0 would mean "no timeout"
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
}

/// A refused link younger than this is left alone: an sshd forward creates its socket file a moment before
/// it listens on it.
private let staleLinkAge: Double = 10

/// Connects to the first candidate that accepts. sshd leaves a forward's socket file behind when the link
/// drops, so a link that refuses is gone for good: its file is removed once it's old enough to be sure.
func connectFirst(_ candidates: [SocketCandidate]) -> (fd: Int32, via: Route)? {
    for candidate in candidates {
        if let fd = connectUnix(candidate.path) {
            #if os(macOS)
            // A listener that isn't who the path says counts as nothing there (`isTrustedListener`).
            if !isTrustedListener(candidate, fd) {
                close(fd)
                continue
            }
            #endif
            return (fd, candidate.via)
        }
        guard candidate.via == .link, errno == ECONNREFUSED else { continue }
        var st = stat()
        let now = Date().timeIntervalSince1970
        if lstat(candidate.path, &st) == 0, UInt32(st.st_mode) & typeMask == typeSocket,
           now - modificationTime(st) > staleLinkAge {
            unlink(candidate.path)
        }
    }
    return nil
}

/// Every candidate that connects and is trusted (`isTrustedListener`), in order.
func connectAll(_ candidates: [SocketCandidate]) -> [Int32] {
    candidates.compactMap { candidate in
        guard let fd = connectUnix(candidate.path) else { return nil }
        #if os(macOS)
        if !isTrustedListener(candidate, fd) {
            close(fd)
            return nil
        }
        #endif
        return fd
    }
}

/// Writes all of `data`. With `timeout` (a socket from `connectUnix`), the whole write gets that long:
/// SO_SNDTIMEO is narrowed to what's left before each call, and a peer that stops reading makes it fail.
func writeAll(_ fd: Int32, _ data: Data, timeout: Double? = nil) -> Bool {
    let deadline = timeout.map { Date().timeIntervalSinceReferenceDate + $0 }
    var offset = 0
    return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Bool in
        while offset < buf.count {
            if let deadline {
                let remaining = deadline - Date().timeIntervalSinceReferenceDate
                if remaining <= 0 { return false }
                setSendTimeout(fd, remaining)
            }
            let n = write(fd, buf.baseAddress! + offset, buf.count - offset)
            if n < 0 {
                if errno == EINTR { continue }
                return false  // EAGAIN/EWOULDBLOCK: the send timeout ran out
            }
            offset += n
        }
        return true
    }
}

/// Reads until EOF. Gives up (nil) after `timeout` seconds overall, or — for a link — after `idle` seconds
/// with no byte at all. Coral writes NUL bytes as keepalives on held link connections; they're dropped.
func readReply(_ fd: Int32, timeout: Double, idle: Double?) -> Data? {
    let start = Date().timeIntervalSinceReferenceDate
    var lastByte = start
    var reply = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let now = Date().timeIntervalSinceReferenceDate
        var remaining = start + timeout - now
        if let idle { remaining = min(remaining, lastByte + idle - now) }
        if remaining <= 0 { return nil }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ms = Int32(min(remaining * 1000, Double(Int32.max / 2)).rounded(.up))
        let r = poll(&pfd, 1, ms)
        if r < 0 {
            if errno == EINTR { continue }
            return nil
        }
        if r == 0 { continue }  // re-check the deadlines
        let n = read(fd, &buffer, buffer.count)
        if n < 0 {
            if errno == EINTR || errno == EAGAIN { continue }
            return nil
        }
        if n == 0 { return reply }
        lastByte = Date().timeIntervalSinceReferenceDate
        reply.append(contentsOf: buffer[0..<n].lazy.filter { $0 != 0 })
    }
}

/// Reads every connection in `fds` until one ends with a reply, and returns that reply and its fd: the first answer
/// wins (Coral.app and Coral Terminal both hold an ask; the one the user answers in replies first). A connection that
/// ends with nothing (Coral Terminal closes hooks it doesn't hold) drops out. Nil after `timeout` seconds, once all
/// ended with nothing, or on an error.
func readFirstReply(_ fds: [Int32], timeout: Double) -> (reply: Data, fd: Int32)? {
    let start = Date().timeIntervalSinceReferenceDate
    var open = fds
    var replies: [Int32: Data] = [:]
    var buffer = [UInt8](repeating: 0, count: 65536)
    while !open.isEmpty {
        let remaining = start + timeout - Date().timeIntervalSinceReferenceDate
        if remaining <= 0 { return nil }
        var pfds = open.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        let ms = Int32(min(remaining * 1000, Double(Int32.max / 2)).rounded(.up))
        let r = poll(&pfds, nfds_t(pfds.count), ms)
        if r < 0 {
            if errno == EINTR { continue }
            return nil
        }
        for p in pfds where p.revents != 0 {
            let n = read(p.fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                open.removeAll { $0 == p.fd }
                continue
            }
            if n == 0 {
                open.removeAll { $0 == p.fd }
                let reply = replies[p.fd] ?? Data()
                if !reply.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return (reply, p.fd) }
                continue
            }
            replies[p.fd, default: Data()].append(contentsOf: buffer[0..<n].lazy.filter { $0 != 0 })
        }
    }
    return nil
}
