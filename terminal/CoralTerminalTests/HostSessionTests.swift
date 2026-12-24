@testable import CoralTerminal
import Darwin
import Foundation
import TerminalKitRing
import XCTest

/// End to end against the coral-pty-host built into the app under test: each window is a connection of its own that
/// opens its session the way a window's `HostFeed` does (`WindowClient`), on a /bin/sh session in a host this test
/// started. The test runs inside the app, so every connection is the app's. Only pids the test started are killed.
final class HostSessionTests: XCTestCase {
    private var dir = ""
    private var socketPath = ""
    private var hostPID: pid_t = 0
    private var clients: [WindowClient] = []

    private static func helper(_ name: String) -> String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)").path
    }

    private static let host = helper("coral-pty-host")

    override func setUpWithError() throws {
        // A short folder: Unix socket paths are limited to 103 bytes.
        var template = Array((NSTemporaryDirectory() + "ct.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        socketPath = dir + "/run/h.sock"
    }

    override func tearDown() {
        for client in clients { client.hangUp() }
        clients = []
        if hostPID > 0 { stop(hostPID) }
        hostPID = 0
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: A window's session

    func testIdentityResizeAndExitCode() throws {
        // Without readline: each time it starts reading a line, readline reads the PTY's size and writes it straight
        // back (TIOCGWINSZ then TIOCSWINSZ), so a resize landing between the two is undone by the shell itself after
        // the host applied it. Under load that window gets hit and the PTY keeps the old size.
        let session = try createShell(["/bin/sh", "--noediting"])
        let client = try attach(session)
        try client.waitFor("$ ")
        client.type("echo $TERM_PROGRAM-$CORAL_TERMINAL_TAB\n")
        try client.waitFor("CoralTerminal-\(session.uuidString)")

        client.type("stty size\n")
        try client.waitFor("24 80")
        client.resize(cols: 100, rows: 40)
        // The size travels window → host → the session's PTY once; a busy Mac can take longer than one fixed pause,
        // so ask again until it lands.
        try client.waitFor("40 100", retyping: "stty size\n")

        client.type("exit 3\n")
        // The exit frame is how the window learns its shell ended, and with what.
        XCTAssertEqual(try client.waitForEnd(), 3)
    }

    func testLauncherMarkersAndTokensNeverReachTheShell() throws {
        // As if a dev build were started from a Claude Code session inside iTerm2 and tmux.
        try startHost(env: [
            "CLAUDECODE": "1", "CLAUDE_CODE_CHILD_SESSION": "1", "CLAUDE_CODE_MESSAGING_TOKEN": "secret-token",
            "ITERM_SESSION_ID": "w0t0p0", "TERM_SESSION_ID": "w0t0p0", "TMUX": "/tmp/tmux-501/default,1,0",
            "WARP_TERMINAL_SESSION_UUID": "x", "GHOSTTY_SURFACE_ID": "1", "CORAL_KEPT": "kept",
        ])
        let client = try attach(try createShell())
        try client.waitFor("$ ")
        // The environment is an allowlist now: an unknown variable of the host's doesn't arrive either.
        client.type("env | grep -cE '^(CLAUDE|ITERM_|TERM_SESSION_ID|TMUX|WARP_|GHOSTTY_)'; echo \"k=${CORAL_KEPT-unset}\"\n")
        try client.waitFor("0\r\nk=unset")
    }

    /// Whoever started the host, its shells get only the allowlist from it (`ShellEnvironment`), plus the app's
    /// checked locale. `DYLD_*` is in the host's environment too, but dyld hides it from a platform binary such as
    /// `env` either way; `HostXPCTests.testTheShellEnvironmentIsAnAllowlist` covers it.
    func testOnlyTheAllowlistAndTheAppsLocaleReachTheShell() throws {
        try startHost(env: [
            "GH_TOKEN": "ghp_secret", "CLAUDE_CODE_MESSAGING_TOKEN": "secret", "DYLD_FALLBACK_LIBRARY_PATH": dir,
            "BASH_ENV": dir + "/x", "LANG": "fr_FR.UTF-8", "LC_ALL": "fr_FR.UTF-8", "XDG_DATA_DIRS": dir, "CORAL_KEPT": "1",
            "SSH_AUTH_SOCK": dir + "/agent",
        ])
        let control = try openControl()
        let env = try environment(from: control, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/usr/bin/env"],
            locale: ["LANG": "he_IL.UTF-8", "LC_TIME": "en_GB.UTF-8", "PATH": "/evil", "LC_ALL": "../x",
                     "LC_CTYPE": "a\nb", "LC_lower": "C"]))
        let allowed: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PATH", "SSH_AUTH_SOCK",
                                    "__CF_USER_TEXT_ENCODING", "CORAL_TERMINAL_SHELL_INTEGRATION", "TERM", "COLORTERM",
                                    "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "CORAL_TERMINAL_TAB", "LANG", "LC_TIME"]
        XCTAssertTrue(Set(env.keys).isSubset(of: allowed), "unexpected: \(Set(env.keys).subtracting(allowed).sorted())")
        XCTAssertEqual(env["LANG"], "he_IL.UTF-8")
        XCTAssertEqual(env["LC_TIME"], "en_GB.UTF-8")
        XCTAssertEqual(env["PATH"], ProcessInfo.processInfo.environment["PATH"])
        XCTAssertEqual(env["SSH_AUTH_SOCK"], dir + "/agent")
        XCTAssertEqual(env["TERM_PROGRAM"], "CoralTerminal")

        // A client from before the locale field: the shell still starts, with no LANG (the host's isn't passed on).
        let old = UUID()
        let json = #"{"session":"\#(old.uuidString)","create":{"cwd":"/","cols":80,"rows":24,"termProgramVersion":"0.1.0","argv":["/usr/bin/env"]}}"#
        try writeAll(control.fd, try Frame(.open, Array(json.utf8)).encoded())
        XCTAssertEqual(try control.receive(timeout: 5), .attached(AttachedReply(session: old, created: true, outputStart: 0)))
        let (output, code) = try collectUntilExit(control)
        XCTAssertEqual(code, 0)
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.contains("CORAL_TERMINAL_TAB=\(old.uuidString)"), text)
        XCTAssertFalse(text.contains("LANG="), text)
        XCTAssertFalse(text.contains("LC_ALL="), text)
    }

    func testShellKilledBySignalReports128PlusSignal() throws {
        let client = try attach(try createShell())
        try client.waitFor("$ ")
        client.type("kill -9 $$\n")
        XCTAssertEqual(try client.waitForEnd(), 128 + 9)
    }

    func testEveryByteValuePassesBothWays() throws {
        let client = try attach(try createShell())
        try client.waitFor("$ ")
        let file = Shell.quote(dir + "/bytes")
        client.type("stty raw -echo; echo RE''ADY; head -c 256 > \(file); stty sane; echo DO''NE\n")
        try client.waitFor("READY")
        client.type(Array(0...255))
        try client.waitFor("DONE")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: dir + "/bytes")), Data(Array(0...255)))

        // From a script: an interactive bash 3.2 can print "child setpgid" as it starts cat, in among the bytes.
        try Data("stty raw -echo; printf START; cat \(file); printf END; stty sane\n".utf8).write(to: URL(fileURLWithPath: dir + "/send"))
        client.type("/bin/sh \(Shell.quote(dir + "/send"))\n")
        let between = try client.waitFor("START", then: "END")
        XCTAssertEqual(between, Array(0...255))
    }

    func testSessionOutlivesItsClientAndReplays() throws {
        let session = try createShell()
        let first = try attach(session)
        try first.waitFor("$ ")
        first.type("echo mark-$((40+2))\n")
        try first.waitFor("mark-42")
        // The window closed: its feed hangs up and the session runs on.
        first.hangUp()

        let second = try attach(session)
        try second.waitFor("mark-42")
        second.type("echo next-$((5+5))\n")
        try second.waitFor("next-10")
    }

    /// The app dies mid-write: its connection ends inside a frame, with the shell still printing to it. The session
    /// runs on and takes the next window.
    func testClientKilledHardLeavesTheSessionRunning() throws {
        let session = try createShell()
        let first = try attach(session)
        try first.waitFor("$ ")
        first.type("yes | head -c 4000000; echo mark-$((40+3))\n")
        try first.waitFor("y\r\ny\r\n")
        first.dieMidFrame()

        let second = try attach(session)
        try second.waitFor("mark-43")
        second.type("echo next-$((5+6))\n")
        try second.waitFor("next-11")
    }

    func testCloseEndsTheSession() throws {
        let session = try createShell()
        let client = try attach(session)
        try client.waitFor("$ ")
        let control = try openControl()
        try control.send(.close(CloseRequest(session: session)))
        XCTAssertEqual(try client.waitForEnd(), 128 + SIGHUP)
        try control.send(.open(OpenRequest(session: session)))
        XCTAssertEqual(try control.receive(timeout: 5), .error("No such session"))
    }

    func testOpeningAnAttachedSessionTakesItOver() throws {
        let session = try createShell()
        let first = try attach(session)
        try first.waitFor("$ ")
        first.type("echo mark-$((1+1))\n")
        try first.waitFor("mark-2")

        let second = try attach(session)
        try first.waitForError("Attached elsewhere")
        // Not an ended session: no exit frame, so its window stays open to show the message.
        XCTAssertNil(try first.waitForEnd())
        try second.waitFor("mark-2")
        second.type("echo next-$((2+2))\n")
        try second.waitFor("next-4")
    }

    func testCloseBeforeCreateLeavesNoShell() throws {
        try startHost()
        let session = UUID()
        let control = try openControl()
        // The window closed before its feed got to create the session.
        try control.send(.close(CloseRequest(session: session)))
        try control.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/bin/sh"], env: ["HOME": dir]))))
        XCTAssertEqual(try control.receive(timeout: 5), .error("That session was closed"))
        try control.send(.open(OpenRequest(session: session)))
        XCTAssertEqual(try control.receive(timeout: 5), .error("No such session"))

        // A session that was running is buried too once closed.
        let running = try createShell()
        try control.send(.close(CloseRequest(session: running)))
        // lint: allow sleep-then-assert: the close must land before the open, and the host gives no signal for it
        usleep(300_000)
        try control.send(.open(OpenRequest(session: running, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/bin/sh"], env: ["HOME": dir]))))
        XCTAssertEqual(try control.receive(timeout: 5), .error("That session was closed"))
    }

    func testFailedOpenDetachesFromTheOldSession() throws {
        try startHost()
        let session = UUID()
        let control = try openControl()
        try control.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/bin/sh"],
            env: ["HOME": dir, "PS1": "$ ", "ENV": ""]))))
        XCTAssertEqual(try control.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        try control.send(.input(Array("touch before\n".utf8)))
        try waitForFile(dir + "/before")

        try control.send(.open(OpenRequest(session: UUID())))
        while let message = try control.receive(timeout: 5) {
            if case .error(let text) = message {
                XCTAssertEqual(text, "No such session")
                break
            }
        }
        try control.send(.input(Array("touch after\n".utf8)))
        try control.send(.resize(WindowSize(cols: 10, rows: 5)))
        // lint: allow sleep-then-assert: proves the shell ran nothing, which only waiting can show
        usleep(500_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/after"))
    }

    func testSlowClientIsDroppedWithoutStallingOthers() throws {
        try startHost()
        // Floods the host and never reads.
        let flood = try openControl()
        try flood.send(.open(OpenRequest(session: UUID(), create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/usr/bin/yes"], env: [:]))))
        usleep(500_000)

        let client = try attach(try createShell())
        try client.waitFor("$ ")
        client.type("echo still-$((6*7))\n")
        try client.waitFor("still-42")

        // Past 8 MiB behind, the host hangs up on the flood connection. Reading would make it a fast client,
        // so probe with writes, which fail once the host has closed its end.
        let deadline = Date().addingTimeInterval(30)
        var dropped = false
        while !dropped && Date() < deadline {
            usleep(200_000)
            dropped = (try? flood.send(.input([]))) == nil
        }
        XCTAssertTrue(dropped)
    }

    /// The app's ring path (T0.12 step 1c): after `attached` the host hands over the session's shared ring and a
    /// doorbell, sends no output frames, and the client reads everything from shared memory, in order, before the
    /// exit frame, even when it stops reading for less than `Session.stallTime` (the shell waits instead).
    func testARingClientReadsEverythingFromSharedMemory() throws {
        try startHost()
        var expected: [UInt8] = []
        expected.reserveCapacity(49 << 20)
        var line = 0
        while expected.count < 48 << 20 {
            line += 1
            expected += Array("ring line \(line)\n".utf8)
        }
        XCTAssertTrue(FileManager.default.createFile(atPath: dir + "/flood.txt", contents: Data(expected)))
        let session = UUID()
        let fd = try HostSocket.connect(to: socketPath, expectedListener: Self.host)
        defer { close(fd) }
        try writeAll(fd, try Message.hello(version: UInt16(FrameType.ring.sinceVersion)).encoded()
            + Message.open(OpenRequest(session: session, create: .init(
                cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0",
                argv: ["/bin/sh", "-c", "stty -opost; cat flood.txt"], env: ["HOME": dir]), ring: true)).encoded())

        var reader = FrameReader()
        var fds: [Int32] = []
        var ring: SharedRing?
        var doorbell: Int32 = -1
        defer { if doorbell >= 0 { close(doorbell) } }
        var consumed: UInt64 = 0
        var output: [UInt8] = []
        output.reserveCapacity(expected.count)
        var pauses = [1 << 20, 16 << 20, 32 << 20]
        var code: Int32?
        var outputFrames = 0
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 20, alignment: 16)
        defer { buffer.deallocate() }

        func feed() {
            guard let ring else { return }
            while true {
                let written = ring.written
                guard written > consumed else { return }
                XCTAssertLessThanOrEqual(written - consumed, UInt64(ring.capacity), "lapped: the host didn't wait")
                for piece in ring.pieces(from: consumed, to: written) { output += piece }
                consumed = written
                ring.setConsumed(consumed)
                if ring.takeHostWaiting() {
                    var byte: UInt8 = 1
                    _ = write(doorbell, &byte, 1)
                }
                if let next = pauses.first, output.count >= next {
                    pauses.removeFirst()
                    usleep(1_800_000)
                }
            }
        }

        let deadline = Date().addingTimeInterval(90)
        receiving: while Date() < deadline {
            if ring != nil {
                feed()
                ring?.windowWaiting = true
                SharedRing.fence()
                if ring?.written != consumed {
                    ring?.windowWaiting = false
                    continue
                }
            }
            var p = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                     pollfd(fd: doorbell, events: Int16(POLLIN), revents: 0)]
            guard poll(&p, doorbell >= 0 ? 2 : 1, 1000) >= 0 else { continue }
            if doorbell >= 0 && p[1].revents != 0 {
                var trash = [UInt8](repeating: 0, count: 64)
                while read(doorbell, &trash, trash.count) > 0 {}
            }
            guard p[0].revents != 0 else { continue }
            var got: [Int32] = [-1, -1, -1, -1]
            var count: Int32 = 0
            let n = tk_recv_with_fds(fd, buffer, 1 << 20, &got, 4, &count)
            fds += got.prefix(Int(count))
            guard n > 0 else { break }
            for frame in try reader.feed(UnsafeRawBufferPointer(start: buffer, count: n)) {
                switch try Message(frame) {
                case .ring(let start):
                    XCTAssertEqual(fds.count, 2)
                    ring = try SharedRing.map(fd: fds.removeFirst(), session: session)
                    doorbell = fds.removeFirst()
                    HostSocket.setNonBlocking(doorbell)
                    consumed = start
                case .output:
                    outputFrames += 1
                case .exit(let exit):
                    feed()
                    code = exit
                    break receiving
                default:
                    break
                }
            }
        }
        XCTAssertNotNil(ring)
        XCTAssertEqual(outputFrames, 0)
        XCTAssertEqual(code, 0)
        XCTAssertTrue(pauses.isEmpty)
        XCTAssertEqual(output.count, expected.count)
        XCTAssertTrue(output == expected, "output differs from the file")
    }

    /// A client that stops reading for less than `Session.stallTime` during a flood holds the shell back instead of
    /// being dropped: the shell waits, and every byte arrives in order. Without the hold, the host queued past
    /// `Connection.maxPending` within the first pause and hung up.
    func testAPausedClientHoldsItsShellBackAndLosesNothing() throws {
        try startHost()
        // 48 MiB of numbered lines, so a dropped, repeated or reordered batch shows.
        var expected: [UInt8] = []
        expected.reserveCapacity(49 << 20)
        var line = 0
        while expected.count < 48 << 20 {
            line += 1
            expected += Array("line \(line) of the flood\n".utf8)
        }
        let path = dir + "/flood.txt"
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data(expected)))
        let connection = try openControl()
        try connection.send(.open(OpenRequest(session: UUID(), create: .init(
            // No output processing: with onlcr, a newline meeting a full output queue comes out as \r\r\n.
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0",
            argv: ["/bin/sh", "-c", "stty -opost; cat flood.txt"], env: ["HOME": dir]))))
        var output: [UInt8] = []
        output.reserveCapacity(expected.count)
        var pauses = [1 << 20, 16 << 20, 32 << 20]
        let deadline = Date().addingTimeInterval(90)
        var code: Int32?
        receiving: while let message = try connection.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            switch message {
            case .output(let bytes):
                output += bytes
                if let next = pauses.first, output.count >= next {
                    pauses.removeFirst()
                    usleep(1_800_000)
                }
            case .exit(let exit):
                code = exit
                break receiving
            default:
                break
            }
        }
        XCTAssertEqual(code, 0)
        XCTAssertTrue(pauses.isEmpty)
        XCTAssertEqual(output.count, expected.count)
        XCTAssertTrue(output == expected, "output differs from the file")
    }

    // MARK: Host

    func testHostVersionMismatchFailsClearly() throws {
        try startHost()
        let fd = try HostSocket.connect(to: socketPath, expectedListener: Self.host)
        let connection = HostConnection(fd: fd)
        try connection.send(.hello(version: 99))
        XCTAssertEqual(try connection.receive(timeout: 5),
                       .error(TerminalKit.versionMismatchMessage(host: TerminalKit.protocolVersion, client: 99)))
        XCTAssertNil(try connection.receive(timeout: 5))
    }

    /// A version 1 client (one from before watch and inputMode, or a window's feed on output frames, which needs
    /// nothing newer) is served by this host: it gets the host's own version back, and its session works.
    func testAVersion1ClientIsServed() throws {
        try startHost()
        let connection = HostConnection(fd: try HostSocket.connect(to: socketPath, expectedListener: Self.host))
        try connection.send(.hello(version: 1))
        XCTAssertEqual(try connection.receive(timeout: 5), .hello(version: UInt16(TerminalKit.protocolVersion)))
        let session = UUID()
        try connection.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/bin/sh", "-c", "echo v1-$((40+1))"],
            env: ["HOME": dir]))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        let (output, code) = try collectUntilExit(connection)
        XCTAssertEqual(code, 0)
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("v1-41"))

        // A watch needs version 2: one greeted with 1 is refused (the test runs inside the app, which may watch).
        let old = HostConnection(fd: try HostSocket.connect(to: socketPath, expectedListener: Self.host))
        try old.send(.hello(version: 1))
        XCTAssertEqual(try old.receive(timeout: 5), .hello(version: UInt16(TerminalKit.protocolVersion)))
        try old.send(.watch(WatchRequest(session: UUID())))
        XCTAssertEqual(try old.receive(timeout: 5), .error("Watching a session needs protocol version 2"))
        XCTAssertNil(try old.receive(timeout: 5))

        let newer = TerminalKit.protocolVersion + 1
        XCTAssertThrowsError(try HostConnection.open(path: socketPath, expectedListener: Self.host, version: newer)) {
            XCTAssertEqual($0 as? HostConnectionError,
                           .host(TerminalKit.versionMismatchMessage(host: TerminalKit.protocolVersion, client: newer)))
        }
    }

    /// Version 0 is below what any host serves.
    func testAClientOlderThanTheMinimumIsRefused() throws {
        try startHost()
        let connection = HostConnection(fd: try HostSocket.connect(to: socketPath, expectedListener: Self.host))
        try connection.send(.hello(version: 0))
        XCTAssertEqual(try connection.receive(timeout: 5),
                       .error(TerminalKit.versionMismatchMessage(host: TerminalKit.protocolVersion, client: 0)))
        XCTAssertNil(try connection.receive(timeout: 5))
    }

    func testTwoHostsRaceForOneSocket() throws {
        let a = try spawnHost()
        let b = try spawnHost()
        // Exactly one keeps serving; the other exits on its own.
        let deadline = Date().addingTimeInterval(5)
        var exited: [pid_t: Int32] = [:]
        while exited.isEmpty && Date() < deadline {
            for pid in [a, b] {
                var status: Int32 = 0
                if waitpid(pid, &status, WNOHANG) == pid { exited[pid] = status }
            }
            usleep(20_000)
        }
        XCTAssertEqual(exited.count, 1)
        // The loser is already reaped; only the survivor is left to stop.
        hostPID = exited[a] == nil ? a : b
        XCTAssertNoThrow(try openControl())
    }

    func testStaleSocketAndLooseFolderAreFixed() throws {
        let run = (socketPath as NSString).deletingLastPathComponent
        XCTAssertEqual(mkdir(run, 0o755), 0)
        chmod(run, 0o755)
        // A socket file nobody listens on, as a crashed host leaves it.
        let stale = try HostSocket.makeSocket()
        var addr = try HostSocket.address(for: socketPath)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        close(stale)

        try startHost()
        XCTAssertEqual(mode(run), 0o700)
        XCTAssertEqual(mode(socketPath), 0o600)
        XCTAssertNoThrow(try openControl())
    }

    // MARK: Who may connect

    func testAProcessThatIsNotCoralTerminalGetsNoReply() throws {
        try startHost()
        // A same-user script: connects, says hello, and must be cut off before any frame is answered.
        let script = """
        import socket, sys
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.connect(sys.argv[1])
        try:
            s.sendall(bytes([0, 0, 0, 3, 1, 0, 1]))
        except OSError:
            pass
        s.settimeout(5)
        got = b""
        try:
            while True:
                chunk = s.recv(4096)
                if not chunk:
                    break
                got += chunk
            end = "eof"
        except socket.timeout:
            end = "timeout"
        except OSError:
            end = "reset"
        sys.stderr.write("%d %s" % (len(got), end))
        """
        let (status, output) = try runToEnd("/usr/bin/python3", ["-I", "-c", script, socketPath])
        XCTAssertEqual(status, 0, output)
        XCTAssertTrue(output == "0 eof" || output == "0 reset", output)
        // The host itself is fine and still serves the app.
        XCTAssertNoThrow(try openControl())
    }

    /// T4.1: `announce` went with coral-attach, but its number stays. A host answers one from an older app with an
    /// error and goes on serving that connection.
    func testARetiredAnnounceIsAnsweredWithAnError() throws {
        try startHost()
        let app = try HostConnection.open(path: socketPath, expectedListener: Self.host,
                                          version: FrameType.announce.sinceVersion)
        try app.send(.announce(AnnounceRequest(session: UUID())))
        XCTAssertEqual(try app.receive(timeout: 5), .error(AnnounceRequest.retiredRefusal))
        XCTAssertEqual(try app.list(), [], "the connection still serves")
    }

    func testTooLongSocketPathFailsClearly() throws {
        socketPath = dir + "/" + String(repeating: "x", count: 120) + ".sock"
        let (status, stderr) = try runToEnd(Self.helper("coral-pty-host"), ["--socket", socketPath, "--idle-exit", "0"])
        XCTAssertEqual(status, 1)
        XCTAssertTrue(stderr.contains("over the 103-byte limit"), stderr)
        XCTAssertThrowsError(try HostSocket.connect(to: socketPath, expectedListener: Self.host)) { error in
            XCTAssertTrue(String(describing: error).contains("over the 103-byte limit"), String(describing: error))
        }
    }

    // MARK: Startup variables

    func testShellStartupVariablesNeverReachTheSession() throws {
        let ran = dir + "/startup-ran"
        let script = dir + "/startup.sh"
        try "touch \(Shell.quote(ran))\n".write(toFile: script, atomically: true, encoding: .utf8)
        // As if whatever started the host had planted them. A function named exec would beat the builtin in
        // the login command's `bash -c "exec -l …"`.
        try startHost(env: [
            "BASH_ENV": script, "ENV": script, "SHELLOPTS": "xtrace", "BASHOPTS": "extglob",
            "PROMPT_COMMAND": ". \(Shell.quote(script))", "BASH_FUNC_exec%%": "() { touch \(Shell.quote(ran)); }",
        ])
        let control = try openControl()
        try control.send(.open(OpenRequest(session: UUID(), create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0",
            argv: ["/bin/bash", "--noprofile", "--norc", "-c",
                   "exec -l /bin/sh -c 'echo n=$(env | grep -cE \"^(BASH_ENV|ENV|SHELLOPTS|BASHOPTS|PROMPT_COMMAND|BASH_FUNC_)\")'"],
            env: ["HOME": dir]))))
        let (output, code) = try collectUntilExit(control)
        XCTAssertEqual(code, 0)
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("n=0"), String(decoding: output, as: UTF8.self))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
    }

    // MARK: Ending

    /// Output still in the PTY when the child exits reaches the client before the exit frame, however much
    /// there is: the session waits for the PTY to run dry (or 2 s), not for a byte count.
    func testTheShellsLastOutputArrivesBeforeItsExit() throws {
        try startHost()
        let control = try openControl()
        let size = 3 << 20
        try control.send(.open(OpenRequest(session: UUID(), create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0",
            argv: ["/bin/sh", "-c", "head -c \(size) /dev/zero | tr '\\000' x; exit 7"], env: ["HOME": dir]))))
        let (output, code) = try collectUntilExit(control)
        XCTAssertEqual(code, 7)
        XCTAssertEqual(output.count, size)
        XCTAssertTrue(output.allSatisfy { $0 == UInt8(ascii: "x") })
    }

    /// A close that arrives while a reaped shell's PTY is still draining (a background job holds it) ends the
    /// session at once instead of after the drain time. macOS revokes the terminal when the shell exits, so the
    /// job alone can't hold the PTY open; `--test-hold-drain` makes the host wait out the drain anyway.
    func testACloseDuringTheDrainEndsTheSessionAtOnce() throws {
        try startHost(args: ["--idle-exit", "0", "--test-hold-drain"])
        let session = UUID()
        let control = try openControl()
        // The job ignores the hangup the shell's exit sends, so it keeps the PTY open.
        try control.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0",
            argv: ["/bin/sh", "-c", "trap '' HUP; sleep 100 & echo job=$!; exit 0"], env: ["HOME": dir]))))
        var output: [UInt8] = []
        var job: pid_t = 0
        let deadline = Date().addingTimeInterval(5)
        while job == 0, Date() < deadline, let message = try control.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            if case .output(let bytes) = message { output += bytes }
            let text = String(decoding: output, as: UTF8.self)
            if let range = text.range(of: #"job=\d+[\r\n]"#, options: .regularExpression) {
                job = pid_t(text[range].dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            }
        }
        XCTAssertGreaterThan(job, 0, String(decoding: output, as: UTF8.self))
        defer { if job > 0 { kill(job, SIGKILL) } }
        // The shell has exited and been reaped; the session is now waiting out its 2 s drain.
        // lint: allow sleep-then-assert: lets the shell be reaped; a shorter wait still closes, only earlier
        usleep(300_000)
        let closer = try openControl()
        let sent = Date()
        try closer.send(.close(CloseRequest(session: session)))
        let (_, code) = try collectUntilExit(control, timeout: 3)
        XCTAssertEqual(code, 0)
        // lint: allow duration-assert: under the 2 s drain, so the close ended it at once
        XCTAssertLessThan(Date().timeIntervalSince(sent), 1.5)
    }

    // MARK: Host identity

    /// A same-user process squatting on the path gets nothing: clients refuse it, and a real host replaces it.
    func testAListenerThatIsNotTheHostIsRefusedAndReplaced() throws {
        try HostSocket.prepareDirectory((socketPath as NSString).deletingLastPathComponent)
        let squatter = try HostSocket.makeSocket()
        defer { close(squatter) }
        var addr = try HostSocket.address(for: socketPath)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(squatter, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(squatter, 4), 0)
        XCTAssertThrowsError(try HostSocket.connect(to: socketPath, expectedListener: Self.host)) { error in
            XCTAssertEqual(error as? SocketError, .unverifiedListener(path: socketPath))
        }

        // A host started now (as a window's feed would start one) takes the path over.
        try startHost()
        XCTAssertNoThrow(try openControl())
    }

    // MARK: Closing early

    /// A window closed while the host is still starting: its close waits for the host, so a create its feed sends
    /// later finds the session buried.
    func testACloseSentBeforeTheHostListensStillBuriesTheSession() throws {
        let session = UUID()
        let sent = expectation(description: "close sent")
        let path = socketPath
        DispatchQueue.global().async {
            do {
                let connection = try HostConnection.open(path: path, expectedListener: Self.host, waitingForHost: 4)
                try connection.send(.close(CloseRequest(session: session)))
                // Read until the host hangs up or a moment passes, so the close is handled before the create.
                _ = try? connection.receive(timeout: 0.3)
                sent.fulfill()
            } catch {
                XCTFail("close never reached the host: \(error)")
            }
        }
        usleep(700_000)
        try startHost()
        wait(for: [sent], timeout: 10)
        let control = try openControl()
        try control.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: ["/bin/sh"], env: ["HOME": dir]))))
        XCTAssertEqual(try control.receive(timeout: 5), .error("That session was closed"))
    }

    // MARK: Idle exit

    /// A client that connects just as the idle timer fires is served, not cut off; with nobody connecting,
    /// the host exits and takes its socket with it.
    func testAClientConnectingAsTheIdleTimerFiresIsServed() throws {
        let gate = dir + "/idle-gate"
        hostPID = try spawnHost(args: ["--idle-exit", "0.5", "--test-idle-gate", gate])
        // The timer has fired and waits at the gate, before the socket goes.
        try waitForFile(gate)
        let fd = try HostSocket.connect(to: socketPath, expectedListener: Self.host)
        unlink(gate)
        let connection = HostConnection(fd: fd)
        try connection.send(.hello(version: UInt16(TerminalKit.protocolVersion)))
        XCTAssertEqual(try connection.receive(timeout: 5), .hello(version: UInt16(TerminalKit.protocolVersion)))
        // It listens at the path again for everyone else.
        try openControl().close()
        connection.close()

        try waitForFile(gate)
        unlink(gate)
        var status: Int32 = -1
        let deadline = Date().addingTimeInterval(5)
        while waitpid(hostPID, &status, WNOHANG) == 0 && Date() < deadline { usleep(20_000) }
        XCTAssertEqual(status, 0, "the host exited cleanly")
        hostPID = 0
        XCTAssertNotEqual(access(socketPath, F_OK), 0)
        XCTAssertNotEqual(access(socketPath + ".lock", F_OK), 0, "the lock file goes with the socket")
    }

    /// A window that finds no socket while the idle host is on its way out starts a host, which waits for
    /// the lock instead of quitting, so there is still a host once the old one is gone.
    func testAHostStartedAsTheIdleHostExitsTakesOver() throws {
        let gate = dir + "/idle-gate"
        let idle = try spawnHost(args: ["--idle-exit", "0.5", "--test-idle-gate", gate])
        // The idle host still holds the lock and is about to remove its socket and exit.
        try waitForFile(gate)
        hostPID = try spawnHost()
        // Long enough for the new host to find the lock held; well inside its 2 s wait.
        // lint: allow sleep-then-assert: proves the new host still waits for the lock, which only waiting can show
        usleep(300_000)
        var status: Int32 = 0
        XCTAssertEqual(waitpid(hostPID, &status, WNOHANG), 0, "the new host is still waiting for the lock")
        unlink(gate)
        let deadline = Date().addingTimeInterval(5)
        status = -1
        while waitpid(idle, &status, WNOHANG) == 0 && Date() < deadline { usleep(20_000) }
        XCTAssertEqual(status, 0, "the idle host exited cleanly")

        var served = false
        while !served && Date() < deadline {
            served = (try? openControl()) != nil
            if !served { usleep(20_000) }
        }
        XCTAssertTrue(served, "the new host serves the path")
        XCTAssertEqual(waitpid(hostPID, &status, WNOHANG), 0, "the new host is still running")
        XCTAssertEqual(access(socketPath + ".lock", F_OK), 0, "the new host holds a lock file of its own")
    }

    // MARK: Large paste (T0.8)

    /// Pastes `size` random bytes into `head -c` on a raw PTY, in input frames of the size a window's feed sends, and
    /// checks the file. With `shellWaits`, the shell sleeps first, so nothing reads the input meanwhile.
    private func paste(_ size: Int, shellWaits: Int = 0,
                       whileBlocked: ((WindowClient) throws -> Void)? = nil) throws {
        let client = try attach(try createShell())
        try client.waitFor("$ ")
        let file = dir + "/paste-\(size)"
        let wait = shellWaits > 0 ? "sleep \(shellWaits); " : ""
        client.type("stty raw -echo; echo RE''ADY; \(wait)head -c \(size) > \(Shell.quote(file)); stty sane; echo DO''NE\n")
        try client.waitFor("READY")
        var bytes = [UInt8](repeating: 0, count: size)
        arc4random_buf(&bytes, size)
        let typed = client.typeInBackground(bytes)
        try whileBlocked?(client)
        try client.waitFor("DONE", timeout: 120)
        XCTAssertEqual(typed.wait(timeout: .now() + 30), .success, "the whole paste was taken")
        let got = try Data(contentsOf: URL(fileURLWithPath: file))
        XCTAssertEqual(got.count, size)
        XCTAssertTrue(got == Data(bytes), "the file differs from the paste")
    }

    func testEmptyAndOneBytePastes() throws {
        try paste(0)
        try paste(1)
    }

    /// One byte past the host's input limit: it used to drop everything past 8 MiB.
    func testAPastePastTheHostsInputLimitArrivesWhole() throws {
        try paste((8 << 20) + 1)
    }

    func testA32MiBPasteArrivesWhole() throws {
        try paste(32 << 20)
    }

    /// The shell isn't reading (it sleeps): the paste waits, the host stays bounded, and everything arrives once the
    /// shell reads. The host queues at most its 8 MiB limit plus one frame (its log shows 8 MiB + 990 bytes at the
    /// pause); its footprint also carries the queue's array growth and allocator slack, so the check is that it stays
    /// far below the 64 MiB waiting to go in (about 21 MiB, the same for a 32 MiB paste).
    func testAPasteIntoAShellThatIsntReadingWaitsInsteadOfDropping() throws {
        try startHost()
        let before = try XCTUnwrap(footprint(hostPID))
        var peak: UInt64 = 0
        try paste(64 << 20, shellWaits: 4) { _ in
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if let now = self.footprint(self.hostPID) { peak = max(peak, now) }
                usleep(100_000)
            }
        }
        let grew = Int64(peak) - Int64(before)
        // Without backpressure the host either dropped everything past 8 MiB or held nearly all 64 MiB.
        XCTAssertLessThan(grew, 28 << 20, "the host grew by \(grew >> 20) MiB")
    }

    private func footprint(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    // MARK: Password prompts (T0.8)

    /// `read -s` in bash and zsh: the watch goes true at the prompt and false once it's answered. The test runs inside
    /// the app, so its watch connection is the app's, as a surface's would be.
    @MainActor
    func testWatchSeesReadSInBashAndZsh() throws {
        for argv in [["/bin/bash", "--noprofile", "--norc"], ["/bin/zsh", "-f"]] {
            let session = try createShell(argv)
            let modes = ModeRecorder()
            let watch = SessionWatch(session: session, socketPath: socketPath, hostExecutable: Self.host) { modes.values.append($0) }
            defer { watch.cancel() }
            let client = try attach(session)
            client.type("echo st''arted\n")
            try client.waitFor("started")
            XCTAssertEqual(modes.values, [], "\(argv[0]) at its own prompt isn't a password prompt")
            client.type("read -s x; echo got-$x\n")
            try modes.wait(for: true)
            client.type("hunter2\n")
            try client.waitFor("got-hunter2")
            try modes.wait(for: false)
            XCTAssertEqual(modes.values, [true, false], argv[0])
        }
    }

    /// Typing goes nowhere while no window is attached, so a detached session is never at a prompt for the watch.
    @MainActor
    func testWatchReportsAPromptOnlyWhileAWindowIsAttached() throws {
        let session = try createShell(["/bin/bash", "--noprofile", "--norc"])
        let modes = ModeRecorder()
        let watch = SessionWatch(session: session, socketPath: socketPath, hostExecutable: Self.host) { modes.values.append($0) }
        defer { watch.cancel() }
        let first = try attach(session)
        first.type("read -s x; echo got-$x\n")
        try modes.wait(for: true)
        first.hangUp()
        try modes.wait(for: false)
        // Reattached, still at the same prompt.
        let second = try attach(session)
        try modes.wait(for: true)
        second.type("pw\n")
        try second.waitFor("got-pw")
        try modes.wait(for: false)
    }

    /// The host goes away mid-prompt: the watch reports false at once, comes back on its own with the next host, and
    /// never starts one itself.
    @MainActor
    func testWatchSurvivesAHostRestart() throws {
        let session = try createShell(["/bin/bash", "--noprofile", "--norc"])
        let modes = ModeRecorder()
        let watch = SessionWatch(session: session, socketPath: socketPath, hostExecutable: Self.host) { modes.values.append($0) }
        defer { watch.cancel() }
        let client = try attach(session)
        client.type("read -s x\n")
        try modes.wait(for: true)
        stop(hostPID)
        hostPID = 0
        try modes.wait(for: false)
        // Nobody else starts a host: the watch must not have.
        modes.spin(1.5)
        XCTAssertNotEqual(access(socketPath, F_OK), 0, "the watch started a host")

        _ = try createShell(["/bin/bash", "--noprofile", "--norc"], session: session)
        let again = try attach(session)
        again.type("read -s x\n")
        try modes.wait(for: true, timeout: 10)
        XCTAssertEqual(modes.values, [true, false, true])
    }

    /// A second window taking over a session at a password prompt: the new window becomes the session's before the
    /// old one is let go, so the watch never sees the prompt end in between.
    @MainActor
    func testATakeoverAtAPromptDoesntFlashTheWatchOff() throws {
        let session = try createShell(["/bin/bash", "--noprofile", "--norc"])
        let modes = ModeRecorder()
        let watch = SessionWatch(session: session, socketPath: socketPath, hostExecutable: Self.host) { modes.values.append($0) }
        defer { watch.cancel() }
        let first = try attach(session)
        first.type("read -s x; echo got-$x\n")
        try modes.wait(for: true)
        let second = try attach(session)
        try first.waitForError("Attached elsewhere")
        modes.spin(0.5)
        XCTAssertEqual(modes.values, [true], "the takeover reported the prompt gone")
        second.type("pw\n")
        try second.waitFor("got-pw")
        try modes.wait(for: false)
        XCTAssertEqual(modes.values, [true, false])
    }

    /// The host reads a watched session's terminal mode only after its output or input: nothing runs while an
    /// attached, watched shell sits idle at its prompt.
    @MainActor
    func testNoPromptChecksRunWhileAWatchedSessionIsIdle() throws {
        let checks = dir + "/mode-checks"
        try startHost(args: ["--idle-exit", "0", "--test-mode-check-log", checks])
        let session = try createShell(["/bin/bash", "--noprofile", "--norc"])
        let modes = ModeRecorder()
        let watch = SessionWatch(session: session, socketPath: socketPath, hostExecutable: Self.host) { modes.values.append($0) }
        defer { watch.cancel() }
        let client = try attach(session)
        client.type("echo st''arted\n")
        try client.waitFor("started")
        // The last recheck comes at most twice `inputModeRecheck` after the last output.
        modes.spin(0.6)
        let settled = size(checks)
        XCTAssertGreaterThan(settled, 0, "attaching and the output checked")
        modes.spin(1.2)
        XCTAssertEqual(size(checks), settled, "a check ran with nothing happening")
        client.type("read -s x\n")
        try modes.wait(for: true)
        XCTAssertGreaterThan(size(checks), settled)
    }

    /// A host that refuses the watch (one older than version 2) isn't asked again at the quick pace: one try, then
    /// `SessionWatch.refusedDelay`.
    @MainActor
    func testAWatchRefusedByAnOlderHostWaitsBeforeTryingAgain() throws {
        try HostSocket.prepareDirectory((socketPath as NSString).deletingLastPathComponent)
        let listener = try HostSocket.makeSocket()
        defer { close(listener) }
        var addr = try HostSocket.address(for: socketPath)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(listener, 4), 0)
        // The test runs inside the app, so the listener to expect is the app itself.
        let own = try XCTUnwrap(Bundle.main.executablePath)
        let old = VersionOneHost.serve(listener, for: 2)

        let modes = ModeRecorder()
        let watch = SessionWatch(session: UUID(), socketPath: socketPath, hostExecutable: own) { modes.values.append($0) }
        defer { watch.cancel() }
        modes.spin(2)
        XCTAssertEqual(old.wait(), [2], "one try, greeting with version 2; the quick pace would have tried 5 times")
        XCTAssertEqual(modes.values, [])
    }

    private func size(_ path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? 0
    }

    /// A connection that only watches doesn't keep an idle host running.
    @MainActor
    func testAWatcherAloneDoesntKeepTheHost() throws {
        hostPID = try spawnHost(args: ["--idle-exit", "1"])
        let modes = ModeRecorder()
        let watch = SessionWatch(session: UUID(), socketPath: socketPath, hostExecutable: Self.host) { modes.values.append($0) }
        defer { watch.cancel() }
        var status: Int32 = -1
        let deadline = Date().addingTimeInterval(6)
        while waitpid(hostPID, &status, WNOHANG) == 0 && Date() < deadline { modes.spin(0.05) }
        XCTAssertEqual(status, 0, "the host exited idle")
        hostPID = 0
        XCTAssertEqual(modes.values, [])
    }

    // MARK: Harness

    /// Creates a /bin/sh session (or `argv`) with a scratch HOME (so no real shell config runs), then detaches.
    private func createShell(_ argv: [String] = ["/bin/sh"], session: UUID = UUID()) throws -> UUID {
        if hostPID == 0 { try startHost() }
        let control = try openControl()
        try control.send(.open(OpenRequest(session: session, create: .init(
            cwd: dir, cols: 80, rows: 24, termProgramVersion: "0.1.0", argv: argv,
            env: ["HOME": dir, "ZDOTDIR": dir, "PS1": "$ ", "ENV": "", "BASH_SILENCE_DEPRECATION_WARNING": "1"]))))
        XCTAssertEqual(try control.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        control.close()
        return session
    }

    private func openControl() throws -> HostConnection {
        try HostConnection.open(path: socketPath, expectedListener: Self.host)
    }

    /// A window on `session`, which exists.
    private func attach(_ session: UUID) throws -> WindowClient {
        let client = try WindowClient(socket: socketPath, host: Self.host, session: session)
        clients.append(client)
        return client
    }

    private func startHost(env: [String: String] = [:], args: [String] = ["--idle-exit", "0"]) throws {
        hostPID = try spawnHost(env: env, args: args)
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

    private func spawnHost(env: [String: String] = [:], args: [String] = ["--idle-exit", "0"]) throws -> pid_t {
        try spawn(Self.host, ["--socket", socketPath] + args, env: env)
    }

    private func spawn(_ path: String, _ args: [String], stderr: Int32? = nil,
                       env: [String: String] = [:]) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        if let stderr { posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO) }
        let words = [path] + args
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &actions, nil, argv, envp)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        return pid
    }

    private func runToEnd(_ path: String, _ args: [String]) throws -> (Int32, String) {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&fds), 0)
        let pid = try spawn(path, args, stderr: fds[1])
        close(fds[1])
        let data = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true).readDataToEndOfFile()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return (exitCode(status), String(decoding: data, as: UTF8.self))
    }

    /// Every output byte up to the exit frame, and the exit code.
    private func collectUntilExit(_ connection: HostConnection, timeout: TimeInterval = 15) throws -> ([UInt8], Int32?) {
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

    private func waitForFile(_ path: String, timeout: TimeInterval = 10) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: path) {
            guard Date() < deadline else { throw WindowClient.Failure("\(path) never appeared") }
            usleep(20_000)
        }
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

    /// What `/usr/bin/env`, run as a session's whole command, prints: the environment the host gave it.
    private func environment(from control: HostConnection, create: OpenRequest.Create) throws -> [String: String] {
        let session = UUID()
        try control.send(.open(OpenRequest(session: session, create: create)))
        XCTAssertEqual(try control.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        let (output, code) = try collectUntilExit(control)
        XCTAssertEqual(code, 0)
        var env: [String: String] = [:]
        for line in String(decoding: output, as: UTF8.self).components(separatedBy: "\r\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return env
    }

    private func mode(_ path: String) -> mode_t {
        var info = stat()
        lstat(path, &info)
        return info.st_mode & 0o777
    }
}

private func exitCode(_ status: Int32) -> Int32 {
    status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
}

/// One window, straight on the host the way a window's `HostFeed` opens it: hello, then an open of an existing session,
/// input in frames of at most `HostFeed`'s chunk, resizes, and output frames back. Frames, not the ring: the ring has
/// tests of its own (`testARingClientReadsEverythingFromSharedMemory`, `RedrawTests`), and every rule here is the
/// host's either way. Not thread-safe, except `typeInBackground`, which only writes.
final class WindowClient {
    /// `HostFeed.inputChunk`.
    static let inputChunk = 64 * 1024

    private let connection: HostConnection
    private var output: [UInt8] = []
    /// Matches start after the previous match, so a later wait never sees an earlier line.
    private var cursor = 0
    private var errors: [String] = []
    private var exitCode: Int32?
    private var ended = false
    private var closed = false

    init(socket: String, host: String, session: UUID) throws {
        connection = try HostConnection.open(path: socket, expectedListener: host, version: FrameType.ring.sinceVersion)
        try connection.send(.open(OpenRequest(session: session)))
    }

    func type(_ text: String) { type(Array(text.utf8)) }

    func type(_ bytes: [UInt8]) {
        try? writeAll(connection.fd, Self.frames(bytes))
    }

    /// Types `bytes` from another thread (a paste blocks while the shell isn't reading); signals once all are written.
    func typeInBackground(_ bytes: [UInt8]) -> DispatchSemaphore {
        let done = DispatchSemaphore(value: 0)
        let fd = connection.fd
        DispatchQueue.global().async {
            try? writeAll(fd, Self.frames(bytes))
            done.signal()
        }
        return done
    }

    private static func frames(_ bytes: [UInt8]) -> [UInt8] {
        var frames: [UInt8] = []
        var offset = 0
        repeat {
            let end = min(bytes.count, offset + inputChunk)
            frames += (try? Message.input(Array(bytes[offset..<end])).encoded()) ?? []
            offset = end
        } while offset < bytes.count
        return frames
    }

    func resize(cols: UInt16, rows: UInt16) {
        try? connection.send(.resize(WindowSize(cols: cols, rows: rows)))
    }

    /// The window closed: its feed hangs up, and the session runs on.
    func hangUp() {
        guard !closed else { return }
        closed = true
        connection.close()
    }

    /// The app died mid-write: the connection ends halfway through a frame, with output still on its way.
    func dieMidFrame() {
        guard !closed else { return }
        let half = Array(((try? Message.input(Array("echo never\n".utf8)).encoded()) ?? []).prefix(6))
        try? writeAll(connection.fd, half)
        hangUp()
    }

    @discardableResult
    func waitFor(_ needle: String, timeout: TimeInterval = 10) throws -> Range<Int> {
        let target = Array(needle.utf8)
        let deadline = Date().addingTimeInterval(timeout)
        // Only what came since the last look, so a flood of small frames isn't searched again and again.
        var from = cursor
        while true {
            if let range = find(target, from: from) {
                cursor = range.upperBound
                return range
            }
            from = max(from, output.count - target.count + 1)
            guard Date() < deadline, readSome(until: deadline) else {
                throw Failure("Timed out waiting for \(needle.debugDescription); got \(String(decoding: output.suffix(2000), as: UTF8.self).debugDescription), errors \(errors)")
            }
        }
    }

    /// Types `command` until its output shows `needle`, about every half second for `timeout`.
    func waitFor(_ needle: String, retyping command: String, timeout: TimeInterval = 10) throws {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            type(command)
            if (try? waitFor(needle, timeout: 0.5)) != nil { return }
        } while Date() < deadline
        try waitFor(needle, timeout: 0)
    }

    /// The raw bytes between two markers.
    func waitFor(_ start: String, then end: String) throws -> [UInt8] {
        let from = try waitFor(start).upperBound
        let to = try waitFor(end).lowerBound
        return Array(output[from..<to])
    }

    /// Waits for the host to send `text` as an error.
    func waitForError(_ text: String, timeout: TimeInterval = 10) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !errors.contains(text) {
            guard Date() < deadline, readSome(until: deadline) else {
                throw Failure("Timed out waiting for the error \(text.debugDescription); got \(errors)")
            }
        }
    }

    /// Waits until the session's exit frame (its code) or the host hanging up on this window (nil).
    func waitForEnd(timeout: TimeInterval = 10) throws -> Int32? {
        let deadline = Date().addingTimeInterval(timeout)
        while exitCode == nil && !ended {
            guard Date() < deadline else { throw Failure("the window's session didn't end") }
            _ = readSome(until: deadline)
        }
        return exitCode
    }

    /// Reads one message if one comes by `deadline`. False when none did or the host hung up.
    private func readSome(until deadline: Date) -> Bool {
        guard !closed, !ended else { return false }
        let message: Message?
        do {
            message = try connection.receive(timeout: max(0, deadline.timeIntervalSinceNow))
        } catch HostConnectionError.timedOut {
            return false
        } catch {
            message = nil
        }
        switch message {
        case .output(let bytes)?: output += bytes
        case .exit(let code)?: exitCode = code
        case .error(let text)?: errors.append(text)
        case nil: ended = true
        default: break
        }
        return message != nil
    }

    private func find(_ target: [UInt8], from: Int) -> Range<Int>? {
        guard !target.isEmpty, output.count - from >= target.count else { return nil }
        for i in from...(output.count - target.count) where output[i..<(i + target.count)].elementsEqual(target) {
            return i..<(i + target.count)
        }
        return nil
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

/// A version 1 host: for `seconds`, answers every hello with hello(1) and records each client's greeting.
private final class VersionOneHost: @unchecked Sendable {
    private let lock = NSLock()
    private var versions: [UInt16] = []
    private let done = DispatchSemaphore(value: 0)

    static func serve(_ listener: Int32, for seconds: TimeInterval) -> VersionOneHost {
        let host = VersionOneHost()
        let deadline = Date().addingTimeInterval(seconds)
        DispatchQueue.global().async {
            while Date() < deadline {
                var p = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                guard poll(&p, 1, 50) > 0 else { continue }
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { continue }
                let peer = HostConnection(fd: fd)
                if case .hello(let version)? = try? peer.receive(timeout: 2) {
                    host.lock.withLock { host.versions.append(version) }
                    try? peer.send(.hello(version: 1))
                }
                // Until the client hangs up.
                _ = try? peer.receive(timeout: 2)
                peer.close()
            }
            host.done.signal()
        }
        return host
    }

    /// What the clients greeted with, once the time is up.
    func wait() -> [UInt16] {
        _ = done.wait(timeout: .now() + 10)
        return lock.withLock { versions }
    }
}

/// What a watch reported, in order. Waits spin the main run loop, where the reports land.
@MainActor
private final class ModeRecorder {
    var values: [Bool] = []

    func wait(for value: Bool, timeout: TimeInterval = 5) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while values.last != value {
            guard Date() < deadline else { throw WindowClient.Failure("watch never reported \(value); got \(values)") }
            spin(0.02)
        }
    }

    func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
