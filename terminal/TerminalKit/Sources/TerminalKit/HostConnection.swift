import Darwin
import Foundation
import TerminalKitRing

/// A blocking client connection to coral-pty-host, for short exchanges (closing sessions, listing, the app's links,
/// tests). Not thread-safe: one owner at a time.
public final class HostConnection {
    public let fd: Int32
    private var reader = FrameReader()
    private let buffer = ReadBuffer()
    private var queued: [Message] = []
    private var closed = false

    public init(fd: Int32) { self.fd = fd }

    /// Connects to the host whose executable is `expectedListener` and swaps hellos, greeting with `version`: the
    /// lowest this client needs. Throws `HostConnectionError.host` with the versions when the host doesn't serve it
    /// or answers with an older one. With `waitingForHost`, a host that isn't listening yet (it may still be
    /// starting) is tried again for that many seconds.
    public static func open(path: String, expectedListener: String, timeout: TimeInterval = 2,
                            waitingForHost: TimeInterval = 0,
                            version: Int = TerminalKit.minimumVersion) throws -> HostConnection {
        let deadline = Date().addingTimeInterval(waitingForHost)
        var fd: Int32 = -1
        while true {
            do {
                fd = try HostSocket.connect(to: path, expectedListener: expectedListener)
                break
            } catch where HostSocket.isNoHost(error) && Date() < deadline {
                usleep(100_000)
            }
        }
        return try greet(fd: fd, version: version, timeout: timeout, listener: expectedListener)
    }

    /// Swaps hellos on `fd`, already connected to a host (a socket, or the stream the XPC host handed over), as
    /// `open` does. Takes `fd` either way: it is closed when the greeting fails.
    /// `listener`: on a socket, the host's executable, checked again once the host has answered
    /// (`HostSocket.answeredAsListener`); nil on a stream the XPC host handed over, whose peer libxpc checked.
    public static func greet(fd: Int32, version: Int = TerminalKit.minimumVersion,
                             timeout: TimeInterval = 2, listener: String? = nil) throws -> HostConnection {
        let connection = HostConnection(fd: fd)
        do {
            try connection.send(.hello(version: UInt16(version)))
            switch try connection.receive(timeout: timeout) {
            case .hello(let hostVersion):
                if let listener, !HostSocket.answeredAsListener(fd, expectedListener: listener) {
                    throw SocketError.unverifiedListener(path: listener)
                }
                guard Int(hostVersion) >= version else {
                    throw HostConnectionError.host(
                        TerminalKit.versionMismatchMessage(host: Int(hostVersion), client: version))
                }
                return connection
            case .error(let text): throw HostConnectionError.host(text)
            case nil: throw HostConnectionError.closed
            default: throw HostConnectionError.unexpected
            }
        } catch {
            connection.close()
            throw error
        }
    }

    deinit { close() }

    public func close() {
        guard !closed else { return }
        closed = true
        Darwin.close(fd)
    }

    public func send(_ message: Message) throws {
        try writeAll(fd, try message.encoded())
    }

    /// Sends `message` with `fds` attached (SCM_RIGHTS) to its first byte, then the rest as `send` does. The fds stay
    /// open here: the receiver gets its own copies.
    public func send(_ message: Message, fds: [Int32]) throws {
        let bytes = try message.encoded()
        var sent = -1
        repeat {
            sent = bytes.withUnsafeBytes { tk_send_with_fds(fd, $0.baseAddress, $0.count, fds, Int32(fds.count)) }
        } while sent < 0 && errno == EINTR
        guard sent > 0 else { throw SocketError.system(call: "sendmsg", errno: sent < 0 ? errno : EPIPE) }
        if sent < bytes.count { try writeAll(fd, Array(bytes[sent...])) }
    }

    /// Reads once and returns the messages that read completed; nil when the host hung up. On a nonblocking fd with
    /// nothing to read it returns no messages.
    public func readMessages() throws -> [Message]? {
        while true {
            let n = buffer.read(fd)
            if n > 0 { return try reader.feed(buffer.prefix(n)).map(Message.init) }
            if n == 0 { return nil }
            if errno == EINTR { continue }
            if errno == EAGAIN { return [] }
            if errno == ECONNRESET { return nil }
            throw SocketError.system(call: "read", errno: errno)
        }
    }

