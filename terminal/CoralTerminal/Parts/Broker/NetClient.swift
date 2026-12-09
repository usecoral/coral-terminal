import CoralParts
import Darwin
import Foundation
import Network
import Security

/// One request of a mod's `fetch` or picture (K11, docs/39 section 13), already held to its domains.
struct NetRequest: Sendable {
    enum Method: String, Sendable { case get = "GET", post = "POST" }

    var method: Method
    var address: NetRules.Address
    /// The mod's own headers, checked (`NetClient.headerProblem`). Coral adds none of the person's: no cookie, no login.
    var headers: [(name: String, value: String)] = []
    var body: Data?
}

/// What came back: the status, the few headers a mod is handed, and the body as the server framed it.
struct NetReply: Sendable, Equatable {
    var status: Int
    /// Lowercase names, only `NetClient.keptHeaders`.
    var headers: [String: String]
    var body: Data
    /// The body was longer than the limit: what came is its start.
    var truncated: Bool
    /// The host the last hop reached (after redirects).
    var host: String
    /// A redirect's `Location` as the server wrote it, uncut (never handed to the mod).
    var location: String? = nil
    /// Bytes sent in all, and received in all, for the power log.
    var sent: Int
    var received: Int
}

/// The network a mod reaches (K11), and only it: Coral's own HTTP/1.1 client on `Network`'s connections, never
/// `URLSession`, so nothing the person's other apps keep comes along (no cookie jar, no cache, no saved login, no
/// proxy, no keychain) and every connection goes to an address Coral looked at first:
/// 1. the host is resolved once, and every address it gave must be public (`isPublic`): never this Mac, its local
///    network, a carrier's shared space or a range kept for documents and tests, so a name that points home (DNS
///    rebinding) gets nothing;
/// 2. the connection goes to that address itself, never to the name again, with TLS 1.2 or later checked against the
///    declared host name;
/// 3. a redirect is a new request, held to the same domains and the same rules, at most `Limits.redirects`;
/// 4. the reply is read with a time limit, a header and a body cap, and no compression.
struct NetClient: Sendable {
    struct Limits: Sendable {
        /// The longest a whole request may take, redirects included.
        var seconds: Double = 15
        var bodyBytes = 2 * 1024 * 1024
        var headerBytes = 64 * 1024
        var redirects = 5
    }

    /// An address the host resolved to.
    enum IP: Sendable, Equatable, CustomStringConvertible {
        case v4(IPv4Address)
        case v6(IPv6Address)

        var description: String {
            switch self {
            case .v4(let a): "\(a)"
            case .v6(let a): "\(a)"
            }
        }
    }

    var limits = Limits()
    /// The domains under `powers.net`; every hop is held to them.
    var domains: [String]
    /// Resolves a host name. Tests put their own here; the app asks the system (`systemResolve`).
    var resolve: @Sendable (String) async -> [IP] = NetClient.systemResolve
    /// Whether an address may be reached. Only tests ever change it, to reach their own server on this Mac.
    var reachable: @Sendable (IP) -> Bool = NetClient.isPublic
    /// TLS to port 443. Only tests change them, to reach their own server on its own port.
    var tls = true
    var port: UInt16 = 443

    /// Headers a mod is handed: what tells it the kind, the version and the rate, never a cookie.
    static let keptHeaders: Set<String> = ["content-type", "content-length", "etag", "last-modified", "cache-control", "link", "location",
                                           "retry-after", "x-ratelimit-limit", "x-ratelimit-remaining", "x-ratelimit-reset"]
    /// Headers a mod can't set: Coral frames the request, and cookies and proxies are not a mod's.
    static let refusedHeaders: Set<String> = ["host", "cookie", "cookie2", "connection", "content-length", "transfer-encoding", "te",
                                              "upgrade", "keep-alive", "expect", "trailer", "accept-encoding", "proxy-authorization",
                                              "proxy-connection", "http2-settings"]
    static let maxHeaders = 16
    static let headerTotal = 8 * 1024
    static let bodyMax = 256 * 1024

