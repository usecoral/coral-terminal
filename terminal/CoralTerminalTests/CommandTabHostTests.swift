import Darwin
import Foundation
import XCTest

/// A mod's command tab against a real coral-pty-host from the app under test (P2.4, the user's pick of 2026-11-14,
/// "Argv tabs"): the session starts with the argv as its process, no shell, so what a mod filled in reaches the
/// program as exact words; only the app may ask; the host checks the command itself. Every session runs in a scratch
/// folder. Only the host this test started is stopped.
final class CommandTabHostTests: XCTestCase {
    private var dir = ""
    private var socketPath = ""
    private var hostPID: pid_t = 0
    private var servedPID: pid_t = 0

    private static let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path

    override func setUpWithError() throws {
        var template = Array((NSTemporaryDirectory() + "cmdtab.XXXXXX").utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        let real = try XCTUnwrap(realpath(dir, nil))
        dir = String(cString: real)
        free(real)
        socketPath = dir + "/h.sock"
        // Shows each word it got, and what its environment holds.
        let show = #"for a in "$@"; do printf '<%s>' "$a"; done; printf '|%s|%s|%s|' "$HOME" "${CORAL_TERMINAL_TAB-none}" "$TERM"; printf 'END'"#
        try ("#!/bin/sh\n" + show + "\n").write(toFile: dir + "/show", atomically: true, encoding: .utf8)
        chmod(dir + "/show", 0o755)
    }

    override func tearDown() {
        if servedPID > 0 {
            kill(servedPID, SIGTERM)
            waitpid(servedPID, nil, 0)
            servedPID = 0
        }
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

    private func command(_ words: [String], env: [String: String]? = nil) -> OpenRequest.Create.Command {
        .init(argv: [dir + "/show"] + words, env: env ?? ["HOME": dir, "PATH": "/usr/bin:/bin"])
    }

    private func create(_ command: OpenRequest.Create.Command, cwd: String? = nil) -> OpenRequest.Create {
        .init(cwd: cwd ?? dir, cols: 200, rows: 24, termProgramVersion: "0.1.0", command: command)
    }

    /// Values a shell would read as code reach the program as exact words: quotes, `$( )`, backticks, globs, `;`,
    /// `|`, a new line, a backslash. Nothing of Coral's is in its environment; it is a terminal.
    func testTheAppsCommandTabRunsTheExactArgvWithNoShell() throws {
        try startHost()
        let words = ["it's \"q\"", "$(touch \(dir)/pwned)", "`id`", "*", "a;b|c&d", "line\nnext", "back\\", "$HOME", "~", "-x"]
        let session = UUID()
        let connection = try open(version: TerminalKit.commandVersion)
        try connection.send(.open(OpenRequest(session: session, create: create(command(words)))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        let said = try output(connection, until: "END").replacingOccurrences(of: "\r\n", with: "\n")
        XCTAssertTrue(said.contains(words.map { "<\($0)>" }.joined() + "|\(dir)|none|xterm-256color|END"), said)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/pwned"))
    }

    /// Only the app may ask: any other peer is refused by the host itself.
    func testANonAppPeerIsRefused() throws {
        try startHost(["--test-no-app"])
        let connection = try open(version: TerminalKit.commandVersion)
        try connection.send(.open(OpenRequest(session: UUID(), create: create(command(["x"])))))
        XCTAssertEqual(try nextNonOutput(connection), .error("Only Coral Terminal may start a command tab"))
    }

    /// The host's own checks, whatever the app checked: a client below version 11, a program that isn't a plain file
    /// no one else may change, a relative program, a NUL, a loader or shell startup variable, Coral's own variables,
    /// a test override beside it, a folder that is gone.
    func testTheHostChecksTheCommandItself() throws {
        try startHost()
        let old = try open(version: TerminalKit.commandVersion - 1)
        try old.send(.open(OpenRequest(session: UUID(), create: create(command(["x"])))))
        XCTAssertEqual(try nextNonOutput(old), .error("A command tab needs protocol version \(TerminalKit.commandVersion)"))

        try ("#!/bin/sh\necho hi\n").write(toFile: dir + "/shared", atomically: true, encoding: .utf8)
        chmod(dir + "/shared", 0o775)
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: dir + "/show")
        try FileManager.default.createDirectory(atPath: dir + "/open", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: dir + "/show", toPath: dir + "/open/show")
        chmod(dir + "/open", 0o777)
        var withOverride = create(command(["x"]))
        withOverride.argv = ["/bin/sh"]
        let bad: [OpenRequest.Create] = [
            create(.init(argv: [dir + "/shared"], env: [:])),
            create(.init(argv: ["show"], env: [:])),
            create(.init(argv: [dir], env: [:])),
            create(command(["a\u{0}b"])),
            create(command(["x"], env: ["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"])),
            create(command(["x"], env: ["BASH_ENV": "/tmp/x"])),
            create(command(["x"], env: ["CORAL_TERMINAL_TAB": "x"])),
            create(command(["x"], env: ["lower": "x"])),
            // An allowlist: only the keys the broker sends, and git's config keys only with its one value.
            create(command(["x"], env: ["NODE_OPTIONS": "--require /tmp/x.js"])),
            create(command(["x"], env: ["PYTHONSTARTUP": "/tmp/x.py"])),
            create(command(["x"], env: ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.pager", "GIT_CONFIG_VALUE_0": "sh"])),
            // The program by its real path only: not through a link, not in a folder others may change.
            create(.init(argv: [dir + "/link"], env: [:])),
            create(.init(argv: [dir + "/open/show"], env: [:])),
            withOverride,
            create(command(["x"]), cwd: dir + "/gone"),
        ]
        for request in bad {
            let connection = try open(version: TerminalKit.commandVersion)
            try connection.send(.open(OpenRequest(session: UUID(), create: request)))
            guard case .error? = try nextNonOutput(connection) else { return XCTFail("started: \(request)") }
        }
    }

    /// The Release rule (`--test-command-xpc-only`): a command tab only on a stream the XPC listener handed out. A
    /// same-user process could connect to the socket, keep it in a child, then exec the app, so the socket's audit
    /// token proves nothing; a socket client is refused even as the app. The XPC stream is taken.
    func testACommandTabOpensOnlyThroughTheXPCStream() throws {
        try startHost(["--test-command-xpc-only"])
        let socket = try open(version: TerminalKit.commandVersion)
        try socket.send(.open(OpenRequest(session: UUID(), create: create(command(["x"])))))
        XCTAssertEqual(try nextNonOutput(socket), .error("A command tab opens only through Coral's own link"))

        var pair: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer { close(pair[0]) }
        servedPID = try serveFD(pair[1], extra: ["--test-command-xpc-only"])
        close(pair[1])
        let stream = HostConnection(fd: pair[0])
        try stream.send(.hello(version: UInt16(TerminalKit.commandVersion)))
        XCTAssertEqual(try stream.receive(timeout: 5), .hello(version: UInt16(TerminalKit.protocolVersion)))
        let session = UUID()
        try stream.send(.open(OpenRequest(session: session, create: create(command(["via", "xpc"])))))
        XCTAssertEqual(try stream.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        XCTAssertTrue(try output(stream, until: "END").contains("<via><xpc>"))
    }

    /// The program runs with no descriptor of the host's, whatever its number (`tk_spawn_pty_command` reads the open
    /// set from the kernel), and a folder that can't be entered ends it before it runs anywhere else.
    func testACommandTabGetsNoHostDescriptorAndNeverRunsOutsideItsFolder() throws {
        try startHost()
        try ("#!/bin/sh\nls -l /dev/fd | tr '\\n' ';'; printf 'END'\n").write(toFile: dir + "/fds", atomically: true, encoding: .utf8)
        chmod(dir + "/fds", 0o755)
        let session = UUID()
        let connection = try open(version: TerminalKit.commandVersion)
        try connection.send(.open(OpenRequest(session: session, create: create(.init(argv: [dir + "/fds"], env: ["HOME": dir])))))
        XCTAssertEqual(try connection.receive(timeout: 5), .attached(AttachedReply(session: session, created: true, outputStart: 0)))
        let listed = try output(connection, until: "END")
        // The terminal (0, 1, 2: character devices, through the pipe to tr for 1) and the folders ls opens to list
        // itself; never a socket, a pipe or a file of the host's.
        let rows = listed.components(separatedBy: "END")[0].split(separator: ";").map(String.init).filter { !$0.hasPrefix("total") }
        let numbers = rows.compactMap { $0.split(separator: " ").last.map(String.init) }
        XCTAssertEqual(numbers.filter { !["0", "1", "2"].contains($0) }.count, rows.filter { $0.hasPrefix("d") }.count,
                       "anything past 0, 1 and 2 is a folder ls opened: \(rows)")
        XCTAssertFalse(rows.contains { $0.hasPrefix("s") || $0.hasPrefix("-") }, "\(rows)")

        // A folder the program can't enter (no search right): the child ends with 126, never runs in /.
        let locked = dir + "/locked"
        try FileManager.default.createDirectory(atPath: locked, withIntermediateDirectories: true)
        chmod(locked, 0o600)
        defer { chmod(locked, 0o700) }
        let second = UUID()
        let other = try open(version: TerminalKit.commandVersion)
        try other.send(.open(OpenRequest(session: second, create: create(command(["x"]), cwd: locked))))
        var code: Int32?
        let deadline = Date().addingTimeInterval(10)
        var seen = ""
        while code == nil, let message = try other.receive(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            if case .output(let bytes) = message { seen += String(decoding: bytes, as: UTF8.self) }
            if case .exit(let c) = message { code = c }
        }
        XCTAssertEqual(code, 126, seen)
        XCTAssertFalse(seen.contains("END"), "it ran")
    }

    // MARK: Helpers

    private func serveFD(_ fd: Int32, extra: [String]) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fd, 3)
        let words = [Self.host, "--socket", dir + "/served.sock", "--idle-exit", "0"] + extra + ["--test-serve-fd", "3"]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, Self.host, &actions, nil, argv, environ)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        return pid
    }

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
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let fd = try? HostSocket.connect(to: socketPath, expectedListener: Self.host) {
                close(fd)
                return
            }
            usleep(20_000)
        }
        XCTFail("the host didn't start")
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
}
