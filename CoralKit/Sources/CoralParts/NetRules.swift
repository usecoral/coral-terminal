import Foundation

/// K11 · a mod's network by domain (docs/39 section 13): which domains `powers.net` may name, and which addresses a
/// `fetch` or a picture may reach. One set of rules for the manifest check, the card and the app's broker.
///
/// A domain is a host name (`api.github.com`, exactly that host) or `*.` and a host name (`*.githubusercontent.com`,
/// every host under it, never the bare name). Never an address, a port, a scheme, a path, or a name that means this Mac
/// or its local network. An address is `https://` to port 443 on a host one of the domains covers, with no name or
/// password in it.
public enum NetRules {
    /// Names that mean this Mac or the network it sits on, whatever a mod declares (the user, 2026-11-15): the last
    /// labels of a domain that are never reached.
    public static let localSuffixes = ["localhost", "local", "internal", "intranet", "lan", "home", "corp", "private", "home.arpa",
                                       "localdomain", "test", "invalid", "example", "onion", "arpa"]

    /// Why `domain` can't be declared under `powers.net`, if it can't: a host name of letters, digits and `-` (the
    /// international ones written as `xn--`), two labels at least, its last with a letter (so no address), optionally
    /// `*.` in front, never a local name.
    public static func domainProblem(_ domain: String) -> String? {
        guard PartManifest.isDomain(domain) else { return "is not a domain, as api.github.com or *.githubusercontent.com" }
        let host = domain.hasPrefix("*.") ? String(domain.dropFirst(2)) : domain
        if isLocalName(host) { return "names this Mac or its local network, which a mod never reaches" }
        if domain.hasPrefix("*."), isSharedSuffix(host) {
            return "covers sites anyone can own (\(host)); name each host instead"
        }
        return nil
    }

    /// Hosting where anyone gets a name under it: a `*.` there reaches strangers' sites. Not the whole Public Suffix List
    /// (an open item), the ones mods would meet.
    public static let sharedSuffixes: Set<String> = [
        "github.io", "gitlab.io", "pages.dev", "workers.dev", "vercel.app", "netlify.app", "herokuapp.com", "fly.dev", "onrender.com",
        "glitch.me", "repl.co", "replit.app", "web.app", "firebaseapp.com", "appspot.com", "azurewebsites.net", "cloudfront.net",
        "amazonaws.com", "s3.amazonaws.com", "blogspot.com", "ngrok.io", "ngrok-free.app", "ngrok.app", "trycloudflare.com",
        "loca.lt", "surge.sh", "deno.dev", "val.run", "now.sh", "railway.app", "up.railway.app", "codeberg.page", "neocities.org",
        "wordpress.com", "tumblr.com", "myshopify.com", "duckdns.org", "no-ip.org", "dyndns.org", "sslip.io", "nip.io", "xip.io",
    ]
    /// Second levels that countries hand out to anyone (`co.uk`, `com.au`).
    static let countrySecondLevels: Set<String> = ["co", "com", "net", "org", "ac", "gov", "edu", "ne", "or", "go", "gen", "ltd", "plc", "me", "info", "biz"]

    /// Whether a `*.` on `host` would reach names anyone can register.
    public static func isSharedSuffix(_ host: String) -> Bool {
        if sharedSuffixes.contains(host) { return true }
        let labels = host.split(separator: ".")
        return labels.count == 2 && labels[1].count == 2 && countrySecondLevels.contains(String(labels[0]))
    }

    /// Whether `host` (lowercase, no trailing dot) is a local name: one of `localSuffixes` or under one.
    public static func isLocalName(_ host: String) -> Bool {
        localSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Whether one of `domains` covers `host`: the same name, or a name under a `*.` entry (never the bare one).
    public static func covers(_ domains: [String], host: String) -> Bool {
        domains.contains { domain in
            if domain.hasPrefix("*.") { return host.hasSuffix(String(domain.dropFirst(1))) && host.count > domain.count - 1 }
            return host == domain
        }
    }

    /// An address a mod may reach, read from what it wrote.
    public struct Address: Equatable, Sendable {
        /// Lowercase, no trailing dot.
        public let host: String
        /// The path and query as sent (`/repos/x/y?state=open`), never empty.
        public let target: String
        public let url: URL
    }

    /// Domains one mod may declare: each is a row on the card.
    public static let maxDomains = 8

    /// Longest address taken.
    public static let addressBytes = 4096

    /// `text` as an address one of `domains` covers, or why it isn't one. A fragment is dropped (it never leaves the Mac).
    public static func address(_ text: String, domains: [String]) -> Result<Address, NetRefusal> {
        guard text.utf8.count <= addressBytes else { return .failure(NetRefusal("an address is at most \(addressBytes / 1024) KB")) }
        guard text.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            return .failure(NetRefusal("an address has no spaces, no control characters and nothing outside plain ASCII (percent-encode it)"))
        }
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased() else {
            return .failure(NetRefusal("not an address: write https://host/path"))
        }
        guard scheme == "https" else { return .failure(NetRefusal("only https addresses are reached")) }
        guard parts.user == nil, parts.password == nil else { return .failure(NetRefusal("an address with a name or password in it is not reached")) }
        guard parts.port == nil || parts.port == 443 else { return .failure(NetRefusal("only port 443 is reached")) }
        guard var host = parts.host?.lowercased(), !host.isEmpty else { return .failure(NetRefusal("the address has no host")) }
        if host.hasSuffix(".") { host.removeLast() }
        // An address spelled as numbers, or with brackets, is never a declared domain; said plainly.
        guard PartManifest.isDomain(host), !host.hasPrefix("*.") else { return .failure(NetRefusal("only a named host is reached, never an address")) }
        guard !isLocalName(host) else { return .failure(NetRefusal("this Mac and its local network are never reached")) }
        guard covers(domains, host: host) else {
            return .failure(NetRefusal("\(host) is not under powers.net in mod.json"))
        }
        var target = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { target += "?" + query }
        guard target.hasPrefix("/") else { return .failure(NetRefusal("not an address: write https://host/path")) }
        var clean = URLComponents()
        clean.scheme = "https"
        clean.host = host
        clean.percentEncodedPath = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        clean.percentEncodedQuery = parts.percentEncodedQuery
        guard let url = clean.url else { return .failure(NetRefusal("not an address: write https://host/path")) }
        return .success(Address(host: host, target: target, url: url))
    }
}

/// Why an address or a reply was refused, in words for the mod's `.log` and its `onResult`.
public struct NetRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    public var reason: String
    public init(_ reason: String) { self.reason = reason }
    public var description: String { reason }
}
