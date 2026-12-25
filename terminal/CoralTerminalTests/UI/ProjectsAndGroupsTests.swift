import AppKit
import XCTest
@testable import CoralTerminal

/// T2.5 and R.8 (Figma "Projects and groups · T2.5 + R.8", picked A + C + G): a project renames in place and takes
/// one of the six tile colors, from its header menu, its Projects row or ⌘K; a group header has its own menu with
/// Ungroup and Close tabs…; names and colors are saved.
@MainActor
final class ProjectsAndGroupsTests: XCTestCase {
    private func sample() -> (WorkspaceModel, CoralActions) {
        let model = WorkspaceModel(source: SampleWorkspace())
        return (model, CoralActions(model: model))
    }

    private func menus(_ actions: CoralActions) throws -> TabMenus {
        let suite = "ProjectsAndGroupsTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return TabMenus(actions: actions, ui: WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
    }

    // MARK: Projects

    func testRenameStartsInPlaceAndAnEmptyNameKeepsTheOldOne() throws {
        let (model, actions) = sample()
        let project = try XCTUnwrap(model.selectedProject)
        XCTAssertTrue(actions.perform(.projectRename(project.id, inList: false)))
        XCTAssertEqual(model.renamingProjectID, project.id)
        actions.renameProject(project.id, to: "   ")
        XCTAssertEqual(model.selectedProject?.name, project.name, "an empty name keeps the old one")
        XCTAssertNil(model.renamingProjectID)

        actions.perform(.projectRename(project.id, inList: false))
        actions.renameProject(project.id, to: "  Search  ")
        XCTAssertEqual(model.selectedProject?.name, "Search")
        XCTAssertEqual(model.selectedProject?.path, project.path, "the folder isn't renamed")

        actions.perform(.projectRename(project.id, inList: false))
        actions.cancelProjectRename()
        XCTAssertNil(model.renamingProjectID)
        XCTAssertEqual(model.selectedProject?.name, "Search")
        XCTAssertFalse(actions.perform(.projectRename("nope", inList: false)))

        actions.perform(.projectRename(project.id, inList: true))
        XCTAssertEqual(model.renamingProjectID, project.id)
        XCTAssertTrue(model.renamingProjectInList, "asked for on its row, it renames there")
        actions.cancelProjectRename()
    }

    func testSwitchingProjectsEndsARenameKeepingWhatWasTyped() throws {
        let (model, actions) = sample()
        let here = try XCTUnwrap(model.selectedProject)
        let other = try XCTUnwrap(model.projects.first { $0.id != here.id })
        actions.perform(.projectRename(other.id, inList: false))
        XCTAssertEqual(model.renamingProjectID, other.id, "another project renames in its Projects row")
        actions.perform(.projectSwitch(other.id))
        XCTAssertNil(model.renamingProjectID)
        XCTAssertEqual(model.selectedProject?.name, other.name, "nothing typed, nothing changes")

        actions.perform(.projectRename(other.id, inList: false))
        actions.setProjectDraft("Payments API")
        actions.perform(.projectSwitch(here.id))
        XCTAssertNil(model.renamingProjectID)
        XCTAssertEqual(model.projects.first { $0.id == other.id }?.name, "Payments API",
                       "the switch takes the field away before its click-away can save")

        actions.perform(.projectRename(here.id, inList: false))
        actions.setProjectDraft("Gone")
        actions.cancelProjectRename()
        actions.perform(.projectSwitch(other.id))
        XCTAssertEqual(model.projects.first { $0.id == here.id }?.name, here.name, "Esc drops the draft")
    }

    func testColorIsOneOfTheTileColors() throws {
        let (model, actions) = sample()
        let project = try XCTUnwrap(model.selectedProject)
        XCTAssertTrue(actions.perform(.projectColor(project.id, .teal)))
        XCTAssertEqual(model.selectedProject?.color, ProjectColor.teal.rgb)
        XCTAssertEqual(ProjectColor(ProjectColor.teal.rgb), .teal)
        XCTAssertEqual(ProjectColor.allCases.map(\.rgb), Palette.projects, "the colors new projects take, in order")
        XCTAssertNil(ProjectColor(RGB(hex: 0x123456)), "a color from elsewhere names none")
        XCTAssertEqual(try CoralAction(name: "project.color", arguments: [project.id, "orange"]),
                       .projectColor(project.id, .orange))
        XCTAssertThrowsError(try CoralAction(name: "project.color", arguments: [project.id, "mauve"]))
        XCTAssertFalse(actions.perform(.projectColor("nope", .blue)))
    }

