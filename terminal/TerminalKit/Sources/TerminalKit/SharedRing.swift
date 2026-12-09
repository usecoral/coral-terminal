import Darwin
import Foundation
import TerminalKitRing

/// A session's output in memory both processes map (T0.12 step 1c): the host writes the
/// shell's output into it, a window reads and parses it in place, and neither copies it through a socket. Offsets
/// count bytes since the session started and never wrap; a byte sits at offset mod `capacity`. It replaces the host's
/// replay ring at the same size, so replay and scrollback read it too.
///
/// One writer: the host's main queue. The window only moves `consumed` and its waiting flag. The host never trusts
/// what the window writes: it keeps its own count of what it wrote and reads `written` from its own memory, and
/// `consumed` is clamped (`clampedConsumed`) and counts only when it carries the current attach (`epoch`), so a
/// window that was replaced, or a bad value, garbles that window's own view and nothing else. The bytes themselves are
/// writable by the window too (it maps the region read-write for its two fields): a window that wrote there would
/// garble the replay and scrollback of its own session; a read-only data mapping is hardening for shipping.
///
///     0     u32  magic "CTRG"                     host, once
///     4     u16  version 1                        host, once
///     6     u16  header size 16384                host, once
///     8     u32  capacity, a power of two         host, once
///     16    16   session id                       host, once
///     32    u32  epoch: the current attach         host, before each window maps
///     128   u64  written: bytes ever written      host, release after the bytes
///     136   u32  hostWaiting                      host (window clears it before ringing)
///     256   u64  consumed: epoch << 48 | offset   window, release
///     264   u32  windowWaiting                    window (host clears it before ringing)
///     16384 ...  the bytes
///
/// Host and window fields sit on separate 128-byte lines (`sysctl hw.cachelinesize` is 128 on Apple silicon), and the
/// bytes start on a 16 KiB page.
public final class SharedRing: @unchecked Sendable {
    public static let magic: UInt32 = 0x4752_5443  // "CTRG" in memory order
    public static let version: UInt16 = 1
    public static let headerSize = 16384
    public static let defaultCapacity = 256 * 1024

    private enum Field {
        static let magic = 0, version = 4, headerSize = 6, capacity = 8, session = 16, epoch = 32
        static let written = 128, hostWaiting = 136
        static let consumed = 256, windowWaiting = 264
    }

    public enum MapError: Error, CustomStringConvertible {
        case system(String, Int32)
        case badHeader(String)

        public var description: String {
            switch self {
            case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
            case .badHeader(let why): "Not a session ring: \(why)"
            }
        }
    }

    /// The mapping's fd: the host hands it to each window it serves; a window closes its copy once mapped.
    public let fd: Int32
    public let capacity: Int
    public let session: UUID
    private let base: UnsafeMutableRawPointer
    private let size: Int
    /// The host's own count of what it wrote; nil in a window, which reads the shared one.
    private var ownWritten: UInt64?
    /// The host's current attach, and the last `consumed` that carried it.
    private var hostEpoch: UInt16 = 0
    private var lastConsumed: UInt64 = 0
    /// The attach this window mapped under (`map`); it tags every `consumed` it stores.
    private let windowEpoch: UInt16

    /// `consumed` keeps the offset in its low 48 bits (256 TiB of output) and the attach in the top 16.
    static let offsetBits: UInt64 = 48
    static let offsetMask: UInt64 = (1 << offsetBits) - 1

    private init(fd: Int32, base: UnsafeMutableRawPointer, size: Int, capacity: Int, session: UUID, host: Bool,
                 windowEpoch: UInt16 = 0) {
        self.fd = fd
        self.base = base
        self.size = size
        self.capacity = capacity
        self.session = session
        ownWritten = host ? 0 : nil
        self.windowEpoch = windowEpoch
    }

    deinit {
        munmap(base, size)
        if fd >= 0 { close(fd) }
    }

