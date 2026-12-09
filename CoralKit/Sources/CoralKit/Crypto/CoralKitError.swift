import Foundation

/// Every reason CoralKit rejects a message, a pairing attempt or an answer.
public enum CoralKitError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case wrongRecipient
    case unknownDevice
    case decryptionFailed
    case badSignature
    case senderMismatch
    case expired
    case fromFuture
    case replayed
    case malformed

    case pairingExpired
    case pairingAlreadyUsed
    case badPairingProof
    case notPairingRequest
    case wrongMac

    case itemNotPending
    case choiceDoesNotFit
    case notAnAnswer
}