    /// The next message, nil when the host hung up. Throws `HostConnectionError.timedOut` after `timeout`.
    public func receive(timeout: TimeInterval?) throws -> Message? {
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while queued.isEmpty {
            // Poll even without a deadline: on a nonblocking fd a bare read would spin.
            do {
                let ms = deadline.map { Int32(max(0, $0.timeIntervalSinceNow * 1000).rounded(.up)) } ?? -1
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let r = poll(&p, 1, ms)
                if r == 0 { throw HostConnectionError.timedOut }
                if r < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.system(call: "poll", errno: errno)
                }
            }
            guard let messages = try readMessages() else { return nil }
            queued.append(contentsOf: messages)
        }
        return queued.removeFirst()
    }

    // MARK: Requests (version 3)

    /// Describes `session`, or every session when nil (`Message.list`). Only the app may ask, on a connection opened
    /// with `version: FrameType.list.sinceVersion` or newer: a host older than that refuses it at hello with both
    /// versions named, and this host refuses anything else with an error. For a connection that is neither attached
    /// nor watching: any other message in the way is `unexpected`.
    public func list(_ session: UUID? = nil, timeout: TimeInterval = 2) throws -> [SessionInfo] {
        try send(.list(ListRequest(session: session)))
        return try reply(timeout: timeout) {
            guard case .sessions(let infos) = $0 else { return nil }
            return infos
        }
    }

    /// Up to `limit` bytes of `session`'s output from offset `from` (`Message.scrollback`), as far back as the host
    /// still holds. Throws `HostConnectionError.host` when the session doesn't exist. Same rules as `list`.
    public func scrollback(_ session: UUID, from: UInt64, limit: Int = ScrollbackRequest.maxLimit,
                           timeout: TimeInterval = 2) throws -> ScrollbackChunk {
        try send(.scrollback(ScrollbackRequest(session: session, from: from, limit: limit)))
        return try reply(timeout: timeout) {
            guard case .scrollbackChunk(let chunk) = $0, chunk.session == session else { return nil }
            return chunk
        }
    }

    /// The next message as `match` reads it. A host error, a hang-up or any other message ends the wait.
    private func reply<T>(timeout: TimeInterval, _ match: (Message) -> T?) throws -> T {
        switch try receive(timeout: timeout) {
        case .error(let text): throw HostConnectionError.host(text)
        case nil: throw HostConnectionError.closed
        case let message?:
            guard let value = match(message) else { throw HostConnectionError.unexpected }
            return value
        }
    }
}

/// Remembers that a client found no host after waiting the full time for one, so the clients queued behind it in
/// the same burst try once instead of each waiting again. The note lasts `life` seconds; any reply clears it.
public struct HostWaitNote: Sendable {
    public static let life: TimeInterval = 5

    public private(set) var noHostSince: Date?

    public init() {}

    /// How long the next client should wait for a host: `full`, or nothing while the note is fresh.
    public func wait(full: TimeInterval, now: Date = Date()) -> TimeInterval {
        guard let noHostSince, now.timeIntervalSince(noHostSince) < Self.life, now >= noHostSince else { return full }
        return 0
    }

    /// Records how a client that waited `waited` seconds fared.
    public mutating func record(foundHost: Bool, waited: TimeInterval, now: Date = Date()) {
        if foundHost {
            noHostSince = nil
        } else if waited > 0 {
            noHostSince = now
        }
    }
}

public enum HostConnectionError: Error, Equatable, CustomStringConvertible {
    case host(String)
    case closed
    case unexpected
    case timedOut

    public var description: String {
        switch self {
        case .host(let text): text
        case .closed: "The session host closed the connection"
        case .unexpected: "The session host sent an unexpected message"
        case .timedOut: "The session host didn't answer in time"
        }
    }
}

/// Writes every byte to a blocking fd, retrying partial writes and EINTR.
public func writeAll(_ fd: Int32, _ bytes: [UInt8]) throws {
    try bytes.withUnsafeBytes { buf in
        var offset = 0
        while offset < buf.count {
            let n = Darwin.write(fd, buf.baseAddress!.advanced(by: offset), buf.count - offset)
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                // A nonblocking fd that's full: wait until it drains.
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                _ = poll(&p, 1, -1)
            } else {
                throw SocketError.system(call: "write", errno: n < 0 ? errno : EIO)
            }
        }
    }
}
