import Darwin
import Dispatch
import Foundation
import TerminalKit
import TerminalKitRing

/// One client, on the socket or on a stream the XPC listener handed out: the app (a window's feed, or a short-lived
/// control client), the read-only agent face, or another host handing sessions over.
@MainActor
final class Connection {
    /// A client further behind than this is dropped; it can reattach and get the replay.
    static let maxPending = 8 << 20

    let id: Int
    let pid: pid_t
    /// This bundle's app. Only the app may watch, list or read a session's output.
    let isApp: Bool
    /// The read-only agent face (`coral-terminal`): it may only ask for the face (`Message.faceRequest`).
    let isFace: Bool
    /// This bundle's other coral-pty-host, handing sessions over (T0.13, `Message.adopt`), checked by path and code
    /// signature (`HostPeer`). It may only greet and send adopts; its fds arrive with them.
    let isHost: Bool
    /// Fds that came with the reads so far (SCM_RIGHTS), oldest first, until an adopt takes them (`takeFDs`). Only a
    /// host peer's reads take any.
    private var receivedFDs: [Int32] = []
    private let fd: Int32
    private let readSource: DispatchSourceRead
    private let outbox: Outbox
    private var reader = FrameReader()
    private let readBuffer = ReadBuffer()
    private(set) var greeted = false
    /// The version this client greeted with. Nothing newer than it is ever sent to it.
    private(set) var version = 0
    private(set) var isClosed = false
    /// The session this client is attached to, if any.
    weak var session: Session?
    /// The session whose password prompts this client watches (`Message.watch`), if any.
    var watching: UUID?
    /// Subscribed to asks and agent states (`Message.askSync`). Like a watch, that alone doesn't keep the host.
    var syncsAsks = false
    /// Gets the stop notice and its result (`Message.stopFollow`, T0.13). Like a watch, that alone doesn't keep the host.
    var followsStops = false
    /// Holds this client's socket unread while its session's shell is behind on input (`Session.maxPendingInput`).
    /// `paused` is exactly whether `readSource` is suspended: each pause suspends once, each resume undoes it.
    private var inputGate = Backpressure(limit: Session.maxPendingInput)
    private weak var host: Host?

    /// Handed out by the XPC listener (whose code requirement libxpc checks), not accepted on the Unix socket. Only
    /// such a stream may start a mod's command tab in Release (P2.4): a socket peer's audit token can be the app's
    /// after a same-user process forked with the connection and exec'd the app.
    let viaXPC: Bool
    /// The face's audit token as it connected (AS1): an act checks its process is still that one before it trusts
    /// the pid. Nil for every other client.
    let peerToken: audit_token_t?

    init(id: Int, fd: Int32, pid: pid_t, isApp: Bool, isFace: Bool = false, isHost: Bool = false, viaXPC: Bool = false,
         host: Host) {
        self.viaXPC = viaXPC
        peerToken = isFace ? PeerPolicy.peerToken(fd) : nil
        self.id = id
        self.fd = fd
        self.pid = pid
        self.isApp = isApp
        self.isFace = isFace
        self.isHost = isHost
        self.host = host
        let closer = FDCloser(fd: fd, sources: 2)
        outbox = Outbox(fd: fd, closer: closer)
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        readSource.setCancelHandler { closer.sourceCancelled() }
        readSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
        outbox.onError = { [weak self] _ in self?.close(reason: "write failed") }
        outbox.onFlush = { [weak self] pending in
            guard let self, let session = self.session else { return }
            session.outputDrained(pending: pending, from: self)
        }
        readSource.resume()
    }

    func send(_ message: Message) {
        guard !isClosed else { return }
        do {
            // An agent value newer than the client's greeting goes out as `.other` (`Message.forVersion`).
            let frame = try message.forVersion(version).frame
            // Before hello only version 1 frames go out (errors, the hello itself).
            guard frame.type.sinceVersion <= max(version, TerminalKit.minimumVersion) else {
                log.error("Didn't send a version \(frame.type.sinceVersion) frame to connection \(self.id), which greeted with \(self.version)")
                return
            }
            outbox.enqueue(try frame.encoded())
        } catch {
            log.error("Couldn't encode a frame for connection \(self.id): \(String(describing: error), privacy: .public)")
            return
        }
        dropIfTooSlow()
    }

    /// Shell output straight from the session's read buffer: header and bytes go to the socket (or the backlog)
    /// with no frame array in between.
    func sendOutput(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !isClosed, !awaitingRedraw else { return }
        do {
            try outbox.enqueueFrame(.output, payload: bytes)
        } catch {
            log.error("Couldn't encode a frame for connection \(self.id): \(String(describing: error), privacy: .public)")
            return
        }
        dropIfTooSlow()
    }

    /// Set while this client's redraw is being made (`Session.redraw`): the output delivered meanwhile is in the
    /// redraw, so it isn't sent again.
    var awaitingRedraw = false

