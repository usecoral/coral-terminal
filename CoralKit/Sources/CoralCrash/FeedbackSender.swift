#if os(macOS)
import Foundation

/// One note from the "Send Feedback…" sheet, or one rating from the "Rate Coral Terminal" card: exactly what the sheet
/// or the card shows, nothing else.
public struct Feedback: Sendable, Equatable {
    public enum App: String, Sendable, Equatable {
        case island
        case terminal
    }

    /// Whether a rating may be quoted on usecoral.app, and how: never (the default), with the person's X handle, or
    /// without a name.
    public enum Quote: String, Sendable, Equatable {
        case none
        case handle
        case anonymous
    }

    /// What the sender refuses before any request, so the sheet can say what to fix.
    public enum Problem: Error, Equatable {
        case emptyText
        case textTooLong
        case versionsTooLong
        case invalidEmail
        /// Not a whole number of stars from 1 to 5.
        case invalidRating
        /// A pick that isn't one of `tagsAllowed`, or more than `maxTags`.
        case invalidTags
        /// Not an X handle: an optional @, then 1 to 15 letters, digits or underscores.
        case invalidHandle
        /// Quoted with the X handle and no handle, or picks, a handle or a quote on a note without stars.
        case invalidQuote
    }

    /// Caps, counted in Unicode scalars like the server (`char_length`). The sheet should count the same way.
    public static let maxText = 5000
    public static let maxVersions = 200
    public static let maxEmail = 254
    /// The rating card's picks, as the server knows them.
    public static let tagsAllowed: Set<String> = ["fast", "easy", "looks", "saves_time", "agents", "buggy", "slow", "hard",
                                                   "missing", "other"]
    public static let maxTags = 6

    /// Made once per note and kept with the unsent text, so a retry is the same note, not a second one.
    public var id: UUID
    public var app: App
    /// What happened, as typed.
    public var text: String
    /// The one line the sheet shows, e.g. "Coral Terminal 0.1.7 (11) · macOS 26.1 · Mac15,6". Nil when unticked.
    public var versions: String?
    /// Only when the person typed one, for a reply.
    public var email: String?
    /// The stars, 1 to 5, from the rating card; nil for a plain note.
    public var rating: Int?
    /// The rating card's picks (`tagsAllowed`), in the order picked.
    public var tags: [String]
    /// The person's X handle, only when typed.
    public var xHandle: String?
    /// Whether the rating may be quoted on usecoral.app.
    public var quote: Quote

    public init(id: UUID = UUID(), app: App, text: String, versions: String?, email: String?, rating: Int? = nil,
                tags: [String] = [], xHandle: String? = nil, quote: Quote = .none) {
        self.id = id
        self.app = app
        self.text = text
        self.versions = versions
        self.email = email
        self.rating = rating
        self.tags = tags
        self.xHandle = xHandle
        self.quote = quote
    }

    /// The note as sent: trimmed, empty optional fields as nil, invisible control characters dropped (tabs and
    /// newlines stay). Throws the first problem.
    public func checked() throws(Problem) -> Feedback {
        var note = self
        note.text = Self.clean(text)
        if let rating {
            guard (1...5).contains(rating) else { throw .invalidRating }
        } else {
            // Only a rating may come without words.
            guard note.text.isEmpty == false else { throw .emptyText }
        }
        guard note.text.unicodeScalars.count <= Self.maxText else { throw .textTooLong }

        // One line: the server refuses tabs and newlines here.
        note.versions = versions.map { Self.clean($0).replacing(/[\t\n]+/, with: " ") }
        if note.versions?.isEmpty == true { note.versions = nil }
        if let line = note.versions, line.unicodeScalars.count > Self.maxVersions { throw .versionsTooLong }

        note.email = email.map { Self.clean($0) }
        if note.email?.isEmpty == true { note.email = nil }
        if let email = note.email, !Self.looksLikeEmail(email) { throw .invalidEmail }

        // The picks once each, in the order picked.
        var seen = Set<String>()
        note.tags = tags.filter { seen.insert($0).inserted }
        guard note.tags.allSatisfy(Self.tagsAllowed.contains), note.tags.count <= Self.maxTags else { throw .invalidTags }

        note.xHandle = xHandle.map { Self.clean($0) }
        if note.xHandle?.isEmpty == true { note.xHandle = nil }
        if let handle = note.xHandle {
            guard Self.isHandle(handle) else { throw .invalidHandle }
            note.xHandle = String(handle.unicodeScalars.drop { $0 == "@" })
        }

        if rating == nil, !note.tags.isEmpty || note.xHandle != nil || note.quote != .none { throw .invalidQuote }
        if note.quote == .handle, note.xHandle == nil { throw .invalidQuote }
        return note
    }

