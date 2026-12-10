import XCTest
@testable import CoralCrash

final class FeedbackSenderTests: XCTestCase {
    private var authFile: URL!

    private let note = Feedback(id: UUID(uuidString: "6F1C2A3E-8A4B-4C1D-9E2F-0A1B2C3D4E5F")!, app: .terminal,
                                text: "  The tab froze after a split.\n", versions: "Coral Terminal 0.1.7 (11) · macOS 26.1 · Mac15,6",
                                email: nil)

    override func setUp() {
        authFile = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-auth-\(UUID().uuidString).json")
        StubProtocol.reset()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: authFile)
    }

    private func sender() -> FeedbackSender {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return FeedbackSender(url: URL(string: "https://relay.example.co")!, key: "sb_publishable_test",
                              authFile: authFile, session: URLSession(configuration: config))
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testRequestShape() throws {
        let request = try sender().feedbackRequest(note.checked(), token: "TOKEN")
        XCTAssertEqual(request.url?.absoluteString, "https://relay.example.co/functions/v1/feedback")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer TOKEN")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try body(request)
        XCTAssertEqual(Set(body.keys), ["id", "app", "text", "versions", "email"], "exactly these keys; nothing else")
        XCTAssertEqual(body["id"] as? String, "6f1c2a3e-8a4b-4c1d-9e2f-0a1b2c3d4e5f")
        XCTAssertEqual(body["app"] as? String, "terminal")
        XCTAssertEqual(body["text"] as? String, "The tab froze after a split.")
        XCTAssertEqual(body["versions"] as? String, "Coral Terminal 0.1.7 (11) · macOS 26.1 · Mac15,6")
        XCTAssertTrue(body["email"] is NSNull, "no email is sent as null, not left out")
    }

    func testUntickedLineAndBlankEmailAreNull() throws {
        var unticked = note
        unticked.versions = nil
        unticked.email = "   "
        let body = try body(sender().feedbackRequest(unticked.checked(), token: "T"))
        XCTAssertTrue(body["versions"] is NSNull)
        XCTAssertTrue(body["email"] is NSNull)
    }

    func testEmailIsTrimmedAndSent() throws {
        var withEmail = note
        withEmail.email = " jane@example.com \n"
        XCTAssertEqual(try body(sender().feedbackRequest(withEmail.checked(), token: "T"))["email"] as? String,
                       "jane@example.com")
    }

    func testSignsUpThenSends() async throws {
        StubProtocol.responses = [(200, Self.session("A1")), (204, "")]
        try await sender().send(note)
        XCTAssertEqual(StubProtocol.paths, ["/auth/v1/signup", "/functions/v1/feedback"])
        XCTAssertEqual(StubProtocol.authorizations.last, "Bearer A1")
    }

    func testStaleIdentityIsReplacedOnce() async throws {
        StubProtocol.responses = [(200, Self.session("OLD")), (401, "{}"), (200, Self.session("NEW")), (204, "")]
        try await sender().send(note)
        XCTAssertEqual(StubProtocol.paths,
                       ["/auth/v1/signup", "/functions/v1/feedback", "/auth/v1/signup", "/functions/v1/feedback"])
        XCTAssertEqual(StubProtocol.authorizations.last, "Bearer NEW")
    }

    func testSharesTheCrashSendersIdentity() async throws {
        StubProtocol.responses = [(200, Self.session("A1")), (204, ""), (204, "")]
        let crash = CrashReportSender(url: sender().url, key: sender().key, authFile: authFile, session: sender().session)
        try await crash.send(CrashReport(id: UUID(), appVersion: "0.1.7 (11)", osVersion: "macOS 26.1", model: "Mac15,6",
                                         summary: "", text: "Coral Terminal crash report\n"))
        try await sender().send(note)
        XCTAssertEqual(StubProtocol.paths, ["/auth/v1/signup", "/functions/v1/crash", "/functions/v1/feedback"])
    }

    func testRateLimitAndRefusal() async throws {
        StubProtocol.responses = [(200, Self.session("A1")), (429, "{}")]
        do {
            try await sender().send(note)
            XCTFail("expected a rate limit")
        } catch {
            XCTAssertEqual(error as? FeedbackSender.Failure, .rateLimited)
        }
        StubProtocol.responses = [(400, "{}")]
        do {
            try await sender().send(note)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? FeedbackSender.Failure, .refused(400))
        }
    }

    func testBadNotesAreRefusedBeforeAnyRequest() async throws {
        let cases: [(String, Feedback.Problem, (inout Feedback) -> Void)] = [
            ("blank text", .emptyText, { $0.text = " \n\t " }),
            ("text too long", .textTooLong, { $0.text = String(repeating: "a", count: Feedback.maxText + 1) }),
            ("line too long", .versionsTooLong, { $0.versions = String(repeating: "v", count: Feedback.maxVersions + 1) }),
            ("email without @", .invalidEmail, { $0.email = "jane.example.com" }),
            ("email with a space", .invalidEmail, { $0.email = "jane doe@example.com" }),
            ("email too long", .invalidEmail, { $0.email = String(repeating: "j", count: 250) + "@x.co" }),
        ]
        for (name, problem, change) in cases {
            var bad = note
            change(&bad)
            do {
                try await sender().send(bad)
                XCTFail("expected \(name) to be refused")
            } catch {
                XCTAssertEqual(error as? FeedbackSender.Failure, .invalid(problem), name)
            }
        }
        XCTAssertEqual(StubProtocol.paths, [], "nothing was sent")
    }

    func testTextCapCountsScalarsAndTrimsFirst() throws {
        var atCap = note
        atCap.text = "  " + String(repeating: "é", count: Feedback.maxText) + "\n"
        XCTAssertEqual(try atCap.checked().text.unicodeScalars.count, Feedback.maxText)
    }

    func testInvisibleControlCharactersAreDropped() throws {
        var pasted = note
        pasted.text = "one\r\ntwo\u{1B}[31m\tthree\u{0}"
        XCTAssertEqual(try pasted.checked().text, "one\ntwo[31m\tthree")
    }

    private static func session(_ token: String) -> String {
        #"{"access_token":"\#(token)","refresh_token":"R","expires_in":3600}"#
    }
}
