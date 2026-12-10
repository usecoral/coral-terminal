import Darwin

/// Every frame on the wire: `u32` big-endian length of (type + payload), then the `u8` type, then the payload.
public enum FrameType: UInt8, Sendable, CaseIterable {
    case hello = 1, open, attached, input, output, resize, exit, close, error
    /// Version 2: the app watches a session's password prompts (`Message.watch`, `Message.inputMode`).
    case watch, inputMode
    /// Version 3: the app lists sessions and reads their recent output (`Message.list`, `Message.scrollback`).
    case list, sessions, scrollback, scrollbackChunk
    /// Version 4: the app reads a session's output from shared memory (`Message.ring`).
    case ring
    /// Version 4: asks answered exactly once (`Asks.swift`).
    case askSync, askSynced, askRegister, askOpen, askAnswer, askResult, askResolved, askReply
    /// Version 4: the read-only agent face (`AgentFace.swift`, `coral-terminal`).
    case faceRequest, face
    /// Version 4: an agent's state in a session, from its hooks (T3.1, `AgentStateEvent`).
    case agentState
    /// Version 4: the app hands an ask back to the agent's own prompt (`Message.askRelease`).
    case askRelease
    /// Version 5: each tab's agent session id, and typing a message into the agent (`Message.agentSession`,
    /// `Message.agentType`, `Message.agentTyped`).
    case agentSession, agentType, agentTyped
    /// Version 6: Login Items off, warn then hand over (T0.13, `HandOver.swift`).
    case stopFollow, stopping, stopAnswer, stopResult, adopt, adopted
    /// Version 7: signal a session's foreground job, let go of a session without hanging up, and announce a window's
    /// session for its coral-attach to claim on the socket (T1.1). `announce` and `announced` are retired (T4.1, no
    /// coral-attach any more) but keep their numbers: a host answers an `announce` with an error.
    case signal, detach, announce, announced
    /// Version 8: which agent runs in each session's foreground, from the process itself (T0.15,
    /// `AgentForegroundEvent`).
    case agentForeground
    /// Version 9: when an agent's state began, so a tab's time is right after a relaunch (R.5, `AgentSinceEvent`).
    case agentSince
    /// Version 10: what the shell at a session's prompt is doing, for command suggestions (T1.9, `ShellEvent`).
    case shellEvent
    /// Version 10: the choice picked in a shell's Tab list (T1.9 AC3, `ShellPickRequest`).
    case shellPick
    /// Version 13: what an agent left running after its turn ended (`AgentBackgroundEvent`).
    case agentBackground
    /// Version 14: an agent outside Coral asks to share, and the person's answer (P8.2, `ShareAsks.swift`).
    case shareAsk, shareReply
    /// Version 16: an agent in a tab starts, messages, waits for, reads and stops other agent tabs (AS1,
    /// `FaceActs.swift`), and the app says whether the person turned that on (`faceConfig`).
    case faceAct, faceActReply, faceActRelay, faceActAnswer, faceConfig

    /// The protocol version that brought this type. A host sends a client nothing newer than the client's greeting.
    public var sinceVersion: Int {
        switch self {
        case .hello, .open, .attached, .input, .output, .resize, .exit, .close, .error: 1
        case .watch, .inputMode: 2
        case .list, .sessions, .scrollback, .scrollbackChunk: 3
        case .ring, .askSync, .askSynced, .askRegister, .askOpen, .askAnswer, .askResult, .askResolved, .askReply,
             .faceRequest, .face, .agentState, .askRelease: 4
        case .agentSession, .agentType, .agentTyped: 5
        case .stopFollow, .stopping, .stopAnswer, .stopResult, .adopt, .adopted: 6
        case .signal, .detach, .announce, .announced: 7
        case .agentForeground: 8
        case .agentSince: 9
        case .shellEvent, .shellPick: 10
        case .agentBackground: 13
        case .shareAsk, .shareReply: 14
        case .faceAct, .faceActReply, .faceActRelay, .faceActAnswer, .faceConfig: 16
        }
    }
}

public enum ProtocolError: Error, Equatable, CustomStringConvertible {
    /// Zero or over `Frame.maxLength`. The connection can't be resynchronized, so it must close.
    case badLength(UInt32)
    case unknownType(UInt8)
    case malformed(FrameType, String)
    case tooLarge(Int)

    public var description: String {
        switch self {
        case .badLength(let n): "Frame length \(n) is out of range"
        case .unknownType(let t): "Unknown frame type \(t)"
        case .malformed(let type, let why): "Malformed \(type) frame: \(why)"
        case .tooLarge(let n): "A \(n)-byte frame is over the 1 MiB limit"
        }
    }
}

