#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// A device's public keys: one for ECDSA signatures, one for HPKE.
public struct PeerKeys: Sendable, Equatable {
    /// `DeviceID.derive(signing)`.
    public let deviceID: String
    public let signing: P256.Signing.PublicKey
    public let agreement: P256.KeyAgreement.PublicKey

    public init(signing: P256.Signing.PublicKey, agreement: P256.KeyAgreement.PublicKey) {
        self.deviceID = DeviceID.derive(signing)
        self.signing = signing
        self.agreement = agreement
    }

    /// Throws `.malformed` when either key isn't a valid P-256 x963 public key.
    public init(signingX963: Data, agreementX963: Data) throws {
        do {
            self.init(signing: try P256.Signing.PublicKey(x963Representation: signingX963),
                      agreement: try P256.KeyAgreement.PublicKey(x963Representation: agreementX963))
        } catch {
            throw CoralKitError.malformed
        }
    }

    public var signingX963: Data { signing.x963Representation }
    public var agreementX963: Data { agreement.x963Representation }

    public static func == (a: PeerKeys, b: PeerKeys) -> Bool {
        a.signingX963 == b.signingX963 && a.agreementX963 == b.agreementX963
    }
}

/// A device's stable name on the wire, derived from its signing key.
public enum DeviceID {
    /// Lowercase hex of the first 16 bytes of SHA256(x963 public key): 32 characters.
    public static func derive(_ key: P256.Signing.PublicKey) -> String {
        SHA256.hash(data: key.x963Representation).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
