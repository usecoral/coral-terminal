import Darwin
import Foundation

/// Starts a mod's command with `posix_spawn` and no shell (docs/36 §7.3): the argv is handed to the program as it
/// is, so `;`, `|`, `$( )` and globs are only characters. The child is the leader of a new process group (so a stop
/// ends whatever it started), gets default signal handling and no signal mask, and inherits no descriptor of Coral's
/// but the three it is given (`POSIX_SPAWN_CLOEXEC_DEFAULT`).
enum CommandSpawn {
    struct Limits: Sendable {
        var seconds: Double = 30
        /// Output handed back; more ends the command.
        var outputBytes: Int = 1024 * 1024
        /// What is kept of stderr, for the reason a run failed.
        var errorBytes: Int = 16 * 1024
        /// Past `outputBytes`, keep the last part and let it run on (to its end or the time limit) rather than stop.
        var keepTail = false
        /// Set from elsewhere to stop the run within a poll (a quarter second): its yes was taken back.
        var cancel: Cancel?
    }

    /// A flag another thread sets to stop a run (`Limits.cancel`).
    final class Cancel: @unchecked Sendable {
        private let lock = NSLock()
        private var set = false
        func fire() { lock.withLock { set = true } }
        var fired: Bool { lock.withLock { set } }
    }

    struct Output: Sendable, Equatable {
        enum End: Sendable, Equatable {
            case exited(Int32)
            case signaled(Int32)
            case timedOut
            case tooLarge
            /// Stopped from outside (`Limits.cancel`).
            case cancelled
        }

        var end: End
        var stdout: Data
        var stderr: Data
        /// Only its last `outputBytes` were kept (`keepTail`).
        var cut = false
    }

    struct Child: Sendable {
        let pid: pid_t
        /// Our end of the child's stdin, or -1 when it reads /dev/null.
        let input: Int32
        let output: Int32
        /// -1 when stderr goes to `output` too.
        let errors: Int32
    }

