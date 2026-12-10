import XCTest
@testable import CoralTerminal

/// T2.6 (screen 6, Figma "New from + · A", picked by the user): 2 or more loose tabs on one branch that isn't the main
/// one get an offer to group them; Group makes the group as one ⌘Z step, Not now puts it off until another tab joins.
@MainActor
final class GroupSuggestionTests: XCTestCase {
    private let project = Project(id: "p", name: "api", path: "/work/api", color: ProjectColor.coral.rgb,
                                  folder: "/work/api")

    private func tab(_ id: String, branch: String, group: String? = nil) -> TabItem {
        TabItem(id: id, projectID: "p", groupID: group, title: "Tab \(id)", kind: .shell, agentName: "Terminal",
                model: nil, branch: branch, status: .idle, detail: "", last: "", next: nil, lastSeen: "now")
    }

    private func model(_ tabs: [TabItem], groups: [TabGroup] = []) -> (WorkspaceModel, CoralActions) {
        let model = WorkspaceModel(source: WorkspaceStore.Snapshot(WorkspaceSnapshot(
            projects: [project], groups: groups, tabs: tabs, asks: [:], inspectors: [:])))
        return (model, CoralActions(model: model))
    }

    func testOffersTheBranchWithTheMostLooseTabs() {
        let g = TabGroup(id: "g", projectID: "p", name: "Release", tint: .green)
        let (model, _) = model([tab("a", branch: "main"), tab("b", branch: "main"),
                                tab("c", branch: "wt/fix"), tab("d", branch: "wt/search-p95"),
                                tab("e", branch: "wt/fix"), tab("f", branch: "wt/search-p95"),
                                tab("g", branch: "wt/search-p95"), tab("h", branch: "wt/search-p95", group: "g")],
                               groups: [g])
        let offer = model.groupSuggestion(in: "p")
        XCTAssertEqual(offer?.branch, "wt/search-p95", "main is never offered; the busiest branch wins")
        XCTAssertEqual(offer?.tabIDs, ["d", "f", "g"], "loose tabs only, in order")
        XCTAssertEqual(offer?.name, "search-p95")
        XCTAssertEqual(GroupSuggestion.name(for: "maya/feature/login"), "login")
    }

    func testNoOfferForOneTabOrTheMainBranch() {
        XCTAssertNil(model([tab("a", branch: "wt/fix"), tab("b", branch: "main"), tab("c", branch: "main")]).0
            .groupSuggestion(in: "p"))
        XCTAssertNil(model([tab("a", branch: ""), tab("b", branch: "")]).0.groupSuggestion(in: "p"))
    }

    func testGroupMakesOneUndoableGroup() throws {
        let (model, actions) = model([tab("x", branch: "main"), tab("a", branch: "wt/fix"), tab("b", branch: "wt/fix")])
        XCTAssertTrue(actions.perform(.groupBranch(tab: "a", name: " Fix login ", announce: .sidebar)))
        let group = try XCTUnwrap(model.groups.first)
        XCTAssertEqual(group.name, "Fix login")
        XCTAssertNotEqual(group.tint, .none)
        XCTAssertEqual(model.tabs(inGroup: group.id).map(\.id), ["a", "b"])
        XCTAssertNil(model.tabs.first { $0.id == "x" }?.groupID, "a tab on another branch stays")
        XCTAssertEqual(model.toast?.text, "Grouped 2 tabs in Fix login")
        XCTAssertNil(model.groupSuggestion(in: "p"), "nothing loose left to offer")

        XCTAssertTrue(actions.perform(.moveUndo))
        XCTAssertTrue(model.groups.isEmpty)
        XCTAssertEqual(model.groupSuggestion(in: "p")?.tabIDs, ["a", "b"])

        XCTAssertTrue(actions.perform(.groupBranch(tab: "a", name: nil, announce: .canvas)))
        XCTAssertEqual(model.groups.first?.name, "fix", "named after the branch")
        XCTAssertFalse(actions.perform(.groupBranch(tab: "x", name: nil, announce: .canvas)), "main isn't grouped")
    }

