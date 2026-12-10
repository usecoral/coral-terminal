import CryptoKit
import Foundation
import XCTest
@testable import CoralKit

func assertThrows(_ expected: CoralKitError, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> some Any) {
    XCTAssertThrowsError(try body(), file: file, line: line) { error in
        XCTAssertEqual(error as? CoralKitError, expected, file: file, line: line)
    }
}

final class SealingTests: XCTestCase {
    let mac = SoftwareIdentity()
    let phone = SoftwareIdentity()
    let eve = SoftwareIdentity()
    let link = "link-1"

    func known(_ ids: SoftwareIdentity...) -> (String) -> PeerKeys? {
        let keys = ids.map(\.keys)
        return { id in keys.first { $0.deviceID == id } }
    }

    func answerEnvelope(sentAt: Date = t0, from id: SoftwareIdentity? = nil) -> Envelope {
        Envelope(deviceID: (id ?? phone).keys.deviceID, sentAt: sentAt, message: .answer(Answer(itemID: UUID(), choice: .allow)))
    }

    func open(_ sealed: SealedMessage, as me: SoftwareIdentity? = nil, peers: ((String) -> PeerKeys?)? = nil,
              replay: ReplayGuard = ReplayGuard(), now: Date = t0) throws -> Envelope {
        try Sealing.open(sealed, as: me ?? mac, peers: peers ?? known(phone), replay: replay, now: now)
    }

    func testHappyPathBothDirections() throws {
        let answer = answerEnvelope()
        let sealed = try Sealing.seal(answer, from: phone, to: mac.keys, linkID: link)
        XCTAssertEqual(sealed.from, phone.keys.deviceID)
        XCTAssertEqual(sealed.to, mac.keys.deviceID)
        XCTAssertEqual(sealed.linkID, link)
        XCTAssertEqual(sealed.enc.count, 65)
        XCTAssertEqual(try open(sealed, now: t0.addingTimeInterval(5)), answer)

        let snap = Envelope(deviceID: mac.keys.deviceID, sentAt: t0, message: .snapshot(Samples.snapshot))
        let back = try Sealing.seal(snap, from: mac, to: phone.keys, linkID: link)
        XCTAssertEqual(try open(back, as: phone, peers: known(mac)), snap)

        // The relay row itself survives a JSON round trip.
        try roundTrip(back)
    }

    func testSyncRequestIsUnsignedAndNeverASealedMessage() throws {
        let sync = SealedMessage.syncRequest(linkID: link, from: phone.keys.deviceID, to: mac.keys.deviceID)
        XCTAssertTrue(sync.isSyncRequest)
        XCTAssertFalse(try Sealing.seal(answerEnvelope(), from: phone, to: mac.keys, linkID: link).isSyncRequest)
        // It carries nothing to open.
        assertThrows(.decryptionFailed) { try open(sync) }
        try roundTrip(sync)
    }

    /// A conversation read needs no signature (no Face ID on the phone), opens only as that read, and never as a
    /// signed message; a signed message never opens as a read.
    func testUnsignedConversationReadOpensOnlyAsARead() throws {
        let request = ConversationRequest(sessionID: "s1", before: "reply-1", limit: 20)
        let sealed = try Sealing.sealUnsignedRead(request, from: phone.keys.deviceID, to: mac.keys, linkID: link, now: t0)
        XCTAssertFalse(sealed.isSyncRequest)
        XCTAssertEqual(Sealing.openUnsignedRead(sealed, as: mac, now: t0.addingTimeInterval(5)), request)
        assertThrows(.malformed) { try open(sealed) }

        let signed = try Sealing.seal(answerEnvelope(), from: phone, to: mac.keys, linkID: link)
        XCTAssertNil(Sealing.openUnsignedRead(signed, as: mac, now: t0))
        try roundTrip(sealed)
    }

    func testUnsignedConversationReadExpiresAndKeepsToItsRecipient() throws {
        let request = ConversationRequest(sessionID: "s1")
        let sealed = try Sealing.sealUnsignedRead(request, from: phone.keys.deviceID, to: mac.keys, linkID: link, now: t0)
        XCTAssertNil(Sealing.openUnsignedRead(sealed, as: mac, now: t0.addingTimeInterval(Sealing.answerMaxAge + 1)))
        XCTAssertNil(Sealing.openUnsignedRead(sealed, as: mac, now: t0.addingTimeInterval(-Sealing.maxSkew - 1)))
        XCTAssertNil(Sealing.openUnsignedRead(sealed, as: eve, now: t0))
    }

