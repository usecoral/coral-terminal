import Darwin
import Foundation
import os
import ServiceManagement
import TerminalKit

/// The app's side of coral-pty-host. Each window's surface reaches its session through a `HostFeed`; the app also ends
/// sessions and watches them. Two ways to the host:
/// - XPC, while the app's LaunchAgent (`HostAgent`) is enabled and its host answers: launchd starts the host on the
///   first message, both ends check each other's code signature, and the host hands over a socketpair that carries the
///   same frames.
/// - The Unix socket otherwise (not registered, turned off, Debug and tests, a host that doesn't answer or is
///   retiring): a window's feed starts the host; a close waits a moment for a host that is starting.
/// Each new window picks one (`feedRoute`, `pickRoute`) and keeps it: its feed, watch and close all go the same way.
enum PTYHostClient {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "pty-host-client")
    /// Closes and `retireWhenIdle`, in order.
    static let queue = DispatchQueue(label: "app.usecoral.Terminal.pty-host-client")
    /// What a new window waits for (the readiness check, the restore lookup): never behind a close,
    /// which may wait seconds for a starting socket host, or `retireWhenIdle`.
    static let routeQueue = DispatchQueue(label: "app.usecoral.Terminal.pty-host-route")

    /// Closes sent by `close` that haven't reached a host yet. Quitting sends them again, since the process may
    /// exit before the background queue gets to them, or they found no host.
    @MainActor private static var pending: Set<UUID> = []

    /// Set when a close found no host after the full wait, so the closes queued behind it don't wait again.
    private static let waitNote = OSAllocatedUnfairLock(initialState: HostWaitNote())

    /// Every copy of the app has its own socket, keyed by its bundle path: a host serves only its own bundle,
    /// so two copies (dev builds, a translocated copy and /Applications) must never meet at one path.
    static let socketPath = HostSocket.buildPath(bundlePath: Bundle.main.bundlePath)

    /// This bundle's coral-pty-host. A listener at `socketPath` that isn't it is treated as no host.
    static let hostExecutable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path

    /// How long a background close waits for a host that isn't listening yet. A window closed while the host
    /// is still starting must still bury its session, or the create its feed already sent starts a shell.
    /// Once per burst: closes queued behind one that waited in vain try once (`HostWaitNote`).
    static let hostStartWait: TimeInterval = 4

    // MARK: Route

    /// The agent this bundle carries. A Debug build's has its own label and Mach names (`.debug`, set at build time).
    static let agent = HostAgent(bundlePath: Bundle.main.bundlePath)

    /// The client of the agent's app name, checking the host against this bundle's coral-pty-host. Nil when the
    /// bundle has no agent or the requirement can't be built: then only the socket.
    static let xpc: HostXPCClient? = {
        guard let agent else { return nil }
        guard let requirement = CodeRequirement.forPeer(identifier: HostIdentity.hostID, path: hostExecutable) else {
            log.error("No valid code requirement for this bundle's coral-pty-host; using the socket")
            return nil
        }
        return HostXPCClient.machService(agent.appService, protocol: PTYHostAppAPI.self, hostRequirement: requirement)
    }()

    enum Route: Equatable, Sendable {
        case xpc, socket
    }

    /// The route each open window's session took, so its watch and closes go the same way. In memory only: nothing
    /// persists session ids yet (every window, at launch too, starts a new session), so a window restored with an
    /// existing id has no memory to read and `pickRoute` asks the socket host instead. A missing entry is the socket.
    @MainActor private static var routes: [UUID: Route] = [:]

    /// Sessions the agent's host handed to the socket host (T0.13). Watches read it off the main actor.
    static let movedToSocket = OSAllocatedUnfairLock(initialState: Set<UUID>())

    /// Some open window's session lives in the agent's host.
    @MainActor static var hasXPCRoutes: Bool { routes.values.contains(.xpc) }

    /// After the agent's host stopped (T0.13): the sessions it handed over (`kept`) live in the socket host now, and
    /// every other one it had has ended. Either way nothing goes through the agent for them any more.
    @MainActor
    static func agentHostStopped(kept: [UUID]) {
        // The next window asks the agent again instead of trusting an answer from before it stopped.
        readiness.withLock { $0.forget() }
        for (id, route) in routes where route == .xpc { routes[id] = .socket }
        movedToSocket.withLock { $0.formUnion(kept) }
    }

    /// Makes sure this bundle's socket host is listening (starting it when it isn't), waiting at most `timeout`: the
    /// agent's host hands its sessions to it (T0.13). False when none answers in time.
    nonisolated static func ensureSocketHost(timeout: TimeInterval = 3) -> Bool {
        guard let fd = HostLauncher.connect(executable: hostExecutable, socket: socketPath, timeout: timeout) else {
            log.error("The socket host didn't start for the hand-over")
            return false
        }
        Darwin.close(fd)
        return true
    }

    /// Whether the agent's host answered lately (`HostReadiness`).
    static let readiness = OSAllocatedUnfairLock(initialState: HostReadiness())

    /// How long a new window waits for each answer it needs before it takes the socket. A host that is up answers in
    /// well under a millisecond, and launchd starts one in a few.
    static let routeTimeout: TimeInterval = 1

    /// XPC while the agent is enabled (the user can turn it off under Login Items at any time). Never in gate builds:
    /// the engine gate measures the socket path, and its ad-hoc Release build shares the installed app's label.
    static var agentEnabled: Bool {
        #if CORAL_GATE
        return false
        #else
        guard let agent else { return false }
        return SMAppService.agent(plistName: agent.plistName).status == .enabled
        #endif
    }

    /// The route for a new window's feed (`HostFeed`), which opens its own stream: whether the agent's host answers. A
    /// host retiring after an update refuses the create, and the feed moves to the socket (`movedToSocket`).
    /// `restored`: the id is a session a host still runs (T0.5 reattach), whose route was `remember`ed.
    @MainActor
    static func feedRoute(for session: UUID, restored: Bool = false) -> Route {
        var route = Route.socket
        if agentEnabled, let xpc {
            let remembered = routes[session]
            route = routeQueue.sync {
                pickRoute(session: session, restored: restored, remembered: remembered, readiness: readiness,
                          socketLists: { socketHostLists($0) }, checkReady: { try checkAgentReady(xpc) })
            }
        }
        routes[session] = route
        if route == .xpc {
            HostStopLink.ensureRunning()
            AgentLink.startAgentHostIfNeeded()
        }
        return route
    }

    /// Records where a session found running at launch lives (T0.5 reattach), before its window opens it.
    @MainActor
    static func remember(_ session: UUID, route: Route) {
        routes[session] = route
    }

    /// The host `session` lives in, as far as this app knows (a missing entry is the socket).
    @MainActor
    static func route(of session: UUID) -> Route {
        routes[session] ?? .socket
    }

    /// A window whose session lives in the socket host now (handed over, or refused by a retiring agent host): its
    /// watch and closes go there from now on. From any thread.
    nonisolated static func moveToSocket(_ session: UUID) {
        movedToSocket.withLock { _ = $0.insert(session) }
        DispatchQueue.main.async { MainActor.assumeIsolated { if routes[session] == .xpc { routes[session] = .socket } } }
    }

    /// Picks a window's route, blocking until it knows (each step waits at most `routeTimeout`):
    /// - A restored session goes where it lives: the socket when that is the route remembered for it, or, with no
    ///   memory, when a socket host is listening and lists it (`socketLists`).
    /// - Otherwise XPC, once the host answered `checkReady` lately (`readiness`). A failed or late answer to `ready`
    ///   gives the socket for this window; a host retiring after an update refuses the feed's create instead.
    nonisolated static func pickRoute(session: UUID, restored: Bool, remembered: Route?,
                                      readiness: OSAllocatedUnfairLock<HostReadiness>,
                                      now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                                      socketLists: (UUID) -> Bool, checkReady: () throws -> Void) -> Route {
        if restored, remembered == .socket || (remembered == nil && socketLists(session)) { return .socket }
        // A restored session found in the agent's host (T0.5) stays there whatever the readiness says: on the socket,
        // its id would start a second shell.
        if restored && remembered == .xpc { return .xpc }
        return isReady(readiness: readiness, now: now, check: checkReady) ? .xpc : .socket
    }

    /// The cached verdict, else `check` now (`HostXPCClient.checkReady`, a `ready` round trip). A failure is logged
    /// once, until the host answers again.
    nonisolated static func isReady(readiness: OSAllocatedUnfairLock<HostReadiness>,
                                    now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                                    check: () throws -> Void) -> Bool {
        if let cached = readiness.withLock({ $0.cached(now: now) }) { return cached }
        var failure: Error?
        do { try check() } catch { failure = error }
        let ready = failure == nil
        let firstFailure = readiness.withLock { $0.record(ready: ready, now: now) }
        if let failure, firstFailure {
            log.error("The session host agent is enabled but its host doesn't answer (\(String(describing: failure), privacy: .public)); new windows use the socket")
        }
        return failure == nil
    }

    /// A `ready` round trip to the agent's host. Turned back on in Login Items after a switch-off, the agent reads as
    /// enabled but launchd hasn't loaded its job again, so nothing advertises the name (4099): registering once more
    /// loads it, and the check runs again. At most once per `HostReadiness.life`, so a job that won't load isn't asked
    /// for every window, and each later switch-off and back on gets its own reload.
    nonisolated static func checkAgentReady(_ xpc: HostXPCClient) throws {
        try retryingAfterReload { try xpc.checkReady(timeout: routeTimeout) }
    }

    /// Runs `call`, and once more after loading the agent again when nothing advertises its name (`reloadAgentOnce`).
    nonisolated static func retryingAfterReload(_ call: () throws -> Void) throws {
        do {
            try call()
        } catch HostXPCError.noHost(code: HostXPC.invalid) where reloadAgentOnce() {
            try call()
        }
    }

    /// When the agent was last registered again (`systemUptime`).
    private static let agentReloadedAt = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)

    /// Registers the enabled agent again so launchd loads its job (`checkAgentReady`). True when it did.
    nonisolated private static func reloadAgentOnce(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let due = agentReloadedAt.withLock { last in
            guard last.map({ now - $0 >= HostReadiness.life }) ?? true else { return false }
            last = now
            return true
        }
        guard let agent, due else { return false }
        let service = SMAppService.agent(plistName: agent.plistName)
        guard service.status == .enabled else { return false }
        do {
            try service.register()
            log.notice("The session host agent was enabled but not loaded; registered it again")
            return true
        } catch {
            log.error("Couldn't load the session host agent again: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Whether a socket host of this bundle is listening and has `session` (`HostConnection.list`, version 3, which
    /// only the app may ask). Never waits for a host to start.
    nonisolated static func socketHostLists(_ session: UUID, path: String = socketPath,
                                            hostExecutable: String = hostExecutable) -> Bool {
        do {
            let connection = try HostConnection.open(path: path, expectedListener: hostExecutable, timeout: routeTimeout,
                                                     version: FrameType.list.sinceVersion)
            defer { connection.close() }
            return try !connection.list(session, timeout: routeTimeout).isEmpty
        } catch {
            return false
        }
    }

    /// Every session the bundle's socket host runs; nil when none is listening (never starts one) or it didn't
    /// answer.
    nonisolated static func socketHostSessions(path: String = socketPath,
                                               hostExecutable: String = hostExecutable) -> [UUID]? {
        do {
            // Right after an update the socket host of the build before fails the signature check until it replaces
            // itself (`BinaryWatch`); without the wait a restore would find none of its sessions.
            return try waitingOutAnUpdate(wait: firstLaunchOfThisCopy ? updateWait : 0) {
                let connection = try HostConnection.open(path: path, expectedListener: hostExecutable,
                                                         timeout: routeTimeout, version: FrameType.list.sinceVersion)
                defer { connection.close() }
                return try connection.list(timeout: routeTimeout).map(\.id)
            }.0
        } catch {
            return nil
        }
    }

    /// Every session the agent's host runs, when the agent is enabled and its host answers; nil otherwise. Asking
    /// starts the host if launchd hasn't (it exits idle again when it has none).
    nonisolated static func agentHostSessions() -> [UUID]? {
        guard agentEnabled, let xpc else { return nil }
        do {
            let (ids, waited) = try waitingOutAnUpdate(wait: firstLaunchOfThisCopy ? updateWait : 0) {
                let connection = try xpc.openStream(version: FrameType.list.sinceVersion, timeout: routeTimeout)
                defer { connection.close() }
                return try connection.list(timeout: routeTimeout).map(\.id)
            }
            // The readiness check may have failed meanwhile, on the old build: new windows may take the host again.
            if waited { readiness.withLock { $0.forget() } }
            return ids
        } catch {
            return nil
        }
    }

    /// Each running session's own child (`SessionInfo.pid`), from the socket host and the agent's host when they
    /// answer, for what a tab's processes use (`ProcessUsage`, T1.5). Never starts the socket host (asking the agent's
    /// starts it, as `agentHostSessions` does) and never waits out an update.
    nonisolated static func sessionPIDs(path: String = socketPath, hostExecutable: String = hostExecutable)
        -> [UUID: Int32] {
        sessionInfos(path: path, hostExecutable: hostExecutable).mapValues(\.pid)
    }

    /// What `session` runs in its foreground, for ⌘W's ask while a command runs; nil when no host answers for it or
    /// it has none. Asks as `sessionPIDs` does.
    nonisolated static func foreground(of session: UUID, path: String = socketPath,
                                       hostExecutable: String = hostExecutable) -> ForegroundProcess? {
        sessionInfos(path: path, hostExecutable: hostExecutable)[session]?.foreground
    }

    /// Every running session, from the socket host and the agent's host when they answer.
    private nonisolated static func sessionInfos(path: String, hostExecutable: String) -> [UUID: SessionInfo] {
        var infos: [UUID: SessionInfo] = [:]
        if let connection = try? HostConnection.open(path: path, expectedListener: hostExecutable,
                                                     timeout: routeTimeout, version: FrameType.list.sinceVersion) {
            defer { connection.close() }
            for info in (try? connection.list(timeout: routeTimeout)) ?? [] { infos[info.id] = info }
        }
        if agentEnabled, let xpc, let connection = try? xpc.openStream(version: FrameType.list.sinceVersion,
                                                                      timeout: routeTimeout) {
            defer { connection.close() }
            for info in (try? connection.list(timeout: routeTimeout)) ?? [] { infos[info.id] = info }
        }
        return infos
    }

    /// When this process started, for waits that only make sense right after an update.
    nonisolated static let launchedAt = Date()

    /// How long the agent's host of the build before an update may take to replace itself (`isOutdatedHost`).
    static let updateWait: TimeInterval = 10

    /// Whether this copy of the app (its build and its executable's date, so a rebuilt dev build counts too) hasn't run
    /// before. Only then can the agent's host still be the old one, and only then is it waited for (`updateWait`, which
    /// holds up the launch): a host that wouldn't replace itself, and retires instead, costs one slow launch, not all.
    nonisolated static let firstLaunchOfThisCopy: Bool = {
        let key = "lastLaunchedCopy"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let modified = Bundle.main.executableURL
            .flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let copy = "\(build) \(modified?.timeIntervalSince1970 ?? 0)"
        let defaults = UserDefaults.standard
        defer { defaults.set(copy, forKey: key) }
        return defaults.string(forKey: key) != copy
    }()

    /// Right after an update a host still runs the old build until it notices and replaces itself in place
    /// (`BinaryWatch` in the host, a few seconds). Its code no longer matches its file, so it fails this app's code
    /// signature check until then: 4102 from the agent's, an unverified listener from the socket host.
    nonisolated static func isOutdatedHost(_ error: Error) -> Bool {
        if case .unverifiedListener = error as? SocketError { return true }
        return error as? HostXPCError == .noHost(code: HostXPC.requirementFailure)
    }

    /// Runs `call` again while it fails on an outdated host (`isOutdatedHost`), for up to `wait`; also says whether
    /// it had to wait.
    nonisolated static func waitingOutAnUpdate<T>(wait: TimeInterval = updateWait,
                                                  _ call: () throws -> T) throws -> (T, waited: Bool) {
        let deadline = Date().addingTimeInterval(wait)
        var waited = false
        while true {
            do {
                return (try call(), waited)
            } catch where isOutdatedHost(error) && Date() < deadline {
                waited = true
                usleep(200_000)
            }
        }
    }

    /// The user's locale as a `LANG` value for shells, as Ghostty does for an app launched without one (launchd gives
    /// the host none): `<language>_<REGION>.UTF-8` from macOS when this Mac has that locale, else `en_US.UTF-8`.
    static func shellLanguage(_ locale: Locale = .current) -> String {
        let fallback = "en_US.UTF-8"
        guard let language = locale.language.languageCode?.identifier, let region = locale.region?.identifier else {
            return fallback
        }
        let value = "\(language)_\(region).UTF-8"
        // LC_ALL_MASK itself doesn't reach Swift.
        let all = LC_COLLATE_MASK | LC_CTYPE_MASK | LC_MESSAGES_MASK | LC_MONETARY_MASK | LC_NUMERIC_MASK | LC_TIME_MASK
        guard OpenRequest.Create.isLocaleValue(value), let made = newlocale(all, value, nil) else { return fallback }
        freelocale(made)
        return value
    }

    // MARK: Agent

    /// Registers `agent` unless it is (report answer 6). `register()` shows macOS's "Background Items Added" notice
    /// the first time. `.requiresApproval` means the user turned it off under Login Items: shells then run under the
    /// app's socket host and end with it, until they turn it on (`SMAppService.openSystemSettingsLoginItems()`).
    /// Never unregisters: after an update the same plist and helper path stay registered.
    @MainActor
    @discardableResult
    static func ensureRegistered(_ agent: HostAgent) -> SMAppService.Status {
        let service = SMAppService.agent(plistName: agent.plistName)
        switch service.status {
        case .enabled:
            break
        case .requiresApproval:
            log.notice("The session host agent is turned off in Login Items; shells won't outlive the app")
        case .notRegistered, .notFound:
            do {
                try service.register()
                log.info("Registered the session host agent")
            } catch {
                log.error("Couldn't register the session host agent: \(String(describing: error), privacy: .public)")
            }
        @unknown default:
            log.notice("Unknown session host agent status \(service.status.rawValue)")
        }
        return service.status
    }

    /// At launch. Release registers the agent. Debug builds only with `-CoralTerminalRegisterHostAgent YES` (the live
    /// tests), so a dev build never adds a background item by itself, and remove it again with
    /// `-CoralTerminalUnregisterHostAgent YES`; gate builds never do. A host of another build still running from before
    /// an update is asked to retire once its sessions end (`PTYHostAppAPI.retireWhenIdle`).
    @MainActor
    static func prepareAgent() {
        guard let agent else { return log.error("This bundle carries no session host agent; using the socket") }
        #if DEBUG
        func asked(_ key: String) -> Bool { ["yes", "true", "1"].contains(LaunchArgument.string(key)?.lowercased() ?? "") }
        if asked("CoralTerminalUnregisterHostAgent") {
            do {
                try SMAppService.agent(plistName: agent.plistName).unregister()
                log.info("Unregistered the session host agent")
            } catch {
                log.error("Couldn't unregister the session host agent: \(String(describing: error), privacy: .public)")
            }
        } else if asked("CoralTerminalRegisterHostAgent") {
            ensureRegistered(agent)
        }
        #elseif !CORAL_GATE
        ensureRegistered(agent)
        #endif
        guard agentEnabled, let xpc else { return }
        // The first window then usually finds the verdict waiting.
        routeQueue.async { _ = isReady(readiness: readiness) { try checkAgentReady(xpc) } }
        // Only this bundle's app reaches its host (another copy is refused at connect), so this is only ever sent after
        // an in-place update.
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        queue.async {
            do {
                if try xpc.retireWhenIdle(appBuild: build) {
                    log.notice("The running session host is another build; it retires once idle")
                }
            } catch {
                log.notice("Couldn't reach the session host at launch: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Closing

    /// Ends `sessions` in the background, best effort.
    @MainActor
    static func close(_ sessions: [UUID]) {
        guard !sessions.isEmpty else { return }
        pending.formUnion(sessions)
        let (overXPC, overSocket) = split(sessions)
        queue.async {
            if !overSocket.isEmpty {
                let wait = waitNote.withLock { $0.wait(full: hostStartWait) }
                let outcome = closeNow(overSocket, timeout: 2, waitingForHost: wait)
                waitNote.withLock { $0.record(foundHost: outcome != .noHost, waited: wait) }
                if outcome == .sent { settled(overSocket) }
            }
            // launchd starts the host for the message, so there is nothing to wait for.
            if !overXPC.isEmpty, let xpc, closeNow(overXPC, timeout: 2, xpc: xpc) == .sent { settled(overXPC) }
        }
    }

    /// The most quit waits for the XPC closes, all of them together.
    static let quitXPCBound: TimeInterval = 1.5

    /// For quit: ends `sessions` and every close still pending before returning. The socket's go from here, waiting at
    /// most about `timeout` (no waiting for a host that isn't listening: quit must stay quick); the XPC ones run off
    /// the main thread meanwhile, in parallel, and whatever hasn't finished by `quitXPCBound` is dropped. The host's
    /// idle exit and its 10 minute tombstone already cover a close that never landed.
    @MainActor
    static func closeAllNow(_ sessions: [UUID], timeout: TimeInterval) {
        let all = pending.union(sessions)
        pending = []
        let (overXPC, overSocket) = split(Array(all))
        let deadline = DispatchTime.now() + quitXPCBound
        let xpcCloses = xpc.map { xpc in
            startClosing(overXPC) { closeNow([$0], timeout: quitXPCBound, xpc: xpc) }
        }
        closeNow(overSocket, timeout: timeout)
        if let xpcCloses, xpcCloses.wait(timeout: deadline) == .timedOut {
            log.notice("Quit didn't wait for every close through the agent")
        }
    }

    /// Runs `close` for each session (on a stream of its own), in parallel on a global queue. The group is done when
    /// all are.
    nonisolated static func startClosing(_ sessions: [UUID], close: @escaping @Sendable (UUID) -> Void) -> DispatchGroup {
        let group = DispatchGroup()
        for session in sessions {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { close(session) }
        }
        return group
    }

    @MainActor
    private static func split(_ sessions: [UUID]) -> (xpc: [UUID], socket: [UUID]) {
        (sessions.filter { routes[$0] == .xpc }, sessions.filter { routes[$0] != .xpc })
    }

    private static func settled(_ sessions: [UUID]) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                pending.subtract(sessions)
                for session in sessions { routes[session] = nil }
            }
        }
    }

    enum CloseOutcome {
        case sent
        /// Nothing (or nothing trusted) listens at the socket.
        case noHost
        case failed
    }

    /// Ends `sessions` before returning, waiting at most about `timeout` for the host's answers, plus up to
    /// `waitingForHost` for a socket host that isn't listening yet. With `xpc`, through the agent instead.
    @discardableResult
    nonisolated static func closeNow(_ sessions: [UUID], timeout: TimeInterval,
                                     waitingForHost: TimeInterval = 0, xpc: HostXPCClient? = nil) -> CloseOutcome {
        guard !sessions.isEmpty else { return .sent }
        do {
            let connection = try xpc.map { try $0.openStream(timeout: timeout) }
                ?? HostConnection.open(path: socketPath, expectedListener: hostExecutable,
                                       timeout: timeout, waitingForHost: waitingForHost)
            defer { connection.close() }
            // A host that stops reading must not hang quit: each send gets at most a second.
            var limit = timeval(seconds: min(timeout, 1))
            if setsockopt(connection.fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size)) != 0 {
                log.notice("Couldn't set a send timeout (\(errno))")
            }
            for session in sessions { try connection.send(.close(CloseRequest(session: session))) }
            return .sent
        } catch {
            log.notice("Couldn't close \(sessions.count) sessions: \(String(describing: error), privacy: .public)")
            return isNoHost(error) ? .noHost : .failed
        }
    }

    /// No host at the socket, or none reachable through the agent.
    nonisolated static func isNoHost(_ error: Error) -> Bool {
        if case .noHost? = error as? HostXPCError { return true }
        return HostSocket.isNoHost(error)
    }

}

/// Whether the agent's host answered a `ready` round trip lately: a window takes XPC only then. A verdict lasts
/// `life`; the first failure after the host last answered (or since launch) is the one to log.
struct HostReadiness {
    static let life: TimeInterval = 30

    private var verdict: (ready: Bool, at: TimeInterval)?
    private var failureLogged = false

    /// The last verdict, or nil when there is none younger than `life`.
    func cached(now: TimeInterval) -> Bool? {
        guard let verdict, now - verdict.at < Self.life, now >= verdict.at else { return nil }
        return verdict.ready
    }

    /// Records a check. True when it failed and no failure was logged since the host last answered.
    mutating func record(ready: Bool, now: TimeInterval) -> Bool {
        verdict = (ready, now)
        if ready {
            failureLogged = false
            return false
        }
        defer { failureLogged = true }
        return !failureLogged
    }

    /// Drops the verdict, so the next window checks again.
    mutating func forget() {
        verdict = nil
    }
}

extension PTYHostClient {
    /// Watches `session`'s password prompts through a connection of its own. `onChange` runs on the main actor for every
    /// change, and with false whenever the host is gone. It never starts a host: it waits quietly for the one the
    /// window's feed starts, and for the next one after a restart.
    @MainActor
    static func watch(session: UUID, onChange: @escaping @MainActor (Bool) -> Void) -> SessionWatch {
        if routes[session] == .xpc, let xpc { return SessionWatch(session: session, xpc: xpc, onChange: onChange) }
        return SessionWatch(session: session, socketPath: socketPath, hostExecutable: hostExecutable, onChange: onChange)
    }
}

/// One watch connection (`Message.watch`). Reconnects on its own until cancelled; reports only changes.
final class SessionWatch: @unchecked Sendable {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "pty-host-watch")
    /// Waits between tries while there's no host: quick at first (the window's feed is likely starting one), then calm.
    static let retryDelays: [TimeInterval] = [0.1, 0.25, 0.5, 1, 2]
    /// The wait after a host refused the watch (one too old to know it, say): it won't change its mind soon, and
    /// every window has a watch of its own.
    static let refusedDelay: TimeInterval = 30
    /// `watch` and `inputMode` came in version 2; a host older than that is refused at hello.
    static let protocolVersion = FrameType.watch.sinceVersion

    let session: UUID
    /// Opens a connection greeted at the given version: at the socket, or through the agent.
    private let open: @Sendable (Int) throws -> HostConnection
    private let onChange: @MainActor (Bool) -> Void
    // Everything below runs on `queue`, except `cancelled`, which the main actor reads before reporting.
    private let queue: DispatchQueue
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private var connection: HostConnection?
    private var source: DispatchSourceRead?
    /// Tries since the host last answered a watch. Only an answer resets it: a host that takes the connection and
    /// then drops it must not be tried at the quickest pace forever.
    private var failures = 0
    /// This connection's first `inputMode` has come.
    private var answered = false
    private var reported = false

    /// Watches through the socket host at `socketPath`, whose executable must be `hostExecutable`.
    convenience init(session: UUID, socketPath: String, hostExecutable: String,
                     onChange: @escaping @MainActor (Bool) -> Void) {
        self.init(session: session, onChange: onChange) { version in
            try HostConnection.open(path: socketPath, expectedListener: hostExecutable, timeout: 2, version: version)
        }
    }

    /// Watches through the agent. Unlike the socket, a try starts the host if none runs (launchd does, for any
    /// message); with no session it exits idle again, since a watch alone doesn't keep it.
    /// Once the agent's host hands the session to the socket host (T0.13), the next try goes there.
    convenience init(session: UUID, xpc: HostXPCClient, onChange: @escaping @MainActor (Bool) -> Void) {
        self.init(session: session, onChange: onChange) { version in
            if PTYHostClient.movedToSocket.withLock({ $0.contains(session) }) {
                return try HostConnection.open(path: PTYHostClient.socketPath,
                                               expectedListener: PTYHostClient.hostExecutable, timeout: 2, version: version)
            }
            return try xpc.openStream(version: version, timeout: 2)
        }
    }

    private init(session: UUID, onChange: @escaping @MainActor (Bool) -> Void,
                 open: @escaping @Sendable (Int) throws -> HostConnection) {
        self.session = session
        self.open = open
        self.onChange = onChange
        queue = DispatchQueue(label: "app.usecoral.Terminal.watch.\(session.uuidString)")
        queue.async { self.connect() }
    }

    /// Stops watching. No `onChange` runs after this returns on the main actor.
    func cancel() {
        cancelled.withLock { $0 = true }
        queue.async { self.drop() }
    }

    private var isCancelled: Bool { cancelled.withLock { $0 } }

    private func connect() {
        guard !isCancelled else { return }
        do {
            let connection = try open(Self.protocolVersion)
            try connection.send(.watch(WatchRequest(session: session)))
            HostSocket.setNonBlocking(connection.fd)
            let source = DispatchSource.makeReadSource(fileDescriptor: connection.fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readAvailable() }
            // The fd closes only once the source has let go of it.
            source.setCancelHandler { connection.close() }
            self.connection = connection
            self.source = source
            answered = false
            source.resume()
        } catch {
            if !PTYHostClient.isNoHost(error) {
                Self.log.notice("Watch couldn't connect: \(String(describing: error), privacy: .public)")
            }
            if case HostConnectionError.host = error { return retry(after: Self.refusedDelay) }
            retry()
        }
    }

    private func readAvailable() {
        guard let connection else { return }
        do {
            guard let messages = try connection.readMessages() else { return lost("host hung up") }
            for message in messages {
                switch message {
                case .inputMode(let password):
                    if !answered {
                        answered = true
                        failures = 0
                    }
                    report(password)
                case .error(let text): return lost(text, refused: true)
                default: break
                }
            }
        } catch {
            lost(String(describing: error))
        }
    }

    /// The host is gone (or refused): nothing is at a password prompt as far as this window knows.
    private func lost(_ why: String, refused: Bool = false) {
        Self.log.info("Watch lost its host: \(why, privacy: .public)")
        drop()
        report(false)
        retry(after: refused ? Self.refusedDelay : nil)
    }

    private func drop() {
        source?.cancel()
        source = nil
        connection = nil
    }

    /// Tries again after `delay`, or the next step of `retryDelays`.
    private func retry(after delay: TimeInterval? = nil) {
        guard !isCancelled else { return }
        let delay = delay ?? Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
        failures += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    private func report(_ password: Bool) {
        guard password != reported else { return }
        reported = password
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                guard !isCancelled else { return }
                onChange(password)
            }
        }
    }
}
