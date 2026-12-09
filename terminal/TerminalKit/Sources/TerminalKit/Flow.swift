import Darwin

/// Backpressure for one stream: the reader feeding it pauses while the bytes it queued but couldn't deliver are over
/// `limit`, and resumes once they drain to half of that, so a busy moment doesn't flap it on and off.
public struct Backpressure: Sendable {
    public let limit: Int
    public private(set) var paused = false

    public init(limit: Int) { self.limit = limit }

    /// Where a paused reader may go on.
    public var resumeAt: Int { limit / 2 }

    /// After queueing: true exactly when the reader should pause now.
    public mutating func shouldPause(pending: Int) -> Bool {
        guard !paused, pending > limit else { return false }
        paused = true
        return true
    }

    /// After draining: true exactly when a paused reader should go on now.
    public mutating func shouldResume(pending: Int) -> Bool {
        guard paused, pending <= resumeAt else { return false }
        paused = false
        return true
    }
}

/// Bytes waiting for a nonblocking fd: the app's `HostFeed` keeps reading the host while this drains, and the host's
/// `Outbox` wraps it in a write source.
public struct WriteQueue: Sendable {
    private var buffer: [UInt8] = []
    private var offset = 0

    public init() {}

    public var pending: Int { buffer.count - offset }

    /// Removes and returns everything still queued.
    public mutating func takeAll() -> [UInt8] {
        let bytes = Array(buffer[offset...])
        removeAll()
        return bytes
    }

    public mutating func append(_ bytes: [UInt8]) {
        buffer.append(contentsOf: bytes)
    }

    /// Copies straight from borrowed memory (the host's frame header and the shell's read buffer).
    public mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) {
        buffer.append(contentsOf: bytes)
    }

    /// Drops everything waiting (the fd failed).
    public mutating func removeAll() {
        buffer = []
        offset = 0
    }

    /// Writes as much as `fd` takes now, keeping the rest. Throws on any failure other than a full fd.
    public mutating func flush(_ fd: Int32) throws {
        while pending > 0 {
            let n = buffer.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!.advanced(by: offset), pending) }
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                break
            } else {
                throw SocketError.system(call: "write", errno: n < 0 ? errno : EIO)
            }
        }
        if pending == 0 {
            buffer.removeAll(keepingCapacity: buffer.capacity <= 1 << 20)
            offset = 0
        } else if offset > 1 << 20 {
            buffer.removeFirst(offset)
            offset = 0
        }
    }
}

public enum PasswordPrompt {
    /// A terminal waits for a password when it reads whole lines with echo off: what `sudo`, `ssh` and `read -s` set.
    /// Raw-mode programs (zsh's line editor, agents' TUIs) turn echo off too but aren't canonical, so they don't count.
    public static func isPasswordPrompt(localFlags: tcflag_t) -> Bool {
        localFlags & tcflag_t(ICANON) != 0 && localFlags & tcflag_t(ECHO) == 0
    }

    /// Reads the mode of the terminal behind `fd` (either side of a PTY); false when it can't be read.
    public static func isPasswordPrompt(fd: Int32) -> Bool {
        var t = termios()
        guard tcgetattr(fd, &t) == 0 else { return false }
        return isPasswordPrompt(localFlags: t.c_lflag)
    }
}