    func testNameAndColorAreSavedAndComeBack() throws {
        let project = Project(id: "folder:/work/api", name: "api", path: "/work/api", color: ProjectColor.coral.rgb,
                              folder: "/work/api")
        let model = WorkspaceModel(source: WorkspaceStore.Snapshot(WorkspaceSnapshot(
            projects: [project], groups: [], tabs: [], asks: [:], inspectors: [:])))
        let actions = CoralActions(model: model)
        actions.perform(.projectRename(project.id, inList: false))
        actions.renameProject(project.id, to: "Payments API")
        actions.perform(.projectColor(project.id, .purple))
        let rows = WorkspaceStore.rows(WorkspaceStore.Live(projects: model.projects, groups: [], tabs: [], launches: [:],
                                                           folders: [:], sessions: [:]), previous: .init())
        let back = try XCTUnwrap(WorkspaceStore.restore(rows, alive: []).snapshot.projects.first)
        XCTAssertEqual(back.name, "Payments API")
        XCTAssertEqual(back.color, ProjectColor.purple.rgb)
        XCTAssertEqual(back.folder, "/work/api")
    }

    // MARK: Groups

    func testUngroupLeavesTheTabsLooseAndUndoPutsItBack() throws {
        let (model, actions) = sample()
        let here = model.selectedProjectID
        let group = try XCTUnwrap(model.groups(in: here).first { model.tabs(inGroup: $0.id).count > 1 })
        let members = model.tabs(inGroup: group.id).map(\.id)
        let looseBefore = model.looseTabs(in: here).map(\.id)
        XCTAssertTrue(actions.perform(.groupUngroup(group.id, announce: .sidebar)))
        XCTAssertNil(model.group(group.id))
        XCTAssertEqual(model.looseTabs(in: here).map(\.id), looseBefore + members, "after the loose ones, in order")
        XCTAssertEqual(model.toast?.text, "Ungrouped \(group.name)")
        XCTAssertEqual(model.toast?.undoesMove, true)

        XCTAssertTrue(actions.perform(.moveUndo))
        XCTAssertEqual(model.group(group.id)?.name, group.name)
        XCTAssertEqual(model.group(group.id)?.tint, group.tint)
        XCTAssertEqual(model.tabs(inGroup: group.id).map(\.id), members)
        XCTAssertFalse(actions.perform(.groupUngroup("nope", announce: .sidebar)))
    }

    func testClosingAGroupGoesToTheWindowToAsk() throws {
        final class Window: CoralActionWindow {
            var ran: [CoralAction] = []
            func run(_ action: CoralAction) -> Bool { ran.append(action); return true }
        }
        let (model, actions) = sample()
        let group = try XCTUnwrap(model.groups.first)
        XCTAssertFalse(actions.perform(.groupClose(group.id)), "no window, nothing closes without asking")
        let window = Window()
        actions.window = window
        XCTAssertTrue(actions.perform(.groupClose(group.id)))
        XCTAssertFalse(actions.perform(.groupClose("nope")))
        XCTAssertEqual(window.ran, [.groupClose(group.id)])
        XCTAssertFalse(model.tabs(inGroup: group.id).isEmpty, "the window closes them, after asking")

        actions.removeGroupIfEmpty(group.id)
        XCTAssertNotNil(model.group(group.id), "a group with tabs stays")
        actions.window = nil
        for tab in model.tabs(inGroup: group.id) { actions.perform(.tabClose(tab.id)) }
        actions.removeGroupIfEmpty(group.id)
        XCTAssertNil(model.group(group.id), "emptied by Close tabs…, it goes")
    }

