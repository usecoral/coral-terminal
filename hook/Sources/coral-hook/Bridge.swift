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

// The stdio bridge: a link to Coral carried by any exec-style channel (`docker exec -i`, Tailscale SSH)
// instead of an ssh `-R` socket forward. `--bridge <id>` runs on the server and listens where the hook
// looks for links (~/.coral/run/<id>.sock); `--bridge-client -- <command…>` runs on the Mac, spawns that
// command and turns each bridged connection into one to Coral's socket. Its pid is the peer Coral sees,
// so it connects itself. Both are one poll() loop; every connection is a numbered channel in Frames.swift.

/// Per-channel cap on bytes waiting for a slow reader; past it the channel is closed rather than grown.
private let channelBufferLimit = 4 << 20
/// Connections stop being read while this much waits to go out over the link.
private let linkHighWater = 1 << 20
/// `--bridge-client`: at most this many channels connect to Coral at once; an OPEN past it is closed at once.
private let maxChannels = 128

private let typeMask: UInt32 = 0o170000
private let typeSocket: UInt32 = 0o140000

// MARK: - fds and signals

private func setNonBlocking(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
}

private func setCloseOnExec(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFD)
    if flags >= 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
}

/// Non-blocking only for pipes and sockets: making a shared terminal non-blocking would break the shell.
private func setNonBlockingIfStream(_ fd: Int32) {
    var st = stat()
    guard fstat(fd, &st) == 0 else { return }
    let type = UInt32(st.st_mode) & typeMask
    if type == 0o010000 || type == typeSocket { setNonBlocking(fd) }
}

/// Signals reach the poll loop through a pipe: the handler may only write(2).
nonisolated(unsafe) private var signalPipeWrite: Int32 = -1

private func installSignalPipe(_ signals: [Int32]) -> Int32? {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return nil }
    for fd in fds { setNonBlocking(fd); setCloseOnExec(fd) }
    signalPipeWrite = fds[1]
    for sig in signals {
        _ = signal(sig) { sig in
            var byte = UInt8(truncatingIfNeeded: sig)
            _ = write(signalPipeWrite, &byte, 1)
        }
    }
    return fds[0]
}

/// The signals that arrived since the last call.
private func drainSignals(_ fd: Int32) -> [Int32] {
    var buffer = [UInt8](repeating: 0, count: 64)
    var found: [Int32] = []
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n <= 0 { return found }
        found += buffer[0..<n].map { Int32($0) }
    }
}

private func fail(_ message: String) -> Never {
    _ = writeAll(2, Data("coral-hook: \(message)\n".utf8))
    exit(1)
}

private func readyFor(_ revents: Int16, _ mask: Int32) -> Bool { Int32(revents) & mask != 0 }

// MARK: - The multiplexer

private final class Channel {
    let id: UInt32
    let fd: Int32
    var pending = ByteQueue()   // from the link, waiting for the connection to take it
    var reading = true          // the connection hasn't sent EOF yet
    var peerEOF = false         // the far side sent EOF: shut our write side once `pending` drains
    var shut = false
    var closing = false         // the far side sent CLOSE: close once `pending` drains

    init(id: UInt32, fd: Int32) { self.id = id; self.fd = fd }
}

private enum Ended { case link, protocolError, signal(Int32), child }

private final class Mux {
    let inFD: Int32
    let outFD: Int32
    let signalFD: Int32
    var input = ByteQueue()
    var output = ByteQueue()
    var channels: [UInt32: Channel] = [:]
    var order: [UInt32] = []
    /// `--bridge`: accepts hooks and numbers them. `--bridge-client`: connects each OPEN to Coral.
    var listener: Int32 = -1
    var nextChannel: UInt32 = 1
    var coralSocket: String?
    /// `--bridge-client`: SIGCHLD reaps here.
    var reapChild: (() -> Bool)?

    init(inFD: Int32, outFD: Int32, signalFD: Int32) {
        self.inFD = inFD; self.outFD = outFD; self.signalFD = signalFD
    }

    func send(_ type: FrameType, _ channel: UInt32) { appendFrame(&output, type, channel) }

    func add(_ fd: Int32, id: UInt32) {
        setNonBlocking(fd)
        setCloseOnExec(fd)
        channels[id] = Channel(id: id, fd: fd)
        order.append(id)
    }

