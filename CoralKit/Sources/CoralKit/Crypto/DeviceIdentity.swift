#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(Security)
import Security
#endif
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// This device's private keys. Storing them (Keychain) and gating them with LAContext come later (M3/M4).
public protocol DeviceIdentity: Sendable {
    /// Own public keys and deviceID.
    var keys: PeerKeys { get }
    func sign(_ data: Data) throws -> P256.Signing.ECDSASignature
    func makeRecipient(encapsulatedKey: Data, info: Data) throws -> HPKE.Recipient
}

/// In-memory P-256 keys. For tests and the simulator.
public struct SoftwareIdentity: DeviceIdentity {
    private let signingKey: P256.Signing.PrivateKey
    private let agreementKey: P256.KeyAgreement.PrivateKey
    public let keys: PeerKeys

    /// New random keys.
    public init() {
        self.init(signingKey: P256.Signing.PrivateKey(), agreementKey: P256.KeyAgreement.PrivateKey())
    }

    /// Restores keys from `signingRawRepresentation` / `agreementRawRepresentation`. Throws `.malformed`.
    public init(signingRaw: Data, agreementRaw: Data) throws {
        do {
            self.init(signingKey: try P256.Signing.PrivateKey(rawRepresentation: signingRaw),
                      agreementKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: agreementRaw))
        } catch {
            throw CoralKitError.malformed
        }
    }

    private init(signingKey: P256.Signing.PrivateKey, agreementKey: P256.KeyAgreement.PrivateKey) {
        self.signingKey = signingKey
        self.agreementKey = agreementKey
        self.keys = PeerKeys(signing: signingKey.publicKey, agreement: agreementKey.publicKey)
    }

    public var signingRawRepresentation: Data { signingKey.rawRepresentation }
    public var agreementRawRepresentation: Data { agreementKey.rawRepresentation }

    public func sign(_ data: Data) throws -> P256.Signing.ECDSASignature {
        try signingKey.signature(for: data)
    }

    public func makeRecipient(encapsulatedKey: Data, info: Data) throws -> HPKE.Recipient {
        try HPKE.Recipient(privateKey: agreementKey, ciphersuite: .P256_SHA256_AES_GCM_256, info: info,
                           encapsulatedKey: encapsulatedKey)
    }
}

#if canImport(Security)
/// Keys that live in the Secure Enclave and never leave it.
/// Keychain storage of the blobs and LAContext prompts are out of scope here (M3/M4).
public struct SecureEnclaveIdentity: DeviceIdentity {
    private let signingKey: SecureEnclave.P256.Signing.PrivateKey
    private let agreementKey: SecureEnclave.P256.KeyAgreement.PrivateKey
    public let keys: PeerKeys

    public static var isAvailable: Bool { SecureEnclave.isAvailable }

    /// New keys. `accessControl` applies to both keys when non-nil.
    public init(accessControl: SecAccessControl? = nil) throws {
        try self.init(signingAccessControl: accessControl, agreementAccessControl: accessControl)
    }

    /// New keys with separate access control, so the phone can gate signing with Face ID while the
    /// agreement key still decrypts incoming messages without a prompt.
    public init(signingAccessControl: SecAccessControl?, agreementAccessControl: SecAccessControl?) throws {
        let signingKey = try signingAccessControl.map { try SecureEnclave.P256.Signing.PrivateKey(accessControl: $0) }
            ?? SecureEnclave.P256.Signing.PrivateKey()
        let agreementKey = try agreementAccessControl.map { try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: $0) }
            ?? SecureEnclave.P256.KeyAgreement.PrivateKey()
        self.init(signingKey: signingKey, agreementKey: agreementKey)
    }

    /// Restores keys from `signingBlob` / `agreementBlob`.
    public init(signingBlob: Data, agreementBlob: Data) throws {
        self.init(signingKey: try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: signingBlob),
                  agreementKey: try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: agreementBlob))
    }

    #if canImport(LocalAuthentication)
    /// Restores keys whose signatures share `authenticationContext`: the first prompts, later ones reuse it,
    /// so one Face ID covers several signatures.
    public init(signingBlob: Data, agreementBlob: Data, authenticationContext: LAContext) throws {
        self.init(signingKey: try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: signingBlob,
                                                                        authenticationContext: authenticationContext),
                  agreementKey: try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: agreementBlob))
    }
    #endif

    private init(signingKey: SecureEnclave.P256.Signing.PrivateKey, agreementKey: SecureEnclave.P256.KeyAgreement.PrivateKey) {
        self.signingKey = signingKey
        self.agreementKey = agreementKey
        self.keys = PeerKeys(signing: signingKey.publicKey, agreement: agreementKey.publicKey)
    }

    /// An encrypted handle to the key: safe to store in the Keychain, useless off this chip.
    public var signingBlob: Data { signingKey.dataRepresentation }
    /// See `signingBlob`.
    public var agreementBlob: Data { agreementKey.dataRepresentation }

    public func sign(_ data: Data) throws -> P256.Signing.ECDSASignature {
        try signingKey.signature(for: data)
    }

    public func makeRecipient(encapsulatedKey: Data, info: Data) throws -> HPKE.Recipient {
        try HPKE.Recipient(privateKey: agreementKey, ciphersuite: .P256_SHA256_AES_GCM_256, info: info,
                           encapsulatedKey: encapsulatedKey)
    }
}
#endif
