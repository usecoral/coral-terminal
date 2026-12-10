#if os(macOS)
import Foundation

/// One note from the "Send Feedback…" sheet: exactly what the sheet shows, nothing else.
public struct Feedback: Sendable, Equatable {
    public enum App: String, Sendable, Equatable {
        case island
        case terminal
    }

    /// What the sender refuses before any request, so the sheet can say what to fix.
    public enum Problem: Error, Equatable {
        case emptyText
        case textTooLong
        case versionsTooLong
        case invalidEmail
    }

    /// Caps, counted in Unicode scalars like the server (`char_length`). The sheet should count the same way.
    public static let maxText = 5000
    public static let maxVersions = 200
    public static let maxEmail = 254

    /// Made once per note and kept with the unsent text, so a retry is the same note, not a second one.
    public var id: UUID
    public var app: App
    /// What happened, as typed.
    public var text: String
    /// The one line the sheet shows, e.g. "Coral Terminal 0.1.7 (11) · macOS 26.1 · Mac15,6". Nil when unticked.
    public var versions: String?
    /// Only when the person typed one, for a reply.
    public var email: String?

    public init(id: UUID = UUID(), app: App, text: String, versions: String?, email: String?) {
        self.id = id
        self.app = app
        self.text = text
        self.versions = versions
        self.email = email
    }

    /// The note as sent: trimmed, empty optional fields as nil, invisible control characters dropped (tabs and
    /// newlines stay). Throws the first problem.
    public func checked() throws(Problem) -> Feedback {
        var note = self
        note.text = Self.clean(text)
        guard !note.text.isEmpty else { throw .emptyText }
        guard note.text.unicodeScalars.count <= Self.maxText else { throw .textTooLong }

        // One line: the server refuses tabs and newlines here.
        note.versions = versions.map { Self.clean($0).replacing(/[\t\n]+/, with: " ") }
        if note.versions?.isEmpty == true { note.versions = nil }
        if let line = note.versions, line.unicodeScalars.count > Self.maxVersions { throw .versionsTooLong }

        note.email = email.map { Self.clean($0) }
        if note.email?.isEmpty == true { note.email = nil }
        if let email = note.email, !Self.looksLikeEmail(email) { throw .invalidEmail }
        return note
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

    /// The request body: exactly these keys, with null for an unticked line or no email.
    struct Body: Encodable, Equatable {
        let id: String
        let app: String
        let text: String
        let versions: String?
        let email: String?

        enum CodingKeys: String, CodingKey { case id, app, text, versions, email }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(app, forKey: .app)
            try container.encode(text, forKey: .text)
            try container.encode(versions, forKey: .versions)
            try container.encode(email, forKey: .email)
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
        request.httpBody = try JSONEncoder().encode(Body(id: note.id.uuidString.lowercased(), app: note.app.rawValue,
                                                         text: note.text, versions: note.versions, email: note.email))
        request.timeoutInterval = 30
        return request
    }
}
#endif
