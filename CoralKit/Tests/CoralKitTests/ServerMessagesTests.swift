import Foundation
import XCTest
@testable import CoralKit

/// Relay mode's introduction messages: `addServer`, `addServerResult`, `removeServer`.
final class ServerMessagesTests: XCTestCase {
    let mac = SoftwareIdentity()
    let phone = SoftwareIdentity()
    let server = SoftwareIdentity()
    let linkID = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!

    func testAddServerWireShape() throws {
        let add = AddServer(linkID: linkID, name: "dev-box", deviceID: server.keys.deviceID,
                            signingKey: server.keys.signingX963, agreementKey: server.keys.agreementX963, macName: "Studio")
        try roundTrip(add)
        let env = Envelope(v: 1, id: UUID(), deviceID: "mac", sentAt: t0, nonce: Data(count: 16), message: .addServer(add))
        let text = try json(env)
        XCTAssertTrue(text.contains(#""type":"addServer""#), text)
        XCTAssertTrue(text.contains(#""linkID":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F""#), text)
        XCTAssertTrue(text.contains(#""macName":"Studio""#), text)
        XCTAssertTrue(text.contains(#""signingKey":"\#(server.keys.signingX963.base64EncodedString())""#), text)
        let back = try Wire.decoder().decode(Envelope.self, from: Data(text.utf8))
        XCTAssertEqual(back.message, .addServer(add))
    }

    func testAddServerToleratesMissingNames() throws {
        let text = #"{"linkID":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","deviceID":"d","signingKey":"BA==","agreementKey":"BA=="}"#
        let add = try Wire.decoder().decode(AddServer.self, from: Data(text.utf8))
        XCTAssertEqual(add.name, "")
        XCTAssertEqual(add.macName, "")
        XCTAssertEqual(add.signingKey, Data([4]))
    }

    func testAddServerNeedsItsKeys() {
        let text = #"{"linkID":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","deviceID":"d","name":"x"}"#
        XCTAssertThrowsError(try Wire.decoder().decode(AddServer.self, from: Data(text.utf8)))
    }

    func testResultAndRemoveRoundTrip() throws {
        try roundTrip(AddServerResult(linkID: linkID, accepted: false))
        try roundTrip(RemoveServer(linkID: linkID))
        let text = try json(Envelope(v: 1, id: UUID(), deviceID: "p", sentAt: t0, nonce: Data(count: 16),
                                     message: .addServerResult(AddServerResult(linkID: linkID, accepted: true))))
        XCTAssertTrue(text.contains(#""accepted":true"#), text)
        XCTAssertEqual(Message.removeServer(RemoveServer(linkID: linkID)).type, "removeServer")
    }

    /// The introduction and its answer expire like an answer (120 s); `removeServer` waits like other news (24 h).
    func testFreshness() throws {
        func sealed(_ message: Message, from sender: DeviceIdentity, to receiver: DeviceIdentity, age: TimeInterval) throws -> SealedMessage {
            try Sealing.seal(Envelope(deviceID: sender.keys.deviceID, sentAt: t0.addingTimeInterval(-age), message: message),
                             from: sender, to: receiver.keys, linkID: "l")
        }
        func open(_ s: SealedMessage, as me: DeviceIdentity, peer: DeviceIdentity) throws -> Envelope {
            try Sealing.open(s, as: me, peers: { $0 == peer.keys.deviceID ? peer.keys : nil }, replay: ReplayGuard(), now: t0)
        }
        let add = Message.addServer(AddServer(linkID: linkID, name: "dev-box", deviceID: server.keys.deviceID,
                                              signingKey: server.keys.signingX963,
                                              agreementKey: server.keys.agreementX963, macName: "Studio"))
        XCTAssertNoThrow(try open(try sealed(add, from: mac, to: phone, age: 100), as: phone, peer: mac))
        assertThrows(.expired) { try open(try sealed(add, from: mac, to: phone, age: 130), as: phone, peer: mac) }
        let result = Message.addServerResult(AddServerResult(linkID: linkID, accepted: true))
        XCTAssertNoThrow(try open(try sealed(result, from: phone, to: mac, age: 100), as: mac, peer: phone))
        assertThrows(.expired) { try open(try sealed(result, from: phone, to: mac, age: 130), as: mac, peer: phone) }
        let remove = Message.removeServer(RemoveServer(linkID: linkID))
        XCTAssertNoThrow(try open(try sealed(remove, from: mac, to: phone, age: 3600), as: phone, peer: mac))
    }
}
