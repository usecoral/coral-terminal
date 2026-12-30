import CryptoKit
import Darwin
import Dispatch
import Foundation
import os
import TerminalKit

/// Never log terminal contents.
let log = Logger(subsystem: "app.usecoral.Terminal", category: "pty-host")

/// Owns how clients reach it (the Unix socket, or the launchd XPC listeners: `startXPC`), every session and every
/// client. Everything runs on the main queue, so nothing here locks and nothing may block.
@MainActor
final class Host {
    /// `create.argv` and `create.env` run what a client names, so only Debug builds (the tests) take them.
    #if DEBUG
    static let allowsOverrides = true
    #else
    static let allowsOverrides = false
    #endif

    /// How long a closed session's id is remembered (`tombstones`).
    static let tombstoneLife: Duration = .seconds(600)

    /// How long after a watched session's output or input its terminal mode is read again. A PTY's termios has no
    /// change notification, but a password prompt always writes output (its prompt, the echo of the line that ran it)
    /// and ends after input, so a check after each burst sees both edges and nothing runs while the session is idle.
    static let inputModeRecheck: DispatchTimeInterval = .milliseconds(100)

    /// How long a stream the XPC listener handed out may stay without a hello before it is closed: a peer that took
    /// its end and went quiet must not hold off the idle exit forever. Socket clients have no such limit.
    static let xpcHelloTimeout: TimeInterval = 5

    /// How long a starting host waits for the lock. A host exiting idle lets go of it a moment after removing
    /// its socket, and the window that found no socket in that gap starts a host that must not give up.
    static let lockWait: Duration = .seconds(2)

    /// T0.13: how long a host told to stop holds its sessions for the app's answer (`Message.stopping`). launchd kills
    /// the job at the plist's `ExitTimeOut` (30 s) after the signal; the rest is for the hand-over (`handOverBudget`).
    static let stopAnswerWindow: TimeInterval = 20
    /// From the signal, when the hand-over must be done, whatever is left: short of `ExitTimeOut`, so this host ends
    /// what didn't move itself instead of launchd killing it mid-move.
    static let handOverBudget: TimeInterval = 28
    /// The longest any one step of the hand-over waits (the socket host starting, each answer), within the budget.
    static let handOverTimeout: TimeInterval = 3
    /// How long the sessions may take to stop reading before the hand-over goes on without the late ones.
    static let readStopWait: TimeInterval = 1
    /// What a session that ends because the user switched the agent off shows in its window.
    static let stoppedNote = "\r\n[Stopped: Coral Terminal was switched off in Login Items]\r\n"

    let socketPath: String
    private let idleExit: TimeInterval
    private let peers: PeerPolicy
    /// This host's own executable: a listener at the socket path counts as a running host only if it is this.
    private let executable: String
    /// Debug only: a file the idle timer creates and then waits on until the test removes it (`idleGate`).
    private let idleGate: String?
    /// Serving launchd's Mach names instead of the socket (`startXPC`). Then there is no socket and no lock: launchd
    /// runs one copy of the job and starts it again for the next message after it exits.
    private var xpc: HostXPCService?
    /// Set by `retireWhenIdle` (an app of another build): clients no longer keep this host, only sessions do.
    private(set) var retiring = false
    /// Set once `upgradeInPlace` began: no new session until the exec (or, if it fails, until the sessions are back).
    private var execing = false
    /// L6: the listening socket and path lock the image before this one kept open across its exec (`start`).
    var resumedListener: (listener: Int32, lock: Int32)?
    /// T8.2: what seals this socket host's exec state (`ExecSeal`), read from the keychain at start. A Release socket
    /// host without it can't replace itself in place: the new image would refuse an unsealed state.
    var sealKey: SymmetricKey?
    /// Whether this socket host's exec state goes sealed (`sealKey`): every team-signed Release socket host, and a
    /// tagged dev build testing an update (CORAL_TERMINAL_TEST_SEAL=1). Set once at start.
    var sealsExecState = false
    /// The keychain item `sealKey` comes from (`ExecSeal.service`).
    var sealService = HostAgent.releaseLabel
    /// Started by launchd as the agent's job: the new image trusts its state by launchd's record, never a seal.
    var provenByLaunchd = false
    /// The key is still being read (off the main thread at start); an update meanwhile waits for it.
    var sealKeyPending = false
    private var upgradeWaitsForKey = false
    /// Where this host hands its sessions when it is told to stop and the app answers "keep" (T0.13): this bundle's
    /// socket host, which the app started. Nil: sessions end on a stop, as they always did (a socket host).
    var handOverPath: String?
    /// How long a stop waits for the app's answer: `stopAnswerWindow`, shorter only in Debug tests
    /// (`--test-stop-window`).
    var stopWindow = Host.stopAnswerWindow
    /// T0.13: told to stop, holding the sessions for the app's answer (`waiting`, with the timer that ends them), or
    /// moving them (`handingOver`). New sessions are refused meanwhile.
    private enum Stop {
        case waiting(DispatchWorkItem)
        case handingOver
    }
    private var stop: Stop?

