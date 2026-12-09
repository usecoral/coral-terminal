import Darwin
import Foundation

/// The peer may use the host when it is this bundle's app, and not inside one of the host's sessions: a script there
/// could exec the app binary itself. A script, another terminal or another copy of the app fails. That is the Unix
/// socket's rule (with the agent face and another copy of this host, each held to what it may do); over XPC the
/// listener's code requirement takes the place of the path check and `xpcVerdict` keeps the rest.
///
/// Kept free of TerminalKit so the tests can compile it in on its own.
struct PeerPolicy {
    /// How far up the "not inside a session" walk goes: sessions can nest shells, agents and scripts deeply.
    static let maxAncestors = 64

    /// Real paths, so a symlinked or relative launch can't pass for the bundle.
    let appPath: String
    /// The bundle's `coral-terminal` (the read-only agent face), when the bundle has one.
    var facePath: String? = nil
    /// The pid every session descends from. Tests pass another one.
    var hostPID: pid_t = getpid()
    /// This host's own real path: another copy of it may hand sessions over (T0.13, `Verdict.host`).
    var hostPath: String? = nil
    /// The app's signing identifier: the release one, or a tagged dev build's own (T0.11, `DevBuild.appID`). Spelled
    /// out because this file stays free of TerminalKit; `PeerPolicyTests` holds it to `HostIdentity.appID`.
    var appID = "app.usecoral.Terminal"

    /// The bundle this host runs from (`<bundle>/Contents/Helpers/coral-pty-host`), or nil outside an app bundle.
    static func forThisHost() -> PeerPolicy? {
        processPath(getpid()).flatMap(forHost(at:))
    }

    /// The bundle around the host binary at `own`, a real path, or nil when it isn't laid out as one (`forThisHost`).
    static func forHost(at own: String) -> PeerPolicy? {
        let helpers = (own as NSString).deletingLastPathComponent
        let contents = (helpers as NSString).deletingLastPathComponent
        let bundle = (contents as NSString).deletingLastPathComponent
        guard (helpers as NSString).lastPathComponent == "Helpers",
              (contents as NSString).lastPathComponent == "Contents",
              bundle.hasSuffix(".app") else { return nil }
        let macOS = contents + "/MacOS"
        var name = NSDictionary(contentsOfFile: contents + "/Info.plist")?["CFBundleExecutable"] as? String
        if name?.isEmpty ?? true, let files = try? FileManager.default.contentsOfDirectory(atPath: macOS), files.count == 1 {
            name = files[0]
        }
        guard let name, !name.isEmpty, !name.contains("/"),
              let app = realPath(macOS + "/" + name) else { return nil }
        return PeerPolicy(appPath: app, facePath: realPath(helpers + "/coral-terminal"), hostPath: own)
    }

    enum Verdict: Equatable {
        case allowed
        /// The agent face: read only, and the one peer allowed inside a session (agents there are who reads it).
        case face
        /// Another copy of this host, handing its sessions over (T0.13). It may only send adopts, and only once the
        /// caller has checked its code signature too (`HostPeer`).
        case host
        case rejected(why: String)
    }

    /// Checks the process on the other end of `fd`, a freshly accepted connection. Nothing has been read yet.
    func check(_ fd: Int32) -> (pid: pid_t, path: String?, verdict: Verdict) {
        guard let token = Self.peerToken(fd) else { return (0, nil, .rejected(why: "no peer audit token")) }
        let pid = Self.pid(of: token)
        let path = Self.processPath(token: token)
        return (pid, path, verdict(pid: pid, path: path))
    }

