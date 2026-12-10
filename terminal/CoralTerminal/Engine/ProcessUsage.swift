import Darwin
import Foundation

/// T1.5: what one tab's processes use, for the UI: its session's own child (the shell, or the command) and every
/// process under it. Read with libproc, which answers for the user's own processes; nothing is started.
struct ProcessUsage: Equatable, Sendable {
    /// CPU time used so far by the processes alive now, in nanoseconds.
    var cpuTime: UInt64
    /// Their memory footprint, in bytes (what Activity Monitor calls Memory).
    var memory: UInt64
    var processes: Int

    /// The most processes one tab counts: a fork bomb in a tab can't make a sample walk forever.
    static let maxProcesses = 2_048

    /// `root` and everything under it; nil when `root` is gone.
    nonisolated static func sample(root: pid_t) -> ProcessUsage? {
        guard let first = rusage(root) else { return nil }
        var usage = ProcessUsage(cpuTime: first.cpu, memory: first.memory, processes: 1)
        for child in descendants(of: root).dropFirst() {
            guard let r = rusage(child) else { continue }
            usage.cpuTime += r.cpu
            usage.memory += r.memory
            usage.processes += 1
        }
        return usage
    }

    /// `root` and its descendants, parents first, at most `maxProcesses`: a fork bomb can't make a walk go on forever.
    nonisolated static func descendants(of root: pid_t) -> [pid_t] {
        var out = [root]
        var seen: Set<pid_t> = [root]
        var i = 0
        while i < out.count, out.count < maxProcesses {
            for child in children(of: out[i]) where out.count < maxProcesses && seen.insert(child).inserted {
                out.append(child)
            }
            i += 1
        }
        return out
    }

    /// The processes whose parent is `pid`.
    nonisolated static func children(of pid: pid_t) -> [pid_t] {
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), nil, 0)
        guard bytes > 0 else { return [] }
        // Room for a few born between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.stride + 16)
        let filled = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), $0.baseAddress,
                                                                 Int32($0.count)) }
        guard filled > 0 else { return [] }
        return pids.prefix(Int(filled) / MemoryLayout<pid_t>.stride).filter { $0 > 0 && $0 != pid }
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private nonisolated static func rusage(_ pid: pid_t) -> (cpu: UInt64, memory: UInt64)? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        // Mach time units: nanoseconds on Intel, not on Apple silicon.
        let ticks = info.ri_user_time + info.ri_system_time
        let cpu = ticks.multipliedReportingOverflow(by: UInt64(timebase.numer))
        let nanos = cpu.overflow ? ticks / UInt64(max(timebase.denom, 1)) * UInt64(timebase.numer)
            : cpu.partialValue / UInt64(max(timebase.denom, 1))
        return (nanos, info.ri_phys_footprint)
    }
}

/// Turns samples taken over time into each tab's CPU share: 1 is one core busy the whole time between two samples.
/// The first sample of a tab has no share yet.
struct UsageMeter: Sendable {
    struct Reading: Equatable, Sendable {
        /// Nil until a second sample.
        var cpu: Double?
        var memory: UInt64
    }

    private var last: [String: (usage: ProcessUsage, at: UInt64)] = [:]

    /// `usage` of `tab` taken at `at` (uptime nanoseconds). Processes that ended since take their CPU time with them,
    /// so a share never goes below 0.
    mutating func update(_ tab: String, _ usage: ProcessUsage, at: UInt64) -> Reading {
        defer { last[tab] = (usage, at) }
        guard let before = last[tab], at > before.at else { return Reading(cpu: nil, memory: usage.memory) }
        let used = usage.cpuTime > before.usage.cpuTime ? usage.cpuTime - before.usage.cpuTime : 0
        return Reading(cpu: Double(used) / Double(at - before.at), memory: usage.memory)
    }

    /// Forgets tabs that aren't open any more.
    mutating func keepOnly(_ tabs: Set<String>) {
        last = last.filter { tabs.contains($0.key) }
    }
}