    func testClosingAGroupsLastTabRemovesTheGroup() throws {
        let (model, actions) = sample()
        let group = try XCTUnwrap(model.groups.first)
        let members = model.tabs(inGroup: group.id).map(\.id)
        XCTAssertFalse(members.isEmpty)
        for id in members.dropLast() {
            actions.perform(.tabClose(id))
            XCTAssertNotNil(model.group(group.id), "a group with tabs left stays")
        }
        actions.perform(.tabClose(members.last!))
        XCTAssertNil(model.group(group.id), "its last tab closed one by one, the group goes")
    }

    func testCloseGroupAskNamesWhoIsStillWorking() {
        func tab(_ name: String, _ status: AgentStatus, title: String? = nil, kind: AgentKind = .claudeCode) -> TabItem {
            TabItem(id: name, projectID: "p", groupID: "g", title: title ?? name, kind: kind, agentName: name, model: nil,
                    branch: "main", status: status, detail: "", last: "", next: nil, lastSeen: "now")
        }
        typealias W = WorkspaceWindowController
        XCTAssertEqual(W.closeGroupTitle("Release 2.0", count: 3), "Close 3 tabs in Release 2.0?")
        XCTAssertEqual(W.closeGroupTitle("Release 2.0", count: 1), "Close the tab in Release 2.0?")
        XCTAssertEqual(W.closeGroupDetail([tab("Claude 1", .working), tab("Codex 2", .done)], worktrees: false),
                       "Claude is still working.")
        XCTAssertEqual(W.closeGroupDetail([tab("Claude 1", .working, title: "Search p95"), tab("Codex 2", .needsYou, title: "Fix auth"),
                                           tab("Claude 3", .working, title: "Changelog")], worktrees: true),
                       "Search p95, Fix auth and Changelog are still working. Worktrees stay on disk.")
        XCTAssertEqual(W.closeGroupDetail([tab("zsh", .working, kind: .shell)], worktrees: false), "",
                       "a busy Terminal isn't an agent at work")
    }

    func testCloseOneTabAsksOnlyWhileItWorks() {
        typealias W = WorkspaceWindowController
        func tab(_ status: AgentStatus, kind: AgentKind = .claudeCode) -> TabItem {
            TabItem(id: "t", projectID: "p", groupID: nil, title: "api", kind: kind, agentName: "Claude 1", model: nil,
                    branch: "main", status: status, detail: "", last: "", next: nil, lastSeen: "now")
        }
        XCTAssertEqual(W.closeAgentLine(tab(.working)), "It's still working. ⇧⌘T brings it back.")
        XCTAssertEqual(W.closeAgentLine(tab(.needsYou)), "It's waiting for you. ⇧⌘T brings it back.")
        XCTAssertNil(W.closeAgentLine(tab(.done)))
        XCTAssertNil(W.closeAgentLine(tab(.idle)))
        XCTAssertNil(W.closeAgentLine(tab(.working, kind: .shell)), "a Terminal is asked about by what it runs")
        XCTAssertNil(W.closeServersLine(0))
        XCTAssertEqual(W.closeServersLine(1), "A server is still running in it. Closing stops it.")
        XCTAssertEqual(W.closeServersLine(2), "2 servers are still running in it. Closing stops them.")
        XCTAssertNil(W.runningCommand(nil), "no foreground: nothing to stop")
        XCTAssertNil(W.runningCommand("zsh"), "the shell at its prompt")
        XCTAssertNil(W.runningCommand("-bash"))
        XCTAssertNil(W.runningCommand("login"))
        XCTAssertEqual(W.runningCommand("npm"), "npm")
        XCTAssertEqual(W.runningCommand("vim"), "vim")
    }

    // MARK: Menus

    func testGroupMenuRunsNamedActions() throws {
        let (model, actions) = sample()
        let group = try XCTUnwrap(model.groups(in: model.selectedProjectID).first)
        let count = model.tabs(inGroup: group.id).count
        let menu = try XCTUnwrap(try menus(actions).groupMenu(for: group.id))
        let named = menu.items.compactMap { $0 as? CoralActionMenuItem }.map(\.coralAction)
        XCTAssertEqual(named, [.groupRename(group.id), .groupToggle(group.id), .groupUngroup(group.id, announce: .sidebar),
                               .groupClose(group.id)])
        XCTAssertNotNil(menu.items.first { $0.title == "Close \(count) tabs…" || $0.title == "Close 1 tab…" })
        XCTAssertTrue(menu.items.last?.view is SwatchRow, "the group colors end the menu")
        XCTAssertNil(try menus(actions).groupMenu(for: "nope"))
    }