    func testUnsignedDiffReadOpensOnlyAsADiffRead() throws {
        let request = DiffRequest(sessionID: "s1", scope: .branch, path: "src/a.ts", offset: 200, version: "a..b")
        let sealed = try Sealing.sealUnsignedRead(request, from: phone.keys.deviceID, to: mac.keys, linkID: link, now: t0)
        XCTAssertEqual(Sealing.openAnyUnsignedRead(sealed, as: mac, now: t0.addingTimeInterval(5)), .diff(request))
        // Not a conversation read, and never a signed message.
        XCTAssertNil(Sealing.openUnsignedRead(sealed, as: mac, now: t0))
        assertThrows(.malformed) { try open(sealed) }
        XCTAssertNil(Sealing.openAnyUnsignedRead(sealed, as: mac, now: t0.addingTimeInterval(Sealing.answerMaxAge + 1)))
        XCTAssertNil(Sealing.openAnyUnsignedRead(sealed, as: eve, now: t0))
        let signed = try Sealing.seal(answerEnvelope(), from: phone, to: mac.keys, linkID: link)
        XCTAssertNil(Sealing.openAnyUnsignedRead(signed, as: mac, now: t0))

        let conversation = ConversationRequest(sessionID: "s1")
        let read = try Sealing.sealUnsignedRead(conversation, from: phone.keys.deviceID, to: mac.keys, linkID: link, now: t0)
        XCTAssertEqual(Sealing.openAnyUnsignedRead(read, as: mac, now: t0), .conversation(conversation))
    }

    func testDeviceIDIs32HexChars() {
        XCTAssertEqual(phone.keys.deviceID.count, 32)
        XCTAssertTrue(phone.keys.deviceID.allSatisfy { "0123456789abcdef".contains($0) })
        XCTAssertNotEqual(phone.keys.deviceID, mac.keys.deviceID)
    }

    func testPeerKeysFromBytes() throws {
        let copy = try PeerKeys(signingX963: phone.keys.signingX963, agreementX963: phone.keys.agreementX963)
        XCTAssertEqual(copy, phone.keys)
        XCTAssertEqual(copy.deviceID, phone.keys.deviceID)
        XCTAssertNotEqual(copy, mac.keys)
        assertThrows(.malformed) { try PeerKeys(signingX963: Data([1, 2, 3]), agreementX963: phone.keys.agreementX963) }
        assertThrows(.malformed) { try PeerKeys(signingX963: phone.keys.signingX963, agreementX963: Data()) }
    }

    func testSoftwareIdentityRestore() throws {
        let restored = try SoftwareIdentity(signingRaw: phone.signingRawRepresentation, agreementRaw: phone.agreementRawRepresentation)
        XCTAssertEqual(restored.keys, phone.keys)
        let sealed = try Sealing.seal(answerEnvelope(), from: restored, to: mac.keys, linkID: link)
        XCTAssertNoThrow(try open(sealed))
        assertThrows(.malformed) { try SoftwareIdentity(signingRaw: Data([1]), agreementRaw: Data([2])) }
    }

    func testWrongRecipient() throws {
        let sealed = try Sealing.seal(Envelope(deviceID: mac.keys.deviceID, sentAt: t0, message: .snapshot(Samples.snapshot)),
                                      from: mac, to: eve.keys, linkID: link)
        assertThrows(.wrongRecipient) { try open(sealed, as: phone, peers: known(mac)) }
    }

    func testUnknownDevice() throws {
        let sealed = try Sealing.seal(answerEnvelope(from: eve), from: eve, to: mac.keys, linkID: link)
        assertThrows(.unknownDevice) { try open(sealed) }
    }

