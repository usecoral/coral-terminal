import Darwin
import Foundation
import XCTest

/// T4.1: a window with an empty surface gets the screen redrawn from the host's own copy of it (`ScreenModel`), against
/// a real coral-pty-host from the app under test: modes set long before the ring's oldest byte survive, and the output
/// after the redraw goes on from exactly where it stands, on frames and on the ring. Every shell is `/bin/sh` with a
/// scratch HOME. Only the host this test started is stopped.
final class RedrawTests: XCTestCase {
    private var dir = ""
    private var socketPath = ""
    private var hostPID: pid_t = 0

    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path
    /// Kitty keyboard flags 1 (disambiguate), as Claude Code and Codex push them, and bracketed paste.
    private static let modes = #"printf '\033[>1u\033[?2004h'"#
    /// Over `SharedRing.defaultCapacity` of lines after the modes, so the raw replay no longer holds them.
    private static let flood = #"i=0; while [ $i -lt 4000 ]; do echo "line-$i-................................................................"; i=$((i+1)); done"#
    private static let script = "\(modes); \(flood); echo done-$((1+1)); read x; echo got-$x; exec sleep 60"

    override func setUpWithError() throws {
        // A short folder: Unix socket paths are limited to 103 bytes.
        var template = Array((NSTemporaryDirectory() + "ct.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        socketPath = dir + "/run/h.sock"
        try startHost()
    }

    override func tearDown() {
        if hostPID > 0 { stop(hostPID) }
        hostPID = 0
        try? FileManager.default.removeItem(atPath: dir)
    }

    func testARedrawKeepsModesTheReplayLostAndOutputGoesOnAfterIt() throws {
        let session = try createAndWait()

        // The raw replay starts after the modes: this is what a reattached window missed before T4.1.
        let replay = try open(session, redraw: nil)
        let replayed = try collect(replay, until: "done-2")
        XCTAssertFalse(replayed.contains(Array("\u{1b}[>1u".utf8)), "the ring still holds the modes; flood more")
        replay.close()

        let window = try open(session, redraw: true)
        guard case .attached(let reply) = try XCTUnwrap(window.receive(timeout: 5)) else { return XCTFail("not attached") }
        let count = Int(try XCTUnwrap(reply.redraw, "no redraw"))
        let start = try XCTUnwrap(reply.outputStart)
        XCTAssertGreaterThan(start, UInt64(SharedRing.defaultCapacity))
        var redraw: [UInt8] = []
        while redraw.count < count, let message = try window.receive(timeout: 5) {
            if case .output(let bytes) = message { redraw += bytes }
        }
        XCTAssertEqual(redraw.count, count, "the redraw comes in output frames of exactly the length the reply says")
        XCTAssertTrue(redraw.contains(Self.kittyFlags), "kitty keyboard flags")
        XCTAssertTrue(redraw.contains(Array("\u{1b}[?2004h".utf8)), "bracketed paste")
        let text = String(decoding: redraw, as: UTF8.self)
        XCTAssertTrue(text.contains("done-2"))
        XCTAssertTrue(text.contains("line-3999-"))

        // What the shell prints next follows the redraw, and nothing of it is in the redraw already.
        try window.send(.input(Array("hi\n".utf8)))
        let after = try collect(window, until: "got-hi\r\n")
        XCTAssertFalse(String(decoding: after, as: UTF8.self).contains("done-2"))
        let info = try XCTUnwrap(try openApp().list(session).first)
        XCTAssertEqual(info.outputBytes, start + UInt64(after.count), "the redraw stands for no offset")
    }

    func testARingWindowGetsTheRedrawThenReadsOnFromTheRing() throws {
        let session = try createAndWait()
        let window = try openApp()
        try window.send(.open(OpenRequest(session: session, create: createRequest(), ring: true, redraw: true)))
        guard case .attached(let reply) = try XCTUnwrap(window.receive(timeout: 5)) else { return XCTFail("not attached") }
        let count = Int(try XCTUnwrap(reply.redraw, "no redraw"))
        var redraw: [UInt8] = []
        var ringStart: UInt64?
        // The ring frame comes first, so its fds never wait behind a long redraw.
        while ringStart == nil || redraw.count < count, let message = try window.receive(timeout: 5) {
            switch message {
            case .output(let bytes): redraw += bytes
            case .ring(let start): ringStart = start
            default: break
            }
        }
        XCTAssertEqual(redraw.count, count)
        XCTAssertTrue(redraw.contains(Self.kittyFlags))
        XCTAssertEqual(ringStart, reply.outputStart, "the ring starts where the redraw stands")
    }

    /// Mid-flood, the redraw and the output after it meet exactly: the line the redraw ends in goes on in the next
    /// output, and no line is in both. The gather thread is held while the main queue catches up (`Gather.pauseModel`).
    func testARedrawMidFloodLinesUpWithTheOutputAfterIt() throws {
        let session = UUID()
        let first = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try first.send(.open(OpenRequest(session: session, create: createRequest(
            ["/bin/sh", "-c", "echo go; exec /usr/bin/seq -f n%g 1 50000000"]))))
        _ = try collect(first, until: "n1000\r\n")
        first.close()
        // lint: allow sleep-then-assert: lets the flood run on with no window; any amount of it will do
        usleep(300_000)

        let window = try open(session, redraw: true)
        guard case .attached(let reply) = try XCTUnwrap(window.receive(timeout: 5)) else { return XCTFail("not attached") }
        let count = Int(try XCTUnwrap(reply.redraw, "no redraw"))
        var output: [UInt8] = []
        while output.count < count + 64 * 1024, let message = try window.receive(timeout: 5) {
            if case .output(let bytes) = message { output += bytes }
        }
        window.close()
        let redraw = String(decoding: output[..<count], as: UTF8.self)
        let after = String(decoding: output[count...], as: UTF8.self)
        // The output after the redraw: the rest of the line it ended in, then whole lines.
        let afterLines = after.components(separatedBy: "\r\n")
        let next = try XCTUnwrap(Int(afterLines[1].dropFirst()), "no whole line after the redraw: \(after.prefix(80))")
        let tokens = redraw.matches(of: /n[0-9]*/).map { String($0.output) }
        let last = try XCTUnwrap(tokens.last)
        if afterLines[0].hasPrefix("n") {
            // The redraw ended between lines.
            XCTAssertEqual(afterLines[0], "n\(next - 1)")
            XCTAssertEqual(last, "n\(next - 2)")
        } else {
            XCTAssertEqual(last + afterLines[0], "n\(next - 1)", "the line the redraw ends in goes on after it")
        }
        XCTAssertTrue(tokens.contains("n\(next - 2)"))
        XCTAssertFalse(tokens.contains("n\(next)"), "a line in both the redraw and the output after it")
    }

    /// A shell that stopped in the middle of a sequence: the redraw ends with the sequence's start, so the rest of it,
    /// printed after the window attached, finishes it there instead of showing up as text.
    func testARedrawEndsWithAnUnfinishedSequence() throws {
        let session = UUID()
        let first = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try first.send(.open(OpenRequest(session: session, create: createRequest(
            ["/bin/sh", "-c", #"printf 'ready\n\033]0;half-'; read x; printf 'title\007done\n'; exec sleep 60"#]))))
        _ = try collect(first, until: "ready")
        first.close()

        let window = try open(session, redraw: true)
        guard case .attached(let reply) = try XCTUnwrap(window.receive(timeout: 5)) else { return XCTFail("not attached") }
        let count = Int(try XCTUnwrap(reply.redraw, "no redraw"))
        var output: [UInt8] = []
        while output.count < count, let message = try window.receive(timeout: 5) {
            if case .output(let bytes) = message { output += bytes }
        }
        XCTAssertTrue(Array(output[..<count]).hasSuffix(Array("\u{1b}]0;half-".utf8)),
                      "the redraw ends with the title's start: \(String(decoding: output.suffix(40), as: UTF8.self).debugDescription)")
    }

    /// An older window asks for no redraw and gets the replay, from the oldest byte the ring holds.
    func testAWindowThatAsksForNoRedrawGetsTheReplay() throws {
        let session = try createAndWait()
        let window = try open(session, redraw: nil)
        guard case .attached(let reply) = try XCTUnwrap(window.receive(timeout: 5)) else { return XCTFail("not attached") }
        XCTAssertNil(reply.redraw)
        let info = try XCTUnwrap(try openApp().list(session).first)
        XCTAssertEqual(reply.outputStart, info.outputBytes - UInt64(SharedRing.defaultCapacity))
    }

    // MARK: Harness

    private static let kittyFlags = Array("\u{1b}[=1;1u".utf8)

    /// Starts the script on a connection that leaves once it printed everything, as a closed window would.
    private func createAndWait() throws -> UUID {
        let session = UUID()
        let first = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try first.send(.open(OpenRequest(session: session, create: createRequest(["/bin/sh", "-c", Self.script]))))
        _ = try collect(first, until: "done-2")
        first.close()
        return session
    }

    private func open(_ session: UUID, redraw: Bool?) throws -> HostConnection {
        let connection = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try connection.send(.open(OpenRequest(session: session, create: createRequest(), redraw: redraw)))
        return connection
    }

    private func openApp() throws -> HostConnection {
        try HostConnection.open(path: socketPath, expectedListener: Self.host, version: FrameType.ring.sinceVersion)
    }

    private func createRequest(_ argv: [String]? = nil) -> OpenRequest.Create {
        .init(cwd: dir, cols: 100, rows: 30, termProgramVersion: "0.1.0", argv: argv,
              env: ["HOME": dir, "ENV": ""])
    }

    /// Output frames until `needle` shows.
    private func collect(_ connection: HostConnection, until needle: String, timeout: TimeInterval = 20) throws -> [UInt8] {
        var output: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while !String(decoding: output, as: UTF8.self).contains(needle) {
            guard let message = try connection.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) else {
                throw Failure("the host hung up or went quiet before \(needle.debugDescription)")
            }
            if case .output(let bytes) = message { output += bytes }
        }
        return output
    }

    private func startHost() throws {
        let words = [Self.host, "--socket", socketPath, "--idle-exit", "0"]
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
            usleep(20_000) // lint: allow sleep-then-assert: polls for the host's socket, then connects
        }
        throw Failure("coral-pty-host didn't start")
    }

    private func stop(_ pid: pid_t) {
        kill(pid, SIGTERM)
        for _ in 0..<100 {
            if waitpid(pid, nil, WNOHANG) == pid { return }
            usleep(20_000) // lint: allow sleep-then-assert: polls for the host's exit
        }
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

private extension Array where Element == UInt8 {
    func hasSuffix(_ suffix: [UInt8]) -> Bool { count >= suffix.count && self[(count - suffix.count)...].elementsEqual(suffix) }

    func contains(_ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, needle.count <= count else { return needle.isEmpty }
        return (0...(count - needle.count)).contains { self[$0..<($0 + needle.count)].elementsEqual(needle) }
    }
}
