import Darwin
import Foundation
import XCTest

/// Protocol version 8 (T0.15): the host tells the app which agent runs in each session's foreground, by its process,
/// so an agent typed in a Terminal tab makes it an agent tab with or without hooks. The frame on the wire, then a real
/// Debug coral-pty-host from the app under test with a session whose shell runs a program named `copilot` (a copy of
/// `/bin/cat`). A scratch HOME; only the host this test started is stopped.
final class AgentForegroundTests: XCTestCase {
    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path
    private var dir = ""
    private var socketPath = ""
    private var process: Process?

    // MARK: Wire

    func testTheFrameRoundTrips() throws {
        let session = UUID()
        for event in [AgentForegroundEvent(session: session, agent: .copilot, folder: "/Users/x/my app"),
                      AgentForegroundEvent(session: session, agent: .claudeCode),
                      AgentForegroundEvent(session: session, agent: nil)] {
            let message = Message.agentForeground(event)
            var reader = FrameReader()
            let frames = try reader.feed(try message.encoded())
            XCTAssertEqual(frames.count, 1)
            XCTAssertEqual(try Message(frames[0]), message)
        }
        XCTAssertNil(AgentForegroundEvent(session: session, agent: nil, folder: "/tmp").folder, "no agent, no folder")
        XCTAssertEqual(FrameType.agentForeground.sinceVersion, 8)
        XCTAssertEqual(TerminalKit.protocolVersion, 17)
    }

    func testAnUnknownAgentIsRejected() {
        XCTAssertThrowsError(try Message(Frame(.agentForeground, Array(repeating: 0, count: 16) + [9]))) {
            XCTAssertEqual($0 as? ProtocolError, .malformed(.agentForeground, "agent 9"))
        }
        XCTAssertThrowsError(try Message(Frame(.agentForeground, Array(repeating: 0, count: 16))))
    }

    // MARK: Host

    /// The agent shows up when it starts, comes again to a client that syncs while it runs, and goes when it exits.
    /// A version 5 client never gets the frame.
    func testTheHostSaysWhichAgentRunsInASession() throws {
        try startHost()
        let fake = dir + "/copilot"
        try FileManager.default.copyItem(atPath: "/bin/cat", toPath: fake)
        // A copied platform binary is killed at exec: it runs again once signed ad hoc.
        let sign = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["-f", "-s", "-", fake])
        sign.waitUntilExit()
        XCTAssertEqual(sign.terminationStatus, 0)
        let session = UUID()
        let window = try create(session, ["/bin/sh"])
        let app = try subscribe(version: FrameType.agentForeground.sinceVersion)
        let old = try subscribe(version: FrameType.agentType.sinceVersion)

        try window.send(.input(Array("\(fake)\n".utf8)))
        let started = try waitForForeground(app, session) { $0 != nil }
        XCTAssertEqual(started.agent, .copilot)
        XCTAssertEqual(started.folder.map(Self.real), Self.real(dir))

        let late = try subscribe(version: FrameType.agentForeground.sinceVersion, waitSynced: false)
        XCTAssertEqual(try waitForForeground(late, session) { $0 != nil }.agent, .copilot, "a sync replays it")

