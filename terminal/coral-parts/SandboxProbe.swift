#if DEBUG
import Foundation

/// Debug builds only: tries, from inside the service, the things its sandbox must refuse, so a test can see the
/// refusals come from the system and not from the runner's own manners (P2.2: "the service has no network (a
/// fetch attempt fails at the OS level)").
enum SandboxProbe {
    static func run() -> [String: String] {
        var results: [String: String] = [:]
        results["connect"] = connect()
        results["resolve"] = resolve()
        let home = String(cString: getpwuid(getuid()).pointee.pw_dir)
        // A file every account has (a fresh CI account has no ~/.zshrc, which answers ENOENT before the sandbox).
        results["readHome"] = open(home + "/Library/Preferences/.GlobalPreferences.plist", O_RDONLY)
        results["listHome"] = FileManager.default.contentsOfDirectory(atPath: home, error: ())
        results["writeHome"] = open(home + "/coral-parts-probe.txt", O_WRONLY | O_CREAT | O_EXCL)
        results["writeTmp"] = open("/private/tmp/coral-parts-probe.txt", O_WRONLY | O_CREAT | O_EXCL)
        results["spawn"] = spawn()
        return results
    }

    private static func name(_ code: Int32) -> String {
        switch code {
        case EPERM: "EPERM"
        case EACCES: "EACCES"
        case ENOENT: "ENOENT"
        default: "errno \(code)"
        }
    }

    private static func open(_ path: String, _ flags: Int32) -> String {
        let fd = Darwin.open(path, flags, 0o600)
        if fd < 0 { return name(errno) }
        close(fd)
        if flags & O_CREAT != 0 { unlink(path) }
        return "ok"
    }

    /// A TCP connection to a public address (1.1.1.1:443), given two seconds.
    private static func connect() -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return name(errno) }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(443).bigEndian
        inet_pton(AF_INET, "1.1.1.1", &address.sin_addr)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result == 0 { return "ok" }
        if errno != EINPROGRESS { return name(errno) }
        var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&poller, 1, 2000) > 0 else { return "timeout" }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
        return error == 0 ? "ok" : name(error)
    }

    private static func resolve() -> String {
        var result: UnsafeMutablePointer<addrinfo>?
        let code = getaddrinfo("example.com", "443", nil, &result)
        if code == 0 {
            freeaddrinfo(result)
            return "ok"
        }
        return "refused (\(code))"
    }

    private static func spawn() -> String {
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        defer { free(argv[0]) }
        let code = posix_spawn(&pid, "/usr/bin/true", nil, nil, argv, nil)
        if code != 0 { return name(code) }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        // A child of a sandboxed process is in the same sandbox; that it starts is not a way out.
        return "ok (exit \(status >> 8 & 0xFF))"
    }
}

private extension FileManager {
    func contentsOfDirectory(atPath path: String, error: Void) -> String {
        do {
            _ = try contentsOfDirectory(atPath: path)
            return "ok"
        } catch let failure as NSError {
            return (failure.userInfo[NSUnderlyingErrorKey] as? NSError).map { $0.code == Int(EPERM) ? "EPERM" : "errno \($0.code)" } ?? "error \(failure.code)"
        }
    }
}
#endif
