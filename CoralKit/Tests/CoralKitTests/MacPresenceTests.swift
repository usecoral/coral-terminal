import CoralKit
import Foundation
import XCTest

final class MacPresenceTests: XCTestCase {
    let seen = Date(timeIntervalSince1970: 1_800_000_000)

    func testReachability() {
        let cases: [(MacPresenceState, TimeInterval, MacReachability)] = [
            (.online, 10, .online),
            (.online, MacPresence.staleAfter, .online),
            (.online, MacPresence.staleAfter + 1, .offline(since: seen)),
            (.asleep, 10, .asleep(since: seen)),
            (.asleep, 3600, .asleep(since: seen)),
            (.quit, 10, .quit(at: seen)),
            (.quit, 3600, .quit(at: seen)),
        ]
        for (state, age, expected) in cases {
            let presence = MacPresence(state: state, seenAt: seen)
            XCTAssertEqual(presence.reachability(now: seen.addingTimeInterval(age)), expected, "\(state) after \(age) s")
        }
        XCTAssertEqual(MacPresence.staleAfter, 300)
    }

    func testNoPresenceIsUnknown() {
        let none: MacPresence? = nil
        XCTAssertEqual(none.reachability(now: seen), .unknown)
    }

    /// The default `inboxEvents` (fakes) reports connected, then the inbox's messages.
    func testDefaultInboxEventsConnectThenMessages() async throws {
        let message = RelayMessage(rowID: 7, sealed: SealedMessage(v: 1, linkID: "l", from: "a", to: "b", enc: Data([1]),
                                                                   ciphertext: Data([2])))
        let transport = OneMessage(message: message)
        var events: [InboxEvent] = []
        for try await event in transport.inboxEvents(deviceID: "b") { events.append(event) }
        XCTAssertEqual(events, [.connected, .message(message)])
        let presence = try await transport.macPresence()
        XCTAssertNil(presence)
    }
}

private struct OneMessage: RelayTransport {
    let message: RelayMessage
    func signIn() async throws {}
    func userID() async throws -> UUID { UUID() }
    func registerDevice(_ proof: DeviceProof) async throws {}
    func createLink(id: String, macDeviceID: String) async throws {}
    func claimLink(id: String, deviceID: String) async throws {}
    func deleteLink(id: String) async throws {}
    func send(_ sealed: SealedMessage) async throws {}
    func inbox(deviceID: String) -> AsyncThrowingStream<RelayMessage, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(message)
            continuation.finish()
        }
    }
    func acknowledge(_ message: RelayMessage) async throws {}
    func putBlob(_ sealed: SealedMessage) async throws -> UUID { UUID() }
    func blob(id: UUID) async throws -> SealedMessage { throw CancellationError() }
    func deleteBlob(id: UUID) async throws {}
    func registerPushToken(deviceID: String, token: Data, sandbox: Bool) async throws {}
    func push(_ sealed: SealedMessage, collapseID: String) async throws {}
    func registerActivityToken(deviceID: String, macDeviceID: String?, token: Data, sandbox: Bool) async throws {}
    func clearActivityToken(deviceID: String, macDeviceID: String) async throws {}
    func updateActivity(linkID: String, from: String, to: String, state: ActivityState) async throws {}
}
