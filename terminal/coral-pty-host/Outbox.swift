import Darwin
import Dispatch
import TerminalKit
import TerminalKitRing

/// Closes an fd once every dispatch source on it has been cancelled, as libdispatch requires.
final class FDCloser: @unchecked Sendable {
    // Only touched from cancel handlers on the main queue.
    private let fd: Int32
    private var remaining: Int

    init(fd: Int32, sources: Int) {
        self.fd = fd
        remaining = sources
    }

    func sourceCancelled() {
        remaining -= 1
        if remaining == 0 { close(fd) }
    }
}

/// Bytes waiting for a nonblocking fd. Writes straight through when it can and arms its write source only
/// while something is left over, so the host never blocks on a slow reader. The bytes themselves live in a
/// `WriteQueue`, the same one the app's `HostFeed` uses.
@MainActor
final class Outbox {
    private let fd: Int32
    private var queue = WriteQueue()
    private let source: DispatchSourceWrite
    private var armed = false
    private var cancelled = false
    private var failed = false
    /// Called once, later on the main queue, when a write fails (peer gone, PTY hung up).
    var onError: (@MainActor (Int32) -> Void)?
    /// Called with what's left after every flush, so a writer held back by backpressure can go on once it drains.
    var onFlush: (@MainActor (Int) -> Void)?

    var pending: Int { queue.pending }
    var isFailed: Bool { failed }

    /// Removes and returns what the fd hasn't taken yet (a session handed over takes it along).
    func takePending() -> [UInt8] {
        let bytes = queue.takeAll()
        if armed { source.suspend(); armed = false }
        onFlush?(0)
        return bytes
    }

    init(fd: Int32, closer: FDCloser) {
        self.fd = fd
        source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
        source.setCancelHandler { closer.sourceCancelled() }
        // Created suspended; resumed only while there's a backlog.
    }

    func enqueue(_ bytes: [UInt8]) {
        guard !cancelled, !failed, !bytes.isEmpty else { return }
        queue.append(bytes)
        flush()
    }

    /// Queues one frame without building it in an array: when nothing is waiting, header and payload go to the fd
    /// in one writev, and only what it didn't take is copied into the backlog.
    func enqueueFrame(_ type: FrameType, payload: UnsafeBufferPointer<UInt8>) throws {
        guard !cancelled, !failed else { return }
        try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Frame.headerSize) { scratch in
            try Frame.writeHeader(type, payloadCount: payload.count, to: UnsafeMutableRawPointer(scratch.baseAddress!))
            let header = UnsafeBufferPointer(scratch)
            var written = 0
            if pending == 0 {
                written = writeThrough(header, payload)
                guard written >= 0 else { return }
            }
            if written < header.count {
                queue.append(UnsafeBufferPointer(rebasing: header[written...]))
                queue.append(payload)
            } else if written - header.count < payload.count {
                queue.append(UnsafeBufferPointer(rebasing: payload[(written - header.count)...]))
            } else {
                return
            }
            flush()
        }
    }

    /// Sends `bytes` with `fds` attached (SCM_RIGHTS), which ride on the first byte the socket takes. Only with
    /// nothing else waiting, so the fds come right after what was queued before; false when the backlog doesn't flush
    /// now or the socket takes nothing, and then nothing was sent. What the socket doesn't take of `bytes` is queued.
    func sendWithFDs(_ bytes: [UInt8], fds: [Int32]) -> Bool {
        guard !cancelled, !failed, !bytes.isEmpty else { return false }
        if pending > 0 { flush() }
        guard pending == 0, !failed else { return false }
        let n = bytes.withUnsafeBytes { buf in
            fds.withUnsafeBufferPointer { tk_send_with_fds(fd, buf.baseAddress, buf.count, $0.baseAddress, Int32($0.count)) }
        }
        if n < 0 {
            if errno != EAGAIN { fail(errno) }
            return false
        }
        if n < bytes.count {
            queue.append(Array(bytes[n...]))
            flush()
        }
        return true
    }

    /// Bytes written (0 when the fd is full), or -1 after a failure, which `fail` has reported.
    private func writeThrough(_ header: UnsafeBufferPointer<UInt8>, _ payload: UnsafeBufferPointer<UInt8>) -> Int {
        withUnsafeTemporaryAllocation(of: iovec.self, capacity: 2) { iov in
            iov[0] = iovec(iov_base: UnsafeMutableRawPointer(mutating: header.baseAddress), iov_len: header.count)
            iov[1] = iovec(iov_base: UnsafeMutableRawPointer(mutating: payload.baseAddress), iov_len: payload.count)
            while true {
                let n = writev(fd, iov.baseAddress, 2)
                if n >= 0 { return n }
                if errno == EINTR { continue }
                if errno == EAGAIN { return 0 }
                fail(errno)
                return -1
            }
        }
    }

    private func flush() {
        do {
            try queue.flush(fd)
        } catch SocketError.system(_, let code) {
            return fail(code)
        } catch {
            return fail(EIO)
        }
        if pending == 0 {
            if armed { source.suspend(); armed = false }
        } else if !armed && !cancelled {
            source.resume()
            armed = true
        }
        onFlush?(pending)
    }

    private func fail(_ code: Int32) {
        failed = true
        queue.removeAll()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onError?(code) } }
    }

    /// Writes what is queued, waiting for room until `deadline`: what a connection says right before this process
    /// replaces itself (L6) must reach the peer even when it is behind. True when nothing is left.
    func drain(until deadline: ContinuousClock.Instant) -> Bool {
        while !cancelled, !failed {
            flush()
            if pending == 0 { return true }
            let left = deadline - ContinuousClock.now
            guard left > .zero else { return false }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ms = Int32(min(left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000, 1000))
            _ = poll(&p, 1, max(ms, 1))
        }
        return pending == 0
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        source.cancel()
        // A suspended source must be resumed before it's released; once cancelled it fires no more events.
        if !armed { source.resume() }
    }
}
