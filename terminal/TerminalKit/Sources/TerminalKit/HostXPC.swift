import Darwin
import Foundation
import Security

// The launchd XPC transport to coral-pty-host (T0.5). launchd owns the Mach name, both ends set a code requirement that libxpc checks
// against every message, and the host then hands the peer one end of a socketpair: everything after that is the same
// TerminalKit frames as on the Unix socket, from hello on.

/// The LaunchAgent the app registers with `SMAppService.agent(plistName:)`, read from the bundle's own copy of the
/// plist (`Contents/Library/LaunchAgents/<label>.plist`). Debug builds rewrite its label at build time (`.debug`) and
/// name the file after it, so the names come from the file, never from code, and neither the agent's status nor its
/// host is ever shared between a dev build and an installed app.
public struct HostAgent: Equatable, Sendable {
    /// The release label, which starts every build's label.
    public static let releaseLabel = "app.usecoral.Terminal.pty-host"

    public let label: String

    /// What `SMAppService.agent(plistName:)` takes.
    public var plistName: String { label + ".plist" }
    /// Only the app may reach this one (identifier `HostIdentity.appID`).
    public var appService: String { label + ".app" }

    public init(label: String) { self.label = label }

    /// The one agent `bundlePath` carries, or nil when there is none, more than one, or its plist has another label or
    /// doesn't advertise the app's name.
    public init?(bundlePath: String) {
        let dir = bundlePath + "/Contents/Library/LaunchAgents"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        let ours = names.filter { $0.hasPrefix(Self.releaseLabel) && $0.hasSuffix(".plist") }
        guard ours.count == 1, let plist = NSDictionary(contentsOfFile: dir + "/" + ours[0]) as? [String: Any] else {
            return nil
        }
        self.init(plist: plist)
        guard plistName == ours[0] else { return nil }
    }

    public init?(plist: [String: Any]) {
        guard let label = plist["Label"] as? String, label.hasPrefix(Self.releaseLabel),
              let services = plist["MachServices"] as? [String: Any] else { return nil }
        self.label = label
        guard services[appService] as? Bool == true else { return nil }
    }

    /// True when launchd started this process as the agent's job: launchd is the parent and set `XPC_SERVICE_NAME` to
    /// the label (`launchctl print` lists it in the job's environment). A host started any other way (by a window's
    /// feed, a test, by hand) serves the Unix socket. Faking it only makes a host that can't check in under the names.
    public func launchedThisProcess(environment: [String: String] = ProcessInfo.processInfo.environment,
                                    parent: pid_t = getppid()) -> Bool {
        parent == 1 && environment["XPC_SERVICE_NAME"] == label
    }
}

/// Who signs each end. Identifiers are children of the app's, which also ties the helpers to the app for TCC.
public enum HostIdentity {
    /// Coral's team (the release build passes DEVELOPMENT_TEAM=L5LZ6NU65K).
    public static let team = "L5LZ6NU65K"
    public static let appID = "app.usecoral.Terminal"
    public static let hostID = "app.usecoral.Terminal.pty-host"
    /// `coral-terminal`, the agent face (P8.12: held to it in a team-signed build, as the app is to `appID`).
    public static let faceID = "app.usecoral.Terminal.face"
}

