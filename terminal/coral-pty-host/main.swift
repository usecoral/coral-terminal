import Darwin
import Foundation
import TerminalKit

// Owns every PTY so shells outlive the app's windows and the app itself. Started by launchd as the app's
// SMAppService agent, it serves the agent's Mach name (XPC); started any other way (by a window's feed when the
// agent isn't registered, by a test, by hand) it serves the Unix socket at --socket.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("coral-pty-host: \(message)\n".utf8))
    log.error("\(message, privacy: .public)")
    exit(1)
}

var socketPath = HostSocket.defaultPath()
var socketGiven = false
var idleExit: TimeInterval = 30
/// L6: the state the image before this one left (`ExecHandOff`), read before anything else can open an fd.
var resumeState: ExecHandOff.Sealed?
#if DEBUG
var execOnUSR1 = false
var usr1Source: DispatchSourceSignal?
var idleGate: String?
var modeCheckLog: String?
var noPeerIsApp = false
var commandNeedsXPC = false
var servedFD: Int32?
var hookAnySession = false
var retiringAtStart = false
var retireAfter: TimeInterval?
var handOverTo: String?
var stopWindow: TimeInterval?
var faceSocket = false
#else
let idleGate: String? = nil
#endif
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    switch arg {
    case "--socket":
        guard let value = args.popFirst() else { fail("--socket needs a path") }
        socketPath = value
        socketGiven = true
    case "--idle-exit":
        guard let value = args.popFirst().flatMap(TimeInterval.init), value >= 0 else {
            fail("--idle-exit needs a number of seconds")
        }
        idleExit = value
    case ExecHandOff.versionArgument:
        print(ExecHandOff.version)
        exit(0)
    case ExecSeal.checkArgument:
        // T8.2: the image before an exec asks the new binary whether it reads the same seal key (`ExecSeal`).
        guard let service = args.popFirst(), let key = ExecSeal.key(service: service, create: false) else { exit(1) }
        print(ExecSeal.fingerprint(key))
        exit(0)
    case ExecHandOff.argument:
        guard let fd = args.popFirst().flatMap(Int32.init), fd > STDERR_FILENO else {
            fail("\(ExecHandOff.argument) needs an fd")
        }
        do {
            resumeState = try ExecHandOff.read(fd: fd)
        } catch {
            // The PTYs it names are open in this process with nothing to read them: ending it closes them, so their
            // shells end as on a host restart instead of running on where no window can reach them.
            fail("Couldn't read the exec state: \(error)")
        }
    #if DEBUG
    case "--test-exec-on-usr1":
        // L6: SIGUSR1 stands for an app of another build asking (`Host.upgradeInPlace`).
        execOnUSR1 = true
    case "--test-idle-gate":
        guard let value = args.popFirst() else { fail("--test-idle-gate needs a path") }
        idleGate = value
    case "--test-hold-drain":
        Session.holdsDrain = true
    case "--test-hook-any-session":
        hookAnySession = true
    case "--test-mode-check-log":
        guard let value = args.popFirst() else { fail("--test-mode-check-log needs a path") }
        modeCheckLog = value
    case "--test-face-socket":
        // P8.12: a socket host also serves the face socket the launchd agent's host serves, so a test can reach it.
        faceSocket = true
    case "--test-no-app":
        noPeerIsApp = true
    case "--test-command-xpc-only":
        commandNeedsXPC = true
    case "--test-serve-fd":
        // A connected socket the test made, served as if the XPC listener had handed it over to the app (hello timeout
        // too). Only the process that started this host has the other end.
        guard let value = args.popFirst().flatMap(Int32.init), value > STDERR_FILENO else {
            fail("--test-serve-fd needs an fd")
        }
        servedFD = value
    case "--test-hand-over-to":
        // T0.13: a socket host that, told to stop, asks its stop followers and hands its sessions to the socket host
        // at this path, as the agent's host does with the bundle's own.
        guard let value = args.popFirst() else { fail("--test-hand-over-to needs a path") }
        handOverTo = value
    case "--test-stop-window":
        guard let value = args.popFirst().flatMap(TimeInterval.init), value > 0 else {
            fail("--test-stop-window needs a number of seconds")
        }
        stopWindow = value
    case "--test-retiring":
        // As if an app of another build had asked (`Host.retireWhenIdle`), so a test can see what retiring keeps.
        retiringAtStart = true
    case "--test-retire-after":
        // The same, that many seconds after start: a test's session made before then is one the host already has.
        guard let value = args.popFirst().flatMap(TimeInterval.init), value > 0 else {
            fail("--test-retire-after needs a number of seconds")
        }
        retireAfter = value
    #endif
    default:
        fail("Unknown argument \(arg)")
    }
}