public struct Frame: Equatable, Sendable {
    /// The limit on type + payload. Output is read in much smaller chunks, so only a broken or hostile peer hits it.
    public static let maxLength = 1 << 20

    public var type: FrameType
    public var payload: [UInt8]

    public init(_ type: FrameType, _ payload: [UInt8] = []) {
        self.type = type
        self.payload = payload
    }

    public func encoded() throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Self.headerSize)
        try out.withUnsafeMutableBytes { try Self.writeHeader(type, payloadCount: payload.count, to: $0.baseAddress!) }
        out.reserveCapacity(Self.headerSize + payload.count)
        out.append(contentsOf: payload)
        return out
    }

    /// The length and type bytes in front of every payload.
    public static let headerSize = 5

    /// Writes the `headerSize` bytes in front of a `payloadCount`-byte payload, for writers that send the payload
    /// straight from their own buffer instead of building a frame array.
    public static func writeHeader(_ type: FrameType, payloadCount: Int, to out: UnsafeMutableRawPointer) throws {
        let length = payloadCount + 1
        guard length <= maxLength else { throw ProtocolError.tooLarge(length) }
        let value = UInt32(length)
        for i in 0..<4 { out.storeBytes(of: UInt8(truncatingIfNeeded: value >> UInt32(24 - 8 * i)), toByteOffset: i, as: UInt8.self) }
        out.storeBytes(of: type.rawValue, toByteOffset: 4, as: UInt8.self)
    }
}

/// One read buffer reused for every read on an fd, so a busy stream doesn't allocate and zero 64 KiB per read.
public final class ReadBuffer: @unchecked Sendable {
    // Used by one owner at a time (the host's main queue, or a client's own loop).
    public let bytes: UnsafeMutableBufferPointer<UInt8>

    public init(capacity: Int = 64 * 1024) {
        bytes = .allocate(capacity: capacity)
    }

    deinit { bytes.deallocate() }

    /// read(2) into the buffer.
    public func read(_ fd: Int32) -> Int {
        Darwin.read(fd, bytes.baseAddress, bytes.count)
    }

    /// The first `count` bytes, valid until the next read.
    public func prefix(_ count: Int) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(rebasing: bytes[..<count])
    }
}

/// Reassembles frames from a byte stream that splits and joins them anywhere.
public struct FrameReader: Sendable {
    private var buffer: [UInt8] = []
    private var start = 0

    public init() {}

    /// Bytes received but not yet returned as a frame.
    public var pendingCount: Int { buffer.count - start }

    /// Appends `bytes` and returns every frame they complete. After a throw the stream is unusable.
    public mutating func feed(_ bytes: some Collection<UInt8>) throws -> [Frame] {
        buffer.append(contentsOf: bytes)
        var frames: [Frame] = []
        while buffer.count - start >= 4 {
            let length = buffer.bigEndianUInt32(at: start)
            guard length > 0, length <= UInt32(Frame.maxLength) else { throw ProtocolError.badLength(length) }
            guard buffer.count - start >= 4 + Int(length) else { break }
            let typeByte = buffer[start + 4]
            guard let type = FrameType(rawValue: typeByte) else { throw ProtocolError.unknownType(typeByte) }
            frames.append(Frame(type, Array(buffer[(start + 5)..<(start + 4 + Int(length))])))
            start += 4 + Int(length)
        }
        // Compact only once the consumed prefix is large, so a stream of small frames stays cheap.
        if start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        } else if start > 64 * 1024 {
            buffer.removeFirst(start)
            start = 0
        }
        return frames
    }
}

extension [UInt8] {
    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8(value >> 8))
        append(UInt8(value & 0xff))
    }

    mutating func appendBigEndian(_ value: UInt32) {
        for shift in stride(from: 24, through: 0, by: -8) { append(UInt8((value >> UInt32(shift)) & 0xff)) }
    }

    mutating func appendBigEndian(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) { append(UInt8((value >> UInt64(shift)) & 0xff)) }
    }

    func bigEndianUInt16(at i: Int) -> UInt16 {
        UInt16(self[i]) << 8 | UInt16(self[i + 1])
    }

    func bigEndianUInt32(at i: Int) -> UInt32 {
        UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
    }

    func bigEndianUInt64(at i: Int) -> UInt64 {
        UInt64(bigEndianUInt32(at: i)) << 32 | UInt64(bigEndianUInt32(at: i + 4))
    }
}
