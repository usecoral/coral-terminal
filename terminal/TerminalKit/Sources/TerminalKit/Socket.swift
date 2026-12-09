import Darwin
import Foundation

public enum SocketError: Error, Equatable, CustomStringConvertible {
    case pathTooLong(path: String, bytes: Int)
    case system(call: String, errno: Int32)
    case unsafeDirectory(path: String, why: String)
    /// Something not run by this user listens at the path. Callers treat it as no host.
    case foreignListener(path: String)
    /// A process of this user listens at the path, but it isn't the expected coral-pty-host. Callers treat it as no host.
    case unverifiedListener(path: String)

    public var description: String {
        switch self {
        case .pathTooLong(let path, let bytes):
            "The socket path is \(bytes) bytes, over the \(HostSocket.maxPathBytes)-byte limit for Unix sockets: \(path)"
        case .system(let call, let code):
            "\(call) failed: \(String(cString: strerror(code)))"
        case .unsafeDirectory(let path, let why):
            "Can't use \(path) for the session socket: \(why)"
        case .foreignListener(let path):
            "Another user's process is listening on \(path)"
        case .unverifiedListener(let path):
            "Something other than Coral Terminal's session host is listening on \(path)"
        }
    }
}

/// Where coral-pty-host listens and how both ends open the socket.
public enum HostSocket {
    /// `sun_path` holds 104 bytes including the NUL.
    public static let maxPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// `~/Library/Application Support/Coral Terminal/run/pty-host.sock`, the fallback for a coral-pty-host run without
    /// `--socket`. The app always passes `buildPath`. The home folder comes from the
    /// password database, not `$HOME`, so a changed environment never splits the app from its host.
    public static func defaultPath() -> String {
        userHome() + "/Library/Application Support/Coral Terminal/run/pty-host.sock"
    }

    /// The host socket of one copy of the app (`pty-host-<8 hex>.sock`, keyed by the bundle's path). A host only
    /// serves its own bundle, so two copies (two dev builds, a translocated copy and /Applications) never share one.
    public static func buildPath(bundlePath: String) -> String {
        var hash: UInt32 = 0x811c_9dc5
        for byte in bundlePath.utf8 { hash = (hash ^ UInt32(byte)) &* 0x0100_0193 }
        let tag = String(format: "%08x", hash)
        return userHome() + "/Library/Application Support/Coral Terminal/run/pty-host-\(tag).sock"
    }

    /// True when the bundle runs from an App Translocation mount (a quarantined copy macOS moved to a random
    /// read-only path). Its socket is keyed by that path like any other copy's, so its sessions aren't shared
    /// with the same app elsewhere and a later launch from a new mount won't find them.
    public static func isTranslocated(bundlePath: String) -> Bool {
        (bundlePath as NSString).pathComponents.contains("AppTranslocation")
    }

    /// `~/Library/Application Support/Coral Terminal/run`, where every copy's session and hook sockets live. coral-hook
    /// finds the home folder from `$HOME` first; pass `home` for where a hook with that `$HOME` looks.
    public static func runFolder(home: String? = nil) -> String {
        (home ?? userHome()) + "/Library/Application Support/Coral Terminal/run"
    }

    /// A host's hook socket (T0.14), next to its session socket: `hook-<tag>.sock`, where `<tag>` is that socket's
    /// name without `pty-host-` and `.sock`, and `hook-agent-<tag>.sock` for the launchd agent's host, so the agent's
    /// and the socket host of one copy never share one. coral-hook sends each hook to every `hook*.sock` in `run`, when
    /// `run` is owner-only and each path is a socket of this user (`terminalSockets` in
    /// hook/Sources/coral-hook/Transport.swift); each host keeps only hooks from its own sessions' terminals.
    public static func hookPath(hostSocket: String, agent: Bool) -> String {
        (hostSocket as NSString).deletingLastPathComponent + "/hook-" + (agent ? "agent-" : "") + tag(of: hostSocket) + ".sock"
    }

    /// A session socket's name without `pty-host-` and `.sock`: what its hook and face sockets are named by.
    private static func tag(of hostSocket: String) -> String {
        var tag = ((hostSocket as NSString).lastPathComponent as NSString).deletingPathExtension
        if tag.hasPrefix("pty-host-") { tag.removeFirst("pty-host-".count) }
        return tag
    }

    /// The launchd agent's face socket (P8.12): `face-agent-<tag>.sock` next to the session socket. The agent's host
    /// serves the app over XPC only, so `coral-terminal` (the agent face) reaches it here; the host takes only the face
    /// on it, nothing else. A socket host serves the face on its session socket, as before.
    public static func faceAgentPath(hostSocket: String) -> String {
        (hostSocket as NSString).deletingLastPathComponent + "/face-agent-" + tag(of: hostSocket) + ".sock"
    }

    /// Whether `name` is a hook socket's (`hookPath`; `hook.sock` from before T0.14), as coral-hook decides.
    public static func isHookSocketName(_ name: String) -> Bool {
        name == "hook.sock" || (name.hasPrefix("hook-") && name.hasSuffix(".sock") && name.count > "hook-.sock".count)
    }