    /// Closes a channel; `notify` tells the far side, which never hears about a CLOSE it sent itself.
    func drop(_ ch: Channel, notify: Bool) {
        close(ch.fd)
        channels[ch.id] = nil
        order.removeAll { $0 == ch.id }
        if notify { send(.close, ch.id) }
    }

    func closeAll() {
        for id in order { if let ch = channels[id] { close(ch.fd) } }
        channels = [:]
        order = []
    }

    /// Advances a channel's half-closes, closing it when both directions are done.
    func settle(_ ch: Channel) {
        guard channels[ch.id] != nil, ch.pending.isEmpty else { return }
        if ch.closing { drop(ch, notify: false); return }
        if ch.peerEOF, !ch.shut {
            shutdown(ch.fd, Int32(SHUT_WR))
            ch.shut = true
        }
        if ch.shut, !ch.reading { drop(ch, notify: true) }
    }

    func handle(type: UInt8, channel: UInt32, payload: [UInt8]) {
        guard let type = FrameType(rawValue: type) else { return }  // unknown types are for later versions
        if type == .open {
            guard let path = coralSocket, channels[channel] == nil else { return }
            guard channels.count < maxChannels else { send(.close, channel); return }
            guard let fd = connectUnixSocket(path) else { send(.close, channel); return }
            add(fd, id: channel)
            return
        }
        // Frames for a channel already gone (both sides may close at once) are dropped.
        guard let ch = channels[channel] else { return }
        switch type {
        case .data:
            guard !ch.peerEOF, !ch.closing else { return }
            ch.pending.append(contentsOf: payload)
            guard ch.pending.flush(to: ch.fd) else { drop(ch, notify: true); return }
            if ch.pending.count > channelBufferLimit { drop(ch, notify: true); return }
        case .eof:
            ch.peerEOF = true
        case .close:
            ch.closing = true
            ch.reading = false
        case .open:
            break
        }
        settle(ch)
    }

    func acceptAll() {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                return
            }
            #if canImport(Darwin)
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            #endif
            let id = nextChannel
            nextChannel &+= 1
            add(fd, id: id)
            send(.open, id)
        }
    }

    /// Reads one chunk from a connection into a DATA frame, or its EOF into an EOF frame.
    func pump(_ ch: Channel) {
        var buffer = [UInt8](repeating: 0, count: maxFramePayload)
        let n = read(ch.fd, &buffer, buffer.count)
        if n < 0 {
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { return }
            drop(ch, notify: true)
            return
        }
        if n == 0 {
            ch.reading = false
            send(.eof, ch.id)
            settle(ch)
            return
        }
        buffer.withUnsafeBytes { appendFrame(&output, .data, ch.id, UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
    }

    func run() -> Ended {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let throttled = output.count >= linkHighWater
            var fds = [pollfd(fd: signalFD, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: inFD, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: output.isEmpty ? -1 : outFD, events: Int16(POLLOUT), revents: 0),
                       pollfd(fd: listener, events: throttled ? 0 : Int16(POLLIN), revents: 0)]
            let ids = order
            for id in ids {
                let ch = channels[id]!
                var events: Int32 = 0
                if ch.reading, !throttled { events |= Int32(POLLIN) }
                if !ch.pending.isEmpty { events |= Int32(POLLOUT) }
                fds.append(pollfd(fd: ch.fd, events: Int16(events), revents: 0))
            }
            if poll(&fds, nfds_t(fds.count), -1) < 0 {
                if errno == EINTR { continue }
                return .link
            }

            if fds[0].revents != 0 {
                for sig in drainSignals(signalFD) {
                    if sig == SIGCHLD {
                        if reapChild?() == true { return .child }
                    } else {
                        return .signal(sig)
                    }
                }
            }

            if readyFor(fds[1].revents, Int32(POLLIN | POLLHUP | POLLERR | POLLNVAL)) {
                let n = read(inFD, &buffer, buffer.count)
                if n < 0, errno != EINTR, errno != EAGAIN, errno != EWOULDBLOCK { return .link }
                if n == 0 { return .link }
                if n > 0 {
                    input.append(contentsOf: buffer[0..<n])
                    parsing: while true {
                        switch nextFrame(&input) {
                        case .needMore: break parsing
                        case .invalid: return .protocolError
                        case let .frame(type, channel, payload): handle(type: type, channel: channel, payload: payload)
                        }
                    }
                }
            }

            if fds[2].revents != 0, !output.flush(to: outFD) { return .link }

            if readyFor(fds[3].revents, Int32(POLLIN)) { acceptAll() }

            for (i, id) in ids.enumerated() {
                let revents = fds[4 + i].revents
                guard revents != 0, let ch = channels[id] else { continue }
                if readyFor(revents, Int32(POLLOUT | POLLERR | POLLHUP)), !ch.pending.isEmpty {
                    guard ch.pending.flush(to: ch.fd) else { drop(ch, notify: true); continue }
                    settle(ch)
                    guard channels[id] != nil else { continue }
                }
                if ch.reading, readyFor(revents, Int32(POLLIN | POLLHUP | POLLERR)) {
                    pump(ch)
                } else if !ch.reading, readyFor(revents, Int32(POLLHUP | POLLERR)) {
                    // The connection is gone entirely (a held hook was killed): nothing more can reach it.
                    drop(ch, notify: !ch.closing)
                }
            }

            // Write what this round produced now rather than a poll later.
            if !output.isEmpty, !output.flush(to: outFD) { return .link }
        }
    }
}

