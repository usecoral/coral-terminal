@testable import CoralTerminal
import Darwin
import Foundation
import os
import Security
import XCTest

/// The launchd XPC transport (T0.5) without launchd: nothing here registers a job or shows a notice. Requirements and
/// the agent plist on their own; the host's listeners (`HostXPCService`) on anonymous NSXPC listeners in this process,
/// whose streams a real coral-pty-host serves (`--test-serve-fd`), so TerminalKit frames go end to end. Every XPC peer
/// here is this process (the app hosting the tests), so ancestry is injected where a test needs another shape. Only
/// pids the test started are stopped.
final class HostXPCTests: XCTestCase {
    private var dir = ""
    /// Hosts the services' `serve` started, from XPC's queues.
    private let hosts = Locked<[pid_t]>([])
    private var services: [HostXPCService] = []

    private static let bundle = Bundle.main.bundlePath
    private static let hostPath = bundle + "/Contents/Helpers/coral-pty-host"
    private static let appPath = Bundle.main.executablePath!
    /// What the services compare peers with: real paths, as `PeerPolicy.processPath` gives them.
    private static let realApp = PeerPolicy.realPath(appPath)!
    private static let realHost = PeerPolicy.realPath(hostPath)!
    private static let testPaths = HostXPCService.Paths(app: realApp, hosts: [realHost])

    /// This process (the app) as both ends of an in-process XPC connection see it.
    private static var selfRequirement: String {
        CodeRequirement.cdhash(CodeRequirement.cdhash(ofFile: appPath)!, identifier: appID)
    }