    /// This host's own path and this bundle's `Contents/Helpers/coral-pty-host`: under launchd a socket host of the
    /// same bundle can run too, and nothing in either's sessions may reach this one (`runsInsideSession`).
    private lazy var hostPaths: Set<String> = {
        let contents = ((peers.appPath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let bundleHost = PeerPolicy.realPath(contents + "/Helpers/coral-pty-host")
        return Set([executable] + (bundleHost.map { [$0] } ?? []))
    }()
    /// When the stop signal came: the answer window and the hand-over budget count from it.
    private var stopSignalAt: Date?
    private var listener: Int32 = -1
    private var lockFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var signalSources: [DispatchSourceSignal] = []
    private var sessions: [UUID: Session] = [:]
    private var connections: [Int: Connection] = [:]
    /// Every ask held for every session (T0.12 step 2).
    private let asks = AskTable()
    /// This host's hook socket (T0.14), next to its session socket (`HostSocket.hookPath`).
    private var hookListener: HookListener?

    /// Serves this host's own hook socket: `agent` for the launchd agent's host, whose name differs from the socket
    /// host's of the same copy. Dead hook sockets of hosts that are gone are removed first.
    func startHookListener(agent: Bool, anySession: Bool = false) throws {
        let path = HostSocket.hookPath(hostSocket: socketPath, agent: agent)
        let swept = HostSocket.removeDeadHookSockets(in: (path as NSString).deletingLastPathComponent)
        if swept > 0 { log.info("Removed \(swept) hook sockets nothing listened on") }
        let listener = HookListener(path: path, asks: asks, sessionForTTY: { [unowned self] tty in
            self.sessions.values.first { $0.ttyName == tty }?.id
        }, ownTTYs: { [unowned self] in
            self.sessions.values.compactMap { $0.disposed ? nil : $0.ttyName }
        }, foregroundPID: { [unowned self] id in
            self.sessions[id].flatMap { $0.disposed ? nil : Describe.foreground(master: $0.master)?.pid }
        })
        listener.anySession = anySession
        try listener.start()
        hookListener = listener
    }

    /// The launchd agent's face socket (P8.12, `HostSocket.faceAgentPath`): only `coral-terminal` is served on it.
    private var faceListener: Int32 = -1
    private var faceSource: DispatchSourceRead?
    private var faceSocketPath: String?
    /// The face socket's file as bound: only that file is removed at exit, never one another host put there since.
    private var faceSocketFile: (dev: dev_t, ino: ino_t)?
    /// Face connections taken at once, in all and per process (`FaceAdmission`); more are closed at accept (each could
    /// keep the host from its idle exit). AS1: an agent's MCP server holds one per tool call, a wait for up to 15
    /// minutes, so several leads need room, and no one of them may take it all.
    static let faceAdmission = FaceAdmission()

    /// Whether a face from `pid` may connect now (`faceAdmission`).
    private func admitsFace(_ pid: pid_t) -> Bool {
        let open = connections.values.filter { $0.isFace && !$0.isClosed }.map(\.pid)
        guard Self.faceAdmission.admits(pid: pid, open: open) else {
            log.error("Refused pid \(pid) as the agent face: \(open.count) face connections are open, \(open.filter { $0 == pid }.count) of them its own")
            return false
        }
        return true
    }

    /// The agent's host serves the app over XPC only; this lets the agent face (`coral-terminal`) reach it too. A file
    /// left at the path by a host that is gone is replaced; one something answers on, or not a socket of this user, is
    /// left alone and this throws.
    func startFaceListener() throws {
        let path = HostSocket.faceAgentPath(hostSocket: socketPath)
        do {
            _ = try HostSocket.address(for: path)
            try HostSocket.prepareDirectory((path as NSString).deletingLastPathComponent)
            // Another of this bundle's hosts answering here keeps it; anything else listening is taken over, as the
            // session socket does.
            if let fd = try? HostSocket.connect(to: path, expectedListener: executable) {
                close(fd)
                throw StartError.alreadyRunning(path)
            }
            var st = stat()
            if lstat(path, &st) == 0 {
                guard UInt32(st.st_mode) & UInt32(S_IFMT) == UInt32(S_IFSOCK), st.st_uid == getuid() else {
                    throw StartError.alreadyRunning(path)
                }
                unlink(path)
            }
            var addr = try HostSocket.address(for: path)
            let fd = try HostSocket.makeSocket()
            let oldMask = umask(0o177)
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            umask(oldMask)
            guard bound == 0 else {
                let code = errno
                close(fd)
                throw SocketError.system(call: "bind", errno: code)
            }
            chmod(path, 0o600)
            var bound_ = stat()
            faceSocketFile = lstat(path, &bound_) == 0 ? (bound_.st_dev, bound_.st_ino) : nil
            guard listen(fd, 16) == 0 else {
                let code = errno
                close(fd)
                throw SocketError.system(call: "listen", errno: code)
            }
            HostSocket.setNonBlocking(fd)
            faceListener = fd
            faceSocketPath = path
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptFaces() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            faceSource = source
            log.info("Agent face on \(path, privacy: .public)")
        } catch let error as SocketError {
            throw StartError.socket(error)
        }
    }

    /// Stops the hook and face sockets and removes their files: only right before exit.
    private func stopSideListeners() {
        hookListener?.stop()
        faceSource?.cancel()
        faceSource = nil
        faceListener = -1
        if let path = faceSocketPath, let file = faceSocketFile {
            var st = stat()
            if lstat(path, &st) == 0, st.st_dev == file.dev, st.st_ino == file.ino { unlink(path) }
        }
        faceSocketPath = nil
        faceSocketFile = nil
    }

    /// Whether the face socket is served now (for the exec hand-off's fallbacks, which start it again).
    private var servesFace: Bool { faceSocketPath != nil }

    /// Starts the face socket again after an exec hand-off that didn't happen, when it was served before.
    private func restartFaceListener(if wasServing: Bool) {
        guard wasServing else { return }
        do {
            try startFaceListener()
        } catch {
            log.error("Couldn't serve the face socket again: \(String(describing: error), privacy: .public); coral-terminal can't reach this host")
        }
    }

    /// In a team-signed build the face must carry our signature too, not only sit at the path (as the app must).
    private func faceRefusal(_ fd: Int32, path: String?) -> String? {
        guard let path else { return "no path" }
        return SignedPeer.refusal(fd: fd, executable: path, identifier: HostIdentity.faceID, name: "coral-terminal", pinned: false)
    }

    /// Accepts on the face socket: the agent face only (`PeerPolicy.Verdict.face`), every other peer closed unread.
    private func acceptFaces() {
        guard faceListener >= 0 else { return }
        while true {
            let fd = accept(faceListener, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                if errno == EMFILE || errno == ENFILE {
                    // Out of fds: the backlog stays readable, so pause the source a moment rather than spin on it.
                    log.error("accept on the face socket failed (\(errno)); pausing it for a second")
                    if let source = faceSource {
                        source.suspend()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { source.resume() }
                    }
                } else if errno != EAGAIN {
                    log.error("accept on the face socket failed (\(errno))")
                }
                return
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            guard let uid = HostSocket.peerUID(fd), HostSocket.isAllowedPeer(uid: uid) else {
                close(fd)
                continue
            }
            let peer = peers.check(fd)
            guard peer.verdict == .face else {
                // Another host's probe at start (`startFaceListener`) is no refusal worth an error.
                if peer.verdict == .host {
                    log.debug("A host probed the face socket")
                } else {
                    log.error("Refused pid \(peer.pid) on the face socket (\(peer.path ?? "unknown", privacy: .public)): not the agent face")
                }
                close(fd)
                continue
            }
            if let why = faceRefusal(fd, path: peer.path) {
                log.error("Refused pid \(peer.pid) on the face socket: \(why, privacy: .public)")
                close(fd)
                continue
            }
            guard admitsFace(peer.pid) else {
                close(fd)
                continue
            }
            serve(fd: fd, pid: peer.pid, isApp: false, isFace: true, helloTimeout: Self.xpcHelloTimeout)
        }
    }

    /// What `coral-terminal state`, `wait` and every act are told in Release until the person turns the face on.
    static let faceStateOff = "The agent face is off: turn on Settings › Agents › Agents can start agents"

    /// AS1: the last `faceConfig` from any app. Reading every session's state and acting on other tabs is a setting
    /// the person turns on (consent): Release serves the face only while an app said it is on.
    private var faceConfigOn = false
    private var faceOn: Bool {
        #if DEBUG
        true
        #else
        faceConfigOn
        #endif
    }

    /// P8.2: an outside agent's share asks, one at a time (`ShareRelay`).
    private let shares = ShareRelay()
    /// The read-only agent face (T0.12 step 3).
    private lazy var face: FaceBoard = {
        let board = FaceBoard { [unowned self] in self.faceSnapshot() }
        asks.onChange = { [weak board] in board?.refresh() }
        asks.onState = { [weak board] _ in board?.refresh() }
        return board
    }()
    /// AS1: the face's acts on other tabs (`FaceActRouter`).
    private lazy var faceActs = FaceActRouter(board: face, knows: { [unowned self] id in self.sessions[id] != nil })
    private var nextConnectionID = 1
    private var idleTimer: DispatchWorkItem?
    /// Looks at every session's foreground process each `foregroundEvery` (T0.15).
    private var foregroundWatch: DispatchSourceTimer?
    /// The foreground process each session had at the last look, and the agent it is: a new process (or the same pid
    /// after an exec) is looked at again.
    private var foregroundSeen: [UUID: (pid: pid_t, name: String)] = [:]
    static let foregroundEvery: DispatchTimeInterval = .seconds(1)
    /// Ids closed by `close` in the last `tombstoneLife`. A window that closes before its feed has created the
    /// session sends `close` first; a create that comes after it must not start an orphan shell.
    private var tombstones: [UUID: ContinuousClock.Instant] = [:]
    /// The password-prompt state last sent for each watched session (`Message.inputMode`).
    private var sentModes: [UUID: Bool] = [:]
    /// One coalesced recheck of every watched session (`inputModeRecheck`), pending only after recent activity.
    private var modeCheck: DispatchWorkItem?
    /// Activity came after `modeCheck` was scheduled, so it schedules one more: the last check always comes at least
    /// `inputModeRecheck` after the last output or input.
    private var modeCheckAgain = false
    #if DEBUG
    /// Debug only (`--test-mode-check-log`): a file that gets one byte per prompt check, so a test can see that none
    /// run while nothing happens.
    var modeCheckLog: String?
    /// Debug only (`--test-no-app`): no peer counts as the app, so a test inside the app can see what any other peer
    /// is refused. It only takes rights away.
    var noPeerIsApp = false
    #endif
    /// A mod's command tab is taken only from a stream the XPC listener handed out (P2.4): always in Release; in Debug
    /// only with `--test-command-xpc-only`, so the socket tests can start one and a test can see the Release rule.
    #if DEBUG
    var commandNeedsXPC = false
    #else
    let commandNeedsXPC = true
    #endif

    init(socketPath: String, idleExit: TimeInterval, peers: PeerPolicy, executable: String, idleGate: String? = nil) {
        self.socketPath = socketPath
        self.idleExit = idleExit
        self.peers = peers
        self.executable = executable
        self.idleGate = idleGate
    }

    enum StartError: Error, CustomStringConvertible {
        case alreadyRunning(String)
        case socket(SocketError)

        var description: String {
            switch self {
            case .alreadyRunning(let path): "Another coral-pty-host is already serving \(path)"
            case .socket(let error): error.description
            }
        }
    }

    func start() throws {
        do {
            // A path too long for a socket fails here, before any folder is made.
            _ = try HostSocket.address(for: socketPath)
            try HostSocket.prepareDirectory((socketPath as NSString).deletingLastPathComponent)
        } catch let error as SocketError {
            throw StartError.socket(error)
        }
        if let resumed = resumedListener {
            lockFD = resumed.lock
            resumedListener = nil
            // L6 kept the socket bound at the path across the exec. But the kernel tells a client which binary last
            // used a listener (`LOCAL_PEERUUID`, O1.6a), and every connection accepted on the kept one names the image
            // before: after an update to another binary, no window would take this host (MS0.2b). So a fresh
            // listener goes in at the path, by rename, so the path never goes missing. What already waits on the kept
            // one is served (with the same binary it passes as before; a window refused connects again, `HostFeed`),
            // then it closes. A failed swap keeps it.
            let temp = (socketPath as NSString).deletingPathExtension + ".new"
            unlink(temp)
            if let fresh = try? boundListener(at: temp) {
                if rename(temp, socketPath) == 0 {
                    HostSocket.setNonBlocking(resumed.listener)
                    acceptAll(on: resumed.listener)
                    close(resumed.listener)
                    serveListener(fresh)
                } else {
                    log.error("Couldn't put a new listener at the socket after an exec (errno \(errno)); keeping the old one")
                    close(fresh)
                    unlink(temp)
                    serveListener(resumed.listener)
                }
            } else {
                log.error("Couldn't make a new listener after an exec; keeping the old one")
                serveListener(resumed.listener)
            }
            watchSignals()
            watchForegrounds()
            log.info("Listening again on \(self.socketPath, privacy: .public) after an exec")
            return updateIdleTimer()
        }
        try takeLock()
        // A socket file is this bundle's live host only if that host answers on it. Anything else (a host that
        // died, a same-user process squatting on the path) is replaced: the lock is ours.
        if access(socketPath, F_OK) == 0 {
            var running = false
            do {
                close(try HostSocket.connect(to: socketPath, expectedListener: executable))
                running = true
            } catch SocketError.unverifiedListener, SocketError.foreignListener {
                log.error("Something other than this bundle's host listens on \(self.socketPath, privacy: .public); taking the path over")
            } catch {}
            if running { throw StartError.alreadyRunning(socketPath) }
            unlink(socketPath)
        }
        try bindListener()
        watchSignals()
        watchForegrounds()
        log.info("Listening on \(self.socketPath, privacy: .public)")
        #if DEBUG
        log.notice("Debug build: creates may name their own command and environment")
        #endif
        updateIdleTimer()
    }

    /// Serves the agent's Mach name for the app, with `appRequirement` (`CodeRequirement.forPeer`). The socket's folder
    /// still holds this host's hook socket.
    func startXPC(agent: HostAgent, appRequirement: String, build: String?) throws {
        let dir = (socketPath as NSString).deletingLastPathComponent
        do {
            try HostSocket.prepareDirectory(dir)
        } catch let error as SocketError {
            throw StartError.socket(error)
        }
        let paths = HostXPCService.Paths(app: peers.appPath, hosts: hostPaths)
        let service = HostXPCService(hostBuild: build, paths: paths, serve: { [weak self] stream in
            // Synchronously, so the connection exists (and the idle timer is off) before the peer gets its end.
            DispatchQueue.main.sync { MainActor.assumeIsolated { self?.serve(stream) } }
        }, retire: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.upgradeInPlace() } }
        })
        try service.listen(NSXPCListener(machServiceName: agent.appService), requirement: appRequirement)
        xpc = service
        watchSignals()
        watchForegrounds()
        log.info("Serving XPC as \(agent.label, privacy: .public)")
        #if DEBUG
        log.notice("Debug build: creates may name their own command and environment")
        #endif
        updateIdleTimer()
    }

