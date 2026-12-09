import CryptoKit
import Foundation
import XCTest
@testable import CoralKit

final class PairingTests: XCTestCase {
    let mac = SoftwareIdentity()
    let phone = SoftwareIdentity()
    let eve = SoftwareIdentity()
    let link = UUID().uuidString

    func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func testFullFlow() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        XCTAssertEqual(macSide.offer.expiresAt, t0.addingTimeInterval(300))
        XCTAssertEqual(macSide.offer.secret.count, 32)
        let offer = try PairingOffer.parse(qr: try macSide.offer.qrString())
        let phoneSide = try PhonePairing(offer: offer, identity: phone, deviceName: "Lior's iPhone", now: t0)
        XCTAssertEqual(phoneSide.mac, mac.keys)

        let (peer, name, code) = try macSide.accept(try phoneSide.request(now: t0), now: t0.addingTimeInterval(1))
        XCTAssertEqual(peer, phone.keys)
        XCTAssertEqual(name, "Lior's iPhone")
        XCTAssertEqual(code, phoneSide.code)
        XCTAssertEqual(code.count, 6)
        XCTAssertTrue(code.allSatisfy(\.isNumber))

        let confirm = try phoneSide.accept(try macSide.confirm(macName: "Studio", to: peer, now: t0.addingTimeInterval(1)), now: t0.addingTimeInterval(2))
        XCTAssertEqual(confirm, PairingConfirm(linkID: link, macName: "Studio"))
    }

    func testQRRoundTrip() throws {
        let offer = MacPairing(identity: mac, linkID: link, now: t0.addingTimeInterval(0.75)).offer
        XCTAssertEqual(offer.v, 2)
        XCTAssertEqual(offer.expiresAt, t0.addingTimeInterval(300))
        let qr = try offer.qrString()
        XCTAssertTrue(qr.hasPrefix("coral://pair?d="))
        XCTAssertEqual(qr.count, 15 + 159)
        XCTAssertFalse(qr.dropFirst("coral://pair?d=".count).contains { "+/=".contains($0) })
        let parsed = try PairingOffer.parse(qr: qr)
        XCTAssertEqual(parsed, offer)
        XCTAssertEqual(parsed.v, 2)
        XCTAssertEqual(parsed.macDeviceID, mac.keys.deviceID)
        XCTAssertEqual(parsed.linkID, link)
        XCTAssertEqual(try PeerKeys(signingX963: parsed.signingKey, agreementX963: parsed.agreementKey), mac.keys)
    }

    /// A v2 payload with the given pieces replaced.
    func payload(version: UInt8 = 2, signing: Data? = nil, agreement: Data? = nil, count: Int = 119) -> Data {
        var data = Data([version])
        data += signing ?? mac.keys.signing.compressedRepresentation
        data += agreement ?? mac.keys.agreement.compressedRepresentation
        data += Data(repeating: 7, count: 32)
        data += withUnsafeBytes(of: UUID().uuid) { Data($0) }
        data += Data([0x65, 0x53, 0xF1, 0x00])
        if count < data.count { data = data.prefix(count) } else { data += Data(repeating: 0, count: count - data.count) }
        return data
    }

    func testMalformedQR() throws {
        let prefix = "coral://pair?d="
        let qr = try MacPairing(identity: mac, linkID: link, now: t0).offer.qrString()
        XCTAssertNoThrow(try PairingOffer.parse(qr: prefix + base64url(payload())))

        assertThrows(.malformed) { try PairingOffer.parse(qr: qr.replacingOccurrences(of: "coral://", with: "http://")) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: "Coral://pair?d=" + qr.dropFirst(prefix.count)) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: "coral://pair?x=" + qr.dropFirst(prefix.count)) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: "coral://pair?d=!!!") }
        // 119 bytes encode to 159 characters, so standard base64 would end in one "=".
        assertThrows(.malformed) { try PairingOffer.parse(qr: qr + "=") }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + payload().base64EncodedString()) }
        // A character outside the base64url alphabet, in the middle and as standard base64.
        var chars = Array(qr)
        chars[prefix.count + 10] = "+"
        assertThrows(.malformed) { try PairingOffer.parse(qr: String(chars)) }
        chars[prefix.count + 10] = "/"
        assertThrows(.malformed) { try PairingOffer.parse(qr: String(chars)) }
        chars[prefix.count + 10] = "."
        assertThrows(.malformed) { try PairingOffer.parse(qr: String(chars)) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: qr + " ") }

        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(payload(count: 118))) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(payload(count: 120))) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(payload(version: 1))) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(payload(version: 3))) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(payload(signing: Data(repeating: 0xFF, count: 33)))) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(payload(agreement: Data(repeating: 0xFF, count: 33)))) }
        // A valid prefix byte with x = 2^256 - 1, which is larger than the field prime.
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(payload(signing: Data([2]) + Data(repeating: 0xFF, count: 32)))) }

        // The old v1 link: base64url of the JSON offer.
        let v1 = MacPairing(identity: mac, linkID: link, now: t0).offer
        let json = try Wire.encoder().encode(PairingOffer(v: 1, macDeviceID: v1.macDeviceID, signingKey: v1.signingKey,
                                                          agreementKey: v1.agreementKey, secret: v1.secret, linkID: v1.linkID,
                                                          expiresAt: v1.expiresAt))
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(json)) }
        assertThrows(.malformed) { try PairingOffer.parse(qr: prefix + base64url(Data("not json".utf8))) }

        var badKeys = MacPairing(identity: mac, linkID: link, now: t0).offer
        badKeys.signingKey = Data([4, 4, 4])
        assertThrows(.malformed) { try badKeys.qrString() }
        assertThrows(.malformed) { try PhonePairing(offer: badKeys, identity: phone, deviceName: "p", now: t0) }
    }

    func testQRStringRejectsBadOffers() throws {
        var notUUID = MacPairing(identity: mac, linkID: "link-1", now: t0).offer
        assertThrows(.malformed) { try notUUID.qrString() }
        notUUID.linkID = link
        XCTAssertNoThrow(try notUUID.qrString())

        var shortSecret = MacPairing(identity: mac, linkID: link, now: t0).offer
        shortSecret.secret = Data(repeating: 1, count: 16)
        assertThrows(.malformed) { try shortSecret.qrString() }

        var badAgreement = MacPairing(identity: mac, linkID: link, now: t0).offer
        badAgreement.agreementKey = Data(repeating: 0xFF, count: 65)
        assertThrows(.malformed) { try badAgreement.qrString() }
    }

    func testPairingExpired() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let late = macSide.offer.expiresAt.addingTimeInterval(1)
        assertThrows(.pairingExpired) { try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: late) }

        let phoneSide = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let request = try phoneSide.request(now: late)
        assertThrows(.pairingExpired) { try macSide.accept(request, now: late) }
    }

    func testStaleRequestExpires() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let phoneSide = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let request = try phoneSide.request(now: t0)
        assertThrows(.expired) { try macSide.accept(request, now: t0.addingTimeInterval(121)) }
    }

    func testSecondAcceptIsAlreadyUsed() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let phoneSide = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let request = try phoneSide.request(now: t0)
        _ = try macSide.accept(request, now: t0)
        assertThrows(.pairingAlreadyUsed) { try macSide.accept(request, now: t0) }
        let again = try phoneSide.request(now: t0)
        assertThrows(.pairingAlreadyUsed) { try macSide.accept(again, now: t0) }
    }

    func testWrongSecretDoesNotBurnOffer() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        var guessed = macSide.offer
        guessed.secret = Data(repeating: 0, count: 32)
        let wrong = try PhonePairing(offer: guessed, identity: phone, deviceName: "p", now: t0)
        assertThrows(.badPairingProof) { try macSide.accept(try wrong.request(now: t0), now: t0) }

        let right = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let (_, _, code) = try macSide.accept(try right.request(now: t0), now: t0)
        XCTAssertEqual(code, right.code)
    }

    func testNonPairingMessage() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let env = Envelope(deviceID: phone.keys.deviceID, sentAt: t0, message: .answer(Answer(itemID: UUID(), choice: .allow)))
        let sealed = try Sealing.seal(env, from: phone, to: mac.keys, linkID: link)
        assertThrows(.notPairingRequest) { try macSide.accept(sealed, now: t0) }
    }

    func testPairingRequestChecks() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)

        // The request carries Eve's keys but comes from the phone.
        let eveKeys = PairingRequest(signingKey: eve.keys.signingX963, agreementKey: eve.keys.agreementX963, deviceName: "p",
                                     proof: Data())
        let mismatched = try Sealing.seal(Envelope(deviceID: phone.keys.deviceID, sentAt: t0, message: .pairingRequest(eveKeys)),
                                          from: phone, to: mac.keys, linkID: link)
        assertThrows(.senderMismatch) { try macSide.accept(mismatched, now: t0) }

        // The phone's keys, signed by Eve.
        let phoneKeys = PairingRequest(signingKey: phone.keys.signingX963, agreementKey: phone.keys.agreementX963, deviceName: "p",
                                       proof: Pairing.proof(secret: macSide.offer.secret, macDeviceID: mac.keys.deviceID, phone: phone.keys))
        let bytes = try Wire.encoder().encode(Envelope(deviceID: phone.keys.deviceID, sentAt: t0, message: .pairingRequest(phoneKeys)))
        let sig = try eve.sign(Sealing.signingInput(linkID: link, to: mac.keys.deviceID, envelope: bytes)).derRepresentation
        let forged = try Sealing.seal(signed: SignedEnvelope(envelope: bytes, signature: sig), from: phone.keys.deviceID,
                                      to: mac.keys, linkID: link)
        assertThrows(.badSignature) { try macSide.accept(forged, now: t0) }

        let badKeys = PairingRequest(signingKey: Data([1]), agreementKey: Data([2]), deviceName: "p", proof: Data())
        let malformed = try Sealing.seal(Envelope(deviceID: phone.keys.deviceID, sentAt: t0, message: .pairingRequest(badKeys)),
                                         from: phone, to: mac.keys, linkID: link)
        assertThrows(.malformed) { try macSide.accept(malformed, now: t0) }

        let toEve = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        var request = try toEve.request(now: t0)
        request.to = eve.keys.deviceID
        assertThrows(.wrongRecipient) { try macSide.accept(request, now: t0) }

        // Still usable after all those failures.
        XCTAssertNoThrow(try macSide.accept(try toEve.request(now: t0), now: t0))
    }

    func testWrongMac() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let phoneSide = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let env = Envelope(deviceID: mac.keys.deviceID, sentAt: t0,
                           message: .pairingConfirm(PairingConfirm(linkID: "other-link", macName: "Studio")))
        let sealed = try Sealing.seal(env, from: mac, to: phone.keys, linkID: link)
        assertThrows(.wrongMac) { try phoneSide.accept(sealed, now: t0) }
    }

    func testMacRejectsRequestForAnotherLink() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let otherOffer = MacPairing(identity: mac, linkID: "other-link", now: t0).offer
        let phoneSide = try PhonePairing(offer: otherOffer, identity: phone, deviceName: "p", now: t0)
        assertThrows(.wrongMac) { try macSide.accept(try phoneSide.request(now: t0), now: t0) }

        let right = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let (_, _, code) = try macSide.accept(try right.request(now: t0), now: t0)
        XCTAssertEqual(code, right.code)
    }

    func testConfirmMustBeAConfirm() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let phoneSide = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let env = Envelope(deviceID: mac.keys.deviceID, sentAt: t0, message: .snapshot(Snapshot(macName: "Studio")))
        let sealed = try Sealing.seal(env, from: mac, to: phone.keys, linkID: link)
        assertThrows(.malformed) { try phoneSide.accept(sealed, now: t0) }
    }

    func testConfirmFromEve() throws {
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let phoneSide = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let env = Envelope(deviceID: eve.keys.deviceID, sentAt: t0,
                           message: .pairingConfirm(PairingConfirm(linkID: link, macName: "Totally the Mac")))
        let sealed = try Sealing.seal(env, from: eve, to: phone.keys, linkID: link)
        assertThrows(.unknownDevice) { try phoneSide.accept(sealed, now: t0) }
    }

    func testSubstitutedKeysChangeTheCode() throws {
        // Eve saw the QR code (so she has the secret) and races the phone with her own keys.
        let macSide = MacPairing(identity: mac, linkID: link, now: t0)
        let phoneSide = try PhonePairing(offer: macSide.offer, identity: phone, deviceName: "p", now: t0)
        let eveSide = try PhonePairing(offer: macSide.offer, identity: eve, deviceName: "p", now: t0)
        let (peer, _, macCode) = try macSide.accept(try eveSide.request(now: t0), now: t0)
        XCTAssertEqual(peer, eve.keys)
        XCTAssertNotEqual(macCode, phoneSide.code)

        // Same for a Mac key swapped on the phone's side.
        let secret = macSide.offer.secret
        XCTAssertNotEqual(Pairing.code(mac: eve.keys, phone: phone.keys, secret: secret),
                          Pairing.code(mac: mac.keys, phone: phone.keys, secret: secret))
    }

    func testCodeIsZeroPadded() {
        for _ in 0..<50 {
            let code = Pairing.code(mac: mac.keys, phone: SoftwareIdentity().keys, secret: Pairing.randomBytes(32))
            XCTAssertEqual(code.count, 6)
            XCTAssertTrue(code.allSatisfy(\.isNumber))
        }
    }
}
