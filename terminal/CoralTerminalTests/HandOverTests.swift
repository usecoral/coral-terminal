import Darwin
import Foundation
import XCTest

/// T0.13 against two real coral-pty-hosts from the app under test: one told to stop (SIGTERM, as launchd sends when the
/// user turns the agent off in Login Items) asks the app, then ends its sessions or hands them to the other, the
/// socket host, which keeps the same shells running. The first plays the agent's host with `--test-hand-over-to`.
/// Every shell runs `/bin/sh` with a scratch HOME. Only the hosts this test started are stopped.
final class HandOverTests: XCTestCase {
    private var dir = ""
    private var agentPath = ""
    private var socketPath = ""
    private var pids: [pid_t] = []

    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path
    private static let stoppedNote = "[Stopped: Coral Terminal was switched off in Login Items]"

    override func setUpWithError() throws {
        // A short folder: Unix socket paths are limited to 103 bytes.
        var template = Array((NSTemporaryDirectory() + "ho.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        agentPath = dir + "/a/h.sock"
        socketPath = dir + "/s/h.sock"
    }

    override func tearDown() {
        for pid in pids { stop(pid) }
        pids = []
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: Keep them running

    /// Three shells survive their host's stop: each is the same process in the socket host, its output so far is
    /// there, typing reaches it, and the window resumes exactly where it was. Closing one there still ends it, though
    /// the socket host didn't start it.
    func testKeepHandsEveryShellToTheSocketHost() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath])
        _ = try startHost(at: socketPath)
        let sessions = [UUID(), UUID(), UUID()]
        var windows: [HostConnection] = []
        var offsets: [UInt64] = []
        for (i, session) in sessions.enumerated() {
            let window = try create(session, at: agentPath)
            try window.send(.input(Array("echo before-\(i)\n".utf8)))
            offsets.append(try waitForOutput(window, "before-\(i)\r\n$ "))
            windows.append(window)
        }
        let before = try list(at: agentPath)
        let follower = try follow(at: agentPath)

        kill(agent, SIGTERM)
        XCTAssertEqual(try follower.receive(timeout: 5), .stopping(StopNotice(sessions: 3, seconds: 20)))
        // Still running while it waits: a window keeps typing.
        try windows[0].send(.input(Array("echo waiting\n".utf8)))
        offsets[0] += try waitForOutput(windows[0], "waiting\r\n$ ")
        try follower.send(.stopAnswer(StopAnswer(keep: true)))

        guard case .stopResult(let result)? = try follower.receive(timeout: 10) else {
            return XCTFail("no stop result")
        }
        XCTAssertEqual(Set(result.kept), Set(sessions))
        XCTAssertEqual(result.ended, [])
        XCTAssertTrue(waitForExit(agent), "the stopped host exits")
        for window in windows {
            // Said in so many words: only this sends a window's feed to the socket host.
            XCTAssertEqual(try window.receive(timeout: 5), .error(HandOverNote.moved))
            XCTAssertNil(try window.receive(timeout: 5), "the old host let its windows go")
        }

        let after = try list(at: socketPath)
        XCTAssertEqual(Set(after.map(\.id)), Set(sessions))
        for info in before {
            let moved = try XCTUnwrap(after.first { $0.id == info.id })
            XCTAssertEqual(moved.pid, info.pid, "the same shell, not a new one")
            XCTAssertEqual(moved.startedAt, info.startedAt)
            XCTAssertEqual(kill(info.pid, 0), 0)
        }

        for (i, session) in sessions.enumerated() {
            // Resumed where the window was: nothing printed twice.
            let window = try HostConnection.open(path: socketPath, expectedListener: Self.host,
                                                 version: FrameType.adopt.sinceVersion)
            try window.send(.open(OpenRequest(session: session, resumeAt: offsets[i])))
            XCTAssertEqual(try window.receive(timeout: 5),
                           .attached(AttachedReply(session: session, created: false, outputStart: offsets[i])))
            try window.send(.input(Array("echo after-\(i)\n".utf8)))
            let text = try collectOutput(window, until: "after-\(i)\r\n$ ")
            XCTAssertFalse(text.contains("before-\(i)"), "resumed, not replayed: \(text.debugDescription)")
            window.close()
        }

        // A ring window (the app's, on the ring path) resumes at its offset too: the ring starts there.
        let ringWindow = try HostConnection.open(path: socketPath, expectedListener: Self.host,
                                                 version: FrameType.adopt.sinceVersion)
        try ringWindow.send(.open(OpenRequest(session: sessions[0], ring: true, resumeAt: 5)))
        XCTAssertEqual(try ringWindow.receive(timeout: 5),
                       .attached(AttachedReply(session: sessions[0], created: false, outputStart: 5)))
        XCTAssertEqual(try ringWindow.receive(timeout: 5), .ring(start: 5))
        ringWindow.close()

        // A reopen with no offset gets the whole replay, and says where it starts.
        let replay = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try replay.send(.open(OpenRequest(session: sessions[1])))
        XCTAssertEqual(try replay.receive(timeout: 5),
                       .attached(AttachedReply(session: sessions[1], created: false, outputStart: 0)))
        XCTAssertTrue(try collectOutput(replay, until: "after-1").contains("before-1"))
        replay.close()

        // A window (this test is the app that followed the stop) opens a moved session like one it started.
        let reopened = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try reopened.send(.open(OpenRequest(session: sessions[2])))
        try reopened.send(.input(Array("echo moved-$((8*8))\n".utf8)))
        _ = try collectOutput(reopened, until: "moved-64")
        reopened.close()

        // Closing an adopted session ends its shell, and the host sees it go.
        let control = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try control.send(.close(CloseRequest(session: sessions[2])))
        let gone = before.first { $0.id == sessions[2] }!.pid
        XCTAssertTrue(waitUntil { kill(gone, 0) != 0 && errno == ESRCH }, "the adopted shell ended")
        XCTAssertTrue(waitUntil { (try? self.list(at: self.socketPath))?.contains { $0.id == sessions[2] } == false },
                      "the socket host dropped it")
    }

