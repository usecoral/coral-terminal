import Darwin
import TerminalKitSpawn
import XCTest

/// coral-pty-host's hook terminal check, compiled into this bundle on its own: a process speaks for a tab only when it
/// runs on that tab's terminal. Only the process this test spawned is signalled.
final class PeerTTYTests: XCTestCase {
    private var child: pid_t = 0
    private var master: Int32 = -1

    override func tearDown() {
        if child > 0 {
            kill(child, SIGKILL)
            var status: Int32 = 0
            waitpid(child, &status, 0)
        }
        if master >= 0 { close(master) }
    }

    /// A `sleep` on a PTY of this test's, as a shell in a tab runs.
    private func spawnOnPTY() throws -> String {
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        let env: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
        defer { (argv + env).forEach { free($0) } }
        child = tk_spawn_pty("/bin/sleep", argv, env, "/", 80, 24, &master)
        guard child > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try XCTUnwrap(ptsname(master).map { String(cString: $0) })
    }

    func testAProcessOnTheTerminalRunsOnIt() throws {
        let tty = try spawnOnPTY()
        // The child takes its terminal just after the fork returns here.
        let deadline = Date().addingTimeInterval(2)
        while !PeerTTY.runs(child, on: tty), Date() < deadline { usleep(10_000) }
        XCTAssertTrue(PeerTTY.runs(child, on: tty))
    }

    func testAProcessElsewhereDoesnt() throws {
        let tty = try spawnOnPTY()
        XCTAssertFalse(PeerTTY.runs(getpid(), on: tty), "the test runner isn't on the tab's terminal")
        XCTAssertFalse(PeerTTY.runs(child, on: "/dev/null"), "a device, but not its terminal")
        XCTAssertFalse(PeerTTY.runs(child, on: "/tmp/ttys001"), "not a device")
        XCTAssertFalse(PeerTTY.runs(child, on: "ttys001"), "not a path under /dev")
        XCTAssertFalse(PeerTTY.runs(-1, on: tty))
    }

    func testThePeerOfASocketIsItsProcess() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { close($0) } }
        XCTAssertEqual(PeerTTY.peerPID(fds[0]), getpid())
        XCTAssertNil(PeerTTY.peerPID(-1))
    }

    // MARK: Main agent

    /// A chain of parents, nearest first from coral-hook (pid 100): 101, 102 and so on up to `top`, then launchd.
    private func parents(top: pid_t = 110, missing: pid_t? = nil) -> (pid_t) -> pid_t? {
        { pid in
            if pid == missing { return nil }
            return pid < top ? pid + 1 : 1
        }
    }

    /// Only the tab's foreground agent names the tab's agent session: coral-hook, then a shell, then the agent.
    func testTheForegroundAgentAFewParentsUpIsTheMainOne() {
        XCTAssertTrue(PeerTTY.isMainAgent(peer: 100, foreground: 101, parent: parents()), "the hook's parent")
        XCTAssertTrue(PeerTTY.isMainAgent(peer: 100, foreground: 102, parent: parents()), "its grandparent")
        XCTAssertTrue(PeerTTY.isMainAgent(peer: 100, foreground: 103, parent: parents()), "the third parent")
        XCTAssertFalse(PeerTTY.isMainAgent(peer: 100, foreground: 104, parent: parents()), "the fourth is too far")
    }

    /// `claude -p` run by the main agent's Bash tool: its hook's chain is hook, shell, nested claude, tool shell, then
    /// the main agent the terminal shows, five parents up.
    func testANestedAgentIsntTheMainOne() {
        XCTAssertFalse(PeerTTY.isMainAgent(peer: 100, foreground: 105, parent: parents()))
    }

    func testAParentThatCantBeFoundIsntTheMainOne() {
        XCTAssertFalse(PeerTTY.isMainAgent(peer: 100, foreground: 102, parent: parents(missing: 101)))
        XCTAssertFalse(PeerTTY.isMainAgent(peer: 100, foreground: 102, parent: { _ in nil }))
        XCTAssertFalse(PeerTTY.isMainAgent(peer: 100, foreground: 1, parent: parents(top: 100)), "launchd is never the agent")
    }
}
