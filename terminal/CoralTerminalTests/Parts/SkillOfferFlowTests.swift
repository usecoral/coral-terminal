import XCTest
@testable import CoralTerminal

/// The one-time skill offer (P3.3, Figma W7): when the card comes, what its two buttons do, and that nothing is
/// written into an agent's folder before Add. Every test has its own home and data folder in a temp folder.
@MainActor
final class SkillOfferFlowTests: XCTestCase {
    private var root: URL!
    private var home: URL { root.appendingPathComponent("home") }
    private var data: URL { root.appendingPathComponent("data") }
    private let fm = FileManager.default
    private var text = "---\nname: coral-terminal-window\n---\nGuide at /a\n"
    private var available = true

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = fm.temporaryDirectory.appendingPathComponent("SkillOffer-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? fm.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private func flow() -> SkillOfferFlow {
        SkillOfferFlow(home: home, data: data, text: { [unowned self] in self.text },
                       available: { [unowned self] in self.available })
    }

    @discardableResult
    private func agent(_ agent: AgentSkills.Agent) throws -> AgentSkills.Place {
        try fm.createDirectory(at: home.appendingPathComponent(agent.configFolder), withIntermediateDirectories: true)
        return AgentSkills.Place(agent: agent, home: home)
    }

    private func read(_ place: AgentSkills.Place) -> String? {
        (try? Data(contentsOf: place.file)).map { String(decoding: $0, as: UTF8.self) }
    }

    func testTheCardComesOnlyAfterARequestAndThenAChange() throws {
        try agent(.claudeCode)
        let flow = flow()
        flow.changeLoaded()
        XCTAssertNil(flow.offered, "a change the person made by hand isn't the moment")
        flow.requestSent()
        XCTAssertNil(flow.offered, "not while the agent still works on it")
        flow.changeLoaded()
        XCTAssertEqual(flow.offered?.map(\.agent), [.claudeCode])
    }

    func testTheRequestIsRememberedAcrossLaunches() throws {
        try agent(.codex)
        flow().requestSent()
        let next = flow()
        next.changeLoaded()
        XCTAssertEqual(next.offered?.map(\.agent), [.codex])
    }

    func testNothingIsWrittenBeforeAdd() throws {
        let place = try agent(.claudeCode)
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertNotNil(flow.offered)
        XCTAssertFalse(fm.fileExists(atPath: place.file.deletingLastPathComponent().deletingLastPathComponent().path),
                       "showing the card makes no folder")
        XCTAssertNil(read(place))
    }

    func testAddWritesOnlyTheTickedOnesAndEndsTheOffer() throws {
        let claude = try agent(.claudeCode)
        let codex = try agent(.codex)
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        let outcomes = flow.add([claude])
        XCTAssertEqual(outcomes, [.claudeCode: .written])
        XCTAssertEqual(read(claude), text)
        XCTAssertNil(read(codex), "unticked: left alone")
        XCTAssertNil(flow.offered)
        // Answered: it never comes back, in this run or the next.
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertNil(flow.offered)
        let next = self.flow()
        next.changeLoaded()
        XCTAssertNil(next.offered)
    }

    func testAddRefusesAPlaceTheCardDidNotList() throws {
        let claude = try agent(.claudeCode)
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        // Codex's folder appears after the card was drawn: its path was never shown, so nothing goes there.
        let codex = try agent(.codex)
        XCTAssertEqual(flow.add([claude, codex]), [.claudeCode: .written])
        XCTAssertNil(read(codex))
    }

    func testAddWithNoCardWritesNothing() throws {
        let claude = try agent(.claudeCode)
        XCTAssertEqual(flow().add([claude]), [:])
        XCTAssertNil(read(claude))
    }

    func testNotNowNeverAsksAgainAndWritesNothing() throws {
        let place = try agent(.claudeCode)
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        flow.notNow()
        XCTAssertNil(flow.offered)
        XCTAssertNil(read(place))
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertNil(flow.offered)
        let next = self.flow()
        next.requestSent()
        next.changeLoaded()
        XCTAssertNil(next.offered)
    }

