import Darwin

/// T0.13: a session handed over names its child by pid. Before the adopting host signals it (a close sends SIGHUP to
/// its group), it checks that pid really is the session on that PTY: it leads its own session and the PTY is its
/// controlling terminal.
enum PTYLeader {
    static func isLeader(pid: pid_t, of master: Int32) -> Bool {
        guard let name = ptsname(master) else { return false }
        var slave = stat()
        guard stat(name, &slave) == 0 else { return false }
        // sysctl answers for login(1), which is setuid root, where most per-process calls fail with EPERM.
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.stride else { return false }
        guard info.kp_eproc.e_tdev == slave.st_rdev else { return false }
        return getsid(pid) == pid
    }
}
