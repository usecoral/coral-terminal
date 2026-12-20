import XCTest
@testable import CoralTerminal

/// The search box: bold matches, its width, and how it opens and closes.
@MainActor
final class SearchPanelTests: XCTestCase {
    /// The bold pieces of a highlighted string, in order.
    private func bold(_ text: AttributedString) -> [String] {
        text.runs.compactMap { run in
            run.inlinePresentationIntent == .stronglyEmphasized ? String(text[run.range].characters) : nil
        }
    }

    // MARK: highlight

    func testHighlightBoldsTheMatchIgnoringCase() throws {
        let text = SearchPanel.highlight("p95 was 214 ms", query: "P95")
        XCTAssertEqual(bold(text), ["p95"])
        // Characters 0 to 3 bold, the rest plain.
        let first = try XCTUnwrap(text.runs.first)
        XCTAssertEqual(first.inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertEqual(text.characters.distance(from: text.startIndex, to: first.range.lowerBound), 0)
        XCTAssertEqual(text.characters.distance(from: text.startIndex, to: first.range.upperBound), 3)
        XCTAssertEqual(text.runs.count, 2)
        XCTAssertEqual(String(text.characters), "p95 was 214 ms")
    }

    func testHighlightBoldsEveryMatch() {
        let text = SearchPanel.highlight("p95 p95", query: "p95")
        XCTAssertEqual(bold(text), ["p95", "p95"])
        XCTAssertEqual(String(text.characters), "p95 p95")
    }

    func testHighlightMatchesDoNotOverlap() {
        let text = SearchPanel.highlight("aaa", query: "aa")
        XCTAssertEqual(String(text.characters), "aaa")
        // One match, then the rest from its end: "aa" bold, the last "a" plain.
        XCTAssertEqual(text.runs.map { String(text[$0.range].characters) }, ["aa", "a"])
    }

    func testHighlightWithAnEmptyQueryBoldsNothing() {
        XCTAssertEqual(bold(SearchPanel.highlight("p95 was 214 ms", query: "")), [])
        XCTAssertEqual(bold(SearchPanel.highlight("p95 was 214 ms", query: "   ")), [])
    }

    func testHighlightIgnoresDiacritics() {
        XCTAssertEqual(bold(SearchPanel.highlight("café", query: "cafe")), ["café"])
    }

    // MARK: width

    func testWidthIsAtLeast560AndKeptInsideTheWindow() {
        XCTAssertEqual(SearchPanel.width(windowWidth: 1000), 560)
        XCTAssertEqual(SearchPanel.width(windowWidth: 3000), 560)
        XCTAssertEqual(SearchPanel.width(windowWidth: 500), 484)
    }

    // MARK: WorkspaceUI

    private func makeUI() throws -> WorkspaceUI {
        let suite = "SearchPanelTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    func testOpenSearchClearsTheQueryAndSelection() throws {
        let ui = try makeUI()
        ui.searchQuery = "p95"
        ui.searchSelection = 3
        ui.openSearch()
        XCTAssertTrue(ui.searchShown)
        XCTAssertEqual(ui.searchQuery, "")
        XCTAssertEqual(ui.searchSelection, 0)
    }

    func testOpenSearchClosesAnOpenDropdown() throws {
        let ui = try makeUI()
        ui.toggleTopMenu(.servers)
        ui.openSearch()
        XCTAssertNil(ui.topMenu)
        XCTAssertTrue(ui.searchShown)
    }

    func testOpeningADropdownClosesTheSearch() throws {
        let ui = try makeUI()
        ui.openSearch()
        ui.toggleTopMenu(.needs)
        XCTAssertFalse(ui.searchShown)
        XCTAssertEqual(ui.topMenu, .needs)
    }

    func testCloseSearchHidesItAndAsksForTheTerminal() throws {
        let ui = try makeUI()
        ui.openSearch()
        let before = ui.terminalFocusRequest
        ui.closeSearch()
        XCTAssertFalse(ui.searchShown)
        XCTAssertEqual(ui.terminalFocusRequest, before + 1)
    }

    // MARK: Keys and opening

    func testMoveIsClampedToTheResults() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.openSearch()
        let count = SearchPanel.list(model: model, ui: ui).order.count
        XCTAssertGreaterThan(count, model.search("").order.count, "⌘K lists suggestions over the tabs")
        SearchPanel.move(-1, model: model, ui: ui)
        XCTAssertEqual(ui.searchSelection, 0)
        for _ in 0..<(count + 3) { SearchPanel.move(1, model: model, ui: ui) }
        XCTAssertEqual(ui.searchSelection, max(count - 1, 0))
    }

