import Darwin
import XCTest
@testable import CoralTerminal

/// O1.6a: a peer that made its socket as one program and then exec'd another is told apart from one that runs the
/// program that made it (`HostSocket.peerRunsItsSocketsBinary`). The attack keeps the socket across an exec of one of
/// our signed binaries; here perl keeps it across an exec of /bin/sleep, which is the same shape with no Coral binary.
final class PeerBinaryTests: XCTestCase {
    private var folder: String!
    private var listener: Int32 = -1
    private var child: pid_t = 0

    override func setUpWithError() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/perl") else { throw XCTSkip("no /usr/bin/perl") }
        // A short path: a Unix socket's path is at most 103 bytes.
        folder = "/tmp/pb-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        XCTAssertEqual(mkdir(folder, 0o700), 0)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = try HostSocket.address(for: folder + "/s.sock")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 4), 0)
    }

    override func tearDown() {
        if child > 0 { kill(child, SIGKILL); waitpid(child, nil, 0) }
        if listener >= 0 { close(listener) }
        if let folder { unlink(folder + "/s.sock"); rmdir(folder) }
    }

    /// perl connects to the listener, keeps the socket open across exec (`$^F`), then runs `then`.
    private func peer(then: String) throws -> Int32 {
        let script = "use Socket; $^F = 255; socket(S, PF_UNIX, SOCK_STREAM, 0) or die; "
            + "connect(S, pack_sockaddr_un($ARGV[0])) or die; \(then)"
        var pid: pid_t = 0
        let argv = ["/usr/bin/perl", "-e", script, folder + "/s.sock"]
        var cArgs = argv.map { strdup($0) } + [nil]
        defer { cArgs.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&pid, "/usr/bin/perl", nil, nil, &cArgs, nil), 0)
        child = pid
        let fd = accept(listener, nil, nil)
        XCTAssertGreaterThanOrEqual(fd, 0)
        return fd
    }

    /// Waits until the peer named by `fd`'s token runs `path`, so the check sees the exec done.
    private func waitForPeer(_ fd: Int32, toRun path: String) {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if HostSocket.peerExecutable(fd) == HostSocket.realPath(path) { return }
            usleep(10_000)
        }
        XCTFail("the peer never ran \(path)")
    }

    func testAPeerRunningTheProgramThatMadeItsSocketPasses() throws {
        let fd = try peer(then: "sleep 5;")
        defer { close(fd) }
        XCTAssertTrue(HostSocket.peerRunsItsSocketsBinary(fd))
    }

    func testAPeerThatExecdAnotherProgramAfterMakingItsSocketFails() throws {
        let fd = try peer(then: #"exec "/bin/sleep", "5";"#)
        defer { close(fd) }
        waitForPeer(fd, toRun: "/bin/sleep")
        XCTAssertFalse(HostSocket.peerRunsItsSocketsBinary(fd), "the socket was made by perl, the peer runs sleep")
    }
}
