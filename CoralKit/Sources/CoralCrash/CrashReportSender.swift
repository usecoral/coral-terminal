#if os(macOS)
import Foundation

/// Sends one crash report to the `crash` Edge Function on Coral's relay (supabase/functions/crash). Only called when
/// the user clicks Send.
///
/// It signs in anonymously with an identity of its own, kept in `Crash/auth.json`, not the relay's: a report can't
/// be tied to the Mac's phone pairing, and the two never race to refresh one token. Plain URLSession, no SDK.
public struct CrashReportSender: Sendable {
    public enum Failure: Error, Equatable {
        case notConfigured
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

    /// The request body: what the function stores. All of it is in `report.text` too, as shown.
    struct Body: Codable, Equatable {
        let id: String
        let appVersion: String
        let osVersion: String
        let model: String
        let report: String
    }

    public func send(_ report: CrashReport) async throws {
        do {
            try await identity.deliver { token in try crashRequest(report, token: token) }
        } catch let failure as AnonymousIdentity.Failure {
            switch failure {
            case .rateLimited: throw Failure.rateLimited
            case .refused(let status): throw Failure.refused(status)
            case .network: throw Failure.network
            }
        }
    }

    var identity: AnonymousIdentity { AnonymousIdentity(url: url, key: key, authFile: authFile, session: session) }

    // MARK: Requests

    func crashRequest(_ report: CrashReport, token: String) throws -> URLRequest {
        var request = URLRequest(url: url.appendingPathComponent("functions/v1/crash"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(Body(id: report.id.uuidString.lowercased(),
                                                         appVersion: report.appVersion, osVersion: report.osVersion,
                                                         model: report.model, report: report.text))
        request.timeoutInterval = 30
        return request
    }
}

// MARK: Anonymous identity

/// The anonymous Supabase identity a sender signs in with, kept in `authFile` (0600). Shared by the crash and
/// feedback senders: both store nothing tied to it, it only counts their limits. Plain URLSession, no SDK.
struct AnonymousIdentity: Sendable {
    enum Failure: Error, Equatable {
        case rateLimited
        case refused(Int)
        case network
    }

    struct StoredSession: Codable, Equatable {
        var accessToken: String
        var refreshToken: String
        var expiresAt: TimeInterval
    }

    let url: URL
    let key: String
    let authFile: URL
    let session: URLSession

    /// Sends the request `make` builds for a token and returns its status. A 401 means the stored identity is gone
    /// (deleted or revoked): it starts a new one and sends again, once.
    /// Posts and reads the answer as both senders do: done on 2xx, `rateLimited` on 429, else `refused`.
    func deliver(_ make: (String) throws -> URLRequest) async throws {
        let code = try await post(make)
        switch code {
        case 200..<300: return
        case 429: throw Failure.rateLimited
        default: throw Failure.refused(code)
        }
    }

    func post(_ make: (String) throws -> URLRequest) async throws -> Int {
        var auth = try await usableSession()
        var code = try await status(of: make(auth.accessToken))
        if code == 401 {
            try? FileManager.default.removeItem(at: authFile)
            auth = try await signUp()
            code = try await status(of: make(auth.accessToken))
        }
        return code
    }

    private func status(of request: URLRequest) async throws -> Int {
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            throw Failure.network
        }
    }


    private func usableSession() async throws -> StoredSession {
        if let data = try? Data(contentsOf: authFile),
           let stored = try? JSONDecoder().decode(StoredSession.self, from: data) {
            if stored.expiresAt > Date().timeIntervalSince1970 + 60 { return stored }
            if let refreshed = try? await refresh(stored) { return refreshed }
        }
        return try await signUp()
    }

    private func signUp() async throws -> StoredSession {
        var request = authRequest(path: "auth/v1/signup")
        request.httpBody = Data("{}".utf8)
        return try await storeSession(from: request)
    }

    private func refresh(_ stored: StoredSession) async throws -> StoredSession {
        var components = URLComponents(url: url.appendingPathComponent("auth/v1/token"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "grant_type", value: "refresh_token")]
        var request = authRequest(path: "auth/v1/token")
        request.url = components.url
        request.httpBody = try JSONEncoder().encode(["refresh_token": stored.refreshToken])
        return try await storeSession(from: request)
    }

    private func authRequest(path: String) -> URLRequest {
        var request = URLRequest(url: url.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.timeoutInterval = 30
        return request
    }

    private struct AuthResponse: Decodable {
        let access_token: String
        let refresh_token: String
        let expires_in: TimeInterval?
        let expires_at: TimeInterval?
    }

    private func storeSession(from request: URLRequest) async throws -> StoredSession {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Failure.network
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw Failure.rateLimited }
        guard (200..<300).contains(status), let auth = try? JSONDecoder().decode(AuthResponse.self, from: data) else {
            throw Failure.refused(status)
        }
        let stored = StoredSession(accessToken: auth.access_token, refreshToken: auth.refresh_token,
                                   expiresAt: auth.expires_at ?? Date().timeIntervalSince1970 + (auth.expires_in ?? 3600))
        try? FileManager.default.createDirectory(at: authFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(stored) {
            // Written beside the file at 0600 from the start, then moved over it: never readable by others, even briefly.
            let temporary = authFile.deletingLastPathComponent().appendingPathComponent(".auth-\(UUID().uuidString).tmp")
            if FileManager.default.createFile(atPath: temporary.path, contents: encoded, attributes: [.posixPermissions: 0o600]) {
                if rename(temporary.path, authFile.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
            }
        }
        return stored
    }
}
#endif