    /// Keeps every session, and exits through the idle exit once none remains even while clients are connected: they
    /// reach the new build's host next, which launchd starts once this one has exited. Meanwhile it takes no new
    /// session (a create gets `HostXPC.updatingRefusal`), so the app opens new windows on its socket host until this
    /// one is gone; reattaching a session this host has still works. Only when the exec hand-off can't run
    /// (`upgradeInPlace`): normally the new binary takes the sessions over in this process.
    func retireWhenIdle() {
        guard !retiring else { return }
        retiring = true
        log.notice("Retiring: exiting once no session remains")
        updateIdleTimer()
    }

    private var lockPath: String { socketPath + ".lock" }

    /// Two windows opening at once can start two hosts; the lock lets exactly one of them go on. A held lock is
    /// tried again every 50 ms for `lockWait`, since a host exiting idle holds it until just before it exits.
    private func takeLock() throws {
        let deadline = ContinuousClock.now + Self.lockWait
        while true {
            let fd = Darwin.open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw StartError.socket(.system(call: "open lock", errno: errno)) }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                // A host that exits removes the file before letting go, so a lock on a file no longer at the
                // path proves nothing: open the path again.
                var held = stat()
                var named = stat()
                if fstat(fd, &held) == 0, lstat(lockPath, &named) == 0,
                   held.st_dev == named.st_dev, held.st_ino == named.st_ino {
                    lockFD = fd
                    return
                }
                close(fd)
            } else {
                let code = errno
                close(fd)
                guard code == EWOULDBLOCK else { throw StartError.socket(.system(call: "flock", errno: code)) }
                usleep(50_000)
            }
            guard ContinuousClock.now < deadline else { throw StartError.alreadyRunning(socketPath) }
        }
    }

    /// Removes the lock file, then lets go of the lock. Only right before exit: the path is no longer this host's.
    private func releaseLock() {
        guard lockFD >= 0 else { return }
        unlink(lockPath)
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }

    /// Binds a fresh listening socket at `socketPath` and serves it. The path must be free.
    private func bindListener() throws {
        serveListener(try boundListener(at: socketPath))
    }

    /// A new socket bound at `path` (this user only) and listening.
    private func boundListener(at path: String) throws -> Int32 {
        var addr: sockaddr_un
        let fd: Int32
        do {
            addr = try HostSocket.address(for: path)
            fd = try HostSocket.makeSocket()
        } catch let error as SocketError {
            throw StartError.socket(error)
        }
        let oldMask = umask(0o177)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(oldMask)
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw StartError.socket(.system(call: "bind", errno: code))
        }
        chmod(path, 0o600)
        guard listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw StartError.socket(.system(call: "listen", errno: code))
        }
        return fd
    }

    /// Accepts on `fd`, a bound, listening socket.
    private func serveListener(_ fd: Int32) {
        HostSocket.setNonBlocking(fd)
        listener = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptAll() } }
        // Only a listener replaced after an idle drain is ever cancelled.
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
    }

    /// T0.15: an agent typed in a Terminal tab makes it an agent tab, with or without hooks, and its exit makes it a
    /// Terminal again. One look per session each second, a few syscalls each (`Describe`); the agent is worked out
    /// only when the foreground process changed.
    private func watchForegrounds() {
        guard foregroundWatch == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.foregroundEvery, repeating: Self.foregroundEvery,
                       leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.checkForegrounds() } }
        timer.resume()
        foregroundWatch = timer
    }

    func checkForegrounds() {
        settleQuietAgents()
        hookListener?.checkShells()
        // Nobody to tell: no look at all. The first look after an app subscribes says everything again.
        guard asks.hasSubscribers else {
            foregroundSeen = [:]
            return
        }
        for (id, session) in sessions where !session.disposed {
            let process = Describe.foreground(master: session.master)
            let seen = (pid: process?.pid ?? 0, name: process.map { $0.path ?? $0.name } ?? "")
            if let last = foregroundSeen[id], last == seen { continue }
            foregroundSeen[id] = seen
            session.statusForeground = nil
            let found = process.flatMap { Self.agentProcess($0, shell: session.pid) }
            let had = asks.foregroundAgent(of: id)
            asks.setForeground(id, agent: found?.agent, folder: found.flatMap { Describe.cwd($0.pid) })
            // The agent left (the session lives on): what its hooks said goes with it, so the next agent typed
            // here starts with no state.
            if had != nil, found == nil {
                if let hookListener { hookListener.forgetAgent(id) } else { asks.dropAgent(id) }
            }
        }
    }

    /// T3.3: a hooked agent's turn that ended with no Stop, once it went quiet (`AgentStates.settle`).
    private func settleQuietAgents() {
        hookListener?.settleQuiet(lastOutput: { [sessions] id in
            guard let session = sessions[id], !session.disposed else { return nil }
            return session.lastOutputMono ?? 0
        })
    }

    // MARK: Program status (T3.3)

    /// The shortest wait between two answers to one session's `?`.
    static let statusAnswerEvery: Duration = .seconds(1)
    /// At most this many reports per session in each `statusBudgetWindow`; the rest are dropped. An agent sends a few
    /// a turn (Codex three within 0.2 s), so only a loop reaches it.
    static let statusBudget = 30
    static let statusBudgetWindow: Duration = .seconds(10)

    /// T3.3: an OSC 7501 query or report in `session`'s output. Only the session's foreground agent speaks for its
    /// tab: any program can print the same bytes (a `cat` of a file), so another's reports are dropped and its query
    /// gets no answer, which would land in the shell's input. The answer holds nothing from the program.
    func programStatus(_ found: ProgramStatusScanner.Found, in session: Session) {
        guard !session.disposed, let agent = statusAgent(of: session) else { return }
        switch found {
        case .query:
            let now = ContinuousClock.now
            let group = session.statusForeground?.group ?? 0
            if let last = session.statusAnswered, last.group == group, now - last.at < Self.statusAnswerEvery { return }
            session.statusAnswered = (group, now)
            session.type(ProgramStatus.answer)
        case .report(let status):
            // A report names its program: it must be the agent in front, so one agent can't speak as another. Only
            // the clear of a record may leave it out (Codex's `state=clear:id=startup/hooks`): it ends what that
            // agent's own record set, and nothing more (`AgentStates.record`).
            if let app = status.app {
                guard AgentStates.reportApps[app] == agent else { return }
            } else {
                guard status.state == .clear, status.id != nil else { return }
            }
            let now = ContinuousClock.now
            var window = session.statusWindow ?? (now, 0)
            if now - window.start >= Self.statusBudgetWindow { window = (now, 0) }
            window.count += 1
            session.statusWindow = window
            guard window.count <= Self.statusBudget else { return }
            hookListener?.report(status, session: session.id, agent: agent)
        }
    }

    /// The agent in the session's foreground now. Worked out again only when the foreground group changed, or the
    /// foreground watch saw a new process (`checkForegrounds`), so a burst of reports costs one syscall each.
    private func statusAgent(of session: Session) -> HookAgent? {
        let group = tcgetpgrp(session.master)
        guard group > 0 else { return nil }
        if let seen = session.statusForeground, seen.group == group { return seen.agent }
        let agent = Describe.foreground(master: session.master).flatMap { Self.agentProcess($0, shell: session.pid) }?.agent
        session.statusForeground = (group, agent)
        return agent
    }

    /// The agent `process` is, or the nearest agent it runs under, up to the session's shell: an editor or pager
    /// the agent opened (Claude Code's ⌃G) takes the foreground, but the agent is still the tab's.
    static func agentProcess(_ process: ForegroundProcess, shell: pid_t) -> (pid: pid_t, agent: HookAgent)? {
        var current: ForegroundProcess? = process
        for _ in 0..<8 {
            guard let this = current, this.pid != shell, this.pid > 1 else { return nil }
            if let agent = hookAgent(Describe.agent(this)) { return (this.pid, agent) }
            guard let parent = PeerPolicy.parentPID(this.pid), parent > 1, parent != shell else { return nil }
            let path = Describe.path(parent)
            current = (Describe.name(parent) ?? path.map { ($0 as NSString).lastPathComponent })
                .map { ForegroundProcess(pid: parent, name: $0, path: path) }
        }
        return nil
    }

    /// The agents a tab can become (Grok has no tab kind yet).
    static func hookAgent(_ agent: FaceAgent) -> HookAgent? {
        switch agent {
        case .claude: .claudeCode
        case .codex: .codex
        case .opencode: .openCode
        case .copilot: .copilot
        case .antigravity: .antigravity
        case .pi: .pi
        case .grok, .shell: nil
        }
    }

    private func watchSignals() {
        signal(SIGPIPE, SIG_IGN)
        // No terminal owns this process; a stray hangup must not end every session.
        signal(SIGHUP, SIG_IGN)
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.shutDown(signal: sig) } }
            source.resume()
            signalSources.append(source)
        }
        // A backup for the per-child process sources. SIGCHLD keeps its default disposition: ignoring it
        // would reap children before waitpid sees their status.
        let child = DispatchSource.makeSignalSource(signal: SIGCHLD, queue: .main)
        child.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.sessions.values.forEach { $0.reap() } }
        }
        child.resume()
        signalSources.append(child)
    }

    private func acceptAll(on socket: Int32? = nil) {
        let socket = socket ?? listener
        while true {
            let fd = accept(socket, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                if errno != EAGAIN { log.error("accept failed (\(errno))") }
                return
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            guard let uid = HostSocket.peerUID(fd), HostSocket.isAllowedPeer(uid: uid) else {
                log.error("Rejected a connection from another user (uid \(HostSocket.peerUID(fd).map(String.init) ?? "unknown", privacy: .public))")
                close(fd)
                continue
            }
            // A socket made by another program than the one the peer runs now: a same-user process that exec'd one of
            // our signed binaries after connecting, while a copy of it keeps the connection (O1.6a). Every check
            // below goes by that binary, so this one goes first.
            guard HostSocket.peerRunsItsSocketsBinary(fd) else {
                log.error("Rejected pid \(HostSocket.peerToken(fd).map { PeerPolicy.pid(of: $0) } ?? -1): its socket was made by another program than it runs now")
                close(fd)
                continue
            }
            // Before any frame is read: a same-user script must not open or take over a session.
            let peer = peers.check(fd)
            if case .rejected(let why) = peer.verdict {
                log.error("Rejected pid \(peer.pid) (\(peer.path ?? "unknown", privacy: .public)): \(why, privacy: .public)")
                close(fd)
                continue
            }
            // An adopted session doesn't descend from this host, so `PeerPolicy` can't tell what runs inside it: its
            // shell is a session root too.
            // The agent face is the one peer allowed inside a session (`PeerPolicy.Verdict.face`), adopted ones too.
            if peer.verdict != .face, insideAdoptedSession(peer.pid) {
                log.error("Rejected pid \(peer.pid) (\(peer.path ?? "unknown", privacy: .public)): runs inside an adopted session")
                close(fd)
                continue
            }
            // In a team-signed build the app must carry our signature too, not only sit at the path.
            if peer.verdict == .allowed, let path = peer.path, let why = SignedPeer.refusal(
                fd: fd, executable: path, identifier: peers.appID, name: "app", pinned: false) {
                log.error("Rejected pid \(peer.pid) (\(path, privacy: .public)): \(why, privacy: .public)")
                close(fd)
                continue
            }
            if peer.verdict == .face, let why = faceRefusal(fd, path: peer.path) {
                log.error("Rejected pid \(peer.pid) as the agent face: \(why, privacy: .public)")
                close(fd)
                continue
            }
            if peer.verdict == .face, !admitsFace(peer.pid) {
                close(fd)
                continue
            }
            if peer.verdict == .host, let why = HostPeer.refusal(fd: fd, hostExecutable: executable) {
                log.error("Rejected pid \(peer.pid) as a host handing sessions over: \(why, privacy: .public)")
                close(fd)
                continue
            }
            serve(fd: fd, pid: peer.pid, isApp: peer.path == peers.appPath, isFace: peer.verdict == .face,
                  isHost: peer.verdict == .host)
        }
    }

    /// Whether `pid` is, or descends from, the child of a session another host handed over (`Session.adopted`).
    private func insideAdoptedSession(_ pid: pid_t) -> Bool {
        let roots = Set(sessions.values.filter(\.adopted).map(\.pid))
        guard !roots.isEmpty else { return false }
        if roots.contains(pid) { return true }
        // A walk that stops short can't show the peer is outside: refuse it.
        guard let ancestors = PeerPolicy.ancestors(of: pid) else { return true }
        return ancestors.contains(where: roots.contains)
    }

    /// A stream the XPC listener handed out to the app.
    private func serve(_ stream: HostXPCService.Stream) {
        serve(fd: stream.fd, pid: stream.pid, isApp: true, viaXPC: true, helloTimeout: Self.xpcHelloTimeout)
    }

    /// Serves a connected stream (an accepted socket, or the host's end of an XPC stream) with every frame and rule.
    /// With `helloTimeout`, a client that hasn't greeted by then is closed.
    func serve(fd: Int32, pid: pid_t, isApp: Bool, isFace: Bool = false, isHost: Bool = false, viaXPC: Bool = false,
               helloTimeout: TimeInterval? = nil) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        HostSocket.setNonBlocking(fd)
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var isApp = isApp
        #if DEBUG
        if noPeerIsApp { isApp = false }
        #endif
        let connection = Connection(id: nextConnectionID, fd: fd, pid: pid, isApp: isApp && !isFace && !isHost,
                                    isFace: isFace, isHost: isHost, viaXPC: viaXPC, host: self)
        nextConnectionID += 1
        connections[connection.id] = connection
        log.info("Connection \(connection.id) from pid \(connection.pid)")
        if let helloTimeout {
            DispatchQueue.main.asyncAfter(deadline: .now() + helloTimeout) { [weak connection] in
                MainActor.assumeIsolated {
                    guard let connection, !connection.greeted, !connection.isClosed else { return }
                    connection.close(reason: "no hello in \(Int(helloTimeout)) s")
                }
            }
        }
        updateIdleTimer()
    }

    // MARK: Messages

    func handle(_ message: Message, from connection: Connection) {
        // The face reads, nothing else: anything but its one request closes it.
        if connection.isFace {
            // P8.2: it may also ask to share, which only puts Coral's sheet up; the person's Share pushes.
            if case .shareAsk(let request) = message, connection.version >= FrameType.shareAsk.sinceVersion {
                let apps = connections.values.filter { $0.isApp && $0.syncsAsks }.sorted { $0.id > $1.id }
                return shares.ask(request, from: connection, apps: apps, sessionRoots: Set(sessions.values.map(\.pid)))
            }
            // AS1: or act on other agent tabs, once the host proved it is a tab's main agent.
            if case .faceAct(let act) = message, connection.version >= FrameType.faceAct.sinceVersion {
                return faceAct(act, from: connection)
            }
            guard case .faceRequest(let request) = message, connection.version >= FrameType.faceRequest.sinceVersion else {
                connection.send(.error("The agent face only reads and asks"))
                return connection.close(reason: "face sent \(message.frameType)")
            }
            // Reading every session's state is a setting the person turns on (consent): Release refuses until then.
            guard faceOn else {
                connection.send(.error(Self.faceStateOff))
                return connection.close(reason: "face asked for state while it is off")
            }
            return face.request(request, from: connection)
        }
        // A host handing over sends adopts, nothing else.
        if connection.isHost {
            guard case .adopt(let request) = message, connection.version >= FrameType.adopt.sinceVersion else {
                connection.send(.error("A host handing over may only send adopts"))
                return connection.close(reason: "host sent \(message.frameType)")
            }
            return adopt(request, from: connection)
        }
        switch message {
        case .open(let request):
            open(request, for: connection)
        case .input(let bytes):
            connection.session?.write(bytes, from: connection)
        case .resize(let size):
            connection.session?.resize(size)
        case .close(let request):
            bury(request.session)
            if let session = sessions[request.session] {
                log.info("Closing session on request")
                session.hangUp()
            }
        case .watch(let request):
            watch(request.session, from: connection)
        case .list(let request):
            list(request, from: connection)
        case .scrollback(let request):
            scrollback(request, from: connection)
        case .askSync(let lastSeq):
            guard admitsAsks(.askSync, from: connection) else { return }
            connection.syncsAsks = true
            asks.sync(after: lastSeq, client: connection)
            updateIdleTimer()
        case .askRegister(let registration):
            guard admitsAsks(.askRegister, from: connection) else { return }
            if !asks.register(registration, from: connection) {
                log.error("Not holding an ask from connection \(connection.id): too many are open")
            }
        case .askAnswer(let answer):
            guard admitsAsks(.askAnswer, from: connection) else { return }
            asks.answer(answer, from: connection)
        case .askRelease(let id):
            guard admitsAsks(.askRelease, from: connection) else { return }
            log.info("Handing an ask back to the agent: its tab shows Terminal")
            asks.release(id)
        case .agentType(let request):
            guard admitsAsks(.agentType, from: connection) else { return }
            typeIntoAgent(request, from: connection)
        case .stopFollow:
            guard admitsStops(.stopFollow, from: connection) else { return }
            connection.followsStops = true
            // A follower that comes while the host already waits gets the notice too.
            if case .waiting = stop { connection.send(.stopping(stopNotice)) }
            updateIdleTimer()
        case .stopAnswer(let answer):
            guard admitsStops(.stopAnswer, from: connection) else { return }
            answerStop(answer, from: connection)
        case .shellPick(let request):
            guard admitsDescribe(.shellPick, from: connection) else { return }
            guard let session = sessions[request.session] else { return connection.send(.error("No such session")) }
            if !session.pick(request) { log.debug("A Tab list pick came after its prompt changed; dropped") }
        case .signal(let request):
            guard admitsDescribe(.signal, from: connection) else { return }
            guard let session = sessions[request.session] else { return connection.send(.error("No such session")) }
            log.info("Sending \(request.signal.rawValue, privacy: .public) to a session's foreground job")
            session.signalForeground(request.signal.number)
        case .announce:
            // Retired (T4.1): no window waits for a claim any more. Answered, so an app from before that isn't left
            // waiting; the connection stays.
            connection.send(.error(AnnounceRequest.retiredRefusal))
        case .shareReply(let reply):
            guard connection.isApp, connection.version >= FrameType.shareReply.sinceVersion else {
                connection.send(.error("Unexpected message"))
                return connection.close(reason: "share reply from a client that isn't the app")
            }
            shares.reply(reply, from: connection)
        case .faceActAnswer(let answer):
            guard connection.isApp, connection.version >= FrameType.faceActAnswer.sinceVersion else {
                connection.send(.error("Unexpected message"))
                return connection.close(reason: "face act answer from a client that isn't the app")
            }
            faceActs.answer(answer, from: connection)
        case .faceConfig(let config):
            // Only the app speaks for the person's setting; anyone else is ignored, not obeyed.
            guard connection.isApp, connection.version >= FrameType.faceConfig.sinceVersion else {
                log.error("Ignoring a face setting from connection \(connection.id), which isn't the app")
                return
            }
            if faceConfigOn != config.enabled { log.info("Agent face \(config.enabled ? "on" : "off", privacy: .public)") }
            faceConfigOn = config.enabled
        case .detach:
            guard connection.version >= FrameType.detach.sinceVersion else {
                connection.send(.error("Detaching needs protocol version \(FrameType.detach.sinceVersion)"))
                return connection.close(reason: "detach at version \(connection.version)")
            }
            detach(connection)
        case .hello, .attached, .output, .exit, .error, .inputMode, .sessions, .scrollbackChunk, .ring, .askSynced,
             .askOpen, .askResult, .askResolved, .askReply, .faceRequest, .face, .agentState, .agentSession, .agentTyped,
             .stopping, .stopResult, .adopt, .adopted, .announced, .agentForeground, .agentSince, .shellEvent, .agentBackground, .shareAsk,
             .faceAct, .faceActReply, .faceActRelay:
            connection.send(.error("Unexpected message"))
            connection.close(reason: "unexpected message")
        }
    }

    /// Moves an app that asked for it onto the session's shared ring (`Session.attachRing`). Only the app: the ring
    /// carries everything the session printed.
    private func offerRing(_ session: Session, _ request: OpenRequest, start: UInt64, to connection: Connection) -> Bool {
        guard request.ring == true, connection.isApp else { return false }
        guard session.attachRing(for: connection, start: start) else {
            log.error("Couldn't hand connection \(connection.id) the session's ring; it gets output frames")
            return false
        }
        return true
    }

    /// Sends a reattached client the session's output: from where it already is (a window whose host handed the session
    /// over), else the whole replay; the ring carries the replay itself.
    private func replay(_ session: Session, _ request: OpenRequest, to connection: Connection) {
        let start = session.replayStart(resumeAt: request.resumeAt)
        connection.send(.attached(AttachedReply(session: session.id, created: false, outputStart: start)))
        if !offerRing(session, request, start: start, to: connection) {
            connection.send(.output(session.scrollback(from: start, limit: session.ring.capacity).bytes))
        }
    }

    /// T4.1: a window with an empty surface gets the screen redrawn from the host's copy (`Session.redraw`), laid out
    /// at its size, then the output after it, in the ring or as frames. Without a redraw it gets the replay.
    private func attachRedrawn(_ session: Session, _ request: OpenRequest, for connection: Connection) {
        connection.awaitingRedraw = true
        let fit = request.create.map { WindowSize(cols: UInt16(clamping: $0.cols), rows: UInt16(clamping: $0.rows)) }
        session.redraw(fit: fit) { [weak self, weak session, weak connection] redraw in
            guard let self, let session, let connection else { return }
            connection.awaitingRedraw = false
            // Taken over, closed or ended meanwhile: nothing to send.
            guard session.client === connection, !connection.isClosed else { return }
            if let redraw {
                connection.send(.attached(AttachedReply(session: session.id, created: false, outputStart: redraw.at,
                                                        redraw: UInt64(redraw.bytes.count))))
                // The ring goes first: its fds go out only with nothing queued, and a redraw may fill the socket. The
                // window reads the ring only once it has drawn the redraw. On frames, the output past `at` is what the
                // session delivers from now on.
                _ = offerRing(session, request, start: redraw.at, to: connection)
                connection.sendRedraw(redraw.bytes)
            } else {
                replay(session, request, to: connection)
            }
            refreshInputModes()
        }
    }

    private func open(_ request: OpenRequest, for connection: Connection) {
        // Leaving the old session happens first, so a failed open leaves this client attached to nothing and
        // its input and resizes can't reach a session it no longer owns.
        if let current = connection.session, current.id != request.session {
            if current.client === connection { current.client = nil }
            connection.session = nil
        }
        if let session = sessions[request.session] {
            // The new client takes the session before the old one closes, so a watcher never sees the window
            // detached in between (the old one's close refreshes the prompt state; this keeps it unchanged).
            let previous = session.client
            session.client = connection
            connection.session = session
            if let previous, previous !== connection {
                previous.send(.error("Attached elsewhere"))
                previous.close(reason: "taken over")
            }
            if request.redraw == true && request.resumeAt == nil {
                return attachRedrawn(session, request, for: connection)
            }
            replay(session, request, to: connection)
            refreshInputModes()
            return
        }
        // Detached above from a session someone may watch.
        refreshInputModes()
        guard let create = request.create else {
            connection.send(.error("No such session"))
            return
        }
        if isBuried(request.session) {
            connection.send(.error("That session was closed"))
            return
        }
        if stop != nil {
            connection.send(.error("Coral Terminal's session host is stopping"))
            return
        }
        // Replacing itself (L6): the window opens it again once the new image listens.
        if execing {
            connection.send(.error(HandOverNote.upgrading))
            return
        }
        // A host retiring after an update takes no new session: the window then opens it on the socket host.
        if retiring {
            connection.send(.error(HostXPC.updatingRefusal))
            return
        }
        if let refusal = create.refusal(allowsOverrides: Self.allowsOverrides) {
            log.error("Refused a create with a custom command")
            connection.send(.error(refusal))
            return
        }
        // A mod's command tab (P2.4): checked here, in the host, whatever the app checked before. Only the app, at
        // version 11, a program that is a plain executable file no one else may change, and a cwd that is a folder.
        if create.command != nil {
            let route = commandNeedsXPC && !connection.viaXPC ? "A command tab opens only through Coral's own link" : nil
            if let refusal = create.commandRefusal(fromApp: connection.isApp) ?? route ?? Self.commandRefusal(create) {
                log.error("Refused a command tab from connection \(connection.id): \(refusal, privacy: .public)")
                connection.send(.error(refusal))
                return
            }
            guard connection.version >= TerminalKit.commandVersion else {
                connection.send(.error("A command tab needs protocol version \(TerminalKit.commandVersion)"))
                return
            }
        }
        do {
            let session = try Session.spawn(id: request.session, create: create, host: self)
            log.info("Session started, pid \(session.pid)")
            session.client = connection
            connection.session = session
            connection.send(.attached(AttachedReply(session: session.id, created: true, outputStart: 0)))
            _ = offerRing(session, request, start: 0, to: connection)
            sessions[session.id] = session
            face.refresh()
            // The child may already be gone (a failed exec exits at once).
            session.reap()
        } catch {
            connection.send(.error("Couldn't start the shell: \(error)"))
        }
        refreshInputModes()
        updateIdleTimer()
    }

    /// The host's own look at a command tab's program and folder: the program a regular file that can run, owned by
    /// the person or root and writable by neither group nor others; the folder a real folder.
    nonisolated static func commandRefusal(_ create: OpenRequest.Create) -> String? {
        guard let program = create.command?.argv.first else { return "A command tab needs a program" }
        let changeable = "A command tab's program must be a file that runs and no one else may change"
        // Its real path, no link anywhere in it: the file checked is the file run.
        guard let real = realpath(program, nil) else { return changeable }
        let resolved = String(cString: real)
        free(real)
        guard resolved == program else { return "A command tab's program must be named by its real path" }
        var info = stat()
        guard lstat(program, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH) != 0,
              info.st_mode & (S_IWGRP | S_IWOTH) == 0, info.st_uid == getuid() || info.st_uid == 0, access(program, X_OK) == 0 else {
            return changeable
        }
        // Nor may anyone else swap it in its folder.
        var parent = stat()
        guard lstat((program as NSString).deletingLastPathComponent, &parent) == 0, (parent.st_mode & S_IFMT) == S_IFDIR,
              parent.st_mode & (S_IWGRP | S_IWOTH) == 0, parent.st_uid == getuid() || parent.st_uid == 0 else {
            return changeable
        }
        var folder = stat()
        guard create.cwd.hasPrefix("/"), stat(create.cwd, &folder) == 0, (folder.st_mode & S_IFMT) == S_IFDIR else {
            return "A command tab's folder is gone"
        }
        return nil
    }

    // MARK: Listing and scrollback

    /// Describes one session or all of them, O(sessions), straight from the kernel (`Describe`).
    private func list(_ request: ListRequest, from connection: Connection) {
        guard admitsDescribe(.list, from: connection) else { return }
        let listed = request.session.map { id in sessions[id].map { [$0] } ?? [] } ?? Array(sessions.values)
        connection.send(.sessions(listed.map(\.info)))
    }

    /// Sends what the session's ring still holds of the asked range; the chunk is never more than that.
    private func scrollback(_ request: ScrollbackRequest, from connection: Connection) {
        guard admitsDescribe(.scrollback, from: connection) else { return }
        guard let session = sessions[request.session] else { return connection.send(.error("No such session")) }
        let (start, bytes) = session.scrollback(from: request.from, limit: min(request.limit, ScrollbackRequest.maxLimit))
        connection.send(.scrollbackChunk(ScrollbackChunk(session: session.id, start: start, bytes: bytes)))
    }

    /// What an app-only frame does, for its refusals (`admitsDescribe`).
    private static func appOnlyAction(_ type: FrameType) -> String {
        switch type {
        case .signal: "signal a session"
        case .shellPick: "pick from a shell's Tab list"
        default: "list sessions or read their output"
        }
    }

    private static func appOnlyActionTitle(_ type: FrameType) -> String {
        switch type {
        case .signal: "Signalling a session"
        case .shellPick: "Picking from a shell's Tab list"
        default: "Listing sessions and reading their output"
        }
    }

    /// The client stops being its session's window (`Message.detach`); the session runs on and the connection stays.
    private func detach(_ connection: Connection) {
        guard let session = connection.session else { return }
        if session.client === connection { session.client = nil }
        connection.session = nil
        refreshInputModes()
        updateIdleTimer()
    }

    /// A list names every session's processes and folders, a scrollback hands out what it printed, and a signal reaches
    /// any session's job, so only the app gets any of them, and only at the version that brought them. Anything else is refused like a watch: an error, then
    /// the connection closes.
    private func admitsDescribe(_ type: FrameType, from connection: Connection) -> Bool {
        guard connection.isApp else {
            log.error("Refused a \(String(describing: type), privacy: .public) from connection \(connection.id), which isn't the app")
            connection.send(.error("Only Coral Terminal may \(Self.appOnlyAction(type))"))
            connection.close(reason: "\(type) from a peer that isn't the app")
            return false
        }
        guard connection.version >= type.sinceVersion else {
            connection.send(.error("\(Self.appOnlyActionTitle(type)) needs protocol version \(type.sinceVersion)"))
            connection.close(reason: "\(type) at version \(connection.version)")
            return false
        }
        return true
    }

    /// AS1: an act from the face. Gate first, then the caller proof from the kernel (`FaceCaller`): nothing the act
    /// says names the caller. Then the router resolves aliases, answers `wait` and relays the rest to the app.
    private func faceAct(_ act: FaceAct, from connection: Connection) {
        guard faceOn else {
            return connection.send(.faceActReply(FaceActReply(id: act.id, code: .off, lines: [Self.faceStateOff], final: true)))
        }
        // The pid stands for the face only while its process is the one that connected and is still this bundle's
        // coral-terminal (checked at accept too): a pid reused since, or a face that exec'd, is someone else.
        guard let token = connection.peerToken, let path = PeerPolicy.processPath(token: token), path == peers.facePath else {
            log.notice("Refused a face \(act.verb.rawValue, privacy: .public): its process is no longer the one that connected")
            return connection.send(.faceActReply(FaceActReply(id: act.id, code: .notFromTab,
                                                              lines: [FaceCaller.Refusal.notFromTab.words], final: true)))
        }
        let live = sessions.values.filter { !$0.disposed && !$0.reaped }
        let proof = FaceCaller.prove(
            peer: connection.pid,
            sessions: live.compactMap { session in session.ttyName.map { (session.id, $0) } },
            runsOn: { PeerTTY.runs($0, on: $1) },
            leader: { [sessions] id in sessions[id].flatMap { Describe.foreground(master: $0.master)?.pid } },
            parent: PeerPolicy.parentPID,
            path: PeerPolicy.processPath,
            isAgent: { [sessions] id in
                guard let session = sessions[id], let foreground = Describe.foreground(master: session.master) else { return false }
                return Self.hookAgent(Describe.agent(foreground)) != nil
            },
            claimedTab: act.args["tab"])
        switch proof {
        case .failure(let refusal):
            log.notice("Refused a face \(act.verb.rawValue, privacy: .public) from pid \(connection.pid): \(refusal.words, privacy: .public)")
            connection.send(.faceActReply(FaceActReply(id: act.id, code: .notFromTab, lines: [refusal.words], final: true)))
        case .success(let caller):
            let apps = connections.values.filter { $0.isApp && $0.syncsAsks }.sorted { $0.id > $1.id }
            faceActs.act(act, from: connection, caller: caller, apps: apps)
        }
    }

    /// Every session for the face: its agent (the foreground program), and its state. An open ask wins; then the
    /// agent's own state from its hooks (T3.1); without one (or once its agent is gone), recent output means working.
    private func faceSnapshot() -> [FaceBoard.Snapshot] {
        let now = ContinuousClock.now
        return sessions.values.sorted { $0.startedAt < $1.startedAt }.map { session in
            let foreground = session.disposed ? nil : Describe.foreground(master: session.master)
            let agent = foreground.map(Describe.agent) ?? .shell
            if let ask = asks.openAsk(for: session.id) {
                return .init(id: session.id, agent: agent, state: .ask, ask: ask)
            }
            switch asks.hookState(for: session.id) {
            case .working: return .init(id: session.id, agent: agent, state: .run, ask: nil)
            case .done: return .init(id: session.id, agent: agent, state: .done, ask: nil)
            case .idle: return .init(id: session.id, agent: agent, state: .idle, ask: nil)
            // Handed back to the agent's own prompt: no card, so nothing to show of it.
            case .needsYou: return .init(id: session.id, agent: agent, state: .ask, ask: nil)
            case .gone, nil: break
            }
            let recent = session.lastOutputAt.map { now - $0 < FaceBoard.quietAfter } ?? false
            return .init(id: session.id, agent: agent, state: recent ? .run : .idle, ask: nil)
        }
    }

    /// Types a chat message into a session's agent (`Message.agentType`): only while the session's foreground process
    /// is that agent and none of the window's own input waits, checked and queued in one turn of the main queue, since
    /// in a plain shell its Return would run it. An agent that exits in the instant after the write leaves the text to
    /// whatever reads the terminal next. Never logs the text.
    private func typeIntoAgent(_ request: AgentTypeRequest, from connection: Connection) {
        let session = sessions[request.session]
        let live = session.map { !$0.reaped && !$0.disposed } ?? false
        var running: FaceAgent?
        let decision = AgentTyping.decide(text: request.text, agent: request.agent, strict: request.strict, live: live,
                                          pendingInput: session?.hasPendingInput ?? false,
                                          pasteMode: { session?.bracketedPaste }) {
            running = session.flatMap { Describe.foreground(master: $0.master) }.map(Describe.agent)
            return running
        }
        switch decision.outcome {
        case .typed:
            if let session, let bytes = decision.bytes { session.type(bytes) }
        case .notRunning:
            let wanted = AgentTyping.faceAgent(request.agent)?.rawValue ?? "none"
            log.info("Not typing into session \(request.session.uuidString, privacy: .public): its foreground is \(running?.rawValue ?? "unknown", privacy: .public), not \(wanted, privacy: .public)")
        case .noSession, .tooLong, .empty, .busy:
            log.info("Not typing into session \(request.session.uuidString, privacy: .public): \(String(describing: decision.outcome), privacy: .public)")
        }
        connection.send(.agentTyped(AgentTypeResult(requestID: request.requestID, outcome: decision.outcome)))
    }

    /// Asks are the app's: only it may see them or answer them. In the POC it is also the only source (a test client,
    /// later the hook listener inside the host).
    private func admitsAsks(_ type: FrameType, from connection: Connection) -> Bool {
        guard connection.isApp else {
            log.error("Refused a \(String(describing: type), privacy: .public) from connection \(connection.id), which isn't the app")
            connection.send(.error("Only Coral Terminal may see or answer asks"))
            connection.close(reason: "\(type) from a peer that isn't the app")
            return false
        }
        guard connection.version >= type.sinceVersion else {
            connection.send(.error("Asks need protocol version \(type.sinceVersion)"))
            connection.close(reason: "\(type) at version \(connection.version)")
            return false
        }
        return true
    }

    // MARK: Password prompts

    /// Subscribes the app's `connection` to `id`'s password prompts. It gets the current state at once, then every
    /// change. Only a boolean leaves the host; the session may not exist yet (its window's feed creates it).
    private func watch(_ id: UUID, from connection: Connection) {
        guard connection.isApp else {
            log.error("Refused a watch from connection \(connection.id), which isn't the app")
            connection.send(.error("Only Coral Terminal may watch a session"))
            return connection.close(reason: "watch from a peer that isn't the app")
        }
        guard connection.version >= FrameType.watch.sinceVersion else {
            connection.send(.error("Watching a session needs protocol version 2"))
            return connection.close(reason: "watch at version \(connection.version)")
        }
        // Everyone else watching gets any change first, so the state sent here is what they all have.
        connection.watching = nil
        refreshInputModes()
        let mode = passwordMode(id)
        connection.watching = id
        connection.send(.inputMode(password: mode))
        sentModes[id] = mode
        updateIdleTimer()
    }

    /// A session counts as at a password prompt only while a window is attached: typing goes nowhere otherwise.
    private func passwordMode(_ id: UUID) -> Bool {
        guard let session = sessions[id], session.client != nil else { return false }
        return session.isPasswordPrompt
    }

    /// Sends each watched session's state to its watchers where it changed. Runs on watch, attach, detach and close,
    /// and `inputModeRecheck` after a watched, attached session's output or input (`sessionActivity`); never on a timer.
    private func refreshInputModes() {
        #if DEBUG
        noteModeCheck()
        #endif
        let watchers = connections.values.filter { $0.watching != nil && !$0.isClosed }
        let watched = Set(watchers.compactMap(\.watching))
        sentModes = sentModes.filter { watched.contains($0.key) }
        for id in watched {
            let mode = passwordMode(id)
            guard sentModes[id] != mode else { continue }
            sentModes[id] = mode
            for watcher in watchers where watcher.watching == id { watcher.send(.inputMode(password: mode)) }
        }
        if !watched.contains(where: { sessions[$0]?.client != nil }) {
            modeCheck?.cancel()
            modeCheck = nil
            modeCheckAgain = false
        }
    }

    /// T1.9: what a session's shell is doing at its prompt, to every version 10 subscriber.
    /// True while an app that hears shell events (v10) is subscribed.
    var hasShellListener: Bool { asks.hasSubscriber(since: FrameType.shellEvent.sinceVersion) }

    func shellEvent(_ event: ShellEvent) {
        asks.shellEvent(event)
    }

    /// The session read output from its PTY or queued input for it. Watched with a window attached, its terminal
    /// mode is read again `inputModeRecheck` later; a burst shares one check, plus one more if it outlasts it.
    func sessionActivity(_ session: Session) {
        // Every watched session has an entry once watched (`watch`, `refreshInputModes`).
        guard session.client != nil, sentModes[session.id] != nil else { return }
        if modeCheck != nil {
            modeCheckAgain = true
        } else {
            scheduleModeCheck()
        }
    }

    private func scheduleModeCheck() {
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.modeCheckFired() } }
        modeCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.inputModeRecheck, execute: item)
    }

    private func modeCheckFired() {
        modeCheck = nil
        let again = modeCheckAgain
        modeCheckAgain = false
        refreshInputModes()
        if again, sentModes.keys.contains(where: { sessions[$0]?.client != nil }) { scheduleModeCheck() }
    }

    #if DEBUG
    private func noteModeCheck() {
        guard let modeCheckLog else { return }
        let fd = Darwin.open(modeCheckLog, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        _ = Darwin.write(fd, "c", 1)
        close(fd)
    }
    #endif

    private func bury(_ id: UUID) {
        pruneTombstones()
        tombstones[id] = .now
    }

    private func isBuried(_ id: UUID) -> Bool {
        pruneTombstones()
        return tombstones[id] != nil
    }

    private func pruneTombstones() {
        let cutoff = ContinuousClock.now - Self.tombstoneLife
        tombstones = tombstones.filter { $0.value > cutoff }
    }

    // MARK: Lifecycle

    func sessionEnded(_ session: Session) {
        guard sessions[session.id] === session else { return }
        sessions[session.id] = nil
        defer { face.refresh() }
        session.client?.session = nil
        // The tab is a Terminal again: its agent's state goes with the session.
        hookListener?.forget(session.id)
        asks.dropState(session.id)
        foregroundSeen[session.id] = nil
        session.dispose()
        refreshInputModes()
        updateIdleTimer()
    }

    func connectionClosed(_ connection: Connection) {
        connections[connection.id] = nil
        // The app quit while the host waited for it (logout, shutdown): no one is left to answer.
        if case .waiting = stop, connection.followsStops, followers.isEmpty {
            log.notice("The app left while a stop waited for its answer; ending the sessions")
            return endAndExit(note: nil)
        }
        asks.connectionClosed(connection)
        shares.connectionClosed(connection)
        faceActs.connectionClosed(connection)
        // The person's yes lives in the app: with no app left, nothing here may go on reading or acting for it.
        if connection.isApp, faceConfigOn, !connections.values.contains(where: \.isApp) {
            log.info("Agent face off: the last app connection closed")
            faceConfigOn = false
        }
        refreshInputModes()
        updateIdleTimer()
    }

    /// Clients that keep the host running. A connection that only watches or only follows asks (the app's
    /// `AgentLink`) doesn't: with no session left there's nothing to watch and no agent to ask, and the app waits
    /// quietly for the next host. While retiring none does: only sessions keep it.
    private var hasClients: Bool {
        guard !retiring else { return false }
        return connections.values.contains { connection in
            connection.session != nil
                || (connection.watching == nil && !connection.syncsAsks && !connection.followsStops)
        }
    }

    private func updateIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        guard idleExit > 0, sessions.isEmpty, !hasClients else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.idleTimerFired() }
        }
        idleTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + idleExit, execute: item)
    }

    /// Exits unless a client slipped in. The path goes first, so no new client can reach this listener; then
    /// the backlog is drained, so a client that connected just before is served instead of cut off.
    private func idleTimerFired() {
        guard sessions.isEmpty, !hasClients else { return }
        #if DEBUG
        waitAtIdleGate()
        #endif
        // Under launchd there is no path to give up: a message sent once this has exited starts the host again. Both
        // listener stops taking connections first; then a call already in flight (a stream that waits for this queue)
        // keeps it running.
        if let xpc {
            xpc.suspendListeners()
            // A face already waiting in the backlog is served, not cut off by the exit.
            acceptFaces()
            if sessions.isEmpty, !hasClients, xpc.beginExit() {
                log.info("Idle for \(Int(self.idleExit)) s; exiting")
                stopSideListeners()
                exit(0)
            }
            log.info("A call came as the idle timer fired; serving it")
            xpc.resumeListeners()
            return updateIdleTimer()
        }
        removeSocket()
        acceptAll()
        acceptFaces()
        guard !sessions.isEmpty || hasClients else {
            log.info("Idle for \(Int(self.idleExit)) s; exiting")
            stopSideListeners()
            releaseLock()
            exit(0)
        }
        log.info("A client connected as the idle timer fired; serving it")
        // The cancel handler closes the old fd; nothing may use it from here on.
        acceptSource?.cancel()
        acceptSource = nil
        listener = -1
        do {
            // The lock is still ours, so the path is too.
            try bindListener()
        } catch {
            // Without a listener no window could reach its session again, so end everything now. Whatever is
            // at the path isn't this host's socket, so only the lock goes.
            log.error("Couldn't listen again: \(String(describing: error), privacy: .public); exiting")
            for session in sessions.values { session.hangUp() }
            releaseLock()
            exit(1)
        }
    }

    #if DEBUG
    /// Lets a test connect at the exact moment the idle timer has fired: the timer creates the gate file and
    /// blocks until the test removes it (or 10 s pass). Only with `--test-idle-gate`; Release has no such flag.
    private func waitAtIdleGate() {
        guard let idleGate else { return }
        let fd = Darwin.open(idleGate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        close(fd)
        let deadline = Date().addingTimeInterval(10)
        while access(idleGate, F_OK) == 0 && Date() < deadline { usleep(10_000) }
    }
    #endif

    private func shutDown(signal: Int32) {
        // Already asked, or already moving: launchd's SIGKILL at ExitTimeOut is the backstop.
        if stop != nil, signal == SIGTERM { return }
        if signal == SIGTERM, handOverPath != nil, !sessions.isEmpty, !followers.isEmpty {
            return holdForAnswer()
        }
        log.info("Signal \(signal); hanging up \(self.sessions.count) sessions")
        endAndExit(note: nil)
    }

    /// Hangs up every session and exits. `note` (`stoppedNote`) goes to each attached window first.
    private func endAndExit(note: String?) {
        if case .waiting(let timer) = stop { timer.cancel() }
        if let note {
            for session in sessions.values { session.client?.send(.output(Array(note.utf8))) }
        }
        if stop != nil {
            let result = StopResult(kept: [], ended: Array(sessions.keys))
            for follower in followers { follower.send(.stopResult(result)) }
        }
        for session in sessions.values { session.hangUp() }
        stopSideListeners()
        removeSocket()
        releaseLock()
        exit(0)
    }

    // MARK: Stop and hand over (T0.13)

    /// App connections that get the stop notice (`Message.stopFollow`).
    private var followers: [Connection] {
        connections.values.filter { $0.followsStops && !$0.isClosed }
    }

    /// What is left of the answer window: a follower that comes late hears the real time, not the full window.
    private var stopNotice: StopNotice {
        let left = stopSignalAt.map { stopWindow - Date().timeIntervalSince($0) } ?? stopWindow
        return StopNotice(sessions: sessions.count, seconds: max(0, Int(left.rounded())))
    }

    /// Only the app follows stops or answers them, at the version that brought them.
    private func admitsStops(_ type: FrameType, from connection: Connection) -> Bool {
        guard connection.isApp else {
            log.error("Refused a \(String(describing: type), privacy: .public) from connection \(connection.id), which isn't the app")
            connection.send(.error("Only Coral Terminal may answer a stop"))
            connection.close(reason: "\(type) from a peer that isn't the app")
            return false
        }
        guard connection.version >= type.sinceVersion else {
            connection.send(.error("Stops need protocol version \(type.sinceVersion)"))
            connection.close(reason: "\(type) at version \(connection.version)")
            return false
        }
        return true
    }

    /// Told to stop (SIGTERM from launchd: the user turned the agent off, or logout) with sessions and an app to ask:
    /// hold them, tell the app, and end them if no answer comes in `stopAnswerWindow`. The app decides which it was
    /// (`SMAppService.status`) and answers "stop" at once for anything but a switch-off.
    private func holdForAnswer() {
        log.notice("Told to stop with \(self.sessions.count) sessions; asking the app (\(Int(self.stopWindow)) s)")
        let timer = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                log.notice("No answer to the stop in time; ending the sessions")
                self?.endAndExit(note: Self.stoppedNote)
            }
        }
        stop = .waiting(timer)
        stopSignalAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + stopWindow, execute: timer)
        idleTimer?.cancel()
        idleTimer = nil
        let notice = stopNotice
        for follower in followers { follower.send(.stopping(notice)) }
    }

    private func answerStop(_ answer: StopAnswer, from connection: Connection) {
        guard case .waiting(let timer) = stop else {
            log.info("A stop answer came with no stop waiting; ignored")
            return
        }
        guard answer.keep, handOverPath != nil else {
            log.notice("The app answered stop; ending the sessions")
            return endAndExit(note: answer.switchedOff ? Self.stoppedNote : nil)
        }
        timer.cancel()
        stop = .handingOver
        log.notice("The app answered keep; handing \(self.sessions.count) sessions over")
        stopReading(Array(sessions.values)) { [weak self] moving in self?.handOver(moving) }
    }

    /// Every session in `moving` stops reading first, so each one's ring holds all it printed before its PTY moves;
    /// then `then` runs, exactly once: when the last session reports, or after `readStopWait` without the late ones
    /// (they end).
    private func stopReading(_ moving: [Session], then: @escaping @MainActor ([Session]) -> Void) {
        var waiting = moving.count
        var started = false
        let go = {
            guard !started else { return }
            started = true
            then(moving)
        }
        guard !moving.isEmpty else { return go() }
        for session in moving {
            session.beginHandOver {
                waiting -= 1
                if waiting == 0 { go() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readStopWait) { MainActor.assumeIsolated { go() } }
    }

    /// Seconds left of the hand-over budget, at most `handOverTimeout`: what one step of it may wait.
    private var stepTimeout: TimeInterval {
        let left = stopSignalAt.map { Self.handOverBudget - Date().timeIntervalSince($0) } ?? Self.handOverTimeout
        return max(0.1, min(Self.handOverTimeout, left))
    }

    /// Passes each session to the socket host at `handOverPath` (each adopt with its PTY and ring, then its answer),
    /// tells the app which moved, and exits. It blocks the main queue for at most a few `handOverTimeout`s: this host
    /// is exiting and serves nothing else meanwhile. Whatever didn't move ends as on a stop.
    private func handOver(_ moving: [Session]) {
        var kept: [UUID] = []
        do {
            guard let path = handOverPath else { throw HandOverError("no socket host to hand over to") }
            let fd = try connectForHandOver(path)
            if let why = HostPeer.refusal(fd: fd, hostExecutable: executable) {
                close(fd)
                throw HandOverError("the socket host failed its check: \(why)")
            }
            let peer = try HostConnection.greet(fd: fd, version: FrameType.adopt.sinceVersion, timeout: stepTimeout,
                                               listener: executable)
            defer { peer.close() }
            for session in moving {
                guard let (request, fds) = session.handOff() else { continue }
                defer { close(fds[0]) }
                try peer.send(.adopt(request), fds: fds)
                guard case .adopted(let reply)? = try peer.receive(timeout: stepTimeout),
                      reply.session == session.id else { throw HandOverError("an unexpected answer to an adopt") }
                if let refusal = reply.refusal {
                    log.error("The socket host refused a session: \(refusal, privacy: .public)")
                    continue
                }
                kept.append(session.id)
            }
        } catch {
            log.error("Hand-over stopped: \(String(describing: error), privacy: .public)")
        }
        // The moved ones leave quietly: no hang-up, no exit frame. Their windows reconnect to the socket host.
        for id in kept {
            guard let session = sessions.removeValue(forKey: id) else { continue }
            let client = session.client
            hookListener?.forget(id)
            session.dispose()
            // Says so first: only this tells the window's feed to reopen the session on the socket host.
            client?.send(.error(HandOverNote.moved))
            client?.close(reason: "session handed over")
        }
        let result = StopResult(kept: kept, ended: Array(sessions.keys))
        log.notice("Handed \(kept.count) sessions over; \(result.ended.count) end")
        for follower in followers { follower.send(.stopResult(result)) }
        for session in sessions.values {
            session.client?.send(.output(Array(Self.stoppedNote.utf8)))
            session.hangUp()
        }
        stopSideListeners()
        removeSocket()
        releaseLock()
        // The app's frames and the closes above are written through: each socket had room for a few bytes.
        exit(0)
    }

    struct HandOverError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// The socket host the app starts for the hand-over (after it answers), waiting up to `stepTimeout` for it.
    private func connectForHandOver(_ path: String) throws -> Int32 {
        let deadline = Date().addingTimeInterval(stepTimeout)
        while true {
            do {
                return try HostSocket.connect(to: path, expectedListener: executable)
            } catch where HostSocket.isNoHost(error) && Date() < deadline {
                usleep(50_000)
            }
        }
    }

    /// Takes a session another host handed over (`Message.adopt`, from a peer checked as this bundle's host): checks
    /// that the PTY is one, that the pid is the session leader on it, and the ring is that session's, then runs it
    /// here. Answers each adopt with `adopted`.
    private func adopt(_ request: AdoptRequest, from connection: Connection) {
        let id = request.session
        func refuse(_ why: String, closing fds: [Int32]) {
            fds.forEach { close($0) }
            log.error("Refused a handed-over session: \(why, privacy: .public)")
            connection.send(.adopted(AdoptReply(session: id, refusal: why)))
        }
        guard let fds = connection.takeFDs(2) else {
            connection.send(.error("An adopt needs its PTY and ring"))
            return connection.close(reason: "adopt without fds")
        }
        if stop != nil { return refuse("this host is stopping too", closing: fds) }
        if sessions[id] != nil || isBuried(id) { return refuse("that session id is taken", closing: fds) }
        guard request.pid > 1, PTYLeader.isLeader(pid: request.pid, of: fds[0]) else {
            return refuse("the pid isn't the session on that terminal", closing: fds)
        }
        do {
            let ring = try SharedRing.adopt(fd: fds[1], session: id)
            let session = try Session.adopt(request, master: fds[0], ring: ring, host: self)
            sessions[id] = session
            // Its window's feed reopens it here (`HandOverNote.moved`).
            log.notice("Adopted a session from pid \(connection.pid), shell pid \(request.pid)")
            connection.send(.adopted(AdoptReply(session: id)))
            face.refresh()
            // It may have ended in between: reap sees that, and the process source anything later.
            session.reap()
        } catch {
            // SharedRing.adopt closed the ring's fd either way.
            return refuse("couldn't take it over: \(error)", closing: [fds[0]])
        }
        updateIdleTimer()
    }

    private func removeSocket() {
        // The lock is held, so the file at the path is this host's. An XPC host holds neither.
        guard xpc == nil else { return }
        unlink(socketPath)
    }
}

// MARK: Exec hand-off (L6)

extension Host {
    /// An app of another build asked (after an update): this host replaces itself with the binary now at its own path,
    /// in this process (`ExecHandOff`), keeping every session. Every session stops reading first, so each one's ring
    /// and screen model hold all it printed; then each window is told (`HandOverNote.upgrading`) and let go, and the
    /// exec runs. A binary that fails its check (`ExecHandOff.refusal`) gets the old retire instead.
    func upgradeInPlace() {
        guard stop == nil, !execing, !retiring else { return }
        if needsSeal && sealKey == nil {
            if sealKeyPending {
                log.notice("Replacing this host in place once its seal key is read")
                upgradeWaitsForKey = true
                return
            }
            log.error("Not replacing this host in place (no seal key from the keychain); retiring once idle instead")
            return retireWhenIdle()
        }
        if let why = ExecHandOff.refusal(host: executable) {
            log.error("Not replacing this host in place (\(why, privacy: .public)); retiring once idle instead")
            return retireWhenIdle()
        }
        // An older build (or one with another state version) would fail at the state with every PTY in it.
        guard ExecHandOff.speaksThisVersion(binary: executable) else {
            log.error("The new binary can't take this host's sessions over; retiring once idle instead")
            return retireWhenIdle()
        }
        // A new image that can't read the key would take the sealed state for a forged one and end every session.
        if needsSeal, let sealKey, !ExecSeal.newBinaryReadsKey(binary: executable, service: sealService, key: sealKey) {
            log.error("The new binary doesn't read this host's seal key; retiring once idle instead")
            return retireWhenIdle()
        }
        execing = true
        log.notice("Replacing this host in place; \(self.sessions.count) sessions stop reading first")
        stopReading(Array(sessions.values)) { [weak self] moving in self?.execNow(moving) }
    }

    private func execNow(_ moving: [Session]) {
        // Told to stop meanwhile (SIGTERM, Login Items off): the stop wins, and its own hand-over or hang-up takes the
        // sessions, whose reading already stopped.
        guard stop == nil else {
            log.notice("A stop came while replacing this host in place; the stop goes on instead")
            execing = false
            return
        }
        var state = ExecHandOff.State(sessions: [])
        var keep: Set<Int32> = []
        for session in moving {
            // A session that ended meanwhile, or whose reading didn't stop in time (its last bytes aren't in the ring
            // yet), ends with the old image.
            guard session.readyToMove else { continue }
            let screen = session.screenForHandOff()
            guard let (request, fds) = session.handOff() else { continue }
            // The ring's own fd stays with the session being disposed; the new image gets a copy.
            let ring = fcntl(fds[1], F_DUPFD_CLOEXEC, 0)
            guard ring >= 0 else {
                close(fds[0])
                continue
            }
            state.sessions.append(.init(id: session.id, pid: request.pid, startedAt: request.startedAt,
                                        adopted: session.adopted, master: fds[0], ring: ring, input: request.input,
                                        screen: screen.map { Data($0.bytes) }, parsed: screen?.parsed))
            keep.formUnion([fds[0], ring])
        }
        state.faceSeq = face.seq
        if xpc == nil, listener >= 0, lockFD >= 0 {
            state.listener = listener
            state.lock = lockFD
            keep.formUnion([listener, lockFD])
        }
        // The moved ones leave quietly: no hang-up, no exit frame. Their copies of the PTY keep the shells up.
        for entry in state.sessions {
            guard let session = sessions.removeValue(forKey: entry.id) else { continue }
            hookListener?.forget(entry.id)
            session.dispose()
        }
        // Every window is told and let go first, whatever happens next: it reopens its session on the image that
        // has it, this one if the exec doesn't happen. Half a second in all for windows that are behind.
        let deadline = ContinuousClock.now + .milliseconds(500)
        for connection in Array(connections.values) {
            connection.closeAfter(.error(HandOverNote.upgrading), until: deadline, reason: "replacing this host in place")
        }
        let hookAnySession = hookListener?.anySession ?? false
        let facesWereServed = servesFace
        stopSideListeners()
        let stateFD: Int32
        do {
            stateFD = try ExecHandOff.write(state, sealKey: needsSeal ? sealKey : nil)
        } catch {
            log.error("Couldn't write the exec state (\(String(describing: error), privacy: .public)); keeping the sessions")
            try? startHookListener(agent: xpc != nil, anySession: hookAnySession)
            restartFaceListener(if: facesWereServed)
            return takeBack(state)
        }
        keep.insert(stateFD)
        // Checked again right before the exec: the file could have changed while the sessions stopped reading.
        if let why = ExecHandOff.refusal(host: executable) {
            log.error("Not replacing this host in place after all (\(why, privacy: .public)); keeping the sessions")
            close(stateFD)
            try? startHookListener(agent: xpc != nil, anySession: hookAnySession)
            restartFaceListener(if: facesWereServed)
            return takeBack(state)
        }
        log.notice("Replacing this host in place with \(state.sessions.count) sessions")
        ExecHandOff.closeOnExec(except: keep)
        let code = ExecHandOff.exec(path: executable, arguments: ExecHandOff.arguments(resumeFD: stateFD))
        // Only on a failed exec.
        log.error("The exec failed (\(String(cString: strerror(code)), privacy: .public)); keeping the sessions here")
        close(stateFD)
        try? startHookListener(agent: xpc != nil, anySession: hookAnySession)
        restartFaceListener(if: facesWereServed)
        takeBack(state)
    }

    /// Whether the new image takes this host's state only sealed (`ExecSeal`). The agent's host proves itself by
    /// launchd's record instead, and Debug trusts the state as it is unless it is testing the seal.
    private var needsSeal: Bool {
        #if DEBUG
        sealsExecState
        #else
        !provenByLaunchd
        #endif
    }

    /// The seal key read at start (`ExecSeal.key`), nil when the keychain gave none; an update that came meanwhile
    /// goes on now.
    func sealKeyArrived(_ key: SymmetricKey?) {
        sealKey = key
        sealKeyPending = false
        guard upgradeWaitsForKey else { return }
        upgradeWaitsForKey = false
        upgradeInPlace()
    }

    /// A failed exec: the sessions run on here, as if this image were the new one.
    private func takeBack(_ state: ExecHandOff.State) {
        resume(state)
        execing = false
        retireWhenIdle()
    }

    /// Takes back the sessions the image before this one handed over (`--resume-fd`), before anything listens, so the
    /// first window to reopen finds its session. A session that can't be taken back ends: its PTY closes here.
    func resume(_ state: ExecHandOff.State) {
        for entry in state.sessions {
            // The exec cleared these; nothing a shell spawns later may inherit another session's PTY or ring.
            for fd in [entry.master, entry.ring] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            guard entry.pid > 1, PTYLeader.isLeader(pid: entry.pid, of: entry.master) else {
                close(entry.master)
                close(entry.ring)
                log.error("Dropped a session from the exec state whose pid doesn't lead its terminal")
                continue
            }
            do {
                let ring = try SharedRing.adopt(fd: entry.ring, session: entry.id)
                var size = winsize()
                _ = ioctl(entry.master, TIOCGWINSZ, &size)
                let model = entry.screen.flatMap {
                    ScreenModel(cols: size.ws_col > 0 ? size.ws_col : 80, rows: size.ws_row > 0 ? size.ws_row : 24,
                                screen: [UInt8]($0), parsed: entry.parsed ?? 0)
                }
                let session = try Session.take(id: entry.id, pid: entry.pid, startedAt: entry.startedAt,
                                               input: entry.input, master: entry.master, ring: ring, host: self,
                                               adopted: entry.adopted, model: model)
                sessions[entry.id] = session
                // It may have ended in between: reap sees that, and the process source anything later.
                session.reap()
            } catch {
                // SharedRing.adopt closed the ring's fd either way.
                close(entry.master)
                log.error("Couldn't take a session back after the exec: \(String(describing: error), privacy: .public)")
            }
        }
        log.notice("Took back \(self.sessions.count) of \(state.sessions.count) sessions")
        if let seq = state.faceSeq { face.countOn(from: seq) }
        face.refresh()
        // Their turns before the exec aren't known here: a wait takes them at rest as done (`FaceWaits.takenBack`).
        faceActs.tookBack(Set(state.sessions.map(\.id)).intersection(sessions.keys))
        updateIdleTimer()
    }
}
