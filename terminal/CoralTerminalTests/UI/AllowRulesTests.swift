import XCTest
@testable import CoralTerminal

/// Rules the agent asks the person to allow (Figma AL1 to AL5): which lines of a reply and the screen hold them, what
/// each lets the agent do, and adding them to a settings file without touching anything else in it.
final class AllowRulesTests: XCTestCase {
    private func rule(_ text: String) throws -> AllowRule { try XCTUnwrap(AllowRule(text)) }

    // MARK: In a reply

    func testTheRulesOfABlockedReplyAreFound() {
        let reply = """
        I was blocked from editing the allowlist. Add these to `allow` in /Users/me/ops/.claude/settings.json:

        ```json
        "Bash(gh pr checks *)",
        "Bash(gh pr comment *)",
        "Bash(gh pr close *)",
        ```
        """
        XCTAssertEqual(AllowRules.rules(inReply: reply).map(\.text),
                       ["Bash(gh pr checks *)", "Bash(gh pr comment *)", "Bash(gh pr close *)"])
        XCTAssertEqual(AllowRules.namedFile(inReply: reply), "/Users/me/ops/.claude/settings.json")
    }

    func testListItemsArraysAndBareRulesCount() {
        let reply = """
        To let me work, allow:
        - `Bash(npm test)`
        * WebFetch(domain:docs.stripe.com)
        ["Read(./src/**)", "WebSearch"]
        """
        XCTAssertEqual(AllowRules.rules(inReply: reply).map(\.text),
                       ["Bash(npm test)", "WebFetch(domain:docs.stripe.com)", "Read(./src/**)", "WebSearch"])
    }

    func testProseAndRepliesAboutSomethingElseHoldNoRules() {
        XCTAssertEqual(AllowRules.rules(inReply: "Run Bash(npm test) to check.\n\"Bash(npm test)\""), [],
                       "no word about allowing or permissions")
        XCTAssertEqual(AllowRules.rules(inReply: "Allow me to explain: I used Read(x) and then Bash(ls)."), [],
                       "rules inside a sentence never count")
        XCTAssertEqual(AllowRules.rules(inReply: "Please allow:\nRead\nWebSearch"), [],
                       "a bare tool name needs quotes or backticks")
        XCTAssertEqual(AllowRules.rules(inReply: "allow\n\"Bash(x)\", and then something"), [])
        XCTAssertEqual(AllowRules.rules(inReply: "allow\n\"Hammer(nails)\""), [], "not a tool Claude Code has")
    }

    func testMCPToolsAreRules() {
        XCTAssertEqual(AllowRules.rules(inReply: "allow\n\"mcp__github__create_issue\"").map(\.tool),
                       ["mcp__github__create_issue"])
    }

    func testARuleIsFoundOnceThoughTheReplyRepeatsIt() {
        XCTAssertEqual(AllowRules.rules(inReply: "allow\n\"Bash(ls)\",\n- `Bash(ls)`").count, 1)
    }

    // MARK: On the screen

    func testAQuotedRuleRowIsFoundWithItsColumns() throws {
        let found = try XCTUnwrap(AllowRules.find(in: "    \"Bash(gh pr checks *)\",   "))
        XCTAssertEqual(found.rule.text, "Bash(gh pr checks *)")
        XCTAssertEqual(found.columns, 4..<26, "the quotes underline too, the comma and spaces don't")
    }

    func testRowsWithMoreThanOneRuleOrProseAreNotFound() {
        XCTAssertNil(AllowRules.find(in: "  \"Bash(a)\", \"Bash(b)\""))
        XCTAssertNil(AllowRules.find(in: "  I need Bash(gh pr close *) to go on"))
        XCTAssertNil(AllowRules.find(in: "❯ \"Bash(ls)\""), "the prompt")
    }

    // MARK: What a rule allows

    func testLookingCommandsOnlyRead() throws {
        for text in ["Bash(gh pr checks *)", "Bash(git log *)", "Bash(gh pr view:*)", "Bash(ls *)", "Bash(git status)",
                     "Read(./src/**)", "WebFetch(domain:docs.stripe.com)", "WebSearch"] {
            XCTAssertEqual(try rule(text).reach, .reads, text)
        }
    }

    func testCommandsThatChangeThingsSaySo() throws {
        for text in ["Bash(gh pr comment *)", "Bash(gh pr close *)", "Bash(npm run test:*)", "Bash(git push *)",
                     "Bash(git branch -d *)", "Edit(./src/**)", "mcp__github__create_issue"] {
            XCTAssertEqual(try rule(text).reach, .changes, text)
        }
    }

