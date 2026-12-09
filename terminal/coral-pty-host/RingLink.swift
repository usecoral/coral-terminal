import Darwin
import Dispatch

/// The host's end of a ring window's doorbell: a socketpair whose other end the window polls. Either side writes one
/// byte only when the other said it waits (`SharedRing.hostWaiting`, `windowWaiting`), so a busy stream rings almost
/// never and a trickle once per batch.
@MainActor
final class RingLink {
    private let fd: Int32
    private let source: DispatchSourceRead
    private var cancelled = false

    /// `onRing` runs on the main queue when the window rings (it freed room in the ring).
    init(fd: Int32, onRing: @escaping @MainActor () -> Void) {
        self.fd = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self, fd] in
            var trash = [UInt8](repeating: 0, count: 64)
            var n = 0
            repeat { n = read(fd, &trash, trash.count) } while n > 0
            MainActor.assumeIsolated {
                // The window's end is gone (EOF or an error): stop watching it, or the source fires forever. The
                // session sees the window leave through its connection.
                if n == 0 || (errno != EAGAIN && errno != EINTR) { self?.cancel() }
                onRing()
            }
        }
        source.setCancelHandler { [fd] in close(fd) }
        source.resume()
    }

    func ring() {
        guard !cancelled else { return }
        var byte: UInt8 = 1
        // Full means a ring is already waiting to be read: enough.
        _ = write(fd, &byte, 1)
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        source.cancel()
    }
}
