import AppKit
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// SW2 (the user, 2026-12-03, Figma SW2 A): a mod that only changes Claude's working words is asked about once, when
/// it is added, for every project at once (All projects or Some), never at a Claude start; what the card says of it.
@MainActor
final class ModConsentWordsTests: XCTestCase {
    private var root: String!
    private var core: String!
    private var web: String!
    private var later: String!
    private var broker: PartBroker!
    private var consent: ModConsent!
    private var running: [String: PartManifest] = [:]
    private var places: [HerdrRunCard.Place] = []
    private static let window = ObjectIdentifier(NSObject.self)

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ModConsentWords-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        root = RealPath.of(base)!
        core = root + "/core-api"
        web = root + "/web-app"
        later = root + "/new-thing"
        for folder in [core!, web!, later!] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        broker = PartBroker(store: MemoryPowerStore())
        broker.searchPath = { [] }
        let projects = [core!, web!, later!]
        broker.projectFolders = { projects }
        consent = ModConsent(broker: broker)
        consent.currentManifest = { [unowned self] in running[$0] }
        consent.armDelay = 0
        consent.frontWindow = { Self.window }
        consent.places = { [unowned self] in places }
        places = [HerdrRunCard.Place(id: core, name: "core-api"), HerdrRunCard.Place(id: web, name: "web-app")]
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func words(_ id: String = "dad-jokes", words: [String] = ["Reading a book on anti-gravity", "Herding cats", "Counting sheep"],
                       ask: String? = "Short dad jokes", slots: String = "") throws -> PartManifest {
        let agents = ask == nil ? #"["spinner"]"# : #"["spinner", "ask"]"#
        let list = "[" + words.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        let askKey = ask.map { #", "ask": "\#($0)""# } ?? ""
        let manifest = try PartManifest.read(Data(#"""
        { "id": "\#(id)", "name": "Dad jokes", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current)\#(slots),
          "powers": { "agents": \#(agents) }, "spinner": { "words": \#(list)\#(askKey) } }
        """#.utf8))
        running[manifest.id] = manifest
        return manifest
    }

    private func answer(_ allow: Bool) {
        if let ask = consent.asking, !ask.drawn { consent.appeared(ask.id) }
        consent.answer(allow: allow, by: .key)
    }

    func testAddedAsksOnceForEveryProjectAndAllCarriesToANewOne() throws {
        let mod = try words()
        consent.added(mod)
        let ask = try XCTUnwrap(consent.asking)
        XCTAssertEqual(ask.words?.places.map(\.id), [core, web])
        XCTAssertEqual(ask.words?.chosen, [core, web], "All projects is the first pick")
        XCTAssertEqual(ModConsentText.title(ask), "Allow \u{201C}Dad jokes\u{201D}?", "no project in the title")
        answer(true)
        XCTAssertNil(consent.asking)
        XCTAssertNotNil(broker.validGrant(mod, project: core))
        XCTAssertNotNil(broker.validGrant(mod, project: web))
        // A project that wasn't open: the yes carries when Claude starts there, with no card.
        guard case .success = broker.extend(mod, to: later, programs: [:]) else { return XCTFail("All projects carries") }
        // Asked once: a sync after doesn't bring it back.
        consent.added(mod)
        XCTAssertNil(consent.asking)
    }

    func testSomeCoversOnlyTheTickedProjectsAndNeverCarries() throws {
        let mod = try words()
        consent.added(mod)
        consent.chooseSome(true)
        XCTAssertEqual(consent.asking?.words?.chosen, [core], "the open project is ticked")
        consent.tick(web)
        consent.tick(core)
        XCTAssertEqual(consent.asking?.words?.chosen, [web])
        answer(true)
        XCTAssertNil(broker.validGrant(mod, project: core))
        XCTAssertNotNil(broker.validGrant(mod, project: web))
        guard case .failure = broker.extend(mod, to: later, programs: [:]) else { return XCTFail("Some never carries") }
    }

    func testSomeWithNothingTickedGivesNoYes() throws {
        let mod = try words()
        consent.added(mod)
        consent.chooseSome(true)
        consent.tick(core)
        answer(true)
        XCTAssertNotNil(consent.asking, "Allow waits for a tick")
        XCTAssertNil(broker.validGrant(mod, project: core))
    }

    func testDontAllowKeepsNoYesAnywhereAndDoesntAskAgain() throws {
        let mod = try words()
        consent.added(mod)
        answer(false)
        XCTAssertNil(consent.asking)
        XCTAssertNil(broker.validGrant(mod, project: core))
        guard case .failure = broker.extend(mod, to: later, programs: [:]) else { return XCTFail("nothing carries") }
        consent.added(mod)
        XCTAssertNil(consent.asking, "answered: not asked again for these powers")
        // Taking back everywhere (Settings) doesn't bring the card back by itself.
        broker.revoke(mod.id)
        consent.added(mod)
        XCTAssertNil(consent.asking)
    }

    func testChangedWordsAskAgainAndARemovedModAsksAfresh() throws {
        let mod = try words()
        consent.added(mod)
        answer(true)
        let changed = try words(words: ["Herding cats", "A brand new joke"])
        consent.reloaded(mod.id)
        consent.added(changed)
        let ask = try XCTUnwrap(consent.asking, "new words are a new power")
        XCTAssertFalse(ask.fresh.isEmpty)
        XCTAssertEqual(ModConsentText.title(ask), "\u{201C}Dad jokes\u{201D} wants more")
        answer(false)
        consent.forget(mod.id)
        broker.forget(mod.id)
        consent.added(changed)
        XCTAssertNotNil(consent.asking, "added again under the same name: asked again")
    }

    func testAModWithAViewIsAskedWhereItShowsNotWhenAdded() throws {
        consent.added(try words(slots: #", "slots": ["pane"]"#))
        XCTAssertNil(consent.asking)
    }

    func testAYesAlreadyHeldSomewhereSettlesIt() throws {
        let mod = try words()
        broker.grant(mod, project: core, programs: [:])
        consent.added(mod)
        XCTAssertNil(consent.asking)
    }

    func testTheKeyboardWalksTheChooserAndTheProjects() throws {
        consent.added(try words())
        XCTAssertEqual(consent.asking?.stops, [.where, .dontAllow, .allow])
        consent.moveFocus(-1)
        consent.moveFocus(-1)
        XCTAssertEqual(consent.asking?.focus, .where)
        consent.press(by: .key)
        XCTAssertEqual(consent.asking?.words?.someOnly, true)
        XCTAssertEqual(consent.asking?.stops, [.where, .place(core), .place(web), .dontAllow, .allow])
        consent.moveFocus()
        consent.moveFocus()
        consent.press(by: .key)
        XCTAssertEqual(consent.asking?.words?.chosen, [core, web])
    }

    /// Security review H1: the card never gives a yes where the person said Don't allow or took the yes back, and a
    /// card asked again after Some starts on Some with what had the yes.
    func testAllNeverReachesARefusedProjectAndSomeIsKeptOnTheNextCard() throws {
        let mod = try words()
        consent.added(mod)
        consent.chooseSome(true)
        answer(true)
        XCTAssertNotNil(broker.validGrant(mod, project: core))
        broker.store.setDenied(true, mod: mod.id, project: web)
        let changed = try words(words: ["Herding cats", "A brand new joke"])
        consent.reloaded(mod.id)
        consent.added(changed)
        let ask = try XCTUnwrap(consent.asking)
        XCTAssertEqual(ask.words?.places.map(\.id), [core], "a project with Don't allow isn't offered")
        XCTAssertEqual(ask.words?.someOnly, true)
        XCTAssertEqual(ask.words?.chosen, [core])
        consent.chooseSome(false)
        answer(true)
        XCTAssertNil(broker.validGrant(changed, project: web))
        XCTAssertTrue(broker.store.isDenied(mod: mod.id, project: web), "Don't allow stays")
    }

    /// Code review 5: switching back to All brings a project's ring back to the chooser.
    func testAllTakesTheRingOffAHiddenProject() throws {
        consent.added(try words())
        consent.chooseSome(true)
        consent.moveFocus(-1)
        consent.moveFocus(-1)
        consent.moveFocus(-1)
        XCTAssertEqual(consent.asking?.focus, .place(core))
        consent.chooseSome(false)
        XCTAssertEqual(consent.asking?.focus, .where)
    }

    /// Code review 1: the app's database, not the memory store: the mark, consent keys and carry-over hold there too.
    func testTheFlowHoldsOnTheAppsDatabase() throws {
        broker = PartBroker(store: try TerminalDatabase.inMemory())
        broker.searchPath = { [] }
        let projects = [core!, web!, later!]
        broker.projectFolders = { projects }
        consent = ModConsent(broker: broker)
        consent.currentManifest = { [unowned self] in running[$0] }
        consent.armDelay = 0
        consent.frontWindow = { Self.window }
        consent.places = { [unowned self] in places }
        let mod = try words()
        consent.added(mod)
        answer(true)
        guard case .success = broker.extend(mod, to: later, programs: [:]) else { return XCTFail("All carries on the database") }
        let changed = try words(words: ["Herding cats", "A brand new joke"])
        consent.reloaded(mod.id)
        consent.added(changed)
        XCTAssertNotNil(consent.asking, "a changed mod asks again on the database too")
        answer(false)
        consent.forget(mod.id)
        broker.forget(mod.id)
        consent.added(changed)
        XCTAssertNotNil(consent.asking, "removed, then added again: asked again")
    }

    // MARK: What the card says

    func testTheCardsPreviewIsCleanedAndStill() throws {
        let preview = try XCTUnwrap(ModConsentText.preview(try words(words: ["\\u001b]52;c;eA==\\u0007", "Herding cats", "Counting sheep", "Tying shoes"])))
        XCTAssertEqual(preview.word, "Herding cats", "a word Coral's filter drops never reaches the card")
        XCTAssertEqual(preview.line, "Also: Counting sheep \u{00B7} Tying shoes")
        let fileOnly = try XCTUnwrap(ModConsentText.preview(try words("two", ask: nil)))
        XCTAssertEqual(fileOnly.line, "3 words from its file \u{00B7} nothing is asked")
        XCTAssertNil(ModConsentText.preview(try words("none", words: [])))
    }

    func testItCantSaysItReadsNoCodeOrChats() throws {
        let lines = ModConsentText.cannot(try words().powers)
        XCTAssertEqual(lines, ["Run commands", "Change files", "Read your code or chats"])
        let reads = try PartManifest.read(Data(#"{ "id": "r", "name": "R", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current), "slots": ["pane"], "powers": { "reads": ["git"] } }"#.utf8))
        XCTAssertFalse(ModConsentText.cannot(reads.powers).contains("Read your code or chats"))
    }
}