    func testOnlyAgentsWithoutCoralsFileAreListed() throws {
        let claude = try agent(.claudeCode)
        let codex = try agent(.codex)
        try agent(.gemini)
        // Claude Code already has this build's file; Codex has one the person wrote.
        var prints = AgentSkills.Fingerprints()
        XCTAssertEqual(AgentSkills.add(claude, text: text, prints: &prints), .written)
        try prints.save(AgentSkills.printsURL(in: data))
        try fm.createDirectory(at: codex.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: codex.file)
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertEqual(flow.offered?.map(\.agent), [.gemini])
    }

    func testADamagedNoteCountsAsAnswered() throws {
        try agent(.claudeCode)
        try Data("{ not json".utf8).write(to: AgentSkills.offerURL(in: data))
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertNil(flow.offered, "a note that can't be read must not bring the card back after a Not now")
    }

    func testTheSwitchesAddAndRemoveThroughTheSameBooks() throws {
        let claude = try agent(.claudeCode)
        let flow = flow()
        XCTAssertEqual(flow.states().map(\.state), [.missing])
        XCTAssertEqual(flow.turn(true, for: claude), .written)
        XCTAssertEqual(read(claude), text)
        XCTAssertEqual(flow.states().map(\.state), [.current])
        // The next build names another command: the card has nothing to add, and start writes Coral's own again.
        text = "---\nname: coral-terminal-window\n---\nGuide at /b\n"
        XCTAssertEqual(self.flow().states().map(\.state), [.outdated])
        XCTAssertEqual(flow.turn(false, for: claude), .written)
        XCTAssertNil(read(claude))
        // The person's own file: the switch can't take it away.
        try fm.createDirectory(at: claude.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: claude.file)
        XCTAssertEqual(flow.turn(false, for: claude), .kept)
        XCTAssertEqual(read(claude), "mine")
        XCTAssertEqual(flow.turn(true, for: claude), .kept)
        XCTAssertEqual(read(claude), "mine")
    }

    func testNothingToOfferIsNotLookedUpAgainUntilASwitchChanges() throws {
        let claude = try agent(.claudeCode)
        let flow = flow()
        flow.turn(true, for: claude)
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertNil(flow.offered, "Coral's file is there already")
        // Codex appears later in this launch: not seen until something of Coral's changes.
        try agent(.codex)
        flow.changeLoaded()
        XCTAssertNil(flow.offered)
        flow.turn(false, for: claude)
        flow.changeLoaded()
        XCTAssertEqual(flow.offered?.map(\.agent), [.claudeCode, .codex])
    }

    func testNoAgentToListMeansNoCard() {
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertNil(flow.offered)
    }

    func testNothingHappensInABuildWithoutIt() throws {
        let place = try agent(.claudeCode)
        available = false
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        XCTAssertNil(flow.offered)
        XCTAssertEqual(flow.add([place]), [:])
        flow.refreshOnStart()
        XCTAssertNil(read(place))
        XCTAssertFalse(fm.fileExists(atPath: AgentSkills.offerURL(in: data).path), "not even its own note is written")
    }

    func testRefreshOnStartRewritesCoralsOwnFileAndAddsNone() throws {
        let claude = try agent(.claudeCode)
        let codex = try agent(.codex)
        let gemini = try agent(.gemini)
        let flow = flow()
        flow.requestSent()
        flow.changeLoaded()
        flow.add([claude, gemini])
        // The person edits Gemini's; the next build names another command.
        try Data("mine now".utf8).write(to: gemini.file)
        text = "---\nname: coral-terminal-window\n---\nGuide at /b\n"
        self.flow().refreshOnStart()
        XCTAssertEqual(read(claude), text, "Coral's own: written again")
        XCTAssertEqual(read(gemini), "mine now", "the person's: kept")
        XCTAssertNil(read(codex), "never added: still not there")
    }

    func testTheSummaryNamesWhoGotItAndWhoDidNot() {
        XCTAssertEqual(SkillOfferFlow.summary([.claudeCode: .written]), "Added for Claude Code.")
        XCTAssertEqual(SkillOfferFlow.summary([.claudeCode: .written, .codex: .unchanged]),
                       "Added for Claude Code and Codex.")
        XCTAssertEqual(SkillOfferFlow.summary([.claudeCode: .written, .gemini: .unsafe]),
                       "Added for Claude Code. Couldn't add for Antigravity.")
        XCTAssertEqual(SkillOfferFlow.summary([.codex: .kept]), "Couldn't add for Codex.")
        XCTAssertEqual(SkillOfferFlow.summary([:]), "Nothing was added.")
    }
}
