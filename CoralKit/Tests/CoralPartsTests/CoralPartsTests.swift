import CoralKit
import Foundation
import Testing
@testable import CoralParts

// P2.1: the manifest examples of docs/36 parse, a tree round-trips through JSON, and two trees diff.

/// docs/36 §7.2, as written (the author's key shortened).
private let partJSON = """
{
  "id": "pr-board",
  "name": "PR board",
  "kind": "part",
  "version": "1.2.0",
  "api": 1,
  "author": { "name": "you", "key": "ed25519:abc" },
  "license": "MIT",
  "surfaces": ["terminal", "phone"],
  "slots": ["pane", "tab", "floating"],
  "blocks": { "coral/list": "^1", "you/pr-card": "^1" },
  "powers": {
    "runs": [
      { "argv": ["gh", "pr", "list", "--json", "number,title,statusCheckRollup,author", "--limit", "{limit:int 1..100}"],
        "every": "60s", "cwd": "project" }
    ],
    "net": [],
    "reads": ["git"],
    "agents": [],
    "notify": false
  },
  "channels": { "publish": ["pr-board/selected"], "subscribe": [] },
  "phone": { "view": "compact" }
}
"""

/// docs/36 §7.4: "Same as part.json plus" inputs and states.
private let blockJSON = """
{ "id": "you/pr-card", "name": "PR card", "kind": "block", "version": "1.0.0", "api": 1,
  "inputs": {
    "number": "text", "title": "text",
    "checks": "list<pass|fail|pending>", "author": "initials",
    "onMerge": "action?" },
  "states": ["passing", "failing", "draft"] }
"""

private func manifest(_ json: String) throws -> PartManifest {
    try PartManifest.read(Data(json.utf8))
}

/// `partJSON` with one piece of text swapped.
private func part(replacing old: String, with new: String) throws -> PartManifest {
    #expect(partJSON.contains(old))
    return try manifest(partJSON.replacingOccurrences(of: old, with: new))
}

