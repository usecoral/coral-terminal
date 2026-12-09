import Darwin
import Dispatch
import Foundation

/// Drains a PTY master on its own thread and hands its output to the main queue in batches: one main-queue hop and
/// one output frame per batch instead of per read.
///
/// Adapted from Ghostty (MIT), src/termio/Exec.zig ReadThread and gatherMainPosix. macOS hands a PTY master at most
/// about 1 KiB per read, so a reader that wakes once per read runs in lockstep with the writer. A batch goes out at
/// the first EAGAIN unless the stream is saturated (a full 1 KiB gathered); then the writer's refill gaps are bridged
/// with up to 16 immediate retries and 1 ms polls, for at most 3 ms per batch, and only while the main queue still has
/// a batch to work through (once it is idle, waiting only adds latency). A few rotating buffers bound how far the
/// thread runs ahead: with every one out, it stops reading and the kernel's queue holds the shell back.
///
/// With a `model` (T4.1), each batch is parsed into it on this thread before it is posted, so the host's copy of the
/// screen never costs the main queue anything. `pauseModel` and `resumeModel` line it up with the batches the main
/// queue has had (`Session.redraw`).
final class Gather: @unchecked Sendable {
    static let bufferCount = 4
    static let bufferCapacity = 64 * 1024
    /// Gathered bytes that mark a stream as saturated: the writer filled the kernel's queue.
    static let bridgeThreshold = 1024
    static let bridgeSpins = 16
    static let bridgePollMs: Int32 = 1
    static let budgetNanoseconds: UInt64 = 3_000_000

    private let fd: Int32
    private let model: ScreenModel?
    private let buffers: UnsafeMutableRawPointer
    private let pipes: Pipes
    private var quitPipe: (read: Int32, write: Int32) { pipes.quit }
    private var idlePipe: (read: Int32, write: Int32) { pipes.idle }
    /// Only the thread touches `head`.
    private var head = 0

    // Guarded by `condition`.
    private let condition = NSCondition()
    /// Buffers handed out and not given back (`release`).
    private var inFlight = 0
    /// Batches posted to the main queue and not yet delivered.
    private var queued = 0
    private var bridging = false
    private var stopping = false
    /// Set by `pauseModel`: no batch is parsed or posted until `resumeModel`.
    private var paused = false
    /// True from a batch's parse until it is posted.
    private var feeding = false

    // Main queue only.
    private var deliver: (@MainActor (UnsafeBufferPointer<UInt8>) -> Void)?
    private var finished: (@MainActor (_ eof: Bool) -> Void)?

    /// `deliver` gets every batch, in order, on the main queue; the bytes stay valid until that batch's `release`
    /// (one per call, given back in delivery order). `finished` comes once, after the last batch, when the thread has stopped using `fd`:
    /// with `eof` true when the PTY hung up, false after `stop`.
    init(fd: Int32, pipes: Pipes, model: ScreenModel? = nil, deliver: @escaping @MainActor (UnsafeBufferPointer<UInt8>) -> Void,
         finished: @escaping @MainActor (_ eof: Bool) -> Void) {
        self.fd = fd
        self.pipes = pipes
        self.model = model
        self.deliver = deliver
        self.finished = finished
        buffers = .allocate(byteCount: Self.bufferCount * Self.bufferCapacity, alignment: 16)
    }

    deinit { buffers.deallocate() }

    /// The thread's two wake pipes, made before the shell is spawned so nothing can fail once it runs: `quit` ends
    /// the thread; `idle` is rung by the main queue when it runs out of batches while the thread bridges a gap, so
    /// the batch goes out now.
    final class Pipes: Sendable {
        let quit: (read: Int32, write: Int32)
        let idle: (read: Int32, write: Int32)

        init() throws {
            quit = try Self.make()
            do {
                idle = try Self.make()
            } catch {
                close(quit.read)
                close(quit.write)
                throw error
            }
        }

        deinit {
            for fd in [quit.read, quit.write, idle.read, idle.write] { close(fd) }
        }

        private static func make() throws -> (read: Int32, write: Int32) {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { throw Session.SpawnError(code: errno) }
            for fd in fds {
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            }
            return (fds[0], fds[1])
        }
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "pty-gather"
        // At default QoS the scheduler may put it on efficiency cores, whose wakeup latency is large next to the
        // writer's refill cadence (Ghostty measured 15% throughput).
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Gives back the buffer of one delivered batch. A session holds them while its client is behind
    /// (`Session.deliver`), which is how the shell ends up waiting for a slow window.
    @MainActor
    func release(_ count: Int = 1) {
        guard count > 0 else { return }
        condition.lock()
        inFlight -= count
        condition.broadcast()
        condition.unlock()
    }

    /// Ends the thread; `finished(false)` follows unless the PTY already hung up. Safe to call any number of times.
    @MainActor
    func stop() {
        condition.lock()
        let first = !stopping
        stopping = true
        condition.broadcast()
        condition.unlock()
        if first { ring(quitPipe.write) }
    }

