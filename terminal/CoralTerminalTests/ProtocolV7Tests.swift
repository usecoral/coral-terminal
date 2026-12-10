import Darwin
import Foundation
import XCTest

/// Protocol version 7 (T1.1) against a real coral-pty-host from the app under test: `signal` reaches a session's
/// foreground job and only the app may send it, and `detach` lets a window go while its session runs on. Every shell
/// runs `/bin/sh` with a scratch HOME. Only the host this test started is stopped.
final class ProtocolV7Tests: XCTestCase {
    private var dir = ""
    private var socketPath = ""
    private var hostPID: pid_t = 0

    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "v7.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        socketPath = dir + "/h.sock"
    }

    override func tearDown() {
        if hostPID > 0 {
            kill(hostPID, SIGTERM)
            var tries = 0
            while waitpid(hostPID, nil, WNOHANG) != hostPID, tries < 100 {
                usleep(20_000)
                tries += 1
            }
        }
        hostPID = 0
        try? FileManager.default.removeItem(atPath: dir)
    }

    /// An interrupt ends the job in front (a `sleep`) and leaves the shell, as ^C in the window would.
    func testSignalReachesTheForegroundJob() throws {
        try startHost()
        let session = UUID()
        let window = try create(session)
        try window.send(.input(Array("/bin/sleep 30; echo after-$((6*7))\n".utf8)))
        let control = try open(version: FrameType.signal.sinceVersion)
        try waitUntil { try control.list(session).first?.foreground?.name == "sleep" }
        try control.send(.signal(SignalRequest(session: session, signal: .interrupt)))
        // The sleep ends early; the shell goes on with the next command on its line.
        XCTAssertTrue(try output(window, until: "after-42").contains("after-42"))
        let info = try XCTUnwrap(try control.list(session).first)
        XCTAssertEqual(kill(info.pid, 0) == 0 || errno == EPERM, true, "the shell lives on")
    }

    /// A signal for a session that doesn't exist says so; only the app may signal, and only at version 7.
    func testOnlyTheAppSignalsAtVersion7() throws {
        try startHost(["--test-no-app"])
        let session = UUID()
        _ = try create(session)
        let notApp = try open(version: FrameType.signal.sinceVersion)
        try notApp.send(.signal(SignalRequest(session: session, signal: .kill)))
        XCTAssertEqual(try notApp.receive(timeout: 5), .error("Only Coral Terminal may signal a session"))
        XCTAssertNil(try notApp.receive(timeout: 5))
    }

    func testASignalForNoSessionAndAnOldClientAreRefusedClearly() throws {
        try startHost()
        let app = try open(version: FrameType.signal.sinceVersion)
        try app.send(.signal(SignalRequest(session: UUID(), signal: .interrupt)))
        XCTAssertEqual(try app.receive(timeout: 5), .error("No such session"))
        // A version 6 client never gets to send one: the host closes it with the versions named.
        let old = try open(version: 6)
        try old.send(.signal(SignalRequest(session: UUID(), signal: .interrupt)))
        XCTAssertEqual(try old.receive(timeout: 5), .error("Signalling a session needs protocol version 7"))
        XCTAssertNil(try old.receive(timeout: 5))
        // A host older than a client's version refuses it at hello, saying both.
        let newer = TerminalKit.protocolVersion + 1
        XCTAssertThrowsError(try HostConnection.open(path: socketPath, expectedListener: Self.host, version: newer)) {
            XCTAssertEqual($0 as? HostConnectionError,
                           .host(TerminalKit.versionMismatchMessage(host: TerminalKit.protocolVersion, client: newer)))
        }
    }

    /// A window that detaches leaves its session running and unattached; its input goes nowhere, and it can open the
    /// session again on the same connection.
    func testDetachLeavesTheSessionRunning() throws {
        try startHost()
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host,
                                             version: FrameType.detach.sinceVersion)
        try window.send(.open(OpenRequest(session: session, create: createRequest())))
        XCTAssertEqual(try window.receive(timeout: 5),
                       .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        let control = try open(version: FrameType.list.sinceVersion)
        try waitUntil { try control.list(session).first?.attached == true }
        try window.send(.detach)
        try waitUntil { try control.list(session).first?.attached == false }
        let info = try XCTUnwrap(try control.list(session).first)
        XCTAssertEqual(kill(info.pid, 0) == 0 || errno == EPERM, true, "still running")
        // Back again on the same connection.
        try window.send(.open(OpenRequest(session: session)))
        guard case .attached(let reply)? = try nextNonOutput(window) else { return XCTFail("not attached again") }
        XCTAssertEqual(reply.session, session)
        XCTAssertFalse(reply.created)
        try waitUntil { try control.list(session).first?.attached == true }
    }

    // MARK: Helpers

    private func startHost(_ extra: [String] = []) throws {
        let words = [Self.host, "--socket", socketPath, "--idle-exit", "0"] + extra
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        let result = posix_spawn(&hostPID, Self.host, &actions, nil, argv, environ)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        try waitUntil {
            guard let fd = try? HostSocket.connect(to: self.socketPath, expectedListener: Self.host) else { return false }
            close(fd)
            return true
        }
    }

    private func createRequest() -> OpenRequest.Create {
        .init(cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/bin/sh"],
              env: ["HOME": dir, "PS1": "$ ", "ENV": ""])
    }

    private func create(_ session: UUID) throws -> HostConnection {
        let connection = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try connection.send(.open(OpenRequest(session: session, create: createRequest())))
        XCTAssertEqual(try connection.receive(timeout: 5),
                       .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        return connection
    }

    private func open(version: Int) throws -> HostConnection {
        try HostConnection.open(path: socketPath, expectedListener: Self.host, version: version)
    }

    private func output(_ connection: HostConnection, until needle: String, timeout: TimeInterval = 10) throws -> String {
        var bytes: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while !String(decoding: bytes, as: UTF8.self).contains(needle) {
            guard let message = try connection.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) else { break }
            if case .output(let more) = message { bytes += more }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func nextNonOutput(_ connection: HostConnection) throws -> Message? {
        while let message = try connection.receive(timeout: 5) {
            if case .output = message { continue }
            return message
        }
        return nil
    }

    private func waitUntil(timeout: TimeInterval = 10, _ done: () throws -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try done() { return }
            usleep(20_000)
        }
        XCTFail("timed out")
    }
}
