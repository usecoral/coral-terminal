import Darwin
import Foundation
import os
// The tests compile this file in next to TerminalKit's sources, which they then have without an import.
#if !TERMINALKIT_COMPILED_IN
import TerminalKit
#endif

/// The host's side of the launchd XPC transport (T0.5): the app's Mach name, with the app's code requirement set before
/// the listener resumes, so a peer that fails it never reaches `listener(_:shouldAcceptNewConnection:)` and libxpc keeps
/// checking every later message. An accepted peer must also be this bundle's copy of the app (`Paths.app`, the socket's
/// rule) and pass `PeerPolicy.xpcVerdict` (nothing inside a session). Every stream it hands out is one end of a
/// socketpair; the other end goes to `serve`, which runs it like an accepted socket, so every TerminalKit frame and rule
/// stays as is.
///
/// Calls arrive on XPC's queues; `serve` and `retire` are called there too and must do their own hopping. Every call counts as in flight until it has replied, so the idle exit (`beginExit`) never cuts one off.
final class HostXPCService: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "pty-host-xpc")

    /// A stream for the host to serve: `fd` is its end, `pid` the app's.
    struct Stream: Sendable {
        let fd: Int32
        let pid: pid_t
    }

    enum ListenError: Error, CustomStringConvertible {
        case badRequirement(String, why: String)

        var description: String {
            switch self {
            case .badRequirement(let text, let why): "Malformed code requirement \(text.debugDescription): \(why)"
            }
        }
    }

    /// Real paths of this bundle's programs and of this host (`PeerPolicy.runsInsideSession`).
    struct Paths: Sendable {
        /// `<bundle>/Contents/MacOS/<app>`: the only program accepted.
        let app: String
        /// This host's own executable and the bundle's `Contents/Helpers/coral-pty-host`.
        let hosts: Set<String>
    }

    private let hostPID: pid_t
    /// This host's build (the bundle's CFBundleVersion when it started), for `retireWhenIdle`.
    private let hostBuild: String?
    private let paths: Paths
    private let ancestors: @Sendable (pid_t) -> [pid_t]?
    private let processPath: @Sendable (pid_t) -> String?
    private let serve: @Sendable (Stream) -> Void
    private let retire: @Sendable () -> Void
    private let lock = NSLock()
    private var listeners: [NSXPCListener] = []
    /// Calls being handled (`enter`, `leave`).
    private var inFlight = 0
    /// Set by `beginExit`: the host is exiting, and a call that comes now gets no reply. The exit interrupts its
    /// connection, and the caller tries again on the host launchd starts for that try.
    private var exiting = false

    /// `serve` must take the stream before it returns, so the host knows the client before the peer has its end.
    init(hostPID: pid_t = getpid(), hostBuild: String?, paths: Paths,
         ancestors: @escaping @Sendable (pid_t) -> [pid_t]? = { PeerPolicy.ancestors(of: $0) },
         processPath: @escaping @Sendable (pid_t) -> String? = { PeerPolicy.processPath($0) },
         serve: @escaping @Sendable (Stream) -> Void, retire: @escaping @Sendable () -> Void) {
        self.hostPID = hostPID
        self.hostBuild = hostBuild
        self.paths = paths
        self.ancestors = ancestors
        self.processPath = processPath
        self.serve = serve
        self.retire = retire
    }

    /// Serves `listener` (a Mach-service listener, or an anonymous one in the tests) for the app only. A requirement
    /// that doesn't parse throws before anything is set: NSXPC would raise an exception on it.
    func listen(_ listener: NSXPCListener, requirement: String) throws {
        if let why = CodeRequirement.parseError(requirement) { throw ListenError.badRequirement(requirement, why: why) }
        listener.setConnectionCodeSigningRequirement(requirement)
        lock.withLock { listeners.append(listener) }
        listener.delegate = self
        listener.resume()
    }

    func invalidate() {
        let all = lock.withLock {
            defer { listeners = [] }
            return listeners
        }
        all.forEach { $0.invalidate() }
    }

    // MARK: Idle exit

    /// The listeners stop taking new connections (calls on ones already open still arrive, and count as in flight).
    func suspendListeners() {
        lock.withLock { listeners }.forEach { $0.suspend() }
    }

    func resumeListeners() {
        lock.withLock { listeners }.forEach { $0.resume() }
    }

    /// At the idle exit, with the listeners suspended: true when no call is in flight (a stream whose `serve` waits for
    /// the main queue, say); from then on no call is answered. False changes nothing.
    func beginExit() -> Bool {
        lock.withLock {
            guard inFlight == 0 else { return false }
            exiting = true
            return true
        }
    }

    /// Before handling a call: false once the host is exiting (the caller then never replies).
    fileprivate func enter() -> Bool {
        lock.withLock {
            guard !exiting else { return false }
            inFlight += 1
            return true
        }
    }

    fileprivate func leave() {
        lock.withLock { inFlight -= 1 }
    }

    // MARK: Peers

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard lock.withLock({ listeners.contains { $0 === listener } }) else { return false }
        let pid = connection.processIdentifier
        // The requirement proved the code; this picks the copy: another copy of the app (same label, another bundle)
        // is refused here and keeps to its own socket host. By pid (NSXPCConnection has no public audit token): a
        // peer that exec'd since connecting runs other code, which the requirement refuses on its next message.
        let path = processPath(pid)
        guard path == paths.app else {
            Self.log.error("Refused XPC pid \(pid): not this bundle's copy of the app (\(path ?? "unknown", privacy: .public))")
            return false
        }
        let verdict = PeerPolicy.xpcVerdict(ancestors: ancestors(pid), hostPID: hostPID, hostPaths: paths.hosts,
                                            path: processPath)
        if case .rejected(let why) = verdict {
            Self.log.error("Refused XPC pid \(pid): \(why, privacy: .public)")
            return false
        }
        connection.exportedInterface = NSXPCInterface(with: PTYHostAppAPI.self)
        connection.exportedObject = AppSide(service: self, pid: pid)
        Self.log.info("XPC app connection from pid \(pid)")
        connection.resume()
        return true
    }

    // MARK: Requests

    fileprivate func openStream(for pid: pid_t) -> (handle: FileHandle?, why: String?) {
        guard let pair = HostXPC.streamPair() else { return (nil, "Couldn't make a stream (\(errno))") }
        serve(Stream(fd: pair.mine, pid: pid))
        // NSXPC sends a copy of the fd with the reply; this one closes when the handle goes.
        return (FileHandle(fileDescriptor: pair.theirs, closeOnDealloc: true), nil)
    }

    fileprivate func retireWhenIdle(appBuild: String) -> Bool {
        guard appBuild != hostBuild else { return false }
        Self.log.notice("App build \(appBuild, privacy: .public) differs from this host's \(self.hostBuild ?? "unknown", privacy: .public); retiring once idle")
        retire()
        return true
    }
}

private final class AppSide: NSObject, PTYHostAppAPI {
    private weak var service: HostXPCService?
    private let pid: pid_t

    init(service: HostXPCService, pid: pid_t) {
        self.service = service
        self.pid = pid
    }

    func ready(reply: @escaping @Sendable () -> Void) { reply() }

    func openStream(reply: @escaping @Sendable (FileHandle?, String?) -> Void) {
        guard let service else { return reply(nil, "The session host is stopping") }
        guard service.enter() else { return }
        defer { service.leave() }
        let stream = service.openStream(for: pid)
        reply(stream.handle, stream.why)
    }

    func retireWhenIdle(appBuild: String, reply: @escaping @Sendable (Bool) -> Void) {
        guard let service else { return reply(false) }
        guard service.enter() else { return }
        defer { service.leave() }
        reply(service.retireWhenIdle(appBuild: appBuild))
    }
}