@Suite struct ManifestTests {
    @Test func theDocsPartParses() throws {
        let m = try manifest(partJSON)
        #expect(m.id == "pr-board")
        #expect(m.kind == .part)
        // M1: a mod's kind is "mod"; "part", from before, reads the same and is written as "mod".
        let renamed = try manifest(partJSON.replacingOccurrences(of: #""kind": "part""#, with: #""kind": "mod""#))
        #expect(renamed.kind == .part)
        #expect(String(decoding: try JSONEncoder().encode(PartManifest.Kind.part), as: UTF8.self) == #""mod""#)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PartManifest.Kind.self, from: Data(#""Mod""#.utf8)) }
        #expect(m.version == PartVersion(1, 2, 0))
        #expect(m.blocks["coral/list"] == VersionRange("^1"))
        #expect(m.powers.reads == ["git"])
        #expect(m.powers.runs.count == 1)
        let run = m.powers.runs[0]
        #expect(run.every == 60)
        #expect(run.argv.program == "gh")
        #expect(run.argv.slots == [ArgvSlot(name: "limit", kind: .int(1...100))])
        #expect(m.channels.publish == ["pr-board/selected"])
        #expect(m.phone?.view == "compact")
        #expect(m.issues().isEmpty)
    }

    @Test func theDocsBlockParses() throws {
        let m = try manifest(blockJSON)
        #expect(m.kind == .block)
        #expect(m.inputs["checks"] == BlockInputType(.list(.oneOf(["pass", "fail", "pending"]))))
        #expect(m.inputs["onMerge"] == BlockInputType(.action, optional: true))
        #expect(m.states == ["passing", "failing", "draft"])
        #expect(m.issues().isEmpty)
    }

    @Test func aManifestRoundTrips() throws {
        for json in [partJSON, blockJSON] {
            let m = try manifest(json)
            #expect(try manifest(String(decoding: JSONEncoder().encode(m), as: UTF8.self)) == m)
        }
    }

    @Test func anUnknownKeyIsRefusedEverywhere() {
        // A power Coral can't show on the card must never load.
        #expect(throws: DecodingError.self) { try part(replacing: "\"notify\": false", with: "\"notify\": false, \"keychain\": true") }
        #expect(throws: DecodingError.self) { try part(replacing: "\"cwd\": \"project\"", with: "\"cwd\": \"project\", \"shell\": true") }
        #expect(throws: DecodingError.self) { try part(replacing: "\"license\": \"MIT\"", with: "\"license\": \"MIT\", \"postinstall\": \"x\"") }
        #expect(throws: DecodingError.self) { try part(replacing: "\"view\": \"compact\"", with: "\"view\": \"compact\", \"x\": 1") }
    }

    @Test func aBlockHasNoPowers() throws {
        let m = try manifest(blockJSON.replacingOccurrences(of: "\"api\": 1,", with: "\"api\": 1, \"powers\": { \"notify\": true },"))
        #expect(m.issues().map(\.message) == ["a block has no powers of its own"])
        #expect(!m.isValid)
        let bare = try manifest(blockJSON.replacingOccurrences(of: "\"you/pr-card\"", with: "\"pr-card\""))
        #expect(bare.issues().map(\.message) == ["a block's id says whose it is, as you/pr-card"])
    }

    @Test func everyHasAFloor() throws {
        let m = try part(replacing: "\"60s\"", with: "\"5s\"")
        #expect(m.issues().map(\.message) == ["gh: every can't be under 10s"])
        #expect(try part(replacing: "\"60s\"", with: "\"2m\"").powers.runs[0].every == 120)
        // Any time it reads, it writes back and reads again; a week is the most, whatever the unit.
        let day = try part(replacing: "\"60s\"", with: "\"28h\"")
        #expect(day.powers.runs[0].every == 100_800)
        #expect(try manifest(String(decoding: JSONEncoder().encode(day), as: UTF8.self)) == day)
        #expect(throws: DecodingError.self) { try part(replacing: "\"60s\"", with: "\"169h\"") }
        #expect(throws: DecodingError.self) { try part(replacing: "\"60s\"", with: "\"99999999999999999999h\"") }
        #expect(throws: DecodingError.self) { try part(replacing: "\"60s\"", with: "\"soon\"") }
    }

    @Test func theRulesAManifestKeeps() throws {
        func messages(_ old: String, _ new: String) throws -> [String] { try part(replacing: old, with: new).issues().map(\.description) }
        #expect(try messages("\"pr-board\"", "\"PR Board\"").first?.contains("id") == true)
        #expect(try messages("\"pr-board\"", "\"../pr\"").first?.contains("id") == true)
        #expect(try messages("\"floating\"", "\"desktop\"") == ["error: \"desktop\" is not a slot"])
        #expect(try messages("\"reads\": [\"git\"]", "\"reads\": [\"keychain\"]") == ["error: reads: \"keychain\" is not something a mod can read"])
        #expect(try messages("\"net\": []", "\"net\": [\"https://x.com/a\"]").count == 1)
        #expect(try messages("\"net\": []", "\"net\": [\"api.github.com\", \"*.githubusercontent.com\"]").isEmpty)
        #expect(try messages("\"net\": []", "\"net\": [\"127.0.0.1\"]").count == 1)
        #expect(try messages("\"cwd\": \"project\"", "\"cwd\": \"/\"") == ["error: gh: cwd is \"project\" or \"tab\""])
        #expect(try messages("\"api\": 1", "\"api\": 2") == ["error: api 2 needs a newer Coral"])
        #expect(try messages("\"api\": 1", "\"api\": 0") == ["error: api 0 is older than this Coral runs; the mod needs an update"])
        #expect(try messages("\"pr-board/selected\"", "\"pr-board/sel ected\"").count == 1)
        #expect(try messages("\"you/pr-card\"", "\"pr-card\"").count == 1)
    }

    @Test func aKeyNamedTwiceIsRefused() {
        // Swift would read the first "powers", JavaScript the last.
        #expect(throws: DecodingError.self) { try manifest(partJSON.replacingOccurrences(of: "\"phone\": {", with: "\"powers\": {}, \"phone\": {")) }
        #expect(throws: DecodingError.self) { try manifest(partJSON.replacingOccurrences(of: "\"phone\":", with: "\"\\u0070owers\": {}, \"phone\":")) }
        #expect(!StrictJSON.hasRepeatedOrEscapedKey(Data(#"{"a":{"a":1,"b":"a\"}"},"b":[{"a":1},{"a":2}],"c":"a"}"#.utf8)))
        #expect(StrictJSON.hasRepeatedOrEscapedKey(Data(#"{"a":[{"x":1,"x":2}]}"#.utf8)))
        #expect(StrictJSON.hasRepeatedOrEscapedKey(Data(#"{"a/b":1,"a\/b":2}"#.utf8)))
        #expect(!StrictJSON.hasRepeatedOrEscapedKey(Data(#"{"coral\/list":"^1","coral\/stat":"^1"}"#.utf8)))
    }

    @Test func theSmallFieldsAreCheckedToo() throws {
        func messages(_ old: String, _ new: String) throws -> [String] { try part(replacing: old, with: new).issues().map(\.message) }
        #expect(try messages("\"view\": \"compact\"", "\"view\": \"../../x\"") == ["phone: the only view is \"compact\""])
        #expect(try messages("\"license\": \"MIT\"", "\"remixedFrom\": \"../../etc\"").count == 1)
        #expect(try messages("\"name\": \"you\"", "\"name\": \"\"").count == 1)
        #expect(try messages("\"PR board\"", "\"PR\u{202E}board\"").count == 1)
    }

    @Test func aManifestHasASizeLimit() {
        #expect(throws: DecodingError.self) { try PartManifest.read(Data(repeating: 32, count: 300_000)) }
    }
}

@Suite struct ArgvTemplateTests {
    @Test func slotsFillWholeArguments() throws {
        let t = try ArgvTemplate(["gh", "pr", "list", "--limit", "{limit:int 1..100}", "--state", "{state:enum open|closed}"])
        #expect(try t.filled(with: ["limit": "30", "state": "open"]).get() == ["gh", "pr", "list", "--limit", "30", "--state", "open"])
        #expect(t.words == ["gh", "pr", "list", "--limit", "{limit:int 1..100}", "--state", "{state:enum open|closed}"])
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["gh", "--limit={limit:int 1..100}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["gh", "{a:int 1..2}", "{a:int 1..2}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["gh", "{a:int}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["gh", "{a:enum one}"]) }
    }

    @Test func plainBracesStayText() throws {
        let t = try ArgvTemplate(["gh", "api", "--jq", "{title: .title}", "-w", "%{http_code}"])
        #expect(t.slots.isEmpty)
        #expect(try t.filled(with: [:]).get().count == 6)
    }

    @Test func theProgramIsAPlainName() {
        for program in ["/bin/sh", "./gh", "../gh", "-gh", "{p:enum a|b}", ""] {
            #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate([program, "x"]) }
        }
    }

    @Test func aValueCanNeverBeAnOption() throws {
        let t = try ArgvTemplate(["git", "log", "{branch:branch}", "{n:int 0..5}", "{kind:enum a|b}", "--", "{file:path-in-project}"])
        // A range below zero could never be filled: its numbers start with a dash.
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "log", "{n:int -5..5}"]) }
        func refused(_ values: [String: String]) -> Bool {
            let all = ["branch": "main", "n": "1", "file": "a.txt", "kind": "a"].merging(values) { $1 }
            if case .failure = t.filled(with: all) { return true }
            return false
        }
        #expect(!refused([:]))
        #expect(refused(["branch": "--upload-pack=x"]))
        #expect(refused(["branch": "a..b"]))
        #expect(refused(["branch": "a b"]))
        #expect(refused(["branch": "HEAD"]))
        #expect(refused(["branch": "x.lock"]))
        #expect(refused(["branch": "+main"]))  // a force push, to git
        #expect(refused(["n": "010"]))
        #expect(!refused(["n": "0"]))
        #expect(refused(["file": ":/"]))
        #expect(refused(["file": "*"]))
        #expect(refused(["file": "a\u{202E}b"]))
        #expect(!refused(["branch": "feature/new-from-plus"]))
        #expect(refused(["n": "-1"]))
        #expect(refused(["n": "١"]))  // a digit, but not an ASCII one
        #expect(refused(["n": "6"]))
        #expect(refused(["n": "1e1"]))
        #expect(refused(["file": "--output=/tmp/x"]))
        #expect(refused(["file": "a\u{0}b"]))
        #expect(refused(["kind": "c"]))
        #expect(refused(["extra": "1"]))
        // P2.4: what a shell reads as code is refused in a branch or a path, though no shell runs them.
        for bad in ["main;rm", "$(whoami)", "`id`", "a|b", "a>b", "a<b", "a&b", "it's", "x\"y", "(a)", "{a}", "a!"] {
            #expect(refused(["branch": bad]), "\(bad)")
        }
        for bad in ["a;b", "`x`", "a|b", "a>b", "a<b"] { #expect(refused(["file": bad]), "\(bad)") }
        #expect(!refused(["file": "Screenshot (2) & Tom's.png"]))
        #expect(!refused(["file": "app/routes/$postId.tsx"]))
        if case .failure = t.filled(with: ["branch": "main"]) {} else { Issue.record("a missing slot must be refused") }
    }

    @Test func textSlotsSitWhereNoFlagIsRead() throws {
        let commit = try ArgvTemplate(["git", "commit", "-m", "{message:text 1..2000}"])
        #expect(try commit.filled(with: ["message": "Fix the bell - and the count"]).get().count == 4)
        // Only after a real -- may text start with a dash; after -m it is refused, in case -m was not what it seems.
        if case .success = commit.filled(with: ["message": "--amend"]) { Issue.record("a dash after -m") }
        let issue = try ArgvTemplate(["gh", "issue", "create", "--title", "x", "--", "{body:text 1..200}"])
        #expect(try issue.filled(with: ["body": "--not a flag here"]).get().last == "--not a flag here")
        // A length is in Unicode scalars, so it bounds the bytes too.
        if case .success = commit.filled(with: ["message": "a" + String(repeating: "\u{301}", count: 3_000)]) { Issue.record("3,000 marks") }
        if case .success = commit.filled(with: ["message": ""]) { Issue.record("too short") }
        if case .success = commit.filled(with: ["message": String(repeating: "x", count: 2001)]) { Issue.record("too long") }
        if case .success = commit.filled(with: ["message": "a\u{0}"]) { Issue.record("NUL") }
        _ = try ArgvTemplate(["gh", "issue", "create", "--", "{title:text 1..200}"])
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "commit", "{message:text 1..2000}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "commit", "-m", "{message:text}"]) }
        // Where the program would open or run the text, no rule about flags helps: refused.
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["gh", "api", "-F", "{field:text 1..200}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "commit", "-F", "{file:text 1..200}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["sh", "-c", "--", "{script:text 1..200}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["python3", "-m", "{module:text 1..200}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["curl", "--", "{url:text 1..200}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["rg", "-m", "{x:text 1..200}"]) }  // -m is git's only
        // P2.4 security review: only git and gh take text; branch and path slots in git sit where no path is read.
        for argv in [["tmux", "new", "--", "{x:text 1..9}"], ["sqlite3", "--", "{x:text 1..9}"], ["python3.12", "--", "{x:text 1..9}"],
                     ["watch", "--", "{x:text 1..9}"], ["rg", "--", "{x:text 1..9}"],
                     ["git", "checkout", "{b:branch}"], ["git", "reset", "{b:branch}"], ["git", "log", "{b:branch}"],
                     ["git", "add", "{p:path-in-project}"], ["git", "log", "{p:path-in-project}", "--"]] {
            #expect(throws: ArgvTemplate.Malformed.self, "\(argv)") { try ArgvTemplate(argv) }
        }
        for argv in [["git", "switch", "{b:branch}"], ["git", "push", "origin", "{b:branch}"], ["git", "log", "{b:branch}", "--"],
                     ["git", "checkout", "{b:branch}", "--"], ["git", "add", "--", "{p:path-in-project}"], ["rg", "{p:path-in-project}"]] {
            #expect(throws: Never.self, "\(argv)") { _ = try ArgvTemplate(argv) }
        }
        // A "--" or "-m" that is really the value of the option before it doesn't count.
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "grep", "-e", "--", "{x:text 1..200}"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "log", "--format", "-m", "{x:text 0..200}"]) }
        // Nothing hidden in what the card shows.
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git\u{202E}", "status"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "sta\u{200B}tus"]) }
        #expect(throws: ArgvTemplate.Malformed.self) { try ArgvTemplate(["git", "log", "{k:enum a|b\n--c}"]) }
    }

    @Test func stdinIsATextSlotOfItsOwn() throws {
        func run(_ stdin: String) throws -> PartPowers.Run {
            let json = #"{ "argv": ["gh", "pr", "comment", "{n:int 1..99999}", "--body-file", "-"], "stdin": "\#(stdin)" }"#
            return try JSONDecoder().decode(PartPowers.Run.self, from: Data(json.utf8))
        }
        let comment = try run("{body:text 1..20}")
        let filled = try comment.filled(with: ["n": "12", "body": "--looks like a flag"]).get()
        #expect(filled.argv == ["gh", "pr", "comment", "12", "--body-file", "-"])
        #expect(filled.stdin == "--looks like a flag")
        if case .success = comment.filled(with: ["n": "12"]) { Issue.record("the body is missing") }
        if case .success = comment.filled(with: ["n": "12", "body": String(repeating: "x", count: 21)]) { Issue.record("too long") }
        if case .success = comment.filled(with: ["n": "12", "body": "ok", "more": "1"]) { Issue.record("an extra value") }
        #expect(try JSONDecoder().decode(PartPowers.Run.self, from: JSONEncoder().encode(comment)) == comment)
        for bad in ["{body}", "body", "{body:int 1..2}", "{n:text 1..5}", "{body:text}"] {
            #expect(throws: DecodingError.self) { try run(bad) }
        }        // A job's or a tab's input is nobody's to feed (P2.4 review).
        for extra in [#""mode": "job""#, #""in": "tab""#] {
            let json = #"{ "argv": ["gh", "x"], \#(extra), "stdin": "{body:text 1..20}" }"#
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(PartPowers.Run.self, from: Data(json.utf8)) }
        }
    }
}

@Suite struct VersionTests {
    @Test func versionsParseAndOrder() {
        #expect(PartVersion("1") == PartVersion(1, 0, 0))
        #expect(PartVersion("1.2") == PartVersion(1, 2, 0))
        #expect(PartVersion("1.2.3")!.description == "1.2.3")
        for bad in ["", "1.", "a", "1.2.3.4", "-1", "1.x", "v1", "1 .2", "9999999"] { #expect(PartVersion(bad) == nil) }
        #expect(PartVersion(1, 9, 9) < PartVersion(2))
        #expect(PartVersion(1, 2, 3) < PartVersion(1, 10, 0))
    }

    @Test func rangesPickTheNewestThatFits() {
        let have = ["1.0.0", "1.4.2", "1.5.0", "2.0.0", "0.3.1", "0.4.0"].compactMap(PartVersion.init)
        #expect(VersionRange("^1")!.best(of: have) == PartVersion(1, 5, 0))
        #expect(VersionRange("^1.5.1")!.best(of: have) == nil)
        #expect(VersionRange("~1.4")!.best(of: have) == PartVersion(1, 4, 2))
        #expect(VersionRange("2.0.0")!.best(of: have) == PartVersion(2))
        #expect(VersionRange("*")!.best(of: have) == PartVersion(2))
        #expect(VersionRange("^0.3")!.best(of: have) == PartVersion(0, 3, 1))
        // As written, as npm and Cargo read them: a short range is a wide one.
        #expect(VersionRange("^0")!.best(of: have) == PartVersion(0, 4, 0))
        #expect(VersionRange("~1")!.best(of: have) == PartVersion(1, 5, 0))
        #expect(VersionRange("~1.0")!.best(of: have) == PartVersion(1, 0, 0))
        #expect(VersionRange("^0.0.3")!.contains(PartVersion(0, 0, 3)))
        #expect(!VersionRange("^0.0.3")!.contains(PartVersion(0, 0, 9)))
        #expect(!VersionRange("1.4")!.contains(PartVersion(1, 4, 2)))
        for bad in ["", "^", ">=1", "1.x", "^^1", "latest"] { #expect(VersionRange(bad) == nil) }
        for text in ["*", "^1", "~1.4.0", "2.0.0"] { #expect(VersionRange(text)!.description == text) }
    }

    @Test func coralRunsThisAPIAndTheOneBefore() {
        #expect(PartsAPI.support(for: 3, current: 3) == .current)
        #expect(PartsAPI.support(for: 2, current: 3) == .previous)
        #expect(PartsAPI.support(for: 1, current: 3) == .tooOld)
        #expect(PartsAPI.support(for: 4, current: 3) == .tooNew)
        #expect(PartsAPI.support(for: 0, current: 1) == .tooOld)
    }

    @Test func aCatalogServesTwoMajorsSideBySide() throws {
        var catalog = BlockCatalogIndex()
        for version in ["1.0.0", "1.2.0", "2.0.0"] {
            catalog.add(BlockDescriptor(name: "you/pr-card", version: PartVersion(version)!, summary: "", inputs: [:]))
        }
        #expect(catalog.block("you/pr-card", in: VersionRange("^1")!)?.version == PartVersion(1, 2, 0))
        #expect(catalog.block("you/pr-card")?.version == PartVersion(2))
        #expect(catalog.missing(for: try manifest(partJSON)) == ["coral/list ^1"])
    }
}

// MARK: Trees

/// The tree the example of docs/36 §8.2 draws for two pull requests.
private func board(_ titles: [String]) -> PartNode {
    PartNode("stack", props: ["gap": .number(10)], children: [
        PartNode("row", props: ["gap": .number(8)], children: [PartNode("text", props: ["text": .string("PR board"), "style": .string("title")])]),
        PartNode("coral/list", children: titles.enumerated().map { index, title in
            PartNode("you/pr-card", key: title, props: [
                "number": .string("\(index + 1)"), "title": .string(title), "checks": .array([.string("pass")]), "author": .string("LP"),
                "onMerge": PartAction("url.open", args: ["url": .string("https://example.com/\(index)")]).value,
            ])
        }),
    ])
}

@Suite struct TreeTests {
    @Test func aTreeRoundTripsThroughJSON() throws {
        let tree = board(["Fix the bell", "Add Parts"])
        let data = try PartTree.write(tree)
        #expect(try PartTree.read(data) == tree)
        // Plain JSON a Part's view() can return as is.
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(object?["type"] as? String == "stack")
        #expect((object?["children"] as? [[String: Any]])?.count == 2)
        #expect(try PartTree.read(Data(#"{"type":"spacer"}"#.utf8)) == PartNode("spacer"))
    }

    @Test func actionsAreNamesNotCode() {
        let card = board(["A"]).node(key: "A")!
        #expect(PartAction(card["onMerge"]) == PartAction("url.open", args: ["url": .string("https://example.com/0")]))
        #expect(PartAction(.string("url.open")) == nil)
        #expect(PartAction(.object(["args": .object([:])])) == nil)
        #expect(PartAction(PartAction("tab.focus").value) == PartAction("tab.focus"))
    }

    @Test func aBlockChecksWhatItIsGiven() throws {
        let card = BlockDescriptor(try manifest(blockJSON))!
        #expect(card.problems(with: board(["A"]).node(key: "A")!).isEmpty)
        var wrong = board(["A"]).node(key: "A")!
        wrong.props["checks"] = .array([.string("green")])
        wrong.props["author"] = nil
        wrong.props["onMerge"] = nil  // optional
        wrong.props["color"] = .string("red")
        #expect(card.problems(with: wrong) == [
            "you/pr-card needs author (initials)", "you/pr-card: checks must be list<pass|fail|pending>", "you/pr-card has no input color",
        ])
    }

    @Test func aTreeTooDeepOrTooLargeIsRefused() throws {
        var deep = PartNode("text")
        for _ in 0..<70 { deep = PartNode("stack", children: [deep]) }
        #expect(throws: PartTree.TooDeep.self) { try PartTree.read(try PartTree.write(deep)) }
        // Deep nesting inside a prop never reaches the decoder either.
        let nested = String(repeating: "[", count: 5_000) + String(repeating: "]", count: 5_000)
        #expect(throws: PartTree.TooDeep.self) { try PartTree.read(Data(#"{"type":"text","props":{"x":\#(nested)}}"#.utf8)) }
        var limits = PartTreeLimits()
        limits.bytes = 10
        #expect(throws: PartTree.TooLarge.self) { try PartTree.read(try PartTree.write(deep), limits: limits) }
        // UTF-16 would hide the nesting from the scan, so only UTF-8 is read.
        let wide = "{\"type\":\"∀\",\"props\":{\"a\":" + String(repeating: "[", count: 400) + "1" + String(repeating: "]", count: 400) + "}}"
        #expect(throws: PartTree.TooDeep.self) { try PartTree.read(wide.data(using: .utf16BigEndian)!) }
        // The deepest tree allowed still reads.
        var allowed = PartNode("text")
        for _ in 0..<63 { allowed = PartNode("stack", children: [allowed]) }
        #expect(try PartTree.read(try PartTree.write(allowed)) == allowed)
        // Two million small values inside one prop: refused on the bytes, before anything decodes them.
        let row = "[" + Array(repeating: "{}", count: 1_000).joined(separator: ",") + "]"
        let bomb = "{\"type\":\"stack\",\"props\":{\"a\":[" + Array(repeating: row, count: 200).joined(separator: ",") + "]}}"
        let started = Date()
        #expect(throws: PartTree.TooLarge.self) { try PartTree.read(Data(bomb.utf8)) }
        #expect(Date().timeIntervalSince(started) < 1)
        // One long text is one value.
        let file = PartNode("coral/code-file", props: ["text": .string(String(repeating: "a, b, [c]\n", count: 150_000))])
        #expect(try PartTree.read(try PartTree.write(file)) == file)
        // A bracket inside a string is text.
        #expect(PartTree.nesting(of: Data(#"{"a":"[[[[\"[[","b":[1]}"#.utf8)) == 2)
    }

    @Test func aLongTreeIsCutWithAMarker() throws {
        let long = board((0..<3_000).map { "PR \($0)" })
        #expect(long.count == 3_004)
        let cut = try PartTree.read(try PartTree.write(long))
        #expect(cut.count == 2_000)
        // 150,000 children under one node are cut in one pass over them.
        let wide = PartNode("stack", children: Array(repeating: PartNode("text"), count: 150_000))
        let started = Date()
        #expect(PartTree.cut(wide, to: 2_000).count == 2_000)
        #expect(Date().timeIntervalSince(started) < 2)
        let list = cut.children[1]
        #expect(list.children.last == PartNode(PartTree.cutType, props: ["dropped": .number(Double(3_000 - (list.children.count - 1)))]))
        #expect(list.children.first == long.children[1].children.first)
        #expect(PartTree.cut(long, to: 5_000) == long)
    }

    @Test func aCutNeverGoesOverTheLimitOrHidesWhatItDropped() {
        var random = SeededRandom(seed: 7)
        for _ in 0..<300 {
            let tree = randomTree(&random, depth: 0)
            for limit in [1, 2, 3, 5, 8, 13, 40] {
                let cut = PartTree.cut(tree, to: limit)
                #expect(cut.count <= max(limit, 1))
                if tree.count <= limit {
                    #expect(cut == tree)
                } else if limit >= 2 {
                    #expect(contains(cut, type: PartTree.cutType), "a cut of \(tree.count) nodes to \(limit) shows no marker")
                }
            }
        }
    }
}

@Suite struct DiffTests {
    @Test func equalTreesHaveNoChanges() {
        #expect(PartDiff.changes(from: board(["A", "B"]), to: board(["A", "B"])).isEmpty)
    }

