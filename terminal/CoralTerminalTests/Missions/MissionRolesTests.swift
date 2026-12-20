#if MISSIONS
import XCTest
@testable import CoralTerminal

/// 4.0 Role instructions: reading role files, layering them, handing them over with ids, citing them, saving a rule
/// safely, and the week-over-week trust numbers.
@MainActor
final class MissionRolesTests: XCTestCase {
    // MARK: Reading a file

    func testListItemsAreRulesAndTheirLinesJoin() {
        let text = """
        # Reviewer rules

        Coral hands these over.

        - No secrets in client code.
        - Prices go through money.format(),
          never toFixed.
        1. Numbered ones count too.
        <!-- - not a rule -->
        ```
        - not a rule either
        ```
        """
        XCTAssertEqual(MissionRoles.rules(in: text), [
            "Coral hands these over.",
            "No secrets in client code.",
            "Prices go through money.format(), never toFixed.",
            "Numbered ones count too.",
        ])
    }

    func testProseAndListItemsBothCountInOrder() {
        XCTAssertEqual(MissionRoles.rules(in: "## Review\nNever skip migrations.\n\n- one\n- two\n\nLast words."),
                       ["Never skip migrations.", "one", "two", "Last words."])
    }

    func testHeadingsMatchWholeWordsOnly() {
        XCTAssertTrue(MissionRole.reviewer.headingMatches("Code Review"))
        XCTAssertFalse(MissionRole.reviewer.headingMatches("Preview deployments"))
        XCTAssertFalse(MissionRole.lead.headingMatches("Permissions"))
        XCTAssertFalse(MissionRole.lead.headingMatches("Leaderboard"))
        XCTAssertTrue(MissionRole.lead.headingMatches("Missions"))
    }

    func testAFileWithNoListGivesItsParagraphs() {
        XCTAssertEqual(MissionRoles.rules(in: "# Title\n\nOne rule\non two lines.\n\nAnother."),
                       ["One rule on two lines.", "Another."])
    }

    func testSectionsAboutARoleStopAtTheNextHeadingOfTheirLevel() {
        let agents = """
        # Project
        - not this
        ## Code review
        - review rule
        ### Details
        - still review
        ## Build
        - not this
        ## Missions
        - lead rule
        """
        let review = MissionRoles.sections(of: agents, file: "AGENTS.md", role: .reviewer)
        XCTAssertEqual(review.map(\.heading), ["Code review"])
        XCTAssertEqual(MissionRoles.rules(in: review[0].body), ["review rule", "still review"])
        XCTAssertEqual(MissionRoles.sections(of: agents, file: "AGENTS.md", role: .lead).map(\.heading), ["Missions"])
        XCTAssertTrue(MissionRoles.sections(of: agents, file: "AGENTS.md", role: .worker).isEmpty)
        XCTAssertEqual(MissionRoles.sections(of: "- all of it", file: "REVIEW.md", role: .reviewer).count, 1)
        XCTAssertTrue(MissionRoles.sections(of: "- all of it", file: "REVIEW.md", role: .worker).isEmpty)
    }

    // MARK: Layering

    func testSourcesComeCoralThenYoursThenTheRepoWithIDs() {
        let found = MissionRoles.Found(yours: "- mine", roleFile: "- repo one",
                                       shared: ["AGENTS.md": "## Review\n- agents one", "REVIEW.md": "- review md"])
        let set = MissionRoles.set(.reviewer, found: found)
        XCTAssertEqual(set.sources.map(\.label), ["Coral's review bar", "~/.coral/roles/reviewer.md",
                                                  ".coral/roles/reviewer.md", "AGENTS.md › Review", "REVIEW.md"])
        XCTAssertEqual(set.sources[1].rules.map(\.id), ["you.reviewer.1"])
        // Repo ids run on across the repo's files, so each is unique.
        XCTAssertEqual(set.sources.dropFirst(2).flatMap(\.rules).map(\.id),
                       ["repo.reviewer.1", "repo.reviewer.2", "repo.reviewer.3"])
        XCTAssertEqual(set.rules.first?.id, "coral.reviewer.1")
    }

    func testAWorkerWithNoFilesGetsNothingExtra() {
        XCTAssertEqual(MissionRoles.handed(MissionRoles.set(.worker, found: .init())), "")
        XCTAssertEqual(MissionRoles.handed(MissionRoles.set(.lead, found: .init())), "")
    }

    func testHandedRulesCarryTheirIDsAndCoralsBarOnlyForTheReviewer() {
        let worker = MissionRoles.handed(MissionRoles.set(.worker, found: .init(yours: "- Small commits.")))
        XCTAssertTrue(worker.contains("[you.worker.1] Small commits."))
        XCTAssertFalse(worker.contains("coral.worker"))
        let reviewer = MissionRoles.handed(MissionRoles.set(.reviewer, found: .init()))
        XCTAssertTrue(reviewer.contains("[coral.reviewer.1]"))
        XCTAssertTrue(reviewer.contains("[own call]"))
    }