    /// The path comes from the peer's audit token (`processPath(token:)`), so it can't name a program the pid
    /// exec'd, or a process that reused the pid, after the token was taken.
    func verdict(pid: pid_t, path: String?) -> Verdict {
        guard let path else { return .rejected(why: "no executable path (gone, or exec'd since it connected)") }
        if let facePath, path == facePath {
            // Release too (P8.12): the face may ask to share, which only puts Coral's sheet up for the person. Reading
            // every session's state stays refused in Release until it is a setting the user turns on (`Host.handle`).
            return .face
        }
        if let hostPath, path == hostPath {
            // The agent's host is started by launchd; nothing in a session may pose as one.
            guard let ancestors = Self.ancestors(of: pid) else { return .rejected(why: "ancestry not complete") }
            if ancestors.contains(hostPID) || pid == hostPID { return .rejected(why: "runs inside a session") }
            return .host
        }
        guard path == appPath else { return .rejected(why: "not Coral Terminal") }
        // A walk that stops short (a parent gone mid-walk, or a chain past the cap) can't show the rule holds.
        guard let ancestors = Self.ancestors(of: pid) else { return .rejected(why: "ancestry not complete") }
        // Everything a session runs descends from the host, whatever started the host. Something that
        // double-forks away from its session isn't caught here; T1.1's checks don't catch it either.
        if ancestors.contains(hostPID) { return .rejected(why: "runs inside a session") }
        return .allowed
    }

    /// The XPC listener's rule. Its code requirement already proved which program the peer runs (and libxpc checks
    /// every later message), and the listener which copy (`HostXPCService`), so what is left is the socket's other
    /// rule: nothing inside a session (`runsInsideSession`), and a walk that reaches launchd.
    static func xpcVerdict(ancestors: [pid_t]?, hostPID: pid_t, hostPaths: Set<String>,
                           path: (pid_t) -> String?) -> Verdict {
        guard let ancestors else { return .rejected(why: "ancestry not complete") }
        if runsInsideSession(ancestors: ancestors, hostPID: hostPID, hostPaths: hostPaths, path: path) {
            return .rejected(why: "runs inside a session")
        }
        return .allowed
    }

    /// Whether `ancestors` (nearest first) include this host, or any coral-pty-host of this bundle: `hostPaths` holds
    /// this host's own real path and the bundle's `Contents/Helpers/coral-pty-host`, and `path` gives an ancestor's
    /// real executable path (`processPath`). Under launchd a socket host of the same bundle can run beside the XPC one
    /// (a window opened on the socket, a fallback), and its sessions must not reach this one either.
    static func runsInsideSession(ancestors: [pid_t], hostPID: pid_t, hostPaths: Set<String>,
                                  path: (pid_t) -> String?) -> Bool {
        if ancestors.contains(hostPID) { return true }
        guard !hostPaths.isEmpty else { return false }
        return ancestors.contains { path($0).map(hostPaths.contains) ?? false }
    }

    /// Parents of `pid`, nearest first, up to launchd (not included). Nil unless the walk reaches launchd within
    /// `limit` parents.
    static func ancestors(of pid: pid_t, limit: Int = maxAncestors) -> [pid_t]? {
        var chain: [pid_t] = []
        var current = pid
        while let parent = parentPID(current) {
            if parent == 1 { return chain }
            guard parent > 1, parent != current, chain.count < limit else { return nil }
            chain.append(parent)
            current = parent
        }
        return nil
    }

    static func peerToken(_ fd: Int32) -> audit_token_t? {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return nil }
        return token
    }

    /// Slot 5 is the pid (what audit_token_to_pid reads; libbsm isn't linked).
    static func pid(of token: audit_token_t) -> pid_t {
        pid_t(bitPattern: token.val.5)
    }

    /// The real path of the executable the token names. Fails once that process has exited or exec'd: the
    /// token carries the pid's version, which exec bumps (checked on macOS 26). LOCAL_PEERTOKEN itself
    /// describes the peer as it is when asked, so a peer that exec'd before the host asked still shows up as
    /// the new program; this only closes the gap between taking the token and reading the path.
    static func processPath(token: audit_token_t) -> String? {
        var token = token
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath_audittoken(&token, &buf, UInt32(buf.count)) > 0 else { return nil }
        return buf.withUnsafeBufferPointer { realPath(String(cString: $0.baseAddress!)) }
    }

    /// The real path of `pid`'s executable. Works for root-owned processes such as login(1). Only for
    /// ancestors, which T1.1 moves to audit tokens too.
    static func processPath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return buf.withUnsafeBufferPointer { realPath(String(cString: $0.baseAddress!)) }
    }

    /// The parent of `pid`. sysctl, not PROC_PIDTBSDINFO: that one fails with EPERM for login(1), which is
    /// setuid root, while KERN_PROC_PID answers for any pid.
    static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.stride else { return nil }
        return info.kp_eproc.e_ppid
    }

    static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}
