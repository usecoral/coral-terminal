import CoralKit
import Foundation
import Testing
@testable import CoralParts

// K11 (docs/39 section 13): the domains a mod may declare under powers.net and the addresses a fetch may reach.

@Suite struct NetRulesTests {
    @Test func aDomainIsANamedHostOrItsSubdomainsNeverAnAddressOrALocalName() {
        for good in ["api.github.com", "github.com", "*.githubusercontent.com", "me.github.io", "*.bbc.co.uk", "*.me.github.io", "status.claude.com", "xn--bcher-kva.example.de"] {
            #expect(NetRules.domainProblem(good) == nil, "\(good)")
        }
        for bad in ["localhost", "printer.local", "db.internal", "my.home.arpa", "box.lan", "10.0.0.1", "127.0.0.1", "[::1]",
                    "https://api.github.com", "api.github.com:8443", "api.github.com/repos", "API.GitHub.com", "*.com", "*", "com",
                    "a..b.com", "-x.com", "x.localhost", "fe80::1", "0x7f.0.0.1", "", "*.*.github.com", "api.github.com.",
                    "*.co.uk", "*.com.au", "*.github.io", "*.workers.dev", "*.amazonaws.com", "*.ngrok.io"] {
            #expect(NetRules.domainProblem(bad) != nil, "\(bad)")
        }
    }

    @Test func aStarCoversEveryHostUnderItNeverTheBareName() {
        let domains = ["api.github.com", "*.githubusercontent.com"]
        #expect(NetRules.covers(domains, host: "api.github.com"))
        #expect(!NetRules.covers(domains, host: "github.com"))
        #expect(!NetRules.covers(domains, host: "evil-api.github.com"))
        #expect(NetRules.covers(domains, host: "raw.githubusercontent.com"))
        #expect(NetRules.covers(domains, host: "a.b.githubusercontent.com"))
        #expect(!NetRules.covers(domains, host: "githubusercontent.com"))
        #expect(!NetRules.covers(domains, host: "evilgithubusercontent.com"))
    }

    @Test func anAddressIsHttpsToPort443OnACoveredHost() throws {
        let domains = ["api.github.com"]
        let address = try NetRules.address("https://API.github.com./repos/a/b/pulls?state=open#top", domains: domains).get()
        #expect(address.host == "api.github.com")
        #expect(address.target == "/repos/a/b/pulls?state=open")
        #expect(address.url.absoluteString == "https://api.github.com/repos/a/b/pulls?state=open")
        #expect(try NetRules.address("https://api.github.com", domains: domains).get().target == "/")
        #expect(try NetRules.address("https://api.github.com:443/x", domains: domains).get().host == "api.github.com")
        for bad in ["http://api.github.com/", "https://api.github.com:8443/", "https://user:pw@api.github.com/", "https://github.com/",
                    "https://api.github.com.evil.com/", "https://127.0.0.1/", "https://[::1]/", "https://localhost/", "ftp://api.github.com/",
                    "https://api.github.com/a b", "https://api.github.com/\u{00e9}", "api.github.com/x", "//api.github.com/x",
                    "https://api.github.com\\@evil.com/", "https://2130706433/", "https://0x7f000001/", "javascript:alert(1)",
                    "https://api.github.com/" + String(repeating: "a", count: 5000)] {
            #expect((try? NetRules.address(bad, domains: domains).get()) == nil, "\(bad)")
        }
    }

    @Test func aLocalNameIsNeverReachedEvenWhenDeclared() {
        // The manifest check refuses it; the broker refuses it again whatever the manifest says.
        #expect((try? NetRules.address("https://printer.local/", domains: ["printer.local"]).get()) == nil)
        #expect((try? NetRules.address("https://x.localhost/", domains: ["*.localhost"]).get()) == nil)
    }

    @Test func theManifestCheckSaysWhichDomainIsWrongAndHowMany() throws {
        func issues(_ net: String) throws -> [String] {
            let manifest = try PartManifest.read(Data("""
            { "id": "s", "name": "S", "kind": "part", "version": "1.0.0", "api": 1, "slots": ["pane"], "powers": { "net": \(net) } }
            """.utf8))
            return manifest.issues().filter { $0.level == .error }.map(\.message)
        }
        #expect(try issues("[\"api.github.com\", \"*.githubusercontent.com\"]") == [])
        #expect(try issues("[\"printer.local\"]").contains { $0.contains("names this Mac or its local network") })
        #expect(try !issues("[\"localhost\"]").isEmpty)
        #expect(try issues("[\"10.0.0.1\"]").contains { $0.contains("is not a domain") })
        let nine = (1...9).map { "\"h\($0).example.com\"" }.joined(separator: ", ")
        #expect(try issues("[\(nine)]").contains("a mod declares at most 8 domains under net"))
    }

    @Test func aFetchEntryIsReadAsItsOwnKind() {
        let read = ModData.read("""
        { "status": { "fetch": "https://status.claude.com/api/v2/status.json", "every": "60s" } }
        """)
        #expect(read.problems == [])
        #expect(read.others.map(\.kind) == ["fetch"])
        #expect(read.others.first?.fields["fetch"]?.string == "https://status.claude.com/api/v2/status.json")
    }
}
