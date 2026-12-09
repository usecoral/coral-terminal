#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// What the Mac shows as a QR code: its public keys, a one-time secret and the link to use.
public struct PairingOffer: Codable, Sendable, Equatable {
    public var v: Int
    public var macDeviceID: String
    /// x963.
    public var signingKey: Data
    /// x963.
    public var agreementKey: Data
    /// 32 random bytes. Proves the phone saw the QR code.
    public var secret: Data
    public var linkID: String
    public var expiresAt: Date

    public init(v: Int = 2, macDeviceID: String, signingKey: Data, agreementKey: Data, secret: Data, linkID: String,
                expiresAt: Date) {
        self.v = v
        self.macDeviceID = macDeviceID
        self.signingKey = signingKey
        self.agreementKey = agreementKey
        self.secret = secret
        self.linkID = linkID
        self.expiresAt = expiresAt
    }

    static let qrPrefix = "coral://pair?d="
    static let qrVersion: UInt8 = 2
    /// version 1 ‖ signing key 33 ‖ agreement key 33 ‖ secret 32 ‖ linkID 16 ‖ expiresAt 4.
    static let qrPayloadLength = 119

    /// `coral://pair?d=` + base64url (no padding) of the 119-byte v2 payload (see PROTOCOL.md).
    /// Throws `.malformed` if `linkID` isn't a UUID, a key doesn't parse, `secret` isn't 32 bytes
    /// or `expiresAt` doesn't fit a UInt32.
    public func qrString() throws -> String {
        guard secret.count == 32, let uuid = UUID(uuidString: linkID) else { throw CoralKitError.malformed }
        let keys = try PeerKeys(signingX963: signingKey, agreementX963: agreementKey)
        let seconds = expiresAt.timeIntervalSince1970.rounded(.down)
        guard seconds >= 0, seconds <= TimeInterval(UInt32.max) else { throw CoralKitError.malformed }
        let expires = UInt32(seconds)

        var payload = Data([Self.qrVersion])
        payload += keys.signing.compressedRepresentation
        payload += keys.agreement.compressedRepresentation
        payload += secret
        payload += withUnsafeBytes(of: uuid.uuid) { Data($0) }
        payload += withUnsafeBytes(of: expires.bigEndian) { Data($0) }
        guard payload.count == Self.qrPayloadLength else { throw CoralKitError.malformed }
        return Self.qrPrefix + Self.base64url(payload)
    }

    /// Throws `.malformed` on a wrong prefix, non-canonical base64url (any padding or character outside the
    /// base64url alphabet), a length other than 119 bytes, a version other than 2 or a key that isn't a valid
    /// compressed P-256 point. `macDeviceID` is derived from the signing key.
    public static func parse(qr: String) throws -> PairingOffer {
        guard qr.hasPrefix(qrPrefix) else { throw CoralKitError.malformed }
        let encoded = qr.dropFirst(qrPrefix.count)
        let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard encoded.allSatisfy({ alphabet.contains($0) }) else { throw CoralKitError.malformed }
        var b64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let data = Data(base64Encoded: b64), base64url(data) == encoded,
              data.count == qrPayloadLength
        else { throw CoralKitError.malformed }
        let bytes = [UInt8](data)
        guard bytes[0] == qrVersion else { throw CoralKitError.malformed }

        let signing: P256.Signing.PublicKey
        let agreement: P256.KeyAgreement.PublicKey
        do {
            signing = try P256.Signing.PublicKey(compressedRepresentation: Data(bytes[1..<34]))
            agreement = try P256.KeyAgreement.PublicKey(compressedRepresentation: Data(bytes[34..<67]))
        } catch {
            throw CoralKitError.malformed
        }
        // Rebuild through x963 so the offer carries exactly what PeerKeys checks.
        let keys = try PeerKeys(signingX963: signing.x963Representation, agreementX963: agreement.x963Representation)
        let secret = Data(bytes[67..<99])
        let u = Array(bytes[99..<115])
        let uuid = UUID(uuid: (u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7],
                               u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]))
        let expires = bytes[115..<119].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return PairingOffer(v: Int(qrVersion), macDeviceID: keys.deviceID, signingKey: keys.signingX963,
                            agreementKey: keys.agreementX963, secret: secret, linkID: uuid.uuidString,
                            expiresAt: Date(timeIntervalSince1970: TimeInterval(expires)))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Shared pairing math.
public enum Pairing {
    /// How long a QR code stays valid.
    public static let offerLifetime: TimeInterval = 5 * 60

    /// "coral-pair-v1|" + macDeviceID + "|" ‖ phone signing x963 ‖ phone agreement x963.
    static func proofInput(macDeviceID: String, phone: PeerKeys) -> Data {
        Data("coral-pair-v1|\(macDeviceID)|".utf8) + phone.signingX963 + phone.agreementX963
    }

