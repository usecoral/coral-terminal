import CoralKit
import CoralParts
import Network
import XCTest
@testable import CoralTerminal

/// A plain HTTP/1.1 server on this Mac, on a port the system picks, for `NetClient`'s tests: it records each request
/// whole and answers with what `respond` returns for it (nil: it never answers). Never a real host.
final class TestHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test-http")
    private let lock = NSLock()
    private var seen: [String] = []
    private let respond: @Sendable (String) -> Data?
    /// Sends the answer and keeps the connection open (a server that stalls mid-reply).
    private let holdsOpen: Bool

    init(holdsOpen: Bool = false, respond: @escaping @Sendable (String) -> Data?) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.respond = respond
        self.holdsOpen = holdsOpen
    }

    var requests: [String] { lock.withLock { seen } }

    /// Starts listening; the port it got.
    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            let flag = Flag()
            listener.stateUpdateHandler = { [listener] state in
                flag.lock.withLock {
                    guard !flag.done else { return }
                    switch state {
                    case .ready:
                        flag.done = true
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    case .failed(let error):
                        flag.done = true
                        continuation.resume(throwing: error)
                    default: break
                    }
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private final class Flag: @unchecked Sendable {
        let lock = NSLock()
        var done = false
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                if buffer.count - end.upperBound >= length {
                    let whole = String(decoding: buffer, as: UTF8.self)
                    self.lock.withLock { self.seen.append(whole) }
                    if let reply = self.respond(whole) {
                        let holds = self.holdsOpen
                        connection.send(content: reply, completion: .contentProcessed { _ in if !holds { connection.cancel() } })
                    }
                    return
                }
            }
            if complete || error != nil { connection.cancel(); return }
            self.read(connection, buffer)
        }
    }

    static func http(_ status: Int, _ headers: [String: String] = [:], body: String = "") -> Data {
        var lines = ["HTTP/1.1 \(status) X"]
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) { lines.append("\(name): \(value)") }
        if headers.keys.allSatisfy({ $0.lowercased() != "transfer-encoding" && $0.lowercased() != "content-length" }) {
            lines.append("Content-Length: \(body.utf8.count)")
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    /// The path a recorded request asked for.
    static func path(_ request: String) -> String {
        String(request.split(separator: " ", maxSplits: 2).dropFirst().first ?? "")
    }
}

