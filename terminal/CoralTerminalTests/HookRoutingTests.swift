import Darwin
import Foundation
import XCTest

/// coral-hook's route on a Mac (T0.6): Coral's own socket first, then Coral Terminal's hook socket, else fail open.
/// Runs the coral-hook built into the app under test with a short temporary HOME and no CORAL_SOCKET, so it never
/// sees the real user's sockets (~/.coral/run and Coral's own capture real hooks). Only pids the test started end.
final class HookRoutingTests: XCTestCase {
    private var home = ""
    private var listeners: [TestListener] = []

    private static let hook = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-hook").path

    /// A Claude Code PermissionRequest as Claude Code 2.1 sends it.
    private static let permissionRequest = #"""
        {"session_id":"8d3c1f0e-4b7a-4e52-9a61-2f0c9d7e5b13","transcript_path":"/Users/dev/.claude/projects/-Users-dev-core-api/8d3c1f0e-4b7a-4e52-9a61-2f0c9d7e5b13.jsonl","cwd":"/Users/dev/core-api","permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"npm test","description":"Run the test suite"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm test"}],"behavior":"allow","destination":"localSettings"}]}
        """#

    /// What Coral writes for a plain allow (`AgentHookReply.allow`).
    private static let allowReply = #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#

    private var terminalSocket: String { HostSocket.runFolder(home: home) + "/hook-test.sock" }
    private var terminalRun: String { (terminalSocket as NSString).deletingLastPathComponent }
    private var coralSocket: String { home + "/Library/Application Support/Coral/coral.sock" }

    override func setUpWithError() throws {
        // Short on purpose: Unix socket paths are limited to 103 bytes and the hook path is long.
        var template = Array("/tmp/cth.XXXXXX".utf8CString)
        home = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        XCTAssertFalse(home.hasPrefix(NSHomeDirectory()))
        XCTAssertLessThanOrEqual(terminalSocket.utf8.count, HostSocket.maxPathBytes)
    }

    override func tearDown() {
        for listener in listeners { listener.stop() }
        listeners = []
        try? FileManager.default.removeItem(atPath: home)
    }

    // MARK: Cases

    func testTerminalGetsTheHookWhenCoralIsNotListening() throws {
        let terminal = try listen(at: terminalSocket, reply: Self.allowReply)
        let run = try runHook()
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.output, Self.allowReply + "\n")
        let envelope = try XCTUnwrap(terminal.envelopes.first)
        XCTAssertEqual(terminal.envelopes.count, 1)
        XCTAssertEqual(envelope["v"] as? Int, 1)
        let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
        XCTAssertEqual(payload["hook_event_name"] as? String, "PermissionRequest")
        XCTAssertEqual(payload["session_id"] as? String, "8d3c1f0e-4b7a-4e52-9a61-2f0c9d7e5b13")
        XCTAssertNil(envelope["remote"], "a local route keeps the process facts at the top level")
    }

    /// Both listen (asks everywhere, 2026-10-29): both get the ask, and the first reply is the one printed.
    func testBothGetTheAskAndTheFirstReplyWins() throws {
        let coral = try listen(at: coralSocket, reply: Self.allowReply)
        let terminal = try listen(at: terminalSocket, reply: #"{"from":"terminal"}"#, holdFor: 1)
        let run = try runHook()
        XCTAssertEqual(run.output, Self.allowReply + "\n")
        XCTAssertEqual(coral.envelopes.count, 1)
        XCTAssertEqual(terminal.envelopes.count, 1)
    }

    /// T0.14: every session host has its own hook socket and gets every hook. A host whose sessions don't hold the
    /// agent's terminal closes it at once, unanswered; the owner's answer is the one printed.
    func testEveryHostGetsTheHookAndTheOwnersAnswerWins() throws {
        let run = HostSocket.runFolder(home: home)
        let other = try listen(at: run + "/hook-agent-test.sock", reply: "")
        let owner = try listen(at: run + "/hook-test.sock", reply: Self.allowReply, holdFor: 0.5)
        let hook = try runHook()
        XCTAssertEqual(hook.output, Self.allowReply + "\n")
        XCTAssertEqual(other.envelopes.count, 1)
        XCTAssertEqual(owner.envelopes.count, 1)
    }

    /// A host that died leaves its hook socket: coral-hook skips it at once and the live one still gets the hook.
    func testADeadHostsHookSocketIsSkipped() throws {
        let run = HostSocket.runFolder(home: home)
        try deadSocket(at: run + "/hook-agent-test.sock")
        let live = try listen(at: terminalSocket, reply: Self.allowReply)
        let hook = try runHook()
        XCTAssertEqual(hook.output, Self.allowReply + "\n")
        XCTAssertEqual(live.envelopes.count, 1)
        // lint: allow duration-assert: under coral-hook's 3 s wait, so the dead socket didn't hold it
        XCTAssertLessThan(hook.elapsed, 2)
        // A host starting up removes it, once it is old enough not to be one starting at the same moment.
        XCTAssertEqual(HostSocket.removeDeadHookSockets(in: run), 0, "too new to tell from a host starting up")
        XCTAssertEqual(HostSocket.removeDeadHookSockets(in: run, now: Date().addingTimeInterval(120)), 1)
        XCTAssertFalse(socketExists(run + "/hook-agent-test.sock"))
        XCTAssertTrue(socketExists(terminalSocket), "a live one stays")
    }

    /// coral-hook sends to the names hosts use (`HostSocket.hookPath`, `isHookSocketName`) and to nothing else there.
    func testOnlyHookNamesGetTheHook() throws {
        let run = HostSocket.runFolder(home: home)
        let named = HostSocket.hookPath(hostSocket: run + "/pty-host-1a2b3c4d.sock", agent: true)
        let host = try listen(at: named, reply: Self.allowReply)
        let other = try listen(at: run + "/pty-host-1a2b3c4d.sock", reply: #"{"from":"other"}"#)
        let hook = try runHook()
        XCTAssertEqual(hook.output, Self.allowReply + "\n")
        XCTAssertEqual(host.envelopes.count, 1)
        XCTAssertEqual(other.envelopes.count, 0, "a session socket never gets a hook")
    }

    /// Without the test switch, a listener that isn't Coral Terminal's host gets nothing: any same-user program could
    /// take a hook name.
    func testAListenerThatIsntTheHostGetsNothing() throws {
        let squatter = try listen(at: terminalSocket, reply: Self.allowReply)
        let hook = try runHook(extraEnv: ["CORAL_HOOK_TEST_ANY_TERMINAL": "0"])
        XCTAssertEqual(hook.output, "", "fails open: the agent asks in its own prompt")
        XCTAssertEqual(squatter.envelopes.count, 0)
    }

    func testTerminalFolderThatIsNotPrivateIsSkipped() throws {
        let terminal = try listen(at: terminalSocket, reply: Self.allowReply)
        XCTAssertEqual(chmod(terminalRun, 0o755), 0)
        let run = try runHook()
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.output, "")
        XCTAssertEqual(terminal.envelopes.count, 0)
        XCTAssertTrue(socketExists(terminalSocket), "the hook never removes the terminal's socket")
    }

    func testTerminalFolderThatIsALinkIsSkipped() throws {
        // A private folder elsewhere, linked in as `run`: lstat sees the link, not the folder.
        let real = home + "/r"
        let terminal = try listen(at: real + "/hook.sock", reply: Self.allowReply)
        try HostSocket.prepareDirectory((terminalRun as NSString).deletingLastPathComponent)
        XCTAssertEqual(symlink(real, terminalRun), 0)
        let run = try runHook()
        XCTAssertEqual(run.output, "")
        XCTAssertEqual(terminal.envelopes.count, 0)
    }

    func testNeitherListeningFailsOpenFastAndRemovesNothing() throws {
        // Socket files with no one listening: both refuse.
        try deadSocket(at: coralSocket)
        try deadSocket(at: terminalSocket)
        let run = try runHook()
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.output, "")
        // lint: allow duration-assert: under coral-hook's 3 s wait, so a refused socket didn't hold it
        XCTAssertLessThan(run.elapsed, 2)
        XCTAssertTrue(socketExists(coralSocket))
        XCTAssertTrue(socketExists(terminalSocket))
    }

    func testHeldPermissionRequestGetsItsAnswer() throws {
        let terminal = try listen(at: terminalSocket, reply: Self.allowReply, holdFor: 1)
        let run = try runHook()
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.output, Self.allowReply + "\n")
        // lint: allow duration-assert: lower bound only: the listener holds 1 s, so it can't fail fast
        XCTAssertGreaterThanOrEqual(run.elapsed, 1)
        XCTAssertEqual(terminal.envelopes.count, 1)
    }

    func testCoralSocketOverrideNeverReachesTheTerminal() throws {
        let terminal = try listen(at: terminalSocket, reply: Self.allowReply)
        let run = try runHook(extraEnv: ["CORAL_SOCKET": home + "/none.sock"])
        XCTAssertEqual(run.output, "")
        XCTAssertEqual(terminal.envelopes.count, 0)
    }

    // MARK: Helpers

    private func listen(at path: String, reply: String, holdFor: TimeInterval = 0) throws -> TestListener {
        let listener = try TestListener(path: path, reply: Data(reply.utf8), holdFor: holdFor)
        listeners.append(listener)
        return listener
    }

    /// A socket file nothing listens on, in an owner-only folder.
    private func deadSocket(at path: String) throws {
        try HostSocket.prepareDirectory((path as NSString).deletingLastPathComponent)
        let fd = try HostSocket.makeSocket()
        defer { close(fd) }
        var addr = try HostSocket.address(for: path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
    }

    private func socketExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFSOCK
    }

    private struct HookRun {
        let status: Int32
        let output: String
        let elapsed: TimeInterval
    }

    /// Runs coral-hook as Claude Code would, with only HOME and PATH (plus `extraEnv`) in its environment.
    private func runHook(extraEnv: [String: String] = [:]) throws -> HookRun {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.hook)
        // The stand-in listeners aren't coral-pty-host, which a Release coral-hook requires (`isCoralTerminalHost`).
        process.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "CORAL_HOOK_TEST_ANY_TERMINAL": "1"]
            .merging(extraEnv) { _, new in new }
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let start = Date()
        try process.run()
        input.fileHandleForWriting.write(Data(Self.permissionRequest.utf8))
        try input.fileHandleForWriting.close()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            process.waitUntilExit()
            done.signal()
        }
        if done.wait(timeout: .now() + 10) == .timedOut {
            process.terminate()
            XCTFail("coral-hook didn't exit within 10 s")
            process.waitUntilExit()
        }
        let elapsed = Date().timeIntervalSince(start)
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return HookRun(status: process.terminationStatus, output: text, elapsed: elapsed)
    }
}

/// A stand-in for Coral or the terminal: takes each hook's line, waits `holdFor`, writes `reply` and closes.
private final class TestListener: @unchecked Sendable {
    private let fd: Int32
    private let reply: Data
    private let holdFor: TimeInterval
    private let lock = NSLock()
    private var lines: [Data] = []
    private var stopped = false

    var envelopes: [[String: Any]] {
        lock.withLock { lines }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    init(path: String, reply: Data, holdFor: TimeInterval) throws {
        self.reply = reply
        self.holdFor = holdFor
        try HostSocket.prepareDirectory((path as NSString).deletingLastPathComponent)
        fd = try HostSocket.makeSocket()
        var addr = try HostSocket.address(for: path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system(call: "bind/listen", errno: code)
        }
        HostSocket.setNonBlocking(fd)
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func stop() {
        lock.withLock { stopped = true }
    }

    /// Polls so `stop` ends it: closing a listener doesn't wake a blocked accept on Darwin.
    private func acceptLoop() {
        while !lock.withLock({ stopped }) {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 50) > 0 else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            let flags = fcntl(client, F_GETFL)
            _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK)
            Thread.detachNewThread { [self] in serve(client) }
        }
        close(fd)
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(client, &buffer, buffer.count)
            if n <= 0 { break }
            if let nl = buffer[0..<n].firstIndex(of: UInt8(ascii: "\n")) {
                line.append(contentsOf: buffer[0..<nl])
                break
            }
            line.append(contentsOf: buffer[0..<n])
        }
        lock.withLock { lines.append(line) }
        if holdFor > 0 { usleep(UInt32(holdFor * 1_000_000)) }
        _ = try? writeAll(client, Array(reply))
    }
}
