import XCTest
@testable import CoralCrash

final class CrashReportSenderTests: XCTestCase {
    private var authFile: URL!

    private let report = CrashReport(id: UUID(uuidString: "6F1C2A3E-8A4B-4C1D-9E2F-0A1B2C3D4E5F")!,
                                     appVersion: "0.1.0 (7)", osVersion: "macOS 26.5.2 (25F84)", model: "Mac16,10",
                                     summary: "A memory error.", text: "Coral crash report\nReport ID: x\n")

    override func setUp() {
        authFile = FileManager.default.temporaryDirectory.appendingPathComponent("crash-auth-\(UUID().uuidString).json")
        StubProtocol.reset()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: authFile)
    }

    private func sender() -> CrashReportSender {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return CrashReportSender(url: URL(string: "https://relay.example.co")!, key: "sb_publishable_test",
                                 authFile: authFile, session: URLSession(configuration: config))
    }

    func testCrashRequestShape() throws {
        let request = try sender().crashRequest(report, token: "TOKEN")
        XCTAssertEqual(request.url?.absoluteString, "https://relay.example.co/functions/v1/crash")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer TOKEN")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(body, [
            "id": "6f1c2a3e-8a4b-4c1d-9e2f-0a1b2c3d4e5f",
            "appVersion": "0.1.0 (7)",
            "osVersion": "macOS 26.5.2 (25F84)",
            "model": "Mac16,10",
            "report": "Coral crash report\nReport ID: x\n",
        ], "exactly the shown text and the fields it already holds; nothing else")
    }

    func testSignsUpThenSendsAndKeepsTheIdentity() async throws {
        StubProtocol.responses = [(200, Self.session("A1")), (204, ""), (204, "")]
        try await sender().send(report)
        XCTAssertEqual(StubProtocol.paths, ["/auth/v1/signup", "/functions/v1/crash"])
        XCTAssertEqual(StubProtocol.authorizations.last, "Bearer A1")
        let mode = try FileManager.default.attributesOfItem(atPath: authFile.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        // The next report reuses the stored identity.
        try await sender().send(report)
        XCTAssertEqual(StubProtocol.paths, ["/auth/v1/signup", "/functions/v1/crash", "/functions/v1/crash"])
    }

    func testStaleIdentityIsReplacedOnce() async throws {
        StubProtocol.responses = [(200, Self.session("OLD")), (401, "{}"), (200, Self.session("NEW")), (204, "")]
        try await sender().send(report)
        XCTAssertEqual(StubProtocol.paths, ["/auth/v1/signup", "/functions/v1/crash", "/auth/v1/signup", "/functions/v1/crash"])
        XCTAssertEqual(StubProtocol.authorizations.last, "Bearer NEW")
    }

    func testRateLimitAndRefusal() async throws {
        StubProtocol.responses = [(200, Self.session("A1")), (429, "{}")]
        do {
            try await sender().send(report)
            XCTFail("expected a rate limit")
        } catch {
            XCTAssertEqual(error as? CrashReportSender.Failure, .rateLimited)
        }
        StubProtocol.responses = [(400, "{}")]
        do {
            try await sender().send(report)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? CrashReportSender.Failure, .refused(400))
        }
    }

    private static func session(_ token: String) -> String {
        #"{"access_token":"\#(token)","refresh_token":"R","expires_in":3600}"#
    }
}

/// Answers requests in order from `responses` and records what was asked.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [(Int, String)] = []
    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var authorizations: [String?] = []
    private static let lock = NSLock()

    static func reset() {
        lock.withLock {
            responses = []
            paths = []
            authorizations = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.lock.withLock { () -> (Int, String) in
            Self.paths.append(request.url?.path ?? "")
            Self.authorizations.append(request.value(forHTTPHeaderField: "Authorization"))
            return Self.responses.isEmpty ? (500, "") : Self.responses.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