    func testProjectMenuInTheHeaderAndInProjects() throws {
        let (model, actions) = sample()
        let project = try XCTUnwrap(model.selectedProject)
        let tabMenus = try menus(actions)
        let header = try XCTUnwrap(tabMenus.projectMenu(for: project.id, inHeader: true))
        let row = try XCTUnwrap(tabMenus.projectMenu(for: project.id, inHeader: false))
        let titles = { (menu: NSMenu) in menu.items.filter { !$0.isSeparatorItem && $0.view == nil }.map(\.title) }
        // K3+: its ⌃ place and Remove from Coral…, above the colors.
        XCTAssertEqual(titles(header), ["Rename…", "Open in Finder", "Environment variables…", "Commands…", "Show by group", "Show by state", "Add project…", "Shortcut",
                                        "Remove from Coral…"])
        XCTAssertEqual(titles(row), ["Rename…", "Open in Finder", "Environment variables…", "Commands…", "Shortcut", "Remove from Coral…"])
        XCTAssertTrue(header.items.last?.view is SwatchRow)
        XCTAssertTrue(row.items.last?.view is SwatchRow)
        XCTAssertEqual((header.items.first as? CoralActionMenuItem)?.coralAction, .projectRename(project.id, inList: false))
        XCTAssertEqual((row.items.first as? CoralActionMenuItem)?.coralAction, .projectRename(project.id, inList: true),
                       "a row's Rename… renames in that row, the current project's too")
        XCTAssertFalse(header.items[1].isEnabled, "a sample project has no folder to show")
    }

    func testSwatchesReadAsButtonsWithTheirNames() throws {
        let row = SwatchRow(project: ProjectColor.blue.rgb) { _ in }
        let labels = try XCTUnwrap(row.accessibilityChildren() as? [NSAccessibilityElement]).map {
            $0.accessibilityLabel() ?? ""
        }
        XCTAssertEqual(labels, ["Coral", "Blue, selected", "Green", "Purple", "Orange", "Teal"])
        let group = SwatchRow(group: .none) { _ in }
        XCTAssertEqual((group.accessibilityChildren() as? [NSAccessibilityElement])?.first?.accessibilityLabel(),
                       "No color, selected")
    }

    // MARK: ⌘K

    func testCommandListHasTheNewActions() throws {
        let (model, _) = sample()
        let project = try XCTUnwrap(model.selectedProject)
        let rename = try XCTUnwrap(CommandList.entry(for: .projectRename))
        XCTAssertTrue(CommandList.available(rename, in: model))
        XCTAssertEqual(CommandList.action(rename, in: model), .projectRename(project.id, inList: false))
        let color = try XCTUnwrap(CommandList.entry(for: .projectColor))
        XCTAssertEqual(CommandList.choices(.projectColor, in: model).map(\.title),
                       ["Coral", "Blue", "Green", "Purple", "Orange", "Teal"])
        XCTAssertEqual(CommandList.action(color, choice: "green", in: model), .projectColor(project.id, .green))

        let ungroup = try XCTUnwrap(CommandList.entry(for: .groupUngroup))
        let close = try XCTUnwrap(CommandList.entry(for: .groupClose))
        let grouped = try XCTUnwrap(model.sidebarOrder(project.id).first { $0.groupID != nil })
        CoralActions(model: model).perform(.tabFocus(grouped.id))
        XCTAssertEqual(CommandList.action(ungroup, in: model),
                       .groupUngroup(try XCTUnwrap(grouped.groupID), announce: .canvas))
        XCTAssertEqual(CommandList.action(close, in: model), .groupClose(try XCTUnwrap(grouped.groupID)))
        XCTAssertTrue(CommandList.takesFocus(.groupClose), "its ask takes the keys")
    }
}
