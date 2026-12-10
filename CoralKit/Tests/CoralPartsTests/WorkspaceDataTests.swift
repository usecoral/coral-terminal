import CoralKit
import Foundation
import Testing
@testable import CoralParts

// Lanes A and A2 (docs/39 sections 2.3, 2.4): the scrubber that masks secret-looking runs in what a mod reads, and the
// `each`, `scope` and `where` fields of a view's `data`.

@Test func secretLookingRunsAreMasked() {
    let cases: [(String, String)] = [
        ("Fix login ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 now", "Fix login ••• now"),
        ("token gho_16C7e42F292c6912E7710c838347Ae178B4a", "token •••"),
        ("use sk-proj-abcdefghijklmnop1234", "use •••"),
        ("slack xoxb-123456789012-abcdef", "slack •••"),
        ("AKIAIOSFODNN7EXAMPLE in env", "••• in env"),
        ("curl -H 'Authorization: Bearer abc.def.ghi123'", "curl -H 'Authorization: Bearer •••'"),
        ("set password=hunter22 and go", "set password=••• and go"),
        ("api_key: \"s3cr3t-value\"", "api_key: \"•••\""),
        ("export DB_PASSWORD=hunter2 && run", "export DB_PASSWORD=••• && run"),
        ("GITHUB_TOKEN=abc123def456 gh pr list", "GITHUB_TOKEN=••• gh pr list"),
        ("mysql --password s3cret -u root", "mysql --password ••• -u root"),
        ("curl --token=abcdef123 x", "curl --token=••• x"),
        ("clone https://maya:hunter22@github.com/x/y", "clone https://maya:•••@github.com/x/y"),
        ("Authorization: Basic dXNlcjpwYXNzd29yZA==", "Authorization: Basic •••"),
        ("token: ghx9Qe7Lm2Pz", "token: •••"),
        ("sha 3f786850e387550fdab836ed7e6dc881de23001b", "sha •••"),
        ("hash 0123456789abcdef0123456789abcdef01", "hash •••"),
        ("blob aGVsbG8gd29ybGQgdGhpcyBpcyBhIGxvbmcgYmFzZTY0IHN0cmluZw0K==", "blob •••"),
        ("-----BEGIN RSA PRIVATE KEY-----\nMIIE\n-----END RSA PRIVATE KEY-----", "•••"),
        ("gitlab glpat-AbCdEfGhIjKlMnOpQrSt done", "gitlab ••• done"),
        ("maps AIzaSyA1b2C3d4E5f6G7h8I9j0KlMnOpQrStUv", "maps •••"),
        ("grok xai-AbCdEfGhIjKlMnOpQrStUvWx", "grok •••"),
        ("npm npm_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789", "npm •••"),
        ("hub hf_AbCdEfGhIjKlMnOpQrStUvWxYz01234567", "hub •••"),
    ]
    for (given, masked) in cases {
        #expect(SecretScrub.scrub(given) == masked, "\(given)")
        #expect(SecretScrub.finds(given))
    }
}

@Test func ordinaryTitlesStayAsTheyAre() {
    for plain in ["Fix the login button", "Refactor src/components/settings/AccountSettingsPanel.tsx",
                  "feature/add-the-new-onboarding-flow-for-teams", "Claude 1", "", "Run sk-1 tests", "bump to v1.2.3",
                  "Why does the token refresh fail?", "Fix basic auth on the login page", "Add token: refresh logic",
                  "secret: rotate the docs", "Use Bearer tokens in the API docs", "Document the password reset flow",
                  "Basic implementation of the search", "Explain https://example.com/docs:intro", "Set up GITHUB_TOKEN in CI",
                  "Write a password: field validator", "Rename tokens to credentials", "Fix login (#412) for users@example.com",
                  "Use npm_config_cache in CI", "Read the hf_hub docs", "Add xai-sdk to deps"] {
        #expect(SecretScrub.scrub(plain) == plain, "\(plain)")
    }
}