    @Test func aChangedValueIsOnePropsPatch() throws {
        var new = board(["A", "B"])
        new.children[0].children[0].props["text"] = .string("Pull requests")
        new.children[0].children[0].props["style"] = nil
        let patches = PartDiff.changes(from: board(["A", "B"]), to: new)
        #expect(patches == [.props(path: [0, 0], set: ["text": .string("Pull requests")], remove: ["style"])])
        #expect(try PartDiff.apply(patches, to: board(["A", "B"])) == new)
    }

    @Test func keyedRowsMoveInsteadOfBeingRedrawn() throws {
        let old = board(["A", "B", "C"]), new = board(["C", "A", "D"])
        let patches = PartDiff.changes(from: old, to: new)
        guard case .children(let path, let children)? = patches.first else {
            Issue.record("the list's children should change first")
            return
        }
        #expect(path == [1])
        #expect(children.count == 3)
        #expect(children[0] == .kept(2))  // C moved up, kept with its state
        #expect(children[1] == .kept(0))
        if case .new(let node) = children[2] { #expect(node.key == "D") } else { Issue.record("D is new") }
        #expect(try PartDiff.apply(patches, to: old) == new)
    }

    @Test func aNodeOfAnotherTypeIsReplaced() throws {
        var new = board(["A"])
        new.children[0] = PartNode("divider")
        let patches = PartDiff.changes(from: board(["A"]), to: new)
        #expect(patches == [.children(path: [], children: [.new(PartNode("divider")), .kept(1)])])
        var retyped = board(["A"])
        retyped.type = "scroll"
        #expect(PartDiff.changes(from: board(["A"]), to: retyped) == [.replace(path: [], node: retyped)])
    }

    @Test func applyingTheChangesGivesTheNewTree() throws {
        var random = SeededRandom(seed: 42)
        for _ in 0..<500 {
            let old = randomTree(&random, depth: 0), new = random.next() % 4 == 0 ? randomTree(&random, depth: 0) : mutated(old, &random)
            let patches = PartDiff.changes(from: old, to: new)
            #expect(try PartDiff.apply(patches, to: old) == new)
            // The patches cross XPC and the relay as JSON.
            let data = try JSONEncoder().encode(patches)
            #expect(try PartDiff.apply(JSONDecoder().decode([PartPatch].self, from: data), to: old) == new)
        }
    }

    @Test func patchesAreHeldToTheTreesLimits() throws {
        var deep = PartNode("text")
        for _ in 0..<100 { deep = PartNode("stack", children: [deep]) }
        let many = PartNode("stack", children: Array(repeating: PartNode("text"), count: 100_000))
        let limits = PartTreeLimits()
        #expect(throws: PartTree.TooDeep.self) { try PartDiff.apply([.replace(path: [0], node: deep)], to: board(["A"]), limits: limits) }
        let grown = try PartDiff.apply([.children(path: [], children: [.kept(0), .new(many)])], to: board(["A"]), limits: limits)
        #expect(grown.count == limits.nodes)
        #expect(throws: PartTree.TooDeep.self) { try PartDiff.read(try JSONEncoder().encode([PartPatch.replace(path: [], node: deep)])) }
        let small = [PartPatch.props(path: [0], set: ["gap": .number(4)], remove: [])]
        #expect(try PartDiff.read(try JSONEncoder().encode(small)) == small)
    }

    @Test func aPatchForAnotherTreeIsRefused() {
        #expect(throws: PartDiff.Misapplied.self) { try PartDiff.apply([.props(path: [5], set: [:], remove: [])], to: board(["A"])) }
        #expect(throws: PartDiff.Misapplied.self) { try PartDiff.apply([.children(path: [], children: [.kept(0), .kept(0)])], to: board(["A"])) }
        #expect(throws: PartDiff.Misapplied.self) { try PartDiff.apply([.children(path: [], children: [.kept(9)])], to: board(["A"])) }
    }
}

// MARK: Random trees

private struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state >> 33)
    }
}