    func testDecryptionFailed() throws {
        let sealed = try Sealing.seal(answerEnvelope(), from: phone, to: mac.keys, linkID: link)
        var flipped = sealed
        flipped.ciphertext[flipped.ciphertext.startIndex + 10] ^= 0x01
        assertThrows(.decryptionFailed) { try open(flipped) }

        var relinked = sealed
        relinked.linkID = "link-2"
        assertThrows(.decryptionFailed) { try open(relinked) }

        var badEnc = sealed
        badEnc.enc = Data([1, 2, 3])
        assertThrows(.decryptionFailed) { try open(badEnc) }

        // A relay that rewrites `from` to another known device breaks the AAD.
        let refrom = try Sealing.seal(answerEnvelope(from: eve), from: eve, to: mac.keys, linkID: link)
        var spoofed = refrom
        spoofed.from = phone.keys.deviceID
        assertThrows(.decryptionFailed) { try open(spoofed) }
    }

    func testMalformedPlaintext() throws {
        let garbage = try Sealing.seal(plaintext: Data("hello".utf8), from: phone.keys.deviceID, to: mac.keys, linkID: link)
        assertThrows(.malformed) { try open(garbage) }

        // Signed correctly, but the signed bytes aren't an envelope.
        let bytes = Data("not an envelope".utf8)
        let sig = try phone.sign(Sealing.signingInput(linkID: link, to: mac.keys.deviceID, envelope: bytes)).derRepresentation
        let sealed = try Sealing.seal(signed: SignedEnvelope(envelope: bytes, signature: sig), from: phone.keys.deviceID,
                                      to: mac.keys, linkID: link)
        assertThrows(.malformed) { try open(sealed) }
    }

    func testBadSignature() throws {
        let bytes = try Wire.encoder().encode(answerEnvelope())
        let eveSig = try eve.sign(Sealing.signingInput(linkID: link, to: mac.keys.deviceID, envelope: bytes)).derRepresentation
        let forged = try Sealing.seal(signed: SignedEnvelope(envelope: bytes, signature: eveSig), from: phone.keys.deviceID,
                                      to: mac.keys, linkID: link)
        assertThrows(.badSignature) { try open(forged) }

        let notDER = try Sealing.seal(signed: SignedEnvelope(envelope: bytes, signature: Data([0x30, 0x01])),
                                      from: phone.keys.deviceID, to: mac.keys, linkID: link)
        assertThrows(.badSignature) { try open(notDER) }

        // The phone's real signature, but made for Eve: the relay can't re-target it to the Mac.
        let forEve = try phone.sign(Sealing.signingInput(linkID: link, to: eve.keys.deviceID, envelope: bytes)).derRepresentation
        let retargeted = try Sealing.seal(signed: SignedEnvelope(envelope: bytes, signature: forEve), from: phone.keys.deviceID,
                                          to: mac.keys, linkID: link)
        assertThrows(.badSignature) { try open(retargeted) }
    }

    func testSenderMismatch() throws {
        assertThrows(.senderMismatch) { try Sealing.seal(answerEnvelope(from: eve), from: phone, to: mac.keys, linkID: link) }

        let bytes = try Wire.encoder().encode(answerEnvelope(from: eve))
        let sig = try phone.sign(Sealing.signingInput(linkID: link, to: mac.keys.deviceID, envelope: bytes)).derRepresentation
        let sealed = try Sealing.seal(signed: SignedEnvelope(envelope: bytes, signature: sig), from: phone.keys.deviceID,
                                      to: mac.keys, linkID: link)
        assertThrows(.senderMismatch) { try open(sealed, peers: known(phone, eve)) }
    }

    func testExpiry() throws {
        let oldAnswer = try Sealing.seal(answerEnvelope(sentAt: t0.addingTimeInterval(-121)), from: phone, to: mac.keys, linkID: link)
        assertThrows(.expired) { try open(oldAnswer) }

        let okAnswer = try Sealing.seal(answerEnvelope(sentAt: t0.addingTimeInterval(-120)), from: phone, to: mac.keys, linkID: link)
        XCTAssertNoThrow(try open(okAnswer))

        let oldAsk = try Sealing.seal(Envelope(deviceID: phone.keys.deviceID, sentAt: t0.addingTimeInterval(-121),
                                               message: .ask(Ask(id: UUID(), text: "?", askedAt: t0))),
                                      from: phone, to: mac.keys, linkID: link)
        assertThrows(.expired) { try open(oldAsk) }

        func snapshot(age: TimeInterval) throws -> SealedMessage {
            try Sealing.seal(Envelope(deviceID: mac.keys.deviceID, sentAt: t0.addingTimeInterval(-age), message: .snapshot(Samples.snapshot)),
                             from: mac, to: phone.keys, linkID: link)
        }
        XCTAssertNoThrow(try open(try snapshot(age: 121), as: phone, peers: known(mac)))
        let stale = try snapshot(age: 24 * 3600 + 1)
        assertThrows(.expired) { try open(stale, as: phone, peers: known(mac)) }
    }

