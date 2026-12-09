import Darwin
import Foundation
import XCTest

/// L6, the exec hand-off: a host that execs its own binary in place (`ExecHandOff`) keeps its pid, its shells and their
/// output, with the screen model carried over in a snapshot. Against a real coral-pty-host from the app under test,
/// started with `--test-exec-on-usr1` so a signal stands in for the app's update. Only the host this test started is
/// signalled or stopped.
final class ExecHandOffTests: XCTestCase {
    private var dir = ""
    private var socketPath = ""
    private var hostPID: pid_t = 0

    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path
    private static let script = #"printf '\033[>1u'; echo before-$((1+1)); while read x; do echo got-$x; done"#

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

    func testAnExecKeepsThePidTheShellsAndTheScreen() throws {
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try window.send(.open(OpenRequest(session: session, create: createRequest())))
        _ = try collect(window, until: "before-2\r\n")
        let before = try XCTUnwrap(try openApp().list(session).first)

        XCTAssertEqual(kill(hostPID, SIGUSR1), 0)
        // The window is told, then let go of: it reopens where it was.
        var note: String?
        while note == nil, let message = try window.receive(timeout: 10) {
            if case .error(let text) = message { note = text }
        }
        XCTAssertEqual(note, HandOverNote.upgrading)
        XCTAssertNil(try window.receive(timeout: 10), "the old image closes every connection")

        let control = try waitForHost()
        let after = try XCTUnwrap(try control.list(session).first, "the session survived the exec")
        XCTAssertEqual(after.pid, before.pid)
        XCTAssertEqual(kill(after.pid, 0), 0)
        XCTAssertEqual(waitpid(hostPID, nil, WNOHANG), 0, "same host process, still running")
        XCTAssertEqual(after.outputBytes, before.outputBytes)

        // Resumed where it was: nothing printed twice, and typing reaches the same shell.
        let resumed = try HostConnection.open(path: socketPath, expectedListener: Self.host,
                                              version: FrameType.adopt.sinceVersion)
        try resumed.send(.open(OpenRequest(session: session, resumeAt: before.outputBytes)))
        XCTAssertEqual(try resumed.receive(timeout: 5),
                       .attached(AttachedReply(session: session, created: false, outputStart: before.outputBytes)))
        try resumed.send(.input(Array("one\n".utf8)))
        let text = String(decoding: try collect(resumed, until: "got-one\r\n"), as: UTF8.self)
        XCTAssertFalse(text.contains("before-2"))
        resumed.close()

        // The screen model came along: a fresh window still gets the keyboard mode set before the exec.
        let fresh = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try fresh.send(.open(OpenRequest(session: session, create: createRequest(), redraw: true)))
        guard case .attached(let reply) = try XCTUnwrap(fresh.receive(timeout: 5)) else { return XCTFail("not attached") }
        let count = Int(try XCTUnwrap(reply.redraw, "no redraw after the exec"))
        var redraw: [UInt8] = []
        while redraw.count < count, let message = try fresh.receive(timeout: 5) {
            if case .output(let bytes) = message { redraw += bytes }
        }
        let shown = String(decoding: redraw, as: UTF8.self)
        XCTAssertTrue(shown.contains("\u{1b}[=1;1u"), "kitty keyboard flags")
        XCTAssertTrue(shown.contains("got-one"))
    }