    /// How old a hook socket must be before a refusal counts as its host being gone: a host binds its socket a moment
    /// before it listens, and two hosts can start together (a hand-over, login).
    public static let deadHookSocketAge: TimeInterval = 60

    /// Removes the hook sockets in `dir` that nothing listens on any more (a host that died), so coral-hook doesn't try
    /// them on every hook. Only sockets of this user, older than `deadHookSocketAge`, that refuse a connection twice a
    /// moment apart (a live host's full backlog refuses too, but not for long); returns how many went.
    @discardableResult
    public static func removeDeadHookSockets(in dir: String, now: Date = Date()) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return 0 }
        func refuses(_ path: String) -> Bool {
            do {
                Darwin.close(try connectRaw(path))
                return false
            } catch SocketError.system(_, let code) {
                return code == ECONNREFUSED
            } catch {
                return false
            }
        }
        var removed = 0
        for name in names where isHookSocketName(name) {
            let path = dir + "/" + name
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == getuid() else { continue }
            let changed = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            guard now.timeIntervalSince(changed) > deadHookSocketAge, refuses(path) else { continue }
            usleep(100_000)
            if refuses(path), unlink(path) == 0 { removed += 1 }
        }
        return removed
    }

    private static func userHome() -> String {
        getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
    }

    public static func address(for path: String) throws -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard bytes.count <= maxPathBytes else { throw SocketError.pathTooLong(path: path, bytes: bytes.count) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            dst.copyBytes(from: bytes)
            dst[bytes.count] = 0
        }
        return addr
    }

    /// A close-on-exec stream socket that never raises SIGPIPE.
    public static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system(call: "socket", errno: errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// A blocking connection to the host at `path`. Only a listener of this user whose executable is
    /// `expectedListener` (the bundle's `Contents/Helpers/coral-pty-host`) counts: anything else is closed and
    /// reported as `foreignListener` or `unverifiedListener`, which callers treat as no host.
    public static func connect(to path: String, expectedListener: String) throws -> Int32 {
        let fd = try connectRaw(path)
        guard let uid = peerUID(fd), isAllowedPeer(uid: uid) else {
            Darwin.close(fd)
            throw SocketError.foreignListener(path: path)
        }
        // A same-user script listening at the path would otherwise get every keystroke typed into a window. In a build
        // with our team's signature the listener must carry it too (`SignedPeer`).
        guard SignedPeer.refusal(fd: fd, executable: expectedListener, identifier: HostIdentity.hostID,
                                 name: "coral-pty-host", pinned: false) == nil else {
            Darwin.close(fd)
            throw SocketError.unverifiedListener(path: path)
        }
        return fd
    }

    /// Whether the host on `fd`, once it has written to it (its hello), is still the listener `connect` checked: our
    /// signed `expectedListener`, using its socket as that program (O1.6a, `peerRunsItsSocketsBinary`). The check at
    /// connect alone passes a same-user process that exec'd our host binary after making the socket, while a copy of it
    /// answers; once that copy has written, the peer is the copy. A client sends nothing that matters before this.
    public static func answeredAsListener(_ fd: Int32, expectedListener: String) -> Bool {
        guard let uid = peerUID(fd), isAllowedPeer(uid: uid) else { return false }
        return SignedPeer.refusal(fd: fd, executable: expectedListener, identifier: HostIdentity.hostID,
                                  name: "coral-pty-host", pinned: false) == nil && peerRunsItsSocketsBinary(fd)
    }

    /// A blocking connection to whatever listens at `path`, unchecked: callers check the peer.
    static func connectRaw(_ path: String) throws -> Int32 {
        var addr = try address(for: path)
        let fd = try makeSocket()
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            throw SocketError.system(call: "connect", errno: code)
        }
        return fd
    }

    /// True for a connect error that means nothing (or nothing trusted) listens at the path yet.
    public static func isNoHost(_ error: Error) -> Bool {
        switch error as? SocketError {
        case .system(let call, let code): call == "connect" && (code == ENOENT || code == ECONNREFUSED)
        case .foreignListener, .unverifiedListener: true
        default: false
        }
    }

    /// The real path of the executable on the other end of a connected Unix socket, nil when it can't be told.
    /// It goes by the peer's audit token, which carries the pid's version: if the pid exits or execs between the
    /// token and the path lookup, the lookup fails instead of naming whatever runs under that pid now.
    public static func peerExecutable(_ fd: Int32) -> String? {
        peerToken(fd).flatMap(processPath(token:))
    }

    /// The audit token of the process on the other end of a connected Unix socket.
    public static func peerToken(_ fd: Int32) -> audit_token_t? {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return nil }
        return token
    }

    /// Whether the peer of `fd` made or last used its socket as the program it runs now (O1.6a). The peer's audit token
    /// names the process that last used the socket, as that process is when asked: a same-user process could make the
    /// socket, start a copy of itself that keeps it, then exec one of our signed binaries, suspended, and pass every
    /// check by path and signature while its copy does the talking. The kernel also keeps the Mach-O UUID of the binary
    /// that last used the socket (`LOCAL_PEERUUID`), taken at that moment: after such an exec it is still the first
    /// program's, never the one the token names. (Proved against the installed app, 2026-12-08.)
    /// False when it can't be told. A socket kept across our own exec hand-off names the image before it until the new
    /// image uses it, so a client checks a host this way only once the host has answered.
    public static func peerRunsItsSocketsBinary(_ fd: Int32) -> Bool {
        guard let token = peerToken(fd) else { return false }
        var last = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var size = socklen_t(MemoryLayout<uuid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERUUID, &last, &size) == 0, size == MemoryLayout<uuid_t>.size else { return false }
        guard let now = executableUUID(token: token) else { return false }
        return withUnsafeBytes(of: last) { a in withUnsafeBytes(of: now) { b in a.elementsEqual(b) } }
    }

    /// libproc's `PROC_PIDUNIQIDENTIFIERINFO` (`struct proc_uniqidentifierinfo`, not in the public headers; its layout
    /// has held since macOS 10.8).
    private struct UniqueIdentifierInfo {
        var uuid = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var uniqueID: UInt64 = 0
        var parentUniqueID: UInt64 = 0
        var idVersion: Int32 = 0
        var originalParentIDVersion: Int32 = 0
        var reserved2: UInt64 = 0
        var reserved3: UInt64 = 0
    }
    private static let uniqueIdentifierInfo: Int32 = 17

    /// The Mach-O UUID of the binary the process `token` names runs now; nil once that process has exited or exec'd
    /// (its pid version no longer the token's).
    static func executableUUID(token: audit_token_t) -> uuid_t? {
        var info = UniqueIdentifierInfo()
        let size = Int32(MemoryLayout<UniqueIdentifierInfo>.size)
        guard size == 56, proc_pidinfo(pid_t(bitPattern: token.val.5), uniqueIdentifierInfo, 0, &info, size) == size,
              info.idVersion == Int32(bitPattern: token.val.7) else { return nil }
        return info.uuid
    }

    /// The real path of the executable `token` names; nil once that process has exited or exec'd.
    public static func processPath(token: audit_token_t) -> String? {
        var token = token
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath_audittoken(&token, &buf, UInt32(buf.count)) > 0 else { return nil }
        return buf.withUnsafeBufferPointer { realPath(String(cString: $0.baseAddress!)) }
    }

    public static func realPath(_ path: String) -> String? {
        guard let real = Darwin.realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// Only this user's own processes may talk to the host: a session is a shell with all of the user's rights.
    public static func isAllowedPeer(uid peer: uid_t, ownUID: uid_t = getuid()) -> Bool {
        peer == ownUID
    }

    /// The uid of the process on the other end of a connected Unix socket.
    public static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// Creates the leaf folder `dir` owner-only, or tightens an existing one to 0700. It must be a real folder (not
    /// a symlink) of this user. Missing parents are created 0700; existing ancestors are left exactly as they are
    /// (only "is a folder" is checked, through symlinks), so this never changes the mode of a folder it didn't make.
    public static func prepareDirectory(_ dir: String) throws {
        try makeParents(of: dir)
        if mkdir(dir, 0o700) != 0, errno != EEXIST { throw SocketError.system(call: "mkdir", errno: errno) }
        var info = stat()
        guard lstat(dir, &info) == 0 else { throw SocketError.system(call: "lstat", errno: errno) }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw SocketError.unsafeDirectory(path: dir, why: "not a folder") }
        guard info.st_uid == getuid() else { throw SocketError.unsafeDirectory(path: dir, why: "owned by another user") }
        if info.st_mode & 0o777 != 0o700, chmod(dir, 0o700) != 0 {
            throw SocketError.system(call: "chmod", errno: errno)
        }
    }

    private static func makeParents(of dir: String) throws {
        let parent = (dir as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != dir else {
            throw SocketError.unsafeDirectory(path: dir, why: "not an absolute path")
        }
        var info = stat()
        if stat(parent, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else { throw SocketError.unsafeDirectory(path: parent, why: "not a folder") }
            return
        }
        guard errno == ENOENT else { throw SocketError.system(call: "stat", errno: errno) }
        try makeParents(of: parent)
        if mkdir(parent, 0o700) != 0, errno != EEXIST { throw SocketError.system(call: "mkdir", errno: errno) }
    }

    public static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }
}

extension timeval {
    /// Whole seconds in `tv_sec` and the rest in `tv_usec`, always under a million: setsockopt rejects a
    /// timeval with `tv_usec` of a million or more.
    public init(seconds: Double) {
        let clamped = max(0, seconds)
        let whole = clamped.rounded(.down)
        self.init(tv_sec: Int(whole), tv_usec: Int32(min(999_999, ((clamped - whole) * 1_000_000).rounded(.down))))
    }
}
