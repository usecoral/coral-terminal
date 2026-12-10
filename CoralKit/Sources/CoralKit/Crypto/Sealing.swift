#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// What the relay stores and forwards. Only from/to/linkID are readable by it.
public struct SealedMessage: Codable, Sendable, Equatable {
    public var v: Int
    public var linkID: String
    /// Sender's deviceID.
    public var from: String
    /// Recipient's deviceID.
    public var to: String
    /// HPKE encapsulated key.
    public var enc: Data
    public var ciphertext: Data

    public init(v: Int, linkID: String, from: String, to: String, enc: Data, ciphertext: Data) {
        self.v = v
        self.linkID = linkID
        self.from = from
        self.to = to
        self.enc = enc
        self.ciphertext = ciphertext
    }

    /// Marks a sync request in place of an HPKE key, which is never this short.
    static let syncMarker = Data("coral-sync-v1".utf8)

    /// Asks `to` to send its current state again. Unsigned and empty, so sending it needs no key (on the
    /// phone, no Face ID). The relay only lets the link's own device insert it, and a forged one can only
    /// make the peer resend state that is sealed to that device anyway.
    public static func syncRequest(linkID: String, from: String, to: String) -> SealedMessage {
        SealedMessage(v: Sealing.version, linkID: linkID, from: from, to: to, enc: syncMarker, ciphertext: Data([0]))
    }

    public var isSyncRequest: Bool { v == Sealing.version && enc == Self.syncMarker }
}

/// Inside the ciphertext of an unsigned read: a request that only asks the Mac to send something the phone may read
/// anyway, sealed to the Mac but not signed, so sending it needs no key (on the phone, no Face ID). Its keys never
/// decode as a `SignedEnvelope`, so it can't pass for a signed message.
struct UnsignedRead: Codable {
    var read: String
    var sentAt: Date
    var conversation: ConversationRequest?
    var diff: DiffRequest?
}

/// What an unsigned read asks for.
public enum UnsignedReadRequest: Equatable, Sendable {
    case conversation(ConversationRequest)
    case diff(DiffRequest)
}

/// Inside the ciphertext: the envelope's exact bytes plus the sender's signature over them.
struct SignedEnvelope: Codable {
    var envelope: Data
    /// ECDSA, DER.
    var signature: Data
}

/// Signs, encrypts, decrypts and checks messages between two paired devices.
public enum Sealing {
    public static let maxSkew: TimeInterval = 30
    /// Answers and asks.
    public static let answerMaxAge: TimeInterval = 120
    /// Everything else (the relay keeps rows at most 24 h).
    public static let relayMaxAge: TimeInterval = 24 * 3600

    static let version = 1
    static let ciphersuite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    static func info(linkID: String, to: String) -> Data { Data("coral-v1|\(linkID)|\(to)".utf8) }

    static func aad(v: Int, linkID: String, from: String, to: String) -> Data {
        Data("coral-v1|\(v)|\(linkID)|\(from)|\(to)".utf8)
    }

    /// Domain-separated signing input: binds the envelope to this link and recipient so the relay can't re-target it.
    static func signingInput(linkID: String, to: String, envelope: Data) -> Data {
        Data("coral-sig-v1|\(linkID)|\(to)|".utf8) + envelope
    }

    public static func seal(_ envelope: Envelope, from me: DeviceIdentity, to peer: PeerKeys, linkID: String) throws -> SealedMessage {
        guard envelope.deviceID == me.keys.deviceID else { throw CoralKitError.senderMismatch }
        let bytes = try Wire.encoder().encode(envelope)
        let signature = try me.sign(signingInput(linkID: linkID, to: peer.deviceID, envelope: bytes)).derRepresentation
        return try seal(signed: SignedEnvelope(envelope: bytes, signature: signature), from: me.keys.deviceID, to: peer,
                        linkID: linkID)
    }

    /// Encrypts an already signed envelope. Split out so tests can seal hand-built (bad) signatures.
    static func seal(signed: SignedEnvelope, from: String, to peer: PeerKeys, linkID: String) throws -> SealedMessage {
        try seal(plaintext: try Wire.encoder().encode(signed), from: from, to: peer, linkID: linkID)
    }

