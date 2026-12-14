import Darwin
import Foundation
import GhosttyKit
import os
import TerminalKit
import TerminalKitRing

/// How every window's surface reaches its session (T0.12, T4.1): the surface is host-managed (vendor patch 0002), with
/// no child or PTY of its own, and this is its link to its session, on the socket host or through the agent
/// (`route`). The link is a thread that reads the host's frames and feeds output to Ghostty
/// (`ghostty_surface_write_buffer`, which takes the renderer lock itself, as Ghostty's own read thread does), and
/// writes the surface's input and resizes. The thread owns all socket I/O; Ghostty's termio thread only queues frames
/// here (`queueInput`, `resized`) and never waits, so a big paste queues in memory as it would in Ghostty's own write
/// queue, and nothing it does can block on the shell. One output frame is one feed call: the host already batches
/// (`Gather`).
///
/// Every feed asks for the ring (the engine decided on it 2026-10-27; Chat and ask cards need it, `AgentLink`): the
/// host hands over the session's `SharedRing` after attaching, and output no longer comes as frames: the thread parses
/// the ring in place and stores how far it got, and the two sides ring a doorbell socket only when the other one
/// waits. A host too old for the ring refuses that greeting, and the feed asks again for output frames.
///
/// The session outlives the feed: `stop` (window closed) only hangs up. Through the agent, two things move it to the
/// socket host: the agent's host handing the session over (`HandOverNote.moved`, T0.13), after which it reopens there
/// from what it already shows, and a host retiring after an update refusing to create it (`HostXPC.updatingRefusal`).
final class HostFeed: @unchecked Sendable {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "host-feed")
    /// Holds two frames at the 1 MiB limit, so a whole frame always fits after compacting.
    private static let readCapacity = 2 * (Frame.maxLength + Frame.headerSize)
    /// The largest payload of one input frame.
    private static let inputChunk = 64 * 1024
    /// The most one feed call parses from the ring: one lock hold, as Ghostty's own batches.
    private static let feedChunk = 64 * 1024
    /// The most one pass parses before the thread looks at the socket again, so input still goes out in a flood.
    private static let feedPass = 4 * feedChunk
    /// T1.5: while the surface is on screen but not focused, its output goes in at most this often, so it draws at most about 30
    /// frames a second (Ghostty draws on every feed). The poll waits out the rest, so the last output always goes in.
    static let pacedInterval: UInt64 = 33_000_000

    let session: UUID
    private let cwd: String
    private let socketPath: String
    private let hostExecutable: String
    private let termProgramVersion: String
    private let lang: String
    /// Through the agent's host (`PTYHostClient.feedRoute`) until something moves the window to the socket host.
    private var route: PTYHostClient.Route
    /// Set after a hand-over: reopen the session (never create it) where this window got to (`OpenRequest.resumeAt`;
    /// nil when it can't tell, and then the replay starts over).
    private var resuming = false
    private var resumeAt: UInt64?
    /// On output frames: the absolute output offset this window has shown (`AttachedReply.outputStart` plus every byte
    /// since); nil from a host too old to say. The ring path's is `consumed`.
    private var outputOffset: UInt64?
    /// Where the output after the last `attached` starts, for a ring window the host gave frames instead.
    private var attachedStart: UInt64?
    /// Set after `HandOverNote.upgrading`: the next connect waits up to `upgradeWait` for the new image.
    private var awaitingUpgrade = false
    /// Until when, after `HandOverNote.upgrading`, a connection that ends before the host passed its check connects
    /// again: one made during the exec waits on the listener the new image then replaces (`Host.start`, O1.6a).
    private var upgradeRetryUntil: Date?
    private static let upgradeWait: TimeInterval = 10
    /// T4.1: output-frame bytes still to come that redraw the screen (`AttachedReply.redraw`); they stand for no offset.
    private var redrawLeft: UInt64 = 0
    /// The open request, held until the host is checked (`hostChecked`).
    private var heldOpen: [UInt8]?
    /// On the socket, whether the host answered as our signed host (`HostSocket.answeredAsListener`, O1.6a). Nothing
    /// but hello goes out before: no open, no keystroke. Always true on an XPC stream, whose peer libxpc checked.
    private var hostChecked = true
    /// Whether to ask for the ring: false once an older host refused the greeting that needs it (`serve`).
    private var useRing = true
    private let wake: (read: Int32, write: Int32)
    private let done = DispatchSemaphore(value: 0)
    /// Set by the owner right after the surface exists, before `start`; only the thread reads it after that.
    private var surface: ghostty_surface_t?

    // Guarded by `lock`.
    private let lock = NSLock()
    private var outgoing = WriteQueue()
    private var size: WindowSize?
    private var attached = false
    private var stopping = false
    /// True from a wake byte written until the thread drains the pipe, so a burst of writes rings once.
    private var rung = false
    private var shellEnded = false
    /// Set while the surface is on screen but not focused (`pace`).
    private var paced = false

    // Thread only.
    private var fd: Int32 = -1
    private let readBuffer: UnsafeMutableRawPointer
    private var readStart = 0
    private var readEnd = 0
    private let startedAt = ContinuousClock.now
    /// Fds that came with the last reads (SCM_RIGHTS), for the `ring` frame they belong to.
    private var receivedFDs: [Int32] = []
    private var ring: SharedRing?
    private var doorbell: Int32 = -1
    /// How far this window has parsed the ring.
    private var consumed: UInt64 = 0
    /// Set once a lap during parsing was logged.
    private var lapLogged = false
    /// When output last went into the surface, in uptime nanoseconds.
    private var lastFed: UInt64 = 0

    /// A mod's command tab (P2.4): the session starts with this argv and environment, with no shell; nil starts the
    /// login shell. Only the broker's command tabs set it (`TabStarter.openCommandTab`).
    private let command: OpenRequest.Create.Command?

    /// A command tab goes only through the agent's host, by XPC, in Release (P2.4): the host takes it from nowhere
    /// else, so it never falls back to the socket host, and never to a login shell. Debug's tests use the socket.
    #if DEBUG
    static let commandsNeedXPC = false
    #else
    static let commandsNeedXPC = true
    #endif
    /// What a command tab says when the agent's host is older than this build (an update not finished) or gone.
    static let commandUpdating = "Coral is finishing an update. Open this tab again in a moment."
    static let commandNeedsAgent = "This tab needs Coral Terminal on in Login Items. Turn it on, then open the tab again."

    init?(session: UUID, cwd: String, socketPath: String, hostExecutable: String, termProgramVersion: String,
          lang: String, route: PTYHostClient.Route = .socket, command: OpenRequest.Create.Command? = nil) {
        self.command = command
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        for fd in fds {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        }
        wake = (fds[0], fds[1])
        self.session = session
        self.cwd = cwd
        self.socketPath = socketPath
        self.hostExecutable = hostExecutable
        self.termProgramVersion = termProgramVersion
        self.lang = lang
        self.route = route
        readBuffer = .allocate(byteCount: Self.readCapacity, alignment: 16)
    }

    deinit {
        readBuffer.deallocate()
        close(wake.read)
        close(wake.write)
    }

    /// True once the host said the shell ended (the one case whose window should close).
    var ended: Bool { lock.withLock { shellEnded } }

    /// Rung by the thread each time output went into the surface (`onNextOutput`).
    private let outputBell = OutputBell()
    /// The same for the agent commands' underlines (AC1), which ask apart from the images'.
    private let commandBell = OutputBell()

    /// Runs `ring` once, on this feed's thread, right after the next output went into the surface: for what the
    /// window draws over the screen (the underlines of pasted images), since the engine never says a frame changed.
    /// One ask at a time, so a flood of output costs the window one call until it asks again; nil takes it back.
    func onNextOutput(_ ring: (@Sendable () -> Void)?) {
        outputBell.arm(ring)
    }

    func onNextCommandOutput(_ ring: (@Sendable () -> Void)?) {
        commandBell.arm(ring)
    }

    /// T1.5: a paced surface takes its output at most once per `pacedInterval`. Focused again, what waits goes
    /// in at once.
    func pace(_ on: Bool) {
        let changed = lock.withLock {
            defer { paced = on }
            return paced != on
        }
        if changed, !on { wakeThread() }
    }

    /// How long a paced feed waits before output that came at `now` goes in, in whole milliseconds rounded up; nil
    /// when it goes in now. A host waiting for room is never kept waiting.
    nonisolated static func paceDelay(paced: Bool, pending: Bool, hostWaiting: Bool, lastFed: UInt64,
                                      now: UInt64) -> Int32? {
        guard paced, pending, !hostWaiting else { return nil }
        let due = lastFed &+ pacedInterval
        guard now < due, due - now <= pacedInterval else { return nil }
        return Int32((due - now + 999_999) / 1_000_000)
    }

    /// The callbacks for `ghostty_surface_config_s`, with this feed as their userdata. The surface must not outlive
    /// the feed: the owner frees it before letting go.
    func configure(_ config: inout ghostty_surface_config_s) {
        config.backend = GHOSTTY_SURFACE_IO_BACKEND_HOST_MANAGED
        config.receive_userdata = Unmanaged.passUnretained(self).toOpaque()
        config.receive_buffer = { userdata, bytes, count in
            guard let userdata, let bytes else { return }
            Unmanaged<HostFeed>.fromOpaque(userdata).takeUnretainedValue()
                .queueInput(UnsafeBufferPointer(start: bytes, count: count))
        }
        config.receive_resize = { userdata, cols, rows, width, height in
            guard let userdata else { return }
            Unmanaged<HostFeed>.fromOpaque(userdata).takeUnretainedValue().resized(WindowSize(
                cols: cols, rows: rows, widthPx: UInt16(clamping: width), heightPx: UInt16(clamping: height)))
        }
    }

    func start(surface: ghostty_surface_t) {
        self.surface = surface
        let thread = Thread { [self] in run() }
        thread.name = "host-feed"
        // The same class as Ghostty's own read pipeline.
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Ends the thread and hangs up on the host; the session keeps running. Waits for the thread, which may be inside
    /// a feed call, so the surface can be freed afterwards. False if it didn't end in time: then the surface must not
    /// be freed.
    @discardableResult
    func stop(timeout: TimeInterval = 2) -> Bool {
        let first = lock.withLock {
            let first = !stopping
            stopping = true
            return first
        }
        guard first else { return true }
        wakeThread()
        guard surface != nil else { return true }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            Self.log.error("The feed of a closed window didn't stop in time")
            return false
        }
        return true
    }

    // MARK: From Ghostty's termio thread

    private func queueInput(_ bytes: UnsafeBufferPointer<UInt8>) {
        var offset = 0
        lock.lock()
        while offset < bytes.count {
            let chunk = UnsafeBufferPointer(rebasing: bytes[offset..<min(bytes.count, offset + Self.inputChunk)])
            appendFrame(.input, chunk)
            offset += chunk.count
        }
        lock.unlock()
        wakeThread()
    }

    private func resized(_ size: WindowSize) {
        lock.lock()
        self.size = size
        if attached { appendResize(size) }
        lock.unlock()
        wakeThread()
    }

    /// Under `lock`.
    private func appendFrame(_ type: FrameType, _ payload: UnsafeBufferPointer<UInt8>) {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Frame.headerSize) { header in
            // Payloads here stay far below the frame limit.
            try? Frame.writeHeader(type, payloadCount: payload.count, to: UnsafeMutableRawPointer(header.baseAddress!))
            outgoing.append(UnsafeBufferPointer(header))
        }
        outgoing.append(payload)
    }

    /// Under `lock`.
    private func appendResize(_ size: WindowSize) {
        guard let bytes = try? Message.resize(size).encoded() else { return }
        outgoing.append(bytes)
    }

    private func wakeThread() {
        let needed = lock.withLock {
            let needed = !rung
            rung = true
            return needed
        }
        guard needed else { return }
        var byte: UInt8 = 1
        _ = write(wake.write, &byte, 1)
    }

    // MARK: The thread

    private func run() {
        defer { done.signal() }
        guard let surface else { return }
        let outcome = serve()
        closeConnection()
        // A closing window gets nothing more: its owner waits for this thread on the main thread, and an exit report
        // may wait for the main thread to drain the app's mailbox.
        if lock.withLock({ stopping }) { return }
        switch outcome {
        case .stopped:
            return
        case .exited(let code):
            lock.withLock { shellEnded = true }
            report(exit: UInt32(bitPattern: code), surface: surface)
        case .failed(let message):
            // Shown under the screen, with Ghostty's exited note after it.
            let text = Array("\r\n\(message)\r\n".utf8)
            text.withUnsafeBufferPointer { ghostty_surface_write_buffer(surface, $0.baseAddress, UInt($0.count)) }
            report(exit: 1, surface: surface)
        case .olderHost, .moved, .updating, .upgrading:
            // `serve` handles these and never returns them.
            break
        }
    }

    private func moveToSocket() {
        route = .socket
        PTYHostClient.moveToSocket(session)
    }

    /// After a hand-over, the new host's output starts at `start`. Anywhere but where this window was, the screen
    /// starts over before the replay, as a fresh window's does.
    private func resumedAt(_ start: UInt64?) {
        guard resuming else { return }
        resuming = false
        guard let resumeAt, start == resumeAt else {
            Self.log.notice("Reopened past what this window showed; the screen starts over")
            let clear = Array("\u{1b}[H\u{1b}[2J\u{1b}[3J".utf8)
            guard let surface else { return }
            clear.withUnsafeBufferPointer { ghostty_surface_write_buffer(surface, $0.baseAddress, UInt($0.count)) }
            return
        }
    }

    private func closeConnection() {
        if fd >= 0 { close(fd) }
        fd = -1
        if doorbell >= 0 { close(doorbell) }
        doorbell = -1
        receivedFDs.forEach { close($0) }
        receivedFDs = []
        ring = nil
        readStart = 0
        readEnd = 0
    }

    private func report(exit code: UInt32, surface: ghostty_surface_t) {
        let ms = (ContinuousClock.now - startedAt).components
        let runtime = UInt64(max(0, ms.seconds)) * 1000 + UInt64(max(0, ms.attoseconds) / 1_000_000_000_000_000)
        // Off the main thread on purpose: it may wait for room in the app's mailbox, which the main thread drains.
        ghostty_surface_process_exit(surface, code, runtime)
    }

    private enum Outcome {
        case stopped
        case exited(Int32)
        case failed(String)
        /// The host refused the version the ring needs before attaching: a host from before the ring, still running
        /// after an app update. `serve` tries again on output frames.
        case olderHost
        /// The agent's host handed the session to the socket host (T0.13): reopen it there.
        case moved
        /// The agent's host is retiring after an update and took no new session: create it on the socket host.
        case updating
        /// The host is replacing itself with its updated binary (L6, `HandOverNote.upgrading`) and keeps the session:
        /// reopen it on the same route, where this window was if it had attached.
        case upgrading(attached: Bool)
    }

    private func serve() -> Outcome {
        while true {
            let outcome = serveOnce()
            switch outcome {
            case .olderHost:
                Self.log.notice("The session host predates the shared ring; this window reads output frames")
                useRing = false
            case .moved:
                Self.log.notice("The session moved to the socket host; reopening it there")
                resuming = true
                // Where this window got to, read before the connection and the ring go.
                resumeAt = ring != nil ? consumed : outputOffset
                moveToSocket()
            case .updating:
                if command != nil, Self.commandsNeedXPC {
                    Self.log.notice("The session host is updating; a command tab waits for it")
                    return .failed(Self.commandUpdating)
                }
                Self.log.notice("The session host is updating; this window uses the socket")
                moveToSocket()
            case .upgrading(let wasAttached):
                Self.log.notice("The session host is updating in place; reopening the session there")
                if wasAttached {
                    resuming = true
                    resumeAt = ring != nil ? consumed : outputOffset
                }
                awaitingUpgrade = true
                upgradeRetryUntil = Date().addingTimeInterval(Self.upgradeWait)
            case .failed where !hostChecked && (upgradeRetryUntil.map { Date() < $0 } ?? false):
                // Never past the check: still only our host, signed and on its own listener, is taken.
                Self.log.notice("The updated session host isn't checked yet; connecting again")
                usleep(100_000)
            default:
                return outcome
            }
            closeConnection()
            lock.withLock {
                attached = false
                // A frame half written to the old host can't go to the new one; what the shell hadn't read yet moved
                // with the session.
                if route == .socket { outgoing = WriteQueue() }
            }
        }
    }

    private func serveOnce() -> Outcome {
        let lost = "Coral Terminal lost its session host."
        if command != nil, Self.commandsNeedXPC, route != .xpc {
            Self.log.error("A command tab has no agent's host to open in; it opens nowhere else")
            return .failed(Self.commandNeedsAgent)
        }
        // Only a connection made and not yet checked is retried after an upgrade; a failed connect or a refused
        // command tab is not.
        hostChecked = true
        guard let connected = connect() else {
            if command != nil, Self.commandsNeedXPC { return .failed(Self.commandNeedsAgent) }
            return lock.withLock({ stopping }) ? .stopped : .failed("Coral Terminal couldn't start its session host.")
        }
        fd = connected
        HostSocket.setNonBlocking(fd)
        // Hello and open go first, ahead of anything the surface queued meanwhile; the size is the surface's latest.
        let size = lock.withLock { self.size } ?? WindowSize(cols: 80, rows: 24)
        let create = OpenRequest.Create(cwd: cwd, cols: Int(size.cols), rows: Int(size.rows),
                                        termProgramVersion: termProgramVersion, locale: ["LANG": lang], command: command)
        // Reopened after a hand-over: never create (a session that ended meanwhile stays ended), and resume.
        // A fresh surface asks for a redraw from the host's copy of the screen (T4.1); a resumed one has the screen.
        let open = Message.open(OpenRequest(session: session, create: resuming ? nil : create, ring: useRing ? true : nil,
                                            resumeAt: resuming ? resumeAt : nil, redraw: resuming ? nil : true))
        // The ring frame is version 4, resuming version 6; frames alone need only the first version.
        var version = resuming ? FrameType.adopt.sinceVersion
            : useRing ? FrameType.ring.sinceVersion : TerminalKit.minimumVersion
        // An older host would ignore the command and start a login shell: it is refused at hello instead.
        if command != nil, !resuming { version = max(version, TerminalKit.commandVersion) }
        guard let hello = try? Message.hello(version: UInt16(version)).encoded(), let opening = try? open.encoded()
        else { return .failed(lost) }
        var first = WriteQueue()
        // On the socket the open waits for the host's hello and its check (O1.6a); through XPC it goes with hello.
        hostChecked = route == .xpc
        heldOpen = hostChecked ? nil : opening
        first.append(hostChecked ? hello + opening : hello)

        var timeout: Int32 = -1
        while true {
            let (writeFirst, hasOutgoing, stop) = lock.withLock { (first.pending > 0, outgoing.pending > 0 && hostChecked, stopping) }
            if stop { return .stopped }
            var fds = [
                pollfd(fd: fd, events: Int16(POLLIN) | (writeFirst || hasOutgoing ? Int16(POLLOUT) : 0), revents: 0),
                pollfd(fd: wake.read, events: Int16(POLLIN), revents: 0),
                pollfd(fd: doorbell, events: Int16(POLLIN), revents: 0),
            ]
            // Still behind on the ring: look at the sockets without waiting, then parse on. Paced: wait out the pace.
            if poll(&fds, doorbell >= 0 ? 3 : 2, timeout) < 0 {
                if errno == EINTR { continue }
                return .failed(lost)
            }
            if doorbell >= 0 && fds[2].revents != 0 {
                var trash = [UInt8](repeating: 0, count: 64)
                while read(doorbell, &trash, trash.count) > 0 {}
                // The host's end is gone: stop polling it, or poll returns at once forever. The connection's own
                // close ends this loop.
                if fds[2].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                    close(doorbell)
                    doorbell = -1
                }
            }
            if fds[1].revents != 0 {
                var trash = [UInt8](repeating: 0, count: 64)
                while read(wake.read, &trash, trash.count) > 0 {}
                lock.withLock { rung = false }
            }
            if fds[0].revents & Int16(POLLOUT) != 0 {
                do {
                    if first.pending > 0 { try first.flush(fd) }
                    if first.pending == 0, hostChecked { try lock.withLock { try outgoing.flush(fd) } }
                } catch {
                    return .failed(lost)
                }
            }
            if fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
                if let outcome = readFrames() { return outcome }
                if hostChecked, let opening = heldOpen {
                    heldOpen = nil
                    first.append(opening)
                }
            }
            timeout = feedPaced()
        }
    }

    /// Feeds the ring now, or, paced, says how long to wait first. The poll's timeout: 0 when more is already there,
    /// -1 when caught up.
    private func feedPaced() -> Int32 {
        guard let ring else { return -1 }
        let now = DispatchTime.now().uptimeNanoseconds
        if let wait = Self.paceDelay(paced: lock.withLock { paced }, pending: ring.written > consumed,
                                     hostWaiting: ring.hostWaiting, lastFed: lastFed, now: now) {
            return wait
        }
        let before = consumed
        let behind = feedRing(limit: Self.feedPass)
        if consumed != before { lastFed = now }
        return behind ? 0 : -1
    }

    /// Parses what the host wrote to the ring since last time, up to `limit` bytes, telling the host when it waits
    /// for room. True when more is already there; false when caught up, with `windowWaiting` set so the host rings.
    private func feedRing(limit: Int) -> Bool {
        // The ring's output follows the redraw, which may still be coming in frames (`AttachedReply.redraw`). The
        // socket wakes this thread for each of them.
        guard let ring, let surface, redrawLeft == 0 else { return false }
        var fed = 0
        while true {
            let written = ring.written
            if written > consumed {
                guard fed < limit else { return true }
                // Lapped: the host stopped waiting for this window (`Session.stallTime`); start from what's left.
                if written - consumed > UInt64(ring.capacity) { consumed = written - UInt64(ring.capacity) }
                let end = min(written, consumed + UInt64(Self.feedChunk))
                for piece in ring.pieces(from: consumed, to: end) {
                    ghostty_surface_write_buffer(surface, piece.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                                 UInt(piece.count))
                }
                // The host writes over unread bytes only after it stopped waiting for this window: if it did while
                // they were parsed, the screen may show a mix until the next full redraw (T4.1 redraws from the
                // host's screen model). Nothing outside this window is affected.
                if ring.written > consumed + UInt64(ring.capacity), !lapLogged {
                    lapLogged = true
                    Self.log.notice("The session host overwrote output this window was still parsing")
                }
                fed += Int(end - consumed)
                consumed = end
                ring.setConsumed(consumed)
                outputBell.ring()
                commandBell.ring()
                if ring.takeHostWaiting() { ringDoorbell() }
                continue
            }
            ring.windowWaiting = true
            SharedRing.fence()
            // The host may have written before it saw the flag.
            guard ring.written == consumed else {
                ring.windowWaiting = false
                continue
            }
            return false
        }
    }

    private func ringDoorbell() {
        var byte: UInt8 = 1
        _ = write(doorbell, &byte, 1)
    }

    /// The `ring` frame: maps the ring that came with it and starts parsing at `start`.
    private func takeRing(start: UInt64) -> Bool {
        guard ring == nil, receivedFDs.count >= 2 else { return false }
        let ringFD = receivedFDs.removeFirst()
        let bell = receivedFDs.removeFirst()
        do {
            ring = try SharedRing.map(fd: ringFD, session: session)
        } catch {
            Self.log.error("Couldn't map the session's ring: \(String(describing: error), privacy: .public)")
            close(bell)
            return false
        }
        HostSocket.setNonBlocking(bell)
        doorbell = bell
        consumed = start
        return true
    }

    /// Connects to the socket host, starting one when none is listening (another window may start one at the same
    /// moment; the loser exits and both connect to the winner).
    private func connect() -> Int32? {
        // Right after an in-place update the new image may still be starting; launchd holds the stream for it, and the
        // socket's backlog holds the connection. Only a host that doesn't come back within this is lost.
        let upgradeDeadline = Date().addingTimeInterval(awaitingUpgrade ? Self.upgradeWait : 0)
        // Right after an update the old build's host fails the code signature check until it replaces itself.
        let updateDeadline = Date().addingTimeInterval(PTYHostClient.firstLaunchOfThisCopy ? PTYHostClient.updateWait : 0)
        defer { awaitingUpgrade = false }
        if route == .xpc {
            guard let xpc = PTYHostClient.xpc else { return nil }
            do {
                while true {
                    do {
                        return try xpc.openRawStream(timeout: 2)
                    } catch where !lock.withLock({ stopping }) && (Date() < upgradeDeadline
                                    || PTYHostClient.isOutdatedHost(error) && Date() < updateDeadline) {
                        usleep(100_000)
                    }
                }
            } catch {
                if command != nil, Self.commandsNeedXPC {
                    Self.log.error("A command tab couldn't open a stream through the agent: \(String(describing: error), privacy: .public); it opens nowhere else")
                    return nil
                }
                // The socket host can take this window's session, as when it was picked first.
                // A session already moved there (`resuming`) is opened there too.
                Self.log.error("Couldn't open a stream through the agent: \(String(describing: error), privacy: .public); this window uses the socket")
                moveToSocket()
            }
        }
        // The socket host of the build before an update fails the signature check until it replaces itself: only in
        // the first minute of this copy's first run, so a host lost later still fails in the usual 3 s.
        let justUpdated = PTYHostClient.firstLaunchOfThisCopy && PTYHostClient.launchedAt.timeIntervalSinceNow > -60
        let socketWait = max(3, justUpdated ? PTYHostClient.updateWait : 0, upgradeDeadline.timeIntervalSinceNow)
        return HostLauncher.connect(executable: hostExecutable, socket: socketPath, timeout: socketWait) {
            lock.withLock { stopping }
        }
    }

    /// Reads once and handles every whole frame. Nil to go on.
    private func readFrames() -> Outcome? {
        let lost = "Coral Terminal lost its session host."
        if readStart > 0 && readEnd == Self.readCapacity {
            memmove(readBuffer, readBuffer + readStart, readEnd - readStart)
            readEnd -= readStart
            readStart = 0
        }
        var got: [Int32] = [-1, -1, -1, -1]
        var count: Int32 = 0
        let n = tk_recv_with_fds(fd, readBuffer + readEnd, Self.readCapacity - readEnd, &got, 4, &count)
        receivedFDs += got.prefix(Int(count))
        if n == 0 { return .failed(lost) }
        if n < 0 { return errno == EAGAIN || errno == EINTR ? nil : .failed(lost) }
        readEnd += n
        while readEnd - readStart >= 4 {
            let base = readBuffer + readStart
            let length = (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(base.load(fromByteOffset: $1, as: UInt8.self)) }
            guard length > 0, length <= UInt32(Frame.maxLength) else { return .failed(lost) }
            guard readEnd - readStart >= 4 + Int(length) else { break }
            let typeByte = base.load(fromByteOffset: 4, as: UInt8.self)
            let payload = UnsafeBufferPointer(start: (base + 5).assumingMemoryBound(to: UInt8.self), count: Int(length) - 1)
            readStart += 4 + Int(length)
            // Before the host is checked only its hello or an error counts.
            if !hostChecked, typeByte != FrameType.hello.rawValue, typeByte != FrameType.error.rawValue { return .failed(lost) }
            if typeByte == FrameType.output.rawValue {
                // Asked for the ring and got frames: the reply's start decides the resume, before the replay draws.
                if ring == nil { resumedAt(attachedStart) }
                let redrawn = min(redrawLeft, UInt64(payload.count))
                redrawLeft -= redrawn
                outputOffset = outputOffset.map { $0 + UInt64(payload.count) - redrawn }
                if let surface, !payload.isEmpty {
                    ghostty_surface_write_buffer(surface, payload.baseAddress, UInt(payload.count))
                    outputBell.ring()
                    commandBell.ring()
                }
                continue
            }
            guard let type = FrameType(rawValue: typeByte), let message = try? Message(Frame(type, Array(payload)))
            else { return .failed(lost) }
            switch message {
            case .hello where !hostChecked:
                guard HostSocket.answeredAsListener(fd, expectedListener: hostExecutable) else {
                    Self.log.error("The session host's socket answered as another program than our host; this window closes")
                    return .failed(lost)
                }
                hostChecked = true
                upgradeRetryUntil = nil
            case .attached(let reply):
                // On frames the replay follows this; on the ring, the ring frame says where reading starts.
                if !useRing { resumedAt(reply.outputStart) }
                outputOffset = reply.outputStart
                attachedStart = reply.outputStart
                redrawLeft = reply.redraw ?? 0
                lock.withLock {
                    attached = true
                    // A reattached session may still have another window's size.
                    if let size { appendResize(size) }
                }
            case .ring(let start):
                resumedAt(start)
                guard takeRing(start: start) else { return .failed(lost) }
            case .exit(let code):
                // Every byte is in the ring before the host sends this.
                while feedRing(limit: Int.max) {}
                return .exited(code)
            case .error(HandOverNote.upgrading):
                return .upgrading(attached: lock.withLock { attached })
            case .error(HandOverNote.moved) where route == .xpc:
                return .moved
            case .error(HostXPC.updatingRefusal) where route == .xpc && !lock.withLock({ attached }):
                return .updating
            case .error(let text) where command != nil && !lock.withLock({ attached })
                && text.hasPrefix("Coral Terminal's session host is version"):
                // A host older than the command tab (an update not finished): never a login shell in its place.
                Self.log.notice("The session host is older than command tabs; this one waits for the update")
                return .failed(Self.commandUpdating)
            case .error(let text):
                // Refused before attaching while asking for the ring: an older host, which says which version it is.
                if useRing && !lock.withLock({ attached }) && text.hasPrefix("Coral Terminal's session host is version") {
                    return .olderHost
                }
                return .failed(text)
            default:
                break
            }
        }
        if readStart == readEnd {
            readStart = 0
            readEnd = 0
        }
        return nil
    }
}

/// One ask to be told of the next output: armed from the main thread, rung from the feed's. Each ask is answered
/// once, so a window that looks at the screen after output pays for one call however much arrives before it asks
/// again. With nobody asking, a ring is one uncontended lock.
final class OutputBell: Sendable {
    private let asked = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    /// `ring` runs at the next `ring()`, on the thread that rings. nil takes the ask back.
    func arm(_ ring: (@Sendable () -> Void)?) {
        asked.withLock { $0 = ring }
    }

    func ring() {
        let ring = asked.withLock { asked in
            defer { asked = nil }
            return asked
        }
        ring?()
    }
}