    /// Why a mod's header can't be sent, if it can't: a token for its name, plain printable ASCII for its value.
    static func headerProblem(_ name: String, _ value: String) -> String? {
        let tokenSet = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".unicodeScalars)
        guard !name.isEmpty, name.utf8.count <= 64, name.unicodeScalars.allSatisfy(tokenSet.contains) else {
            return "a header's name is letters, digits and - (at most 64)"
        }
        let lower = name.lowercased()
        guard !refusedHeaders.contains(lower), !lower.hasPrefix("proxy-"), !lower.hasPrefix("sec-") else {
            return "the \(lower) header is Coral's, not a mod's"
        }
        guard value.unicodeScalars.allSatisfy({ $0 == "\t" || ($0.value >= 0x20 && $0.value < 0x7F) }) else {
            return "a header's value is plain printable text on one line"
        }
        return nil
    }

    // MARK: Sending

    /// Sends `request` and its redirects, within `limits.seconds` in all.
    func send(_ request: NetRequest) async -> Result<NetReply, NetRefusal> {
        let deadline = Date().addingTimeInterval(limits.seconds)
        var request = request
        var sent = 0, received = 0
        let firstHost = request.address.host
        for hop in 0...limits.redirects {
            let result = await exchange(request, deadline: deadline)
            guard case .success(var reply) = result else { return result }
            sent += reply.sent
            received += reply.received
            reply.sent = sent
            reply.received = received
            guard [301, 302, 303, 307, 308].contains(reply.status), let location = reply.location else { return .success(reply) }
            guard hop < limits.redirects else { return .failure(NetRefusal("more than \(limits.redirects) redirects")) }
            guard let next = URL(string: location, relativeTo: request.address.url)?.absoluteURL.absoluteString else {
                return .failure(NetRefusal("the redirect's address can't be read"))
            }
            switch NetRules.address(next, domains: domains) {
            case .failure(let refusal): return .failure(NetRefusal("redirected away: \(refusal.reason)"))
            case .success(let address):
                // As browsers do: 303 asks for a GET, and so do 301 and 302 after a POST.
                if reply.status == 303 || (request.method == .post && [301, 302].contains(reply.status)) {
                    request.method = .get
                    request.body = nil
                    request.headers.removeAll { $0.name.lowercased() == "content-type" }
                }
                // What the mod meant for one host never goes to another: none of its headers but the plain three, no body.
                if address.host != firstHost {
                    if request.body != nil { return .failure(NetRefusal("redirected to another host with the body; not followed")) }
                    request.headers.removeAll { !["accept", "content-type", "user-agent"].contains($0.name.lowercased()) }
                }
                request.address = address
            }
        }
        return .failure(NetRefusal("more than \(limits.redirects) redirects"))
    }

    /// One request on one connection to an address of the host that `reachable` allows.
    private func exchange(_ request: NetRequest, deadline: Date) async -> Result<NetReply, NetRefusal> {
        let host = request.address.host
        // One answer for both, with no address in it: a mod learns nothing of names that point inside a network.
        let unreached = NetRefusal("\(host) can't be reached from a mod")
        guard let addresses = await Self.within(deadline, resolve, host) else { return .failure(NetRefusal("no answer within \(Int(limits.seconds)) s")) }
        guard !addresses.isEmpty else { return .failure(unreached) }
        // Every address, not only the one used: a name that points anywhere at home is not reached at all.
        guard addresses.allSatisfy(reachable) else { return .failure(unreached) }
        let wire = Self.requestBytes(request)
        // Each checked address in turn (an IPv6 one that has no route, then the IPv4 one), only while nothing was sent.
        for ip in addresses.prefix(4) {
            guard Date() < deadline else { break }
            let connection = NetConnection(ip: ip, host: host, port: port, tls: tls)
            let raw = await connection.run(sending: wire, until: deadline, limits: limits)
            switch raw {
            case .failure(let refusal) where refusal.reason == NetConnection.unreachable: continue
            case .failure(let refusal): return .failure(refusal)
            case .success(let (head, body, cut)):
                return Self.reply(head: head, body: body, cut: cut, host: host, sent: wire.count, limits: limits)
            }
        }
        return .failure(NetRefusal(Date() < deadline ? NetConnection.unreachable : "no answer within \(Int(limits.seconds)) s"))
    }