    static func seal(plaintext: Data, from: String, to peer: PeerKeys, linkID: String) throws -> SealedMessage {
        var sender = try HPKE.Sender(recipientKey: peer.agreement, ciphersuite: ciphersuite,
                                     info: info(linkID: linkID, to: peer.deviceID))
        let ciphertext = try sender.seal(plaintext, authenticating: aad(v: version, linkID: linkID, from: from, to: peer.deviceID))
        return SealedMessage(v: version, linkID: linkID, from: from, to: peer.deviceID, enc: sender.encapsulatedKey,
                             ciphertext: ciphertext)
    }

    /// Full receive path. Order matters (cheap checks first, signature before trusting any field):
    /// 1 sealed.v == 1 else `.unsupportedVersion`; 2 sealed.to is me else `.wrongRecipient`;
    /// 3 the sender is a known peer else `.unknownDevice`; 4 decrypt else `.decryptionFailed`;
    /// 5 decode and verify the signature (`.malformed`, `.badSignature`);
    /// 6 decode the envelope (`.malformed`), envelope.v == 1, envelope.deviceID == sealed.from (`.senderMismatch`);
    /// 7 freshness (`.fromFuture`, `.expired`); 8 replay (`.replayed`).
    /// Returns the envelope, which may be `.unknown`; the caller ignores that.
    public static func open(_ sealed: SealedMessage, as me: DeviceIdentity, peers: (String) -> PeerKeys?,
                            replay: ReplayGuard, now: Date = Date()) throws -> Envelope {
        try checkHeader(sealed, me: me)
        guard let peer = peers(sealed.from) else { throw CoralKitError.unknownDevice }
        let signed = try decrypt(sealed, me: me)
        try verify(signed, peer: peer, sealed: sealed)
        let envelope = try decodeEnvelope(signed.envelope)
        guard envelope.deviceID == sealed.from else { throw CoralKitError.senderMismatch }
        let maxAge: TimeInterval
        switch envelope.message {
        case .answer, .ask, .message, .startAgent, .computerMessage, .computerControl, .addServer, .addServerResult,
             .handoffRequest, .handoffAction, .messageUndo:
            maxAge = answerMaxAge
        default: maxAge = relayMaxAge
        }
        try checkFresh(envelope, maxAge: maxAge, replay: replay, now: now)
        return envelope
    }

    /// A conversation page request, sealed to `peer` but unsigned. Only the asking device can open the page the Mac
    /// sends back, so a forged or replayed request makes the Mac resend what that device may already read; the
    /// relay only lets the link's own device insert it.
    public static func sealUnsignedRead(_ request: ConversationRequest, from: String, to peer: PeerKeys, linkID: String,
                                        now: Date = Date()) throws -> SealedMessage {
        let read = UnsignedRead(read: "conversation", sentAt: now, conversation: request)
        return try seal(plaintext: try Wire.encoder().encode(read), from: from, to: peer, linkID: linkID)
    }

    /// A diff request, sealed and unsigned like `sealUnsignedRead(_ ConversationRequest…)`: the reply only goes to
    /// the asking device, and only for a session the Mac already shares with it.
    public static func sealUnsignedRead(_ request: DiffRequest, from: String, to peer: PeerKeys, linkID: String,
                                        now: Date = Date()) throws -> SealedMessage {
        let read = UnsignedRead(read: "diff", sentAt: now, diff: request)
        return try seal(plaintext: try Wire.encoder().encode(read), from: from, to: peer, linkID: linkID)
    }

    /// The conversation request in `sealed` when it's an unsigned read, sent in the last `answerMaxAge` seconds;
    /// nil for anything else (signed messages included). Call it only for a sender already known to be paired: it
    /// proves nothing about who sent it. Nothing but a read may ever be accepted this way.
    public static func openUnsignedRead(_ sealed: SealedMessage, as me: DeviceIdentity,
                                        now: Date = Date()) -> ConversationRequest? {
        guard case .conversation(let request) = openAnyUnsignedRead(sealed, as: me, now: now) else { return nil }
        return request
    }

