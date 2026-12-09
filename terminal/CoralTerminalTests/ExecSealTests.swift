import CryptoKit
import Foundation
import XCTest

/// T8.2: a Release socket host's exec state is trusted only under its seal (`ExecSeal`).
final class ExecSealTests: XCTestCase {
    private let key = SymmetricKey(size: .bits256)
    private let state = ExecHandOff.State(sessions: [
        .init(id: UUID(), pid: 42, startedAt: 1, adopted: false, master: 7, ring: 8, input: Data(), screen: nil,
              parsed: nil),
    ], listener: 5, lock: 6)

    func testASealedStateHoldsInTheSameProcess() throws {
        let read = try ExecHandOff.read(fd: try ExecHandOff.write(state, sealKey: key))
        XCTAssertNotNil(read.seal)
        XCTAssertTrue(read.holds(key: key))
        XCTAssertEqual(read.state.sessions.map(\.id), state.sessions.map(\.id))
    }

    /// What a same-user program can make on its own: no seal, a seal under another key, or one made in another pid.
    func testAForgedStateDoesNotHold() throws {
        let unsealed = try ExecHandOff.read(fd: try ExecHandOff.write(state))
        XCTAssertNil(unsealed.seal)
        XCTAssertFalse(unsealed.holds(key: key))

        let otherKey = try ExecHandOff.read(fd: try ExecHandOff.write(state, sealKey: SymmetricKey(size: .bits256)))
        XCTAssertFalse(otherKey.holds(key: key))

        let otherPID = try ExecHandOff.read(fd: try ExecHandOff.write(state, sealKey: key, pid: getpid() + 1))
        XCTAssertFalse(otherPID.holds(key: key))
    }

    func testAChangedStateDoesNotHold() throws {
        let payload = try JSONEncoder().encode(state)
        let seal = ExecSeal.seal(payload, pid: getpid(), key: key)
        var changed = state
        changed.sessions[0].master = 9
        XCTAssertTrue(ExecSeal.holds(seal, payload: payload, pid: getpid(), key: key))
        XCTAssertFalse(ExecSeal.holds(seal, payload: try JSONEncoder().encode(changed), pid: getpid(), key: key))
        XCTAssertFalse(ExecSeal.holds(seal.prefix(16), payload: payload, pid: getpid(), key: key))
    }

    /// The pre-exec check proves the same key without sealing anything a state could be.
    func testTheKeyCheckIsNoSealOracle() {
        XCTAssertEqual(ExecSeal.fingerprint(key), ExecSeal.fingerprint(key))
        XCTAssertNotEqual(ExecSeal.fingerprint(key), ExecSeal.fingerprint(SymmetricKey(size: .bits256)))
        let check = Data("coral-pty-host exec seal key check 1".utf8)
        let code = Data(HMAC<SHA256>.authenticationCode(for: check, using: key))
        XCTAssertFalse(ExecSeal.holds(code, payload: check, pid: getpid(), key: key))
    }

    /// A binary that doesn't answer the check (or isn't a host) never gets the sealed state.
    func testABinaryThatDoesNotReadTheKeyFailsTheCheck() {
        XCTAssertFalse(ExecSeal.newBinaryReadsKey(binary: "/bin/echo", service: "none", key: key, timeout: 2))
        XCTAssertFalse(ExecSeal.newBinaryReadsKey(binary: "/nonexistent/coral-pty-host", service: "none", key: key))
    }
}