    /// The last shell ending while the host waits leaves nothing to move: Keep still gets its report and the host
    /// exits, instead of waiting on a hand-over that never starts.
    func testKeepWithNothingLeftStillFinishes() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath])
        _ = try startHost(at: socketPath)
        let session = UUID()
        let window = try create(session, at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let follower = try follow(at: agentPath)

        kill(agent, SIGTERM)
        guard case .stopping? = try follower.receive(timeout: 5) else { return XCTFail("no notice") }
        try window.send(.input(Array("exit\n".utf8)))
        var ended = false
        while !ended, let message = try window.receive(timeout: 10) {
            if case .exit = message { ended = true }
        }
        XCTAssertTrue(ended)
        try follower.send(.stopAnswer(StopAnswer(keep: true)))
        XCTAssertEqual(try follower.receive(timeout: 5), .stopResult(StopResult(kept: [], ended: [])))
        XCTAssertTrue(waitForExit(agent, timeout: 5))
    }

    /// A follower that comes late hears the time really left, not the whole window.
    func testALateFollowerHearsTheTimeLeft() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath, "--test-stop-window", "4"])
        let window = try create(UUID(), at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let early = try follow(at: agentPath)
        kill(agent, SIGTERM)
        XCTAssertEqual(try early.receive(timeout: 5), .stopping(StopNotice(sessions: 1, seconds: 4)))
        // lint: allow sleep-then-assert: a slower run only counts the notice lower, which still passes
        usleep(1_600_000)
        let (_, before) = try subscribe(at: agentPath)
        guard case .stopping(let notice)? = before.first else { return XCTFail("no notice") }
        XCTAssertLessThanOrEqual(notice.seconds, 2)
    }

    // MARK: Ending them

    /// "Stop now": every window hears why, then the shell ends, and the host exits.
    func testStopEndsEveryShellWithANote() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath])
        let session = UUID()
        let window = try create(session, at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let pid = try XCTUnwrap(try list(at: agentPath).first?.pid)
        let follower = try follow(at: agentPath)

        kill(agent, SIGTERM)
        guard case .stopping? = try follower.receive(timeout: 5) else { return XCTFail("no notice") }
        try follower.send(.stopAnswer(StopAnswer(keep: false)))
        XCTAssertEqual(try follower.receive(timeout: 5), .stopResult(StopResult(kept: [], ended: [session])))
        XCTAssertTrue(try collectOutput(window, until: Self.stoppedNote).contains(Self.stoppedNote))
        XCTAssertTrue(waitForExit(agent))
        XCTAssertTrue(waitUntil { kill(pid, 0) != 0 && errno == ESRCH }, "the shell ended")
    }

    /// No answer in the window ends them as a stop does.
    func testNoAnswerInTimeEndsThem() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath, "--test-stop-window", "1"])
        let session = UUID()
        let window = try create(session, at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let follower = try follow(at: agentPath)

        kill(agent, SIGTERM)
        XCTAssertEqual(try follower.receive(timeout: 5), .stopping(StopNotice(sessions: 1, seconds: 1)))
        XCTAssertEqual(try follower.receive(timeout: 5), .stopResult(StopResult(kept: [], ended: [session])))
        XCTAssertTrue(try collectOutput(window, until: Self.stoppedNote).contains(Self.stoppedNote))
        XCTAssertTrue(waitForExit(agent))
    }

    /// A stop that isn't a switch-off (the app saw Login Items still on: logout, shutdown) ends them with no note.
    func testAStopThatIsntASwitchOffLeavesNoNote() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath])
        let session = UUID()
        let window = try create(session, at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let follower = try follow(at: agentPath)

        kill(agent, SIGTERM)
        guard case .stopping? = try follower.receive(timeout: 5) else { return XCTFail("no notice") }
        try follower.send(.stopAnswer(StopAnswer(keep: false, switchedOff: false)))
        XCTAssertEqual(try follower.receive(timeout: 5), .stopResult(StopResult(kept: [], ended: [session])))
        XCTAssertFalse(try collectOutput(window, until: nil).contains(Self.stoppedNote))
        XCTAssertTrue(waitForExit(agent))
    }

    /// The app leaving while the host waits (logout quits it) ends them at once, with no note.
    func testTheAppLeavingEndsThemAtOnce() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath])
        let window = try create(UUID(), at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let follower = try follow(at: agentPath)

        kill(agent, SIGTERM)
        guard case .stopping? = try follower.receive(timeout: 5) else { return XCTFail("no notice") }
        let asked = Date()
        follower.close()
        XCTAssertTrue(waitForExit(agent))
        // lint: allow duration-assert: wide bound, far under the window it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(asked), 5, "it didn't wait out the window")
        XCTAssertFalse(try collectOutput(window, until: nil).contains(Self.stoppedNote))
    }

    /// With no app following stops there is no one to ask: a stop ends everything at once, as before T0.13.
    func testWithNoAppAStopEndsThemAtOnce() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath])
        let window = try create(UUID(), at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let asked = Date()
        kill(agent, SIGTERM)
        XCTAssertTrue(waitForExit(agent))
        // lint: allow duration-assert: wide bound, far under the window it must not wait out
        XCTAssertLessThan(Date().timeIntervalSince(asked), 5)
    }

    /// A stop that can't hand over (the socket host isn't there) ends what it couldn't move.
    func testKeepWithNoSocketHostEndsThem() throws {
        let agent = try startHost(at: agentPath, ["--test-hand-over-to", socketPath])
        let session = UUID()
        let window = try create(session, at: agentPath)
        _ = try waitForOutput(window, "$ ")
        let follower = try follow(at: agentPath)

        kill(agent, SIGTERM)
        guard case .stopping? = try follower.receive(timeout: 5) else { return XCTFail("no notice") }
        try follower.send(.stopAnswer(StopAnswer(keep: true)))
        XCTAssertEqual(try follower.receive(timeout: 10), .stopResult(StopResult(kept: [], ended: [session])))
        XCTAssertTrue(waitForExit(agent))
    }

    /// A host retiring after an update takes no new session: the create itself is refused, and the window takes the
    /// socket.
    func testARetiringHostRefusesNewSessions() throws {
        _ = try startHost(at: agentPath, ["--test-retiring"])
        let fresh = try HostConnection.open(path: agentPath, expectedListener: Self.host)
        try fresh.send(.open(OpenRequest(session: UUID(), create: .init(cwd: dir, cols: 80, rows: 24,
                                                                        termProgramVersion: "0.1.0", argv: ["/bin/sh"]))))
        XCTAssertEqual(try fresh.receive(timeout: 5), .error(HostXPC.updatingRefusal))
    }

    // MARK: Who may

    /// Only a host hands sessions over, and only the app follows or answers stops.
    func testOnlyTheRightPeersTakePart() throws {
        _ = try startHost(at: socketPath, ["--test-no-app"])
        // The test runner isn't this bundle's host: an adopt from it is just an unexpected message.
        let stranger = try HostConnection.open(path: socketPath, expectedListener: Self.host,
                                               version: FrameType.adopt.sinceVersion)
        try stranger.send(.adopt(AdoptRequest(session: UUID(), pid: getpid(), startedAt: 0)))
        XCTAssertEqual(try stranger.receive(timeout: 5), .error("Unexpected message"))
        XCTAssertNil(try stranger.receive(timeout: 5))
        // Not the app (`--test-no-app`): no stops either.
        let notApp = try HostConnection.open(path: socketPath, expectedListener: Self.host,
                                             version: FrameType.stopFollow.sinceVersion)
        try notApp.send(.stopFollow)
        XCTAssertEqual(try notApp.receive(timeout: 5), .error("Only Coral Terminal may answer a stop"))
        XCTAssertNil(try notApp.receive(timeout: 5))
    }

    /// The check both hosts make on each other refuses anything but this bundle's host.
    func testHostPeerRefusesAnythingButThisHost() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { close($0) } }
        XCTAssertEqual(HostPeer.refusal(fd: fds[0], hostExecutable: Self.host), "not this bundle's coral-pty-host")
        XCTAssertEqual(HostPeer.refusal(fd: -1, hostExecutable: Self.host), "no peer audit token")
    }

    // MARK: Helpers

    @discardableResult
    private func startHost(at path: String, _ extra: [String] = []) throws -> pid_t {
        let words = [Self.host, "--socket", path, "--idle-exit", "0"] + extra
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        var pid: pid_t = 0
        let result = posix_spawn(&pid, Self.host, &actions, nil, argv, environ)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        pids.append(pid)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let fd = try? HostSocket.connect(to: path, expectedListener: Self.host) {
                close(fd)
                return pid
            }
            usleep(20_000)
        }
        throw Failure("coral-pty-host didn't start")
    }

    /// Creates `session` running /bin/sh on a connection that stays attached, as a window's feed does.
    private func create(_ session: UUID, at path: String) throws -> HostConnection {
        let connection = try HostConnection.open(path: path, expectedListener: Self.host)
        let create = OpenRequest.Create(cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/bin/sh"],
                                        env: ["HOME": dir, "PS1": "$ ", "ENV": ""])
        try connection.send(.open(OpenRequest(session: session, create: create)))
        XCTAssertEqual(try connection.receive(timeout: 5),
                       .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        return connection
    }

    /// The app's stop link: it follows stops on a version 6 connection. Returns once the host has taken the
    /// subscription (a `list` round trip after it), so a stop sent next finds a follower.
    private func follow(at path: String) throws -> HostConnection {
        let (connection, early) = try subscribe(at: path)
        XCTAssertEqual(early, [], "nothing before the subscription was taken")
        return connection
    }

    /// Subscribes as `follow` does, returning whatever came before the round trip's answer (a stop already waiting
    /// sends its notice at once).
    private func subscribe(at path: String) throws -> (HostConnection, [Message]) {
        let connection = try HostConnection.open(path: path, expectedListener: Self.host,
                                                 version: FrameType.stopFollow.sinceVersion)
        try connection.send(.stopFollow)
        try connection.send(.list(ListRequest()))
        var early: [Message] = []
        while let message = try connection.receive(timeout: 5) {
            if case .sessions = message { return (connection, early) }
            early.append(message)
        }
        throw Failure("the host hung up while subscribing")
    }

    private func list(at path: String) throws -> [SessionInfo] {
        let control = try HostConnection.open(path: path, expectedListener: Self.host,
                                              version: FrameType.list.sinceVersion)
        defer { control.close() }
        return try control.list()
    }

    /// Reads output until it contains `needle`, and returns how many output bytes that took.
    private func waitForOutput(_ connection: HostConnection, _ needle: String) throws -> UInt64 {
        UInt64(try collectOutput(connection, until: needle).utf8.count)
    }

    /// Output until it contains `needle`, or with nil until the host hangs up.
    private func collectOutput(_ connection: HostConnection, until needle: String?,
                               timeout: TimeInterval = 10) throws -> String {
        var output: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while needle.map({ !String(decoding: output, as: UTF8.self).contains($0) }) ?? true {
            guard let message = try connection.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) else {
                if needle == nil { break }
                throw Failure("the host hung up before \(needle!.debugDescription)")
            }
            if case .output(let bytes) = message { output += bytes }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private func waitForExit(_ pid: pid_t, timeout: TimeInterval = 10) -> Bool {
        waitUntil(timeout: timeout) {
            guard waitpid(pid, nil, WNOHANG) == pid else { return false }
            self.pids.removeAll { $0 == pid }
            return true
        }
    }

    private func waitUntil(timeout: TimeInterval = 10, _ done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if done() { return true }
            usleep(20_000)
        }
        return false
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

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
