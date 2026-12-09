import Darwin
import Dispatch
import Foundation
import TerminalKit
import TerminalKitSpawn

/// One shell on a PTY this process owns. It outlives its clients; only its own exit or `close` ends it.
@MainActor
final class Session {
    /// Input the shell isn't reading yet. Past this the client's socket isn't read until half of it has drained
    /// (`Connection.inputQueued`), so a paste waits instead of losing bytes and the host stays bounded: at most this
    /// plus what one socket read completes (one frame and a read buffer).
    static let maxPendingInput = 8 << 20
    /// How long output may keep coming after the child was reaped before the session ends anyway: a background
    /// job still holding the PTY would otherwise keep it open forever. Disposing the session closes the master,
    /// which hangs up whatever is left.
    static let drainTime: TimeInterval = 2
    /// Output the client hasn't taken yet past which each new batch's buffer is kept from the gather thread
    /// (`Gather.release`): after `Gather.bufferCount` of them it stops reading, so the shell waits for the window
    /// instead of the host queueing up to `Connection.maxPending` and dropping it. Given back at half.
    static let outputHold = 256 * 1024
    /// How long a client may hold the shell back without catching up. After that the host stops waiting for it (an
    /// agent never stalls on a hung window) and the client is on its own until it catches up: past
    /// `Connection.maxPending` it is dropped, as before.
    static let stallTime: TimeInterval = 2
    /// A ring window counts as caught up again after a stall once this much of the ring is free.
    static let ringResume = SharedRing.defaultCapacity / 2

    #if DEBUG
    /// Debug only (`--test-hold-drain`): every session waits out the whole `drainTime`, as if a background job still
    /// held its PTY. A test can't hold one open itself: macOS revokes the terminal when the shell, the session
    /// leader, exits.
    static var holdsDrain = false
    #endif

