import Darwin
import Foundation
import XCTest

/// Protocol version 3 (T1.1) against a real coral-pty-host from the app under test: `list` describes sessions from the
/// kernel, `scrollback` hands back exactly what a session printed, and only the app at version 3 gets either. Every
/// shell runs `/bin/sh` or `zsh -f` with a scratch HOME. Only the host this test started is stopped.
final class ProtocolV3Tests: XCTestCase {
    private var dir = ""
    private var socketPath = ""
    private var hostPID: pid_t = 0

    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path
    /// What a host's ring holds of each session.
    private static let ringBytes = SharedRing.defaultCapacity
    private static let refusedVersion = "Listing sessions and reading their output needs protocol version 3"

    override func setUpWithError() throws {
        // A short folder: Unix socket paths are limited to 103 bytes.
        var template = Array((NSTemporaryDirectory() + "ct.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        socketPath = dir + "/run/h.sock"
    }

    override func tearDown() {
        if hostPID > 0 { stop(hostPID) }
        hostPID = 0
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: List

    /// A zsh session: its own pid, then the foreground job and folder as they change, and whether a window is attached.
    func testListDescribesASessionItsForegroundAndFolder() throws {
        try startHost()
        let folder = dir + "/work dir"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        let realFolder = try XCTUnwrap(realPath(folder))
        let session = UUID()
        // Attached like a window.
        let window = try create(session, ["/bin/zsh", "-f"])
        let control = try openApp()

        // Until zsh runs: the child is still a copy of the host between fork and exec.
        var info = try waitForInfo(control, session) { $0.foreground?.path == "/bin/zsh" }
        XCTAssertEqual(info.id, session)
        XCTAssertGreaterThan(info.pid, 0)
        XCTAssertEqual(kill(info.pid, 0), 0, "the session's own child")
        XCTAssertTrue(info.attached)
        XCTAssertEqual(info.startedAt, Date().timeIntervalSince1970, accuracy: 60)
        XCTAssertEqual(info.foreground, ForegroundProcess(pid: info.pid, name: "zsh", path: "/bin/zsh"))
        XCTAssertEqual(info.cwd, try XCTUnwrap(realPath(dir)))

        try window.send(.input(Array("cd \(Shell.quote(folder)) && echo c''d-done\n".utf8)))
        try waitForOutput(window, "cd-done")
        info = try waitForInfo(control, session) { $0.cwd == realFolder }

        try window.send(.input(Array("/bin/sleep 30\n".utf8)))
        info = try waitForInfo(control, session) { $0.foreground?.name == "sleep" }
        let sleep = try XCTUnwrap(info.foreground)
        XCTAssertEqual(sleep.path, "/bin/sleep")
        XCTAssertNotEqual(sleep.pid, info.pid, "a job of its own")
        XCTAssertEqual(info.cwd, realFolder, "the foreground job's folder")

        // ^C ends the job and the shell is in front again; the output count only grows.
        try window.send(.input([3]))
        let back = try waitForInfo(control, session) { $0.foreground?.pid == $0.pid }
        XCTAssertGreaterThanOrEqual(back.outputBytes, info.outputBytes)
        XCTAssertGreaterThan(back.outputBytes, 0)
        window.close()
        _ = try waitForInfo(control, session) { !$0.attached }

        // Every session at once, and nothing for one that doesn't exist.
        let other = UUID()
        try create(other, ["/bin/sh"]).close()
        XCTAssertEqual(Set(try control.list().map(\.id)), [session, other])
        XCTAssertEqual(try control.list(UUID()), [])
    }

    /// A shell that just exited is still listed while its PTY drains (held open by `--test-hold-drain`); everything
    /// that needed its processes is nil, and the host carries on.
    func testDescribingASessionWhoseShellJustExited() throws {
        try startHost(args: ["--idle-exit", "0", "--test-hold-drain"])
        let session = UUID()
        try create(session, ["/bin/sh", "-c", "exit 0"]).close()
        let control = try openApp()
        let info = try waitForInfo(control, session) { $0.foreground == nil && $0.cwd == nil }
        XCTAssertFalse(info.attached)
        // Gone once the drain is over (2 s).
        let deadline = Date().addingTimeInterval(10)
        while try !control.list(session).isEmpty {
            guard Date() < deadline else { return XCTFail("the session never ended") }
            usleep(50_000)
        }
        XCTAssertEqual(try openApp().list(), [])
    }

    // MARK: Scrollback

    /// Offsets are positions in the whole output stream: a short session gives back exactly what it printed, and one
    /// that printed more than the ring holds gives back exactly its newest 256 KiB, whole or in pieces.
    func testScrollbackReturnsExactlyWhatWasPrinted() throws {
        try startHost()
        let control = try openApp()

        let small = UUID()
        try create(small, ["/bin/sh", "-c", "printf 'hello-%s\\n' 42; exec /bin/sleep 30"]).close()
        _ = try waitForInfo(control, small) { $0.outputBytes == 10 }
        XCTAssertEqual(try control.scrollback(small, from: 0),
                       ScrollbackChunk(session: small, start: 0, bytes: Array("hello-42\r\n".utf8)))
        XCTAssertEqual(try control.scrollback(small, from: 6, limit: 2).bytes, Array("42".utf8))
        XCTAssertEqual(try control.scrollback(small, from: 10), ScrollbackChunk(session: small, start: 10, bytes: []))
        XCTAssertEqual(try control.scrollback(small, from: 1 << 40), ScrollbackChunk(session: small, start: 10, bytes: []),
                       "never past the end")

        // About 340 KiB, so the ring has wrapped. Output processing is off so the PTY passes seq's bytes unchanged:
        // with onlcr, macOS writes "\r\r\n" for a newline that meets a full output queue (a busy host reads late),
        // so what the PTY delivers, and the host keeps, is a few bytes longer than seq printed.
        let big = UUID()
        let expected = Array((1...60000).map { "\($0)\n" }.joined().utf8)
        XCTAssertGreaterThan(expected.count, Self.ringBytes)
        try create(big, ["/bin/sh", "-c", "/bin/stty -opost; /usr/bin/seq 1 60000; exec /bin/sleep 30"]).close()
        _ = try waitForInfo(control, big, timeout: 20) { $0.outputBytes == UInt64(expected.count) }
        let oldest = expected.count - Self.ringBytes
        let held = Array(expected[oldest...])

        let whole = try control.scrollback(big, from: 0, limit: Int.max)
        XCTAssertEqual(whole.start, UInt64(oldest), "clipped to what the ring still holds")
        XCTAssertEqual(whole.bytes, held)

        var pieces: [UInt8] = []
        var next = UInt64(oldest)
        while true {
            let chunk = try control.scrollback(big, from: next, limit: 100_000)
            XCTAssertEqual(chunk.start, next)
            XCTAssertLessThanOrEqual(chunk.bytes.count, 100_000)
            if chunk.bytes.isEmpty { break }
            pieces += chunk.bytes
            next += UInt64(chunk.bytes.count)
        }
        XCTAssertEqual(pieces, held)
        XCTAssertEqual(next, UInt64(expected.count))
        XCTAssertEqual(try control.scrollback(big, from: 300_000, limit: 1234).bytes, Array(expected[300_000..<301_234]))

        XCTAssertThrowsError(try control.scrollback(UUID(), from: 0)) {
            XCTAssertEqual($0 as? HostConnectionError, .host("No such session"))
        }
    }

    // MARK: Who may ask

    /// A connection that greeted below 3 gets an error and is closed, like any refused request; the host goes on.
    func testAClientBelowVersion3IsRefused() throws {
        try startHost()
        let session = UUID()
        try create(session, ["/bin/sh"]).close()
        let requests: [Message] = [.list(ListRequest()), .scrollback(ScrollbackRequest(session: session, from: 0))]
        for version in [1, 2] {
            for request in requests {
                let old = try HostConnection.open(path: socketPath, expectedListener: Self.host, version: version)
                try old.send(request)
                XCTAssertEqual(try old.receive(timeout: 5), .error(Self.refusedVersion), "version \(version)")
                XCTAssertNil(try old.receive(timeout: 5))
            }
        }
        let v2 = try HostConnection.open(path: socketPath, expectedListener: Self.host, version: 2)
        XCTAssertThrowsError(try v2.list()) { XCTAssertEqual($0 as? HostConnectionError, .host(Self.refusedVersion)) }
        XCTAssertEqual(try openApp().list().map(\.id), [session])
    }

    /// Only the host sends answers: a client that sends one is cut off like any unexpected message.
    func testAnAnswerFromAClientIsUnexpected() throws {
        try startHost()
        for answer: Message in [.sessions([]), .scrollbackChunk(ScrollbackChunk(session: UUID(), start: 0, bytes: []))] {
            let client = try openApp()
            try client.send(answer)
            XCTAssertEqual(try client.receive(timeout: 5), .error("Unexpected message"))
            XCTAssertNil(try client.receive(timeout: 5))
        }
    }

    /// A peer that isn't the app may never list or read output. `--test-no-app` makes the host treat this test, which
    /// runs inside the app, as such a peer.
    func testAPeerThatIsntTheAppIsRefused() throws {
        try startHost(args: ["--idle-exit", "0", "--test-no-app"])
        let session = UUID()
        try create(session, ["/bin/sh"]).close()
        let requests: [Message] = [.list(ListRequest()), .list(ListRequest(session: session)),
                                   .scrollback(ScrollbackRequest(session: session, from: 0))]
        for request in requests {
            let peer = try openApp()
            try peer.send(request)
            XCTAssertEqual(try peer.receive(timeout: 5), .error("Only Coral Terminal may list sessions or read their output"))
            XCTAssertNil(try peer.receive(timeout: 5))
        }
        // Attaching isn't one of the app-only frames (the socket lets no such peer in at all outside the tests).
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try window.send(.open(OpenRequest(session: session)))
        XCTAssertEqual(try window.receive(timeout: 5), .attached(AttachedReply(session: session, created: false, outputStart: 0)))
    }

    /// Clients of versions 1 and 2 (a window on output frames, the app's watch) are served by a version 3 host as
    /// before.
    func testOlderClientsStillWork() throws {
        try startHost()
        let v1 = HostConnection(fd: try HostSocket.connect(to: socketPath, expectedListener: Self.host))
        try v1.send(.hello(version: 1))
        XCTAssertEqual(try v1.receive(timeout: 5), .hello(version: UInt16(TerminalKit.protocolVersion)))
        let session = UUID()
        try v1.send(.open(OpenRequest(session: session, create: createRequest(["/bin/sh", "-c", "echo v1-$((40+1))"]))))
        XCTAssertEqual(try v1.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        var output: [UInt8] = []
        var code: Int32?
        while code == nil, let message = try v1.receive(timeout: 10) {
            if case .output(let bytes) = message { output += bytes }
            if case .exit(let value) = message { code = value }
        }
        XCTAssertEqual(code, 0)
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("v1-41"))

        let watched = UUID()
        try create(watched, ["/bin/sh"]).close()
        let v2 = try HostConnection.open(path: socketPath, expectedListener: Self.host, version: 2)
        try v2.send(.watch(WatchRequest(session: watched)))
        XCTAssertEqual(try v2.receive(timeout: 5), .inputMode(password: false))
    }

    // MARK: Harness

    private func openApp() throws -> HostConnection {
        try HostConnection.open(path: socketPath, expectedListener: Self.host, version: FrameType.list.sinceVersion)
    }

    private func createRequest(_ argv: [String]) -> OpenRequest.Create {
        .init(cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: argv,
              env: ["HOME": dir, "ZDOTDIR": dir, "PS1": "$ ", "ENV": "", "BASH_SILENCE_DEPRECATION_WARNING": "1"])
    }

    /// Creates `session` running `argv` on a version 1 connection, which stays attached until closed.
    @discardableResult
    private func create(_ session: UUID, _ argv: [String]) throws -> HostConnection {
        let connection = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try connection.send(.open(OpenRequest(session: session, create: createRequest(argv))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        return connection
    }

    /// Lists `session` until `done` holds.
    private func waitForInfo(_ control: HostConnection, _ session: UUID, timeout: TimeInterval = 10,
                             until done: (SessionInfo) -> Bool) throws -> SessionInfo {
        let deadline = Date().addingTimeInterval(timeout)
        var last: SessionInfo?
        while Date() < deadline {
            last = try control.list(session).first
            if let last, done(last) { return last }
            usleep(20_000)
        }
        throw Failure("never got the expected description; last \(String(describing: last))")
    }

    private func waitForOutput(_ connection: HostConnection, _ needle: String, timeout: TimeInterval = 10) throws {
        var output: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while !String(decoding: output, as: UTF8.self).contains(needle) {
            guard let message = try connection.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) else {
                throw Failure("the host hung up before \(needle.debugDescription)")
            }
            if case .output(let bytes) = message { output += bytes }
        }
    }

    private func startHost(args: [String] = ["--idle-exit", "0"]) throws {
        let words = [Self.host, "--socket", socketPath] + args
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        let result = posix_spawn(&hostPID, Self.host, &actions, nil, argv, environ)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let fd = try? HostSocket.connect(to: socketPath, expectedListener: Self.host) {
                close(fd)
                return
            }
            usleep(20_000)
        }
        throw Failure("coral-pty-host didn't start")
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

    private func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
