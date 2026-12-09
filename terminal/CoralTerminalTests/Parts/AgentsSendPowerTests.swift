import CoralKit
import CoralParts
import Darwin
import GRDB
import XCTest
@testable import CoralTerminal

/// I3 stage 1: `agents: ["send"]` and `while: "open"` in `mod.json`, what the card says for them, the broker's checks
/// and log for a send, and the ids Coral keeps for its own mods. Nothing here reads the person's own files.
@MainActor
final class AgentsSendPowerTests: XCTestCase {
    private var root: String!
    private var project: String!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!

    override func setUp() async throws {
        continueAfterFailure = false
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AgentsSend-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: base + "/project", withIntermediateDirectories: true)
        root = RealPath.of(base)!
        project = root + "/project"
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        broker.searchPath = { ["/usr/bin", "/bin"] }
        let projects = [project!]
        broker.projectFolders = { projects }
        broker.home = root
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func manifest(_ powers: String, id: String = "sender") throws -> PartManifest {
        let json = #"{ "id": "\#(id)", "name": "Sender", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { \#(powers) } }"#
        return try PartManifest.read(Data(json.utf8))
    }

    // MARK: The manifest

    func testAgentsSendIsAKnownPowerAndAnUnknownOneIsAnError() throws {
        XCTAssertTrue(try manifest(#""agents": ["send"]"#).issues().isEmpty)
        XCTAssertTrue(try manifest(#""agents": ["type"]"#).issues().contains { $0.message.contains("not something a mod can do with agents") })
    }

    func testWhileOpenIsReadStrictlyAndOnlyForADataCommand() throws {
        let open = try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "every": "20s", "while": "open" }]"#)
        XCTAssertEqual(open.powers.runs.first?.whileOpen, true)
        XCTAssertTrue(open.issues().isEmpty)
        // Any other word is refused when it is read.
        XCTAssertThrowsError(try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "every": "20s", "while": "always" }]"#))
        XCTAssertThrowsError(try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "every": "20s", "while": true }]"#))
        // A command that doesn't repeat, a job, or one for every project can't run while open.
        let noEvery = try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "while": "open" }]"#)
        XCTAssertTrue(noEvery.issues().contains { $0.message.contains("while \"open\"") })
        let granted = try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "every": "20s", "while": "open", "scope": "granted" }]"#)
        XCTAssertTrue(granted.issues().contains { $0.message.contains("scope \"granted\" doesn't go with it") })
    }

    func testWhileOpenChangesThePowersHashSoAddingItAsksAgain() throws {
        let before = try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "every": "20s" }]"#)
        let after = try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "every": "20s", "while": "open" }]"#)
        let programs = ["gh": "/opt/homebrew/bin/gh"]
        XCTAssertNotEqual(ModGrant.hash(of: before, programs: programs), ModGrant.hash(of: after, programs: programs))
        XCTAssertNotEqual(ModGrant.powerKeys(of: before.powers, programs: programs), ModGrant.powerKeys(of: after.powers, programs: programs))
        // A manifest from before encodes as it did: its hash didn't move.
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(before.powers), encoding: .utf8))
        XCTAssertFalse(encoded.contains("while"))
    }

    // MARK: The card

    func testTheCardSaysEachSendWaitsForAYesAndWhenItRuns() throws {
        let m = try manifest(#""runs": [{ "argv": ["gh", "pr", "list"], "every": "20s", "while": "open" }], "agents": ["send"]"#)
        let rows = ModConsentText.rows(m, programs: ["gh": "/opt/homebrew/bin/gh"])
        let send = try XCTUnwrap(rows.first { $0.id == "agents\u{0}send" })
        XCTAssertEqual(send.text, "Send text to your agents, after you say yes each time")
        XCTAssertEqual(rows.first?.detail?.hasPrefix("runs while this project is open, then every 20 s"), true)
        // An agent can do what the person can: the card never says it can't use the internet.
        XCTAssertEqual(ModConsentText.cannot(m.powers), ["Run anything else"])
        // The consent key is the one the yes stores.
        XCTAssertTrue(ModGrant.powerKeys(of: m.powers, programs: [:]).contains("agents\u{0}send"))
    }

    // MARK: The broker

    func testASendNeedsThePowerAndAYesForTheseExactPowers() throws {
        let without = try manifest(#""opens": ["links"]"#)
        _ = broker.grant(without, project: project, programs: [:])
        guard case .failure(let refusal) = broker.checkSend(without, project: project, summary: "offer to tab 1") else {
            return XCTFail("a mod without agents send was let through")
        }
        XCTAssertTrue(refusal.counts, "asking for a power it doesn't have counts toward the pause")

        let sender = try manifest(#""agents": ["send"]"#)
        guard case .failure(let noYes) = broker.checkSend(sender, project: project, summary: "offer") else {
            return XCTFail("no yes yet, and it was let through")
        }
        XCTAssertFalse(noYes.counts)
        XCTAssertNoThrow(try broker.grant(sender, project: project, programs: [:]).get())
        XCTAssertNoThrow(try broker.checkSend(sender, project: project, summary: "offer").get())

        // A new version with more powers no longer holds the yes.
        let more = try manifest(#""agents": ["send", "start"]"#)
        if case .success = broker.checkSend(more, project: project, summary: "offer") { XCTFail("the yes was for fewer powers") }
        XCTAssertEqual(store.uses(mod: "sender", limit: 10).first?.power, "agents.send")
    }

    func testThreeSendsOutsideItsPowersPauseTheMod() throws {
        let m = try manifest(#""opens": ["links"]"#)
        XCTAssertNoThrow(try broker.grant(m, project: project, programs: [:]).get())
        for i in 0..<3 { _ = broker.checkSend(m, project: project, summary: "offer \(i)") }
        XCTAssertTrue(broker.paused.contains("sender"))
    }

    func testTheLogKeepsTheStepAndTheLengthNeverTheText() throws {
        broker.noteSend("github", .asked, summary: "ask in tab · Claude Code", bytes: 6_100)
        broker.noteSend("github", .sent, summary: "sent to Claude Code", bytes: 6_100)
        let uses = store.uses(mod: "github", limit: 10)
        XCTAssertEqual(uses.map(\.outcome), [.sent, .asked])
        XCTAssertEqual(uses.first?.bytes, 6_100)
        XCTAssertEqual(uses.first?.power, "agents.send")
    }

    // MARK: Coral's own ids

    func testAFolderNamedForCoralsOwnModNeverLoads() throws {
        let folder = ConfigFolder(url: URL(fileURLWithPath: root).appendingPathComponent("Config", isDirectory: true))
        for id in ["github", "coral"] {
            let mod = folder.url.appendingPathComponent("mods/\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: mod, withIntermediateDirectories: true)
            let json = #"{ "id": "\#(id)", "name": "Totally GitHub", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            try json.write(to: mod.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
            try "export function view() { return null }".write(to: mod.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try PartFiles.read(id, in: folder)) { error in
                XCTAssertTrue("\(error)".contains("a mod Coral ships"), "\(error)")
            }
        }
    }

    // MARK: The review round (B1, items 5, 8)

    func testAnAskCoralRaisesNeverCarriesAYesOverFromAnotherProject() async throws {
        let other = root + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        let m = try manifest(#""agents": ["send"]"#, id: "github")
        XCTAssertNoThrow(try broker.grant(m, project: project, programs: [:]).get())
        let consent = ModConsent(broker: broker)
        consent.currentManifest = { _ in m }
        consent.shown(m, project: other, carryOver: false)
        for _ in 0..<200 where consent.gate(mod: "github", project: other) != .asking { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(broker.validGrant(m, project: RealPath.of(other)!), "no yes from core-api reached it")
        XCTAssertNotEqual(consent.gate(mod: "github", project: other), .open)

        // The platform's own path (a copy shown there) still carries it over, as before.
        let third = root + "/third"
        try FileManager.default.createDirectory(atPath: third, withIntermediateDirectories: true)
        consent.shown(m, project: third)
        for _ in 0..<200 where broker.validGrant(m, project: RealPath.of(third)!) == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(broker.validGrant(m, project: RealPath.of(third)!))
    }

    func testACommunityModCantBeNamedOrAuthoredGitHubOrCoral() throws {
        let folder = ConfigFolder(url: URL(fileURLWithPath: root).appendingPathComponent("Config2", isDirectory: true))
        for (id, extra) in [("git-hub", #""name": "GitHub""#), ("lookalike", #""name": "Gіthub""#),
                            ("byline", #""name": "PR marks", "author": { "name": "GitHub" }"#)] {
            let mod = folder.url.appendingPathComponent("mods/\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: mod, withIntermediateDirectories: true)
            try #"{ "id": "\#(id)", \#(extra), "kind": "mod", "version": "1.0.0", "api": 1 }"#
                .write(to: mod.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
            try "export function view() { return null }".write(to: mod.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try PartFiles.read(id, in: folder)) { XCTAssertTrue("\($0)".contains("GitHub or Coral"), "\($0)") }
        }
    }

    func testTheCardSaysWhoseModItIsFromWhereItWasRead() throws {
        let github = try manifest(#""agents": ["send"]"#, id: "github")
        var own = ModConsentAsk(manifest: github, project: project, programs: [:], fresh: [])
        own.bundled = true
        XCTAssertTrue(ModConsentText.line(own).hasPrefix("Made by Coral."))
        // The id alone proves nothing: only where it was read from.
        XCTAssertTrue(ModConsentText.line(ModConsentAsk(manifest: github, project: project, programs: [:], fresh: [])).hasPrefix("Community mod."))
        // The card's own path asks the manager.
        let consent = ModConsent(broker: broker)
        consent.isBundled = { $0 == "github" }
        XCTAssertTrue(consent.isBundled("github"))
        XCTAssertEqual(ModConsentSample.ask("github", project: project).map { ModConsentText.line($0).hasPrefix("Made by Coral.") }, true)
    }

    func testWhatAnOldFolderNamedGitHubWasGivenIsWipedOnce() throws {
        let queue = try DatabaseQueue()
        try TerminalDatabase.migrator.migrate(queue, upTo: "mod_sends")
        try queue.write { db in
            for mod in ["github", "coral", "sentry"] {
                try db.execute(sql: "INSERT INTO mod_consent (mod, power) VALUES (?, ?)", arguments: [mod, "agents\u{0}send"])
                try db.execute(sql: "INSERT INTO mod_denied (mod, project) VALUES (?, '/p')", arguments: [mod])
                try db.execute(sql: "INSERT INTO mod_store (mod, copy, key, value, updated) VALUES (?, '_', 'k', 'v', 0)", arguments: [mod])
                try db.execute(sql: "INSERT INTO mod_send_key (mod, key, answer, time) VALUES (?, 'k', 'no', 0)", arguments: [mod])
            }
        }
        try TerminalDatabase.migrator.migrate(queue)
        try queue.read { db in
            for table in ["mod_consent", "mod_denied", "mod_store", "mod_send_key"] {
                XCTAssertEqual(try String.fetchAll(db, sql: "SELECT mod FROM \(table)"), ["sentry"], table)
            }
        }
    }

    func testCoralsOwnMarkWinsAndEveryMarkSaysWhoseItIs() {
        let marks = TabMarks()
        let failing = ModMarks.Mark(state: .failing, label: "#1", tip: "x")
        marks.set(["t1": failing], mod: "aaa-fake", project: "p1", name: "Fake")
        marks.set(["t1": failing], mod: "github", project: "p1", name: "GitHub", bundled: true)
        XCTAssertEqual(marks.mark(for: "t1")?.mod, "github")
        XCTAssertEqual(marks.mark(for: "t1", mod: "aaa-fake")?.name, "Fake")
        var opened: [String] = []
        marks.opener = { opened.append($0.mod) }
        marks.open("t1", mod: "aaa-fake")
        XCTAssertEqual(opened, ["aaa-fake"], "an ask's PR link opens its own mod's mark")
    }
}