    func testMessageUsesAnswerMaxAge() throws {
        func message(age: TimeInterval) throws -> SealedMessage {
            try Sealing.seal(Envelope(deviceID: phone.keys.deviceID, sentAt: t0.addingTimeInterval(-age),
                                      message: .message(AgentMessage(sessionID: "s1", text: "go on", sentAt: t0))),
                             from: phone, to: mac.keys, linkID: link)
        }
        XCTAssertNoThrow(try open(try message(age: 100)))
        let stale = try message(age: 130)
        assertThrows(.expired) { try open(stale) }

        let result = try Sealing.seal(Envelope(deviceID: mac.keys.deviceID, sentAt: t0.addingTimeInterval(-3600),
                                               message: .messageResult(MessageResult(messageID: UUID(), outcome: .delivered(detail: "ok")))),
                                      from: mac, to: phone.keys, linkID: link)
        XCTAssertNoThrow(try open(result, as: phone, peers: known(mac)))
    }

    func testStartAgentUsesAnswerMaxAge() throws {
        func start(age: TimeInterval) throws -> SealedMessage {
            try Sealing.seal(Envelope(deviceID: phone.keys.deviceID, sentAt: t0.addingTimeInterval(-age),
                                      message: .startAgent(StartAgent(folder: "/a", kind: .codex, text: "go", sentAt: t0))),
                             from: phone, to: mac.keys, linkID: link)
        }
        XCTAssertNoThrow(try open(try start(age: 100)))
        let stale = try start(age: 130)
        assertThrows(.expired) { try open(stale) }

        let snapshot = try Sealing.seal(Envelope(deviceID: mac.keys.deviceID, sentAt: t0.addingTimeInterval(-130),
                                                 message: .snapshot(Samples.snapshot)),
                                        from: mac, to: phone.keys, linkID: link)
        XCTAssertNoThrow(try open(snapshot, as: phone, peers: known(mac)))
    }

    func testComputerMessagesUseAnswerMaxAge() throws {
        func sealed(_ message: Message, from sender: DeviceIdentity, to receiver: DeviceIdentity, age: TimeInterval) throws -> SealedMessage {
            try Sealing.seal(Envelope(deviceID: sender.keys.deviceID, sentAt: t0.addingTimeInterval(-age), message: message),
                             from: sender, to: receiver.keys, linkID: link)
        }
        let task = Message.computerMessage(ComputerMessage(chatID: UUID(), text: "go", sentAt: t0))
        let control = Message.computerControl(ComputerControl(chatID: UUID(), action: .stop))
        for message in [task, control] {
            XCTAssertNoThrow(try open(try sealed(message, from: phone, to: mac, age: 100)))
            let stale = try sealed(message, from: phone, to: mac, age: 130)
            assertThrows(.expired) { try open(stale) }
        }
        let update = try sealed(.computerChat(ComputerChatUpdate(chatID: UUID(), state: .working, updatedAt: t0)),
                                from: mac, to: phone, age: 130)
        XCTAssertNoThrow(try open(update, as: phone, peers: known(mac)))
    }

    func testHandoffUsesAnswerMaxAge() throws {
        let request = Message.handoffRequest(HandoffRequest(sessionID: "s1"))
        let action = Message.handoffAction(HandoffAction(handoffID: UUID(), action: .start(kind: .claudeCode, note: nil)))
        for message in [request, action] {
            let fresh = try Sealing.seal(Envelope(deviceID: phone.keys.deviceID, sentAt: t0.addingTimeInterval(-100),
                                                  message: message), from: phone, to: mac.keys, linkID: link)
            XCTAssertNoThrow(try open(fresh))
            let stale = try Sealing.seal(Envelope(deviceID: phone.keys.deviceID, sentAt: t0.addingTimeInterval(-130),
                                                  message: message), from: phone, to: mac.keys, linkID: link)
            assertThrows(.expired) { try open(stale) }
        }
    }