// Who may connect is defined by the bundle around this binary, so a bare build has no one to serve.
guard var peers = PeerPolicy.forThisHost(), let executable = PeerPolicy.processPath(getpid()) else {
    fail("coral-pty-host must run from inside Coral Terminal.app")
}

/// `<bundle>` of `<bundle>/Contents/Helpers/coral-pty-host` (`PeerPolicy.forThisHost` checked the layout).
let bundlePath = (0..<3).reduce(executable) { path, _ in (path as NSString).deletingLastPathComponent }
#if DEBUG
// A tagged dev build's app signs as its own id (T0.11); Release only ever serves the release one.
peers.appID = DevBuild.appID(tag: DevBuild.tag(bundlePath: bundlePath))
#endif
HostCrash.install(bundlePath: bundlePath)
/// Read once now: after an update renames a new bundle over this one, the file says the new build.
let build = NSDictionary(contentsOfFile: bundlePath + "/Contents/Info.plist")?["CFBundleVersion"] as? String

/// The agent's job, when launchd started this process as it (never with an explicit --socket).
let launchedAs: HostAgent? = socketGiven ? nil
    : HostAgent(bundlePath: bundlePath).flatMap { $0.launchedThisProcess() ? $0 : nil }
if launchedAs != nil {
    // Used for the hook socket's folder, and should this host fall back to the socket: then it listens where an app
    // that isn't using the agent looks.
    socketPath = HostSocket.buildPath(bundlePath: bundlePath)
}

/// The code requirement of the one program allowed on the agent's name: the app. Nil when it can't be built: then the
/// socket.
func appRequirement() -> String? {
    guard let app = CodeRequirement.forPeer(identifier: peers.appID, path: peers.appPath) else {
        log.error("Couldn't build a valid code requirement for the app; serving the Unix socket instead")
        return nil
    }
    return app
}

// Children get their own folder from the spawn; the host's must never pin a volume.
chdir("/")
let host = Host(socketPath: socketPath, idleExit: idleExit, peers: peers, executable: executable, idleGate: idleGate)
#if DEBUG
host.modeCheckLog = modeCheckLog
host.noPeerIsApp = noPeerIsApp
host.commandNeedsXPC = commandNeedsXPC
#endif
// T8.2: a team-signed Release socket host seals its exec state (`ExecSeal`). The key is read at start, while this
// process's code can still be told: after an update deletes the old bundle, the keychain can't tell who asks. A resumed
// image needs it before it takes anything back; a fresh one reads it off the main thread, so a keychain prompt never
// holds up the shells. Ad-hoc builds (the engine gate) have no identity the keychain could trust. A tagged team-signed
// dev build seals too with CORAL_TERMINAL_TEST_SEAL=1 in the app's environment, for testing an update end to end.
#if DEBUG
let sealsExecState = launchedAs == nil && SignedPeer.hasTeam
    && ProcessInfo.processInfo.environment["CORAL_TERMINAL_TEST_SEAL"] == "1"