/// Code requirements for the two ends (TN3127). A malformed string makes NSXPC raise an exception, so every string
/// goes through `validated` first and a bad one means "no XPC", never a crash.
public enum CodeRequirement {
    /// Signed by an Apple-issued certificate of `team` (Developer ID or Apple Development) with this identifier.
    public static func team(_ identifier: String, team: String = HostIdentity.team) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\""
    }

    /// Ad-hoc builds have no team, and any same-user program can sign itself ad-hoc with any identifier, so the
    /// identifier alone proves nothing. The cdhash of the peer's file in this same bundle does.
    public static func cdhash(_ hex: String, identifier: String) -> String {
        "identifier \"\(identifier)\" and cdhash H\"\(hex)\""
    }

    /// Nil when `text` parses as a code requirement, else why not.
    public static func parseError(_ text: String) -> String? {
        var requirement: SecRequirement?
        var error: Unmanaged<CFError>?
        let status = SecRequirementCreateWithStringAndErrors(text as CFString, [], &error, &requirement)
        if status == errSecSuccess, requirement != nil { return nil }
        return error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "OSStatus \(status)"
    }

    /// `text` if it parses, else nil.
    public static func validated(_ text: String) -> String? {
        parseError(text) == nil ? text : nil
    }

    /// The cdhash of the code at `path`, in hex (`kSecCodeInfoUnique`, what `cdhash H"..."` matches).
    public static func cdhash(ofFile path: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data, !unique.isEmpty else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    /// Whether this process carries a team's signature. Unsigned and ad-hoc both count as no team.
    public static func selfHasTeam() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return false }
        return ((info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String)?.isEmpty == false
    }

    /// What the peer signed as `identifier`, whose file is `path` in this bundle, must satisfy. A team-signed build
    /// asks for our team; an ad-hoc one (Debug, tests) pins the peer file's cdhash, read now. Nil when the cdhash can't
    /// be read or the string doesn't parse: the caller then doesn't use XPC.
    public static func forPeer(identifier: String, path: String, selfHasTeam: Bool = selfHasTeam()) -> String? {
        if selfHasTeam { return validated(team(identifier)) }
        guard let hex = cdhash(ofFile: path) else { return nil }
        return validated(cdhash(hex, identifier: identifier))
    }

    /// Whether the running process behind `token` (a socket peer's, `HostSocket.peerToken`) satisfies `requirement`.
    /// The audit token pins the pid's version, so a process that exits or execs in between fails instead of passing
    /// as whatever runs under that pid next.
    public static func peer(_ token: audit_token_t, satisfies requirement: String) -> Bool {
        var token = token
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code)
                == errSecSuccess, let code, let parsed = parsed(requirement) else { return false }
        return SecCodeCheckValidity(code, [], parsed) == errSecSuccess
    }

    /// Requirements parsed once each: a host checks one for every connection its socket accepts.
    private static let parsedRequirements = RequirementCache()

    private static func parsed(_ text: String) -> SecRequirement? {
        if let known = parsedRequirements.get(text) { return known }
        var made: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &made) == errSecSuccess, let made else { return nil }
        parsedRequirements.set(text, made)
        return made
    }

    /// A parsed requirement is an immutable CF object, safe to use from any thread once made.
    private final class RequirementCache: @unchecked Sendable {
        private let lock = NSLock()
        private var parsed: [String: SecRequirement] = [:]

        func get(_ text: String) -> SecRequirement? { lock.withLock { parsed[text] } }
        func set(_ text: String, _ requirement: SecRequirement) { lock.withLock { parsed[text] = requirement } }
    }
}

/// The one check both ends of a session hand-over (T0.13) make on each other before any fd moves: the peer runs
/// `hostExecutable` (this bundle's coral-pty-host, by real path) and its code satisfies the host's requirement
/// (`CodeRequirement.forPeer`: our team, or in an ad-hoc build that file's cdhash). A same-user program that isn't
/// this host, or this host's file re-signed by anyone else, fails: it would get every keystroke of every agent.
public enum HostPeer {
    /// Nil when the peer on `fd` is this bundle's host, else why not.
    public static func refusal(fd: Int32, hostExecutable: String) -> String? {
        SignedPeer.refusal(fd: fd, executable: hostExecutable, identifier: HostIdentity.hostID, name: "coral-pty-host")
    }
}

/// The socket's own peer check by code signature (T1.1), on top of the executable path `PeerPolicy` and
/// `HostSocket.connect` already require: the host checks the app, and every client checks the host.
/// Only in a build that carries our team's signature (`CodeRequirement.selfHasTeam`): there the peer must be signed by
/// the same team with its own identifier. An ad-hoc build (Debug, tests) keeps the path check alone, as before: an
/// ad-hoc signature proves nothing a same-user program couldn't make, and pinning the file's hash would cut a rebuilt
/// app off from the host of the build before it, which still runs its shells.
public enum SignedPeer {
    /// Whether this process carries our team's signature. Read once.
    public static let hasTeam = CodeRequirement.selfHasTeam()