    /// The host's ring for a new session: a shared memory object no name reaches (`tk_shm_create_anonymous`).
    public static func create(session: UUID, capacity: Int = defaultCapacity) throws -> SharedRing {
        precondition(capacity > 0 && capacity & (capacity - 1) == 0, "capacity must be a power of two")
        let size = headerSize + capacity
        let fd = tk_shm_create_anonymous(size)
        guard fd >= 0 else { throw MapError.system("shm_open", errno) }
        guard let base = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), base != MAP_FAILED else {
            let code = errno
            close(fd)
            throw MapError.system("mmap", code)
        }
        // A new object reads as zeros; only the constant fields need writing.
        base.storeBytes(of: magic.littleEndian, toByteOffset: Field.magic, as: UInt32.self)
        base.storeBytes(of: version.littleEndian, toByteOffset: Field.version, as: UInt16.self)
        base.storeBytes(of: UInt16(headerSize).littleEndian, toByteOffset: Field.headerSize, as: UInt16.self)
        base.storeBytes(of: UInt32(capacity).littleEndian, toByteOffset: Field.capacity, as: UInt32.self)
        withUnsafeBytes(of: session.uuid) { (base + Field.session).copyMemory(from: $0.baseAddress!, byteCount: 16) }
        return SharedRing(fd: fd, base: base, size: size, capacity: capacity, session: session, host: true)
    }

    /// A window's view of the ring behind `fd`, checked against `session`. Takes `fd`: it is closed once mapped, or
    /// on failure.
    public static func map(fd: Int32, session: UUID) throws -> SharedRing {
        defer { close(fd) }
        return try mapped(fd: fd, session: session, asHost: false)
    }

    /// The ring of a session another host handed over (T0.13, `Message.adopt`), checked against `session`, owned by
    /// this host from now on: it keeps counting from the shared `written`, and its next attach outnumbers the last
    /// one. Takes `fd`: kept for the windows it is handed to, or closed on failure.
    public static func adopt(fd: Int32, session: UUID) throws -> SharedRing {
        let ring: SharedRing
        do {
            ring = try mapped(fd: fd, session: session, asHost: true)
        } catch {
            close(fd)
            throw error
        }
        ring.ownWritten = tk_load_acquire_u64(ring.base + Field.written)
        ring.hostEpoch = UInt16(truncatingIfNeeded: tk_load_acquire_u32(ring.base + Field.epoch))
        ring.lastConsumed = ring.clampedConsumed
        return ring
    }

    /// Maps and checks the ring behind `fd`; never closes `fd`. A host's keeps it (`fd`), a window's doesn't.
    private static func mapped(fd: Int32, session: UUID, asHost: Bool) throws -> SharedRing {
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw MapError.system("fstat", errno) }
        // macOS reports a shared memory object's size rounded up to a page.
        let objectSize = Int(st.st_size)
        guard objectSize > headerSize else { throw MapError.badHeader("too small (\(objectSize) bytes)") }
        guard let header = mmap(nil, headerSize, PROT_READ, MAP_SHARED, fd, 0), header != MAP_FAILED else {
            throw MapError.system("mmap", errno)
        }
        let capacity = Int(UInt32(littleEndian: header.load(fromByteOffset: Field.capacity, as: UInt32.self)))
        munmap(header, headerSize)
        guard capacity > 0, capacity & (capacity - 1) == 0, headerSize + capacity <= objectSize else {
            throw MapError.badHeader("capacity")
        }
        let size = headerSize + capacity
        guard let base = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), base != MAP_FAILED else {
            throw MapError.system("mmap", errno)
        }
        func fail(_ why: String) -> MapError {
            munmap(base, size)
            return .badHeader(why)
        }
        guard UInt32(littleEndian: base.load(fromByteOffset: Field.magic, as: UInt32.self)) == magic else {
            throw fail("magic")
        }
        guard UInt16(littleEndian: base.load(fromByteOffset: Field.version, as: UInt16.self)) == version else {
            throw fail("version")
        }
        guard Int(UInt16(littleEndian: base.load(fromByteOffset: Field.headerSize, as: UInt16.self))) == headerSize
        else { throw fail("header size") }
        // Read again from the mapping that is used: the host writes it once, before any window maps.
        guard Int(UInt32(littleEndian: base.load(fromByteOffset: Field.capacity, as: UInt32.self))) == capacity else {
            throw fail("capacity")
        }
        var id = UUID().uuid
        withUnsafeMutableBytes(of: &id) { $0.copyMemory(from: UnsafeRawBufferPointer(start: base + Field.session, count: 16)) }
        guard UUID(uuid: id) == session else { throw fail("another session's ring") }
        let epoch = UInt16(truncatingIfNeeded: tk_load_acquire_u32(base + Field.epoch))
        return SharedRing(fd: asHost ? fd : -1, base: base, size: size, capacity: capacity, session: session,
                          host: asHost, windowEpoch: epoch)
    }

    // MARK: Counters

    /// Bytes ever written. The host's own count in the host; the shared counter in a window.
    public var written: UInt64 { ownWritten ?? tk_load_acquire_u64(base + Field.written) }

    /// What the current window has fed (the host only), held between what the ring still has and what was written.
    /// A value from another attach (a window that was replaced and still runs) doesn't count: the last good one does.
    public var clampedConsumed: UInt64 {
        let raw = tk_load_acquire_u64(base + Field.consumed)
        if UInt16(truncatingIfNeeded: raw >> Self.offsetBits) == hostEpoch { lastConsumed = raw & Self.offsetMask }
        let written = self.written
        let oldest = written > UInt64(capacity) ? written - UInt64(capacity) : 0
        return min(max(lastConsumed, oldest), written)
    }

    /// Starts a new attach (the host, before handing the ring to a window): the window reads from `start`, and
    /// only `consumed` values tagged with this attach count from now on.
    public func beginAttach(start: UInt64) {
        hostEpoch &+= 1
        lastConsumed = start
        tk_store_release_u32(base + Field.epoch, UInt32(hostEpoch))
        tk_store_release_u64(base + Field.consumed, UInt64(hostEpoch) << Self.offsetBits | (start & Self.offsetMask))
        hostWaiting = false
        windowWaiting = false
    }

    /// Bytes the host may write before it reaches what the window hasn't fed yet.
    public var free: Int { capacity - Int(written - clampedConsumed) }

    public var hostWaiting: Bool {
        get { tk_load_acquire_u32(base + Field.hostWaiting) != 0 }
        set { tk_store_release_u32(base + Field.hostWaiting, newValue ? 1 : 0) }
    }

    public var windowWaiting: Bool {
        get { tk_load_acquire_u32(base + Field.windowWaiting) != 0 }
        set { tk_store_release_u32(base + Field.windowWaiting, newValue ? 1 : 0) }
    }

    /// Clears the other side's waiting flag and says whether it was set: the one who clears it rings, once.
    public func takeHostWaiting() -> Bool { tk_exchange_u32(base + Field.hostWaiting, 0) != 0 }
    public func takeWindowWaiting() -> Bool { tk_exchange_u32(base + Field.windowWaiting, 0) != 0 }

    /// Orders a waiting flag just set before the next look at the other side's counter.
    public static func fence() { tk_fence() }

    // MARK: Host

    /// Appends `bytes` (the host's main queue only). Past what the window fed, the oldest bytes are overwritten:
    /// the caller checks `free` first while a window keeps up.
    public func append(_ bytes: UnsafeRawBufferPointer) {
        var input = bytes
        if input.count > capacity { input = UnsafeRawBufferPointer(rebasing: input[(input.count - capacity)...]) }
        precondition(ownWritten != nil, "only the host appends")
        let start = written
        // Counts the skipped prefix of an oversized append as written, so offsets stay byte counts.
        let skipped = UInt64(bytes.count - input.count)
        var at = Int((start + skipped) & UInt64(capacity - 1))
        var offset = 0
        while offset < input.count {
            let n = min(input.count - offset, capacity - at)
            (base + Self.headerSize + at).copyMemory(from: input.baseAddress! + offset, byteCount: n)
            offset += n
            at = 0
        }
        let end = start + UInt64(bytes.count)
        ownWritten = end
        tk_store_release_u64(base + Field.written, end)
    }

    /// Up to `limit` bytes from offset `from`, clipped to what the ring still holds (the host's main queue, which is
    /// the only writer, so nothing changes under it). Returns where the bytes really start.
    public func bytes(from: UInt64, limit: Int) -> (start: UInt64, bytes: [UInt8]) {
        let written = self.written
        let oldest = written > UInt64(capacity) ? written - UInt64(capacity) : 0
        let start = min(max(from, oldest), written)
        let count = Int(min(UInt64(max(limit, 0)), written - start))
        var out = [UInt8](repeating: 0, count: count)
        out.withUnsafeMutableBytes { copy(from: start, count: count, into: $0.baseAddress!) }
        return (start, out)
    }

    /// Everything the ring still holds.
    public func contents() -> [UInt8] { bytes(from: 0, limit: capacity).bytes }

    private func copy(from start: UInt64, count: Int, into out: UnsafeMutableRawPointer) {
        var at = Int(start & UInt64(capacity - 1))
        var done = 0
        while done < count {
            let n = min(count - done, capacity - at)
            (out + done).copyMemory(from: base + Self.headerSize + at, byteCount: n)
            done += n
            at = 0
        }
    }

    // MARK: Window

    /// The bytes from `from` up to `to` as at most two pieces (the second after the wrap), in place.
    public func pieces(from: UInt64, to: UInt64) -> [UnsafeRawBufferPointer] {
        guard to > from else { return [] }
        let count = Int(to - from)
        let at = Int(from & UInt64(capacity - 1))
        let first = min(count, capacity - at)
        var out = [UnsafeRawBufferPointer(start: base + Self.headerSize + at, count: first)]
        if first < count { out.append(UnsafeRawBufferPointer(start: base + Self.headerSize, count: count - first)) }
        return out
    }

    /// Stores how far the window has fed (the window only), tagged with the attach it mapped under.
    public func setConsumed(_ value: UInt64) {
        tk_store_release_u64(base + Field.consumed, UInt64(windowEpoch) << Self.offsetBits | (value & Self.offsetMask))
    }
}