    /// A redraw (`Session.redraw`), as output frames of at most `redrawChunk` bytes.
    func sendRedraw(_ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count, !isClosed {
            let end = min(bytes.count, offset + Self.redrawChunk)
            bytes[offset..<end].withUnsafeBufferPointer { sendOutput($0) }
            offset = end
        }
    }

    static let redrawChunk = 64 * 1024

    /// The `ring` frame with the session's ring and doorbell fds (`Session.attachRing`). False when it couldn't go
    /// now; the client then stays on output frames.
    func sendRing(start: UInt64, fds: [Int32]) -> Bool {
        guard !isClosed, version >= FrameType.ring.sinceVersion, let bytes = try? Message.ring(start: start).encoded()
        else { return false }
        return outbox.sendWithFDs(bytes, fds: fds)
    }

    /// True once a write to this client failed (it is closing).
    var outputFailed: Bool { outbox.isFailed }

    /// Bytes queued for this client that its socket hasn't taken yet.
    var outputPending: Int { outbox.pending }

    private func dropIfTooSlow() {
        if outbox.pending > Self.maxPending {
            log.notice("Connection \(self.id) is more than 8 MiB behind; dropping it")
            close(reason: "too slow")
        }
    }

    /// Called after this client's input was queued for its shell, with how much is still queued. Past the limit the
    /// socket stays unread, so the client's own writes block (a paste waits) instead of the host dropping bytes.
    func inputQueued(pending: Int) {
        guard !isClosed, inputGate.shouldPause(pending: pending) else { return }
        log.info("Connection \(self.id) paused: its shell is \(pending) bytes behind")
        readSource.suspend()
    }

    /// Called as the shell catches up (and with 0 when this client no longer feeds it): reading goes on at half.
    func inputDrained(pending: Int) {
        guard inputGate.shouldResume(pending: pending) else { return }
        if !isClosed { log.info("Connection \(self.id) resumed") }
        readSource.resume()
    }

    /// Sends `message`, waits until `deadline` for everything queued to go out, then closes.
    func closeAfter(_ message: Message, until deadline: ContinuousClock.Instant, reason: String) {
        guard !isClosed else { return }
        send(message)
        if !outbox.drain(until: deadline) { log.notice("Connection \(self.id) didn't take everything before closing") }
        close(reason: reason)
    }

    func close(reason: String) {
        guard !isClosed else { return }
        isClosed = true
        log.info("Connection \(self.id) closed: \(reason, privacy: .public)")
        if let session, session.client === self { session.client = nil }
        session = nil
        // A suspended source never runs its cancel handler, which closes the fd.
        inputDrained(pending: 0)
        readSource.cancel()
        outbox.cancel()
        receivedFDs.forEach { Darwin.close($0) }
        receivedFDs = []
        host?.connectionClosed(self)
    }

    /// The oldest `count` fds that came with this host peer's reads, or nil (and none taken) when fewer came.
    func takeFDs(_ count: Int) -> [Int32]? {
        guard receivedFDs.count >= count else { return nil }
        defer { receivedFDs.removeFirst(count) }
        return Array(receivedFDs.prefix(count))
    }

    /// read(2), or for a host peer recvmsg, keeping the fds that come along (at most 2 per read: one adopt's).
    private func read() -> Int {
        guard isHost else { return readBuffer.read(fd) }
        var fds: [Int32] = [-1, -1]
        var count: Int32 = 0
        let n = tk_recv_with_fds(fd, readBuffer.bytes.baseAddress, readBuffer.bytes.count, &fds, 2, &count)
        if count > 0 { receivedFDs += fds.prefix(Int(count)) }
        // One adopt's fds at a time: a peer that sends more without the frame they belong to is dropped.
        if receivedFDs.count > 2 {
            close(reason: "sent fds without an adopt")
            return -1
        }
        return n
    }

    private func readAvailable() {
        let n = read()
        if n == 0 { return close(reason: "client hung up") }
        if n < 0 {
            if errno == EAGAIN || errno == EINTR { return }
            return close(reason: "read failed (\(errno))")
        }
        let frames: [Frame]
        do {
            frames = try reader.feed(readBuffer.prefix(n))
        } catch {
            return close(reason: "protocol error: \(error)")
        }
        for frame in frames {
            guard !isClosed else { return }
            let message: Message
            do { message = try Message(frame) } catch { return close(reason: "protocol error: \(error)") }
            if greeted {
                host?.handle(message, from: self)
            } else {
                greet(message)
            }
        }
    }

    private func greet(_ message: Message) {
        guard case .hello(let version) = message else {
            send(.error("Expected hello"))
            return close(reason: "no hello")
        }
        // Any version this host still serves; replies are held to it (`version`).
        guard (TerminalKit.minimumVersion...TerminalKit.protocolVersion).contains(Int(version)) else {
            send(.error(TerminalKit.versionMismatchMessage(host: TerminalKit.protocolVersion, client: Int(version))))
            return close(reason: "version \(version)")
        }
        greeted = true
        self.version = Int(version)
        send(.hello(version: UInt16(TerminalKit.protocolVersion)))
    }
}