    static func proof(secret: Data, macDeviceID: String, phone: PeerKeys) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: proofInput(macDeviceID: macDeviceID, phone: phone),
                                             using: SymmetricKey(data: secret)))
    }

    /// The 6-digit code both screens show. It differs if anyone substituted keys in between.
    public static func code(mac: PeerKeys, phone: PeerKeys, secret: Data) -> String {
        var input = Data("coral-sas-v1".utf8)
        input += mac.signingX963 + mac.agreementX963 + phone.signingX963 + phone.agreementX963 + secret
        let h = Array(SHA256.hash(data: input))
        let n = (UInt32(h[0]) << 24) | (UInt32(h[1]) << 16) | (UInt32(h[2]) << 8) | UInt32(h[3])
        let s = String(n % 1_000_000)
        return String(repeating: "0", count: 6 - s.count) + s
    }

    static func randomBytes(_ count: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
    }
}

/// The Mac side of one pairing attempt. One offer, one successful phone.
public final class MacPairing: @unchecked Sendable {
    private let lock = NSLock()
    private let identity: DeviceIdentity
    private let replay = ReplayGuard()
    private var used = false
    public let offer: PairingOffer

    /// Makes an offer that expires 5 minutes after `now`, rounded down to a whole second (the QR code
    /// carries whole seconds, so the parsed offer equals this one).
    public init(identity: DeviceIdentity, linkID: String, now: Date = Date()) {
        self.identity = identity
        let expiresAt = Date(timeIntervalSince1970: now.addingTimeInterval(Pairing.offerLifetime).timeIntervalSince1970
            .rounded(.down))
        offer = PairingOffer(v: 2, macDeviceID: identity.keys.deviceID, signingKey: identity.keys.signingX963,
                             agreementKey: identity.keys.agreementX963, secret: Pairing.randomBytes(32), linkID: linkID,
                             expiresAt: expiresAt)
    }

    /// Checks the phone's request. A failed attempt doesn't burn the offer; a success does.
    public func accept(_ sealed: SealedMessage, now: Date) throws -> (peer: PeerKeys, deviceName: String, code: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !used else { throw CoralKitError.pairingAlreadyUsed }
        guard now <= offer.expiresAt else { throw CoralKitError.pairingExpired }
        guard sealed.linkID == offer.linkID else { throw CoralKitError.wrongMac }
        let (_, request, peer) = try Sealing.openPairingRequest(sealed, as: identity, replay: replay, now: now)
        guard HMAC<SHA256>.isValidAuthenticationCode(request.proof,
                                                     authenticating: Pairing.proofInput(macDeviceID: offer.macDeviceID, phone: peer),
                                                     using: SymmetricKey(data: offer.secret))
        else { throw CoralKitError.badPairingProof }
        used = true
        return (peer, request.deviceName, Pairing.code(mac: identity.keys, phone: peer, secret: offer.secret))
    }

    /// The final message, sent once the user saw matching codes.
    public func confirm(macName: String, to peer: PeerKeys, now: Date = Date()) throws -> SealedMessage {
        let envelope = Envelope(deviceID: identity.keys.deviceID, sentAt: now,
                                message: .pairingConfirm(PairingConfirm(linkID: offer.linkID, macName: macName)))
        return try Sealing.seal(envelope, from: identity, to: peer, linkID: offer.linkID)
    }
}

/// The phone side of one pairing attempt, after scanning the QR code.
public final class PhonePairing: @unchecked Sendable {
    private let identity: DeviceIdentity
    private let deviceName: String
    private let replay = ReplayGuard()
    public let offer: PairingOffer
    public let mac: PeerKeys
    /// The 6-digit code to compare with the Mac's.
    public let code: String

    /// Throws `.pairingExpired` for an old offer, `.malformed` for bad keys.
    public init(offer: PairingOffer, identity: DeviceIdentity, deviceName: String, now: Date) throws {
        guard now <= offer.expiresAt else { throw CoralKitError.pairingExpired }
        self.offer = offer
        self.identity = identity
        self.deviceName = deviceName
        mac = try PeerKeys(signingX963: offer.signingKey, agreementX963: offer.agreementKey)
        code = Pairing.code(mac: mac, phone: identity.keys, secret: offer.secret)
    }

    /// The request to send to the Mac.
    public func request(now: Date = Date()) throws -> SealedMessage {
        let request = PairingRequest(signingKey: identity.keys.signingX963, agreementKey: identity.keys.agreementX963,
                                     deviceName: deviceName,
                                     proof: Pairing.proof(secret: offer.secret, macDeviceID: offer.macDeviceID, phone: identity.keys))
        let envelope = Envelope(deviceID: identity.keys.deviceID, sentAt: now, message: .pairingRequest(request))
        return try Sealing.seal(envelope, from: identity, to: mac, linkID: offer.linkID)
    }

    /// Checks the Mac's confirmation. Only the Mac from the QR code can send it.
    public func accept(_ sealed: SealedMessage, now: Date) throws -> PairingConfirm {
        let mac = self.mac
        let envelope = try Sealing.open(sealed, as: identity, peers: { $0 == mac.deviceID ? mac : nil }, replay: replay, now: now)
        guard case .pairingConfirm(let confirm) = envelope.message else { throw CoralKitError.malformed }
        guard confirm.linkID == offer.linkID else { throw CoralKitError.wrongMac }
        return confirm
    }
}