private let types = ["stack", "row", "text", "button", "coral/stat"]

private func randomTree(_ random: inout SeededRandom, depth: Int) -> PartNode {
    var node = PartNode(types[random.next() % types.count])
    if random.next() % 3 == 0 { node.key = "k\(random.next() % 4)" }  // few keys, so some repeat among siblings
    for _ in 0..<(random.next() % 3) { node.props["p\(random.next() % 3)"] = .number(Double(random.next() % 3)) }
    if depth < 4 {
        for _ in 0..<(random.next() % 4) { node.children.append(randomTree(&random, depth: depth + 1)) }
    }
    return node
}

/// `node` with a few changes of every sort: a value, a move, a removal, an insert, and the same below.
private func mutated(_ node: PartNode, _ random: inout SeededRandom) -> PartNode {
    var result = node
    switch random.next() % 6 {
    case 0: result.props["p\(random.next() % 3)"] = .number(Double(random.next() % 3))
    case 1: if !result.children.isEmpty { result.children.swapAt(0, random.next() % result.children.count) }
    case 2: if !result.children.isEmpty { result.children.remove(at: random.next() % result.children.count) }
    case 3: result.children.insert(randomTree(&random, depth: 3), at: random.next() % (result.children.count + 1))
    case 4: result.props.removeAll()
    default: break
    }
    result.children = result.children.map { random.next() % 2 == 0 ? mutated($0, &random) : $0 }
    return result
}

private func contains(_ node: PartNode, type: String) -> Bool {
    node.type == type || node.children.contains { contains($0, type: type) }
}