    func testRulesThatAllowAnythingAreBroad() throws {
        for text in ["Bash", "Bash(*)", "Bash(:*)", "Bash(rm *)", "Bash(sudo *)", "Bash(sh -c *)", "Bash(python3 *)",
                     "Bash(npx *)", "Bash(/bin/bash *)", "Bash(curl *)", "Bash(* *)", "Write", "Edit(**)",
                     "Write(//**)", "Read(~/**)", "WebFetch", "WebFetch(domain:*)"] {
            XCTAssertEqual(try rule(text).reach, .broad, text)
        }
        XCTAssertEqual(try rule("Bash(*)").meaning, "any command, no asking")
    }

    func testAWholeProgramIsBroad() throws {
        for text in ["Bash(git *)", "Bash(gh:*)", "Bash(npm *)", "Bash(cat *)", "Bash(find . *)", "Bash(docker run *)"] {
            XCTAssertEqual(try rule(text).reach, .broad, text)
        }
        XCTAssertEqual(try rule("Bash(git *)").meaning, "any git command")
        XCTAssertEqual(try rule("Bash(git status)").reach, .reads, "no wildcard: just that command")
    }

    func testRulesUnderDenyOrAskAreNeverOffered() {
        let reply = """
        Add this to your settings to allow PR work and block force pushes:
        {"permissions": {
          "allow": [
            "Bash(gh pr close *)"
          ],
          "deny": [
            "Bash(git push --force *)"
          ]
        }}
        """
        XCTAssertEqual(AllowRules.rules(inReply: reply).map(\.text), ["Bash(gh pr close *)"])
        XCTAssertEqual(AllowRules.rules(inReply: "allow these\n\"deny\": [\"Bash(rm -rf *)\"]\n\"Bash(ls)\""),
                       [try XCTUnwrap(AllowRule("Bash(ls)"))])
    }

    func testSettingsAndSecretFilesAreNeverOneClick() throws {
        for text in ["Edit(.claude/**)", "Write(.claude/settings.local.json)", "Edit(~/.zshrc)", "Write(.git/hooks/*)",
                     "Read(~/.ssh/**)", "Read(.env)", "Read(~/.aws/credentials)"] {
            XCTAssertEqual(try rule(text).reach, .broad, text)
        }
        XCTAssertEqual(try rule("Read(.env)").meaning, "reads keys or settings")
    }

    func testCommandsThatRunOthersNeverOnlyRead() throws {
        for text in ["Bash(kubectl exec * -- cat *)", "Bash(git -c core.pager=x log)", "Bash(gh * view)"] {
            XCTAssertNotEqual(try rule(text).reach, .reads, text)
        }
    }

    func testTheProjectFileWinsOverAPassingMentionOfHome() {
        XCTAssertEqual(AllowRules.namedFile(inReply: "I can't edit ~/.claude/settings.json; add these to .claude/settings.local.json"),
                       ".claude/settings.local.json")
        XCTAssertEqual(AllowRules.namedFile(inReply: "add to ~/.claude/settings.json"), "~/.claude/settings.json")
    }

    func testARuleWithHiddenCharactersIsRefused() {
        XCTAssertNil(AllowRule("Bash(gh pr view\u{200B} *)"), "a zero-width space")
        XCTAssertNil(AllowRule("Bash(gh pr \u{202E}weiv *)"), "a right-to-left override")
        XCTAssertEqual(AllowRules.rules(inReply: "allow\n\"Bash(ls\u{2066} *)\""), [])
    }

    // MARK: The settings file

    func testRulesGoAtTheEndOfAnExistingListInTheFilesStyle() throws {
        let file = """
        {
            "model": "opus",
            "permissions": {
                "allow": [
                    "Bash(git status)"
                ],
                "deny": []
            }
        }

        """
        let out = try AllowRules.adding([rule("Bash(gh pr close *)"), rule("Bash(git status)")], to: Data(file.utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), """
        {
            "model": "opus",
            "permissions": {
                "allow": [
                    "Bash(git status)",
                    "Bash(gh pr close *)"
                ],
                "deny": []
            }
        }

        """, "four spaces kept, a rule already there not added twice, nothing else moved")
    }

