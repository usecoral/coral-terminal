import Darwin
import Foundation
import TerminalKit

extension Session {
    /// This session for `list`. Only asks the kernel (the PTY's foreground group, libproc), never runs anything. A
    /// process that exits between two calls makes its fields nil; a reaped child is never asked about, since its pid
    /// may already belong to someone else.
    var info: SessionInfo {
        let foreground = disposed ? nil : Describe.foreground(master: master)
        let cwd = foreground.flatMap { Describe.cwd($0.pid) } ?? (reaped ? nil : Describe.cwd(pid))
        return SessionInfo(id: id, pid: pid, startedAt: startedAt, attached: client != nil, foreground: foreground,
                           cwd: cwd, outputBytes: outputBytes)
    }
}

/// Reads what a session runs from the kernel. Every call is one syscall that answers at once, so the host's queue
/// never waits on it.
enum Describe {
    /// The leader of the PTY's foreground process group, nil when the group has none (it exited, the shell ended).
    static func foreground(master: Int32) -> ForegroundProcess? {
        let group = tcgetpgrp(master)
        // A leader that left its group isn't this terminal's foreground, nor is a process that reused its pid since:
        // that one leads its own group too, but its controlling terminal is another (or none).
        guard group > 0, getpgid(group) == group, let tty = terminal(master: master), terminal(of: group) == tty else {
            return nil
        }
        let path = path(group)
        guard let name = name(group) ?? path.map({ ($0 as NSString).lastPathComponent }) else { return nil }
        return ForegroundProcess(pid: group, name: name, path: path)
    }

    /// The device of the PTY whose master side is `master`.
    static func terminal(master: Int32) -> dev_t? {
        var name = [CChar](repeating: 0, count: 128)
        guard ptsname_r(master, &name, name.count) == 0 else { return nil }
        var st = stat()
        return stat(name, &st) == 0 ? st.st_rdev : nil
    }

    /// The controlling terminal of `pid`, nil when it has none or can't be read.
    static func terminal(of pid: pid_t) -> dev_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.e_tdev != UInt32(bitPattern: -1) else {
            return nil
        }
        return dev_t(bitPattern: info.e_tdev)
    }

    static func name(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// The working folder. Fails for a process of another user, such as login(1), which is setuid root.
    static func cwd(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// A process's own argv, from the kernel (`KERN_PROCARGS2`): at most `limit` words. Nil when it can't be read
    /// (another user's process, or gone).
    static func arguments(_ pid: pid_t, limit: Int = 4) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        // argc, the executable path, NUL padding, then argv[0], argv[1], ... each NUL-terminated.
        var i = MemoryLayout<Int32>.size
        while i < size && buffer[i] != 0 { i += 1 }
        while i < size && buffer[i] == 0 { i += 1 }
        var words: [String] = []
        while words.count < min(argc, limit) && i < size {
            let start = i
            while i < size && buffer[i] != 0 { i += 1 }
            words.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return words
    }

    /// Which agent a session's foreground process is. The executable alone isn't enough: Claude Code's native
    /// install runs `~/.local/share/claude/versions/<version>` (its argv[0] is `claude`), and npm installs run under
    /// `node` with the agent's script as argv[1].
    static func agent(_ foreground: ForegroundProcess) -> FaceAgent {
        let args = arguments(foreground.pid) ?? []
        var names = [foreground.path.map { ($0 as NSString).lastPathComponent } ?? "", foreground.name]
        if let first = args.first { names.append((first as NSString).lastPathComponent) }
        let runtime = names.contains { ["node", "bun", "deno"].contains($0) }
        if runtime, args.count > 1 { names.append((args[1] as NSString).lastPathComponent) }
        for name in names {
            let agent = FaceAgent(processName: name)
            // "pi" is a common name (cln's digits of π): the pi agent only when node or bun runs pi's package, or
            // the program lives in pi's own folders.
            if agent == .pi, !isPiAgent(foreground, args: args, runtime: runtime) { continue }
            if agent != .shell { return agent }
        }
        let paths = ([foreground.path ?? ""] + (runtime ? Array(args.dropFirst().prefix(1)) : [])).map { $0.lowercased() }
        for path in paths {
            if path.contains("/claude/versions/") || path.contains("@anthropic-ai/claude-code") { return .claude }
            if path.contains("@openai/codex") || path.contains("/codex/") { return .codex }
            if path.contains("@github/copilot") { return .copilot }
            if path.contains("opencode") { return .opencode }
            if path.contains("@earendil-works/pi-coding-agent") { return .pi }
        }
        return .shell
    }

    /// Whether a process named "pi" is pi.dev's agent: a JavaScript runtime running it, or a path in its package or
    /// its `~/.pi` folder.
    static func isPiAgent(_ foreground: ForegroundProcess, args: [String], runtime: Bool) -> Bool {
        let executable = foreground.path?.lowercased() ?? ""
        let runtimeRuns = ["node", "bun"].contains((executable as NSString).lastPathComponent)
        let paths = [executable] + args.prefix(2).map { $0.lowercased() }
        return runtime || runtimeRuns || paths.contains { $0.contains("pi-coding-agent") || $0.contains("/.pi/") }
    }
}
