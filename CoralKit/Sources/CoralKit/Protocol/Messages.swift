import Foundation

/// A queue item is gone, and how it was settled.
public struct ItemResolved: Codable, Equatable, Hashable, Sendable {
    public var itemID: UUID
    public var sessionID: String
    /// "phone", "mac", "terminal" or "dropped".
    public var how: String

    public init(itemID: UUID, sessionID: String, how: String) {
        self.itemID = itemID
        self.sessionID = sessionID
        self.how = how
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(UUID.self, forKey: .itemID)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        how = try c.value(.how, or: "")
    }
}

/// A session's brief changed.
public struct BriefUpdate: Codable, Equatable, Hashable, Sendable {
    public var sessionID: String
    public var brief: Brief

    public init(sessionID: String, brief: Brief) {
        self.sessionID = sessionID
        self.brief = brief
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        brief = try c.value(.brief, or: Brief())
    }
}

/// Phone → Mac, the first message of pairing. Keys are x963 public key bytes.
public struct PairingRequest: Codable, Equatable, Hashable, Sendable {
    public var signingKey: Data
    public var agreementKey: Data
    public var deviceName: String
    /// HMAC-SHA256 keyed by the QR secret; see `Pairing.proofInput`.
    public var proof: Data

    public init(signingKey: Data, agreementKey: Data, deviceName: String, proof: Data) {
        self.signingKey = signingKey
        self.agreementKey = agreementKey
        self.deviceName = deviceName
        self.proof = proof
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signingKey = try c.decode(Data.self, forKey: .signingKey)
        agreementKey = try c.decode(Data.self, forKey: .agreementKey)
        deviceName = try c.value(.deviceName, or: "")
        proof = try c.value(.proof, or: Data())
    }
}

/// Mac → phone, the last message of pairing.
public struct PairingConfirm: Codable, Equatable, Hashable, Sendable {
    public var linkID: String
    public var macName: String

    public init(linkID: String, macName: String) {
        self.linkID = linkID
        self.macName = macName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        linkID = try c.decode(String.self, forKey: .linkID)
        macName = try c.value(.macName, or: "")
    }
}

/// Mac → phone: the Mac stopped relaying to its phones for now. Cleared by the next snapshot.
public struct RelayPaused: Codable, Equatable, Hashable, Sendable {
    /// Why, "plan" today. Missing decodes as "".
    public var reason: String

    public init(reason: String) {
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reason = try c.value(.reason, or: "")
    }
}

/// Either side ends the link with this device.
public struct Revoke: Codable, Equatable, Hashable, Sendable {
    public var deviceID: String

    public init(deviceID: String) {
        self.deviceID = deviceID
    }
}

/// Mac → phone, only inside an Apple push: a new queue item plus what the lock screen needs to name its agent.
/// Sent trimmed so the sealed push fits Apple's 4 KB limit (see `trimmed(toFit:)`).
public struct PushNotice: Codable, Equatable, Hashable, Sendable {
    public var item: QueueItem
    /// The agent's task, "Stripe checkout".
    public var title: String
    /// "Claude Code · shop/web".
    public var subtitle: String
    /// True when the permission's title and detail are whole, so the lock screen may offer Allow.
    public var complete: Bool
    /// False on Coral Free: the lock screen shows the request without answer actions. Nil: an older Mac, read as allowed.
    public var phoneActions: Bool?

    public init(item: QueueItem, title: String, subtitle: String, complete: Bool = true, phoneActions: Bool? = nil) {
        self.item = item
        self.title = title
        self.subtitle = subtitle
        self.complete = complete
        self.phoneActions = phoneActions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decode(QueueItem.self, forKey: .item)
        title = try c.value(.title, or: "")
        subtitle = try c.value(.subtitle, or: "")
        // Missing means a sender that didn't say: fail closed.
        complete = try c.value(.complete, or: false)
        phoneActions = try? c.decodeIfPresent(Bool.self, forKey: .phoneActions)
    }