    let id: UUID
    let pid: pid_t
    /// The PTY's master side. Open until `dispose`; `Describe` reads its foreground process group.
    let master: Int32
    /// Seconds since 1970.
    let startedAt: Double
    /// Handed over by another host (T0.13): the child isn't this process's, so `reap` asks the kernel whether it still
    /// runs instead of `waitpid`, and its exit comes from the process source (kqueue `NOTE_EXIT`, which works on any
    /// pid). Its exit code is unknown and reads 0; login(1) exits 0 whatever the shell returns anyway.
    let adopted: Bool
    /// The PTY's terminal name (`/dev/ttys012`), as a hook names the terminal its agent runs on (`HookListener`).
    let ttyName: String?
    /// When the shell last printed, for the agent face (`run` or `idle`).
    private(set) var lastOutputAt: ContinuousClock.Instant?
    /// The session's output, in memory a window can map (`attachRing`); also the replay and scrollback.
    let ring: SharedRing
    /// The host's copy of the screen, for redraws (T4.1). Nil only if libghostty-vt couldn't make one: windows then
    /// get the raw replay, as before.
    private let model: ScreenModel?
    /// Redraws waiting for the main queue to catch up with the gather thread (`redraw`).
    private var redrawsWaiting = 0
    private var gather: Gather!
    private let processSource: DispatchSourceProcess
    private let input: Outbox
    private var masterEOF = false
    /// T1.9: the shell's signed reports in its output (`ShellReportScanner`), with the key it signs them with; nil
    /// when the host has no key to give (no suggestions then).
    private var shellReports = ShellReportScanner()
    /// T3.3: the OSC 7501 reports and queries in the output.
    private var programStatus = ProgramStatusScanner()
    /// The foreground process group the last report was checked against, and the agent it is (`Host.programStatus`).
    var statusForeground: (group: pid_t, agent: HookAgent?)?
    /// When the host last answered a `?`, and to which foreground group, so a program that keeps asking can't keep
    /// typing into the terminal while the next program gets its own answer.
    var statusAnswered: (group: pid_t, at: ContinuousClock.Instant)?
    /// When the shell last printed, on the hooks' clock (CLOCK_MONOTONIC_RAW, as `mono`), for the quiet rule (T3.3).
    private(set) var lastOutputMono: UInt64?
    /// Reports read in the current window (`Host.statusBudget`): a command the agent runs shares its process group,
    /// so a loop printing reports would otherwise flood the app with states and "finished" alerts.
    var statusWindow: (start: ContinuousClock.Instant, count: Int)?
    private lazy var shellToken: String? = ShellKey.token(for: id)
    /// The line last sent from the prompt; nil while away from one.
    private var sentLine: ShellLine?
    /// AC3: the Tab list the shell last offered at the prompt that shows (its number, how many choices); nil once the
    /// prompt is gone or the line changed.
    private var openChoices: (list: UInt32, count: Int, line: ShellLine)?
    private(set) var reaped = false
    /// The exit code once reaped; the exit frame waits for the PTY's last output (`finish`).
    private var endCode: Int32 = 0
    private var finished = false
    private(set) var disposed = false
    private weak var host: Host?
    /// Batch buffers kept from the gather thread while the client is behind on output (`outputHold`).
    private var heldBatches = 0
    /// Counts holds, so a stall check left over from an earlier one does nothing.
    private var holdNumber = 0
    /// Set when the client held the shell back for `stallTime`: it no longer does, until it catches up.
    private var clientStalled = false
    /// The attached window that reads the ring itself, with the host's end of its doorbell (`attachRing`).
    private var ringLink: RingLink?
    /// Batches waiting for that window to free room in the ring, oldest first. Each is still its gather buffer and
    /// owes its `Gather.release`, so with every buffer parked the gather thread stops and the shell waits.
    private var parked: [UnsafeBufferPointer<UInt8>] = []
    /// When a parked batch last went into the ring (or the first was parked): the stall clock.
    private var ringProgress: ContinuousClock.Instant?
    private var ringStallCheck = false
    /// Set when the ring window held the shell back for `stallTime`: its unread bytes are overwritten from then on
    /// (it finds itself lapped and starts over), until `ringResume` is free again.
    private var ringStalled = false
    /// The exit waits for the parked bytes, so a ring window reads all of them before the exit frame.
    private var exitAfterRing = false
    /// T0.13: stopped reading for a hand-over (`beginHandOver`); `handOverReady` runs once the gather thread is done.
    private(set) var handingOver = false
    private var handOverReady: (@MainActor () -> Void)?
    /// A copy of `master` taken for the hand-over, which outlives `dispose`; closed by `handOff` or `dispose`.
    private var handOverMaster: Int32 = -1
    /// The attached client. One that leaves (detach, takeover, close) is let go of any backpressure first.
    var client: Connection? {
        didSet {
            guard oldValue !== client else { return }
            oldValue?.inputDrained(pending: 0)
            clientStalled = false
            releaseHeld()
            closeRing()
        }
    }