    /// The read in `sealed` (a conversation page or a diff), with the same checks as `openUnsignedRead`.
    public static func openAnyUnsignedRead(_ sealed: SealedMessage, as me: DeviceIdentity,
                                           now: Date = Date()) -> UnsignedReadRequest? {
        guard (try? checkHeader(sealed, me: me)) != nil, let plaintext = try? decryptPlaintext(sealed, me: me),
              let read = try? Wire.decoder().decode(UnsignedRead.self, from: plaintext),
              read.sentAt <= now.addingTimeInterval(maxSkew), now.timeIntervalSince(read.sentAt) <= answerMaxAge
        else { return nil }
        switch read.read {
        case "conversation": return read.conversation.map(UnsignedReadRequest.conversation)
        case "diff": return read.diff.map(UnsignedReadRequest.diff)
        default: return nil
        }
    }

    /// Pairing only: like `open`, but the sender is not yet known; its keys come from the request itself.
    static func openPairingRequest(_ sealed: SealedMessage, as me: DeviceIdentity, replay: ReplayGuard,
                                   now: Date) throws -> (Envelope, PairingRequest, PeerKeys) {
        try checkHeader(sealed, me: me)
        let signed = try decrypt(sealed, me: me)
        let envelope = try decodeEnvelope(signed.envelope)
        guard case .pairingRequest(let request) = envelope.message else { throw CoralKitError.notPairingRequest }
        let peer = try PeerKeys(signingX963: request.signingKey, agreementX963: request.agreementKey)
        guard peer.deviceID == sealed.from, envelope.deviceID == sealed.from else { throw CoralKitError.senderMismatch }
        try verify(signed, peer: peer, sealed: sealed)
        try checkFresh(envelope, maxAge: answerMaxAge, replay: replay, now: now)
        return (envelope, request, peer)
    }

    private static func checkHeader(_ sealed: SealedMessage, me: DeviceIdentity) throws {
        guard sealed.v == version else { throw CoralKitError.unsupportedVersion(sealed.v) }
        guard sealed.to == me.keys.deviceID else { throw CoralKitError.wrongRecipient }
    }

    private static func decryptPlaintext(_ sealed: SealedMessage, me: DeviceIdentity) throws -> Data {
        do {
            var recipient = try me.makeRecipient(encapsulatedKey: sealed.enc, info: info(linkID: sealed.linkID, to: sealed.to))
            return try recipient.open(sealed.ciphertext,
                                      authenticating: aad(v: sealed.v, linkID: sealed.linkID, from: sealed.from, to: sealed.to))
        } catch {
            throw CoralKitError.decryptionFailed
        }
    }

    private static func decrypt(_ sealed: SealedMessage, me: DeviceIdentity) throws -> SignedEnvelope {
        let plaintext = try decryptPlaintext(sealed, me: me)
        do {
            return try Wire.decoder().decode(SignedEnvelope.self, from: plaintext)
        } catch {
            throw CoralKitError.malformed
        }
    }

    private static func verify(_ signed: SignedEnvelope, peer: PeerKeys, sealed: SealedMessage) throws {
        guard let signature = try? P256.Signing.ECDSASignature(derRepresentation: signed.signature),
              peer.signing.isValidSignature(signature, for: signingInput(linkID: sealed.linkID, to: sealed.to,
                                                                         envelope: signed.envelope))
        else { throw CoralKitError.badSignature }
    }

    private static func decodeEnvelope(_ bytes: Data) throws -> Envelope {
        let envelope: Envelope
        do {
            envelope = try Wire.decoder().decode(Envelope.self, from: bytes)
        } catch {
            throw CoralKitError.malformed
        }
        guard envelope.v == Envelope.currentVersion else { throw CoralKitError.unsupportedVersion(envelope.v) }
        return envelope
    }

    private static func checkFresh(_ envelope: Envelope, maxAge: TimeInterval, replay: ReplayGuard, now: Date) throws {
        if envelope.sentAt > now.addingTimeInterval(maxSkew) { throw CoralKitError.fromFuture }
        if now.timeIntervalSince(envelope.sentAt) > maxAge { throw CoralKitError.expired }
        try replay.check(deviceID: envelope.deviceID, nonce: envelope.nonce, sentAt: envelope.sentAt, now: now, maxAge: maxAge)
    }
}