#else
let sealsExecState = launchedAs == nil && SignedPeer.hasTeam
#endif
host.sealsExecState = sealsExecState
host.provenByLaunchd = launchedAs != nil
let sealService = ExecSeal.service(bundlePath: bundlePath)
host.sealService = sealService
if sealsExecState && resumeState != nil { host.sealKey = ExecSeal.key(service: sealService, create: true) }
if let resumed = resumeState {
    var state = resumed.state
    // Release: only the image our own host exec'd, by launchd's record for the agent's job
    // (`ExecHandOff.isLaunchdJob`) and by the keychain seal for a socket host (`ExecSeal`). Anything else that names a
    // state gets none of it, and the fds it names are closed. Debug trusts it, but a sealing test build checks too.
    #if DEBUG
    let trusted = !sealsExecState || (host.sealKey.map { resumed.holds(key: $0) } ?? false)
    #else
    let trusted = if let launchedAs {
        ExecHandOff.isLaunchdJob(label: launchedAs.label)
    } else {
        host.sealKey.map { resumed.holds(key: $0) } ?? false
    }
    #endif
    if !trusted {
        log.error("Ignored an exec state: not sealed by this host's image before, nor the agent's launchd job")
        for fd in state.sessions.flatMap({ [$0.master, $0.ring] }) + [state.listener, state.lock].compactMap({ $0 }) {
            close(fd)
        }
        state = ExecHandOff.State(sessions: [])
    }
    host.resume(state)
    if let listener = state.listener, let lock = state.lock {
        if launchedAs == nil {
            host.resumedListener = (listener, lock)
        } else {
            // A socket host's listener is no use to the agent's.
            close(listener)
            close(lock)
        }
    }
}
var servingXPC = false
if let agent = launchedAs, let requirement = appRequirement() {
    do {
        try host.startXPC(agent: agent, appRequirement: requirement, build: build)
        servingXPC = true
        // Turned off in Login Items, it asks the app and can hand its sessions to the bundle's socket host (T0.13).
        host.handOverPath = socketPath
    } catch {
        log.error("Couldn't serve XPC: \(String(describing: error), privacy: .public); serving the Unix socket instead")
    }
}
if !servingXPC {
    do {
        try host.start()
    } catch {
        fail(String(describing: error))
    }
}
// Agent hooks for this host's own sessions (T0.14), in every build: only installed hooks connect, and installing them
// stays behind the user's consent. Sessions run without states rather than not at all if it can't listen.
#if DEBUG
let hookAnySessions = hookAnySession
#else
let hookAnySessions = false
#endif
do {
    try host.startHookListener(agent: servingXPC, anySession: hookAnySessions)
} catch {
    log.error("Couldn't serve the hook socket: \(String(describing: error), privacy: .public); agent states come from their files")
}
// P8.12: the agent's host serves the app over XPC only, so the agent face (`coral-terminal`) gets its own socket.
#if DEBUG
let servesFace = servingXPC || faceSocket
#else
let servesFace = servingXPC
#endif
if servesFace {
    do {
        try host.startFaceListener()
    } catch {
        log.error("Couldn't serve the face socket: \(String(describing: error), privacy: .public); coral-terminal can't reach this host")
    }
}
// After an update the new app can't reach this host to ask for the exec hand-off (`BinaryWatch`), so it watches its
// own binary. Release trusts the state only from the agent's launchd job or under a socket host's seal (above).
#if DEBUG
let watchesBinary = true
#else
// The agent's host by launchd's record, a socket host by its seal (`ExecSeal`; without the key it retires instead).
let watchesBinary = launchedAs != nil || sealsExecState
#endif
if sealsExecState && host.sealKey == nil {
    host.sealKeyPending = true
    DispatchQueue.global(qos: .utility).async {
        let key = ExecSeal.key(service: sealService, create: true)
        DispatchQueue.main.async { MainActor.assumeIsolated { host.sealKeyArrived(key) } }
    }
}
let binaryWatch = watchesBinary ? BinaryWatch(path: executable) { host.upgradeInPlace() } : nil
#if DEBUG
if retiringAtStart { host.retireWhenIdle() }
if let retireAfter {
    DispatchQueue.main.asyncAfter(deadline: .now() + retireAfter) { MainActor.assumeIsolated { host.retireWhenIdle() } }
}
if let handOverTo { host.handOverPath = handOverTo }
if execOnUSR1 {
    signal(SIGUSR1, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { host.upgradeInPlace() } }
    source.resume()
    usr1Source = source
}
if let stopWindow { host.stopWindow = stopWindow }
if let servedFD {
    host.serve(fd: servedFD, pid: getppid(), isApp: true, viaXPC: true, helloTimeout: Host.xpcHelloTimeout)
}
#endif
dispatchMain()