    func testHandedRulesGoThroughTheSecretPass() {
        let key = "sk-ant-api03-" + String(repeating: "a", count: 90)
        let text = MissionRoles.handed(MissionRoles.set(.worker, found: .init(yours: "- Use \(key) for tests.")))
        XCTAssertFalse(text.contains(key))
    }

    func testTheBudgetIsMeasuredNeverCut() {
        let many = (1...900).map { "- rule \($0) has ten words in it for sure, really yes." }.joined(separator: "\n")
        let set = MissionRoles.set(.worker, found: .init(yours: many))
        XCTAssertTrue(set.overBudget)
        XCTAssertEqual(set.sources[1].rules.count, 900)
        // What doesn't fit a brief is named for the agent to read, never dropped without a word.
        let handed = MissionRoles.handed(set)
        XCTAssertLessThanOrEqual(handed.utf8.count, MissionRoles.handedBytes + 200)
        XCTAssertTrue(handed.contains("read them yourself in ~/.coral/roles/worker.md"))
    }

    func testRepoRulesPastTheCapPointAtTheCommitNeverTheBranch() {
        let many = (1...900).map { "- rule \($0) has ten words in it for sure, really yes." }.joined(separator: "\n")
        let commit = String(repeating: "c", count: 40)
        let set = MissionRoles.set(.reviewer, found: .init(shared: ["AGENTS.md": "## Review\n" + many], commit: commit))
        let handed = MissionRoles.handed(set)
        XCTAssertTrue(handed.contains("`git show \(commit):AGENTS.md` (AGENTS.md › Review)"))
        // With no commit read, there's nothing safe to point at: the source isn't named as a file to read.
        let unpinned = MissionRoles.handed(MissionRoles.set(.reviewer, found: .init(shared: ["AGENTS.md": "## Review\n" + many])))
        XCTAssertFalse(unpinned.contains("read them yourself"))
    }

    func testAStepBranchIsKnown() {
        XCTAssertTrue(MissionRoleFiles.isStepBranch("coral/1a2b3c4d/api"))
        XCTAssertFalse(MissionRoleFiles.isStepBranch("main"))
        XCTAssertFalse(MissionRoleFiles.isStepBranch("coral/x"))
    }

    func testMakeWritesAHeaderThatIsNoRule() throws {
        let home = try temp()
        let file = try MissionRoleFiles.make(.worker, to: .yours, repo: nil, home: home)
        XCTAssertEqual(MissionRoles.rules(in: try String(contentsOf: file, encoding: .utf8)), [])
    }

    // MARK: Citing

    func testANoteNamesOnlyARuleTheSetHolds() {
        let set = MissionRoles.set(.reviewer, found: .init(yours: "- No secrets in client code."))
        XCTAssertEqual(MissionRoles.cited(in: "Secret read on the client [you.reviewer.1]", set: set)?.kind, .yours)
        XCTAssertEqual(MissionRoles.cited(in: "[see] it [coral.reviewer.2]", set: set)?.id, "coral.reviewer.2")
        XCTAssertNil(MissionRoles.cited(in: "Retry loop has no cap [own call]", set: set))
        XCTAssertNil(MissionRoles.cited(in: "Made up [you.reviewer.9]", set: set))
        XCTAssertEqual(MissionRoles.Kind.yours.citation, "Your rule")
    }

    // MARK: Saving a rule

    func testAnOfferIsOneLineWhenThenExcept() {
        let offer = MissionRoles.Offer(when: "code formats a price", then: "use money.format(), never toFixed.",
                                       except: "test fixtures")
        XCTAssertEqual(offer.line, "When code formats a price, use money.format(), never toFixed. Except test fixtures.")
        XCTAssertEqual(MissionRoles.Offer(when: "# a\nb", then: "- c", except: "").line, "When a b, c.")
        XCTAssertFalse(MissionRoles.Offer(when: " ", then: "x", except: nil).isComplete)
    }

    func testASameWhenWithAnotherThenIsAConflict() {
        let offer = MissionRoles.Offer(when: "Code formats a price", then: "use money.format()", except: nil)
        let existing = ["When code formats a price, round half up.", "Other."]
        XCTAssertEqual(MissionRoles.conflict(offer, existing: existing), existing[0])
        XCTAssertNil(MissionRoles.conflict(offer, existing: [offer.line]))
    }

