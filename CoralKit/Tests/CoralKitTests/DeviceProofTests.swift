#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import XCTest
@testable import CoralKit

final class DeviceProofTests: XCTestCase {
    let uid = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    let now = Date(timeIntervalSince1970: 1_791_878_400)

    func identity() throws -> SoftwareIdentity {
        try SoftwareIdentity(signingRaw: Data(base64Encoded: "+wpc+yf3MD6wDzNvILn8SS9Lnolxin5JWCL3ltUsWWY=")!,
                             agreementRaw: Data(repeating: 7, count: 32))
    }

    func testMakeMatchesVector() throws {
        let proof = try DeviceProof.make(identity: try identity(), uid: uid, now: now)
        XCTAssertEqual(proof.deviceID, "d9cf93e974ae7b9fa7b066afa8f6d1de")
        XCTAssertEqual(proof.signingKey,
                       "BMZT2mSnwEYe9Bx7hjZduxextRRgPSZZoxqhpuT0FYKuQuieoxL6OYZeobf2wjGr9NwftjiwU1zY4Qnz+YEhoP4=")
        XCTAssertEqual(proof.signedAt, 1_791_878_400_000)
    }

    func testSignatureVerifies() throws {
        let identity = try identity()
        let proof = try DeviceProof.make(identity: identity, uid: uid, now: now)
        let raw = try XCTUnwrap(Data(base64Encoded: proof.signature))
        XCTAssertEqual(raw.count, 64)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: raw)
        let message = DeviceProof.message(uid: uid.uuidString.lowercased(), deviceID: proof.deviceID,
                                          signedAt: proof.signedAt)
        XCTAssertTrue(identity.keys.signing.isValidSignature(signature, for: message))
    }

    func testMessageMatchesVector() {
        let message = DeviceProof.message(uid: "11111111-1111-4111-8111-111111111111",
                                          deviceID: "d9cf93e974ae7b9fa7b066afa8f6d1de", signedAt: 1_791_878_400_000)
        XCTAssertEqual(String(decoding: message, as: UTF8.self),
                       "coral-device-v1|11111111-1111-4111-8111-111111111111|d9cf93e974ae7b9fa7b066afa8f6d1de|1791878400000")
    }

    func testEncodesContractKeys() throws {
        let proof = DeviceProof(deviceID: "d", signingKey: "k", signedAt: 5, signature: "s")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(proof)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["deviceID", "signingKey", "signedAt", "signature"])
    }
}