    /// `resolve(host)`, or nil once `deadline` passed first (a slow name server holds its own thread, never the request).
    private static func within(_ deadline: Date, _ resolve: @escaping @Sendable (String) async -> [IP], _ host: String) async -> [IP]? {
        await withTaskGroup(of: [IP]?.self) { group in
            group.addTask { await resolve(host) }
            group.addTask {
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// The request as it goes on the wire: the method, the path, `Host`, Coral's few headers, the mod's, the body.
    static func requestBytes(_ request: NetRequest) -> Data {
        var lines = ["\(request.method.rawValue) \(request.address.target) HTTP/1.1", "Host: \(request.address.host)"]
        let given = Set(request.headers.map { $0.name.lowercased() })
        if !given.contains("user-agent") { lines.append("User-Agent: CoralTerminal-mod") }
        if !given.contains("accept") { lines.append("Accept: */*") }
        lines.append("Accept-Encoding: identity")
        lines.append("Connection: close")
        for header in request.headers { lines.append("\(header.name): \(header.value)") }
        if let body = request.body {
            lines.append("Content-Length: \(body.count)")
        } else if request.method == .post {
            lines.append("Content-Length: 0")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if let body = request.body { data.append(body) }
        return data
    }

    // MARK: Reading the reply

    struct Head: Equatable {
        var status: Int
        /// Lowercase names; a name given twice keeps both values, joined by ", ".
        var headers: [String: String]
    }

    /// The status line and headers in `data` up to the blank line, or why they can't be read.
    static func head(_ data: Data) -> Result<Head, NetRefusal> {
        guard let text = String(data: data, encoding: .isoLatin1) else { return .failure(NetRefusal("the reply can't be read")) }
        var lines = text.components(separatedBy: "\r\n")
        let status = lines.removeFirst().split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard status.count >= 2, status[0] == "HTTP/1.1" || status[0] == "HTTP/1.0", status[1].count == 3,
              let code = Int(status[1]), (100...599).contains(code) else {
            return .failure(NetRefusal("the reply is not HTTP/1.1"))
        }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            // A folded line (an old form) or a name with spaces is how a reply hides a second meaning: refused.
            guard let colon = line.firstIndex(of: ":"), line.first != " ", line.first != "\t",
                  !line[..<colon].contains(where: { $0 == " " || $0 == "\t" }) else {
                return .failure(NetRefusal("the reply's headers can't be read"))
            }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        return .success(Head(status: code, headers: headers))
    }

    /// How the body is framed: by length, by chunks, or to the end of the connection. Nil when the head says something
    /// Coral doesn't read (compression, another transfer coding, two lengths).
    enum Framing: Equatable {
        case none
        case length(Int)
        case chunked
        case close
    }

    static func framing(_ head: Head) -> Result<Framing, NetRefusal> {
        if let encoding = head.headers["content-encoding"]?.lowercased(), !encoding.isEmpty, encoding != "identity" {
            return .failure(NetRefusal("the reply came compressed (\(PartFinding.plain(encoding, limit: 20))), which Coral doesn't open"))
        }
        if head.status == 204 || head.status == 304 || (100..<200).contains(head.status) { return .success(.none) }
        if let coding = head.headers["transfer-encoding"]?.lowercased() {
            guard coding == "chunked" else { return .failure(NetRefusal("the reply's transfer coding isn't read")) }
            return .success(.chunked)
        }
        if let length = head.headers["content-length"] {
            let values = Set(length.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            guard values.count == 1, let only = values.first, !only.isEmpty, only.allSatisfy({ $0.isASCII && $0.isNumber }), only.count <= 12,
                  let n = Int(only) else { return .failure(NetRefusal("the reply's length can't be read")) }
            return .success(.length(n))
        }
        return .success(.close)
    }

    /// A chunked body undone: the data, and whether its last chunk came. Nil when it is not chunks.
    static func dechunk(_ data: Data) -> (body: Data, complete: Bool)? {
        var body = Data(), index = data.startIndex
        while true {
            guard let lineEnd = data[index...].firstRange(of: Data("\r\n".utf8)) else {
                return data.distance(from: index, to: data.endIndex) > 1024 ? nil : (body, false)
            }
            let line = data[index..<lineEnd.lowerBound]
            guard line.count <= 1024, let text = String(data: line, encoding: .ascii) else { return nil }
            let hex = text.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            // Hex digits only: `Int(_:radix:)` takes a sign, and a size of -2 would point back into the data.
            guard !hex.isEmpty, hex.count <= 8, hex.allSatisfy(\.isHexDigit), let size = Int(hex, radix: 16), size >= 0 else { return nil }
            let start = lineEnd.upperBound
            if size == 0 { return (body, true) }
            guard data.distance(from: start, to: data.endIndex) >= size + 2 else {
                body.append(data[start..<data.endIndex].prefix(size))
                return (body, false)
            }
            let end = data.index(start, offsetBy: size)
            guard data[end..<data.index(end, offsetBy: 2)] == Data("\r\n".utf8) else { return nil }
            body.append(data[start..<end])
            index = data.index(end, offsetBy: 2)
        }
    }

    static func reply(head: Data, body raw: Data, cut: Bool, host: String, sent: Int,
                      limits: Limits) -> Result<NetReply, NetRefusal> {
        switch Self.head(head) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let parsed):
            let framing: Framing
            switch Self.framing(parsed) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let found): framing = found
            }
            var body = raw, truncated = cut
            switch framing {
            case .none: body = Data()
            case .length(let n):
                if body.count > n { body = body.prefix(n) }
                if body.count < n, !cut { return .failure(NetRefusal("the reply ended early")) }
            case .chunked:
                guard let undone = dechunk(raw) else { return .failure(NetRefusal("the reply's chunks can't be read")) }
                if !undone.complete, !cut { return .failure(NetRefusal("the reply ended early")) }
                body = undone.body
            case .close: break
            }
            if body.count > limits.bodyBytes {
                body = body.prefix(limits.bodyBytes)
                truncated = true
            }
            let kept = parsed.headers.filter { keptHeaders.contains($0.key) }.mapValues { PartFinding.plain($0, limit: 512) }
            return .success(NetReply(status: parsed.status, headers: kept, body: Data(body), truncated: truncated, host: host,
                                     location: parsed.headers["location"], sent: sent, received: head.count + raw.count))
        }
    }

    // MARK: Addresses

    /// The system's answer for `host`, off the main thread: every address, v4 and v6.
    @Sendable static func systemResolve(_ host: String) async -> [IP] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = AF_UNSPEC
                hints.ai_socktype = SOCK_STREAM
                var list: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &list) == 0, let list else {
                    continuation.resume(returning: [])
                    return
                }
                defer { freeaddrinfo(list) }
                var found: [IP] = []
                var node: UnsafeMutablePointer<addrinfo>? = list
                while let current = node {
                    if let address = current.pointee.ai_addr {
                        if current.pointee.ai_family == AF_INET {
                            let v4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                            if let ip = IPv4Address(withUnsafeBytes(of: v4) { Data($0) }), !found.contains(.v4(ip)) { found.append(.v4(ip)) }
                        } else if current.pointee.ai_family == AF_INET6 {
                            let v6 = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                            if let ip = IPv6Address(withUnsafeBytes(of: v6) { Data($0) }), !found.contains(.v6(ip)) { found.append(.v6(ip)) }
                        }
                    }
                    node = current.pointee.ai_next
                }
                continuation.resume(returning: found)
            }
        }
    }

    /// Whether an address is on the open internet: not this Mac, a private, shared or link-local network, multicast, or a
    /// range kept for documents, tests or the future (RFC 6890 and its updates). An IPv6 address that carries a v4 one
    /// (mapped, NAT64, 6to4) is judged by the v4 one; Teredo and the other tunnels are refused.
    @Sendable static func isPublic(_ ip: IP) -> Bool {
        switch ip {
        case .v4(let a): return isPublicV4(Array(a.rawValue))
        case .v6(let a):
            let b = Array(a.rawValue)
            // ::ffff:a.b.c.d and the NAT64 prefix 64:ff9b::/96 carry a v4 address in their last four bytes.
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF { return isPublicV4(Array(b[12..<16])) }
            if b[0..<12] == [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublicV4(Array(b[12..<16])) }
            // 6to4 carries one in bytes 2 to 5.
            if b[0] == 0x20, b[1] == 0x02 { return isPublicV4(Array(b[2..<6])) }
            if b.allSatisfy({ $0 == 0 }) { return false }  // ::
            if b[0..<15].allSatisfy({ $0 == 0 }), b[15] == 1 { return false }  // ::1
            if b[0..<12].allSatisfy({ $0 == 0 }) { return false }  // ::a.b.c.d, kept from the past
            if b[0] & 0xFE == 0xFC { return false }  // fc00::/7, unique local
            if b[0] == 0xFE, b[1] & 0xC0 == 0x80 { return false }  // fe80::/10, link-local
            if b[0] == 0xFE, b[1] & 0xC0 == 0xC0 { return false }  // fec0::/10, site-local, old
            if b[0] == 0xFF { return false }  // multicast
            if b[0] == 0x20, b[1] == 0x01, b[2] == 0x0D, b[3] == 0xB8 { return false }  // 2001:db8::/32, documents
            if b[0] == 0x20, b[1] == 0x01, b[2] == 0, b[3] == 0 { return false }  // 2001::/32, Teredo
            if b[0] == 0x20, b[1] == 0x01, b[2] == 0, b[3] & 0xF0 == 0x10 || b[3] & 0xF0 == 0x20 { return false }  // ORCHID
            if b[0] == 0x01, b[1] == 0, b[2..<8].allSatisfy({ $0 == 0 }) { return false }  // 100::/64, discard
            if b[0] == 0x00, b[1] == 0x64, b[2] == 0xFF, b[3] == 0x9B, b[4] == 0, b[5] == 0x01 { return false }  // 64:ff9b:1::/48, local NAT64
            // Only global unicast, 2000::/3.
            return b[0] & 0xE0 == 0x20
        }
    }

    static func isPublicV4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch b[0] {
        case 0, 10, 127: return false
        case 100 where b[1] & 0xC0 == 64: return false  // 100.64.0.0/10, a carrier's shared space
        case 169 where b[1] == 254: return false
        case 172 where b[1] & 0xF0 == 16: return false
        case 192 where b[1] == 168: return false
        case 192 where b[1] == 0 && (b[2] == 0 || b[2] == 2): return false  // 192.0.0.0/24, 192.0.2.0/24
        case 192 where b[1] == 88 && b[2] == 99: return false  // 6to4 relay, old
        case 198 where b[1] & 0xFE == 18: return false  // 198.18.0.0/15, benchmarks
        case 198 where b[1] == 51 && b[2] == 100: return false
        case 203 where b[1] == 0 && b[2] == 113: return false
        default: return b[0] < 224  // multicast, reserved and broadcast
        }
    }
}