    init(id: UUID, pid: pid_t, master: Int32, pipes: Gather.Pipes, ring: SharedRing, host: Host,
         startedAt: Double = Date().timeIntervalSince1970, adopted: Bool = false, model: ScreenModel?) {
        self.id = id
        self.pid = pid
        self.master = master
        self.ring = ring
        self.host = host
        self.startedAt = startedAt
        self.adopted = adopted
        self.model = model
        ttyName = ptsname(master).map { String(cString: $0) }
        HostSocket.setNonBlocking(master)
        // The gather thread counts as the second source: the fd closes once it has stopped using it.
        let closer = FDCloser(fd: master, sources: 2)
        input = Outbox(fd: master, closer: closer)
        processSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        gather = Gather(fd: master, pipes: pipes, model: model, deliver: { [weak self] bytes in self?.deliver(bytes) }, finished: {
            [weak self] eof in
            closer.sourceCancelled()
            if eof { self?.masterEnded() }
            self?.gatherStopped()
        })
        processSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reap() } }
        input.onError = { [weak self] code in
            log.debug("PTY write failed (\(code))")
            // The queue is gone with the error, so nothing holds the client back any more.
            self?.client?.inputDrained(pending: 0)
        }
        input.onFlush = { [weak self] pending in self?.client?.inputDrained(pending: pending) }
        gather.start()
        processSource.resume()
        // The child may exit before the process source is watching, so the owner calls reap() once it
        // has registered the session.
    }

    /// Spawns the shell (or `create.argv`) on a new PTY.
    static func spawn(id: UUID, create: OpenRequest.Create, host: Host) throws -> Session {
        let (argv, env) = launch(session: id, create: create)
        guard let path = argv.first else { throw SpawnError(code: EINVAL) }
        let cols = UInt16(clamping: create.cols > 0 ? create.cols : 80)
        let rows = UInt16(clamping: create.rows > 0 ? create.rows : 24)
        // Every C string is built before the fork; the child only makes async-signal-safe calls.
        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgv + cEnv).forEach { free($0) } }
        let pipes = try Gather.Pipes()
        let ring = try SharedRing.create(session: id)
        var master: Int32 = -1
        let model = ScreenModel(cols: cols, rows: rows)
        if model == nil { log.error("Couldn't make a screen model; this session's windows get the raw replay") }
        let pid = create.command != nil
            ? tk_spawn_pty_command(path, cArgv, cEnv, create.cwd, cols, rows, &master)
            : tk_spawn_pty(path, cArgv, cEnv, create.cwd, cols, rows, &master)
        guard pid > 0 else { throw SpawnError(code: errno) }
        return Session(id: id, pid: pid, master: master, pipes: pipes, ring: ring, host: host, model: model)
    }

    /// A session another host handed over (`Message.adopt`): its PTY's master and ring, already checked by the caller
    /// (`Host.adopt`). Reading starts at once; the input the old host hadn't written yet goes first.
    static func adopt(_ request: AdoptRequest, master: Int32, ring: SharedRing, host: Host) throws -> Session {
        try take(id: request.session, pid: request.pid, startedAt: request.startedAt, input: request.input,
                 master: master, ring: ring, host: host, adopted: true, model: nil)
    }

    /// A session already running on `master` (a hand-over, or this host's own across an exec, L6), reading from now
    /// on, with `input` the shell hadn't read yet going first. Without a `model` (another host's doesn't move), one
    /// starts from what the ring holds, which may begin mid-sequence and miss modes set before it, as a raw replay
    /// would; its size comes with the next resize.
    static func take(id: UUID, pid: pid_t, startedAt: Double, input: Data, master: Int32, ring: SharedRing, host: Host,
                     adopted: Bool, model: ScreenModel?) throws -> Session {
        let pipes = try Gather.Pipes()
        var model = model
        if model == nil {
            var size = winsize()
            _ = ioctl(master, TIOCGWINSZ, &size)
            let held = ring.contents()
            model = ScreenModel(cols: size.ws_col > 0 ? size.ws_col : 80, rows: size.ws_row > 0 ? size.ws_row : 24,
                                skipped: ring.written - UInt64(held.count))
            held.withUnsafeBytes { model?.feed($0) }
        }
        let session = Session(id: id, pid: pid, master: master, pipes: pipes, ring: ring, host: host,
                              startedAt: startedAt, adopted: adopted, model: model)
        if !input.isEmpty { session.input.enqueue(Array(input)) }
        return session
    }

    struct SpawnError: Error, CustomStringConvertible {
        let code: Int32
        var description: String { String(cString: strerror(code)) }
    }

    /// The app's guard folder (`DevBuild.guardFolder`), for this host's own bundle: a tagged dev build's under Debug.
    static let hooksFolder: String? = {
        guard let executable = PeerPolicy.processPath(getpid()),
              let home = getpwuid(getuid())?.pointee.pw_dir.map({ String(cString: $0) }) else { return nil }
        #if DEBUG
        let bundle = (0..<3).reduce(executable) { path, _ in (path as NSString).deletingLastPathComponent }
        let tag = DevBuild.tag(bundlePath: bundle)
        #else
        let tag: String? = nil
        #endif
        return DevBuild.guardFolder(home: home, tag: tag)
    }()

    /// The command and environment for a session. The shell integration plan is made once, from the environment
    /// the shell will get, so its exec and its variables always agree; a create.argv runs only what it names.
    static func launch(session: UUID, create: OpenRequest.Create) -> (argv: [String], env: [String: String]) {
        // A mod's command tab: its argv as it is, with no shell, and its own environment plus only what makes it a
        // terminal (TERM, COLORTERM, TERM_PROGRAM, the locale). Nothing of the host's or Coral's (no session id).
        if let command = create.command {
            let terminal = childEnvironment(session: session, create: create)
            var env = command.env
            for key in ["TERM", "COLORTERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION"] { env[key] = terminal[key] }
            for (key, value) in create.checkedLocale.kept { env[key] = value }
            return (command.argv, env)
        }
        var env = childEnvironment(session: session, create: create)
        guard create.argv == nil else { return (create.argv ?? [], env) }
        let plan = ShellIntegration.forLoginShell(environment: env)
        env = ShellIntegration.apply(plan.environment, to: env)
        // T3.5: where the integration's agent launchers find the app's hook files.
        if let hooks = hooksFolder { env[ShellIntegration.hooksKey] = hooks }
        // T1.9: the key the integration signs its reports with; it takes it out of the environment at once.
        if let token = ShellKey.token(for: session) { env[ShellKey.environmentKey] = token }
        // create.env (Debug tests) still has the last word.
        env.merge(create.env ?? [:]) { _, new in new }
        return (defaultCommand(exec: plan.exec), env)
    }

    // Adapted from Ghostty (MIT), src/termio/Exec.zig execCommand. macOS users expect login shells, and
    // login(1) sets up the session properly (getlogin, SHELL, hushlogin). But login cds to the home folder
    // unless given -l, and with -l the shell isn't a login shell; so login runs bash, whose `exec -l`
    // starts the real shell as a login shell in the folder the spawn chose. login only honors a
    // ~/.hushlogin in the working folder, so check for it here and pass -q.
    static func defaultCommand(exec: String) -> [String] {
        guard let pw = getpwuid(getuid()) else { return ["/bin/zsh", "-l"] }
        let user = String(cString: pw.pointee.pw_name)
        let home = String(cString: pw.pointee.pw_dir)
        var argv = ["/usr/bin/login"]
        if access(home + "/.hushlogin", F_OK) == 0 { argv.append("-q") }
        argv += ["-flp", user, "/bin/bash", "--noprofile", "--norc", "-c", exec]
        return argv
    }

    /// The host's environment cut down to `ShellEnvironment.keptFromHost`, this terminal's variables, and the app's
    /// `LANG` and `LC_*` (`create.locale`, whatever fails its check is dropped and logged); then `create.env` (Debug).
    static func childEnvironment(session: UUID, create: OpenRequest.Create) -> [String: String] {
        let locale = create.checkedLocale
        if !locale.dropped.isEmpty {
            log.error("Dropped locale variables a client sent: \(locale.dropped.joined(separator: " "), privacy: .public)")
        }
        var env = ShellEnvironment.make(host: ProcessInfo.processInfo.environment, session: session,
                                        termProgramVersion: create.termProgramVersion, locale: locale.kept)
        env.merge(create.env ?? [:]) { _, new in new }
        return env
    }

    // MARK: I/O

    var replay: [UInt8] { ring.contents() }

    /// A redraw of the screen (`ScreenModel.redraw`) and the ring offset it stands for: the window reads on from
    /// there. Comes on a later turn of the main queue, once every batch the model has parsed has been delivered;
    /// nil when there is no model, it failed, or model and ring don't line up (the session ended meanwhile), and the
    /// caller falls back to the replay. `fit` is the window's size, so the redraw lays out as its surface will.
    func redraw(fit: WindowSize?, _ done: @escaping @MainActor (_ redraw: (bytes: [UInt8], at: UInt64)?) -> Void) {
        guard let model, !disposed, !handingOver else { return done(nil) }
        if redrawsWaiting == 0 { gather.pauseModel() }
        redrawsWaiting += 1
        if let fit { model.resize(fit) }
        // Behind every batch already posted: the gather thread posts nothing more while paused.
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                // A ring window's batches may still be parked; they count once they are in the ring.
                let lined = parked.isEmpty ? model.redraw() : nil
                redrawsWaiting -= 1
                if redrawsWaiting == 0 { gather.resumeModel() }
                guard let lined, lined.parsed == ring.written else {
                    log.notice("The screen model isn't lined up with the ring; the window gets the replay")
                    return done(nil)
                }
                done((lined.bytes, lined.parsed))
            }
        }
    }

    /// Hands `connection`, the attached app, the ring and a doorbell (`Message.ring`): from now on it reads the
    /// output from the ring, starting with what the ring still holds, and gets no output frames. False when that
    /// couldn't be set up: the caller sends the replay as a frame and the client stays on frames.
    /// `start` is where the window's reading begins (`replayStart`): the oldest byte held, or where a window that
    /// moved here from another host had got to.
    func attachRing(for connection: Connection, start: UInt64) -> Bool {
        guard connection === client, ringLink == nil else { return false }
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return false }
        var on: Int32 = 1
        for fd in pair {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            HostSocket.setNonBlocking(fd)
            // A ring after the other end left must fail, not raise SIGPIPE (the app doesn't ignore it).
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        // A new window starts with everything the ring holds, one that was here before starts over too, and what the
        // window it replaced still writes no longer counts.
        ring.beginAttach(start: start)
        guard connection.sendRing(start: start, fds: [ring.fd, pair[1]]) else {
            close(pair[0])
            close(pair[1])
            return false
        }
        close(pair[1])
        ringStalled = false
        ringLink = RingLink(fd: pair[0]) { [weak self] in self?.drainParked() }
        return true
    }

    /// The ring window left: whatever waited for it goes into the ring now, for the next one's replay.
    private func closeRing() {
        guard let link = ringLink else { return }
        ringLink = nil
        link.cancel()
        flushParked()
    }

    /// Where a reattach's output starts: `resumeAt` while the ring still holds it (a window that already has the
    /// output up to there), else the oldest byte the ring holds (the whole replay).
    func replayStart(resumeAt: UInt64?) -> UInt64 {
        let written = ring.written
        let oldest = written > UInt64(ring.capacity) ? written - UInt64(ring.capacity) : 0
        guard let resumeAt, resumeAt >= oldest, resumeAt <= written else { return oldest }
        return resumeAt
    }

    /// Every byte ever read from the PTY, including what the ring no longer holds.
    var outputBytes: UInt64 { ring.written }

    /// Up to `limit` bytes of output from offset `from`, clipped to what the ring still holds (`SharedRing.bytes`).
    func scrollback(from: UInt64, limit: Int) -> (start: UInt64, bytes: [UInt8]) {
        ring.bytes(from: from, limit: limit)
    }

    /// Queues input for the shell and tells `connection` how far behind the shell is, so it can stop reading its
    /// socket while the shell isn't keeping up. Nothing is dropped while the shell lives.
    func write(_ bytes: [UInt8], from connection: Connection) {
        guard !reaped else { return }
        input.enqueue(bytes)
        connection.inputQueued(pending: input.pending)
        host?.sessionActivity(self)
    }

    /// Input queued for the terminal and not yet written: the host types into the agent only when there is none
    /// (`AgentTyping.decide`), since what waits may be what ends it.
    var hasPendingInput: Bool { input.pending > 0 }
    /// Whether the program in the session has bracketed paste on (mode 2004), by the host's screen model; nil without
    /// one (a session another host handed over before its first output).
    var bracketedPaste: Bool? { model?.bracketedPaste() }

    /// Queues input the host itself sends (a chat message typed into the agent, `Message.agentType`). The host types
    /// only when nothing else waits (`hasPendingInput`), so this is written next. No backpressure: the host checked
    /// its size first.
    func type(_ bytes: [UInt8]) {
        guard !reaped, !disposed else { return }
        input.enqueue(bytes)
        host?.sessionActivity(self)
    }

    /// True while the shell's terminal waits for a password (`PasswordPrompt`). The host asks only for sessions a
    /// window is attached to and someone watches, after their output or input (`Host.sessionActivity`).
    var isPasswordPrompt: Bool {
        guard !disposed, !reaped else { return false }
        return PasswordPrompt.isPasswordPrompt(fd: master)
    }

    func resize(_ size: WindowSize) {
        guard !reaped else { return }
        var ws = winsize(ws_row: size.rows, ws_col: size.cols, ws_xpixel: size.widthPx, ws_ypixel: size.heightPx)
        // The kernel sends SIGWINCH to the foreground job.
        if ioctl(master, TIOCSWINSZ, &ws) != 0 { log.debug("TIOCSWINSZ failed (\(errno))") }
        model?.resize(size)
    }

    /// One batch from the gather thread. With a ring window: one copy, into the ring, which the window reads in
    /// place. Otherwise two: into the ring and into the client's socket (or its backlog).
    private func deliver(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !masterEOF else { return gather.release() }
        lastOutputAt = .now
        lastOutputMono = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        shellOutput(bytes)
        // A password prompt always writes something: its prompt, or the echo of the line that started it.
        host?.sessionActivity(self)
        if ringLink != nil {
            if ringStalled && ring.free >= Self.ringResume { ringStalled = false }
            parked.append(bytes)
            return drainParked()
        }
        ring.append(UnsafeRawBufferPointer(bytes))
        client?.sendOutput(bytes)
        guard let client, !clientStalled, client.outputPending > Self.outputHold else { return gather.release() }
        heldBatches += 1
        guard heldBatches == 1 else { return }
        holdNumber += 1
        let hold = holdNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stallTime) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.holdNumber == hold, self.heldBatches > 0 else { return }
                log.notice("Session's client is \(self.client?.outputPending ?? 0) bytes behind for \(Self.stallTime) s; not waiting for it")
                self.clientStalled = true
                self.releaseHeld()
            }
        }
    }

    /// T1.9: the line at the prompt if it changed, then the shell's reports in this batch. The model has parsed this
    /// batch already (`Gather` feeds it first), and maybe a later one, which only makes the line newer. The line goes
    /// first so a Tab list in the same batch belongs to the line it was made on.
    private func shellOutput(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let host else { return }
        for found in programStatus.feed(bytes) { host.programStatus(found, in: self) }
        let reports = shellReports.feed(bytes)
        let line = model?.typedLine()
        if line != sentLine {
            sentLine = line
            if let open = openChoices, line != open.line { openChoices = nil }
            if let line {
                if line.text.utf8.count <= ShellEvent.maxText { host.shellEvent(ShellEvent(session: id, kind: .line(line))) }
            } else {
                host.shellEvent(ShellEvent(session: id, kind: .away))
            }
        }
        for report in reports {
            guard let token = shellToken, report.key == token else { continue }
            if report.kind == "t" {
                tabChoices(report, line: line, host: host)
            } else if let kind = report.event {
                host.shellEvent(ShellEvent(session: id, kind: kind))
            }
        }
    }

    /// AC3: zsh's Tab choices. zsh lists and inserts nothing once it sent them, so whenever no window can show them (the
    /// report doesn't read, no app at v10 listens) the host types pick 0 at once: zsh then runs its own Tab.
    private func tabChoices(_ report: ShellReportScanner.Report, line: ShellLine?, host: Host) {
        guard let line, let list = report.fields["n"].flatMap({ UInt32($0) }) else { return }
        guard case .choices(var choices)? = report.event, host.hasShellListener else {
            type(ShellPickRequest(session: id, list: list, index: 0).bytes)
            return
        }
        choices.column = line.column
        choices.row = line.row
        openChoices = (list, choices.items.count, line)
        host.shellEvent(ShellEvent(session: id, kind: .choices(choices)))
    }

    /// AC3: types the pick for Tab list `request.list` (0: zsh's own Tab), only while that list's prompt and line still
    /// show; false when it didn't.
    func pick(_ request: ShellPickRequest) -> Bool {
        guard !reaped, !disposed, let open = openChoices, open.list == request.list,
              (0...open.count).contains(request.index), sentLine == open.line else { return false }
        openChoices = nil
        type(request.bytes)
        return true
    }

    /// Called by the attached client after each write to its socket, with how much output it still holds.
    func outputDrained(pending: Int, from connection: Connection) {
        guard connection === client, pending <= Self.outputHold / 2 else { return }
        clientStalled = false
        releaseHeld()
    }

    /// Moves parked batches into the ring while they fit (all of them once the window stalled), ringing the window
    /// when it waits for data. When the next one doesn't fit it asks the window to ring back (`hostWaiting`) and
    /// waits; the stall clock runs meanwhile.
    private func drainParked() {
        guard let link = ringLink else { return flushParked() }
        while let next = parked.first {
            if !ringStalled && ring.free < next.count {
                ring.hostWaiting = true
                SharedRing.fence()
                // The window may have fed more before it saw the flag.
                guard ring.free >= next.count else { return watchRingStall() }
                ring.hostWaiting = false
            }
            ring.append(UnsafeRawBufferPointer(next))
            parked.removeFirst()
            gather.release()
            ringProgress = .now
            if ring.takeWindowWaiting() { link.ring() }
        }
        ringProgress = nil
        finishAfterRing()
    }

    /// The exit that waited for parked bytes goes out now that they're in, on its own turn of the main queue: this
    /// may run inside `client`'s didSet (`closeRing`), in the middle of an open.
    private func finishAfterRing() {
        guard exitAfterRing else { return }
        exitAfterRing = false
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.finish() } }
    }

    /// Checks `stallTime` after the last progress whether the ring window still holds the shell back.
    private func watchRingStall() {
        if ringProgress == nil { ringProgress = .now }
        guard !ringStallCheck else { return }
        ringStallCheck = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stallTime) { [weak self] in
            MainActor.assumeIsolated { self?.ringStallCheckFired() }
        }
    }

    private func ringStallCheckFired() {
        ringStallCheck = false
        guard ringLink != nil, !parked.isEmpty, let since = ringProgress else { return }
        let waited = ContinuousClock.now - since
        guard waited >= .seconds(Self.stallTime) else { return watchRingStall() }
        log.notice("Session's ring window hasn't read for \(Self.stallTime) s; not waiting for it")
        ringStalled = true
        ring.hostWaiting = false
        drainParked()
    }

    /// Everything parked goes into the ring at once, overwriting what no one will read now (no ring window, or the
    /// session is ending).
    private func flushParked() {
        for bytes in parked { ring.append(UnsafeRawBufferPointer(bytes)) }
        gather.release(parked.count)
        parked = []
        ringProgress = nil
        finishAfterRing()
    }

    private func releaseHeld() {
        guard heldBatches > 0 else { return }
        gather.release(heldBatches)
        heldBatches = 0
    }

    /// The PTY hung up (every slave fd closed): no more output, and once reaped the session ends.
    private func masterEnded() {
        guard !masterEOF else { return }
        masterEOF = true
        // The exit itself comes from the process source; this catches a child that is already gone.
        if !reaped {
            reap()
        } else if dry {
            finish()
        }
    }

    /// True once the PTY has run dry.
    private var dry: Bool {
        #if DEBUG
        return masterEOF && !Self.holdsDrain
        #else
        return masterEOF
        #endif
    }

    /// Reaps the child if it has exited. Safe to call any number of times. The session ends when the PTY runs
    /// dry or `drainTime` later, whichever is first, so the shell's last output reaches the client before the
    /// exit; it keeps flowing through the gather thread meanwhile, so the main queue never waits on it.
    func reap() {
        guard !reaped else { return }
        if adopted {
            // kill(0) answers EPERM for login(1), which is setuid root: alive all the same.
            guard kill(pid, 0) != 0, errno == ESRCH else { return }
            reaped = true
            endCode = 0
        } else {
            var status: Int32 = 0
            let r = waitpid(pid, &status, WNOHANG)
            guard r == pid || (r < 0 && errno == ECHILD) else { return }
            reaped = true
            endCode = r < 0 ? 0 : Self.exitCode(status)
        }
        if dry { return finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.drainTime) { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    private func finish() {
        guard !finished else { return }
        // A ring window gets every byte before the exit frame; `drainParked` comes back here once they're in.
        guard parked.isEmpty else {
            exitAfterRing = true
            return watchRingStall()
        }
        finished = true
        log.info("Session ended with status \(self.endCode)")
        client?.send(.exit(endCode))
        host?.sessionEnded(self)
    }

    /// The exit code, or 128 + the signal for a killed process (wait(2) status layout).
    nonisolated static func exitCode(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        if signal == 0 { return (status >> 8) & 0xff }
        return 128 + signal
    }

    /// Hangs up the shell like a closed terminal would: SIGHUP to its process group and the PTY's
    /// foreground job, SIGKILL two seconds later if it's still there. A shell already reaped and draining (a
    /// background job still holds the PTY) ends at once: nobody waits for that output any more.
    func hangUp() {
        guard !reaped else {
            // Nobody waits for that output: what's parked goes into the ring now instead of holding the end back.
            flushParked()
            return finish()
        }
        signalGroups(SIGHUP)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.reaped else { return }
                log.notice("Session ignored SIGHUP; sending SIGKILL")
                self.signalGroups(SIGKILL)
            }
        }
    }

    /// Sends `signal` to the job the terminal shows (its foreground process group), else the session's own group, as a
    /// key typed in the window would (`Message.signal`).
    func signalForeground(_ signal: Int32) {
        guard !reaped, !disposed else { return }
        let foreground = tcgetpgrp(master)
        // login(1) is setuid root: its own group answers EPERM, and the shell under it still gets the signal.
        _ = killpg(foreground > 0 ? foreground : pid, signal)
    }

    private func signalGroups(_ signal: Int32) {
        // login(1) is setuid root, so signalling its group can fail with EPERM for login itself
        // while still reaching the shell.
        _ = killpg(pid, signal)
        let foreground = tcgetpgrp(master)
        if foreground > 0 && foreground != pid { _ = killpg(foreground, signal) }
    }

    // MARK: Hand-over (T0.13)

    /// Stops reading the PTY for a hand-over to another host, then runs `ready` once every byte already read is in the
    /// ring (the gather thread posts its last batch before it says it stopped). The shell keeps running and its new
    /// output waits in the PTY for the adopting host. Input still reaches it meanwhile. `ready` runs at once for a
    /// session that is already ending; `handOff` then gives nil.
    func beginHandOver(ready: @escaping @MainActor () -> Void) {
        guard !handingOver, !disposed, !masterEOF, !reaped else { return ready() }
        handOverMaster = fcntl(master, F_DUPFD_CLOEXEC, 0)
        guard handOverMaster >= 0 else {
            log.error("Couldn't copy a session's PTY for the hand-over (\(errno))")
            return ready()
        }
        handingOver = true
        handOverReady = ready
        gather.stop()
    }

    private func gatherStopped() {
        guard let ready = handOverReady else { return }
        handOverReady = nil
        // Nothing reads the ring for a window any more: what waited for one goes in now, for the next host's replay.
        ringLink?.cancel()
        ringLink = nil
        flushParked()
        ready()
    }

    /// What the adopting host needs, with the master's copy and the ring's fd to send along (`Message.adopt`), or nil
    /// when this session can't move (it ended meanwhile, or the copy failed). Takes the input not yet written, so call
    /// it right before sending; the master's copy is the caller's to close after the send.
    func handOff() -> (request: AdoptRequest, fds: [Int32])? {
        guard handingOver, !disposed, !reaped, !masterEOF, handOverMaster >= 0 else { return nil }
        var queued = input.takePending()
        if queued.count > AdoptRequest.maxInput {
            log.error("Dropped \(queued.count - AdoptRequest.maxInput) bytes of input a shell hadn't read at hand-over")
            queued = Array(queued.prefix(AdoptRequest.maxInput))
        }
        let copy = handOverMaster
        handOverMaster = -1
        return (AdoptRequest(session: id, pid: pid, startedAt: startedAt, input: Data(queued)), [copy, ring.fd])
    }

    /// True once `beginHandOver`'s reading has stopped and everything read is in the ring: the PTY may move.
    var readyToMove: Bool { handingOver && handOverReady == nil }

    /// The screen as a redraw, for the exec hand-off (L6): taken after `beginHandOver`, when nothing feeds the model.
    func screenForHandOff() -> (bytes: [UInt8], parsed: UInt64)? {
        guard let screen = model?.redraw(), screen.parsed == ring.written else { return nil }
        return screen
    }

    /// Stops watching and closes the PTY, which hangs up anything still holding its slave.
    func dispose() {
        disposed = true
        if !masterEOF {
            masterEOF = true
            gather.stop()
        }
        releaseHeld()
        ringLink?.cancel()
        ringLink = nil
        gather.release(parked.count)
        parked = []
        processSource.cancel()
        input.cancel()
        client = nil
        if handOverMaster >= 0 {
            close(handOverMaster)
            handOverMaster = -1
        }
        // A hand-over waiting on this session goes on without it.
        let ready = handOverReady
        handOverReady = nil
        ready?()
    }
}
