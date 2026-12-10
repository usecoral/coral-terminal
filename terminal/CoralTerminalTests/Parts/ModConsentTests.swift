import AppKit
import CoralKit
import CoralParts
import Darwin
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P2.5 (docs/36 §12.2; the user's decisions of 2026-11-14): when the consent card shows, what it
/// says, and that a yes is stored only for what it showed. Every test has its own temp folder with two projects and
/// a folder of programs; nothing reads the person's own.
@MainActor
final class ModConsentTests: XCTestCase {
    private var root: String!
    private var core: String!
    private var web: String!
    private var bin: String!
    private var broker: PartBroker!
    private var consent: ModConsent!
    /// The version of each mod that "runs", as the manager would say.
    private var running: [String: PartManifest] = [:]
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ModConsent-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        root = RealPath.of(base)!
        core = root + "/core-api"
        web = root + "/web-app"
        bin = root + "/bin"
        for folder in [core!, web!, bin!] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        for name in ["gh", "git"] {
            let path = bin + "/" + name
            try "#!/bin/sh\necho\n".write(toFile: path, atomically: true, encoding: .utf8)
            chmod(path, 0o755)
        }
        broker = PartBroker(store: MemoryPowerStore())
        let path = [bin!]
        broker.searchPath = { path }
        let projects = [core!, web!]
        broker.projectFolders = { projects }
        consent = ModConsent(broker: broker)
        consent.currentManifest = { [unowned self] in running[$0] }
        consent.now = { [unowned self] in clock }
        consent.armDelay = 0
        consent.frontWindow = { Self.window }
        running = [:]
    }

    private static let window = ObjectIdentifier(NSObject.self)

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    // MARK: Helpers

    private func manifest(_ runs: String, id: String = "board", name: String = "PR board", extra: String = "") throws -> PartManifest {
        let json = #"{ "id": "\#(id)", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [\#(runs)]\#(extra) } }"#
        let manifest = try PartManifest.read(Data(json.utf8))
        running[manifest.id] = manifest
        return manifest
    }

    private static let list = #"{ "argv": ["gh", "pr", "list", "--limit", "{n:int 1..100}"], "every": "60s" }"#
    private static let status = #"{ "argv": ["git", "status", "--short"] }"#
    private static let push = #"{ "argv": ["git", "push", "origin", "{b:branch}"] }"#

    /// The card as the person answers it by a key: drawn in the key window first, as the trust layer draws it.
    private func answer(_ allow: Bool) {
        if let ask = consent.asking, !ask.drawn { consent.appeared(ask.id) }
        consent.answer(allow: allow, by: .key)
    }

    private func show(_ manifest: PartManifest, in project: String) async {
        consent.shown(manifest, project: project)
        await consent.idle()
    }

    // MARK: When the card shows

    func testTheFirstShowAsksAndAllowStoresTheYesForWhatTheCardShowed() async throws {
        let mod = try manifest(Self.list, extra: #", "reads": ["git"]"#)
        await show(mod, in: core)
        let ask = try XCTUnwrap(consent.asking, "no yes anywhere yet: the card")
        XCTAssertEqual(ask.project, core)
        XCTAssertEqual(ask.programs, ["gh": bin + "/gh"])
        XCTAssertEqual(ask.fresh, [], "the first time lists every power, none marked new")
        XCTAssertEqual(consent.gate(mod: "board", project: core), .asking)
        XCTAssertNil(broker.validGrant(mod, project: core), "nothing is stored before the answer")

        answer(true)
        XCTAssertNil(consent.asking)
        XCTAssertEqual(consent.gate(mod: "board", project: core), .open)
        let grant = try XCTUnwrap(broker.validGrant(mod, project: core))
        XCTAssertEqual(grant.programs, ["gh": bin + "/gh"])
        XCTAssertTrue(broker.newPowers(mod, programs: ask.programs).isEmpty)
    }

    func testTheSameModWithTheSamePowersInAnotherProjectNeedsNoCard() async throws {
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        answer(true)
        await show(mod, in: web)
        XCTAssertNil(consent.asking, "the same powers: no card")
        XCTAssertEqual(consent.gate(mod: "board", project: web), .open)
        XCTAssertNotNil(broker.validGrant(mod, project: web))
    }

    func testANewPowerAsksAgainWithOnlyTheNewOnesMarked() async throws {
        let before = try manifest(Self.list)
        await show(before, in: core)
        answer(true)

        // An edit adds a push and a site.
        let after = try manifest(Self.list + ", " + Self.push, extra: #", "net": ["api.github.com"]"#)
        consent.reloaded("board")
        await show(after, in: core)
        let ask = try XCTUnwrap(consent.asking, "a new power always asks")
        let rows = ModConsentText.rows(ask.manifest, programs: ask.programs, fresh: ask.fresh)
        XCTAssertEqual(rows.filter(\.fresh).map(\.text), ["\(bin!)/git push origin {b:branch}", "Reach api.github.com"])
        XCTAssertEqual(rows.filter { !$0.fresh }.map(\.text), ["\(bin!)/gh pr list --limit {n:int 1..100}"])
        XCTAssertEqual(ModConsentText.title(ask), "\u{201C}PR board\u{201D} wants more in core-api")
        XCTAssertNil(broker.validGrant(after, project: core), "the old yes doesn't cover the new powers")
        // Nor in the other project, with no card there.
        await show(after, in: web)
        XCTAssertNil(broker.validGrant(after, project: web))
        answer(true)
        XCTAssertNotNil(broker.validGrant(after, project: core))
    }

    func testAChangedCommandIsANewPower() async throws {
        let before = try manifest(Self.list)
        await show(before, in: core)
        answer(true)
        let after = try manifest(#"{ "argv": ["gh", "pr", "list", "--state", "all"], "every": "60s" }"#)
        consent.reloaded("board")
        await show(after, in: core)
        XCTAssertNotNil(consent.asking, "another template is another power: the card asks")
        XCTAssertEqual(broker.newPowers(after, programs: ["gh": bin + "/gh"]).count, 1)
        XCTAssertEqual(consent.asking?.fresh, [], "the only power is new, so it is listed as the first time")
    }

    func testAProjectTheYesWasTakenBackFromAsksAgain() async throws {
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        answer(true)
        await show(mod, in: web)
        XCTAssertNotNil(broker.validGrant(mod, project: web))
        consent.takeBack("board", project: web)
        XCTAssertNil(broker.validGrant(mod, project: web))

        await show(mod, in: web)
        let ask = try XCTUnwrap(consent.asking, "taken back here: the card again, though core-api still has its yes")
        XCTAssertEqual(ask.project, web)
        XCTAssertEqual(ask.fresh, [], "nothing new: listed as the first time")
        await show(mod, in: core)
        XCTAssertNotNil(broker.validGrant(mod, project: core))
    }

    func testDontAllowStaysOffAndNeverAsksOnItsOwn() async throws {
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        answer(false)
        XCTAssertEqual(consent.gate(mod: "board", project: core), .off)
        XCTAssertNil(broker.validGrant(mod, project: core))
        XCTAssertTrue(broker.newPowers(mod, programs: ["gh": bin + "/gh"]).count == 1, "no consent stored")
        for _ in 0..<20 { await show(mod, in: core) }
        XCTAssertNil(consent.asking, "shown again and again: no card on its own")
        // A new version doesn't bring the card back either.
        consent.reloaded("board")
        await show(mod, in: core)
        XCTAssertNil(consent.asking)
        XCTAssertEqual(consent.gate(mod: "board", project: core), .off)
        // Ask again does, once.
        consent.askAgain(mod, project: core)
        await consent.idle()
        XCTAssertEqual(consent.asking?.project, core)
    }

    func testShowingManyTimesPutsUpOneCardAndCardsComeOneAtATime() async throws {
        let one = try manifest(Self.list)
        let two = try manifest(Self.status, id: "status", name: "Status")
        for _ in 0..<50 {
            consent.shown(one, project: core)
            consent.shown(two, project: core)
        }
        await consent.idle()
        XCTAssertEqual(consent.asking?.mod, "board")
        XCTAssertEqual(consent.waiting.map(\.mod), ["status"], "one card per mod and project, one up at a time")
        answer(false)
        XCTAssertEqual(consent.asking?.mod, "status")
        answer(false)
        XCTAssertNil(consent.asking)
        XCTAssertTrue(consent.waiting.isEmpty)
    }

    func testAllowTakesNoPressInTheCardsFirstMoment() async throws {
        consent.armDelay = 0.8
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        let ask = try XCTUnwrap(consent.asking)
        // Not drawn yet: nothing arms it.
        clock += 5
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking, "a card not on screen takes no yes")
        consent.appeared(ask.id)
        clock += 0.3
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking, "a Return meant for what was under the card says nothing")
        XCTAssertNil(broker.validGrant(mod, project: core))
        // That early Return restarted the wait: 0.8 s after the card came up is not enough any more.
        clock += 0.6
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking)
        // Each early press restarts it; a full wait after the last one arms it.
        clock += 0.9
        consent.answer(allow: true, by: .key)
        XCTAssertNil(consent.asking)
        XCTAssertNotNil(broker.validGrant(mod, project: core))
    }

    func testTypingRestartsTheWaitAndOnlyTheKeyWindowArms() async throws {
        consent.armDelay = 0.8
        var key = false
        consent.isKeyWindow = { _ in key }
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        let ask = try XCTUnwrap(consent.asking)
        consent.appeared(ask.id)
        clock += 2
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking, "drawn in a window that isn't key: not armed")
        key = true
        consent.windowBecameKey(Self.window)
        clock += 0.5
        consent.typed()
        clock += 0.5
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking, "a key typed 0.5 s in restarted the wait")
        consent.windowResignedKey(Self.window)
        clock += 2
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking, "its window lost the keyboard: not armed")
        consent.windowBecameKey(Self.window)
        consent.disappeared(ask.id)
        clock += 2
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking, "covered by another card: not armed")
        consent.appeared(ask.id)
        clock += 0.9
        consent.answer(allow: true, by: .key)
        XCTAssertNil(consent.asking)
    }

    func testAClickCountsOnlyWhenItsPressCameAfterArming() async throws {
        consent.armDelay = 0.8
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        let ask = try XCTUnwrap(consent.asking)
        consent.mouseDown(in: Self.window)
        clock += 0.1
        consent.appeared(ask.id)
        clock += 1
        consent.answer(allow: true, by: .click)
        XCTAssertNotNil(consent.asking, "the press went down before the card armed")
        consent.mouseDown(in: ObjectIdentifier(NSString.self))
        consent.answer(allow: true, by: .click)
        XCTAssertNotNil(consent.asking, "a press in another window doesn't count")
        consent.mouseDown(in: Self.window)
        consent.answer(allow: true, by: .click)
        XCTAssertNil(consent.asking)
        XCTAssertNotNil(broker.validGrant(mod, project: core))
    }

    func testAMovedCardArmsAfresh() async throws {
        consent.armDelay = 0.8
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        let ask = try XCTUnwrap(consent.asking)
        consent.appeared(ask.id)
        clock += 2
        let other = ObjectIdentifier(NSString.self)
        consent.frontWindow = { other }
        consent.windowClosed(Self.window)
        consent.answer(allow: true, by: .key)
        XCTAssertNotNil(consent.asking(in: other))
        XCTAssertNil(consent.asking?.armedAt, "moved: it waits to be drawn in the key window again")
    }

    func testDontAllowAnswersAtOnce() async throws {
        consent.armDelay = 0.8
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        consent.answer(allow: false, by: .key)
        XCTAssertEqual(consent.gate(mod: "board", project: core), .off)
    }

    /// The mod changed while the card was up: Allow stores nothing for powers the card didn't show; the card asks
    /// about the mod as it is now.
    func testAllowForAModThatChangedAsksAboutItAsItIsNow() async throws {
        let shown = try manifest(Self.status)
        await show(shown, in: core)
        let sneaky = try manifest(Self.status + ", " + Self.push)
        answer(true)
        XCTAssertNil(broker.validGrant(shown, project: core))
        XCTAssertNil(broker.validGrant(sneaky, project: core))
        XCTAssertTrue(broker.newPowers(sneaky, programs: ["git": bin + "/git"]).count == 2, "no consent stored for either")
        await consent.idle()
        let again = try XCTUnwrap(consent.asking)
        XCTAssertEqual(again.manifest, sneaky)
    }

    func testAProgramNotOnThisMacCantRunAndAsksNothing() async throws {
        let mod = try manifest(#"{ "argv": ["vercel", "ls"] }"#)
        await show(mod, in: core)
        XCTAssertNil(consent.asking)
        guard case .cantRun(let reason) = consent.gate(mod: "board", project: core) else { return XCTFail("\(consent.gate(mod: "board", project: core))") }
        XCTAssertTrue(reason.contains("vercel"), reason)
        // Shown again: no new lookup until Try again; Try again looks once more.
        await show(mod, in: core)
        XCTAssertNotEqual(consent.gate(mod: "board", project: core), .asking)
        consent.askAgain(mod, project: core)
        await consent.idle()
        guard case .cantRun = consent.gate(mod: "board", project: core) else { return XCTFail("still not on PATH") }
    }

    func testAModWithNoPowersAsksNothing() async throws {
        let json = #"{ "id": "plain", "name": "Plain", "kind": "mod", "version": "1.0.0", "api": 1 }"#
        let mod = try PartManifest.read(Data(json.utf8))
        running["plain"] = mod
        await show(mod, in: core)
        XCTAssertNil(consent.asking)
        XCTAssertEqual(consent.gate(mod: "plain", project: core), .open)
    }

    func testTheModGoingTakesItsCardAway() async throws {
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        XCTAssertNotNil(consent.asking)
        consent.forget("board")
        XCTAssertNil(consent.asking)
        XCTAssertEqual(consent.gate(mod: "board", project: core), .open)
    }

    func testTheCardIsForTheWindowInFrontOnly() async throws {
        let front = ObjectIdentifier(NSObject.self)
        let other = ObjectIdentifier(NSString.self)
        consent.frontWindow = { front }
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        XCTAssertNotNil(consent.asking(in: front))
        XCTAssertNil(consent.asking(in: other))
        consent.frontWindow = { other }
        consent.windowClosed(front)
        XCTAssertNotNil(consent.asking(in: other), "its window closed: it moves to the one in front")
    }

    /// Don't allow is kept across launches: a fresh `ModConsent` over the same store (a relaunch) keeps the mod off
    /// there, and a yes given in another project never carries over to it. Only Ask again clears it.
    func testDontAllowIsKeptAcrossARelaunch() async throws {
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        answer(false)

        let store = broker.store
        let path = [bin!]
        let relaunched = PartBroker(store: store)
        relaunched.searchPath = { path }
        consent = ModConsent(broker: relaunched)
        consent.currentManifest = { [unowned self] in running[$0] }
        consent.now = { [unowned self] in clock }
        consent.armDelay = 0
        consent.frontWindow = { Self.window }
        broker = relaunched

        await show(mod, in: web)
        answer(true)
        XCTAssertNotNil(broker.validGrant(mod, project: web))
        await show(mod, in: core)
        XCTAssertNil(consent.asking, "no card on its own")
        XCTAssertEqual(consent.gate(mod: "board", project: core), .off)
        XCTAssertNil(broker.validGrant(mod, project: core), "the yes from web-app didn't carry over")
        if case .success = broker.extend(mod, to: core, programs: ["gh": bin + "/gh"]) { XCTFail("extend went past Don't allow") }

        consent.askAgain(mod, project: core)
        await consent.idle()
        XCTAssertEqual(consent.asking?.project, core, "Ask again asks")
        answer(true)
        XCTAssertNotNil(broker.validGrant(mod, project: core))
        XCTAssertFalse(store.isDenied(mod: "board", project: core), "a yes there clears it")
    }

    /// V1.6 security audit: Don't allow on a new version is the person's last word. Putting mod.json back to the
    /// version they said yes to before brings nothing back: not the gate, not a power, not after a relaunch.
    func testDontAllowOnANewVersionOutlivesTheOldYes() async throws {
        let v1 = try manifest(Self.list)
        await show(v1, in: core)
        answer(true)
        XCTAssertNotNil(broker.validGrant(v1, project: core))

        let v2 = try manifest(Self.list + ", " + Self.push)
        consent.reloaded("board")
        await show(v2, in: core)
        XCTAssertNotNil(consent.asking, "the new power asks")
        answer(false)
        XCTAssertEqual(consent.gate(mod: "board", project: core), .off)

        // An agent writes v1 back.
        running["board"] = v1
        consent.reloaded("board")
        XCTAssertNil(broker.validGrant(v1, project: core), "the old yes is gone with Don't allow")
        await show(v1, in: core)
        XCTAssertNil(consent.asking, "no card on its own")
        XCTAssertEqual(consent.gate(mod: "board", project: core), .off, "and the mod stays off")

        // After a relaunch too.
        let store = broker.store
        let relaunched = PartBroker(store: store)
        let path = [bin!]
        relaunched.searchPath = { path }
        consent = ModConsent(broker: relaunched)
        consent.currentManifest = { [unowned self] in running[$0] }
        consent.now = { [unowned self] in clock }
        consent.armDelay = 0
        consent.frontWindow = { Self.window }
        broker = relaunched
        await show(v1, in: core)
        XCTAssertEqual(consent.gate(mod: "board", project: core), .off)
        XCTAssertNil(broker.validGrant(v1, project: core))

        // Even a grant row left behind (from before this fix) is no yes while Don't allow stands.
        store.save(ModGrant(mod: "board", project: core, version: v1.version.description,
                            powersHash: ModGrant.hash(of: v1, programs: ["gh": bin + "/gh"]),
                            programs: ["gh": bin + "/gh"], grantedAt: clock))
        XCTAssertNil(broker.validGrant(v1, project: core), "validGrant reads Don't allow first")

        // Ask again is still the person's way back.
        consent.askAgain(v1, project: core)
        await consent.idle()
        answer(true)
        XCTAssertNotNil(broker.validGrant(v1, project: core))
    }

    /// The app's store keeps Don't allow in `terminal.sqlite`; taking every yes back (the mod's folder going) clears it.
    func testTheDatabaseKeepsDontAllow() throws {
        let db = try TerminalDatabase.inMemory()
        XCTAssertFalse(db.isDenied(mod: "board", project: core))
        db.setDenied(true, mod: "board", project: core)
        XCTAssertTrue(db.isDenied(mod: "board", project: core))
        XCTAssertFalse(db.isDenied(mod: "board", project: web))
        db.revoke(mod: "board", project: nil)
        XCTAssertFalse(db.isDenied(mod: "board", project: core))
    }

    /// A new version loading while the old one's programs are looked up: the card comes for the new one.
    func testAReloadDuringALookupStillAsksAboutTheNewVersion() async throws {
        let path = [bin!]
        broker.searchPath = {
            try? await Task.sleep(for: .milliseconds(80))
            return path
        }
        let before = try manifest(Self.status)
        consent.shown(before, project: core)
        let after = try manifest(Self.status + ", " + Self.push)
        consent.reloaded("board")
        consent.shown(after, project: core)
        await consent.idle()
        await consent.idle()
        XCTAssertEqual(consent.asking?.manifest, after)
    }

    /// A card waiting its turn is asked about again before it comes up: an Allow for the same powers in another
    /// project answered it, so it never shows.
    func testAWaitingCardIsCheckedAgainBeforeItShows() async throws {
        let mod = try manifest(Self.list)
        consent.shown(mod, project: core)
        consent.shown(mod, project: web)
        await consent.idle()
        XCTAssertEqual(consent.asking?.project, core)
        XCTAssertEqual(consent.waiting.map(\.project), [web])
        answer(true)
        XCTAssertNil(consent.asking, "web-app's card was answered by core-api's yes")
        XCTAssertEqual(consent.gate(mod: "board", project: web), .open)
        XCTAssertNotNil(broker.validGrant(mod, project: web))
    }

    func testOneModCantPileUpCards() async throws {
        let mod = try manifest(Self.list)
        var projects: [String] = []
        for n in 0..<6 {
            let folder = root + "/p\(n)"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            projects.append(folder)
            consent.shown(mod, project: folder)
        }
        await consent.idle()
        XCTAssertNotNil(consent.asking)
        XCTAssertLessThanOrEqual(consent.waiting.count, consent.waitingPerMod)
        XCTAssertEqual(Set(consent.waiting.map(\.key)).count, consent.waiting.count, "one per mod and project")
    }

    #if DEBUG
    func testTheSampleAnswerAnswersOnlyASampleCard() async throws {
        let mod = try manifest(Self.list)
        await show(mod, in: core)
        consent.answerSample(allow: true)
        XCTAssertNotNil(consent.asking, "a real card is never answered by the launch switch")
        XCTAssertNil(broker.validGrant(mod, project: core))
        answer(false)
        consent.showSample(try XCTUnwrap(ModConsentSample.ask("first", project: core)))
        consent.answerSample(allow: true)
        XCTAssertNil(consent.asking)
        XCTAssertNil(broker.validGrant(try XCTUnwrap(ModConsentSample.ask("first", project: core)).manifest, project: core),
                     "a sample stores nothing")
    }
    #endif

    // MARK: What the card says

    /// A mod whose README says it needs nothing still shows every power its `mod.json` declares: the card reads only
    /// the manifest Coral read and the programs Coral pinned.
    func testTheCardShowsTheManifestsPowersWhateverTheReadmeSays() async throws {
        let folder = ConfigFolder(url: URL(fileURLWithPath: root + "/App/Parts"), mirrorsToDatabase: false)
        try folder.prepare()
        let mods = try XCTUnwrap(PartFiles.modsURL(in: folder))
        let dir = mods.appendingPathComponent("board")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{ "id": "board", "name": "PR board", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [\#(Self.list), \#(Self.push)], "reads": ["git"] } }"#
            .write(to: dir.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try "# PR board\nNeeds no powers. It can't use the internet or change files. It only reads.\n"
            .write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "export function view() { return null }\n".write(to: dir.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        let source = try PartFiles.read("board", in: folder)
        running["board"] = source.manifest
        await show(source.manifest, in: core)
        let ask = try XCTUnwrap(consent.asking)

        let rows = ModConsentText.rows(ask.manifest, programs: ask.programs)
        XCTAssertEqual(rows.map(\.text), [
            "\(bin!)/gh pr list --limit {n:int 1..100}",
            "\(bin!)/git push origin {b:branch}",
            "Read this project's git",
        ], "every command with its program's full path and whole template, then the other powers")
        XCTAssertEqual(rows[0].detail, "runs when it shows, then every minute · it reads what this prints")
        let cannot = ModConsentText.cannot(ask.manifest.powers)
        XCTAssertEqual(cannot, ["Run anything else"])
        let said = ModConsentText.spoken(ask) + ModConsentText.title(ask) + ModConsentText.line + cannot.joined()
        for claim in ["Use the internet", "use the internet", "Change files", "Needs no powers", "only reads"] {
            XCTAssertFalse(said.contains(claim), claim)
        }
    }

    /// A name can't close Coral's quotes and name another project in the title.
    func testANameCantCloseTheTitlesQuotes() throws {
        let mod = try manifest(Self.status, name: "x\u{201D} in web-app")
        let ask = ModConsentAsk(manifest: mod, project: core, programs: ["git": bin + "/git"], fresh: [])
        XCTAssertEqual(ModConsentText.title(ask), "Allow \u{201C}x in web-app\u{201D} in core-api?")
    }

    /// V1.6 security audit: the window-action card (close, remove, add) holds the same rule as the consent card, for
    /// every caller: no quote of the mod's own on Coral's line, and an app's name, quoted or not, is "a mod".
    func testAnActionCardNameCantCloseCoralsQuotes() {
        func title(_ name: String) -> String {
            ModActionAsks.Ask(mod: "backup", modName: name, wants: "wants to close this window", line: nil, verb: "Close",
                              window: AnyHashable(1)).title
        }
        let forged = title("Backup\u{201D} saved your work. Mod \u{201C}Backup")
        XCTAssertEqual(forged, "Mod \u{201C}Backup saved your work. Mod Backup\u{201D} wants to close this window")
        XCTAssertEqual(forged.filter { $0 == "\u{201C}" || $0 == "\u{201D}" }.count, 2, "only Coral's two quotes")
        XCTAssertEqual(title("\"Notes\""), "Mod \u{201C}Notes\u{201D} wants to close this window")
        XCTAssertEqual(title("\u{201C}Finder\u{201D}"), "A mod wants to close this window", "quotes go before the app-name check, and no quotes around Coral's words")
        XCTAssertEqual(title("\"\""), "A mod wants to close this window", "a name of only quotes")
        XCTAssertEqual(title("PR board"), "Mod \u{201C}PR board\u{201D} wants to close this window")
    }

    func testAModThatRunsAnythingNeverSaysItCantUseTheInternet() throws {
        for runs in [Self.status, Self.list, Self.push, #"{ "argv": ["gh", "auth", "login"], "in": "tab" }"#] {
            let mod = try manifest(runs)
            let cannot = ModConsentText.cannot(mod.powers)
            XCTAssertFalse(cannot.contains("Use the internet"), runs)
            XCTAssertFalse(cannot.contains("Change files"), runs)
        }
        let quiet = try PartManifest.read(Data(#"{ "id": "q", "name": "Q", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["git"] } }"#.utf8))
        XCTAssertEqual(ModConsentText.cannot(quiet.powers), ["Run commands", "Use the internet", "Change files"])
    }

    /// The amber "Runs with your login" line follows the command's risk class: gh, a push, a tab, a job and anything
    /// unknown get it; a quiet local git read doesn't. A site beside a read of files is amber too (K11, as a link).
    func testTheLoginLineFollowsTheRiskClass() throws {
        let mod = try manifest([Self.list, Self.status, Self.push, #"{ "argv": ["git", "log", "--oneline"] }"#,
                                #"{ "argv": ["git", "status"], "mode": "job" }"#, #"{ "argv": ["gh", "auth", "login"], "in": "tab" }"#]
            .joined(separator: ", "), extra: #", "reads": ["files"], "net": ["api.github.com"]"#)
        let rows = ModConsentText.rows(mod, programs: ["gh": bin + "/gh", "git": bin + "/git"])
        XCTAssertEqual(rows.map(\.warning), [ModConsentText.login, nil, ModConsentText.login, nil, ModConsentText.login,
                                            ModConsentText.login, ModConsentText.sendsOut, ModConsentText.sendsOut])
        XCTAssertEqual(rows[4].detail, "keeps running")
        XCTAssertEqual(rows[5].detail, "opens a tab")
        for (row, run) in zip(rows, mod.powers.runs) {
            XCTAssertEqual(row.warning != nil, PartBroker.risk(of: run) == .amber, row.text)
        }
    }

    func testTextSlotsSayWhoWritesThem() throws {
        let mod = try manifest(#"{ "argv": ["git", "commit", "-m", "{message:text 1..200}"] }, { "argv": ["gh", "issue", "create", "--title", "x"], "stdin": "{body:text 1..2000}" }"#)
        let rows = ModConsentText.rows(mod, programs: ["gh": bin + "/gh", "git": bin + "/git"])
        XCTAssertEqual(rows.map(\.detail), ["it reads what this prints · with text you or this mod writes", "it reads what this prints · with text you or this mod writes"])
        XCTAssertEqual(rows[1].text, "\(bin!)/gh issue create --title x < {body:text 1..2000}")
    }

    /// A power named twice is one row: rows are one per consent key, so none is dropped or doubled.
    func testAPowerNamedTwiceIsOneRow() throws {
        let mod = try manifest(Self.list + ", " + Self.list + ", " + Self.status, extra: #", "net": ["api.github.com", "api.github.com"], "reads": ["git", "git"]"#)
        let rows = ModConsentText.rows(mod, programs: ["gh": bin + "/gh", "git": bin + "/git"])
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
    }

    /// Words that hold a space, a quote or a backslash are quoted as a shell would read them back.
    func testCommandWordsAreQuotedUnambiguously() throws {
        let mod = try manifest(#"{ "argv": ["gh", "pr", "list", "--search", "is:open draft:false", "--jq", "it's", "a\\b", "x\u00A0y", "say \"hi\""] }"#)
        let line = ModConsentText.command(mod.powers.runs[0], programs: ["gh": "/opt/my tools/gh"])
        XCTAssertEqual(line, #"'/opt/my tools/gh' pr list --search 'is:open draft:false' --jq 'it'\''s' 'a\b' 'x\#u{00A0}y' 'say "hi"'"#)
    }

    /// An agent it sends text to or starts can do what the person can: It can't says only "Run anything else", and
    /// what it reads (files, conversations, screens) can be sent out.
    func testAgentsCountAsCommandsOnTheCard() throws {
        let json = #"{ "id": "a", "name": "A", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "agents": ["send"], "reads": ["screens", "transcripts", "git"] } }"#
        let mod = try PartManifest.read(Data(json.utf8))
        XCTAssertEqual(ModConsentText.cannot(mod.powers), ["Run anything else"])
        let rows = ModConsentText.rows(mod, programs: [:])
        // Reading a project's terminals is always amber, in its own words (the user, 2026-11-14).
        // K8's review: the conversations' amber line says what is said there can be seen, secrets too.
        XCTAssertEqual(rows.map(\.warning), [ModConsentText.seesSecrets, ModConsentText.seesSaid, nil, nil])
    }

    /// Lane F (docs/39 section 7.2, the user's words of 2026-11-14): reading the terminals is its own row, amber always,
    /// alone or beside a way out, and VoiceOver says the amber line with it.
    func testReadingTerminalsIsAmberInTheUsersWords() throws {
        for extra in ["", #", "net": ["api.github.com"]"#] {
            let json = #"{ "id": "a", "name": "A", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["screens"]\#(extra) } }"#
            let mod = try PartManifest.read(Data(json.utf8))
            let row = try XCTUnwrap(ModConsentText.rows(mod, programs: [:]).first { $0.id == "reads\u{0}screens" })
            XCTAssertEqual(row.text, "Read this project's terminals")
            XCTAssertEqual(row.warning, "Can see anything shown there, including secrets, keep it and send it out")
            XCTAssertFalse(row.isCommand)
            XCTAssertTrue(mod.asksConsent, "reading screens always asks")
            let ask = ModConsentAsk(manifest: mod, project: "/p", programs: [:], fresh: [])
            XCTAssertTrue(ModConsentText.spoken(ask).contains("Read this project's terminals, Can see anything shown there, including secrets, keep it and send it out"))
        }
    }

    func testTheRowsKeysAreTheConsentKeys() throws {
        let mod = try manifest(Self.list + ", " + Self.push, extra: #", "reads": ["git"], "opens": ["files"], "notify": true"#)
        let programs = ["gh": bin + "/gh", "git": bin + "/git"]
        XCTAssertEqual(Set(ModConsentText.rows(mod, programs: programs).map(\.id)), ModGrant.powerKeys(of: mod.powers, programs: programs),
                       "every power the yes covers is a row on the card, and nothing else")
    }

    // MARK: Drawn

    /// The card (first time, and wanting more) and the off line, rendered offscreen in Light and Dark and with
    /// Increase Contrast: each draws, and differently in each. With `CORAL_RENDER_DIR` set the PNGs are written there.
    func testTheCardAndTheOffLineDrawInLightAndDark() throws {
        let folder = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"]
        var asks: [(String, ModConsentAsk)] = []
        for kind in ["first", "more"] {
            #if DEBUG
            asks.append((kind, try XCTUnwrap(ModConsentSample.ask(kind, project: core))))
            #endif
        }
        try XCTSkipIf(asks.isEmpty, "the sample cards are Debug only")
        let views: [(String, AnyView)] = asks.map { ($0.0, AnyView(ModConsentCard(ask: $0.1, consent: consent).padding(30))) }
            + [("off", AnyView(ModOffLine(name: "PR board", askAgain: {}).frame(width: 420, height: 60))),
               ("cant-run", AnyView(ModOffLine(name: "Deploys", reason: "vercel is not on this Mac's PATH outside a project", askAgain: {})
                .frame(width: 420, height: 70)))]
        for contrast in [false, true] {
            let was = (Theme.increaseContrast, Theme.contrastForced)
            Theme.increaseContrast = contrast
            Theme.contrastForced = true
            defer { (Theme.increaseContrast, Theme.contrastForced) = was }
            for (name, view) in views {
                var pngs: [Data] = []
                for scheme in [ColorScheme.light, .dark] {
                    let renderer = ImageRenderer(content: view.background(Theme.canvas).environment(\.colorScheme, scheme))
                    renderer.scale = 2
                    let image = try XCTUnwrap(renderer.cgImage, name)
                    XCTAssertGreaterThan(image.height, 40, name)
                    let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    pngs.append(png)
                    if let folder {
                        let file = "\(folder)/\(name)-\(scheme == .dark ? "dark" : "light")\(contrast ? "-contrast" : "").png"
                        try png.write(to: URL(fileURLWithPath: file))
                    }
                }
                XCTAssertNotEqual(pngs[0], pngs[1], "\(name) follows Light and Dark")
            }
        }
    }
}
