#if MISSIONS
import GRDB
import XCTest
@testable import CoralTerminal

/// MS3.8: Undo splits and Edits kept as the person's taste, and the shaper reading them.
final class MissionTasteTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    /// Enough files in api/ and web/ that the shaper would split them.
    private let files = ["api/a.ts", "api/b.ts", "api/c.ts", "web/a.tsx", "web/b.tsx", "web/c.tsx"]
    private let split = [MissionShaper.Step(key: "api", scope: ["api/"], waitsFor: nil),
                         MissionShaper.Step(key: "web", scope: ["web"], waitsFor: nil)]

    private func undo(_ project: String = "P", _ folders: [String] = ["api", "web"]) -> MissionTaste.Note {
        .init(kind: .undoSplit, project: project, folders: folders)
    }

    // MARK: The same kind

    func testTheSameKindIsTheSortedFolderSet() {
        XCTAssertEqual(MissionTaste.folders([["web/"], ["api", "api/"]]), ["api", "web"])
        XCTAssertEqual(MissionTaste.folders([["web"], ["."]]), ["."])
        XCTAssertEqual(MissionTaste.words(["api", "web"]), "api/ + web/")
        XCTAssertEqual(MissionTaste.words(["."]), "the whole project")
    }

    func testOneUndoIsNotARuleYet() {
        XCTAssertEqual(MissionTaste.rules([undo()]), [])
    }

    func testTwoUndosOfTheSameKindMakeARule() {
        XCTAssertEqual(MissionTaste.rules([undo(), undo()]), [.init(project: "P", folders: ["api", "web"], times: 2)])
    }

    func testOtherFoldersOrProjectsDontAddUp() {
        XCTAssertEqual(MissionTaste.rules([undo(), undo("P", ["api", "db"]), undo("Q")]), [])
    }

    func testAMergingEditCountsLikeAnUndoAndAnAgentChangeDoesnt() {
        let merge = MissionTaste.Note(kind: .editMerge, project: "P", folders: ["api", "web"])
        let agent = MissionTaste.Note(kind: .editAgent, project: "P", folders: ["api", "web"], detail: "claude → codex")
        XCTAssertEqual(MissionTaste.rules([undo(), merge]).first?.times, 2)
        XCTAssertEqual(MissionTaste.rules([undo(), agent]), [])
    }

    // MARK: The shaper

    func testTheShaperSplitsWithoutARule() {
        guard case .split = MissionShaper.shape(split, files: files, maxAgents: 3) else { return XCTFail("should split") }
    }

    func testARuleForTheseFoldersHoldsTheSplitAndSaysWhy() {
        let rules = MissionTaste.rules([undo(), undo()])
        let shape = MissionShaper.shape(split, files: files, maxAgents: 3, held: rules)
        XCTAssertEqual(shape, .one(.taste(folders: "api/ + web/", times: 2)))
        XCTAssertEqual(MissionShaper.Reason.taste(folders: "api/ + web/", times: 2).words,
                       "You undid the api/ + web/ split twice: one agent")
        XCTAssertEqual(MissionShaper.Reason.taste(folders: "api/", times: 3).words, "You undid the api/ split 3 times: one agent")
    }

    func testARuleForOtherFoldersLeavesTheSplit() {
        let rules = MissionTaste.rules([undo("P", ["api", "db"]), undo("P", ["api", "db"])])
        guard case .split = MissionShaper.shape(split, files: files, maxAgents: 3, held: rules) else { return XCTFail("should split") }
    }

    func testTruerReasonsComeFirst() {
        let rules = MissionTaste.rules([undo(), undo()])
        let overlap = [MissionShaper.Step(key: "a", scope: ["api"], waitsFor: nil), MissionShaper.Step(key: "b", scope: ["api/x"], waitsFor: nil)]
        guard case .one(.overlap) = MissionShaper.shape(overlap, files: files, maxAgents: 3, held: rules) else { return XCTFail() }
        let chain = [split[0], MissionShaper.Step(key: "web", scope: ["web"], waitsFor: "api")]
        XCTAssertEqual(MissionShaper.shape(chain, files: files, maxAgents: 3, held: rules), .one(.sequential))
    }

    // MARK: From an Edit

    private var mission: Mission {
        try! Mission(MissionRecord(id: "M", projectID: "P", title: "Billing", state: "running", shape: "split",
                                   leadTab: "L", maxAgents: 3, created: t0, updated: t0, atOnce: 2))
    }

    private func step(_ key: String, _ position: Int, _ scope: [String], agent: String = "claude", model: String? = nil) -> MissionStep {
        try! MissionStep(MissionStepRecord(id: "M-\(key)", missionID: "M", position: position, title: key.capitalized,
                                           state: StepState.running.rawValue, scope: scope, agent: agent, model: model,
                                           tabID: "T-\(key)", worktree: "/wt/\(key)", created: t0, updated: t0))
    }

    private var steps: [MissionStep] { [step("api", 0, ["api"]), step("web", 1, ["web"]), step("docs", 2, ["docs"])] }

    func testAnEditThatTakesInARemovedStepsFoldersIsAMerge() {
        var draft = MissionEdit.draft(mission: mission, steps: steps)
        draft.steps[0].folders = "api/, web/"
        draft.steps.remove(at: 1)
        XCTAssertEqual(MissionTaste.notes(fromEdit: draft, original: steps, project: "P"),
                       [.init(kind: .editMerge, project: "P", folders: ["api", "web"])])
    }

    func testRemovingAStepWithoutTakingItsFoldersIsNoMerge() {
        var draft = MissionEdit.draft(mission: mission, steps: steps)
        draft.steps.remove(at: 1)
        XCTAssertEqual(MissionTaste.notes(fromEdit: draft, original: steps, project: "P"), [])
    }

    func testAWholeProjectStepTakesInEveryRemovedStep() {
        var draft = MissionEdit.draft(mission: mission, steps: steps)
        draft.steps[0].folders = "."
        draft.steps.remove(at: 2)
        draft.steps.remove(at: 1)
        XCTAssertEqual(MissionTaste.notes(fromEdit: draft, original: steps, project: "P").first?.folders, ["api", "docs", "web"])
    }

    func testAnAgentOrModelChangeIsKeptWithWhatItBecame() {
        var draft = MissionEdit.draft(mission: mission, steps: steps)
        draft.steps[1].agent = "codex"
        draft.steps[1].model = "gpt-5"
        XCTAssertEqual(MissionTaste.notes(fromEdit: draft, original: steps, project: "P"),
                       [.init(kind: .editAgent, project: "P", folders: ["web"], detail: "claude → codex gpt-5")])
    }

    func testAnUnchangedEditKeepsNothing() {
        let draft = MissionEdit.draft(mission: mission, steps: steps)
        XCTAssertEqual(MissionTaste.notes(fromEdit: draft, original: steps, project: "P"), [])
    }

    // MARK: Store (the done-when)

    private func database() throws -> TerminalDatabase { try TerminalDatabase(writer: try DatabaseQueue()) }

    func testTwoUndoSplitsOfTheSameKindStopThatSplit() throws {
        let db = try database()
        try db.keepTaste([undo()], mission: "M1", at: t0)
        let once = MissionShaper.shape(split, files: files, maxAgents: 3, held: try db.tasteRules())
        guard case .split = once else { return XCTFail("one undo still splits") }
        try db.keepTaste([undo()], mission: "M2", at: t0 + 60)
        XCTAssertEqual(MissionShaper.shape(split, files: files, maxAgents: 3, held: try db.tasteRules()),
                       .one(.taste(folders: "api/ + web/", times: 2)))
    }

    func testForgetErasesTheRuleAndItsNotes() throws {
        let db = try database()
        let agent = MissionTaste.Note(kind: .editAgent, project: "P", folders: ["api", "web"], detail: "claude → codex")
        try db.keepTaste([undo(), undo(), undo("Q"), agent], mission: nil, at: t0)
        let rule = try XCTUnwrap(try db.tasteRules().first)
        try db.forgetTaste(rule)
        XCTAssertEqual(try db.tasteRules(), [])
        XCTAssertEqual(try db.tasteNotes().map(\.kind), [.undoSplit, .editAgent], "other projects and agent notes stay")
    }

    func testUndoChangesAfterAnUndoSplitTakesThatUndoBack() throws {
        let db = try database()
        try db.keepTaste([undo()], mission: "M1", at: t0)
        try db.keepTaste([undo()], mission: "M2", at: t0 + 60)
        try db.unkeepUndoSplit(mission: "M2")
        XCTAssertEqual(try db.tasteRules(), [])
        XCTAssertEqual(try db.tasteNotes().count, 1)
    }
}
#endif