    /// An X handle as the server takes it: an optional @, then 1 to 15 ASCII letters, digits or underscores. Read
    /// scalar by scalar, so a letter with a combining mark is refused, as the server's regex refuses it.
    public static func isHandle(_ value: String) -> Bool {
        var scalars = Substring.UnicodeScalarView(value.unicodeScalars)
        if scalars.first == "@" { scalars = scalars.dropFirst() }
        return (1...15).contains(scalars.count) && scalars.allSatisfy { scalar in
            scalar.isASCII && (scalar == "_" || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
                || ("0"..."9").contains(scalar))
        }
    }

    /// A light shape check, the same as the server's: something@something.something, no spaces, at most 254.
    public static func looksLikeEmail(_ email: String) -> Bool {
        email.unicodeScalars.count <= maxEmail
            && email.wholeMatch(of: /[^\s@]+@[^\s@]+\.[^\s@]+/) != nil
    }

    private static func clean(_ value: String) -> String {
        let kept = value.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.filter { scalar in
            scalar == "\t" || scalar == "\n" || !(scalar.value < 0x20 || scalar.value == 0x7F)
        }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Sends one note from the "Send Feedback…" sheet to the `feedback` Edge Function on Coral's relay
/// (supabase/functions/feedback). Only called when the person clicks Send.
///
/// Same path as crash reports: an anonymous identity of its own, never the relay's, and plain URLSession, no SDK.
/// Pass the crash sender's `Crash/auth.json`: one anonymous identity for both, since neither stores it.
public struct FeedbackSender: Sendable {
    public enum Failure: Error, Equatable {
        /// Refused before sending: nothing went out.
        case invalid(Feedback.Problem)
        case rateLimited
        case refused(Int)
        case network
    }

    public let url: URL
    public let key: String
    public let authFile: URL
    public var session: URLSession = .shared

    public init(url: URL, key: String, authFile: URL, session: URLSession = .shared) {
        self.url = url
        self.key = key
        self.authFile = authFile
        self.session = session
    }

    /// The request body: exactly these keys, with null for an unticked line or no email. A rating adds `rating`,
    /// `tags`, `x_handle` and `quote` (null for no picks or no handle); a plain note leaves them out, so a server from
    /// before ratings still takes it.
    struct Body: Encodable, Equatable {
        let id: String
        let app: String
        let text: String
        let versions: String?
        let email: String?
        var rating: Int? = nil
        var tags: [String]? = nil
        var xHandle: String? = nil
        var quote: String? = nil

        init(_ note: Feedback) {
            id = note.id.uuidString.lowercased()
            app = note.app.rawValue
            text = note.text
            versions = note.versions
            email = note.email
            if let stars = note.rating {
                rating = stars
                tags = note.tags.isEmpty ? nil : note.tags
                xHandle = note.xHandle
                quote = note.quote.rawValue
            }
        }

        enum CodingKeys: String, CodingKey {
            case id, app, text, versions, email, rating, tags, quote
            case xHandle = "x_handle"
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(app, forKey: .app)
            try container.encode(text, forKey: .text)
            try container.encode(versions, forKey: .versions)
            try container.encode(email, forKey: .email)
            guard let rating else { return }
            try container.encode(rating, forKey: .rating)
            try container.encode(tags, forKey: .tags)
            try container.encode(xHandle, forKey: .xHandle)
            try container.encode(quote, forKey: .quote)
        }
    }

    public func send(_ feedback: Feedback) async throws {
        let note: Feedback
        do {
            note = try feedback.checked()
        } catch {
            throw Failure.invalid(error)
        }
        let identity = AnonymousIdentity(url: url, key: key, authFile: authFile, session: session)
        do {
            try await identity.deliver { token in try feedbackRequest(note, token: token) }
        } catch let failure as AnonymousIdentity.Failure {
            switch failure {
            case .rateLimited: throw Failure.rateLimited
            case .refused(let status): throw Failure.refused(status)
            case .network: throw Failure.network
            }
        }
    }

    /// The request for a note already `checked()`.
    func feedbackRequest(_ note: Feedback, token: String) throws -> URLRequest {
        var request = URLRequest(url: url.appendingPathComponent("functions/v1/feedback"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(Body(note))
        request.timeoutInterval = 30
        return request
    }
}
#endif