// MARK: - Sockets

/// A connected, close-on-exec Unix stream socket, or nil.
private func connectUnixSocket(_ path: String) -> Int32? {
    guard let fd = connectUnix(path) else { return nil }
    setCloseOnExec(fd)
    return fd
}

private func unixAddress(_ path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count <= capacity else { return nil }
    withUnsafeMutablePointer(to: &addr.sun_path) {
        $0.withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
            for (i, c) in bytes.enumerated() { dst[i] = c }
        }
    }
    return addr
}

/// `~/.coral/run`, held to the rules the hook reads it by (Transport.swift): `~/.coral` and `run` are real
/// directories of ours, private to us. One we make here is set to 0700; an existing one is never loosened
/// or taken over, only refused.
private func runDirectory() -> String {
    guard let home = homeDirectory() else { fail("no home directory") }
    for dir in [home + "/.coral", home + "/.coral/run"] {
        if mkdir(dir, 0o700) == 0 { _ = chmod(dir, 0o700) }
        guard isPrivateDirectory(dir) else { fail("\(dir) must be a directory of this user with mode 0700") }
    }
    return home + "/.coral/run"
}

/// Listens at `path`. A socket file already there is taken over only when nothing answers it. The socket is
/// made at `<path>.tmp` and renamed into place once it listens, so a hook never finds a file that refuses
/// (and deletes it) while the bridge is still starting.
private func listenUnix(_ path: String) -> (fd: Int32, inode: UInt64) {
    var st = stat()
    if lstat(path, &st) == 0 {
        guard UInt32(st.st_mode) & typeMask == typeSocket else { fail("\(path) exists and is not a socket") }
        if let fd = connectUnix(path) {
            close(fd)
            fail("another bridge is live at \(path)")
        }
        guard errno == ECONNREFUSED else { fail("\(path): \(String(cString: strerror(errno)))") }
    }
    let tmp = path + ".tmp"
    if lstat(tmp, &st) == 0 {
        guard UInt32(st.st_mode) & typeMask == typeSocket else { fail("\(tmp) exists and is not a socket") }
        unlink(tmp)  // a bridge that died while starting
    }
    guard var addr = unixAddress(tmp) else { fail("socket path too long: \(tmp)") }
    #if canImport(Darwin) || canImport(Musl)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    guard fd >= 0 else { fail("socket: \(String(cString: strerror(errno)))") }
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0 else { fail("bind \(tmp): \(String(cString: strerror(errno)))") }
    guard chmod(tmp, 0o600) == 0, listen(fd, 64) == 0 else {
        let message = String(cString: strerror(errno))
        unlink(tmp)
        fail("listen \(tmp): \(message)")
    }
    // rename() replaces a stale socket at `path` in one step.
    guard rename(tmp, path) == 0, lstat(path, &st) == 0 else {
        let message = String(cString: strerror(errno))
        unlink(tmp)
        fail("rename to \(path): \(message)")
    }
    setNonBlocking(fd)
    setCloseOnExec(fd)
    return (fd, UInt64(st.st_ino))
}

// MARK: - Modes