    /// Twice in a row: the second image reads the state the first one wrote.
    func testASecondExecWorksToo() throws {
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: Self.host)
        try window.send(.open(OpenRequest(session: session, create: createRequest())))
        _ = try collect(window, until: "before-2\r\n")
        window.close()
        let pid = try XCTUnwrap(try openApp().list(session).first).pid
        for _ in 0..<2 {
            XCTAssertEqual(kill(hostPID, SIGUSR1), 0)
            // lint: allow sleep-then-assert: the exec closes the socket first; waitForHost then polls for the new image
            usleep(200_000)
            XCTAssertEqual(try XCTUnwrap(try waitForHost().list(session).first).pid, pid)
        }
    }

    /// After an update the new app can't reach the old host (its code no longer matches its file), so the host notices
    /// the new binary at its path on its own (`BinaryWatch`) and replaces itself the same way. A host from a copy of
    /// the bundle, so the test can put a new file there.
    func testANewBinaryAtItsPathReplacesTheHost() throws {
        stop(hostPID)
        hostPID = 0
        let binary = try copyOfTheBundle() + "/Contents/Helpers/coral-pty-host"
        try startHost(executable: binary)
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: binary)
        try window.send(.open(OpenRequest(session: session, create: createRequest())))
        _ = try collect(window, until: "before-2\r\n")
        let before = try XCTUnwrap(try openApp(binary).list(session).first)

        // The update: a new file renamed over the old one, as an installer does.
        try FileManager.default.copyItem(atPath: Self.host, toPath: binary + ".new")
        XCTAssertEqual(rename(binary + ".new", binary), 0)
        var note: String?
        while note == nil, let message = try window.receive(timeout: 15) {
            if case .error(let text) = message { note = text }
        }
        XCTAssertEqual(note, HandOverNote.upgrading)
        let after = try XCTUnwrap(try waitForHost(binary).list(session).first, "the session survived the exec")
        XCTAssertEqual(after.pid, before.pid)
        XCTAssertEqual(waitpid(hostPID, nil, WNOHANG), 0, "same host process, still running")
    }

    /// An update copied in file by file: the host binary is whole before the rest of the bundle, and a new image would
    /// exit at once in a bundle that isn't (and every session with it). The host waits until it is.
    func testAHalfCopiedBundleIsWaitedFor() throws {
        stop(hostPID)
        hostPID = 0
        let bundle = try copyOfTheBundle()
        let binary = bundle + "/Contents/Helpers/coral-pty-host"
        try startHost(executable: binary)
        let session = UUID()
        let window = try HostConnection.open(path: socketPath, expectedListener: binary)
        try window.send(.open(OpenRequest(session: session, create: createRequest())))
        _ = try collect(window, until: "before-2\r\n")
        let pid = try XCTUnwrap(try openApp(binary).list(session).first).pid

        let macOS = bundle + "/Contents/MacOS"
        try FileManager.default.moveItem(atPath: macOS, toPath: macOS + ".later")
        try FileManager.default.copyItem(atPath: Self.host, toPath: binary + ".new")
        XCTAssertEqual(rename(binary + ".new", binary), 0)
        // Past the settle and a recheck: still the old image, still serving the window.
        try window.send(.input(Array("one\n".utf8)))
        _ = try collect(window, until: "got-one\r\n")
        XCTAssertThrowsError(try window.receive(timeout: 4), "no hand-off while the bundle isn't whole")

        // The rest arrives with no event the host watches; a recheck finds it.
        try FileManager.default.moveItem(atPath: macOS + ".later", toPath: macOS)
        var note: String?
        while note == nil, let message = try window.receive(timeout: 15) {
            if case .error(let text) = message { note = text }
        }
        XCTAssertEqual(note, HandOverNote.upgrading)
        XCTAssertEqual(try XCTUnwrap(try waitForHost(binary).list(session).first).pid, pid)
    }

    // MARK: Harness

    private func openApp(_ executable: String = ExecHandOffTests.host) throws -> HostConnection {
        try HostConnection.open(path: socketPath, expectedListener: executable, version: FrameType.list.sinceVersion)
    }

    /// `Coral Terminal.app` copied into the test's folder with only what a host needs: its Info.plist, its own binary,
    /// and the app's executable as a link to the app under test, which is the app it then serves. Returns its path.
    private func copyOfTheBundle() throws -> String {
        let files = FileManager.default
        let real = try XCTUnwrap(realpath(dir, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) })
        let bundle = real + "/Copy.app"
        let app = Bundle.main.bundleURL.path
        let executable = try XCTUnwrap(Bundle.main.executablePath)
        try files.createDirectory(atPath: bundle + "/Contents/MacOS", withIntermediateDirectories: true)
        try files.createDirectory(atPath: bundle + "/Contents/Helpers", withIntermediateDirectories: true)
        try files.copyItem(atPath: app + "/Contents/Info.plist", toPath: bundle + "/Contents/Info.plist")
        try files.createSymbolicLink(atPath: bundle + "/Contents/MacOS/" + (executable as NSString).lastPathComponent,
                                     withDestinationPath: executable)
        try files.copyItem(atPath: Self.host, toPath: bundle + "/Contents/Helpers/coral-pty-host")
        return bundle
    }

    /// The new image's socket, once it listens again.
    private func waitForHost(_ executable: String = ExecHandOffTests.host, timeout: TimeInterval = 10) throws -> HostConnection {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let connection = try? openApp(executable), (try? connection.list()) != nil { return connection }
            usleep(50_000) // lint: allow sleep-then-assert: polls for the new image's socket
        }
        throw Failure("the host didn't come back after its exec")
    }

    private func createRequest() -> OpenRequest.Create {
        .init(cwd: dir, cols: 100, rows: 30, termProgramVersion: "0.1.0", argv: ["/bin/sh", "-c", Self.script],
              env: ["HOME": dir, "ENV": ""])
    }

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

    private func startHost(executable: String = ExecHandOffTests.host) throws {
        let words = [executable, "--socket", socketPath, "--idle-exit", "0", "--test-exec-on-usr1"]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        let result = posix_spawn(&hostPID, executable, &actions, nil, argv, environ)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        _ = try waitForHost(executable, timeout: 5)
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
