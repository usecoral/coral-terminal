import Foundation
import XCTest

/// L6: the exec hand-off's pieces on their own (`ExecHandOff`).
final class ExecHandOffStateTests: XCTestCase {
    func testTheStateGoesThroughSharedMemoryIntact() throws {
        let state = ExecHandOff.State(sessions: [
            .init(id: UUID(), pid: 42, startedAt: 1, adopted: true, master: 7, ring: 8, input: Data("ls\n".utf8),
                  screen: Data([27, 91, 72]), parsed: 300),
        ], listener: 5, lock: 6)
        let fd = try ExecHandOff.write(state)
        let read = try ExecHandOff.read(fd: fd).state
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(read), try encoder.encode(state))
    }

    func testTheNewImageGetsTheSameArgumentsWithoutTheOneShotOnes() {
        let words = ["host", "--socket", "/s", "--resume-fd", "9", "--test-serve-fd", "4", "--idle-exit", "0"]
        XCTAssertEqual(ExecHandOff.arguments(resumeFD: 11, from: words),
                       ["host", "--socket", "/s", "--idle-exit", "0", "--resume-fd", "11"])
    }

    /// Only the job's own `pid` line counts, not one nested under an endpoint or a process it names.
    func testTheJobsPidComesFromItsOwnLine() {
        let output = "gui/501/app.x = {\n\tactive count = 1\n\tpid = 1234\n\tendpoints = {\n\t\tpid = 99\n\t}\n}\n"
        XCTAssertEqual(ExecHandOff.jobPID(inLaunchctlPrint: output), 1234)
        XCTAssertNil(ExecHandOff.jobPID(inLaunchctlPrint: "gui/501/app.x = {\n\tstate = not running\n}\n"))
    }

    func testOnlyTheBundlesHostSpeaksThisStateVersion() {
        let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-pty-host").path
        XCTAssertTrue(ExecHandOff.speaksThisVersion(binary: host))
        // A binary that doesn't know the question, as an older host wouldn't.
        XCTAssertFalse(ExecHandOff.speaksThisVersion(binary: "/bin/echo"))
        XCTAssertNil(ExecHandOff.refusal(binary: host, hasTeam: false))
        XCTAssertNotNil(ExecHandOff.refusal(binary: "/nonexistent/coral-pty-host", hasTeam: false))
    }
}