    func testFromFuture() throws {
        let future = try Sealing.seal(answerEnvelope(sentAt: t0.addingTimeInterval(31)), from: phone, to: mac.keys, linkID: link)
        assertThrows(.fromFuture) { try open(future) }
        let skewed = try Sealing.seal(answerEnvelope(sentAt: t0.addingTimeInterval(30)), from: phone, to: mac.keys, linkID: link)
        XCTAssertNoThrow(try open(skewed))
    }

    func testReplayed() throws {
        let replay = ReplayGuard()
        let sealed = try Sealing.seal(answerEnvelope(), from: phone, to: mac.keys, linkID: link)
        XCTAssertNoThrow(try open(sealed, replay: replay))
        assertThrows(.replayed) { try open(sealed, replay: replay, now: t0.addingTimeInterval(1)) }
    }

    func testReplayGuardPurgesExpiredEntries() throws {
        let guardian = ReplayGuard()
        let nonce = Data(repeating: 1, count: 16)
        try guardian.check(deviceID: "d", nonce: nonce, sentAt: t0, now: t0, maxAge: 120)
        assertThrows(.replayed) { try guardian.check(deviceID: "d", nonce: nonce, sentAt: t0, now: t0.addingTimeInterval(150), maxAge: 120) }
        XCTAssertNoThrow(try guardian.check(deviceID: "other", nonce: nonce, sentAt: t0, now: t0, maxAge: 120))
        // After sentAt + maxAge + maxSkew the entry is purged (the freshness check rejects such a message anyway).
        XCTAssertNoThrow(try guardian.check(deviceID: "d", nonce: nonce, sentAt: t0, now: t0.addingTimeInterval(151), maxAge: 120))
    }

    func testUnsupportedVersion() throws {
        var sealed = try Sealing.seal(answerEnvelope(), from: phone, to: mac.keys, linkID: link)
        sealed.v = 2
        assertThrows(.unsupportedVersion(2)) { try open(sealed) }

        var env = answerEnvelope()
        env.v = 3
        let v3 = try Sealing.seal(env, from: phone, to: mac.keys, linkID: link)
        assertThrows(.unsupportedVersion(3)) { try open(v3) }
    }

    func testUnknownTypeOpens() throws {
        let env = Envelope(deviceID: phone.keys.deviceID, sentAt: t0, message: .unknown(type: "future"))
        let sealed = try Sealing.seal(env, from: phone, to: mac.keys, linkID: link)
        XCTAssertEqual(try open(sealed).message, .unknown(type: "future"))
    }

    func testSecureEnclaveIdentity() throws {
        try XCTSkipUnless(SecureEnclaveIdentity.isAvailable, "No Secure Enclave")
        let se: SecureEnclaveIdentity
        do {
            se = try SecureEnclaveIdentity()
        } catch {
            throw XCTSkip("Secure Enclave key creation failed (unsigned runner?): \(error)")
        }
        let toSE = try Sealing.seal(answerEnvelope(), from: phone, to: se.keys, linkID: link)
        XCTAssertNoThrow(try Sealing.open(toSE, as: se, peers: known(phone), replay: ReplayGuard(), now: t0))

        let restored = try SecureEnclaveIdentity(signingBlob: se.signingBlob, agreementBlob: se.agreementBlob)
        XCTAssertEqual(restored.keys, se.keys)
        XCTAssertNoThrow(try Sealing.open(toSE, as: restored, peers: known(phone), replay: ReplayGuard(), now: t0))

        let fromSE = try Sealing.seal(Envelope(deviceID: restored.keys.deviceID, sentAt: t0, message: .snapshot(Samples.snapshot)),
                                      from: restored, to: phone.keys, linkID: link)
        let seKeys = se.keys
        XCTAssertNoThrow(try Sealing.open(fromSE, as: phone, peers: { $0 == seKeys.deviceID ? seKeys : nil },
                                          replay: ReplayGuard(), now: t0))
    }
}
