import Foundation

/// One sealed message as the relay delivers it. Pass it back to `acknowledge` once handled.
public struct RelayMessage: Sendable, Equatable {
    /// The relay's row id. Increases in send order.
    public var rowID: Int64
    public var sealed: SealedMessage

    public init(rowID: Int64, sealed: SealedMessage) {
        self.rowID = rowID
        self.sealed = sealed
    }
}

/// What an inbox stream reports: the connection, the messages, and pings that a Mac's presence changed.
public enum InboxEvent: Sendable, Equatable {
    /// Subscribed and caught up on what was waiting. Again after every rejoin.
    case connected
    /// The connection dropped; the transport is trying to get it back. Once per drop.
    case reconnecting
    case message(RelayMessage)
    /// Phone: a paired Mac's presence changed on the relay; read it with `macPresence()`.
    case presenceChanged
}

/// The relay as both apps see it. Implementations move sealed messages only and never see plaintext,
/// so the relay can be swapped (Supabase today) without touching the apps.
public protocol RelayTransport: Sendable {
    /// Signs this device in, once. Later calls reuse the stored identity.
    func signIn() async throws
    /// The signed-in user's id. Signs in first when needed.
    func userID() async throws -> UUID
    /// Proves the signed-in user holds a device's signing key. The relay refuses `createLink` and
    /// `claimLink` for a device until its user has done this; the latest user to prove it owns the device.
    func registerDevice(_ proof: DeviceProof) async throws
    /// Mac: registers the link from a pairing offer. The phone must claim it within 5 minutes.
    func createLink(id: String, macDeviceID: String) async throws
    /// Phone: claims a link from a scanned offer. Works once per link.
    func claimLink(id: String, deviceID: String) async throws
    /// Either side: drops the link and everything waiting on it.
    func deleteLink(id: String) async throws
    /// IDs of the links this device's relay identity is on, or nil when the transport can't tell. A paired
    /// peer whose link is missing is gone for good: the other side unpaired while this device was away, or the
    /// relay replaced this device's identity (its session was revoked or its user deleted). Pair again.
    func liveLinkIDs() async throws -> Set<String>?
    func send(_ sealed: SealedMessage) async throws
    /// Messages waiting for `deviceID`, then new ones as they arrive, each once, oldest first.
    /// Runs until the consuming task is cancelled.
    func inbox(deviceID: String) -> AsyncThrowingStream<RelayMessage, Error>
    /// `inbox(deviceID:)` plus the connection's state and presence pings. Runs until the consuming task is
    /// cancelled; ends or throws when the connection is lost for good (the caller retries).
    func inboxEvents(deviceID: String) -> AsyncThrowingStream<InboxEvent, Error>
    /// Removes a handled message from the relay.
    func acknowledge(_ message: RelayMessage) async throws
    func putBlob(_ sealed: SealedMessage) async throws -> UUID
    /// Throws `BlobGone` when the relay has no such blob for this device (taken, expired or never sent);
    /// any other error may pass on a retry.
    func blob(id: UUID) async throws -> SealedMessage
    func deleteBlob(id: UUID) async throws
    /// Phone: registers this device's APNs token, replacing an earlier one. `sandbox` for development builds.
    func registerPushToken(deviceID: String, token: Data, sandbox: Bool) async throws
    /// Mac: asks the relay to deliver `sealed` to its recipient as an Apple push. The relay only forwards the
    /// ciphertext; the phone's notification extension opens it. Fails quietly on the relay's side when the
    /// recipient has no token. `collapseID` replaces an earlier push with the same id on the phone.
    func push(_ sealed: SealedMessage, collapseID: String) async throws
    /// Phone: registers a Live Activity push token: the push-to-start token when `macDeviceID` is nil,
    /// else the update token of that Mac's running activity.
    func registerActivityToken(deviceID: String, macDeviceID: String?, token: Data, sandbox: Bool) async throws
    /// Phone: forgets the update token of a Mac's activity that ended or was dismissed.
    func clearActivityToken(deviceID: String, macDeviceID: String) async throws
    /// Mac: how many items wait on the phone's user here. The relay starts, updates or ends that phone's
    /// Live Activity for this Mac. Plaintext by design: only counts, a time and the Mac's name, never content.
    func updateActivity(linkID: String, from: String, to: String, state: ActivityState) async throws
    /// Mac: records whether it is online, asleep or quit on every link it is on. Plaintext by design, like
    /// timing: the relay learns when the Mac is awake.
    func setPresence(_ state: MacPresenceState) async throws
    /// Phone: each paired Mac's last presence, keyed by linkID, or nil when the transport can't tell. A link
    /// whose Mac never wrote one (an older build) has no entry.
    func macPresence() async throws -> [String: MacPresence]?
}

extension RelayTransport {
    /// Signs in, then registers `identity`'s device for the signed-in user. Call before `createLink`/`claimLink`.
    public func registerDevice(identity: DeviceIdentity, now: Date) async throws {
        try await signIn()
        let uid = try await userID()
        try await registerDevice(DeviceProof.make(identity: identity, uid: uid, now: now))
    }

    /// Transports that can't list links (test fakes) never make the apps drop a peer.
    public func liveLinkIDs() async throws -> Set<String>? { nil }

    /// Transports without connection events (test fakes): connected at once, then the inbox's messages.
    public func inboxEvents(deviceID: String) -> AsyncThrowingStream<InboxEvent, Error> {
        messageEvents(deviceID: deviceID)
    }

    /// `.connected`, then `inbox(deviceID:)`'s messages as `.message`. What `inboxEvents` does by default.
    public func messageEvents(deviceID: String) -> AsyncThrowingStream<InboxEvent, Error> {
        let messages = inbox(deviceID: deviceID)
        let (stream, continuation) = AsyncThrowingStream<InboxEvent, Error>.makeStream()
        let task = Task {
            continuation.yield(.connected)
            do {
                for try await message in messages { continuation.yield(.message(message)) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    public func setPresence(_ state: MacPresenceState) async throws {}
    public func macPresence() async throws -> [String: MacPresence]? { nil }
}

/// What a Live Activity shows for one Mac. Apple sees it, so it never carries agent names or content.
public struct ActivityState: Codable, Equatable, Hashable, Sendable {
    public var waiting: Int
    /// When the oldest waiting item was asked; nil when nothing waits.
    public var oldestSince: Date?
    public var macName: String

    public init(waiting: Int, oldestSince: Date?, macName: String) {
        self.waiting = waiting
        self.oldestSince = oldestSince
        self.macName = macName
    }
}

/// `RelayTransport.blob(id:)`: the relay has no such blob for this device.
public struct BlobGone: Error, Equatable, Sendable {
    public init() {}
}
