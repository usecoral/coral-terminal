#if MISSIONS
import XCTest
@testable import CoralTerminal

/// MS3.5: the plan's reading pane. Sections and outline from plan.md, the step cards in M1.4's place, the words, the
/// Markdown that Save to repo and Export write, Save to repo's file, and the lead's note after an edit.
final class MissionPlanDocumentTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    private var mission: Mission {
        try! Mission(MissionRecord(id: "M", projectID: "P", title: "Stripe billing", state: "running", shape: "split",
                                   leadTab: "L", planVersion: 2, maxAgents: 3, created: t0, updated: t0, atOnce: 2))
    }

    private var steps: [MissionStep] {
        [try! MissionStep(MissionStepRecord(id: "M-web", missionID: "M", position: 0, title: "Checkout page",
                                            state: "running", scope: ["web"], agent: "claude", model: "Opus 5.5 · high",
                                            tabID: "T1", created: t0, updated: t0)),
         try! MissionStep(MissionStepRecord(id: "M-api", missionID: "M", position: 1, title: "Webhooks", state: "queued",
                                            scope: ["api"], agent: "codex", created: t0, updated: t0))]
    }

    private func document(_ markdown: String, briefs: [String: String] = ["M-web": "- Page at /billing"]) -> MissionPlanDocument {
        MissionPlanDocument(markdown: markdown, mission: mission, steps: steps, briefs: briefs,
                            agents: ["M-web": "Claude 1"], lead: "Claude 3", path: "~/x/M/plan.md")
    }

    private let plan = """
        # Stripe billing

        ## Goal

        Paid plans.

        ## Approach

        Two writers.

        ```md
        ## not a heading
        ```

        ### A detail

        More.

        ## Steps

        1. web
        2. api

        ## Risks

        Keep the secret on the server.

        ## Not in this plan

        Invoices.
        """

    func testTheOutlineIsM14s() {
        let d = document(plan)
        XCTAssertEqual(d.title, "Stripe billing")
        XCTAssertEqual(d.outline.map(\.words), ["Goal", "Approach", "1 · Checkout page", "2 · Webhooks", "Risks", "Not in this plan"])
        XCTAssertEqual(d.bar, "version 2 · by Claude 3")
        XCTAssertEqual(d.footer, "Saved in Coral (~/x/M/plan.md), not in your repo. Edits go to Claude 3 as data.")
    }

    func testAHeadingInAFenceAndDeeperHeadingsStayInTheirSection() {
        let parsed = MissionPlanDocument.parse(plan)
        let approach = parsed.sections.first { $0.heading == "Approach" }
        XCTAssertTrue(approach?.body.contains("## not a heading") == true)
        XCTAssertTrue(approach?.body.contains("### A detail") == true)
    }

    func testStepCardsSayWhatEachAgentGets() {
        let d = document(plan)
        let cards = d.sections.compactMap { if case .step(let s) = $0.kind { s } else { nil } }
        XCTAssertEqual(cards.map(\.note), ["This brief is what Claude 1 gets, at every start.",
                                           "This brief is what its agent gets, at every start."])
        XCTAssertEqual(cards.map(\.brief), ["- Page at /billing", nil])
        XCTAssertEqual(cards.map(\.folders), ["web/", "api/"])
    }

    func testStepCardsGoBeforeTheRisksOrAtTheEnd() {
        let noSteps = "## Goal\n\nX\n\n## Risks\n\nY"
        XCTAssertEqual(document(noSteps).outline.map(\.words), ["Goal", "1 · Checkout page", "2 · Webhooks", "Risks"])
        XCTAssertEqual(document("## Goal\n\nX").outline.map(\.words), ["Goal", "1 · Checkout page", "2 · Webhooks"])
        // No plan.md: the mission's title, and the cards alone.
        let empty = document("")
        XCTAssertEqual(empty.title, "Stripe billing")
        XCTAssertEqual(empty.outline.map(\.words), ["1 · Checkout page", "2 · Webhooks"])
    }

    func testWordsBeforeTheFirstHeadingHaveNoOutlineEntry() {
        let d = document("# T\n\nIntro words.\n\n## Goal\n\nX")
        XCTAssertEqual(d.sections.first?.kind, .markdown(heading: nil, body: "Intro words."))
        XCTAssertEqual(d.outline.first?.words, "Goal")
    }

    func testExportIsTheDocumentAsShown() {
        let out = document(plan).exported
        XCTAssertTrue(out.hasPrefix("# Stripe billing\n\n## Goal\n\nPaid plans."))
        XCTAssertTrue(out.contains("### 1 · Checkout page (web/, Opus 5.5 · high)\n\n- Page at /billing"))
        XCTAssertTrue(out.contains("### 2 · Webhooks (api/, Codex)\n\n_No brief from the lead"))
        XCTAssertFalse(out.contains("## Steps"), "the lead's step list becomes the cards")
        XCTAssertLessThan(out.range(of: "### 2 · Webhooks")!.lowerBound, out.range(of: "## Risks")!.lowerBound)
    }

    func testRepoPath() {
        XCTAssertEqual(MissionPlanDocument.repoPath(title: "Stripe billing!", taken: []), "docs/plans/stripe-billing.md")
        XCTAssertEqual(MissionPlanDocument.repoPath(title: "Stripe billing", taken: ["docs/plans/stripe-billing.md"]),
                       "docs/plans/stripe-billing-2.md")
        XCTAssertEqual(MissionPlanDocument.repoPath(title: "../../etc", taken: []), "docs/plans/etc.md")
        XCTAssertEqual(MissionPlanDocument.repoPath(title: "שלום", taken: []), "docs/plans/plan.md")
    }

    func testTheLeadHearsWhatThePersonChangedAsData() {
        let note = MissionPlanDocument.editNote(old: "## Goal\n\nA\n\n## Risks", new: "## Goal\n\nB\n\n## Risks\n\n```x```",
                                                path: "/p/plan.md")
        XCTAssertTrue(note.hasPrefix("The person edited the plan's Markdown in Coral (/p/plan.md)."))
        XCTAssertTrue(note.contains("- A\n"))
        XCTAssertTrue(note.contains("+ B\n"))
        XCTAssertEqual(note.components(separatedBy: "```").count, 3, "the person's fences can't close Coral's block")
        let long = MissionPlanDocument.editNote(old: "", new: String(repeating: "line\n", count: 2000), path: "p", cap: 100)
        XCTAssertTrue(long.contains("… (more: read the file)"))
    }

    // MARK: Save to repo

    private func project() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testSaveToRepoWritesANewFileAndNeverOverwrites() throws {
        let root = try project()
        XCTAssertEqual(try MissionFiles.saveToRepo("one", title: "Stripe billing", project: root.path), "docs/plans/stripe-billing.md")
        XCTAssertEqual(try MissionFiles.saveToRepo("two", title: "Stripe billing", project: root.path), "docs/plans/stripe-billing-2.md")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("docs/plans/stripe-billing.md"), encoding: .utf8), "one")
        let mode = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("docs/plans/stripe-billing-2.md").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o644)
    }

    func testSaveToRepoWritesNothingThroughALink() throws {
        let root = try project()
        let outside = try project()
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("docs"), withDestinationURL: outside)
        XCTAssertThrowsError(try MissionFiles.saveToRepo("x", title: "T", project: root.path)) { error in
            XCTAssertEqual(error as? MissionFiles.RepoSave, .notAFolder("docs"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        // A link in place of the file itself is a name taken, never written through.
        let root2 = try project()
        try FileManager.default.createDirectory(at: root2.appendingPathComponent("docs/plans"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root2.appendingPathComponent("docs/plans/t.md"),
                                                   withDestinationURL: outside.appendingPathComponent("evil.md"))
        XCTAssertEqual(try MissionFiles.saveToRepo("x", title: "T", project: root2.path), "docs/plans/t-2.md")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("evil.md").path))
    }
}
#endif