/// One TCP (and TLS) connection to one address, for one request: written once, read to its end or the cap.
private final class NetConnection: @unchecked Sendable {
    static let unreachable = "the connection failed"
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "coral.mod-net")

    init(ip: NetClient.IP, host: String, port: UInt16, tls: Bool) {
        let endpointHost: NWEndpoint.Host = switch ip {
        case .v4(let a): .ipv4(a)
        case .v6(let a): .ipv6(a)
        }
        let parameters: NWParameters
        if tls {
            let options = NWProtocolTLS.Options()
            let security = options.securityProtocolOptions
            sec_protocol_options_set_tls_server_name(security, host)
            sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
            sec_protocol_options_add_tls_application_protocol(security, "http/1.1")
            sec_protocol_options_set_tls_resumption_enabled(security, false)
            // The certificate is checked against the declared host itself, never against the address dialed.
            sec_protocol_options_set_verify_block(security, { _, trust, complete in
                let ref = sec_trust_copy_ref(trust).takeRetainedValue()
                SecTrustSetPolicies(ref, SecPolicyCreateSSL(true, host as CFString))
                var error: CFError?
                complete(SecTrustEvaluateWithError(ref, &error))
            }, DispatchQueue.global(qos: .userInitiated))
            parameters = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        } else {
            parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        }
        parameters.preferNoProxies = true
        connection = NWConnection(host: endpointHost, port: NWEndpoint.Port(rawValue: port) ?? 443, using: parameters)
    }

    /// Connects, writes `wire`, and reads the head (to its blank line, at most `headerBytes`) and the body (at most
    /// `bodyBytes` and what chunks add), until the server closes, the framing says it is all there, or `deadline`.
    func run(sending wire: Data, until deadline: Date,
             limits: NetClient.Limits) async -> Result<(Data, Data, Bool), NetRefusal> {
        let timedOut = { Date() >= deadline }
        defer { connection.cancel() }
        guard await ready(until: deadline) else {
            return .failure(NetRefusal(timedOut() ? "no answer within \(Int(limits.seconds)) s" : Self.unreachable))
        }
        // Armed once started, so a cancel can never come before the start and leave a wait with no end.
        let timer = DispatchWorkItem { [connection] in connection.cancel() }
        queue.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: timer)
        defer { timer.cancel() }
        guard await write(wire) else { return .failure(NetRefusal(timedOut() ? "no answer within \(Int(limits.seconds)) s" : "the request couldn't be sent")) }
        var buffer = Data()
        var head: Data?, body = Data(), framing: NetClient.Framing = .close
        // Chunks add their sizes: the raw body may be this much more than the body itself.
        let rawCap = limits.bodyBytes + limits.bodyBytes / 16 + 4096
        while true {
            let (chunk, ended) = await read()
            // The timer's cancel ends the read too: that is a time out, never the end of a reply.
            if ended, timedOut() { return .failure(NetRefusal("no answer within \(Int(limits.seconds)) s")) }
            if let chunk { buffer.append(chunk) }
            if head == nil {
                // 1xx heads (103 Early Hints) come before the real one: they are skipped.
                while head == nil, let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) {
                    let candidate = buffer[buffer.startIndex..<end.lowerBound]
                    buffer = Data(buffer[end.upperBound...])
                    let parsed: NetClient.Head
                    switch NetClient.head(Data(candidate)) {
                    case .failure(let refusal): return .failure(refusal)
                    case .success(let found): parsed = found
                    }
                    if (100..<200).contains(parsed.status) {
                        if parsed.status == 101 { return .failure(NetRefusal("the server asked to switch protocols")) }
                        continue
                    }
                    switch NetClient.framing(parsed) {
                    case .failure(let refusal): return .failure(refusal)
                    case .success(let f): framing = f
                    }
                    head = Data(candidate)
                }
                if head == nil, buffer.count > limits.headerBytes { return .failure(NetRefusal("the reply's headers are over \(limits.headerBytes / 1024) KB")) }
            }
            if let head {
                body.append(buffer)
                buffer.removeAll()
                switch framing {
                case .none: return .success((head, Data(), false))
                case .length(let n):
                    if body.count >= n { return .success((head, body, false)) }
                    if body.count > limits.bodyBytes { return .success((head, body, true)) }
                case .chunked:
                    if body.count > rawCap { return .success((head, body, true)) }
                    // Read through only when the end could be there (a last chunk and a blank line), never on every read.
                    if body.suffix(1024).firstRange(of: Data("\r\n\r\n".utf8)) != nil || body.starts(with: Data("0".utf8)),
                       let undone = NetClient.dechunk(body), undone.complete { return .success((head, body, false)) }
                case .close:
                    if body.count > limits.bodyBytes { return .success((head, body, true)) }
                }
                if ended { return .success((head, body, false)) }
            } else if ended {
                return .failure(NetRefusal(timedOut() ? "no answer within \(Int(limits.seconds)) s" : "the server closed before it answered"))
            }
            if timedOut() { return .failure(NetRefusal("no answer within \(Int(limits.seconds)) s")) }
        }
    }

    private func ready(until deadline: Date) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = Once()
            queue.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow)) { once.run { continuation.resume(returning: false) } }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume(returning: true) }
                case .failed, .cancelled: once.run { continuation.resume(returning: false) }
                // A connection that waits (no route) is a failure here: no one waits for it.
                case .waiting: once.run { continuation.resume(returning: false) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    private func write(_ data: Data) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            connection.send(content: data, completion: .contentProcessed { error in continuation.resume(returning: error == nil) })
        }
    }

    /// The next bytes, and whether the connection ended (or failed, or was stopped by the timer).
    private func read() async -> (Data?, Bool) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(Data?, Bool), Never>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                continuation.resume(returning: (data, complete || error != nil))
            }
        }
    }
}

/// Runs its closure once, from whichever thread gets there first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        if first { body() }
    }
}