    func testOpeningATabClosesTheSearchAndSelectsIt() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        let menus = TabMenus(actions: model.actions, ui: ui)
        let tab = try XCTUnwrap(model.tabs.first { $0.projectID != model.selectedProjectID })
        ui.openSearch()
        SearchPanel.open(.tab(tab.id), actions: model.actions, ui: ui, menus: menus)
        XCTAssertFalse(ui.searchShown)
        XCTAssertEqual(model.selectedTabID, tab.id)
    }

    func testAClosedSessionKeepsTheSearchOpen() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        let menus = TabMenus(actions: model.actions, ui: ui)
        guard let hit = model.sessionHits.first(where: { $0.tabID == nil }) else { return }
        ui.openSearch()
        SearchPanel.open(.session(hit.id), actions: model.actions, ui: ui, menus: menus)
        XCTAssertTrue(ui.searchShown)
    }

    func testASessionWhoseTabIsGoneKeepsTheSearchOpen() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        let menus = TabMenus(actions: model.actions, ui: ui)
        let hit = try XCTUnwrap(model.sessionHits.first { $0.tabID != nil })
        model.closeTab(try XCTUnwrap(hit.tabID))
        let selected = model.selectedTabID
        ui.openSearch()
        SearchPanel.open(.session(hit.id), actions: model.actions, ui: ui, menus: menus)
        XCTAssertTrue(ui.searchShown)
        XCTAssertEqual(model.selectedTabID, selected)
    }

    func testNoMatchesSelectsNothing() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.openSearch()
        ui.searchQuery = "zzzz-nothing-matches"
        XCTAssertNil(SearchPanel.selected(in: SearchPanel.list(model: model, ui: ui), ui: ui))
    }

    // MARK: ⌘K's actions (P0.2)

    /// What ⌘K never lists, and why: results reach these, the box is itself, menus alone run clipboard.write, and
    /// recipe.save isn't in this build.
    private static let reachedElsewhere: Set<CoralAction.Name> = [
        .tabFocus, .projectSwitch, .projectJump, .searchOpen, .searchFind, .clipboardWrite, .recipeSave,
        // By a node's id in the layout's file: a view's button, a key or the command line runs these.
        .layoutShow, .layoutHide, .layoutToggle, .layoutSelect, .layoutResize,
        // By a layout's file name: "Choose a layout" lists them as a person reads them (L9).
        .layoutUse,
        // By a server's row (T6.4): the Servers list, the Overview and the inspector.
        .serverStop, .serverStart, .serverOpen, .serverPreview,
        // By a layout's list of agents (L12): what its agent block shows.
        .agentFocus, .agentNext, .agentPrevious,
        // A place in a list or an order of tabs: a drag, ⌥⌘↑ ↓, a view's button or the command line gives them.
        .tabMove, .agentsOrder,
        // K3+: a project's place is its menu's Shortcut, a mod opens where Move a mod moves it, a whole layout is a
        // file, Hide is the app menu's ⌘H.
        .projectMove, .yoursOpen, .layoutSet, .appHide,
        // K3++: Settings › Keyboard shortcuts is Open Settings, What's new is About's, the peek's Esc and a panel's ×.
        .appHelp, .appWhatsNew, .overlayClose,
        // T2.12: the tab menu's own, for the tab it opened on; never by name.
        .tabCloseOthers, .tabCloseAfter,
        // AS9: Keep in the list is the tab menu's own tick.
        .tabKeep,
    ]

    func testCommandKListsTheActionsRegistry() {
        let listed = Set(CommandList.all.map(\.name))
        XCTAssertEqual(listed, Set(CoralAction.Name.allCases).subtracting(Self.reachedElsewhere),
                       "⌘K shows the same list as the actions registry")
        // EV4: the person's own pick in ⌘K opens it, though `project.env` never runs by name; `sql.open` the same (T5.5),
        // `screenshot.take` (T5.21 phase 4), and Rate Coral Terminal (Figma RV5).
        XCTAssertTrue(listed.subtracting([.projectEnv, .sqlOpen, .screenshotTake, .appRate]).allSatisfy(\.byName),
                      "only actions that run by name")
        let titles = CommandList.all.map(\.title)
        XCTAssertEqual(Set(titles).count, titles.count, "titles are unique")
    }

    func testEveryListedActionRunsWhenItCan() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        for item in CommandList.all where CommandList.available(item, in: model) {
            if let pick = item.pick {
                let choice = try XCTUnwrap(CommandList.choices(pick, in: model).first, item.title)
                XCTAssertNotNil(CommandList.action(item, choice: choice.id, in: model), item.title)
            } else {
                XCTAssertNotNil(CommandList.action(item, in: model), item.title)
            }
        }
    }

    func testFindListsNoActions() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.openSearch(commands: false)
        XCTAssertEqual(SearchPanel.list(model: model, ui: ui).commands, [])
        ui.searchQuery = "new"
        XCTAssertEqual(SearchPanel.list(model: model, ui: ui).commands, [])
        XCTAssertEqual(SearchPanel.placeholder(ui), "Search tabs, projects and sessions")
    }

    func testEmptyCommandKSuggestsThreeActionsFirst() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.openSearch()
        let list = SearchPanel.list(model: model, ui: ui)
        XCTAssertEqual(list.commands.count, CommandList.suggestionCount)
        XCTAssertEqual(list.commands.first?.name, .agentNew)
        XCTAssertEqual(SearchPanel.selected(in: list, ui: ui), .command(.agentNew))
    }

    func testSuggestionsPutWhatWasRunFromCommandKFirst() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.countCommandUse(.tabPin)
        ui.countCommandUse(.tabPin)
        ui.countCommandUse(.sidebarToggle)
        let names = CommandList.suggestions(uses: ui.commandUses, in: model).map(\.name)
        XCTAssertEqual(names, [.tabPin, .sidebarToggle, .agentNew])
    }

    func testAQueryThatNamesAnActionPutsActionsFirst() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        ui.openSearch()
        ui.searchQuery = "rena"
        let list = SearchPanel.list(model: model, ui: ui)
        XCTAssertTrue(list.commandsLead)
        XCTAssertEqual(list.commands.first?.name, .tabRename)
        XCTAssertEqual(list.order.first, .command(.tabRename))
    }

    func testAnInsideMatchKeepsResultsFirstAndCapsActions() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        // "ide" is inside "sidebar" and "hide" but starts no word: results lead.
        let (items, lead) = CommandList.matches("ide", in: model)
        XCTAssertFalse(lead)
        XCTAssertLessThanOrEqual(items.count, CommandList.mixedLimit)
        XCTAssertEqual(CommandList.score(CommandList.entry(for: .sidebarToggle)!, query: "ide"), 1)
        XCTAssertEqual(CommandList.score(CommandList.entry(for: .tabRename)!, query: "tab"), 2)
        XCTAssertEqual(CommandList.score(CommandList.entry(for: .tabRename)!, query: "rename"), 3)
        XCTAssertEqual(CommandList.score(CommandList.entry(for: .splitSwap)!, query: "split"), 1)
        XCTAssertNil(CommandList.score(CommandList.entry(for: .tabRename)!, query: "zzz"))
    }

    func testSplitActionsShowOnlyWithAPair() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let swap = try XCTUnwrap(CommandList.entry(for: .splitSwap))
        XCTAssertNil(model.split(of: model.selectedTabID))
        XCTAssertFalse(CommandList.available(swap, in: model))
        let other = try XCTUnwrap(model.sidebarOrder(model.selectedProjectID).first { $0.id != model.selectedTabID })
        XCTAssertTrue(model.actions.perform(.splitWith(try XCTUnwrap(model.selectedTabID), other.id)))
        XCTAssertTrue(CommandList.available(swap, in: model))
    }

    func testRunningAnActionClosesTheBoxAndGoesThroughTheDispatcher() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        let actions = model.actions
        var performed: [CoralAction] = []
        actions.performed = { performed.append($0) }
        let tab = try XCTUnwrap(model.selectedTabID)
        ui.openSearch()
        ui.searchQuery = "pin"
        SearchPanel.openSelected(actions: actions, ui: ui, menus: TabMenus(actions: actions, ui: ui))
        XCTAssertEqual(performed, [.tabPin(tab)])
        XCTAssertFalse(ui.searchShown)
        XCTAssertEqual(ui.commandUses[.tabPin], 1)
    }

    func testAnActionWithATargetTakesASecondStep() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        let actions = model.actions
        var performed: [CoralAction] = []
        actions.performed = { performed.append($0) }
        let tab = try XCTUnwrap(model.selectedTab)
        let move = try XCTUnwrap(CommandList.entry(for: .tabFile))
        ui.openSearch()
        ui.searchQuery = "move to"
        SearchPanel.run(move, actions: actions, ui: ui)
        XCTAssertEqual(ui.searchStep, move)
        XCTAssertEqual(ui.searchQuery, "", "the field empties for the target")
        XCTAssertEqual(SearchPanel.placeholder(ui), "Which group?")
        let list = SearchPanel.list(model: model, ui: ui)
        XCTAssertEqual(list.commands, [])
        XCTAssertFalse(list.choices.contains { $0.id == tab.groupID }, "not the group it is in")

        // ⌫ on the empty field goes back; typed text keeps ⌫ for the field.
        ui.searchQuery = "x"
        XCTAssertFalse(SearchPanel.stepBack(ui: ui))
        ui.searchQuery = ""
        XCTAssertTrue(SearchPanel.stepBack(ui: ui))
        XCTAssertNil(ui.searchStep)

        SearchPanel.run(move, actions: actions, ui: ui)
        let target = try XCTUnwrap(SearchPanel.list(model: model, ui: ui).choices.first)
        SearchPanel.openSelected(actions: actions, ui: ui, menus: TabMenus(actions: actions, ui: ui))
        XCTAssertEqual(performed, [.tabFile(tab.id, group: target.id.isEmpty ? nil : target.id, announce: .canvas)])
        XCTAssertFalse(ui.searchShown)
        XCTAssertEqual(ui.searchStep, move, "the card fades out as it was")
        ui.openSearch()
        XCTAssertNil(ui.searchStep, "opening again starts over")
    }

    func testOverviewListsNothingForTheTabItCovers() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        for name in [CoralAction.Name.tabClose, .tabRename, .tabPin, .splitNew, .tabFile, .agentFace] {
            let item = try XCTUnwrap(CommandList.entry(for: name))
            XCTAssertTrue(CommandList.available(item, in: model), name.rawValue)
            XCTAssertFalse(CommandList.available(item, in: model, tabShown: false), name.rawValue)
        }
        XCTAssertTrue(CommandList.available(try XCTUnwrap(CommandList.entry(for: .agentNew)), in: model,
                                            tabShown: false))
    }

    func testARefusedActionGivesTheKeyboardBackAndIsNotCounted() throws {
        let ui = try makeUI()
        let model = WorkspaceModel(source: SampleWorkspace())
        // No window: New tab is refused.
        let item = try XCTUnwrap(CommandList.entry(for: .tabNew))
        ui.openSearch()
        let before = ui.terminalFocusRequest
        SearchPanel.run(item, actions: model.actions, ui: ui)
        XCTAssertFalse(ui.searchShown)
        XCTAssertNil(ui.commandUses[.tabNew])
        XCTAssertEqual(ui.terminalFocusRequest, before + 1)
    }

    func testMoveUpAndDownStopAtTheEnds() throws {
        let model = WorkspaceModel(source: SampleWorkspace())
        let order = model.visibleTabOrder()
        let first = try XCTUnwrap(order.first), last = try XCTUnwrap(order.last)
        XCTAssertTrue(model.actions.perform(.tabFocus(first)))
        XCTAssertFalse(CommandList.canMove(-1, in: model))
        XCTAssertTrue(CommandList.canMove(1, in: model))
        XCTAssertTrue(model.actions.perform(.tabFocus(last)))
        XCTAssertFalse(CommandList.canMove(1, in: model))
    }

    func testTheOtherKeySwitchesTheOpenBox() throws {
        let ui = try makeUI()
        ui.openSearch(commands: false)
        ui.searchQuery = "new"
        ui.setSearchCommands(true)
        XCTAssertTrue(ui.searchShown)
        XCTAssertTrue(ui.searchCommands)
        XCTAssertEqual(ui.searchQuery, "new", "what's typed stays")
    }
}