    /// Nil when the peer on `fd` is the program at `executable` signed as `identifier` (any signature when `pinned` is
    /// false and this build has no team), else why not. `name` is for the reason.
    public static func refusal(fd: Int32, executable: String, identifier: String, name: String,
                               pinned: Bool = true, hasTeam: Bool = SignedPeer.hasTeam) -> String? {
        guard let token = HostSocket.peerToken(fd) else { return "no peer audit token" }
        guard let expected = HostSocket.realPath(executable),
              HostSocket.processPath(token: token) == expected else { return "not this bundle's \(name)" }
        guard pinned || hasTeam else { return nil }
        guard let requirement = CodeRequirement.forPeer(identifier: identifier, path: expected, selfHasTeam: hasTeam)
        else { return "no code requirement for \(name)" }
        guard CodeRequirement.peer(token, satisfies: requirement) else { return "its signature isn't this bundle's \(name)" }
        return nil
    }
}

/// The first call on every connection. It carries nothing: the client's code requirement is checked
/// on what comes back, not on what goes out (a peer that fails it still gets the message), so a client says nothing
/// that matters until the host has answered this.
@objc(CoralPTYHostPeer) public protocol PTYHostPeer {
    func ready(reply: @escaping @Sendable () -> Void)
}

/// What the app may ask the host. Reached only through `HostAgent.appService`.
@objc(CoralPTYHostAppAPI) public protocol PTYHostAppAPI: PTYHostPeer {
    /// One end of a new socketpair, served exactly like an accepted socket from the app: TerminalKit frames, from
    /// hello on. Nil and the reason when the host can't.
    func openStream(reply: @escaping @Sendable (FileHandle?, String?) -> Void)
    /// After an app update: if the host's build differs from `appBuild`, it keeps every session but exits through its
    /// idle exit as soon as none remains, even with clients connected, and takes no new session. True when it will.
    func retireWhenIdle(appBuild: String, reply: @escaping @Sendable (Bool) -> Void)
}

public enum HostXPC {
    /// NSCocoaErrorDomain codes an NSXPC call fails with.
    public static let interrupted = 4097 // NSXPCConnectionInterrupted: the host refused us or went away
    public static let invalid = 4099 // NSXPCConnectionInvalid: nothing advertises the name
    public static let requirementFailure = 4102 // NSXPCConnectionCodeSigningRequirementFailure: not our host

    /// What a retiring host (`PTYHostAppAPI.retireWhenIdle`) answers a create of a session it doesn't have. The
    /// window then opens on the socket.
    public static let updatingRefusal = "The session host is updating"

    /// A connected, close-on-exec stream pair that never raises SIGPIPE: `mine` stays with the host, `theirs` goes to
    /// the peer. Nothing on disk, so nothing to squat or race.
    public static func streamPair() -> (mine: Int32, theirs: Int32)? {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return nil }
        var on: Int32 = 1
        for fd in fds {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        return (fds[0], fds[1])
    }
}

public enum HostXPCError: Error, Equatable, CustomStringConvertible {
    /// Nothing advertises the name, or whatever holds it isn't our host (4099, 4102). Nothing was sent.
    case noHost(code: Int)
    /// The host refused this connection or went away (4097).
    case interrupted
    /// The host answered with a reason.
    case refused(String)
    case timedOut

    public var description: String {
        switch self {
        case .noHost(let code): "Coral Terminal's session host isn't reachable (XPC \(code))"
        case .interrupted: "Coral Terminal's session host closed the XPC connection"
        case .refused(let why): why
        case .timedOut: "Coral Terminal's session host didn't answer in time"
        }
    }

    static func from(_ error: Error) -> HostXPCError {
        let ns = error as NSError
        guard ns.domain == NSCocoaErrorDomain else { return .interrupted }
        switch ns.code {
        case HostXPC.interrupted: return .interrupted
        case HostXPC.invalid, HostXPC.requirementFailure: return .noHost(code: ns.code)
        default: return .interrupted
        }
    }
}

