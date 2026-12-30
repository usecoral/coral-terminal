import Darwin
import Foundation

/// Which of an agent's background shells serve a port (Figma BG-D). Claude Code sends each one's output to
/// `…/tasks/<id>.output`, `<id>` being the one its Stop hook lists, and what the shell starts keeps that output: so a
/// listening process names its shell by its own output file, or its nearest parent's. Read with libproc, as
/// `ListeningPorts` does. In the app and in the host.
enum ShellServers {
    /// From here up macOS hands out ports by itself: a test run's throwaway server, not one left open for you.
    static let ephemeral = 49_152

    struct Found: Equatable, Sendable {
        /// Each serving shell's lowest port, by the shell's id.
        var ports: [String: Int] = [:]
        /// Every shell that still has a process.
        var alive: Set<String> = []
    }

    /// The shells under the agent `pid`; nil when it is gone. The agent's own ports are its plumbing.
    nonisolated static func look(under pid: pid_t) -> Found? {
        guard pid > 1, kill(pid, 0) == 0 || errno == EPERM else { return nil }
        var found = Found()
        var shells: [pid_t: String] = [:]
        // Parents come first, so a parent's shell is known by the time its child is read.
        for process in ListeningPorts.tree(pid) where process != pid {
            guard let id = shell(of: process) ?? ListeningPorts.parent(of: process).flatMap({ shells[$0] }) else { continue }
            shells[process] = id
            found.alive.insert(id)
            guard let port = ListeningPorts.ports(of: process).filter({ $0 < Self.ephemeral }).min(),
                  !ListeningPorts.isAgent(process) else { continue }
            found.ports[id] = min(port, found.ports[id] ?? port)
        }
        return found
    }

    /// The shell whose output file `pid` prints to.
    nonisolated static func shell(of pid: pid_t) -> String? {
        for fd in [STDOUT_FILENO, STDERR_FILENO] {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
            if let id = id(output: path) { return id }
        }
        return nil
    }

    /// "bf6o11kk7" from "…/tasks/bf6o11kk7.output".
    nonisolated static func id(output path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "tasks", let file = parts.last, file.hasSuffix(".output") else { return nil }
        let id = file.dropLast(".output".count)
        return id.isEmpty ? nil : String(id)
    }
}
