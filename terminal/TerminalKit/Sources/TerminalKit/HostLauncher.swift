import Darwin
import Foundation

/// Starts a bundle's coral-pty-host on the socket at `socket`, in its own session so it outlives whoever started it
/// (a window's feed when no host is listening, or the app for a hand-over). The socket transport only: the launchd
/// agent starts its own.
public enum HostLauncher {
    public static func start(executable: String, socket: String) -> pid_t? {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attr, Int16(flags))
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attr, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attr, &none)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        let words = [executable, "--socket", socket]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, &actions, &attr, argv, environ) == 0 else { return nil }
        return pid
    }

    /// A connection to the socket host at `socket` whose executable is `executable`, starting one when none is
    /// listening and waiting up to `timeout` for it (another client may start one at the same moment; the loser exits
    /// and both connect to the winner). Nil when none answers in time, or once `cancelled` says so.
    public static func connect(executable: String, socket: String, timeout: TimeInterval = 3,
                               cancelled: () -> Bool = { false }) -> Int32? {
        if let fd = try? HostSocket.connect(to: socket, expectedListener: executable) { return fd }
        let started = start(executable: executable, socket: socket)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            usleep(50_000)
            if cancelled() { return nil }
            if let fd = try? HostSocket.connect(to: socket, expectedListener: executable) {
                if let started { _ = waitpid(started, nil, WNOHANG) }
                return fd
            }
        }
        return nil
    }
}