/// The app's client of the host's name (`HostAgent.appService`). One NSXPCConnection, made on
/// first use with the host's requirement set before anything is sent, and made again after it is invalidated. Before
/// its first request, and again after every interruption, it asks `PTYHostPeer.ready` and waits for the answer, so
/// only a host that passed the requirement ever sees a session id. Calls block their caller until the reply, an error
/// or the timeout; never call them on the main thread of a UI.
public final class HostXPCClient: @unchecked Sendable {
    private let makeConnection: @Sendable () -> NSXPCConnection
    private let interface: NSXPCInterface
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    /// `connection`, once its host answered `ready`. Cleared when it is interrupted: the next message reaches whatever
    /// holds the name then. (launchd keeps the name for our job while it is loaded, so that is our host again unless
    /// the job was unloaded in between.)
    private weak var verified: NSXPCConnection?

    /// `connect` makes the connection (`NSXPCConnection(machServiceName:)`, or a test's endpoint); this sets the
    /// interface and `hostRequirement`, then resumes it. Nil when the requirement doesn't parse (NSXPC would raise).
    public init?(protocol api: Protocol, hostRequirement: String, connect: @escaping @Sendable () -> NSXPCConnection) {
        guard CodeRequirement.parseError(hostRequirement) == nil else { return nil }
        interface = NSXPCInterface(with: api)
        makeConnection = {
            let connection = connect()
            connection.setCodeSigningRequirement(hostRequirement)
            return connection
        }
    }

    public static func machService(_ name: String, protocol api: Protocol, hostRequirement: String) -> HostXPCClient? {
        HostXPCClient(protocol: api, hostRequirement: hostRequirement) {
            NSXPCConnection(machServiceName: name, options: [])
        }
    }

    deinit { connection?.invalidate() }

    public func invalidate() {
        lock.withLock {
            connection?.invalidate()
            connection = nil
        }
    }

    private func current() -> NSXPCConnection {
        lock.withLock {
            if let connection { return connection }
            let made = makeConnection()
            made.remoteObjectInterface = interface
            // An invalidated connection never works again; an interrupted one reconnects on the next message.
            made.invalidationHandler = { [weak self, weak made] in
                guard let self else { return }
                self.lock.withLock { if self.connection === made { self.connection = nil } }
            }
            made.interruptionHandler = { [weak self, weak made] in
                guard let self else { return }
                self.lock.withLock { if self.verified === made { self.verified = nil } }
            }
            made.resume()
            connection = made
            return made
        }
    }

    /// The completion a call's body gets: call it with the reply exactly once.
    public typealias Reply<T> = @Sendable (Result<T, HostXPCError>) -> Void

    /// Calls the host through `body`, which gets the proxy and the `Reply`. The host has answered `ready` on this
    /// connection first. A value that arrives after the call gave up (a timeout, or an error that came first) goes to
    /// `discard`, so a late stream is closed instead of leaking.
    public func call<T: Sendable>(timeout: TimeInterval, discard: @escaping @Sendable (T) -> Void = { _ in },
                                  _ body: (AnyObject, @escaping Reply<T>) -> Void) throws -> T {
        try send(on: verifiedConnection(timeout: timeout), timeout: timeout, discard: discard, body)
    }

    /// One `ready` round trip now, even on a connection whose host answered before: the host is up (launchd starts
    /// it for this message) and passed the requirement. The app chooses XPC for a window only after one.
    public func checkReady(timeout: TimeInterval = 1) throws {
        try ready(on: current(), timeout: timeout)
    }

    private func verifiedConnection(timeout: TimeInterval) throws -> NSXPCConnection {
        let connection = current()
        if lock.withLock({ verified === connection }) { return connection }
        try ready(on: connection, timeout: timeout)
        return connection
    }