    /// Starts `executable` with `argv` (argv[0] included) in `directory`. `stdin` nil gives it /dev/null.
    /// `mergeErrors` sends stderr into the output pipe (jobs).
    static func spawn(executable: String, argv: [String], directory: String, environment: [String: String],
                      stdin: Bool, mergeErrors: Bool = false) -> Child? {
        var pipes: [[Int32]] = []
        func makePipe() -> [Int32]? {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { return nil }
            pipes.append(fds)
            return fds
        }
        func closeAll() { for fds in pipes { close(fds[0]); close(fds[1]) } }
        let input = stdin ? makePipe() : nil
        guard !stdin || input != nil, let output = makePipe() else { closeAll(); return nil }
        let errors = mergeErrors ? nil : makePipe()
        guard mergeErrors || errors != nil else { closeAll(); return nil }
        // No end may reach any other child Coral starts meanwhile: ours, and the child's too (dup2 into 0, 1 and 2
        // clears the flag on the copies the child gets). macOS has no pipe2, so a fork on another thread between
        // pipe() and here could still take one: a short window, noted in docs/36 §12.4.
        for fds in pipes { for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) } }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let input {
            posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errors?[1] ?? output[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)
        var defaults = sigset_t()
        sigfillset(&defaults)
        sigdelset(&defaults, SIGKILL)
        sigdelset(&defaults, SIGSTOP)
        posix_spawnattr_setsigdefault(&attributes, &defaults)

        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = environment.sorted { $0.key < $1.key }.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer {
            cArgv.forEach { free($0) }
            cEnv.forEach { free($0) }
        }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable, &actions, &attributes, cArgv, cEnv)
        // The child's ends.
        if let input { close(input[0]) }
        close(output[1])
        if let errors { close(errors[1]) }
        guard status == 0 else {
            if let input { close(input[1]) }
            close(output[0])
            if let errors { close(errors[0]) }
            return nil
        }
        if let input {
            // A child that exits before reading must not take Coral down with SIGPIPE.
            _ = fcntl(input[1], F_SETNOSIGPIPE, 1)
            _ = fcntl(input[1], F_SETFL, fcntl(input[1], F_GETFL) | O_NONBLOCK)
        }
        return Child(pid: pid, input: input?[1] ?? -1, output: output[0], errors: errors?[0] ?? -1)
    }

    /// Runs to the end: writes `input`, reads stdout and stderr up to their caps, and stops the whole group at the
    /// deadline or when the output passes its cap. Always reaps the child and closes every descriptor. Blocks: call
    /// it off the main actor.
    static func run(executable: String, argv: [String], directory: String, environment: [String: String],
                    input: Data?, limits: Limits) -> Output? {
        guard let child = spawn(executable: executable, argv: argv, directory: directory, environment: environment,
                                stdin: input != nil) else { return nil }
        var stdout = Data(), stderr = Data()
        var cut = false
        var inputFD = child.input, outFD = child.output, errFD = child.errors
        var toWrite = input ?? Data()
        if inputFD >= 0, toWrite.isEmpty { close(inputFD); inputFD = -1 }
        let deadline = Date().addingTimeInterval(limits.seconds)
        var end: Output.End?
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        while outFD >= 0 || errFD >= 0 {
            let now = Date()
            guard now < deadline else { end = .timedOut; break }
            if limits.cancel?.fired == true { end = .cancelled; break }
            var fds: [pollfd] = []
            if outFD >= 0 { fds.append(pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)) }
            if errFD >= 0 { fds.append(pollfd(fd: errFD, events: Int16(POLLIN), revents: 0)) }
            if inputFD >= 0 { fds.append(pollfd(fd: inputFD, events: Int16(POLLOUT), revents: 0)) }
            let wait = Int32(max(1, min(250, deadline.timeIntervalSince(now) * 1000)))
            let ready = poll(&fds, nfds_t(fds.count), wait)
            if ready < 0, errno == EINTR { continue }
            if ready < 0 { break }
            if ready == 0 { continue }
            for entry in fds where entry.revents != 0 {
                if entry.fd == inputFD {
                    let written = toWrite.withUnsafeBytes { write(inputFD, $0.baseAddress, $0.count) }
                    if written > 0 { toWrite.removeFirst(written) }
                    if (written < 0 && errno != EAGAIN && errno != EINTR) || toWrite.isEmpty {
                        close(inputFD)
                        inputFD = -1
                    }
                    continue
                }
                let count = read(entry.fd, &chunk, chunk.count)
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                if count <= 0 {
                    close(entry.fd)
                    if entry.fd == outFD { outFD = -1 } else { errFD = -1 }
                    continue
                }
                if entry.fd == outFD {
                    stdout.append(contentsOf: chunk[0..<count])
                    if stdout.count > limits.outputBytes {
                        if limits.keepTail {
                            // Trimmed in steps, so a long log costs at most twice the cap in memory.
                            if stdout.count > limits.outputBytes * 2 { stdout = Data(stdout.suffix(limits.outputBytes)) }
                            cut = true
                        } else {
                            end = .tooLarge
                        }
                    }
                } else if stderr.count < limits.errorBytes {
                    stderr.append(contentsOf: chunk[0..<min(count, limits.errorBytes - stderr.count)])
                }
            }
            if end != nil { break }
        }
        for fd in [inputFD, outFD, errFD] where fd >= 0 { close(fd) }
        if end != nil {
            stop(child.pid, grace: 0.5)
            if end == .tooLarge { stdout = Data(stdout.prefix(limits.outputBytes)) } else { stdout = Data(stdout.suffix(limits.outputBytes)) }
            return Output(end: end!, stdout: stdout, stderr: stderr, cut: cut)
        }
        // Both pipes ended; the leader may still run (it closed them, or a child of its holds them).
        let left = max(0, deadline.timeIntervalSinceNow)
        if !exited(child.pid, within: left) {
            stop(child.pid, grace: 0.5)
            return Output(end: .timedOut, stdout: Data(stdout.suffix(limits.outputBytes)), stderr: stderr, cut: cut)
        }
        // Whatever it left behind in its group goes with it, before the leader is reaped and its group id freed.
        killpg(child.pid, SIGKILL)
        let status = reap(child.pid)
        return Output(end: status, stdout: Data(stdout.suffix(limits.outputBytes)), stderr: stderr, cut: cut)
    }

    /// SIGTERM to the group and every descendant, then SIGKILL after `grace` seconds, then reaps the leader. The
    /// leader is reaped last, so its group id can't be reused by another process while signals go out. Descendants
    /// that left the group (`setsid`) are found by parent while the leader lives, and signalled only while each is
    /// still the process found (same start time).
    static func stop(_ pid: pid_t, grace: Double) {
        let family = descendants(of: pid)
        if !exited(pid, within: 0) {
            killpg(pid, SIGTERM)
            signal(family, SIGTERM)
            _ = exited(pid, within: grace)
        }
        killpg(pid, SIGKILL)
        signal(family + descendants(of: pid), SIGKILL)
        _ = reap(pid)
    }

    struct Descendant: Equatable, Sendable {
        let pid: pid_t
        /// When it started, to tell it from a later process given the same pid.
        let start: UInt64
    }

    /// Every process below `pid`, children first.
    static func descendants(of pid: pid_t) -> [Descendant] {
        var found: [Descendant] = []
        var queue = [pid]
        while let parent = queue.popLast(), found.count < 4096 {
            for child in ProcessUsage.children(of: parent) {
                guard let start = startTime(child) else { continue }
                found.append(Descendant(pid: child, start: start))
                queue.append(child)
            }
        }
        return found
    }

    static func startTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    static func signal(_ family: [Descendant], _ signal: Int32) {
        for member in family where startTime(member.pid) == member.start { kill(member.pid, signal) }
    }

    @discardableResult
    static func reap(_ pid: pid_t) -> Output.End {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        // WIFEXITED / WEXITSTATUS / WTERMSIG, which Swift doesn't import.
        if status & 0x7F == 0 { return .exited((status >> 8) & 0xFF) }
        return .signaled(status & 0x7F)
    }

    /// Whether the process ended within `seconds`. It stays unreaped.
    static func exited(_ pid: pid_t, within seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while true {
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { return true }
            if Date() >= end { return false }
            usleep(10_000)
        }
    }
}