    func testTabsInTheProjectFolderShareItsCheckoutAndAreNotOffered() {
        let (model, actions) = model([tab("a", branch: "develop"), tab("b", branch: "develop"),
                                      tab("c", branch: "wt/fix"), tab("d", branch: "wt/fix")])
        func launch(_ folder: String, worktree: Bool = false) -> TabLaunch {
            TabLaunch(kind: .shell, agentName: "Terminal", projectFolder: "/work/api", workingFolder: folder,
                      task: "", worktree: worktree ? Worktree(repo: "/work/api", path: folder, branch: "wt/fix") : nil,
                      state: .started)
        }
        actions.setLaunch(launch("/work/api"), for: "a")
        actions.setLaunch(launch("/work/api/"), for: "b")
        actions.setLaunch(launch("/work/api-wt/fix", worktree: true), for: "c")
        actions.setLaunch(launch("/work/api-wt/fix", worktree: true), for: "d")
        XCTAssertEqual(model.groupSuggestion(in: "p")?.branch, "wt/fix",
                       "a checkout on develop is every plain tab's branch, not one to group")
        XCTAssertTrue(model.looseTabs(sharingBranchWith: "a").isEmpty)
    }

    func testATabBesideOneOnAnotherBranchIsLeftOut() {
        let (model, actions) = model([tab("x", branch: "wt/other"), tab("a", branch: "wt/fix"), tab("b", branch: "wt/fix"),
                                      tab("c", branch: "wt/fix")])
        XCTAssertTrue(actions.perform(.splitWith("x", "a")))
        XCTAssertEqual(model.groupSuggestion(in: "p")?.tabIDs, ["b", "c"], "grouping a would part it from x")
        XCTAssertTrue(actions.perform(.groupBranch(tab: "b", name: "  ", announce: .canvas)))
        XCTAssertEqual(model.groups.first?.name, "fix", "a blank name gets the branch's")
        XCTAssertNotNil(model.split(of: "x"), "the pair is still there")
    }

    func testNotNowWaitsForAnotherTabToJoin() {
        let (model, actions) = model([tab("a", branch: "wt/fix"), tab("b", branch: "wt/fix")])
        let offer = try? XCTUnwrap(model.groupSuggestion(in: "p"))
        actions.dismissSuggestion(offer!)
        XCTAssertNil(model.groupSuggestion(in: "p"))
        actions.updateTab("a") { $0.branch = "main" }
        actions.updateTab("a") { $0.branch = "wt/fix" }
        XCTAssertNil(model.groupSuggestion(in: "p"), "the same tabs again: still put off")
        _ = actions.openLaunchedTab(title: "c", kind: .shell, modelName: nil, branch: "wt/fix", in: "p", group: nil,
                                    after: nil)
        XCTAssertEqual(model.groupSuggestion(in: "p")?.tabIDs.count, 3, "a new tab on the branch brings it back")
    }

    func testCommandListOffersItForALooseTabOnASharedBranch() throws {
        let (model, actions) = model([tab("a", branch: "wt/fix"), tab("b", branch: "wt/fix"), tab("c", branch: "main")])
        let item = try XCTUnwrap(CommandList.entry(for: .groupBranch))
        actions.perform(.tabFocus("a"))
        XCTAssertTrue(CommandList.available(item, in: model))
        XCTAssertEqual(CommandList.action(item, in: model), .groupBranch(tab: "a", name: nil, announce: .canvas))
        actions.perform(.tabFocus("c"))
        XCTAssertFalse(CommandList.available(item, in: model))
        XCTAssertEqual(try CoralAction(name: "group.branch", arguments: ["a", "Fix"]),
                       .groupBranch(tab: "a", name: "Fix", announce: .canvas))
    }
}