        // ⌃D ends cat: the shell is the foreground again.
        try window.send(.input([4]))
        XCTAssertNil(try waitForForeground(app, session) { $0 == nil }.agent)
        // A client that syncs after hears it left too, so a tab promoted before a reconnect goes back.
        let after = try subscribe(version: FrameType.agentForeground.sinceVersion, waitSynced: false)
        XCTAssertNil(try waitForForeground(after, session) { _ in true }.agent)
        // Everything the old client was sent by now, until a quiet moment.
        while let message = try? old.receive(timeout: 0.3) {
            if case .agentForeground = message { XCTFail("a version 5 client got a version 8 frame") }
        }
    }

    /// T3.3: a program named `claude` (a copy of `/bin/sh`) asks for OSC 7501, reads the host's answer, then reports
    /// working and done: the app hears both with no hook. The same bytes from the plain shell get no answer and change
    /// nothing, and a report naming another program is dropped.
    func testAnAgentsStatusReportsSetItsState() throws {
        try startHost()
        let fake = dir + "/claude"
        try FileManager.default.copyItem(atPath: "/bin/sh", toPath: fake)
        let sign = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["-f", "-s", "-", fake])
        sign.waitUntilExit()
        XCTAssertEqual(sign.terminationStatus, 0)
        let session = UUID()
        let window = try create(session, ["/bin/sh"])
        let app = try subscribe(version: FrameType.agentForeground.sinceVersion)

        // The shell itself prints a query and a report: not an agent, so no answer and no state.
        try window.send(.input(Array("printf '\\033]7501;?\\007\\033]7501;state=working:app=claude-code\\007'\n".utf8)))
        var output: [UInt8] = []
        func waitOutput(_ needle: String, timeout: TimeInterval = 10) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !String(decoding: output, as: UTF8.self).contains(needle) {
                guard let message = try window.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) else {
                    throw Failure("no \(needle) in the output")
                }
                if case .output(let bytes) = message { output += bytes }
            }
        }
        try window.send(.input(Array("echo shell-done\n".utf8)))
        try waitOutput("shell-done\r\n")
        while let message = try? app.receive(timeout: 0.5) {
            if case .agentState(let event) = message, event.session == session { XCTFail("a shell's report set \(event.state)") }
        }

        let script = #"""
            stty raw -echo
            printf '\033]7501;?\007'
            dd bs=1 count=10 2>/dev/null | od -An -tx1 | tr -d ' \n'
            printf ' answered\r\n'
            sleep 1
            printf '\033]7501;state=done:app=codex\007'
            printf '\033]7501;state=working:app=claude-code\007'
            sleep 1
            printf '\033]7501;state=done:app=claude-code\033\\'
            sleep 2
            stty sane
            """#
        try script.write(toFile: dir + "/agent.sh", atomically: true, encoding: .utf8)
        try window.send(.input(Array("\(fake) \(dir)/agent.sh\n".utf8)))
        try waitOutput(" answered")
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("1b5d373530313b3f1b5c answered"),
                      "the agent read exactly the answer")
        var seen: [AgentHookState] = []
        let deadline = Date().addingTimeInterval(10)
        while seen.last != .done, let message = try app.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) {
            if case .agentState(let event) = message, event.session == session {
                XCTAssertEqual(event.agent, .claudeCode)
                seen.append(event.state)
            }
        }
        XCTAssertEqual(seen, [.working, .done], "the report naming codex was dropped")
    }

    /// "pi" is a common name (cln installs one that prints π): a program named pi that isn't pi.dev's agent (a copy of
    /// `/bin/cat`) leaves the tab a Terminal.
    func testAProgramNamedPiIsntThePiAgent() throws {
        try startHost()
        let fake = dir + "/pi"
        try FileManager.default.copyItem(atPath: "/bin/cat", toPath: fake)
        let sign = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["-f", "-s", "-", fake])
        sign.waitUntilExit()
        XCTAssertEqual(sign.terminationStatus, 0)
        let session = UUID()
        let window = try create(session, ["/bin/sh"])
        let app = try subscribe(version: TerminalKit.piVersion)
        try window.send(.input(Array("\(fake)\n".utf8)))
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if case .agentForeground(let e)? = try? app.receive(timeout: 0.2), e.session == session, e.agent != nil {
                XCTFail("a program named pi became \(String(describing: e.agent))")
            }
        }
        try window.send(.input([4]))
    }

    /// The real pi (pi.dev), when this Mac has it: no hooks, so its own OSC 7501 reports (pi 1.10) are all Coral
    /// hears. Its tab becomes a pi tab, a dialog (a scratch extension's yes/no at session start, what pi reports as
    /// blocked) makes it need you, and Esc ends that. A scratch HOME, no session file, no other extensions and no
    /// network, so nothing of the person's pi is read or written.
    func testARealPiReportsItsState() throws {
        guard let pi = ["/opt/homebrew/bin/pi", "/usr/local/bin/pi"].first(where: FileManager.default.isExecutableFile)
        else { throw XCTSkip("pi isn't installed") }
        try startHost()
        let ask = dir + "/ask.js"
        try """
            export default function (pi) {
              pi.on("session_start", async (_event, ctx) => { if (ctx.hasUI) await ctx.ui.confirm("Coral test", "Go on?"); });
            }
            """.write(toFile: ask, atomically: true, encoding: .utf8)
        let session = UUID()
        let window = try create(session, ["/bin/sh"])
        let app = try subscribe(version: TerminalKit.piVersion)
        let bin = (pi as NSString).deletingLastPathComponent
        try window.send(.input(Array("PATH=\(bin):/usr/bin:/bin \(pi) --no-session --offline --no-extensions -e \(ask)\n".utf8)))
        var agents: [HookAgent?] = [], states: [AgentHookState] = [], screen: [UInt8] = []
        // A receive that times out throws: here that only means nothing came yet.
        func listen(until done: () -> Bool, timeout: TimeInterval) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !done(), Date() < deadline {
                while let message = try? window.receive(timeout: 0.05) {
                    if case .output(let bytes) = message { screen += bytes }
                }
                guard let message = try? app.receive(timeout: 0.2) else { continue }
                switch message {
                case .agentForeground(let e) where e.session == session: agents.append(e.agent)
                case .agentState(let e) where e.session == session:
                    XCTAssertEqual(e.agent, .pi)
                    states.append(e.state)
                default: break
                }
            }
        }
        try listen(until: { agents.contains(.pi) && states.last == .needsYou }, timeout: 25)
        XCTAssertTrue(agents.contains(.pi), "pi runs in front: \(agents); screen: \(String(decoding: screen.suffix(600), as: UTF8.self))")
        XCTAssertEqual(states.last, .needsYou, "the dialog waits on the person: \(states)")
        // Esc cancels the dialog: pi no longer waits on the person.
        try window.send(.input([0x1b]))
        try listen(until: { states.last != .needsYou }, timeout: 15)
        XCTAssertEqual(states.last, .idle, "\(states)")
        print("pi states: \(states)")
    }

    // MARK: Harness

    override func tearDown() {
        if let process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        process = nil
        if !dir.isEmpty { try? FileManager.default.removeItem(atPath: dir) }
    }

    private static func real(_ path: String) -> String {
        (path as NSString).resolvingSymlinksInPath
    }

    private func startHost() throws {
        // A short folder: Unix socket paths are limited to 103 bytes.
        var template = Array((NSTemporaryDirectory() + "cf.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        socketPath = dir + "/h.sock"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.host)
        p.arguments = ["--socket", socketPath, "--idle-exit", "0"]
        p.environment = ["HOME": dir, "PATH": "/usr/bin:/bin", "TMPDIR": dir + "/"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let fd = try? HostSocket.connect(to: socketPath, expectedListener: Self.host) {
                close(fd)
                return
            }
            usleep(20_000)
        }
        XCTFail("coral-pty-host didn't start")
    }

    /// Creates `session` running `argv` on a version 1 connection, which stays attached (a window) until closed.
    private func create(_ session: UUID, _ argv: [String]) throws -> HostConnection {
        let connection = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try connection.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: argv,
            env: ["HOME": dir, "PS1": "$ ", "ENV": ""]))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        return connection
    }

    /// An app subscribed to asks and agent states, greeted at `version`.
    private func subscribe(version: Int, waitSynced: Bool = true) throws -> HostConnection {
        let connection = try HostConnection.open(path: socketPath, expectedListener: Self.host, version: version)
        try connection.send(.askSync(lastSeq: 0))
        guard waitSynced else { return connection }
        let deadline = Date().addingTimeInterval(5)
        while let message = try connection.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) {
            if case .askSynced = message { return connection }
        }
        throw Failure("no askSynced")
    }

    private func waitForForeground(_ app: HostConnection, _ session: UUID,
                                   until done: (HookAgent?) -> Bool) throws -> AgentForegroundEvent {
        let deadline = Date().addingTimeInterval(10)
        while let message = try app.receive(timeout: max(0.01, deadline.timeIntervalSinceNow)) {
            if case .agentForeground(let event) = message, event.session == session, done(event.agent) { return event }
        }
        throw Failure("no matching agentForeground for the session")
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
