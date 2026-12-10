import Darwin
import Foundation

/// When this Mac started, and when it last went down before that (Restore after restart, T4.2).
enum BootClock {
    /// The kernel's boot time; nil if it can't be read.
    nonisolated static func bootTime() -> Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1_000_000)
    }

    /// When the Mac shut down before `boot`: the newest shutdown in the login records (wtmp) older than `boot`, with no
    /// other boot between them. Nil after a power loss or a panic (no shutdown was written), or with no records.
    nonisolated static func downTime(before boot: Date) -> Date? {
        var events: [(boot: Bool, at: Date)] = []
        setutxent_wtmp(0)
        defer { endutxent_wtmp() }
        // Newest first; a few records are enough to find the one before this boot.
        while events.count < 16, let entry = getutxent_wtmp() {
            let type = Int32(entry.pointee.ut_type)
            guard type == BOOT_TIME || type == SHUTDOWN_TIME else { continue }
            events.append((type == BOOT_TIME, Date(timeIntervalSince1970: TimeInterval(entry.pointee.ut_tv.tv_sec))))
        }
        return downTime(before: boot, newestFirst: events)
    }

    /// `downTime` on records already read, newest first. This boot's own record (within a minute of it, or after) is
    /// skipped; the first record older than the boot must be a shutdown, however close to it.
    nonisolated static func downTime(before boot: Date, newestFirst events: [(boot: Bool, at: Date)]) -> Date? {
        for event in events {
            if event.boot, event.at >= boot.addingTimeInterval(-60) { continue }
            guard event.at < boot else { continue }
            return event.boot ? nil : event.at
        }
        return nil
    }
}
