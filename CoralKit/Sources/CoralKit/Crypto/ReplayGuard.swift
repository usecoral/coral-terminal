import Foundation

/// Remembers (deviceID, nonce) pairs until the message they came with would be rejected as expired anyway.
/// In memory only. That's acceptable because answers expire after 2 minutes and pending items die with the
/// Mac process.
public final class ReplayGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String: Date] = [:]

    public init() {}

    /// Throws `.replayed` if the pair was seen before; otherwise records it until `sentAt + maxAge + maxSkew`.
    public func check(deviceID: String, nonce: Data, sentAt: Date, now: Date, maxAge: TimeInterval) throws {
        lock.lock()
        defer { lock.unlock() }
        seen = seen.filter { $0.value >= now }
        let key = deviceID + "|" + nonce.base64EncodedString()
        if seen[key] != nil { throw CoralKitError.replayed }
        seen[key] = sentAt.addingTimeInterval(maxAge + Sealing.maxSkew)
    }
}
