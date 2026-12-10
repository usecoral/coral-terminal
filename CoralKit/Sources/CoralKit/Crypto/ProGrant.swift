#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// The Mac's signed "Pro until …" for one phone on a server in relay mode. The server
/// refuses that phone's answers once it runs out. ECDSA-P256-SHA256, DER, by the Mac's signing key over
/// `"coral-pro-v1|" + serverDeviceID + "|" + phoneDeviceID + "|" + proUntil` (integer milliseconds since 1970).
public enum ProGrant {
    public static func signingInput(serverDeviceID: String, phoneDeviceID: String, proUntil: Date) -> Data {
        Data("coral-pro-v1|\(serverDeviceID)|\(phoneDeviceID)|\(milliseconds(proUntil))".utf8)
    }

    /// Mac: the grant for `phoneDeviceID` on that server.
    public static func sign(serverDeviceID: String, phoneDeviceID: String, proUntil: Date,
                            by mac: DeviceIdentity) throws -> Data {
        try mac.sign(signingInput(serverDeviceID: serverDeviceID, phoneDeviceID: phoneDeviceID, proUntil: proUntil))
            .derRepresentation
    }

    /// Server: true when `grant` is the Mac's signature for exactly these values.
    public static func verify(_ grant: Data, serverDeviceID: String, phoneDeviceID: String, proUntil: Date,
                              macSigningKey: P256.Signing.PublicKey) -> Bool {
        guard let signature = try? P256.Signing.ECDSASignature(derRepresentation: grant) else { return false }
        return macSigningKey.isValidSignature(signature, for: signingInput(serverDeviceID: serverDeviceID,
                                                                           phoneDeviceID: phoneDeviceID,
                                                                           proUntil: proUntil))
    }

    private static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}
