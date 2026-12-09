import Darwin

/// Whether a hook really runs in the terminal its envelope names (T3.1). coral-hook says which tty its agent is on, and
/// the host takes that tty's session; any same-user process could name another tab's tty. So the process at the
/// socket's other end, or one of its ancestors, must have that tty as its controlling terminal: Claude Code runs its
/// hooks in its own session, Codex may start them in a new one, so the agent itself is a few parents up.
enum PeerTTY {
    /// How many parents up the agent may be: coral-hook, a shell or two, the agent's own launcher.
    static let maxDepth = 16

    /// The pid at the other end of a connected Unix socket.
    static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }

    /// The device of the terminal at `path` ("/dev/ttys003"), nil when it isn't one.
    static func device(ofTTY path: String) -> dev_t? {
        var st = stat()
        guard path.hasPrefix("/dev/"), stat(path, &st) == 0, UInt32(st.st_mode) & UInt32(S_IFMT) == UInt32(S_IFCHR)
        else { return nil }
        return st.st_rdev
    }

    /// `pid`'s controlling terminal (nil for none) and its parent.
    private static func facts(_ pid: pid_t) -> (tty: dev_t?, ppid: pid_t)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid
        else { return nil }
        let tty = info.kp_eproc.e_tdev
        return (tty == -1 ? nil : tty, info.kp_eproc.e_ppid)
    }

    /// How many parents up from coral-hook a tab's main agent may be: the shell the agent runs its hook in, the agent,
    /// and one launcher. A nested agent of the same kind (Claude Code's Bash tool running `claude -p`) sits further
    /// down, under its parent's tool shell, and passes the terminal check all the same.
    static let mainAgentDepth = 3

    /// Pure: true when `leader` (the leader of the terminal's foreground process group) is one of the first
    /// `mainAgentDepth` parents of `peer`, each found with `parent`. A parent that can't be found, or launchd, ends the
    /// walk with false.
    static func isMainAgent(peer: pid_t, foreground leader: pid_t, parent: (pid_t) -> pid_t?) -> Bool {
        var current = peer
        for _ in 0..<mainAgentDepth {
            guard let up = parent(current), up > 1 else { return false }
            if up == leader { return true }
            current = up
        }
        return false
    }

    /// True when `pid` or one of its first `maxDepth` ancestors has `tty` as its controlling terminal.
    static func runs(_ pid: pid_t, on tty: String) -> Bool {
        guard let device = device(ofTTY: tty) else { return false }
        var current = pid
        for _ in 0..<maxDepth {
            guard current > 1, let facts = facts(current) else { return false }
            if facts.tty == device { return true }
            current = facts.ppid
        }
        return false
    }
}