    /// Holds the thread before its next batch and waits out one being parsed (at most one batch's parse, about a
    /// millisecond). From here every batch the model has parsed is posted, so once the main queue has run what is
    /// queued now, the model has parsed exactly the bytes delivered.
    @MainActor
    func pauseModel() {
        condition.lock()
        paused = true
        while feeding { condition.wait() }
        condition.unlock()
    }

    @MainActor
    func resumeModel() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    private func ring(_ fd: Int32) {
        var byte: UInt8 = 1
        _ = write(fd, &byte, 1)
    }

    // MARK: The thread

    private func run() {
        var fds = [
            pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: quitPipe.read, events: Int16(POLLIN), revents: 0),
            pollfd(fd: idlePipe.read, events: Int16(POLLIN), revents: 0),
        ]
        var eof = false
        // Set when the last poll saw a hangup, so a read that still says EAGAIN can't spin the loop.
        var hungUp = false
        loop: while true {
            // Claim the next buffer. This waits only when the main queue (or a slow client) is every buffer behind,
            // which is exactly when the shell should wait too.
            condition.lock()
            while inFlight == Self.bufferCount && !stopping { condition.wait() }
            let stop = stopping
            condition.unlock()
            if stop { break }

            let buffer = buffers + head * Self.bufferCapacity
            let (total, end) = fill(buffer, fds: &fds, hungUp: hungUp)
            if total > 0 {
                condition.lock()
                while paused && !stopping { condition.wait() }
                feeding = true
                condition.unlock()
                model?.feed(UnsafeRawBufferPointer(start: buffer, count: total))
                publish(count: total)
                condition.lock()
                feeding = false
                condition.broadcast()
                condition.unlock()
            }
            switch end {
            case .eof: eof = true; break loop
            case .quit: break loop
            case .more: break
            }
            // A full buffer means the stream is still hot: claim the next one without a poll.
            if total == Self.bufferCapacity { continue }

            // Wait for data. The idle pipe is left out: the main queue only rings it while the thread bridges.
            while poll(&fds, 2, -1) < 0 {
                guard errno == EINTR else { eof = true; break loop }
            }
            if fds[1].revents != 0 { break }
            hungUp = fds[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
        }
        // Every batch is posted before this, so the main queue sees it last.
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                let finished = finished
                deliver = nil
                self.finished = nil
                finished?(eof)
            }
        }
    }

    private enum End { case more, eof, quit }

    /// Reads into `buffer` until the stream pauses, the buffer is full, or the PTY ends.
    private func fill(_ buffer: UnsafeMutableRawPointer, fds: inout [pollfd], hungUp: Bool) -> (Int, End) {
        var total = 0
        var spins = 0
        var bridgeStart: UInt64 = 0
        while total < Self.bufferCapacity {
            let n = read(fd, buffer + total, Self.bufferCapacity - total)
            if n > 0 {
                total += n
                // Each refill gap gets a fresh spin budget.
                spins = 0
                continue
            }
            // EOF or EIO: every slave fd is closed.
            if n == 0 { return (total, .eof) }
            if errno == EINTR { continue }
            guard errno == EAGAIN else { return (total, .eof) }
            if total == 0 && hungUp { return (total, .eof) }
            // Anything below the threshold is interactive: deliver it now.
            if total < Self.bridgeThreshold { break }
            // The refill usually lands within microseconds.
            if spins < Self.bridgeSpins {
                spins += 1
                continue
            }
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            if bridgeStart == 0 {
                bridgeStart = now
            } else if now - bridgeStart >= Self.budgetNanoseconds {
                break
            }
            // Bridging is free only while the main queue is busy with an earlier batch; once it's idle, a wait here
            // is pure latency (and a program waiting on a reply to these bytes would make it a full timeout).
            condition.lock()
            let idle = queued == 0
            if !idle { bridging = true }
            condition.unlock()
            if idle { break }
            let r = poll(&fds, 3, Self.bridgePollMs)
            condition.lock()
            bridging = false
            condition.unlock()
            // Quiet for a whole timeout: the burst is over.
            if r <= 0 { break }
            if fds[1].revents != 0 { return (total, .quit) }
            if fds[2].revents & Int16(POLLIN) != 0 {
                var trash = [UInt8](repeating: 0, count: 16)
                while read(idlePipe.read, &trash, trash.count) == trash.count {}
                break
            }
            // A hangup without data: deliver, and let the next read find the end.
            if fds[0].revents & Int16(POLLIN) == 0 { break }
        }
        return (total, .more)
    }

    /// Hands the buffer at `head` to the main queue, which owns it until `release`.
    private func publish(count: Int) {
        condition.lock()
        inFlight += 1
        queued += 1
        condition.unlock()
        let slot = head
        head = (head + 1) % Self.bufferCount
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                let start = (buffers + slot * Self.bufferCapacity).assumingMemoryBound(to: UInt8.self)
                if let deliver { deliver(UnsafeBufferPointer(start: start, count: count)) } else { release() }
                condition.lock()
                queued -= 1
                let wake = queued == 0 && bridging
                condition.unlock()
                // Out of batches while the thread bridges a gap: the batch it holds should go out now.
                if wake { ring(idlePipe.write) }
            }
        }
    }
}
