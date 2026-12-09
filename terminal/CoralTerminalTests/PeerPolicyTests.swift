import Darwin
import Foundation
import XCTest

/// coral-pty-host's PeerPolicy (compiled into this bundle on its own) against real processes the test starts.
/// No app launch, no host: the test plays the host's side of the socket. Only pids the test started end.
final class PeerPolicyTests: XCTestCase {
    private var dir = ""
    private var listener: Int32 = -1
    private var children: [Process] = []

    override func setUpWithError() throws {
        var template = Array("/tmp/ctpp.XXXXXX".utf8CString)
        dir = try XCTUnwrap(mkdtemp(&template).map { String(cString: $0) })
        listener = try HostSocket.makeSocket()
        var addr = try HostSocket.address(for: dir + "/s.sock")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 4), 0)
    }

    override func tearDown() {
        for child in children where child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
        children = []
        close(listener)
        try? FileManager.default.removeItem(atPath: dir)
    }

    /// A peer that connects and then execs the app binary must not pass for the app. Here the exec lands
    /// between the host taking the peer's audit token and reading its path, the gap a pid-based lookup left open.
    func testAPeerThatExecsTheAppAfterConnectingIsRejected() throws {
        let policy = PeerPolicy(appPath: "/bin/sleep", hostPID: 0)
        let (pid, fd) = try connectThenExec("exec '/bin/sleep', '10'")
        defer { close(fd) }
        let token = try XCTUnwrap(PeerPolicy.peerToken(fd))
        XCTAssertEqual(PeerPolicy.pid(of: token), pid)
        XCTAssertNotNil(PeerPolicy.processPath(token: token), "still perl when the token was taken")

        XCTAssertEqual(write(fd, "x", 1), 1)
        try waitUntil { PeerPolicy.processPath(pid) == "/bin/sleep" }
        // By pid, the peer now looks like the app; by the token it connected with, it is gone.
        XCTAssertEqual(policy.verdict(pid: pid, path: PeerPolicy.processPath(pid)), .allowed)
        XCTAssertEqual(policy.verdict(pid: pid, path: PeerPolicy.processPath(token: token)),
                       .rejected(why: "no executable path (gone, or exec'd since it connected)"))
    }

    /// The literal case: the connecting process execs /usr/bin/true (which exits at once) while a sibling it
    /// forked keeps the connection open to talk on.
    func testAPeerThatExecsAndLeavesASiblingOnTheSocketIsRejected() throws {
        let policy = PeerPolicy(appPath: "/usr/bin/true", hostPID: 0)
        let (_, fd) = try connectThenExec("if (fork() == 0) { sleep 3; exit 0 } exec '/usr/bin/true'")
        defer { close(fd) }
        XCTAssertEqual(write(fd, "x", 1), 1)
        let child = try XCTUnwrap(children.last)
        child.waitUntilExit()
        let peer = policy.check(fd)
        guard case .rejected = peer.verdict else { return XCTFail("allowed \(peer)") }
    }

    /// The app binary run from inside a session (a script there can exec it, with launch arguments of its
    /// choosing) is not the app.
    func testTheAppRunFromInsideASessionIsRejected() throws {
        let child = try start("/bin/sleep", ["10"])
        let pid = child.processIdentifier
        // This test process stands in for the host the child descends from.
        let inside = PeerPolicy(appPath: "/bin/sleep", hostPID: getpid())
        XCTAssertEqual(inside.verdict(pid: pid, path: "/bin/sleep"), .rejected(why: "runs inside a session"))
        let outside = PeerPolicy(appPath: "/bin/sleep", hostPID: 0)
        XCTAssertEqual(outside.verdict(pid: pid, path: "/bin/sleep"), .allowed)
        // Anything but the app is refused, outside a session too.
        XCTAssertEqual(outside.verdict(pid: pid, path: "/usr/bin/true"), .rejected(why: "not Coral Terminal"))
        XCTAssertEqual(PeerPolicy.ancestors(of: pid)?.first, getpid())
    }

    /// T0.13: another copy of the host is a host peer (it may only hand sessions over, once its signature is checked
    /// too), unless it runs inside one of this host's sessions.
    func testAnotherCopyOfTheHostIsAHostPeer() throws {
        let child = try start("/bin/sleep", ["10"])
        let pid = child.processIdentifier
        let outside = PeerPolicy(appPath: "/usr/bin/true", hostPID: 0,
                                 hostPath: "/bin/sleep")
        XCTAssertEqual(outside.verdict(pid: pid, path: "/bin/sleep"), .host)
        let inside = PeerPolicy(appPath: "/usr/bin/true", hostPID: getpid(),
                                hostPath: "/bin/sleep")
        XCTAssertEqual(inside.verdict(pid: pid, path: "/bin/sleep"), .rejected(why: "runs inside a session"))
        let none = PeerPolicy(appPath: "/usr/bin/true", hostPID: 0)
        XCTAssertEqual(none.verdict(pid: pid, path: "/bin/sleep"), .rejected(why: "not Coral Terminal"))
    }

    /// The rules need the whole chain up to launchd; a walk that stops short rejects instead of allowing.
    func testAnIncompleteAncestryIsRejected() throws {
        let policy = PeerPolicy(appPath: "/usr/bin/true", hostPID: 0)
        // A peer gone by the time its parents are looked up.
        let gone = try start("/usr/bin/true", [])
        gone.waitUntilExit()
        XCTAssertNil(PeerPolicy.ancestors(of: gone.processIdentifier))
        XCTAssertEqual(policy.verdict(pid: gone.processIdentifier, path: "/usr/bin/true"),
                       .rejected(why: "ancestry not complete"))

        // A chain longer than the cap.
        let child = try start("/bin/sleep", ["10"])
        let chain = try XCTUnwrap(PeerPolicy.ancestors(of: child.processIdentifier))
        XCTAssertFalse(chain.isEmpty)
        XCTAssertNotNil(PeerPolicy.ancestors(of: child.processIdentifier, limit: chain.count))
        XCTAssertNil(PeerPolicy.ancestors(of: child.processIdentifier, limit: chain.count - 1))
    }

    // MARK: Harness

    /// perl connects to the test's listener with the socket kept across exec, waits for one byte, then runs `then`.
    private func connectThenExec(_ then: String) throws -> (pid: pid_t, fd: Int32) {
        let script = "use Socket; $^F = 255; socket(S, PF_UNIX, SOCK_STREAM, 0) or die; "
            + "connect(S, pack_sockaddr_un($ARGV[0])) or die; sysread(S, $b, 1); " + then
        let child = try start("/usr/bin/perl", ["-e", script, dir + "/s.sock"])
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        return (child.processIdentifier, fd)
    }

    private func start(_ path: String, _ args: [String]) throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = args
        child.standardInput = FileHandle.nullDevice
        try child.run()
        children.append(child)
        return child
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw POSIXError(.ETIMEDOUT) }
            usleep(10_000)
        }
    }
}
