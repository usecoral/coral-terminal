import XCTest
@testable import CoralTerminal

/// The agent skill offer: where each agent keeps its skills, what state Coral's file is in there, and adding,
/// refreshing and removing it without ever writing through a link, over a file the person edited, or anywhere but
/// its own one file. Every test has its own home in a temp folder; the real one is never touched.
@MainActor
final class AgentSkillsTests: XCTestCase {
    private var home: URL!
    private let text = "---\nname: coral-terminal-window\n---\nNew guide at /new/path\n"
    private let older = "---\nname: coral-terminal-window\n---\nOld guide at /old/path\n"
    private let fm = FileManager.default

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = fm.temporaryDirectory.appendingPathComponent("AgentSkills-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home {
            let leftovers = fm.enumerator(atPath: home.path)?.compactMap { $0 as? String }
                .filter { $0.contains(".coral-") } ?? []
            XCTAssertEqual(leftovers, [], "a temp file remained")
            try? fm.removeItem(at: home)
        }
        try super.tearDownWithError()
    }

    // MARK: Helpers

    @discardableResult
    private func makeConfig(_ agent: AgentSkills.Agent = .claudeCode) throws -> AgentSkills.Place {
        try fm.createDirectory(at: home.appendingPathComponent(agent.configFolder), withIntermediateDirectories: true)
        return AgentSkills.Place(agent: agent, home: home)
    }

    private func skillsFolder(_ place: AgentSkills.Place) -> URL {
        place.file.deletingLastPathComponent().deletingLastPathComponent()
    }

    private func skillFolder(_ place: AgentSkills.Place) -> URL { place.file.deletingLastPathComponent() }

    /// Writes `body` as the place's file, making its folders.
    private func put(_ body: String, at place: AgentSkills.Place) throws {
        try fm.createDirectory(at: skillFolder(place), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: place.file)
    }

    private func bytes(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private func hash(_ s: String) -> String { AgentSkills.hash(Data(s.utf8)) }

    /// Fingerprints that say Coral wrote `older` at the place.
    private func printsForOlder(_ place: AgentSkills.Place) -> AgentSkills.Fingerprints {
        AgentSkills.Fingerprints(written: [place.file.path: hash(older)])
    }

    /// Each unusual setup, with the file a link leads to (whose bytes must never change).
    private func unsafeSetups() -> [(String, (AgentSkills.Place) throws -> URL?)] {
        [
            ("SKILL.md is a link", { place in
                let target = self.home.appendingPathComponent("elsewhere.md")
                try Data(self.older.utf8).write(to: target)
                try self.fm.createDirectory(at: self.skillFolder(place), withIntermediateDirectories: true)
                try self.fm.createSymbolicLink(at: place.file, withDestinationURL: target)
                return target
            }),
            ("the skill folder is a link", { place in
                let real = self.home.appendingPathComponent("real-skill")
                try self.fm.createDirectory(at: real, withIntermediateDirectories: true)
                let target = real.appendingPathComponent("SKILL.md")
                try Data(self.older.utf8).write(to: target)
                try self.fm.createDirectory(at: self.skillsFolder(place), withIntermediateDirectories: true)
                try self.fm.createSymbolicLink(at: self.skillFolder(place), withDestinationURL: real)
                return target
            }),
            ("the skills folder is a link", { place in
                let real = self.home.appendingPathComponent("real-skills")
                try self.fm.createDirectory(at: real.appendingPathComponent(AgentSkills.skillFolder),
                                            withIntermediateDirectories: true)
                let target = real.appendingPathComponent(AgentSkills.skillFolder).appendingPathComponent("SKILL.md")
                try Data(self.older.utf8).write(to: target)
                try self.fm.createSymbolicLink(at: self.skillsFolder(place), withDestinationURL: real)
                return target
            }),
            ("SKILL.md has a second name", { place in
                try self.put(self.older, at: place)
                let other = self.home.appendingPathComponent("other-name.md")
                try self.fm.linkItem(at: place.file, to: other)
                return other
            }),
            ("SKILL.md is a folder", { place in
                try self.fm.createDirectory(at: place.file, withIntermediateDirectories: true)
                return nil
            }),
        ]
    }

    /// A fresh home for each unusual case, so one case never meets another's files.
    private func eachUnsafe(_ body: (String, AgentSkills.Place, URL?) throws -> Void) throws {
        for (name, setup) in unsafeSetups() {
            try? fm.removeItem(at: home)
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            let place = try makeConfig()
            let target = try setup(place)
            try body(name, place, target)
        }
    }

    // MARK: 1. Places

    func testPlacesAreTheAgentsWhoseFolderIsThere() throws {
        try makeConfig(.claudeCode)
        try makeConfig(.openCode)
        try makeConfig(.gemini)
        // A file and a link where a folder should be are not offered.
        try Data().write(to: home.appendingPathComponent(".codex"))
        let real = home.appendingPathComponent("copilot-real")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent(".copilot"), withDestinationURL: real)

        let places = AgentSkills.places(home: home)
        XCTAssertEqual(places.map(\.agent), [.claudeCode, .openCode, .gemini], "in Agent.allCases order")
        XCTAssertEqual(places.first?.file.path,
                       home.appendingPathComponent(".claude/skills/coral-terminal-window/SKILL.md").path)
        XCTAssertEqual(places.first?.shownPath, "~/.claude/skills/coral-terminal-window")
        XCTAssertEqual(places[1].shownPath, "~/.config/opencode/skills/coral-terminal-window")
        XCTAssertEqual(AgentSkills.places(home: home.appendingPathComponent("nobody")), [])
    }

    func testFolderNameIsTheSkillsName() {
        XCTAssertEqual(AgentSkills.skillFolder, "coral-terminal-window")
        // Gemini CLI is retired: its ~/.gemini folder is Antigravity's now.
        XCTAssertEqual(AgentSkills.Agent.gemini.kind, .antigravity)
        XCTAssertEqual(AgentSkills.Agent.gemini.name, "Antigravity")
    }

    // MARK: 2. State

    func testStateMissingCurrentOutdatedEdited() throws {
        let place = try makeConfig()
        let prints = printsForOlder(place)
        XCTAssertEqual(AgentSkills.state(of: place, text: text, prints: prints), .missing)
        try put(text, at: place)
        XCTAssertEqual(AgentSkills.state(of: place, text: text, prints: prints), .current)
        try put(older, at: place)
        XCTAssertEqual(AgentSkills.state(of: place, text: text, prints: prints), .outdated)
        XCTAssertEqual(AgentSkills.state(of: place, text: text, prints: AgentSkills.Fingerprints()), .edited,
                       "an older text Coral has no print of is the person's")
        try put(older + "my own line\n", at: place)
        XCTAssertEqual(AgentSkills.state(of: place, text: text, prints: prints), .edited)
    }

    func testStateUnsafeCases() throws {
        try eachUnsafe { name, place, _ in
            XCTAssertEqual(AgentSkills.state(of: place, text: text, prints: printsForOlder(place)), .unsafe, name)
        }
    }

    // MARK: 3-5. Add

    func testAddOnMissingMakesBothFoldersAndTheFile() throws {
        let place = try makeConfig()
        XCTAssertFalse(exists(skillsFolder(place)))
        var prints = AgentSkills.Fingerprints()
        XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints), .written)
        XCTAssertEqual(bytes(place.file), text)
        XCTAssertEqual(prints.written[place.file.path], hash(text))
        XCTAssertEqual(AgentSkills.state(of: place, text: text, prints: prints), .current)
        let mode = (try fm.attributesOfItem(atPath: place.file.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(mode, 0o644)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: skillFolder(place).path), ["SKILL.md"])
    }

    func testAddNeverMakesTheAgentsOwnFolder() throws {
        let place = AgentSkills.Place(agent: .codex, home: home)
        var prints = AgentSkills.Fingerprints()
        guard case .failed = AgentSkills.add(place, text: text, prints: &prints) else {
            return XCTFail("added without the agent's folder")
        }
        XCTAssertFalse(exists(home.appendingPathComponent(".codex")))
        XCTAssertEqual(prints, AgentSkills.Fingerprints())
    }

    func testAddRewritesOutdated() throws {
        let place = try makeConfig()
        try put(older, at: place)
        var prints = printsForOlder(place)
        XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints), .written)
        XCTAssertEqual(bytes(place.file), text)
        XCTAssertEqual(prints.written[place.file.path], hash(text))
    }

    func testAddKeepsEdited() throws {
        let place = try makeConfig()
        let mine = older + "my own line\n"
        try put(mine, at: place)
        var prints = printsForOlder(place)
        XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints), .kept)
        XCTAssertEqual(bytes(place.file), mine)
        XCTAssertEqual(prints, printsForOlder(place), "the fingerprint is untouched")
    }

    func testAddWritesNothingWhenUnsafe() throws {
        try eachUnsafe { name, place, target in
            var prints = printsForOlder(place)
            XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints), .unsafe, name)
            if let target { XCTAssertEqual(bytes(target), older, "\(name): the link's target changed") }
            XCTAssertEqual(prints, printsForOlder(place), name)
        }
    }

    func testAddTwiceIsUnchanged() throws {
        let place = try makeConfig()
        var prints = AgentSkills.Fingerprints()
        AgentSkills.add(place, text: text, prints: &prints)
        XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints), .unchanged)
        XCTAssertEqual(bytes(place.file), text)
    }

    func testAddOverAMatchingFileTakesItAsCorals() throws {
        let place = try makeConfig()
        try put(text, at: place)
        var prints = AgentSkills.Fingerprints()
        XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints), .unchanged)
        XCTAssertEqual(prints.written[place.file.path], hash(text))
    }

    // MARK: 6. Remove

    func testRemoveCurrentTakesTheFileAndItsEmptyFolder() throws {
        let place = try makeConfig()
        let sibling = skillsFolder(place).appendingPathComponent("someone-else/SKILL.md")
        try fm.createDirectory(at: sibling.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: sibling)
        var prints = AgentSkills.Fingerprints()
        AgentSkills.add(place, text: text, prints: &prints)

        XCTAssertEqual(AgentSkills.remove(place, text: text, prints: &prints), .written)
        XCTAssertFalse(exists(place.file))
        XCTAssertFalse(exists(skillFolder(place)))
        XCTAssertTrue(exists(skillsFolder(place)))
        XCTAssertEqual(bytes(sibling), "theirs")
        XCTAssertNil(prints.written[place.file.path])
    }

    func testRemoveOutdatedToo() throws {
        let place = try makeConfig()
        try put(older, at: place)
        var prints = printsForOlder(place)
        XCTAssertEqual(AgentSkills.remove(place, text: text, prints: &prints), .written)
        XCTAssertFalse(exists(place.file))
    }

    func testRemoveKeepsAFolderHoldingAnotherFile() throws {
        let place = try makeConfig()
        var prints = AgentSkills.Fingerprints()
        AgentSkills.add(place, text: text, prints: &prints)
        let note = skillFolder(place).appendingPathComponent("notes.md")
        try Data("note".utf8).write(to: note)

        XCTAssertEqual(AgentSkills.remove(place, text: text, prints: &prints), .written)
        XCTAssertFalse(exists(place.file))
        XCTAssertEqual(bytes(note), "note")
    }

    func testRemoveKeepsEditedAndForgetsIt() throws {
        let place = try makeConfig()
        let mine = text + "my own line\n"
        try put(mine, at: place)
        var prints = printsForOlder(place)
        XCTAssertEqual(AgentSkills.remove(place, text: text, prints: &prints), .kept)
        XCTAssertEqual(bytes(place.file), mine)
        XCTAssertNil(prints.written[place.file.path])
    }

    func testRemoveMissingIsUnchanged() throws {
        let place = try makeConfig()
        var prints = printsForOlder(place)
        XCTAssertEqual(AgentSkills.remove(place, text: text, prints: &prints), .unchanged)
        XCTAssertNil(prints.written[place.file.path])
    }

    func testRemoveDeletesNothingWhenUnsafe() throws {
        try eachUnsafe { name, place, target in
            var prints = printsForOlder(place)
            XCTAssertEqual(AgentSkills.remove(place, text: text, prints: &prints), .unsafe, name)
            XCTAssertTrue(exists(place.file), "\(name): something at the place was deleted")
            if let target { XCTAssertEqual(bytes(target), older, name) }
        }
    }

    // MARK: 7. Refresh

    func testReplaceOnlyNeverMakesAFileOrAFolder() throws {
        let place = try makeConfig()
        var prints = AgentSkills.Fingerprints()
        XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints, replaceOnly: true), .unchanged)
        XCTAssertFalse(exists(skillsFolder(place)), "no folder is made")
        // The skill's folder is there but the file went: still nothing.
        try fm.createDirectory(at: skillFolder(place), withIntermediateDirectories: true)
        XCTAssertEqual(AgentSkills.add(place, text: text, prints: &prints, replaceOnly: true), .unchanged)
        XCTAssertFalse(exists(place.file))
        XCTAssertEqual(prints, AgentSkills.Fingerprints())
    }

    func testRefreshRewritesOnlyOutdated() throws {
        let outdated = try makeConfig(.claudeCode)
        let edited = try makeConfig(.codex)
        let missing = try makeConfig(.gemini)
        try put(older, at: outdated)
        let mine = "my own skill\n"
        try put(mine, at: edited)
        var prints = AgentSkills.Fingerprints(written: [outdated.file.path: hash(older), edited.file.path: hash(older)])

        let outcomes = AgentSkills.refresh([outdated, edited, missing], text: text, prints: &prints)
        XCTAssertEqual(outcomes, [.claudeCode: .written, .codex: .kept, .gemini: .unchanged])
        XCTAssertEqual(bytes(outdated.file), text)
        XCTAssertEqual(bytes(edited.file), mine)
        XCTAssertFalse(exists(missing.file))
        XCTAssertFalse(exists(skillsFolder(missing)), "refresh never adds")
    }

    // MARK: 8. Fingerprints

    func testFingerprintsRoundTripPrivately() throws {
        let url = AgentSkills.printsURL(in: home)
        XCTAssertEqual(url.lastPathComponent, "skill-fingerprints.json")
        XCTAssertEqual(AgentSkills.Fingerprints.load(url), AgentSkills.Fingerprints(), "missing reads as empty")
        let prints = AgentSkills.Fingerprints(written: ["/a/SKILL.md": hash("a"), "/b/SKILL.md": hash("b")])
        try prints.save(url)
        XCTAssertEqual(AgentSkills.Fingerprints.load(url), prints)
        let mode = (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(mode, 0o600)

        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(AgentSkills.Fingerprints.load(url), AgentSkills.Fingerprints(), "corrupt reads as empty")
    }

    // MARK: 9. Offer

    func testOfferIsDueOnceAfterARequestAndAChange() throws {
        var offer = AgentSkills.Offer()
        XCTAssertFalse(offer.isDue)
        offer.noteChangeLoaded()
        XCTAssertFalse(offer.isDue, "a change before any request doesn't count")
        offer.noteRequestSent()
        XCTAssertFalse(offer.isDue)
        offer.noteChangeLoaded()
        XCTAssertTrue(offer.isDue)

        for answer in [AgentSkills.Offer.Answer.added, .notNow] {
            var answered = offer
            answered.answer = answer
            XCTAssertFalse(answered.isDue)
            answered.noteRequestSent()
            answered.noteChangeLoaded()
            XCTAssertFalse(answered.isDue, "never again after \(answer)")
        }

        let data = try JSONEncoder().encode(offer)
        XCTAssertEqual(try JSONDecoder().decode(AgentSkills.Offer.self, from: data), offer)
        var notNow = offer
        notNow.answer = .notNow
        XCTAssertEqual(try JSONDecoder().decode(AgentSkills.Offer.self, from: JSONEncoder().encode(notNow)), notNow)

        let url = AgentSkills.offerURL(in: home)
        XCTAssertEqual(AgentSkills.Offer.load(url), AgentSkills.Offer())
        try notNow.save(url)
        XCTAssertEqual(AgentSkills.Offer.load(url), notNow)
    }
}