    /// A copy whose payload JSON is at most `bytes`, cutting long text first, then option descriptions,
    /// then options past four. Nil if even the smallest copy doesn't fit. A copy whose permission title or detail
    /// was cut isn't `complete`.
    public func trimmed(toFit bytes: Int) -> PushNotice? {
        let steps: [(Int, Bool, Int)] = [(400, true, 4), (200, true, 4), (120, false, 4), (80, false, 4), (60, false, 2)]
        if size(self) <= bytes { return self }
        for (limit, keepDescriptions, maxOptions) in steps {
            let copy = cut(limit: limit, keepDescriptions: keepDescriptions, maxOptions: maxOptions)
            if size(copy) <= bytes { return copy }
        }
        return nil
    }

    private func cut(limit: Int, keepDescriptions: Bool, maxOptions: Int) -> PushNotice {
        func clip(_ s: String) -> String { s.count > limit ? String(s.prefix(limit - 1)) + "…" : s }
        func clip(_ s: String?) -> String? { s.map { clip($0) } }
        var copy = self
        copy.title = clip(title)
        copy.subtitle = clip(subtitle)
        switch item.content {
        case .permission(var p):
            let whole = p
            p.title = clip(p.title)
            p.detail = clip(p.detail)
            p.alwaysLabel = clip(p.alwaysLabel)
            p.reason = clip(p.reason)
            copy.item.content = .permission(p)
            copy.complete = complete && p.title == whole.title && p.detail == whole.detail
        case .questions(let questions):
            copy.item.content = .questions(questions.map { q in
                var q = q
                // Question text is the answer's key, so it stays whole; only what's shown is cut.
                q.header = clip(q.header)
                q.options = q.options.prefix(maxOptions).map { o in
                    QueueItem.Option(label: o.label, description: keepDescriptions ? clip(o.description) : nil)
                }
                return q
            })
        case .stuck(var alert):
            alert.errorText = clip(alert.errorText)
            copy.item.content = .stuck(alert)
        case .unsupported:
            break
        }
        return copy
    }

    private func size(_ notice: PushNotice) -> Int {
        (try? Wire.encoder().encode(notice).count) ?? .max
    }
}

/// Mac → phone: introduces a server with relay mode on (it reaches the phone through the relay itself). The server made
/// its own keys and the link `linkID` with itself as that link's Mac; the phone trusts it because this Mac vouches
/// for it. Keys are x963 public key bytes. Fresh for 120 s, like an answer.
public struct AddServer: Codable, Equatable, Hashable, Sendable {
    public var linkID: UUID
    /// The server's name in Coral, "dev-box".
    public var name: String
    /// The server's own deviceID.
    public var deviceID: String
    public var signingKey: Data
    public var agreementKey: Data
    /// The introducing Mac's name, for "From <macName>".
    public var macName: String

    public init(linkID: UUID, name: String, deviceID: String, signingKey: Data, agreementKey: Data, macName: String) {
        self.linkID = linkID
        self.name = name
        self.deviceID = deviceID
        self.signingKey = signingKey
        self.agreementKey = agreementKey
        self.macName = macName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        linkID = try c.decode(UUID.self, forKey: .linkID)
        name = try c.value(.name, or: "")
        deviceID = try c.decode(String.self, forKey: .deviceID)
        signingKey = try c.decode(Data.self, forKey: .signingKey)
        agreementKey = try c.decode(Data.self, forKey: .agreementKey)
        macName = try c.value(.macName, or: "")
    }
}

/// Phone → Mac: the user confirmed (Face ID) or declined the server `linkID`. Fresh for 120 s.
public struct AddServerResult: Codable, Equatable, Hashable, Sendable {
    public var linkID: UUID
    public var accepted: Bool

    public init(linkID: UUID, accepted: Bool) {
        self.linkID = linkID
        self.accepted = accepted
    }
}

/// Mac → phone: relay mode for the server on link `linkID` is off; forget it. Phone → Mac: the user removed that
/// server on the phone, so the Mac drops the phone from the server.
public struct RemoveServer: Codable, Equatable, Hashable, Sendable {
    public var linkID: UUID

    public init(linkID: UUID) {
        self.linkID = linkID
    }
}