/// `coral-hook --bridge <id>`: on the server, carries every hook that connects to ~/.coral/run/<id>.sock
/// over stdin/stdout. When the link ends, every connection closes, so held hooks fail open.
func runBridge(_ id: String) -> Never {
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-".utf8)
    guard (1...32).contains(id.utf8.count), id.utf8.allSatisfy(allowed.contains), id != ".", id != ".." else {
        fail("bad bridge id")
    }
    guard let signalFD = installSignalPipe([SIGTERM, SIGHUP, SIGINT]) else { fail("pipe failed") }
    let path = runDirectory() + "/" + id + ".sock"
    let (listener, inode) = listenUnix(path)
    setNonBlockingIfStream(0)
    setNonBlockingIfStream(1)

    let mux = Mux(inFD: 0, outFD: 1, signalFD: signalFD)
    mux.listener = listener
    let ended = mux.run()
    mux.closeAll()
    // Only our own socket: a newer bridge with the same id may have taken the name over.
    var st = stat()
    if lstat(path, &st) == 0, UInt64(st.st_ino) == inode { unlink(path) }
    if case .protocolError = ended { exit(1) }
    exit(0)
}

/// `coral-hook --bridge-client [--socket <path>] -- <command…>`: on the Mac, runs the command that starts
/// `--bridge` on the far side and connects each channel it opens to Coral's socket.
func runBridgeClient(_ args: [String]) -> Never {
    guard let dash = args.firstIndex(of: "--"), dash + 1 < args.count else {
        fail("usage: coral-hook --bridge-client [--socket <path>] -- <command> [args…]")
    }
    var socketPath = (homeDirectory() ?? "") + "/Library/Application Support/Coral/coral.sock"
    if let i = args[..<dash].firstIndex(of: "--socket"), i + 1 < dash { socketPath = args[i + 1] }
    let command = Array(args[(dash + 1)...])
    guard command[0].hasPrefix("/") else { fail("the command needs an absolute path") }

    guard let signalFD = installSignalPipe([SIGTERM, SIGHUP, SIGINT, SIGCHLD]) else { fail("pipe failed") }
    var toChild: [Int32] = [0, 0], fromChild: [Int32] = [0, 0]
    guard pipe(&toChild) == 0, pipe(&fromChild) == 0 else { fail("pipe failed") }
    setCloseOnExec(toChild[1])
    setCloseOnExec(fromChild[0])
    guard let pid = spawn(command, stdin: toChild[0], stdout: fromChild[1]) else {
        fail("can't run \(command[0]): \(String(cString: strerror(errno)))")
    }
    close(toChild[0])
    close(fromChild[1])
    exitWhenStdinCloses()

    let mux = Mux(inFD: fromChild[0], outFD: toChild[1], signalFD: signalFD)
    mux.coralSocket = socketPath
    var status: Int32?
    mux.reapChild = {
        var s: Int32 = 0
        guard waitpid(pid, &s, WNOHANG) == pid else { return false }
        status = s
        return true
    }
    let ended = mux.run()
    mux.closeAll()
    close(toChild[1])
    close(fromChild[0])

    switch ended {
    case .signal:
        kill(pid, SIGTERM)
        if status == nil { status = waitBriefly(pid) }
        exit(0)
    case .protocolError:
        kill(pid, SIGTERM)
        _ = waitBriefly(pid)
        exit(1)
    case .link, .child:
        // The child's stdout ended; it exits on its own, or is told to after a grace period.
        if status == nil { status = waitBriefly(pid) }
        if status == nil {
            kill(pid, SIGTERM)
            var s: Int32 = 0
            status = waitpid(pid, &s, 0) == pid ? s : nil
        }
        guard let s = status, s & 0x7F == 0 else { exit(1) }
        exit((s >> 8) & 0xFF)
    }
}

/// Coral holds a pipe to our stdin and never writes to it, so EOF there means Coral is gone (quit or crashed).
/// The link must go with it, or it outlives Coral and keeps the container's socket alive. A thread waits for that
/// and raises SIGTERM, which the loop already handles; only for a pipe (a test's /dev/null would end at once).
private func exitWhenStdinCloses() {
    var st = stat()
    guard fstat(0, &st) == 0, UInt32(st.st_mode) & 0o170000 == 0o010000 else { return }
    #if canImport(Glibc)
    var thread = pthread_t()
    #else
    var thread: pthread_t? = nil  // an opaque pointer on Darwin and musl
    #endif
    _ = pthread_create(&thread, nil, { _ in
        var byte: UInt8 = 0
        while true {
            let n = read(0, &byte, 1)
            if n == 0 || (n < 0 && errno != EINTR) { break }
        }
        kill(getpid(), SIGTERM)
        return nil
    }, nil)
}

