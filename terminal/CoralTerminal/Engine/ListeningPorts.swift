import Darwin
import Foundation

/// Running servers (T6.4): the TCP ports a tab's processes listen on, read straight from the kernel (libproc, as lsof
/// does, without running it), and how to stop one. Only processes under the tab's own shell are looked at or signalled.
enum ListeningPorts {
    /// One listening port and the process holding it.
    struct Listener: Equatable, Sendable {
        var port: Int
        var pid: pid_t
        /// Its process group: what Stop signals when the group is the server's alone.
        var group: pid_t
        /// What Start again offers: the words of the job that holds it (the highest process under the tab's shell in
        /// its process group: `npm run dev`, an agent's `bash -c …`), else its own (`KERN_PROCARGS2`); empty when
        /// they can't be read or were rewritten into nothing (a process title).
        var arguments: [String]
        /// That job's working folder, so Start again runs it where it ran.
        var folder: String?
        /// The server's own words, for its row's name ("vite", "storybook"): the job's are often just `npm run`.
        var own: [String] = []
        /// An agent (Claude Code, Codex…) is above it: Start waits for Return, and Stop never signals the agent's group.
        var underAgent = false
    }

    /// How many processes one tab's walk looks at, as `ProcessUsage` does.
    static let maxProcesses = ProcessUsage.maxProcesses

    /// The ports `root` and everything under it listen on, lowest first, one per port. Nil when `root` is gone. Call
    /// it off the main actor: it reads every process of the tab.
    nonisolated static func scan(root: pid_t) -> [Listener]? {
        guard kill(root, 0) == 0 || errno == EPERM else { return nil }
        var found: [Int: Listener] = [:]
        for pid in tree(root) {
            // An agent's own port (Claude Code keeps one on 127.0.0.1 for its tools) is its plumbing, not a server:
            // the servers it starts run in processes under it.
            let held = ports(of: pid)
            guard !held.isEmpty, !isAgent(pid) else { continue }
            for port in held where found[port] == nil {
                let job = job(of: pid, root: root)
                found[port] = Listener(port: port, pid: pid, group: getpgid(pid),
                                       arguments: command(arguments(of: job)), folder: folder(of: job),
                                       own: command(arguments(of: pid)), underAgent: agentAbove(pid, root: root))
            }
        }
        return found.values.sorted { $0.port < $1.port }
    }

    /// One server started outside Coral's tabs: its listener (words and folder from its job in its own terminal) and
    /// the app it was started in ("Cursor", "iTerm2"), nil when none is found above it.
    struct Outside: Equatable, Sendable {
        var listener: Listener
        /// The server process's own folder, which says whose project it is.
        var cwd: String
        var app: String?
    }