@Test func eachScopeAndWhereAreReadStrictly() {
    let read = ModData.read("""
    { "prs": { "run": "gh pr view", "parse": "json", "each": "agents", "values": { "b": "$branch" } },
      "all": { "run": "gh pr list", "parse": "json", "scope": "granted" },
      "ws": { "subscribe": "workspace", "where": { "project": "open" } },
      "bad1": { "run": "gh pr view", "each": "panes" },
      "bad2": { "run": "gh pr view", "scope": "everywhere" },
      "bad3": { "run": "gh pr view", "each": "tabs", "scope": "granted" },
      "bad4": { "run": "gh pr view", "values": { "b": "$branch" } },
      "bad5": { "subscribe": "focus", "where": { "project": "open" } } }
    """)
    #expect(read.runs.map(\.key) == ["all", "prs"])
    #expect(read.runs.first { $0.key == "prs" }?.each == .agents)
    #expect(read.runs.first { $0.key == "prs" }?.keyed == true)
    #expect(read.runs.first { $0.key == "all" }?.scope == .granted)
    #expect(read.projectFilter == ["ws": "open"])
    #expect(read.subscribes == ["ws": "workspace"])
    #expect(read.problems.count == 5)
    #expect(read.problems.contains { $0.contains("each is \"agents\" or \"tabs\"") })
    #expect(read.problems.contains { $0.contains("scope is \"here\" or \"granted\"") })
    #expect(read.problems.contains { $0.contains("don't go together") })
    #expect(read.problems.contains { $0.contains("$branch, which Coral fills only for each") })
    #expect(read.problems.contains { $0.contains("bad5") && $0.contains("on a workspace entry") })
}

@Test func keyedEntriesStartAsEmptyMaps() {
    let read = ModData.read(#"{ "prs": { "run": "gh pr view", "parse": "json", "each": "tabs" }, "all": { "run": "gh pr list", "scope": "granted" } }"#)
    let placeholders = ModData.placeholders(read)
    #expect(placeholders["prs"] == .object([:]))
    #expect(placeholders["all"] == .object([:]))
    #expect(placeholders["runs"]?["prs"]?["tabs"] == .object([:]))
    #expect(placeholders["runs"]?["all"]?["projects"] == .object([:]))
}

@Test func theWorkspaceGuideIsServedNow() {
    let section = PartGuide.workspaceSection
    #expect(section.notYet == nil)
    let host = PartGuide.Host(folder: "/tmp/Config", show: "Open it.", command: "/tmp/coral-terminal",
                              callMs: 50, loadMs: 500, memoryMB: 32, files: 64, sourceKB: 512, stateKB: 256, pictures: 32, pictureMB: 2)
    let text = section.markdown(host)
    for field in PartGuide.workspaceProjectFields + PartGuide.workspaceTabFields + PartGuide.focusFields + PartGuide.appFields {
        #expect(text.contains("`\(field.name)`"), "\(field.name)")
    }
    #expect(text.contains("each: \"agents\""))
    #expect(text.contains("scope: \"granted\""))
    #expect(section.types.contains("interface Tab {"))
    #expect(!text.contains("\u{2014}") && !section.types.contains("\u{2014}"))
}

@Test func anAWSSecretKeyIsMaskedEvenWithShortPieces() {
    #expect(SecretScrub.scrub("key wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY") == "key •••")
}

@Test func scopeIsDeclaredOnTheCommandAndInItsHash() throws {
    func powers(_ scope: String?) throws -> PartPowers {
        let extra = scope.map { #", "scope": "\#($0)""# } ?? ""
        let json = #"{ "id": "m", "name": "M", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [{ "argv": ["gh", "pr", "list"], "every": "60s"\#(extra) }] } }"#
        return try PartManifest.read(Data(json.utf8)).powers
    }
    #expect(try powers(nil).runs[0].scope == "here")
    #expect(try powers("granted").runs[0].scope == "granted")
    // Unchanged for a manifest from before; a new word for one that widens.
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try String(decoding: encoder.encode(powers(nil).runs[0]), as: UTF8.self) == String(decoding: encoder.encode(powers("here").runs[0]), as: UTF8.self))
    #expect(try String(decoding: encoder.encode(powers("granted").runs[0]), as: UTF8.self).contains("\"scope\":\"granted\""))
    #expect(throws: (any Error).self) { try powers("everywhere") }
}

@Test func cachedScrubIsTheSame() {
    for text in ["Fix ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", "plain words"] {
        #expect(SecretScrub.cached(text) == SecretScrub.scrub(text))
        #expect(SecretScrub.cached(text) == SecretScrub.scrub(text))
    }
}

@Test func theCheckHoldsGrantedToADataCommand() throws {
    func issues(_ run: String) throws -> [String] {
        let json = #"{ "id": "m", "name": "M", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [\#(run)] } }"#
        return try PartManifest.read(Data(json.utf8)).issues().map(\.message)
    }
    #expect(try issues(#"{ "argv": ["gh", "pr", "list"], "every": "60s", "scope": "granted" }"#).filter { $0.contains("scope") }.isEmpty)
    #expect(try issues(#"{ "argv": ["gh", "pr", "list"], "scope": "granted" }"#).contains { $0.contains("scope \"granted\" is for a command with every") })
    #expect(try issues(#"{ "argv": ["gh", "pr", "view"], "every": "60s", "scope": "granted", "cwd": "tab" }"#).contains { $0.contains("not each tab's") })
}