    private func ready(on connection: NSXPCConnection, timeout: TimeInterval) throws {
        let _: Bool = try send(on: connection, timeout: timeout) { proxy, done in
            guard let host = proxy as? PTYHostPeer else { return done(.failure(.refused("Wrong interface"))) }
            host.ready { done(.success(true)) }
        }
        lock.withLock { if self.connection === connection { verified = connection } }
    }

    private func send<T: Sendable>(on connection: NSXPCConnection, timeout: TimeInterval,
                                   discard: @escaping @Sendable (T) -> Void = { _ in },
                                   _ body: (AnyObject, @escaping Reply<T>) -> Void) throws -> T {
        let box = ReplyBox<T>(discard: discard)
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in box.set(.failure(HostXPCError.from(error))) }
        body(proxy as AnyObject) { box.set($0) }
        guard let result = box.wait(timeout: timeout) else { throw HostXPCError.timedOut }
        return try result.get()
    }

    /// The handed-over stream as a close-on-exec fd this caller owns (NSXPC's FileHandle closes its own on release).
    public static func takeStream(_ handle: FileHandle?, _ why: String?) -> Result<Int32, HostXPCError> {
        guard let handle else { return .failure(.refused(why ?? "The session host sent no stream")) }
        let fd = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { return .failure(.refused("Couldn't take the stream (\(errno))")) }
        return .success(fd)
    }

    /// A stream fd nobody waits for any more.
    public static let closeStream: @Sendable (Int32) -> Void = { fd in close(fd) }
}

/// The first of reply, error or timeout wins. A value that comes after that (a reply after the timeout, or after the
/// error handler) has no one to take it, so it goes to `discard`.
private final class ReplyBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private let discard: @Sendable (T) -> Void
    private var result: Result<T, HostXPCError>?
    /// The caller stopped waiting.
    private var abandoned = false

    init(discard: @escaping @Sendable (T) -> Void) {
        self.discard = discard
    }

    func set(_ value: Result<T, HostXPCError>) {
        let unwanted: T? = lock.withLock {
            guard result == nil, !abandoned else { return try? value.get() }
            result = value
            done.signal()
            return nil
        }
        if let unwanted { discard(unwanted) }
    }

    func wait(timeout: TimeInterval) -> Result<T, HostXPCError>? {
        if done.wait(timeout: .now() + timeout) == .success { return lock.withLock { result } }
        return lock.withLock {
            // One that landed between the timeout and here is still the caller's.
            if let result { return result }
            abandoned = true
            return nil
        }
    }
}

extension HostXPCClient {
    /// App: a fresh stream, greeted at `version` like `HostConnection.open`. An interrupted connection (the host
    /// exiting idle as this asked) is tried once more: launchd starts the host again for the next message.
    public func openStream(version: Int = TerminalKit.minimumVersion, timeout: TimeInterval = 2) throws -> HostConnection {
        try HostConnection.greet(fd: try openRawStream(timeout: timeout), version: version, timeout: timeout)
    }

    /// The stream `openStream` greets, not yet greeted: for a client that sends its hello along with its first frames
    /// and reads with its own loop (`HostFeed`, the ring path's window). The fd is the caller's to close.
    public func openRawStream(timeout: TimeInterval = 2) throws -> Int32 {
        var tries = 0
        while true {
            do {
                return try call(timeout: timeout, discard: Self.closeStream) { proxy, done in
                    guard let host = proxy as? PTYHostAppAPI else { return done(.failure(.refused("Wrong interface"))) }
                    host.openStream { handle, why in done(Self.takeStream(handle, why)) }
                }
            } catch HostXPCError.interrupted where tries == 0 {
                tries += 1
            }
        }
    }

    /// App: `PTYHostAppAPI.retireWhenIdle`.
    public func retireWhenIdle(appBuild: String, timeout: TimeInterval = 2) throws -> Bool {
        try call(timeout: timeout) { proxy, done in
            guard let host = proxy as? PTYHostAppAPI else { return done(.failure(.refused("Wrong interface"))) }
            host.retireWhenIdle(appBuild: appBuild) { done(.success($0)) }
        }
    }
}