/// The child's wait status if it exits within ~3 s.
private func waitBriefly(_ pid: pid_t) -> Int32? {
    for _ in 0..<60 {
        var s: Int32 = 0
        let r = waitpid(pid, &s, WNOHANG)
        if r == pid { return s }
        if r < 0, errno != EINTR { return nil }
        _ = poll(nil, 0, 50)
    }
    return nil
}

/// posix_spawn with the given fds as stdin/stdout (stderr shared), our environment, and default signal
/// handling (we ignore SIGPIPE; the child shouldn't inherit that).
private func spawn(_ argv: [String], stdin: Int32, stdout: Int32) -> pid_t? {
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
    posix_spawn_file_actions_adddup2(&actions, stdin, 0)
    posix_spawn_file_actions_adddup2(&actions, stdout, 1)
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for sig in [SIGPIPE, SIGTERM, SIGHUP, SIGINT, SIGCHLD] { sigaddset(&defaults, sig) }
    var noMask = sigset_t()
    sigemptyset(&noMask)
    posix_spawnattr_setsigdefault(&attr, &defaults)
    posix_spawnattr_setsigmask(&attr, &noMask)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

    let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    let cEnv: [UnsafeMutablePointer<CChar>?] =
        ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { for p in cArgs + cEnv { free(p) } }
    var pid: pid_t = 0
    let r = posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv)
    guard r == 0 else { errno = r; return nil }
    return pid
}

/// `coral-hook --relay-unix <path>`: stdin to the socket, the socket to stdout. Lets Coral reach an agent's
/// inbox socket inside a container through `docker exec`. Buffered both ways, so a peer that answers while
/// it's still being written to can't deadlock it.
/// 2: has `--bridge`, `--bridge-client`, `--relay-unix [--send-only]` and `--version`.
/// 3: falls back to `~/.coral/run/relay.sock` and starts `~/.coral/bin/coral-relay --serve` (relay mode).
let hookProtocolVersion = 3

func runRelayUnix(_ path: String, sendOnly: Bool = false) -> Never {
    guard let fd = connectUnix(path) else { exit(1) }
    setNonBlocking(fd)
    setNonBlockingIfStream(0)
    setNonBlockingIfStream(1)
    var buffer = [UInt8](repeating: 0, count: 65536)
    var toSocket = ByteQueue(), toStdout = ByteQueue()
    var stdinOpen = true, shut = false
    while true {
        if !stdinOpen, toSocket.isEmpty, !shut {
            shutdown(fd, Int32(SHUT_WR))
            shut = true
            if sendOnly { exit(0) }
        }
        var socketEvents: Int32 = toStdout.count < linkHighWater ? Int32(POLLIN) : 0
        if !toSocket.isEmpty { socketEvents |= Int32(POLLOUT) }
        var fds = [pollfd(fd: stdinOpen && toSocket.count < linkHighWater ? 0 : -1, events: Int16(POLLIN), revents: 0),
                   pollfd(fd: fd, events: Int16(socketEvents), revents: 0),
                   pollfd(fd: toStdout.isEmpty ? -1 : 1, events: Int16(POLLOUT), revents: 0)]
        if poll(&fds, 3, -1) < 0 {
            if errno == EINTR { continue }
            exit(1)
        }
        if readyFor(fds[0].revents, Int32(POLLIN | POLLHUP | POLLERR | POLLNVAL)) {
            let n = read(0, &buffer, buffer.count)
            if n > 0 {
                toSocket.append(contentsOf: buffer[0..<n])
            } else if n == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) {
                stdinOpen = false
            }
        }
        if fds[1].revents != 0, !toSocket.isEmpty, !toSocket.flush(to: fd) { exit(1) }
        if readyFor(fds[1].revents, Int32(POLLIN | POLLHUP | POLLERR)) {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 {
                // The far end is done: hand over what's left, then stop.
                while !toStdout.isEmpty {
                    guard toStdout.flush(to: 1) else { exit(1) }
                    if !toStdout.isEmpty { var out = pollfd(fd: 1, events: Int16(POLLOUT), revents: 0); _ = poll(&out, 1, -1) }
                }
                exit(0)
            }
            if n > 0 {
                toStdout.append(contentsOf: buffer[0..<n])
            } else if errno != EINTR, errno != EAGAIN, errno != EWOULDBLOCK {
                exit(1)
            }
        }
        if !toStdout.isEmpty, !toStdout.flush(to: 1) { exit(1) }
    }
}