    func testSavingMakesTheFileWithAHeaderThenAdds() throws {
        let home = try temp()
        let offer = MissionRoles.Offer(when: "a", then: "b", except: nil)
        let file = try MissionRoleFiles.save(offer, role: .reviewer, to: .yours, repo: nil, home: home)
        try MissionRoleFiles.save(.init(when: "c", then: "d", except: "e"), role: .reviewer, to: .yours, repo: nil, home: home)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Reviewer rules"))
        XCTAssertEqual(MissionRoles.rules(in: text), ["When a, b.", "When c, d. Except e."])
        XCTAssertEqual(MissionRoleFiles.readYours(.reviewer, home: home), text)
        var info = stat()
        XCTAssertEqual(lstat(MissionRoleFiles.yoursFolder(home: home).path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
    }

    func testALinkedRolesFolderOrFileIsRefused() throws {
        let repo = try temp(), elsewhere = try temp()
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".coral"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent(".coral/roles"), withDestinationURL: elsewhere)
        let offer = MissionRoles.Offer(when: "a", then: "b", except: nil)
        XCTAssertThrowsError(try MissionRoleFiles.save(offer, role: .worker, to: .repo, repo: repo.path, home: try temp()))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])

        let repo2 = try temp()
        let roles = repo2.appendingPathComponent(".coral/roles")
        try FileManager.default.createDirectory(at: roles, withIntermediateDirectories: true)
        let target = elsewhere.appendingPathComponent("victim.txt")
        try "keep".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: roles.appendingPathComponent("worker.md"), withDestinationURL: target)
        XCTAssertThrowsError(try MissionRoleFiles.save(offer, role: .worker, to: .repo, repo: repo2.path, home: try temp()))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "keep")
    }

    // MARK: Reading the repo from its commit

    func testOnlyRegularBlobsWithinTheCapAreRead() {
        let hash = String(repeating: "a", count: 40)
        let text = "100644 blob \(hash)     12\tAGENTS.md\0"
            + "120000 blob \(hash)     12\t.coral/roles/worker.md\0"
            + "100644 blob \(hash) 999999\tREVIEW.md\0"
            + "040000 tree \(hash)      -\t.coral\0"
        XCTAssertEqual(MissionRoleFiles.committedEntries(text).map(\.path), ["AGENTS.md"])
    }

    func testTheRepoIsReadFromItsCommitNotTheWorkingTree() async throws {
        let repo = try temp()
        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", repo.path, "-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false"] + args
            p.environment = ["HOME": repo.path, "PATH": "/usr/bin:/bin"]
            try p.run(); p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, args.joined(separator: " "))
        }
        try git("init", "-q", "-b", "main")
        let file = repo.appendingPathComponent(".coral/roles/worker.md")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "- committed rule\n".write(to: file, atomically: true, encoding: .utf8)
        try "## Review\n- agents review\n".write(to: repo.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try git("add", ".")
        try git("commit", "-q", "-m", "rules")
        try "- a branch's own rule\n".write(to: file, atomically: true, encoding: .utf8)

        let read = await MissionRoleFiles.read(projectFolder: repo.path, home: try temp())
        XCTAssertEqual(read.branch, "main")
        XCTAssertEqual(read.found[.worker]?.roleFile, "- committed rule\n")
        let reviewer = MissionRoles.set(.reviewer, found: try XCTUnwrap(read.found[.reviewer]))
        XCTAssertEqual(reviewer.sources.last?.label, "AGENTS.md › Review")
    }

    // MARK: The brief

    func testAWorkersBriefCarriesItsRules() throws {
        let t0 = Date()
        let mission = try Mission(MissionRecord(id: "m1", projectID: "p", title: "Billing", state: "running", shape: "split",
                                                created: t0, updated: t0))
        let step = try MissionStep(MissionStepRecord(id: "s1", missionID: "m1", position: 0, title: "API", state: "queued",
                                                     scope: ["api"], created: t0, updated: t0))
        let rules = MissionRoles.handed(MissionRoles.set(.worker, found: .init(yours: "- Small commits.")))
        let brief = MissionTools.brief(mission: mission, step: step, key: "api", steps: [step], leadWords: nil,
                                       roleRules: rules)
        XCTAssertTrue(brief.contains("[you.worker.1] Small commits."))
        XCTAssertFalse(MissionTools.brief(mission: mission, step: step, key: "api", steps: [step], leadWords: nil)
            .contains("Rules for you"))
    }

    // MARK: Trust

    func testTrustCountsThisWeekAndTheWeekBefore() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let day: TimeInterval = 86_400
        let events: [(MissionRoles.Event, Date)] = [
            (.noteActed, now - 1 * day), (.noteSkipped, now - 2 * day), (.sentBack, now - 3 * day),
            (.noteActed, now - 8 * day), (.reverted, now - 9 * day), (.noteActed, now - 20 * day),
            (.noteActed, now + day),
        ]
        let (this, last) = MissionRoles.trust(events, now: now)
        XCTAssertEqual(this, MissionRoles.Week(acted: 1, notes: 2, sentBack: 1, reverts: 0))
        XCTAssertEqual(last, MissionRoles.Week(acted: 1, notes: 1, sentBack: 0, reverts: 1))
    }

    // MARK: Helpers

    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.resolvingSymlinksInPath()
    }
}
#endif