/// K11 · a mod's network by domain (docs/39 section 13): the client's rules against a server on this Mac (addresses
/// checked before any connection, redirects held to the domains, no cookie, caps, framing, a time limit), the
/// dispatcher's (`net.fetch`: the yes, the domains, Coral's headers, the limits, the pause, a log with no path), the
/// card's row and the answer's shape.
@MainActor
final class ModNetTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!
    private var projectFolder: String!
    private var server: TestHTTPServer?
    private var heard: [JSONValue] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModNet-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("code/core-api"), withIntermediateDirectories: true)
        try folder.prepare()
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        manager.broker = broker
        projectFolder = try XCTUnwrap(RealPath.of(root.appendingPathComponent("code/core-api").path))
        let folderPath = projectFolder!
        manager.projectFolder = { $0 == "p1" ? folderPath : nil }
        heard = []
    }

    override func tearDown() async throws {
        server?.stop()
        manager.stop()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    nonisolated private static let loopback: [NetClient.IP] = [.v4(IPv4Address("127.0.0.1")!)]

    /// A client that reaches the test server for every host, over plain HTTP on its port.
    private func serve(_ respond: @escaping @Sendable (String) -> Data?, domains: [String] = ["api.example.com"]) async throws -> NetClient {
        let server = try TestHTTPServer(respond: respond)
        self.server = server
        let port = try await server.start()
        var client = NetClient(domains: domains)
        client.resolve = { _ in Self.loopback }
        client.reachable = { _ in true }
        client.tls = false
        client.port = port
        return client
    }

    private func get(_ client: NetClient, _ url: String, method: NetRequest.Method = .get, headers: [(name: String, value: String)] = [],
                     body: String? = nil) async -> Result<NetReply, NetRefusal> {
        guard case .success(let address) = NetRules.address(url, domains: client.domains) else { return .failure(NetRefusal("not an address")) }
        return await client.send(NetRequest(method: method, address: address, headers: headers, body: body.map { Data($0.utf8) }))
    }

    private func manifest(_ powers: String = #"{ "net": ["api.example.com"] }"#) throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "status", "name": "Status", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#.utf8))
    }

    private func grant(_ manifest: PartManifest) {
        store.save(ModGrant(mod: manifest.id, project: projectFolder, version: manifest.version.description,
                            powersHash: ModGrant.hash(of: manifest, programs: [:]), programs: [:], grantedAt: Date()))
    }

    private func context(_ manifest: PartManifest, project: String? = "p1", event: String = "tick") -> ModEffectContext {
        ModEffectContext(mod: manifest.id, copy: manifest.id, event: event, activation: nil, project: project, window: AnyHashable("w1"),
                         manifest: manifest, stale: false,
                         answer: { [weak self] _, payload in
                             self?.heard.append(payload)
                             return true
                         })
    }

    private func fetch(_ args: [String: JSONValue]) -> ModEffect {
        var all: [String: JSONValue] = ["method": .string("GET"), "headers": .object([:]), "body": .null, "parse": .string("json"),
                                        "onResult": .string("got")]
        for (key, value) in args { all[key] = value }
        return ModEffect(kind: "net.fetch", args: all)
    }

    private func until(_ holds: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(10))  // lint: allow sleep-then-assert: polls until the answer came, 5 s at most
        }
        XCTFail("did not hold within 5 s", file: file, line: line)
        throw CancellationError()
    }

    private func net() throws -> ModNet { try XCTUnwrap(ModNet.of(manager)) }

    // MARK: The client

    func testAReplyComesBackByLengthByChunksAndToTheClose() async throws {
        let client = try await serve { request in
            switch TestHTTPServer.path(request) {
            case "/length": TestHTTPServer.http(200, ["Content-Type": "application/json"], body: #"{"a":1}"#)
            case "/chunks": Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n4;x=y\r\ndefg\r\n0\r\n\r\n".utf8)
            case "/close": Data("HTTP/1.1 200 OK\r\n\r\nto the end".utf8)
            case "/hint": Data("HTTP/1.1 103 Early Hints\r\nLink: </a>\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)
            default: TestHTTPServer.http(404)
            }
        }
        let length = try await get(client, "https://api.example.com/length").get()
        XCTAssertEqual(length.status, 200)
        XCTAssertEqual(String(decoding: length.body, as: UTF8.self), #"{"a":1}"#)
        XCTAssertEqual(length.headers["content-type"], "application/json")
        let chunks = try await get(client, "https://api.example.com/chunks").get()
        XCTAssertEqual(String(decoding: chunks.body, as: UTF8.self), "abcdefg")
        let close = try await get(client, "https://api.example.com/close").get()
        XCTAssertEqual(String(decoding: close.body, as: UTF8.self), "to the end")
        let hint = try await get(client, "https://api.example.com/hint").get()
        XCTAssertEqual(hint.status, 200)
        let nothing = try await get(client, "https://api.example.com/nothing").get()
        XCTAssertEqual(nothing.status, 404)
    }

    func testTheRequestCarriesNoCookieAndNoLoginOfThePerson() async throws {
        let client = try await serve { _ in TestHTTPServer.http(200, ["Set-Cookie": "id=1", "X-Secret": "s", "ETag": "\"e\""], body: "x") }
        let reply = try await get(client, "https://api.example.com/a?b=c", method: .post, headers: [("Authorization", "Bearer mod-token")],
                                  body: "hello").get()
        let request = try XCTUnwrap(server?.requests.first)
        XCTAssertTrue(request.hasPrefix("POST /a?b=c HTTP/1.1\r\nHost: api.example.com\r\n"))
        XCTAssertTrue(request.contains("Connection: close\r\n"))
        XCTAssertTrue(request.contains("Accept-Encoding: identity\r\n"))
        XCTAssertTrue(request.contains("Authorization: Bearer mod-token\r\n"), "the mod's own header goes")
        XCTAssertTrue(request.contains("Content-Length: 5\r\n\r\nhello"))
        XCTAssertFalse(request.lowercased().contains("cookie"))
        // What the mod is handed: never a cookie, nor a header it wasn't meant to read.
        XCTAssertNil(reply.headers["set-cookie"])
        XCTAssertNil(reply.headers["x-secret"])
        XCTAssertEqual(reply.headers["etag"], "\"e\"")
    }

    func testARedirectStaysOnTheDeclaredDomains() async throws {
        let client = try await serve({ request in
            switch TestHTTPServer.path(request).split(separator: "?").first.map(String.init) ?? "" {
            case "/out": TestHTTPServer.http(302, ["Location": "https://elsewhere.example.org/x"])
            case "/plain": TestHTTPServer.http(301, ["Location": "http://api.example.com/x"])
            case "/up": TestHTTPServer.http(301, ["Location": "/final"])
            case "/sub": TestHTTPServer.http(303, ["Location": "https://cdn.example.com/final"])
            case "/loop": TestHTTPServer.http(302, ["Location": "/loop"])
            case "/long": TestHTTPServer.http(302, ["Location": "/final?sig=" + String(repeating: "a", count: 900)])
            case "/final": TestHTTPServer.http(200, body: "done")
            default: TestHTTPServer.http(404)
            }
        }, domains: ["api.example.com", "*.example.com"])
        guard case .failure(let away) = await get(client, "https://api.example.com/out") else { return XCTFail("left the domains") }
        XCTAssertTrue(away.reason.hasPrefix("redirected away"), away.reason)
        guard case .failure(let plain) = await get(client, "https://api.example.com/plain") else { return XCTFail("went to http") }
        XCTAssertTrue(plain.reason.contains("only https"), plain.reason)
        let up = try await get(client, "https://api.example.com/up").get()
        XCTAssertEqual(String(decoding: up.body, as: UTF8.self), "done")
        let long = try await get(client, "https://api.example.com/long").get()
        XCTAssertEqual(String(decoding: long.body, as: UTF8.self), "done", "a long signed Location is followed whole")
        XCTAssertTrue(server?.requests.last?.contains(String(repeating: "a", count: 900)) == true)
        guard case .failure(let loop) = await get(client, "https://api.example.com/loop") else { return XCTFail("looped") }
        XCTAssertTrue(loop.reason.contains("redirects"), loop.reason)

        // A 303 after a POST asks for a GET, and the mod's Authorization never goes to another host.
        let before = server?.requests.count ?? 0
        let reply = try await get(client, "https://api.example.com/sub", method: .post,
                                  headers: [("Authorization", "Bearer t"), ("X-Api-Key", "k"), ("Accept", "text/plain")], body: "b").get()
        XCTAssertEqual(reply.host, "cdn.example.com")
        let hops = Array(server?.requests.dropFirst(before) ?? [])
        XCTAssertEqual(hops.count, 2)
        XCTAssertTrue(hops[0].hasPrefix("POST /sub") && hops[0].contains("Authorization: Bearer t"))
        XCTAssertTrue(hops[1].hasPrefix("GET /final HTTP/1.1\r\nHost: cdn.example.com"))
        XCTAssertFalse(hops[1].contains("Authorization"))
        XCTAssertFalse(hops[1].contains("X-Api-Key"), "none of the mod's headers but the plain ones go to another host")
        XCTAssertTrue(hops[1].contains("Accept: text/plain"))
        XCTAssertFalse(hops[1].contains("Content-Length: 1"))
    }

    func testWhatCoralDoesntReadIsRefusedAndTheCapsHold() async throws {
        let big = String(repeating: "a", count: 3000)
        var client = try await serve { request in
            switch TestHTTPServer.path(request) {
            case "/gzip": TestHTTPServer.http(200, ["Content-Encoding": "gzip"], body: "zz")
            case "/coding": Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\n\r\n".utf8)
            case "/badchunk": Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nabc\r\n0\r\n\r\n".utf8)
            case "/twolengths": Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\nabc".utf8)
            case "/folded": Data("HTTP/1.1 200 OK\r\nX-A: 1\r\n folded\r\nContent-Length: 0\r\n\r\n".utf8)
            case "/short": Data("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc".utf8)
            case "/switch": Data("HTTP/1.1 101 Switching\r\nUpgrade: x\r\n\r\n".utf8)
            case "/big": TestHTTPServer.http(200, body: big)
            case "/bigclose": Data(("HTTP/1.1 200 OK\r\n\r\n" + big).utf8)
            case "/negchunk": Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-2\r\nabcdef\r\n0\r\n\r\n".utf8)
            case "/pluschunk": Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n+3\r\nabc\r\n0\r\n\r\n".utf8)
            default: Data("NOT HTTP\r\n\r\n".utf8)
            }
        }
        client.limits.bodyBytes = 1000
        for (path, words) in [("/gzip", "compressed"), ("/coding", "transfer coding"), ("/badchunk", "chunks"), ("/twolengths", "length"),
                              ("/folded", "headers"), ("/short", "ended early"),
                              ("/negchunk", "chunks"), ("/pluschunk", "chunks"), ("/switch", "switch protocols"), ("/junk", "not HTTP/1.1")] {
            guard case .failure(let refusal) = await get(client, "https://api.example.com" + path) else { XCTFail(path); continue }
            XCTAssertTrue(refusal.reason.contains(words), "\(path): \(refusal.reason)")
        }
        for path in ["/big", "/bigclose"] {
            let reply = try await get(client, "https://api.example.com" + path).get()
            XCTAssertTrue(reply.truncated, path)
            XCTAssertEqual(reply.body.count, 1000, path)
        }
    }

    func testAServerThatNeverAnswersTimesOut() async throws {
        var client = try await serve { _ in nil }
        client.limits.seconds = 0.5
        guard case .failure(let refusal) = await get(client, "https://api.example.com/slow") else { return XCTFail("answered") }
        XCTAssertTrue(refusal.reason.hasPrefix("no answer within"), refusal.reason)
    }

    func testAReplyThatStallsMidBodyIsATimeOutNeverAWholeReply() async throws {
        let server = try TestHTTPServer(holdsOpen: true) { _ in Data("HTTP/1.1 200 OK\r\n\r\npart of it".utf8) }
        self.server = server
        let port = try await server.start()
        var client = NetClient(domains: ["api.example.com"])
        client.resolve = { _ in Self.loopback }
        client.reachable = { _ in true }
        client.tls = false
        client.port = port
        client.limits.seconds = 0.5
        guard case .failure(let refusal) = await get(client, "https://api.example.com/") else { return XCTFail("a cut reply passed as whole") }
        XCTAssertTrue(refusal.reason.hasPrefix("no answer within"), refusal.reason)
    }

    /// DNS rebinding: a declared name that points at this Mac, its network or anything private reaches nothing, and no
    /// connection is made at all.
    func testANameThatPointsHomeIsNeverReached() async throws {
        var client = try await serve { _ in TestHTTPServer.http(200, body: "home") }
        client.reachable = NetClient.isPublic
        for answer: [NetClient.IP] in [Self.loopback, [.v4(IPv4Address("8.8.8.8")!), .v4(IPv4Address("10.0.0.5")!)],
                                       [.v6(IPv6Address("::ffff:192.168.1.1")!)], [.v6(IPv6Address("fe80::1")!)], []] {
            client.resolve = { _ in answer }
            guard case .failure(let refusal) = await get(client, "https://api.example.com/") else { return XCTFail("\(answer)") }
            // The same words whatever the address: a mod can't map a network's names.
            XCTAssertEqual(refusal.reason, "api.example.com can't be reached from a mod")
        }
        XCTAssertEqual(server?.requests.count, 0, "no connection to an address at home")
    }

    func testOnlyPublicAddressesCount() {
        for open in ["8.8.8.8", "1.1.1.1", "140.82.112.3", "100.63.255.255", "100.128.0.1", "172.32.0.1", "192.169.0.1", "223.255.255.255"] {
            XCTAssertTrue(NetClient.isPublic(.v4(IPv4Address(open)!)), open)
        }
        for home in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.10", "169.254.169.254", "100.64.0.1", "0.0.0.0",
                     "192.0.0.8", "192.0.2.1", "198.18.0.1", "198.51.100.1", "203.0.113.9", "224.0.0.1", "240.0.0.1", "255.255.255.255"] {
            XCTAssertFalse(NetClient.isPublic(.v4(IPv4Address(home)!)), home)
        }
        for open in ["2606:4700::1111", "2a00:1450:4001::1", "64:ff9b::808:808", "2002:808:808::1"] {
            XCTAssertTrue(NetClient.isPublic(.v6(IPv6Address(open)!)), open)
        }
        for home in ["::1", "::", "fe80::1", "fc00::1", "fd12::1", "ff02::1", "2001:db8::1", "2001::1", "::ffff:127.0.0.1", "::ffff:10.0.0.1",
                     "64:ff9b::a00:1", "2002:a00:1::1", "100::1", "fec0::1", "64:ff9b:1::1", "::7f00:1"] {
            XCTAssertFalse(NetClient.isPublic(.v6(IPv6Address(home)!)), home)
        }
    }

    func testCoralsHeadersAreNotAMods() {
        for name in ["Host", "cookie", "Connection", "Content-Length", "Transfer-Encoding", "Proxy-Authorization", "Sec-Fetch-Site", "Accept-Encoding"] {
            XCTAssertNotNil(NetClient.headerProblem(name, "x"), name)
        }
        XCTAssertNotNil(NetClient.headerProblem("X-A", "a\r\nHost: evil"))
        XCTAssertNotNil(NetClient.headerProblem("X A", "a"))
        XCTAssertNotNil(NetClient.headerProblem("X-A", "é"))
        XCTAssertNil(NetClient.headerProblem("Authorization", "Bearer t"))
        XCTAssertNil(NetClient.headerProblem("Accept", "application/vnd.github+json"))
    }

    // MARK: fetch through the dispatcher

    func testAFetchAnswersWithTheStatusAndTheValueAndLogsNoPath() async throws {
        let manifest = try manifest()
        grant(manifest)
        let client = try await serve { _ in TestHTTPServer.http(200, ["Content-Type": "application/json"], body: #"{"open":3}"#) }
        try net().client = { _ in client }
        XCTAssertEqual(manager.dispatch([fetch(["url": .string("https://api.example.com/repos/secret-name/pulls?token=abc")])], context(manifest)), [.done])
        try await until { !self.heard.isEmpty }
        XCTAssertEqual(heard.first?["ok"], .bool(true))
        XCTAssertEqual(heard.first?["status"], .number(200))
        XCTAssertEqual(heard.first?["value"], .object(["open": .number(3)]))
        XCTAssertEqual(heard.first?["truncated"], .bool(false))
        let use = try XCTUnwrap(store.uses(mod: "status", limit: 10).first)
        XCTAssertEqual(use.power, "net")
        XCTAssertEqual(use.summary, "GET api.example.com")
        XCTAssertEqual(use.outcome, .ran)
        XCTAssertFalse(store.uses(mod: "status", limit: 10).contains { ($0.summary + ($0.reason ?? "")).contains("secret") || ($0.reason ?? "").contains("token") })
    }

    func testNoFetchWithoutTheYesTheDomainOrAProject() async throws {
        let manifest = try manifest()
        var sent = 0
        let client = try await serve { _ in TestHTTPServer.http(200, body: "x") }
        try net().client = { _ in sent += 1; return client }
        // No yes yet.
        XCTAssertEqual(manager.dispatch([fetch(["url": .string("https://api.example.com/")])], context(manifest)),
                       [.refused("the mod has no yes for these powers in this project")])
        grant(manifest)
        // No project: a floating copy reaches nothing.
        XCTAssertNotEqual(manager.dispatch([fetch(["url": .string("https://api.example.com/")])], context(manifest, project: nil)), [.done])
        // Another host, http, a local name, an address: refused, and each counts toward the pause.
        for url in ["https://api.example.org/", "http://api.example.com/", "https://127.0.0.1/"] {
            XCTAssertNotEqual(manager.dispatch([fetch(["url": .string(url)])], context(manifest)), [.done], url)
        }
        XCTAssertTrue(broker.paused.contains("status"), "three refusals the powers don't allow pause it")
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(heard.compactMap { $0["ok"] }, Array(repeating: .bool(false), count: heard.count))
        XCTAssertEqual(server?.requests.count, 0)
    }

    func testAModsHeadersAndBodyAreHeldToTheRules() throws {
        let domains = ["api.example.com"]
        func refusal(_ args: [String: JSONValue]) -> String? {
            var all: [String: JSONValue] = ["url": .string("https://api.example.com/"), "method": .string("GET"), "headers": .object([:])]
            for (k, v) in args { all[k] = v }
            if case .failure(let r) = ModNet.request(all, domains: domains) { return r.reason }
            return nil
        }
        XCTAssertNil(refusal(["method": .string("post"), "body": .string("x")]))
        XCTAssertNotNil(refusal(["method": .string("PUT")]))
        XCTAssertNotNil(refusal(["body": .string("x")]), "a body goes with POST only")
        XCTAssertNotNil(refusal(["method": .string("POST"), "body": .string(String(repeating: "a", count: NetClient.bodyMax + 1))]))
        XCTAssertNotNil(refusal(["headers": .object(["Cookie": .string("a=1")])]))
        XCTAssertNotNil(refusal(["headers": .object(["X-A": .string("1\r\nHost: evil.example.com")])]))
        XCTAssertNotNil(refusal(["headers": .object(Dictionary(uniqueKeysWithValues: (0...16).map { ("X-\($0)", JSONValue.string("v")) }))]))
        XCTAssertNotNil(refusal(["headers": .object(["X-A": .number(1)])]))
    }

    func testTheLimitsHoldBackWithoutAPause() async throws {
        let manifest = try manifest()
        grant(manifest)
        let client = try await serve { _ in TestHTTPServer.http(200, body: "1") }
        let net = try net()
        net.client = { _ in client }
        net.limits.perMinute = 2
        let one = fetch(["url": .string("https://api.example.com/"), "parse": .string("text")])
        XCTAssertEqual(manager.dispatch([one], context(manifest)), [.done])
        XCTAssertEqual(manager.dispatch([one], context(manifest)), [.done])
        XCTAssertEqual(manager.dispatch([one], context(manifest)), [.refused("2 requests a minute at most")])
        XCTAssertEqual(manager.dispatch([one], context(manifest)), [.refused("2 requests a minute at most")])
        XCTAssertEqual(manager.dispatch([one], context(manifest)), [.refused("2 requests a minute at most")])
        XCTAssertFalse(broker.paused.contains("status"), "a limit is not a pause")
        try await until { self.heard.count == 5 }
    }

    func testTheAnswersShape() {
        let reply = NetReply(status: 200, headers: ["etag": "e"], body: Data("a\nb\n".utf8), truncated: false, host: "h", sent: 1, received: 1)
        XCTAssertEqual(ModNet.payload(reply, .lines, cap: 1024)["value"], .array([.string("a"), .string("b")]))
        XCTAssertEqual(ModNet.payload(reply, .text, cap: 1024)["value"], .string("a\nb\n"))
        XCTAssertEqual(ModNet.payload(reply, .json, cap: 1024)["ok"], .bool(false), "not JSON")
        var notFound = reply
        notFound.status = 404
        XCTAssertEqual(ModNet.payload(notFound, .text, cap: 1024)["ok"], .bool(false))
        XCTAssertEqual(ModNet.payload(notFound, .text, cap: 1024)["status"], .number(404))
        var cut = reply
        cut.truncated = true
        XCTAssertEqual(ModNet.payload(cut, .json, cap: 1024)["ok"], .bool(false), "cut JSON is never handed over")
        XCTAssertEqual(ModNet.payload(cut, .text, cap: 1024)["truncated"], .bool(true))
        let empty = NetReply(status: 204, headers: [:], body: Data(), truncated: false, host: "h", sent: 1, received: 1)
        XCTAssertEqual(ModNet.payload(empty, .json, cap: 1024)["value"], .null)
        XCTAssertEqual(ModNet.payload(empty, .json, cap: 1024)["ok"], .bool(true))
    }

    func testAFetchEntrysFields() {
        let read = ModData.read("""
        { "a": { "fetch": "https://api.example.com/a", "every": "1s" }, "b": { "fetch": "https://api.example.com/b", "parse": "text", "x": 1 },
          "c": { "fetch": 3 }, "d": { "fetch": "https://api.example.com/d", "parse": "xml" } }
        """)
        let (entries, problems) = ModNet.entries(read, max: 4)
        XCTAssertEqual(entries.map(\.key), ["a", "b"])
        XCTAssertEqual(entries.first?.every, PartManifest.everyFloor)
        XCTAssertEqual(entries.first?.parse, .json)
        XCTAssertEqual(entries.last?.parse, .text)
        XCTAssertEqual(problems.count, 4)
    }

    // MARK: The card

    func testTheCardSaysWhichDomainsAndAmberWithWhatItReads() throws {
        let plain = try manifest(#"{ "net": ["api.example.com", "*.example.org"] }"#)
        let rows = ModConsentText.rows(plain, programs: [:])
        XCTAssertEqual(rows.map(\.text), ["Reach api.example.com", "Reach any address under example.org"])
        XCTAssertEqual(rows.compactMap(\.warning), [])
        XCTAssertEqual(Set(rows.map(\.id)), ModGrant.powerKeys(of: plain.powers, programs: [:]))
        XCTAssertFalse(ModConsentText.cannot(plain.powers).contains("Use the internet"))
        let running = try manifest(#"{ "net": ["api.example.com"], "runs": [{ "argv": ["gh", "pr", "list"] }] }"#)
        XCTAssertEqual(ModConsentText.rows(running, programs: [:]).first { $0.id.hasPrefix("net") }?.warning, ModConsentText.sendsOut,
                       "a command's output can go out too")
        for reads in ["git", "files", "screens", "transcripts", "servers"] {
            let reading = try manifest(#"{ "net": ["api.example.com"], "reads": ["\#(reads)"] }"#)
            let row = try XCTUnwrap(ModConsentText.rows(reading, programs: [:]).first { $0.id.hasPrefix("net") })
            XCTAssertEqual(row.warning, ModConsentText.sendsOut, reads)
        }
    }
}

/// K11 through the real runner (Debug builds): a `fetch` data entry and a picture from a declared domain, both from a
/// server on this Mac, nothing before the person's yes, and what it fetched dropped once the copy is hidden.
@MainActor
final class ModNetFeedTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager?
    private var server: TestHTTPServer?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModNetFeed-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("p1"), withIntermediateDirectories: true)
        try folder.prepare()
    }

    override func tearDown() async throws {
        server?.stop()
        if let manager {
            manager.stop()
            for id in manager.parts.keys { await manager.client.unload(part: id) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    private static let view = """
    import { stack, text, image } from "coral/primitives";
    export const data = { s: { fetch: "https://api.example.com/status.json", every: "60s" } };
    export function view({ s }) {
      return stack({}, text(JSON.stringify(s?.value ?? null)), image("https://cdn.example.com/dot.png", { alt: "dot" }));
    }
    """

    /// A 2 × 2 PNG.
    nonisolated static func png(width: Int = 2, height: Int = 2) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func setUp(_ store: MemoryPowerStore) async throws -> (PartsManager, ModNet) {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let png = Self.png()
        let server = try TestHTTPServer { request in
            switch TestHTTPServer.path(request) {
            case "/status.json": return TestHTTPServer.http(200, ["Content-Type": "application/json"], body: #"{"indicator":"none"}"#)
            case "/dot.png":
                var reply = Data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(png.count)\r\n\r\n".utf8)
                reply.append(png)
                return reply
            default: return TestHTTPServer.http(404)
            }
        }
        self.server = server
        let port = try await server.start()
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        self.manager = manager
        manager.broker = PartBroker(store: store)
        let root = root!
        manager.projectFolder = { root.appendingPathComponent($0).path }
        await manager.client.setPacing(.zero)
        let part = folder.url.appendingPathComponent("mods/status")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "status", "name": "Status", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "net": ["api.example.com", "cdn.example.com"] } }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try Self.view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        let net = try XCTUnwrap(ModNet.of(manager))
        net.client = { domains in
            var client = NetClient(domains: domains)
            client.resolve = { _ in [.v4(IPv4Address("127.0.0.1")!)] }
            client.reachable = { _ in true }
            client.tls = false
            client.port = port
            return client
        }
        manager.scan()
        await manager.settle()
        await manager.idle()
        return (manager, net)
    }

    private func until(_ manager: PartsManager, _ holds: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(10))  // lint: allow sleep-then-assert: polls until the feed came, 5 s at most
            await manager.idle()
        }
        XCTFail("did not hold within 5 s", file: file, line: line)
        throw CancellationError()
    }

    private func shown(_ manager: PartsManager) -> String? {
        manager.tree(at: PartPlace(id: "status"))?.children.first?["text"]?.string
    }

    func testAFetchEntryAndAPictureComeOnlyAfterTheYes() async throws {
        let store = MemoryPowerStore()
        let (manager, net) = try await setUp(store)
        manager.setData(.object(["project": .object(["name": .string("p1")])]), at: PartPlace(id: "status"), project: "p1")
        manager.appeared(PartPlace(id: "status"))
        try await until(manager) { self.shown(manager) == "null" }
        XCTAssertNil(net.specs["status"], "no yes: no clock")
        XCTAssertNil(net.picture("https://cdn.example.com/dot.png", mod: "status", project: "p1"))
        await manager.idle()
        XCTAssertEqual(server?.requests.count, 0, "nothing goes out before the yes")

        let manifest = try XCTUnwrap(manager.manifest(of: "status"))
        guard case .success = manager.broker?.grant(manifest, project: root.appendingPathComponent("p1").path, programs: [:]) else {
            return XCTFail("no grant")
        }
        try await until(manager) { self.shown(manager) == #"{"indicator":"none"}"# }
        XCTAssertTrue(net.ticking("status"))
        // The picture: nil while it comes, then the picture, from the declared domain only.
        _ = net.picture("https://cdn.example.com/dot.png", mod: "status", project: "p1")
        try await until(manager) { net.picture("https://cdn.example.com/dot.png", mod: "status", project: "p1") != nil }
        XCTAssertNil(net.picture("https://other.example.org/dot.png", mod: "status", project: "p1"))
        await manager.idle()
        XCTAssertFalse(server?.requests.contains { $0.contains("other.example.org") } ?? true)
        let uses = store.uses(mod: "status", limit: 20)
        XCTAssertTrue(uses.contains { $0.power == "net" && $0.summary == "GET api.example.com" })
        XCTAssertTrue(uses.contains { $0.power == "net" && $0.summary == "GET cdn.example.com (picture)" })

        // The yes taken back: its pictures go at the next sync.
        manager.broker?.revoke("status")
        net.synced()
        XCTAssertTrue(net.pictures.isEmpty)
        // Hidden: the clock stops and what it fetched is no one's.
        manager.disappeared(PartPlace(id: "status"))
        XCTAssertNil(net.specs["status"])
        XCTAssertEqual(net.values(for: try XCTUnwrap(manager.modCopy("status"))), ["s": .null])
    }

    func testAPictureLargerThanTheCapOrNotAPictureIsNeverDecoded() {
        XCTAssertNotNil(ModNet.decode(Self.png(), side: 4096))
        XCTAssertNil(ModNet.decode(Self.png(width: 4097, height: 1), side: 4096))
        // V1.4: an SVG is read by Coral's own reader, and one it refuses is no picture.
        XCTAssertNotNil(ModNet.decode(Data("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 4 4'><rect width='4' height='4'/></svg>".utf8), side: 4096)?.svg)
        XCTAssertNil(ModNet.decode(Data("<svg xmlns='http://www.w3.org/2000/svg' onload='x()'/>".utf8), side: 4096))
        XCTAssertNil(ModNet.decode(Data(), side: 4096))
    }
}

/// TLS is on unless a test turns it off, and the certificate is checked against the declared name. The live half
/// reaches real hosts, so it runs only when asked: `TEST_RUNNER_CORAL_LIVE_NET=1` before `scripts/dev-build.sh … test`.
@MainActor
final class NetClientTLSTests: XCTestCase {
    func testTLSIsOnByDefaultSoAPlainServerIsNotSpokenTo() async throws {
        let server = try TestHTTPServer { _ in TestHTTPServer.http(200, body: "plain") }
        defer { server.stop() }
        let port = try await server.start()
        var client = NetClient(domains: ["api.example.com"])
        client.resolve = { _ in [.v4(IPv4Address("127.0.0.1")!)] }
        client.reachable = { _ in true }
        client.port = port
        client.limits.seconds = 3
        XCTAssertTrue(client.tls)
        let address = try NetRules.address("https://api.example.com/", domains: client.domains).get()
        guard case .failure = await client.send(NetRequest(method: .get, address: address)) else { return XCTFail("spoke plain HTTP") }
    }

    func testLiveACertificateForAnotherNameIsRefused() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CORAL_LIVE_NET"] == "1", "reaches real hosts: run with CORAL_LIVE_NET=1")
        let good = NetClient(domains: ["example.com"])
        let address = try NetRules.address("https://example.com/", domains: good.domains).get()  // lint: allow live-host: opt-in live TLS check
        let result = await good.send(NetRequest(method: .get, address: address))
        if case .failure(let refusal) = result { return XCTFail("example.com: \(refusal.reason)") }
        XCTAssertEqual(try result.get().status, 200)
        // The same server's address, asked for under another name: its certificate doesn't name it.
        var wrong = NetClient(domains: ["api.github.com"])
        let ips = await NetClient.systemResolve("example.com")
        wrong.resolve = { _ in ips }
        let other = try NetRules.address("https://api.github.com/", domains: wrong.domains).get()  // lint: allow live-host: opt-in live TLS check
        guard case .failure(let refusal) = await wrong.send(NetRequest(method: .get, address: other)) else {
            return XCTFail("a certificate for another name was taken")
        }
        XCTAssertEqual(refusal.reason, "the connection failed")
    }
}