    func testAOneLineListStaysOnOneLine() throws {
        let file = #"{"permissions": {"allow": ["Bash(ls)"]}}"#
        let out = try AllowRules.adding([rule("WebSearch")], to: Data(file.utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), #"{"permissions": {"allow": ["Bash(ls)", "WebSearch"]}}"#)
    }

    func testAnEmptyListOpensUp() throws {
        let file = "{\n  \"permissions\": {\n    \"allow\": []\n  }\n}\n"
        let out = try AllowRules.adding([rule("Bash(ls)")], to: Data(file.utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self),
                       "{\n  \"permissions\": {\n    \"allow\": [\n      \"Bash(ls)\"\n    ]\n  }\n}\n")
    }

    func testPermissionsWithoutAllowGetsTheList() throws {
        let file = "{\n  \"permissions\": {\n    \"deny\": [\"Read(./.env)\"]\n  }\n}\n"
        let out = try AllowRules.adding([rule("Bash(ls)")], to: Data(file.utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), """
        {
          "permissions": {
            "allow": [
              "Bash(ls)"
            ],
            "deny": ["Read(./.env)"]
          }
        }

        """)
    }

    func testAFileWithoutPermissionsGetsThem() throws {
        let file = "{\n  \"model\": \"opus\"\n}\n"
        let out = try AllowRules.adding([rule("Bash(ls)")], to: Data(file.utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), """
        {
          "permissions": {
            "allow": [
              "Bash(ls)"
            ]
          },
          "model": "opus"
        }

        """)
        let empty = try AllowRules.adding([rule("Bash(ls)")], to: Data("{}".utf8))
        XCTAssertEqual(try AllowRules.allowed(in: empty), ["Bash(ls)"])
    }

    func testNoFileMakesANewOne() throws {
        let out = try AllowRules.adding([rule("Bash(ls)"), rule("WebSearch")], to: Data())
        XCTAssertEqual(try AllowRules.allowed(in: out), ["Bash(ls)", "WebSearch"])
    }

    func testAFileCoralCantReadIsNeverWritten() throws {
        XCTAssertThrowsError(try AllowRules.adding([rule("Bash(ls)")], to: Data("{ // a comment\n}".utf8)))
        XCTAssertThrowsError(try AllowRules.adding([rule("Bash(ls)")], to: Data("[1, 2]".utf8)))
        XCTAssertThrowsError(try AllowRules.adding([rule("Bash(ls)")], to: Data(#"{"permissions": []}"#.utf8)))
        XCTAssertThrowsError(try AllowRules.adding([rule("Bash(ls)")],
                                                   to: Data(#"{"permissions": {"allow": "Bash(ls)"}}"#.utf8)))
    }

    func testQuotesAndBackslashesInARuleAreEscaped() throws {
        let out = try AllowRules.adding([rule(#"Bash(echo "a\b")"#)], to: Data("{}".utf8))
        XCTAssertEqual(try AllowRules.allowed(in: out), [#"Bash(echo "a\b")"#])
    }

    func testUndoTakesOutOnlyItsRules() throws {
        let file = """
        {
          "permissions": {
            "allow": [
              "Bash(git status)",
              "Bash(gh pr checks *)",
              "Bash(gh pr close *)"
            ]
          }
        }
        """
        let out = try AllowRules.removing([rule("Bash(gh pr checks *)"), rule("Bash(gh pr close *)")],
                                          from: Data(file.utf8))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), """
        {
          "permissions": {
            "allow": [
              "Bash(git status)"
            ]
          }
        }
        """)
    }

    func testUndoOfTheFirstAndOfEveryRule() throws {
        let file = #"{"permissions": {"allow": ["Bash(a)", "Bash(b)"]}}"#
        XCTAssertEqual(String(decoding: try AllowRules.removing([rule("Bash(a)")], from: Data(file.utf8)), as: UTF8.self),
                       #"{"permissions": {"allow": ["Bash(b)"]}}"#)
        XCTAssertEqual(String(decoding: try AllowRules.removing([rule("Bash(a)"), rule("Bash(b)")], from: Data(file.utf8)),
                              as: UTF8.self),
                       #"{"permissions": {"allow": []}}"#)
    }

    func testAddThenUndoGivesBackTheSameBytes() throws {
        let file = Data("{\n\t\"permissions\": {\n\t\t\"allow\": [\n\t\t\t\"Read(./x)\"\n\t\t]\n\t}\n}\n".utf8)
        let rules = [try rule("Bash(gh pr close *)"), try rule("WebSearch")]
        let added = try AllowRules.adding(rules, to: file)
        XCTAssertTrue(String(decoding: added, as: UTF8.self).contains("\t\t\t\"WebSearch\""), "tabs kept")
        XCTAssertEqual(try AllowRules.removing(rules, from: added), file)
    }
}

/// Which settings file an allow writes, and how it treats the file on disk (AL2).
final class AllowFileTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("allow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testTheNamedProjectFileIsUsed() {
        let target = AllowTarget.resolve(named: "/Users/me/ops/.claude/settings.json", folder: "/Users/me/ops",
                                         home: "/Users/me")
        XCTAssertEqual(target, AllowTarget(path: "/Users/me/ops/.claude/settings.json", scope: "ops",
                                           shown: ".claude/settings.json"))
        XCTAssertEqual(AllowTarget.resolve(named: ".claude/settings.json", folder: "/Users/me/ops", home: "/Users/me").path,
                       "/Users/me/ops/.claude/settings.json")
    }

    func testTheHomeFileAppliesToAllProjects() {
        let target = AllowTarget.resolve(named: "~/.claude/settings.json", folder: "/Users/me/ops", home: "/Users/me")
        XCTAssertEqual(target.path, "/Users/me/.claude/settings.json")
        XCTAssertEqual(target.scope, "all projects")
    }

    func testAnyOtherFileFallsBackToTheProjectsLocalOne() {
        let local = "/Users/me/ops/.claude/settings.local.json"
        for named in [nil, "/etc/.claude/settings.json", "../other/.claude/settings.json", "/Users/me/ops/x.json",
                      "/Users/me/.claude/settings.local.json", "/Users/me/ops/sub/.claude/settings.json"] {
            XCTAssertEqual(AllowTarget.resolve(named: named, folder: "/Users/me/ops", home: "/Users/me").path, local,
                           String(describing: named))
        }
    }

    func testAMissingFolderAndFileAreMade() throws {
        let path = dir.appendingPathComponent(".claude/settings.local.json").path
        let added = try AllowFile.add([XCTUnwrap(AllowRule("Bash(ls)"))], to: path)
        XCTAssertEqual(added.map(\.text), ["Bash(ls)"])
        XCTAssertEqual(try AllowRules.allowed(in: Data(contentsOf: URL(fileURLWithPath: path))), ["Bash(ls)"])
    }

    func testPermissionsAreKeptAndUndoRestoresTheBytes() throws {
        let claude = dir.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let file = claude.appendingPathComponent("settings.json")
        let original = Data("{\n  \"model\": \"opus\"\n}\n".utf8)
        try original.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let rule = try XCTUnwrap(AllowRule("Bash(gh pr close *)"))
        let added = try AllowFile.add([rule], to: file.path)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try AllowFile.remove(added, from: file.path)
        XCTAssertEqual(try AllowRules.allowed(in: Data(contentsOf: file)), [])
    }

    func testALinkIsNeverWrittenThrough() throws {
        let claude = dir.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let elsewhere = dir.appendingPathComponent("elsewhere.json")
        try Data("{}".utf8).write(to: elsewhere)
        let file = claude.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        let rule = try XCTUnwrap(AllowRule("Bash(ls)"))
        XCTAssertThrowsError(try AllowFile.add([rule], to: file.path)) { XCTAssertEqual($0 as? AllowFile.Problem, .link) }
        XCTAssertEqual(try Data(contentsOf: elsewhere), Data("{}".utf8))

        let linkedFolder = dir.appendingPathComponent("p2")
        try FileManager.default.createDirectory(at: linkedFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedFolder.appendingPathComponent(".claude"),
                                                   withDestinationURL: claude)
        XCTAssertThrowsError(try AllowFile.add([rule], to: linkedFolder.appendingPathComponent(".claude/settings.local.json").path)) {
            XCTAssertEqual($0 as? AllowFile.Problem, .link)
        }
    }

    func testAFileCoralCantReadIsLeftAlone() throws {
        let claude = dir.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let file = claude.appendingPathComponent("settings.json")
        let original = Data("{ \"a\": 1, // note\n }".utf8)
        try original.write(to: file)
        XCTAssertThrowsError(try AllowFile.add([XCTUnwrap(AllowRule("Bash(ls)"))], to: file.path)) {
            XCTAssertEqual($0 as? AllowFile.Problem, .unreadable)
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}
