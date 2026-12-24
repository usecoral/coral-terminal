import CoralKit
import Foundation

/// The decoded lines of the last few transcripts read, so reading a growing one again decodes only what was added.
/// Agents append to their files: while the bytes right before the last read's end are still there, the rest is too.
/// A file that was replaced, cut or rewritten is read whole again.
public final class TranscriptCache: @unchecked Sendable {
    private struct Slot {
        var path: String
        var inode: UInt64
        var maxBytes: Int
        /// Where the last whole line read ends.
        var end: UInt64
        /// The bytes right before `end`.
        var mark: Data
        var lines: [JSONValue]
        var spans: [Transcript.LineSpan]
    }

    private static let markBytes = 256
    private let lock = NSLock()
    /// Newest use last.
    private var slots: [Slot] = []
    private let capacity: Int

    /// `capacity`: how many transcripts to keep decoded (each up to the reader's window of its file).
    public init(capacity: Int = 2) { self.capacity = max(1, capacity) }

    /// What `Transcript.tailSlice` and `locatedLines` give for the file as it is now. Nil when it can't be read.
    func located(_ path: String, maxBytes: Int) -> (lines: [JSONValue], spans: [Transcript.LineSpan])? {
        if let grown = grow(path, maxBytes: maxBytes) { return grown }
        let inode = Self.inode(path)
        guard let tail = Transcript.tailSlice(path, maxBytes: maxBytes) else { return nil }
        let slot = Slot(path: path, inode: inode ?? 0, maxBytes: maxBytes, end: tail.start, mark: Data(), lines: [], spans: [])
        // Replaced while it was read: right for now, but nothing to build on.
        return add(tail.data, to: slot, keep: inode != nil && inode == Self.inode(path))
    }

    private func grow(_ path: String, maxBytes: Int) -> (lines: [JSONValue], spans: [Transcript.LineSpan])? {
        guard var slot = lock.withLock({ slots.first { $0.path == path && $0.maxBytes == maxBytes } }),
              Self.inode(path) == slot.inode, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let markStart = slot.end - UInt64(slot.mark.count)
        guard let size = try? handle.seekToEnd(), size >= slot.end, size - slot.end <= UInt64(maxBytes),
              (try? handle.seek(toOffset: markStart)) != nil,
              let data = try? handle.read(upToCount: Int(size - markStart)),
              data.prefix(slot.mark.count) == slot.mark else { return nil }
        // The window moves with the file's end, as a whole read's does.
        if size > UInt64(maxBytes) {
            let start = size - UInt64(maxBytes)
            let gone = slot.spans.firstIndex { $0.offset > start } ?? slot.spans.count
            slot.lines.removeFirst(gone)
            slot.spans.removeFirst(gone)
        }
        return add(Data(data.dropFirst(slot.mark.count)), to: slot, keep: true)
    }

    /// Decodes `data`, which sits right after `slot.end`. A last line still being written counts now but isn't kept.
    private func add(_ data: Data, to slot: Slot, keep: Bool) -> (lines: [JSONValue], spans: [Transcript.LineSpan]) {
        var slot = slot
        let whole = data.lastIndex(of: 0x0A).map { data[...$0] } ?? data.prefix(0)
        let new = Transcript.locatedLines(Data(whole), start: slot.end)
        slot.lines += new.lines
        slot.spans += new.spans
        slot.end += UInt64(whole.count)
        slot.mark = Data((slot.mark + whole.suffix(Self.markBytes)).suffix(Self.markBytes))
        // With no mark there is nothing to tell a rewritten file by.
        if keep, !slot.mark.isEmpty { store(slot) }
        let partial = Transcript.locatedLines(Data(data.dropFirst(whole.count)), start: slot.end)
        return (slot.lines + partial.lines, slot.spans + partial.spans)
    }

    private func store(_ slot: Slot) {
        lock.withLock {
            slots.removeAll { $0.path == slot.path && $0.maxBytes == slot.maxBytes }
            slots.append(slot)
            if slots.count > capacity { slots.removeFirst(slots.count - capacity) }
        }
    }

    private static func inode(_ path: String) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber)??.uint64Value
    }
}