    /// The servers this user's processes listen on outside `skip` (the tabs' own trees, so each is listed once), one
    /// per port. Call it off the main actor: it reads every process of this user.
    nonisolated static func outside(skip: Set<pid_t>) -> [Outside] {
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), UInt32(getuid()), nil, 0)
        guard bytes > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.stride + 64)
        let filled = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_UID_ONLY), UInt32(getuid()), $0.baseAddress,
                                                                 Int32($0.count)) }
        guard filled > 0 else { return [] }
        var seen: Set<Int> = []
        var out: [Outside] = []
        let count = min(Int(filled) / MemoryLayout<pid_t>.stride, 8_192)
        for pid in pids[..<count] where pid > 1 && pid != getpid() && !skip.contains(pid) {
            let ports = ports(of: pid).subtracting(seen)
            guard !ports.isEmpty, !isAgent(pid), let cwd = folder(of: pid) else { continue }
            let root = getsid(pid)
            let job = root > 0 ? job(of: pid, root: root) : pid
            let words = arguments(of: job)
            // Another Coral window's or instance's tab: that window lists it, as its own.
            guard !insideCoralHost(pid) else { continue }
            let app = app(above: pid)
            let own = command(arguments(of: pid))
            let underAgent = agentAbove(pid, root: root > 0 ? root : 1)
            for port in ports.sorted() {
                seen.insert(port)
                out.append(Outside(listener: Listener(port: port, pid: pid, group: getpgid(pid),
                                                      arguments: command(words), folder: folder(of: job), own: own,
                                                      underAgent: underAgent),
                                   cwd: cwd, app: app))
            }
        }
        return out
    }

    /// The app a process was started in: the first one above it that runs from an app bundle ("iTerm2", "Cursor").
    nonisolated static func app(above pid: pid_t) -> String? {
        var current = parent(of: pid)
        var steps = 0
        while let p = current, p > 1, steps < 64 {
            if let path = path(of: p), let range = path.range(of: ".app/Contents/") {
                return (String(path[..<range.lowerBound]) as NSString).lastPathComponent
            }
            current = parent(of: p)
            steps += 1
        }
        return nil
    }

    nonisolated static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// `root` and its descendants, parents first.
    nonisolated static func tree(_ root: pid_t) -> [pid_t] { ProcessUsage.descendants(of: root) }

    /// The highest process above `pid`, below `root`, in `pid`'s process group: the job a shell started for it.
    /// Never an agent: a server an agent's tool started in the agent's own group gets its own words, not the agent's.
    nonisolated static func job(of pid: pid_t, root: pid_t) -> pid_t {
        let group = getpgid(pid)
        var job = pid
        var steps = 0
        while let up = parent(of: job), up > 1, up != root, getpgid(up) == group, !isAgent(up), steps < 64 {
            job = up
            steps += 1
        }
        return job
    }

    /// The command-line agents Coral knows, by their executable or script name.
    nonisolated static let agentNames: Set<String> = ["claude", "codex", "copilot", "opencode", "grok", "gemini", "agy", "cursor-agent"]

    /// Whether `pid` is a coding agent: its executable, or the script its interpreter runs (`node …/claude`, `…/cli.js`
    /// of `@anthropic-ai/claude-code`), is one Coral knows.
    nonisolated static func isAgent(_ pid: pid_t) -> Bool {
        if let path = path(of: pid), agentNames.contains((path as NSString).lastPathComponent) { return true }
        let words = arguments(of: pid).prefix(2)
        return words.contains { word in
            agentNames.contains((word as NSString).lastPathComponent) || word.contains("@anthropic-ai/claude-code")
                || word.contains("@openai/codex")
        }
    }

    /// Whether an agent is between `pid` and `root` (the shell).
    nonisolated static func agentAbove(_ pid: pid_t, root: pid_t) -> Bool {
        var current = parent(of: pid)
        var steps = 0
        while let p = current, p > 1, p != root, steps < 64 {
            if isAgent(p) { return true }
            current = parent(of: p)
            steps += 1
        }
        return false
    }

    /// Whether a Coral session host is above `pid`: a tab of some Coral window.
    nonisolated static func insideCoralHost(_ pid: pid_t) -> Bool {
        var current = parent(of: pid)
        var steps = 0
        while let p = current, p > 1, steps < 64 {
            if let path = path(of: p), (path as NSString).lastPathComponent == "coral-pty-host" { return true }
            current = parent(of: p)
            steps += 1
        }
        return false
    }

    /// When `pid` started, so a pid freed and reused by another process is told apart. Nil when gone.
    nonisolated static func started(_ pid: pid_t) -> UInt64? {
        bsdInfo(pid).map { $0.pbi_start_tvsec &* 1_000_000 &+ $0.pbi_start_tvusec }
    }

    /// The local TCP ports `pid` listens on (any address, IPv4 or IPv6).
    nonisolated static func ports(of pid: pid_t) -> Set<Int> {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 8)
        let filled = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return [] }
        var ports: Set<Int> = []
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let got = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard got == Int32(MemoryLayout<socket_fdinfo>.size), info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            // Network byte order in the low 16 bits.
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            if port > 0 { ports.insert(port) }
        }
        return ports
    }

    /// The words `pid` was started with; empty when they can't be read (another user's process, gone).
    nonisolated static func arguments(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        // argc, then the executable path, NUL padding, then argc NUL-terminated words, then the environment.
        var i = MemoryLayout<Int32>.size
        while i < size, buffer[i] != 0 { i += 1 }
        while i < size, buffer[i] == 0 { i += 1 }
        var words: [String] = []
        while words.count < count, i < size {
            let start = i
            while i < size, buffer[i] != 0 { i += 1 }
            words.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return words.count == count ? words : []
    }

    /// The words Start again can offer. A process that renamed itself (`process.title`) leaves its title in the first
    /// word and blanks the rest: "npm run dev" reads as a command and is split into its words; "next-server (v16.4.6)"
    /// doesn't, so nothing is offered. Start only puts the words at a prompt, so a wrong guess is seen, never run.
    nonisolated static func command(_ words: [String]) -> [String] {
        // A title: one first word holding spaces, everything after it blank. Anything else is the words as they are
        // (an argument may be empty on purpose: `--host ""`).
        guard let title = words.first, title.contains(" "), words.count > 1, words.dropFirst().allSatisfy(\.isEmpty)
        else { return words.allSatisfy(\.isEmpty) ? [] : words }
        let parts = title.split(separator: " ").map(String.init)
        let plain = parts.allSatisfy { part in
            part.unicodeScalars.allSatisfy { c in
                c.isASCII && (CharacterSet.alphanumerics.contains(c) || "-_./:@=+,".unicodeScalars.contains(c))
            }
        }
        return plain && !parts.isEmpty ? parts : []
    }

    /// `pid`'s working folder.
    nonisolated static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// `pid`'s parent; nil when gone.
    nonisolated static func parent(of pid: pid_t) -> pid_t? {
        bsdInfo(pid).map { pid_t($0.pbi_ppid) }
    }

    private nonisolated static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    /// Alive and not a zombie (ended, waiting for its parent to read its status).
    nonisolated static func isLive(_ pid: pid_t) -> Bool {
        guard let info = bsdInfo(pid) else { return false }
        return info.pbi_status != UInt32(SZOMB)
    }

    /// The live processes of `group`.
    nonisolated static func members(of group: pid_t) -> [pid_t] {
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), nil, 0)
        guard bytes > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.stride + 16)
        let filled = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), $0.baseAddress,
                                                                 Int32($0.count)) }
        guard filled > 0 else { return [] }
        return pids.prefix(Int(filled) / MemoryLayout<pid_t>.stride).filter { $0 > 0 && isLive($0) }
    }

    // MARK: Stop

    /// What Stop signals: the server's whole job, its process group, as ⌃C would (so `npm run dev` or a watcher goes
    /// with the node it runs, and doesn't start it again); or only the server and what it started when that group is
    /// the shell's, Coral's own, or in an agent's tab the agent's (the job right under the shell).
    enum Target: Equatable, Sendable {
        case group(pid_t)
        case processes([pid_t])
    }

    /// Nil when `listener` no longer holds its port under `root`, so a reused pid is never signalled.
    nonisolated static func target(_ listener: Listener, root: pid_t, agentTab: Bool) -> Target? {
        let tree = tree(root)
        guard tree.contains(listener.pid), ports(of: listener.pid).contains(listener.port) else { return nil }
        let group = getpgid(listener.pid)
        let leader = group
        let members = members(of: group)
        let safe = group > 1 && group != getpgrp() && group != getpgid(root) && leader != root && tree.contains(leader)
            && !(agentTab && parent(of: leader) == root)
            // Every live member is the tab's: a group never reaches outside its session, but check anyway.
            && members.allSatisfy(tree.contains)
            // Never an agent's group, wherever the agent runs.
            && !members.contains(where: isAgent)
        return safe ? .group(group) : .processes(Self.tree(listener.pid))
    }

    /// Sends `signal` to `target`. True when it reached something.
    @discardableResult
    nonisolated static func send(_ signal: Int32, to target: Target) -> Bool {
        switch target {
        case .group(let group): return killpg(group, signal) == 0
        case .processes(let pids): return pids.reduce(false) { kill($1, signal) == 0 || $0 }
        }
    }

    /// Whether anything in `target` is still alive (a zombie isn't).
    nonisolated static func alive(_ target: Target) -> Bool {
        switch target {
        case .group(let group): return !members(of: group).isEmpty
        case .processes(let pids): return pids.contains(where: isLive)
        }
    }

    /// Stop: SIGTERM, then SIGKILL after `grace` to what is left of it. `within`: the tab's shell; the SIGKILL goes
    /// only to processes still under it (a pid freed and reused during the wait is someone else's).
    /// `within` is kept for callers; what gets SIGKILL is fixed when SIGTERM goes: exactly those processes, each still
    /// the same one (pid and start time), even if its parent ended and it now hangs under launchd.
    nonisolated static func stop(_ target: Target, within root: pid_t, grace: Duration = .seconds(3)) async -> Bool {
        let pids: [pid_t] = switch target {
        case .group(let group): members(of: group)
        case .processes(let pids): pids
        }
        let identity = Dictionary(pids.compactMap { pid in started(pid).map { (pid, $0) } }, uniquingKeysWith: { a, _ in a })
        send(SIGTERM, to: target)
        let end = ContinuousClock.now + grace
        while ContinuousClock.now < end {
            if !alive(target) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let left = Target.processes(identity.compactMap { pid, start in started(pid) == start && isLive(pid) ? pid : nil })
        send(SIGKILL, to: left)
        try? await Task.sleep(for: .milliseconds(100))
        return !alive(left)
    }

    // MARK: Words

    /// "vite", "next dev", "python3 -m http.server": what a row calls the server, from its words. An interpreter
    /// running a script shows the script's name; then up to one more plain word (a subcommand).
    static func label(_ arguments: [String]) -> String {
        guard let first = arguments.first else { return "" }
        let interpreters: Set<String> = ["node", "bun", "deno", "python", "python3", "ruby", "php", "java"]
        var words = arguments.dropFirst()
        var name = (first as NSString).lastPathComponent
        if interpreters.contains(name), let script = words.first, !script.hasPrefix("-") {
            name = (script as NSString).lastPathComponent
            words = words.dropFirst()
        }
        if let next = words.first, !next.hasPrefix("-"), !next.contains("/"), next.count <= 24 { name += " " + next }
        return name
    }
}
