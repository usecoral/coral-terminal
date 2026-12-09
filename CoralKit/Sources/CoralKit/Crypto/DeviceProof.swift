#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Proves to the relay that a signed-in user holds a device's private signing key. The relay lets that user
/// create or claim links for the device until another user proves it. Sent to the `device` function.
public struct DeviceProof: Codable, Equatable, Sendable {
    /// `DeviceID.derive` of the signing key.
    public var deviceID: String
    /// Standard base64 of the x963 signing public key (65 bytes).
    public var signingKey: String
    /// Milliseconds since 1970.
    public var signedAt: Int64
    /// Standard base64 of the raw ECDSA signature (r‖s, 64 bytes) over `message`.
    public var signature: String

    public init(deviceID: String, signingKey: String, signedAt: Int64, signature: String) {
        self.deviceID = deviceID
        self.signingKey = signingKey
        self.signedAt = signedAt
        self.signature = signature
    }

    /// UTF-8 of `coral-device-v1|<uid>|<deviceID>|<signedAt>`. `uid` is the lowercase canonical UUID.
    public static func message(uid: String, deviceID: String, signedAt: Int64) -> Data {
        Data("coral-device-v1|\(uid)|\(deviceID)|\(signedAt)".utf8)
    }

    /// Signs a proof for `uid` with `identity`. On the phone this needs Face ID.
    public static func make(identity: DeviceIdentity, uid: UUID, now: Date) throws -> DeviceProof {
        let keys = identity.keys
        let signedAt = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        let message = message(uid: uid.uuidString.lowercased(), deviceID: keys.deviceID, signedAt: signedAt)
        let signature = try identity.sign(message)
        return DeviceProof(deviceID: keys.deviceID, signingKey: keys.signingX963.base64EncodedString(),
                           signedAt: signedAt, signature: signature.rawRepresentation.base64EncodedString())
    }
}
