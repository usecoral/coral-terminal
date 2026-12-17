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

    // MARK: Ratings (the "Rate Coral Terminal" card)

    private var rating: Feedback {
        Feedback(id: note.id, app: .terminal, text: "", versions: note.versions, email: nil, rating: 5,
                 tags: ["fast", "saves_time"], xHandle: "@devsam", quote: .handle)
    }

    func testPlainNoteLeavesTheRatingKeysOut() throws {
        let body = try body(sender().feedbackRequest(note.checked(), token: "T"))
        XCTAssertNil(body["rating"], "a server from before ratings still takes a plain note")
        XCTAssertNil(body["tags"])
        XCTAssertNil(body["x_handle"])
        XCTAssertNil(body["quote"])
    }

    func testRatingShape() throws {
        let body = try body(sender().feedbackRequest(rating.checked(), token: "T"))
        XCTAssertEqual(Set(body.keys), ["id", "app", "text", "versions", "email", "rating", "tags", "x_handle", "quote"])
        XCTAssertEqual(body["rating"] as? Int, 5)
        XCTAssertEqual(body["tags"] as? [String], ["fast", "saves_time"])
        XCTAssertEqual(body["x_handle"] as? String, "devsam", "the @ is dropped")
        XCTAssertEqual(body["quote"] as? String, "handle")
        XCTAssertEqual(body["text"] as? String, "", "stars alone need no words")
    }

    func testRatingWithNothingElseSendsNullsAndNone() throws {
        let bare = Feedback(app: .terminal, text: "  ", versions: nil, email: nil, rating: 2)
        let body = try body(sender().feedbackRequest(bare.checked(), token: "T"))
        XCTAssertEqual(body["rating"] as? Int, 2)
        XCTAssertTrue(body["tags"] is NSNull, "no picks is null, not an empty list")
        XCTAssertTrue(body["x_handle"] is NSNull)
        XCTAssertEqual(body["quote"] as? String, "none")
    }

    func testRatingPicksAreKeptOnceInOrder() throws {
        var twice = rating
        twice.tags = ["slow", "buggy", "slow", "other"]
        XCTAssertEqual(try twice.checked().tags, ["slow", "buggy", "other"])
    }

    func testBadRatingsAreRefused() {
        let cases: [(String, Feedback.Problem, (inout Feedback) -> Void)] = [
            ("no stars", .invalidRating, { $0.rating = 0 }),
            ("six stars", .invalidRating, { $0.rating = 6 }),
            ("unknown pick", .invalidTags, { $0.tags = ["fast", "cheap"] }),
            ("seven picks", .invalidTags, { $0.tags = ["fast", "easy", "looks", "saves_time", "agents", "other", "slow"] }),
            ("handle too long", .invalidHandle, { $0.xHandle = "@abcdefghijklmnop" }),
            ("handle with a dot", .invalidHandle, { $0.xHandle = "dev.sam" }),
            ("two @", .invalidHandle, { $0.xHandle = "@@devsam" }),
            ("quoted by handle without one", .invalidQuote, { $0.xHandle = "  "; $0.quote = .handle }),
            ("picks on a plain note", .invalidQuote, { $0.rating = nil; $0.text = "Hi"; $0.quote = .none; $0.xHandle = nil }),
            ("a quote on a plain note", .invalidQuote, { $0.rating = nil; $0.text = "Hi"; $0.tags = []; $0.xHandle = nil; $0.quote = .anonymous }),
            ("words still needed without stars", .emptyText, { $0.rating = nil; $0.tags = []; $0.xHandle = nil; $0.quote = .none }),
        ]
        for (name, problem, change) in cases {
            var bad = rating
            change(&bad)
            XCTAssertThrowsError(try bad.checked(), name) { XCTAssertEqual($0 as? Feedback.Problem, problem, name) }
        }
    }

    func testHandlesAreASCIIOnly() {
        XCTAssertTrue(Feedback.isHandle("@dev_sam9"))
        XCTAssertTrue(Feedback.isHandle("devsam"))
        XCTAssertFalse(Feedback.isHandle("@"))
        XCTAssertFalse(Feedback.isHandle("de\u{301}vsam"), "a combining mark is not a letter of a handle")
        XCTAssertFalse(Feedback.isHandle("dévsam"))
        XCTAssertFalse(Feedback.isHandle("ｄｅｖ"), "full-width letters are not ASCII")
        XCTAssertFalse(Feedback.isHandle("dev٣"), "digits of other scripts are not ASCII")
        var marked = rating
        marked.xHandle = "@sa\u{301}m"
        XCTAssertThrowsError(try marked.checked()) { XCTAssertEqual($0 as? Feedback.Problem, .invalidHandle) }
    }

    func testAnonymousQuoteNeedsNoHandle() throws {
        var anonymous = rating
        anonymous.xHandle = nil
        anonymous.quote = .anonymous
        XCTAssertEqual(try anonymous.checked().quote, .anonymous)
    }

    private static func session(_ token: String) -> String {
        #"{"access_token":"\#(token)","refresh_token":"R","expires_in":3600}"#
    }
}