    /// The test app's own identifier: the release one, or a tagged dev build's (T0.11).
    private static let appID = DevBuild.appID(tag: AgentGuard.devTag)
    /// The Debug agent's label: `.debug`, plus `.<tag>` in a tagged dev build.
    private static let debugLabel = "app.usecoral.Terminal.pty-host.debug" + (AgentGuard.devTag.map { "." + $0 } ?? "")

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "ct.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
    }

    override func tearDown() {
        services.forEach { $0.invalidate() }
        services = []
        for pid in hosts.take([]) { stop(pid) }
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: Requirements

    func testRequirementStringsParseAndAMalformedOneIsRefusedBeforeNSXPCSeesIt() throws {
        XCTAssertNil(CodeRequirement.parseError(CodeRequirement.team(HostIdentity.hostID)))
        XCTAssertEqual(CodeRequirement.team(HostIdentity.appID),
                       #"anchor apple generic and certificate leaf[subject.OU] = "L5LZ6NU65K" and identifier "app.usecoral.Terminal""#)
        XCTAssertNil(CodeRequirement.parseError(CodeRequirement.cdhash(String(repeating: "ab", count: 20), identifier: "x")))
        for bad in ["identifier \"x\" and (", "cdhash H\"zz\"", "", "anchor apple generic and identifier"] {
            XCTAssertNotNil(CodeRequirement.parseError(bad), bad)
            XCTAssertNil(CodeRequirement.validated(bad), bad)
        }
        // The listener isn't touched: NSXPC would raise an Objective-C exception on the string.
        let service = makeService(serve: { _ in XCTFail("served") })
        let listener = NSXPCListener.anonymous()
        XCTAssertThrowsError(try service.listen(listener, requirement: "identifier \"x\" and (")) {
            XCTAssertTrue(String(describing: $0).contains("Malformed code requirement"), String(describing: $0))
        }
        XCTAssertNil(listener.delegate)
    }

    func testTheCdhashIsTheOneCodesignReports() throws {
        for path in [Self.hostPath, Self.appPath] {
            let hex = try XCTUnwrap(CodeRequirement.cdhash(ofFile: path), path)
            let (status, output) = try run("/usr/bin/codesign", ["-dvvv", path])
            XCTAssertEqual(status, 0, output)
            XCTAssertTrue(output.contains("CDHash=\(hex)"), "\(path): \(hex) not in \(output)")
        }
        XCTAssertNil(CodeRequirement.cdhash(ofFile: dir + "/missing"))
    }

    /// Debug builds are ad-hoc: the identifier alone proves nothing, so each end pins the peer file's cdhash. The
    /// helpers are signed with the identifiers the requirements name.
    func testAnAdHocBuildPinsThePeersCdhashAndTheHelpersCarryTheirIdentifiers() throws {
        XCTAssertFalse(CodeRequirement.selfHasTeam())
        let host = try XCTUnwrap(CodeRequirement.forPeer(identifier: HostIdentity.hostID, path: Self.hostPath))
        XCTAssertTrue(host.hasPrefix("identifier \"app.usecoral.Terminal.pty-host\" and cdhash H\""), host)
        XCTAssertEqual(check(Self.hostPath, host), errSecSuccess)
        XCTAssertNotEqual(check(Self.appPath, host), errSecSuccess)
        let app = try XCTUnwrap(CodeRequirement.forPeer(identifier: Self.appID, path: Self.appPath))
        XCTAssertEqual(check(Self.appPath, app), errSecSuccess)
        XCTAssertNotEqual(check(Self.hostPath, app), errSecSuccess)
        // A team-signed build asks for the team instead, and a file it can't read gives no requirement at all.
        XCTAssertEqual(CodeRequirement.forPeer(identifier: HostIdentity.hostID, path: Self.hostPath, selfHasTeam: true),
                       CodeRequirement.team(HostIdentity.hostID))
        XCTAssertNil(CodeRequirement.forPeer(identifier: HostIdentity.hostID, path: dir + "/missing"))
    }

    // MARK: Agent plist

    /// The built (Debug) bundle carries its own label and names, a tagged dev build's own (T0.11); the source plist,
    /// which Release copies as it is, carries the real ones.
    func testTheBundledAgentPlistHasDebugNamesAndTheSourceTheReleaseOnes() throws {
        // Only the Debug file is in the bundle, named after its label.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: Self.bundle + "/Contents/Library/LaunchAgents"),
                       [Self.debugLabel + ".plist"])
        let built = try plist(Self.bundle + "/Contents/Library/LaunchAgents/" + Self.debugLabel + ".plist")
        let source = try plist(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CoralTerminal/Resources/LaunchAgents/app.usecoral.Terminal.pty-host.plist").path)
        for (file, label, app) in [(built, Self.debugLabel, Self.appID), (source, "app.usecoral.Terminal.pty-host", "app.usecoral.Terminal")] {
            XCTAssertEqual(file["Label"] as? String, label)
            XCTAssertEqual(file["MachServices"] as? [String: Bool], [label + ".app": true])
            XCTAssertEqual(file["ProcessType"] as? String, "Interactive")
            XCTAssertEqual(file["BundleProgram"] as? String, "Contents/Helpers/coral-pty-host")
            XCTAssertEqual(file["AssociatedBundleIdentifiers"] as? [String], [app])
            XCTAssertEqual(file["RunAtLoad"] as? Bool, false)
            XCTAssertEqual(file["KeepAlive"] as? Bool, false)
            XCTAssertNil(file["EnvironmentVariables"])
            XCTAssertNil(file["ProgramArguments"])
        }
        let agent = try XCTUnwrap(HostAgent(bundlePath: Self.bundle))
        XCTAssertEqual(agent.appService, Self.debugLabel + ".app")
        XCTAssertEqual(agent.plistName, Self.debugLabel + ".plist")
        // The app reads the same file (its TerminalKit is its own copy, so compare by value).
        XCTAssertEqual(PTYHostClient.agent?.label, agent.label)
    }

    /// T4.1: the bundle's helpers, and no coral-attach among them (an incremental build removes one left from before).
    /// A Debug build also carries coral-memory when the memory package is beside the app (memory is on in dev only).
    func testTheBundleCarriesNoRelay() throws {
        let helpers = try FileManager.default.contentsOfDirectory(atPath: Self.bundle + "/Contents/Helpers").sorted()
        XCTAssertEqual(helpers.filter { $0 != "coral-memory" }, ["coral-hook", "coral-pty-host", "coral-terminal"])
        XCTAssertFalse(helpers.contains("coral-attach"))
        #if !DEBUG
        XCTAssertFalse(helpers.contains("coral-memory"), "memory ships off: a release build never carries its helper")
        #endif
    }

    // MARK: Streams end to end

    /// The app's stream: both ends check each other, the listener hands over a socketpair, and a real host serves it
    /// like an accepted socket: hello at version 3, a session, its output and exit, a list.
    func testAnAppStreamCarriesTerminalKitFramesEndToEnd() throws {
        let served = Locked<[HostXPCService.Stream]>([])
        let serve = hostServer()
        let client = try appClient(service: makeService(serve: { stream in
            served.update { $0.append(stream) }
            serve(stream)
        }))
        let connection = try client.openStream(version: 3)
        XCTAssertEqual(served.value.map(\.pid), [getpid()])
        let session = UUID()
        try connection.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0",
            argv: ["/bin/sh", "-c", "read line; echo got-$line-$((6*7))"], env: ["HOME": dir]))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        // Only the app lists, at version 3: the stream from the app listener counts as the app.
        XCTAssertEqual(try connection.list(session).map(\.id), [session])
        try connection.send(.input(Array("it\n".utf8)))
        let (output, code) = try collectUntilExit(connection)
        XCTAssertEqual(code, 0)
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("got-it-42"), String(decoding: output, as: UTF8.self))
    }

    /// The listener's requirement fails: refused before the delegate, so nothing is served.
    func testAListenerRequirementThePeerFailsServesNothing() throws {
        let service = makeService(serve: { _ in XCTFail("served a refused peer") })
        let listener = NSXPCListener.anonymous()
        try service.listen(listener, requirement: CodeRequirement.cdhash(String(repeating: "00", count: 20),
                                                                                     identifier: HostIdentity.appID))
        let client = client(of: listener, PTYHostAppAPI.self, hostRequirement: Self.selfRequirement)
        XCTAssertThrowsError(try client.openStream()) { XCTAssertEqual($0 as? HostXPCError, .interrupted) }
    }

    /// The client's requirement fails (whatever holds the name isn't our host): 4102, no host. libxpc checks that
    /// requirement on what comes back, so the client's first message, `ready`, carries nothing, and nothing after it
    /// is sent: no stream is handed out, and no retire request lands.
    func testAHostThatFailsTheClientsRequirementIsNoHost() throws {
        let retired = Locked(0)
        let service = HostXPCService(hostPID: 999_999, hostBuild: "7", paths: Self.testPaths, ancestors: { _ in [] },
                                     serve: { _ in XCTFail("served a client that refused the host") },
                                     retire: { retired.update { $0 += 1 } })
        services.append(service)
        let listener = NSXPCListener.anonymous()
        try service.listen(listener, requirement: Self.selfRequirement)
        let client = client(of: listener, PTYHostAppAPI.self, hostRequirement: CodeRequirement.team(HostIdentity.hostID))
        XCTAssertThrowsError(try client.openStream()) {
            XCTAssertEqual($0 as? HostXPCError, .noHost(code: HostXPC.requirementFailure))
        }
        XCTAssertThrowsError(try client.retireWhenIdle(appBuild: "8")) {
            XCTAssertEqual($0 as? HostXPCError, .noHost(code: HostXPC.requirementFailure))
        }
        XCTAssertEqual(retired.value, 0)
    }

    /// Nothing advertises the name (the agent isn't registered): 4099 at once, no host.
    func testANameNothingAdvertisesIsNoHost() throws {
        let client = try XCTUnwrap(HostXPCClient.machService("app.usecoral.Terminal.pty-host.test-\(UUID().uuidString).app",
                                                             protocol: PTYHostAppAPI.self, hostRequirement: Self.selfRequirement))
        // A requirement that doesn't parse gives no client at all.
        XCTAssertNil(HostXPCClient.machService("x", protocol: PTYHostAppAPI.self, hostRequirement: "identifier \"x\" and ("))
        let started = Date()
        XCTAssertThrowsError(try client.openStream()) { XCTAssertEqual($0 as? HostXPCError, .noHost(code: HostXPC.invalid)) }
        // lint: allow duration-assert: a name nothing advertises fails at once; 1 s is far over that and under the timeout
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    /// An app connection from inside one of the host's sessions (the host among its ancestors) is refused.
    func testAnAppConnectionFromInsideASessionIsRefused() throws {
        let hostPID: pid_t = 424_242
        let service = makeService(hostPID: hostPID, ancestors: { _ in [777, hostPID, 1000] },
                                  serve: { _ in XCTFail("served a peer inside a session") })
        let client = try appClient(service: service)
        XCTAssertThrowsError(try client.openStream()) { XCTAssertEqual($0 as? HostXPCError, .interrupted) }
        // And one whose parents can't be followed up to launchd.
        let incomplete = try appClient(service: makeService(ancestors: { _ in nil }, serve: { _ in XCTFail("served") }))
        XCTAssertThrowsError(try incomplete.openStream()) { XCTAssertEqual($0 as? HostXPCError, .interrupted) }
    }

    func testRetireOnlyForAnotherBuild() throws {
        let count = Locked(0)
        let service = HostXPCService(hostPID: 999_999, hostBuild: "7", paths: Self.testPaths, ancestors: { _ in [] },
                                     serve: { _ in }, retire: { count.update { $0 += 1 } })
        services.append(service)
        let client = try appClient(service: service)
        XCTAssertFalse(try client.retireWhenIdle(appBuild: "7"))
        XCTAssertTrue(try client.retireWhenIdle(appBuild: "8"))
        XCTAssertEqual(count.value, 1)
    }

    // MARK: Environment, pure

    func testTheShellEnvironmentIsAnAllowlist() {
        let host = [
            "HOME": "/Users/u", "USER": "u", "LOGNAME": "u", "SHELL": "/bin/zsh", "TMPDIR": "/var/t/", "PATH": "/usr/bin:/bin",
            "SSH_AUTH_SOCK": "/private/tmp/ssh", "__CF_USER_TEXT_ENCODING": "0x1F5:0x0:0x0",
            "CORAL_TERMINAL_SHELL_INTEGRATION": "0",
            "GH_TOKEN": "ghp_secret", "CLAUDE_CODE_MESSAGING_TOKEN": "secret", "CLAUDECODE": "1",
            "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib", "DYLD_FALLBACK_LIBRARY_PATH": "/tmp", "BASH_ENV": "/tmp/x",
            "ENV": "/tmp/x", "BASH_FUNC_exec%%": "() { :; }", "PROMPT_COMMAND": "x", "LANG": "C", "LC_ALL": "C",
            "ZDOTDIR": "/tmp/z", "XDG_DATA_DIRS": "/tmp/x", "TERM": "dumb", "TERM_PROGRAM": "iTerm.app",
            "XPC_SERVICE_NAME": "app.usecoral.Terminal.pty-host", "AWS_SECRET_ACCESS_KEY": "x", "OPENAI_API_KEY": "x",
        ]
        let session = UUID()
        let env = ShellEnvironment.make(host: host, session: session, termProgramVersion: "0.2.0",
                                        locale: ["LANG": "he_IL.UTF-8", "LC_CTYPE": "he_IL.UTF-8"])
        XCTAssertEqual(env, [
            "HOME": "/Users/u", "USER": "u", "LOGNAME": "u", "SHELL": "/bin/zsh", "TMPDIR": "/var/t/", "PATH": "/usr/bin:/bin",
            "SSH_AUTH_SOCK": "/private/tmp/ssh", "__CF_USER_TEXT_ENCODING": "0x1F5:0x0:0x0",
            "CORAL_TERMINAL_SHELL_INTEGRATION": "0",
            "TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "CoralTerminal",
            "TERM_PROGRAM_VERSION": "0.2.0", "CORAL_TERMINAL_TAB": session.uuidString,
            "LANG": "he_IL.UTF-8", "LC_CTYPE": "he_IL.UTF-8",
        ])
        // Without a locale from the app there is no LANG: the login shell's own files decide.
        XCTAssertNil(ShellEnvironment.make(host: host, session: session, termProgramVersion: "0", locale: [:])["LANG"])
    }

    /// Only `LANG` and the locale categories with plain names reach the shell, whoever calls `make`.
    func testOnlyLocaleCategoriesWithPlainNamesReachTheShell() {
        let env = ShellEnvironment.make(host: [:], session: UUID(), termProgramVersion: "0", locale: [
            "LANG": "he_IL.UTF-8", "LC_TIME": "en_GB.UTF-8", "LC_TERMINAL": "iTerm2", "LC_TERMINAL_VERSION": "3.5",
            "LC_lower": "C", "LC_CTYPE": "../../x", "LC_ALL": "a b", "PATH": "/evil", "LC_": "C",
        ])
        XCTAssertEqual(env.filter { $0.key.hasPrefix("LC_") || $0.key == "LANG" }, ["LANG": "he_IL.UTF-8", "LC_TIME": "en_GB.UTF-8"])
        XCTAssertNil(env["PATH"])
    }

    /// The integration still plans from the allowlisted environment: the switch is honored, and zsh gets our ZDOTDIR
    /// (the host's own ZDOTDIR no longer arrives).
    func testTheShellIntegrationRunsAfterTheAllowlist() {
        let folder = "/Applications/Coral Terminal.app/Contents/Resources/shell-integration"
        let on = ShellEnvironment.make(host: ["ZDOTDIR": "/tmp/z"], session: UUID(), termProgramVersion: "0", locale: [:])
        XCTAssertEqual(ShellIntegration.plan(shell: "/bin/zsh", folder: folder, environment: on).environment,
                       ["ZDOTDIR": folder + "/zsh", ShellIntegration.savedZDOTDIRKey: nil])
        let off = ShellEnvironment.make(host: [ShellIntegration.switchKey: "0"], session: UUID(), termProgramVersion: "0",
                                        locale: [:])
        XCTAssertEqual(ShellIntegration.plan(shell: "/bin/zsh", folder: folder, environment: off).environment, [:])
    }

    // MARK: App side

    func testTheShellsLanguageComesFromTheUsersLocale() {
        XCTAssertEqual(PTYHostClient.shellLanguage(Locale(identifier: "he_IL")), "he_IL.UTF-8")
        XCTAssertEqual(PTYHostClient.shellLanguage(Locale(identifier: "en_GB")), "en_GB.UTF-8")
        // No region, or a locale this Mac doesn't have: the fallback.
        XCTAssertEqual(PTYHostClient.shellLanguage(Locale(identifier: "he")), "en_US.UTF-8")
        XCTAssertEqual(PTYHostClient.shellLanguage(Locale(identifier: "xx_YY")), "en_US.UTF-8")
        XCTAssertTrue(OpenRequest.Create.isLocaleValue(PTYHostClient.shellLanguage()))
    }

    // MARK: Late replies and quiet streams

    /// A stream whose reply lands after the call gave up is closed, not kept: the host's end then reads end of file once
    /// NSXPC has let go of its own copies.
    func testAStreamThatArrivesAfterTheTimeoutIsClosed() throws {
        let hostEnd = Locked<Int32>(-1)
        let client = try appClient(service: makeService(serve: { stream in
            hostEnd.update { $0 = stream.fd }
            usleep(2_000_000)
        }))
        try client.checkReady()
        let started = Date()
        XCTAssertThrowsError(try client.openStream(timeout: 0.3)) { XCTAssertEqual($0 as? HostXPCError, .timedOut) }
        // lint: allow duration-assert: under the 2 s the reply takes, so the call gave up at its timeout
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
        let fd = hostEnd.value
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertTrue(waitForEOF(fd, timeout: 5), "the late stream is still open somewhere")
    }

    /// A stream from the XPC listener that sends no hello within 5 s is closed, so it can't hold off the idle exit; one
    /// that greeted stays.
    func testAnXPCStreamThatNeverSaysHelloIsClosedAfterFiveSeconds() throws {
        let silent = try XCTUnwrap(HostXPC.streamPair())
        let greeted = try XCTUnwrap(HostXPC.streamPair())
        defer { close(silent.theirs) }
        let started = Date()
        _ = try XCTUnwrap(Self.spawnServedHost(fd: silent.mine, dir: dir, hosts: hosts))
        close(silent.mine)
        _ = try XCTUnwrap(Self.spawnServedHost(fd: greeted.mine, dir: dir, hosts: hosts))
        close(greeted.mine)
        let connection = try HostConnection.greet(fd: greeted.theirs, version: 3)
        XCTAssertTrue(waitForEOF(silent.theirs, timeout: 10))
        // lint: allow duration-assert: lower bound only, on a real timeout; it can't fail fast
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 4.5)
        XCTAssertEqual(try connection.list(), [])
    }

    // MARK: Idle exit

    /// The idle exit (`beginExit`, with the listener suspended) waits for every call in flight, a stream that waits for
    /// the host's main queue included. Once it begins nothing is answered: the exit interrupts the caller, who tries
    /// the next host.
    func testTheIdleExitWaitsForCallsInFlight() throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let service = makeService(serve: { stream in
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
            close(stream.fd)
        })
        defer { release.signal() }
        let app = try appClient(service: service)
        try app.checkReady()

        // A window's stream on its way in: its `serve` waits for the host.
        let opened = Locked<Int32?>(nil)
        DispatchQueue.global().async { opened.update { $0 = (try? app.openRawStream(timeout: 10)) ?? -1 } }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        service.suspendListeners()
        XCTAssertFalse(service.beginExit(), "a call in flight")
        service.resumeListeners()
        release.signal()
        let deadline = Date().addingTimeInterval(5)
        while opened.value == nil && Date() < deadline { usleep(10_000) }
        let fd = try XCTUnwrap(opened.value)
        XCTAssertGreaterThanOrEqual(fd, 0)
        close(fd)

        service.suspendListeners()
        XCTAssertTrue(service.beginExit())
        XCTAssertThrowsError(try app.openStream(timeout: 0.5)) { XCTAssertEqual($0 as? HostXPCError, .timedOut) }
    }

    // MARK: Inside a session

    /// Nothing under any coral-pty-host of this bundle gets in, not only under this host's pid: a socket host of the
    /// same bundle can run beside the launchd one.
    func testAPeerUnderAnyCoralPtyHostOfThisBundleIsRefused() throws {
        let appPID = getpid()
        let otherHost: pid_t = 31_337
        let clean: [pid_t] = [5001, 5002, appPID]
        let parents = Locked(clean)
        let realApp = Self.realApp
        let realHost = Self.realHost
        let path: @Sendable (pid_t) -> String? = { pid in
            pid == otherHost ? realHost : pid == appPID ? realApp : "/bin/zsh"
        }
        let service = makeService(ancestors: { _ in parents.value }, processPath: path, serve: { _ in XCTFail("served") })
        try appClient(service: service).checkReady()
        // A new connection from under the other host is refused at the listener.
        parents.update { $0 = [5001, otherHost, appPID] }
        let inside = try appClient(service: service)
        XCTAssertThrowsError(try inside.openStream()) { XCTAssertEqual($0 as? HostXPCError, .interrupted) }

        // The rule on its own.
        let hosts: Set<String> = [realHost]
        XCTAssertEqual(PeerPolicy.xpcVerdict(ancestors: [5001, otherHost], hostPID: 1, hostPaths: hosts, path: path),
                       .rejected(why: "runs inside a session"))
        XCTAssertEqual(PeerPolicy.xpcVerdict(ancestors: clean, hostPID: 1, hostPaths: hosts, path: path), .allowed)
        XCTAssertEqual(PeerPolicy.xpcVerdict(ancestors: [5001, 77], hostPID: 77, hostPaths: hosts, path: path),
                       .rejected(why: "runs inside a session"))
    }

    // MARK: Copies of the app

    /// Another copy of the app (same label, another bundle) is refused on the listener, so it fails the readiness check
    /// and opens its windows on its own socket host.
    func testOnlyThisBundlesAppIsAccepted() throws {
        let elsewhere = HostXPCService.Paths(app: "/Applications/Coral Terminal.app/Contents/MacOS/Coral Terminal",
                                             hosts: [Self.realHost])
        let service = makeService(paths: elsewhere, serve: { _ in XCTFail("served another copy") })
        let app = try appClient(service: service)
        XCTAssertThrowsError(try app.checkReady()) { XCTAssertEqual($0 as? HostXPCError, .interrupted) }
        XCTAssertEqual(pick(UUID(), xpc: app), .socket)
    }

    // MARK: Choosing a window's route

    func testTheReadinessVerdictLastsThirtySecondsAndAFailureIsLoggedOnce() {
        var readiness = HostReadiness()
        XCTAssertNil(readiness.cached(now: 100))
        XCTAssertTrue(readiness.record(ready: false, now: 100))
        XCTAssertEqual(readiness.cached(now: 129.9), false)
        XCTAssertNil(readiness.cached(now: 130))
        XCTAssertFalse(readiness.record(ready: false, now: 130), "logged once")
        XCTAssertFalse(readiness.record(ready: true, now: 140))
        XCTAssertEqual(readiness.cached(now: 141), true)
        XCTAssertTrue(readiness.record(ready: false, now: 200), "a new failure after the host answered")
        readiness.forget()
        XCTAssertNil(readiness.cached(now: 200))
        XCTAssertEqual(HostReadiness.life, 30)
    }

    /// XPC only after a `ready` round trip, cached for 30 s; no host, or a cached failure, gives the socket.
    func testAWindowTakesXPCOnlyAfterTheHostAnswersReady() throws {
        let nobody = try XCTUnwrap(HostXPCClient.machService("app.usecoral.Terminal.pty-host.test-\(UUID().uuidString).app",
                                                             protocol: PTYHostAppAPI.self, hostRequirement: Self.selfRequirement))
        let readiness = OSAllocatedUnfairLock(initialState: HostReadiness())
        XCTAssertEqual(pick(UUID(), xpc: nobody, readiness: readiness, now: 10), .socket)
        XCTAssertEqual(readiness.withLock { $0.cached(now: 10) }, false)

        let service = makeService(serve: { _ in })
        let app = try appClient(service: service)
        // The failure is still cached: the socket.
        XCTAssertEqual(pick(UUID(), xpc: app, readiness: readiness, now: 20), .socket)
        // Once it is older than 30 s the host is asked again.
        XCTAssertEqual(pick(UUID(), xpc: app, readiness: readiness, now: 41), .xpc)
        XCTAssertEqual(readiness.withLock { $0.cached(now: 41) }, true)
    }

    /// What a new window waits for runs on its own queue: never behind a close (which may wait seconds for a socket
    /// host to start) or `retireWhenIdle`.
    func testARouteNeverWaitsBehindACloseOrRetire() {
        let release = DispatchSemaphore(value: 0)
        PTYHostClient.queue.async { _ = release.wait(timeout: .now() + 10) }
        defer { release.signal() }
        let started = Date()
        PTYHostClient.routeQueue.sync {}
        // lint: allow duration-assert: well under the 10 s the other queue is held, so it didn't wait behind it
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// A restored window goes where its session lives: the socket when that was its route, or with no memory when a
    /// socket host lists it; XPC otherwise, like a new window, which never asks the socket host.
    func testARestoredWindowFindsTheHostThatHasItsSession() throws {
        let socket = dir + "/run/s.sock"
        try startSocketHost(socket)
        let session = UUID()
        let window = try HostConnection.open(path: socket, expectedListener: Self.hostPath)
        try window.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0", argv: ["/bin/sh", "-c", "sleep 30"], env: ["HOME": dir]))))
        XCTAssertEqual(try window.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        let hostPath = Self.hostPath
        let lists: (UUID) -> Bool = { PTYHostClient.socketHostLists($0, path: socket, hostExecutable: hostPath) }
        XCTAssertTrue(lists(session))
        XCTAssertFalse(lists(UUID()))
        XCTAssertFalse(PTYHostClient.socketHostLists(session, path: dir + "/run/none.sock", hostExecutable: hostPath))

        let service = makeService(serve: { _ in })
        let app = try appClient(service: service)
        XCTAssertEqual(pick(session, restored: true, xpc: app, socketLists: lists), .socket)
        XCTAssertEqual(pick(UUID(), restored: true, remembered: .socket, xpc: app,
                            socketLists: { _ in XCTFail("asked the socket host"); return false }), .socket)
        XCTAssertEqual(pick(session, restored: true, remembered: .xpc, xpc: app,
                            socketLists: { _ in XCTFail("asked the socket host"); return true }), .xpc)
        XCTAssertEqual(pick(UUID(), restored: true, xpc: app, socketLists: lists), .xpc)
        XCTAssertEqual(pick(session, xpc: app, socketLists: { _ in XCTFail("asked the socket host"); return true }), .xpc)
    }

    /// A restored session found in the agent's host (T0.5) never moves to the socket, where its id would start a
    /// second shell, not even when the host reads as not ready.
    func testARestoredSessionInTheAgentsHostStaysThere() {
        let session = UUID()
        let notReady = OSAllocatedUnfairLock(initialState: HostReadiness())
        _ = notReady.withLock { $0.record(ready: false, now: 100) }
        let route = PTYHostClient.pickRoute(
            session: session, restored: true, remembered: .xpc, readiness: notReady, now: 100,
            socketLists: { _ in XCTFail("asked the socket host"); return false },
            checkReady: { XCTFail("checked readiness") })
        XCTAssertEqual(route, .xpc)
        // A new window still falls back to the socket when the host isn't ready.
        XCTAssertEqual(PTYHostClient.pickRoute(session: UUID(), restored: false, remembered: nil, readiness: notReady,
                                               now: 100, socketLists: { _ in false }, checkReady: {}), .socket)
    }

    // MARK: Retiring

    /// While retiring, a create of a session the host doesn't have is refused (the window then opens it on its socket
    /// host, `HostFeed`); one it has still opens, so reattaching works.
    func testARetiringHostTakesNoNewSessionButKeepsItsOwn() throws {
        let pair = try XCTUnwrap(HostXPC.streamPair())
        try XCTUnwrap(Self.spawnServedHost(fd: pair.mine, dir: dir, hosts: hosts,
                                           extra: ["--idle-exit", "0", "--test-retire-after", "1"]))
        close(pair.mine)
        let window = try HostConnection.greet(fd: pair.theirs)
        let known = UUID()
        try window.send(.open(OpenRequest(session: known, create: create(["/bin/sh", "-c", "sleep 30"]))))
        XCTAssertEqual(try window.receive(timeout: 5), .attached(AttachedReply(session: known, created: true, outputStart: 0)))
        // Retiring, each new id is refused; until then each try is a shell that exits at once.
        let deadline = Date().addingTimeInterval(10)
        var refusal: String?
        while refusal == nil && Date() < deadline {
            let probe = UUID()
            try window.send(.open(OpenRequest(session: probe, create: create(["/bin/sh", "-c", "exit 0"]))))
            while let message = try window.receive(timeout: 5) {
                if case .error(let text) = message { refusal = text; break }
                if case .exit = message { break }
            }
        }
        XCTAssertEqual(refusal, HostXPC.updatingRefusal)
        XCTAssertEqual(HostXPC.updatingRefusal, "The session host is updating")
        try window.send(.open(OpenRequest(session: known)))
        while let message = try window.receive(timeout: 5) {
            if case .attached(let reply) = message { return XCTAssertEqual(reply.session, known) }
        }
        XCTFail("the session the host had didn't open")
    }

    /// A retiring host exits once no session remains, even with a client still connected.
    func testARetiringHostExitsWhenItsLastSessionEnds() throws {
        let pair = try XCTUnwrap(HostXPC.streamPair())
        let pid = try XCTUnwrap(Self.spawnServedHost(fd: pair.mine, dir: dir, hosts: hosts,
                                                     extra: ["--idle-exit", "1", "--test-retire-after", "0.5"]))
        close(pair.mine)
        let connection = try HostConnection.greet(fd: pair.theirs)
        let session = UUID()
        try connection.send(.open(OpenRequest(session: session, create: create(["/bin/sh", "-c", "sleep 3"]))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        XCTAssertFalse(waitForExit(pid, timeout: 2), "exited with a session running")
        // The shell ends; the stream stays connected, and the host goes anyway.
        XCTAssertTrue(waitForExit(pid, timeout: 10))
    }

    // MARK: Quit

    /// Quit's closes through the agent run off the main thread, a stream each, and quit waits for all of them together
    /// at most `quitXPCBound`, even when the host doesn't answer.
    func testQuitWaitsForXPCClosesAtMostTheBound() throws {
        let streams = Locked(0)
        let quick = try appClient(service: makeService(serve: { stream in
            streams.update { $0 += 1 }
            close(stream.fd)
        }))
        try quick.checkReady()
        let three = [UUID(), UUID(), UUID()]
        XCTAssertEqual(closeInParallel(three, through: quick).wait(timeout: .now() + 5), .success)
        XCTAssertEqual(streams.value, 3)

        let release = DispatchSemaphore(value: 0)
        let stuck = try appClient(service: makeService(serve: { stream in
            _ = release.wait(timeout: .now() + 10)
            close(stream.fd)
        }))
        defer { for _ in three { release.signal() } }
        try stuck.checkReady()
        let started = Date()
        let group = closeInParallel(three, through: stuck)
        XCTAssertEqual(group.wait(timeout: .now() + PTYHostClient.quitXPCBound), .timedOut)
        // lint: allow duration-assert: wide bound, under the timeout it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(PTYHostClient.quitXPCBound, 1.5)
    }

    // MARK: Harness

    private func makeService(hostPID: pid_t = 999_999, hostBuild: String = "1", paths: HostXPCService.Paths = testPaths,
                             ancestors: @escaping @Sendable (pid_t) -> [pid_t]? = { _ in [] },
                             processPath: @escaping @Sendable (pid_t) -> String? = { pid in
                                 // This process is every peer; the made-up ancestors run nothing of ours.
                                 pid == getpid() ? HostXPCTests.realApp : nil
                             },
                             serve: @escaping @Sendable (HostXPCService.Stream) -> Void) -> HostXPCService {
        let service = HostXPCService(hostPID: hostPID, hostBuild: hostBuild, paths: paths, ancestors: ancestors,
                                     processPath: processPath, serve: serve, retire: {})
        services.append(service)
        return service
    }

    /// A client of `listener` (anonymous, in this process) requiring `hostRequirement` of it.
    private func client(of listener: NSXPCListener, _ api: Protocol, hostRequirement: String) -> HostXPCClient {
        let endpoint = Locked(listener.endpoint)
        return HostXPCClient(protocol: api, hostRequirement: hostRequirement) {
            NSXPCConnection(listenerEndpoint: endpoint.value)
        }!
    }

    /// `PTYHostClient.pickRoute` through `xpc`, as the app calls it, with a fresh readiness unless one is given. (The
    /// app's TerminalKit is its own copy, so its route takes the client's calls, not the client.)
    private func pick(_ session: UUID, restored: Bool = false, remembered: PTYHostClient.Route? = nil, xpc: HostXPCClient,
                      readiness: OSAllocatedUnfairLock<HostReadiness> = OSAllocatedUnfairLock(initialState: HostReadiness()),
                      now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                      socketLists: (UUID) -> Bool = { _ in false }) -> PTYHostClient.Route {
        PTYHostClient.pickRoute(session: session, restored: restored, remembered: remembered, readiness: readiness,
                                now: now, socketLists: socketLists,
                                checkReady: { try xpc.checkReady(timeout: PTYHostClient.routeTimeout) })
    }

    /// Quit's parallel closes (`PTYHostClient.startClosing`), each a stream through `xpc` and a close on it, like
    /// `PTYHostClient.closeNow` through the agent.
    private func closeInParallel(_ sessions: [UUID], through xpc: HostXPCClient) -> DispatchGroup {
        PTYHostClient.startClosing(sessions) { session in
            guard let connection = try? xpc.openStream(timeout: PTYHostClient.quitXPCBound) else { return }
            try? connection.send(.close(CloseRequest(session: session)))
            connection.close()
        }
    }

    /// A socket host of this bundle at `path`, as a window's feed would start one.
    private func startSocketHost(_ path: String) throws {
        let words = [Self.hostPath, "--socket", path, "--idle-exit", "0"]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        var pid: pid_t = 0
        let result = posix_spawn(&pid, Self.hostPath, &actions, nil, argv, environ)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        hosts.update { $0.append(pid) }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let fd = try? HostSocket.connect(to: path, expectedListener: Self.hostPath) {
                close(fd)
                return
            }
            usleep(20_000)
        }
        XCTFail("coral-pty-host didn't start")
    }

    /// True once `fd` reads end of file (or a reset) within `timeout`.
    private func waitForEOF(_ fd: Int32, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var byte: UInt8 = 0
        while Date() < deadline {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 100) > 0 else { continue }
            let n = read(fd, &byte, 1)
            if n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN) { return true }
        }
        return false
    }

    /// True once our child `pid` has exited within `timeout`; it is then reaped and no longer stopped at tear down.
    private func waitForExit(_ pid: pid_t, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if waitpid(pid, nil, WNOHANG) == pid {
                hosts.update { $0.removeAll { $0 == pid } }
                return true
            }
            usleep(20_000)
        }
        return false
    }

    /// A client of `service`'s app listener (an anonymous one); both ends require this process.
    private func appClient(service: HostXPCService) throws -> HostXPCClient {
        let listener = NSXPCListener.anonymous()
        try service.listen(listener, requirement: Self.selfRequirement)
        return client(of: listener, PTYHostAppAPI.self, hostRequirement: Self.selfRequirement)
    }

    /// A `serve` for the services: a coral-pty-host of its own serves the stream's end (`--test-serve-fd`), as the
    /// launchd host would after the hand-off.
    private func hostServer() -> @Sendable (HostXPCService.Stream) -> Void {
        let dir = dir
        let hosts = hosts
        return { stream in
            defer { close(stream.fd) }
            _ = Self.spawnServedHost(fd: stream.fd, dir: dir, hosts: hosts)
        }
    }

    /// A coral-pty-host of its own serving `fd` (`--test-serve-fd`) as the XPC listener's stream to the app. Its pid
    /// goes in `hosts`; the caller still closes its copy of `fd`.
    @discardableResult
    private static func spawnServedHost(fd: Int32, dir: String, hosts: Locked<[pid_t]>,
                                        extra: [String] = ["--idle-exit", "0"]) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fd, 3)
        let socket = dir + "/run/h\(hosts.value.count).sock"
        let words = [hostPath, "--socket", socket] + extra + ["--test-serve-fd", "3"]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, hostPath, &actions, nil, argv, environ) == 0 else {
            XCTFail("spawn failed")
            return nil
        }
        hosts.update { $0.append(pid) }
        return pid
    }

    private func create(_ argv: [String]) -> OpenRequest.Create {
        .init(cwd: dir, cols: 80, rows: 24, termProgramVersion: "0", argv: argv, env: ["HOME": dir])
    }

    private func collectUntilExit(_ connection: HostConnection, timeout: TimeInterval = 10) throws -> ([UInt8], Int32?) {
        var output: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while let message = try connection.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            switch message {
            case .output(let bytes): output += bytes
            case .exit(let code): return (output, code)
            default: break
            }
        }
        return (output, nil)
    }

    private func check(_ path: String, _ requirement: String) -> OSStatus {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return -1 }
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess else { return -2 }
        return SecStaticCodeCheckValidity(code, [], parsed)
    }

    private func plist(_ path: String) throws -> [String: Any] {
        try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: Any], path)
    }

    private func run(_ path: String, _ args: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func stop(_ pid: pid_t) {
        kill(pid, SIGTERM)
        for _ in 0..<100 {
            if waitpid(pid, nil, WNOHANG) == pid { return }
            usleep(20_000)
        }
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
    }
}

/// A value shared with XPC's queues.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    func update(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }

    /// The value, leaving `replacement` in its place.
    func take(_ replacement: Value) -> Value {
        lock.withLock {
            defer { stored = replacement }
            return stored
        }
    }
}
