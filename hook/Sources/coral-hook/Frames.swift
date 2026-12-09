#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

// The stdio bridge's wire format: `u32 BE length of the rest | u8 type | u32 BE channel | payload`.
// One frame per read, so a payload never exceeds 64 KiB.

enum FrameType: UInt8 {
    case open = 1   // container → Mac: a hook connected
    case data = 2
    case eof = 3    // half-close: the sender read EOF on its side of the channel
    case close = 4  // the channel is gone (or, from the Mac, Coral couldn't be reached)
}

let maxFramePayload = 65536
private let headerSize = 5

/// A byte FIFO with a moving head, so draining the front doesn't copy the rest every time.
struct ByteQueue {
    private var storage: [UInt8] = []
    private var head = 0

    var count: Int { storage.count - head }
    var isEmpty: Bool { head == storage.count }

    mutating func append(_ bytes: UnsafeRawBufferPointer) { storage.append(contentsOf: bytes) }
    mutating func append<C: Collection>(contentsOf bytes: C) where C.Element == UInt8 { storage.append(contentsOf: bytes) }

    mutating func drop(_ n: Int) {
        head += n
        if head == storage.count {
            storage.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 65536, head * 2 >= storage.count {
            storage.removeFirst(head)
            head = 0
        }
    }

    func byte(_ i: Int) -> UInt8 { storage[head + i] }
    func bytes(_ from: Int, _ count: Int) -> [UInt8] { Array(storage[(head + from)..<(head + from + count)]) }

    /// Writes as much as `fd` takes now. False on a hard error; a full non-blocking fd is not one.
    mutating func flush(to fd: Int32) -> Bool {
        while !isEmpty {
            let start = head, length = count
            let n = storage.withUnsafeBytes { write(fd, $0.baseAddress! + start, length) }
            if n < 0 {
                if errno == EINTR { continue }
                return errno == EAGAIN || errno == EWOULDBLOCK
            }
            drop(n)
        }
        return true
    }
}

private func appendU32(_ q: inout ByteQueue, _ v: UInt32) {
    q.append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
}

private func readU32(_ q: ByteQueue, _ at: Int) -> UInt32 {
    UInt32(q.byte(at)) << 24 | UInt32(q.byte(at + 1)) << 16 | UInt32(q.byte(at + 2)) << 8 | UInt32(q.byte(at + 3))
}

func appendFrame(_ q: inout ByteQueue, _ type: FrameType, _ channel: UInt32,
                 _ payload: UnsafeRawBufferPointer? = nil) {
    let length = payload?.count ?? 0
    appendU32(&q, UInt32(headerSize + length))
    q.append(contentsOf: [type.rawValue])
    appendU32(&q, channel)
    if let payload, length > 0 { q.append(payload) }
}

enum ParsedFrame {
    case frame(type: UInt8, channel: UInt32, payload: [UInt8])
    case needMore
    case invalid
}

/// Takes the next whole frame off the front of `q`.
func nextFrame(_ q: inout ByteQueue) -> ParsedFrame {
    guard q.count >= 4 else { return .needMore }
    let n = Int(readU32(q, 0))
    guard n >= headerSize, n <= headerSize + maxFramePayload else { return .invalid }
    guard q.count >= 4 + n else { return .needMore }
    let type = q.byte(4)
    let channel = readU32(q, 5)
    let payload = n > headerSize ? q.bytes(4 + headerSize, n - headerSize) : []
    q.drop(4 + n)
    return .frame(type: type, channel: channel, payload: payload)
}
