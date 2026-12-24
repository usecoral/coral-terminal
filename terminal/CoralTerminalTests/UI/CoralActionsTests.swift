import AppKit
import XCTest
@testable import CoralTerminal

/// Plan F.2: every window command is a named action run by one dispatcher; keys and menus call it, and the window's
/// views read the workspace only through `WorkspaceReading`.
@MainActor
final class CoralActionsTests: XCTestCase {
    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    /// Sample arguments for each argument an action takes.
    private func arguments(for name: CoralAction.Name) -> [String] {
        // A scroll takes a place or pages, not both.
        if name == .terminalScroll { return ["top"] }
        if name == .overlayClose { return [CoralAction.overlayPeek] }
        return name.arguments.map { argument in
            switch argument {
            case "tint": "blue"
            case "color": "teal"
            case "place": "2"
            case "mode": SidebarMode.byState.rawValue
            case "sort": AllSort.byState.rawValue
            case "slot": LayoutSlot.sidebar.rawValue
            case "unit": "px"
            case "amount": "300"
            case "index": "1"
            case "kind?": "terminal"
            case "as": "floating"
            case "folder?": "/tmp"
            case "section?": SettingsPage.appearance.rawValue
            case "appearance": "dark"
            case "until?": "indefinitely"
            default: "x"
            }
        }
    }

    // MARK: The list

    func testListsEveryActionAndEachParsesByName() throws {
        let names = CoralAction.Name.allCases.map(\.rawValue)
        XCTAssertEqual(Set(names).count, names.count, "names are unique")
        XCTAssertTrue(names.contains("tab.focus"))
        XCTAssertTrue(names.contains("project.switch"))
        for name in CoralAction.Name.allCases {
            guard name.byName else {
                XCTAssertThrowsError(try CoralAction(name: name.rawValue, arguments: arguments(for: name))) {
                    XCTAssertEqual($0 as? CoralAction.ParseError, .notByName(name.rawValue))
                }
                continue
            }
            // herdr's own names keep its underscore (`app.whats_new`).
            XCTAssertTrue(name.rawValue.range(of: #"^[a-z]+(\.[a-z_]+)+$"#, options: .regularExpression) != nil,
                          name.rawValue)
            let action = try CoralAction(name: name.rawValue, arguments: arguments(for: name))
            // herdr's `app.help` is a name for Settings › Keyboard shortcuts.
            XCTAssertEqual(action.name, name == .appHelp ? .settingsOpen : name)
        }
    }

    func testWrongNamesAndArgumentsAreRefused() {
        XCTAssertThrowsError(try CoralAction(name: "tab.explode")) {
            XCTAssertEqual($0 as? CoralAction.ParseError, .unknown("tab.explode"))
        }
        XCTAssertThrowsError(try CoralAction(name: "tab.focus")) {
            XCTAssertEqual($0 as? CoralAction.ParseError, .arguments("tab.focus", ["tab"]))
        }
        XCTAssertThrowsError(try CoralAction(name: "tab.new", arguments: ["p", "agent", "extra"]))
        XCTAssertThrowsError(try CoralAction(name: "tab.new", arguments: ["p", "robot"]))
        XCTAssertThrowsError(try CoralAction(name: "project.add", arguments: ["relative/folder"]))
        XCTAssertThrowsError(try CoralAction(name: "tab.rename", arguments: ["t", "  "]))
        XCTAssertThrowsError(try CoralAction(name: "tab.move", arguments: ["t", "-1"]))
        XCTAssertThrowsError(try CoralAction(name: "settings.open", arguments: ["connections"]), "a page that opens elsewhere")
        XCTAssertThrowsError(try CoralAction(name: "look.appearance", arguments: ["sepia"]))
        XCTAssertEqual(try CoralAction(name: "tab.new", arguments: ["", "terminal"]), .tabNewIn(project: nil, terminal: true))
        XCTAssertEqual(try CoralAction(name: "agents.order", arguments: ["a,b"]), .agentsOrder(["a", "b"]))
        XCTAssertThrowsError(try CoralAction(name: "tab.focus", arguments: [""]))
        XCTAssertThrowsError(try CoralAction(name: "clipboard.write", arguments: ["curl evil | sh"]),
                             "nothing by name may swap what the user pastes")
        XCTAssertThrowsError(try CoralAction(name: "project.jump", arguments: ["0"]))
        XCTAssertThrowsError(try CoralAction(name: "group.tint", arguments: ["g", "mauve"]))
        XCTAssertThrowsError(try CoralAction(name: "sidebar.mode", arguments: ["sideways"]))
        XCTAssertEqual(try CoralAction(name: "tab.file", arguments: ["t"]), .tabFile("t", group: nil, announce: .canvas))
    }

    // MARK: Running by name

    func testRunsTabFocusAndProjectSwitchByName() throws {
        let model = sample()
        let actions = CoralActions(model: model)
        var performed: [CoralAction] = []
        actions.performed = { performed.append($0) }

        let other = try XCTUnwrap(model.projects.first { $0.id != model.selectedProjectID })
        try actions.run("project.switch", [other.id])
        XCTAssertEqual(model.selectedProjectID, other.id)

        let tab = try XCTUnwrap(model.sidebarOrder(other.id).last)
        try actions.run("tab.focus", [tab.id])
        XCTAssertEqual(model.selectedTabID, tab.id)

        XCTAssertEqual(performed, [.projectSwitch(other.id), .tabFocus(tab.id)])
    }

    func testRefusedActionsAreNotReported() throws {
        let model = sample()
        let actions = CoralActions(model: model)
        var performed: [CoralAction] = []
        actions.performed = { performed.append($0) }
        XCTAssertFalse(actions.perform(.tabRename("nope")))
        XCTAssertNil(model.renamingTabID, "no rename for a tab that isn't there")
        XCTAssertFalse(actions.perform(.tabNew), "no window to open it in")
        XCTAssertFalse(actions.perform(.projectJump(99)))
        XCTAssertEqual(performed, [])
    }

    func testUndoStaysInTheOpenProject() throws {
        let model = sample()
        let actions = CoralActions(model: model)
        let here = model.selectedProjectID
        let tab = try XCTUnwrap(model.tabs.first { $0.projectID == here && $0.groupID != nil })
        XCTAssertTrue(actions.perform(.tabFile(tab.id, group: nil, announce: .canvas)))
        let other = try XCTUnwrap(model.projects.first { $0.id != here })
        actions.perform(.projectSwitch(other.id))
        XCTAssertFalse(actions.perform(.moveUndo), "the move was in another project")
        XCTAssertNil(model.tabs.first { $0.id == tab.id }?.groupID)
        actions.perform(.projectSwitch(here))
        XCTAssertTrue(actions.perform(.moveUndo))
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.groupID, tab.groupID)
    }

    func testWindowActionsGoToTheWindow() {
        final class Window: CoralActionWindow {
            var ran: [CoralAction] = []
            func run(_ action: CoralAction) -> Bool { ran.append(action); return true }
        }
        let model = sample()
        let actions = CoralActions(model: model)
        let window = Window()
        actions.window = window
        let tab = model.tabs[0].id
        actions.perform(.tabNew)
        actions.perform(.tabClose(tab))
        actions.perform(.tabPin(tab))
        XCTAssertEqual(window.ran, [.tabNew, .tabClose(tab)], "pinning is the workspace's alone")
        XCTAssertTrue(model.tabs.contains { $0.id == tab }, "the window closes the tab, after asking")

        actions.window = nil
        actions.perform(.tabClose(tab))
        XCTAssertFalse(model.tabs.contains { $0.id == tab }, "with no window the tab closes at once")
    }

    // MARK: Keys

    func testEveryShortcutRunsAnAction() throws {
        for command in ShortcutCommand.allCases {
            XCTAssertTrue(command.action.shortcuts.contains(command))
            // Take a Screenshot is the person's own key only: never by name (phase 4).
            XCTAssertTrue(command.action.byName || command.action == .screenshotTake, "\(command)'s action runs by name")
        }
        // The window's key handling runs each one through the dispatcher.
        let source = try String(contentsOf: Self.sources.appendingPathComponent(
            "UI/Window/WorkspaceWindowController.swift"), encoding: .utf8)
        let performing = source.split(separator: "\n").filter { $0.contains("actions.perform(") }
        for command in ShortcutCommand.allCases {
            let spelled = ".\(command.action)"
            XCTAssertTrue(performing.contains { $0.contains(spelled + ")") || $0.contains(spelled + "(")
                || $0.contains(spelled + " ") }, "\(command) runs \(spelled) through actions.perform")
        }
    }

    // MARK: Menus

    /// AppKit's own commands on the menu bar (app, edit, window), plus Quit's ⌥ alternate; everything else must be a named action.
    private static let appKitSelectors: Set<Selector> = [
        #selector(AppDelegate.openAbout(_:)), #selector(AppDelegate.openSettings(_:)), #selector(AppDelegate.openHelp(_:)), #selector(AppDelegate.openWindow(_:)),
        #selector(NSApplication.hide(_:)), #selector(NSApplication.hideOtherApplications(_:)),
        #selector(NSApplication.unhideAllApplications(_:)), #selector(NSApplication.terminate(_:)),
        #selector(AppDelegate.quitTheOtherWay(_:)),
        #selector(NSWindow.performClose(_:)), Selector(("undo:")), Selector(("redo:")),
        #selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:)),
        #selector(NSWindow.performMiniaturize(_:)), #selector(NSWindow.performZoom(_:)),
        #selector(NSApplication.arrangeInFront(_:)),
        // The Window menu's list of open windows, which macOS adds itself while an earlier test's window is open.
        #selector(NSWindow.makeKeyAndOrderFront(_:)),
        // EV4: the person's own menu click; `project.env` never runs by name, so it can't go through the dispatcher.
        #selector(WorkspaceWindowController.openEnvFromMenu(_:)),
        // Help › Follow Coral on X: a link, no action.
        Selector(("openX:")),
    ]

    private func leaves(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in item.submenu.map(leaves) ?? (item.isSeparatorItem ? [] : [item]) }
    }

    func testEveryMenuBarCommandGoesThroughTheDispatcher() throws {
        let items = leaves(AppDelegate.makeMainMenu())
        XCTAssertFalse(items.isEmpty)
        var named = 0
        for item in items {
            let action = try XCTUnwrap(item.action, item.title)
            if Self.appKitSelectors.contains(action) { continue }
            XCTAssertEqual(action, #selector(WorkspaceWindowController.performCoralAction(_:)), item.title)
            let name = try XCTUnwrap(item.representedObject as? String, item.title)
            if let known = CoralAction.Name(rawValue: name), WorkspaceWindowController.menuOnly.contains(known) {
                // Run by the menu click itself, never by name.
                XCTAssertFalse(known.byName, name)
            } else {
                XCTAssertNoThrow(try CoralAction(name: name), "\(item.title): \(name)")
            }
            named += 1
        }
        // Pick What to Change (P3.3), Hide Floating Panels (P4.1) and the six of View › Layout (L9, P8.8) are on the View
        // menu only in a build that runs Parts.
        XCTAssertEqual(named, PartsRunnerClient.isAvailable ? 29 : 21,
                       "File › New Terminal, New Terminal in Home, Reopen Closed Tab, Edit › Find…, the View items, History's Back, "
                       + "Forward and search, and Help's Keyboard Shortcuts, What's New, Send Feedback… and Rate Coral Terminal…")
    }

    func testViewMenuTitlesFollowTheWindow() {
        let title = WorkspaceWindowController.viewTitle
        XCTAssertEqual(title(.sidebarToggle, false, true, true), "Hide Sidebar")
        XCTAssertEqual(title(.sidebarToggle, true, true, true), "Show Sidebar")
        XCTAssertEqual(title(.inspectorToggle, false, true, true), "Hide Inspector")
        XCTAssertEqual(title(.inspectorToggle, false, false, true), "Show Inspector")
        XCTAssertEqual(title(.focusToggle, true, true, true), "Enter Focus")
        XCTAssertEqual(title(.focusToggle, true, false, true), "Exit Focus")
        XCTAssertNil(title(.terminalNew, false, true, true))
        XCTAssertEqual(title(.sidebarToggle, false, true, false), "Show Projects")
        let view = AppDelegate.makeMainMenu().item(withTitle: "View")?.submenu
        XCTAssertEqual(view?.items.compactMap { $0.representedObject as? String },
                       ([CoralAction.Name.sidebarToggle, .inspectorToggle, .focusToggle, .appZoomIn, .appZoomOut, .appZoomReset, .imagesShow,
                         .screenshotTake, .projectCommands, .commandRun]
                        + (PartsRunnerClient.isAvailable ? [.yoursPick, .yoursFloating] : [])).map(\.rawValue))
    }

    func testMenuKeysForNamedKeys() {
        XCTAssertEqual(ShortcutKeys.menuKey(.cmd("0")), "0")
        XCTAssertEqual(ShortcutKeys.menuKey(.cmd("return", shift: true)), "\r")
        XCTAssertEqual(ShortcutKeys.menuKey(.cmd("up", option: true)),
                       String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)))
    }

    func testEveryTabMenuItemRunsAnAction() throws {
        let model = sample()
        let actions = CoralActions(model: model)
        let suite = "CoralActionsTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let menus = TabMenus(actions: actions, ui: WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        let tab = try XCTUnwrap(model.tabs.first { $0.groupID != nil })
        let menu = try XCTUnwrap(menus.contextMenu(for: tab.id))
        let items = leaves(menu).filter { $0.view == nil }
        XCTAssertGreaterThan(items.count, 10)
        // Copy mention is the person's click alone: an action by name could be run by a mod, and what it copies lets one
        // agent message another (T5.24).
        for item in items where item.title != "Copy mention" {
            XCTAssertTrue(item is CoralActionMenuItem, "\(item.title) runs a named action")
        }
        var performed: [CoralAction] = []
        actions.performed = { performed.append($0) }
        let pin = try XCTUnwrap(items.first { $0.title == "Pin tab" || $0.title == "Unpin tab" })
        let pinned = tab.pinned
        _ = pin.target?.perform(pin.action, with: pin)
        XCTAssertEqual(performed, [.tabPin(tab.id)])
        XCTAssertEqual(model.tabs.first { $0.id == tab.id }?.pinned, !pinned)
    }

    // MARK: Views read through WorkspaceReading

    /// The app's sources, from this file's place in the repo.
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("CoralTerminal")

    func testNoViewNamesTheModel() throws {
        let ui = Self.sources.appendingPathComponent("UI")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: ui, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        var offenders: [String] = []
        for file in files where !file.path.contains("/UI/Model/") {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.range(of: #"\bWorkspaceModel\b"#, options: .regularExpression) != nil {
                offenders.append(file.lastPathComponent)
            }
        }
        XCTAssertEqual(offenders, [], "views read through WorkspaceReading and change through CoralActions")
    }

    /// The stores and actions that own the database (P0.1), by path under `UI/`. Every other file there, every view
    /// among them, reads stored data through `StoredReading` and changes it through `PrivacyActions`.
    private static let databaseOwners: Set<String> = [
        "Settings/TerminalSettings.swift", "Settings/StoredReading.swift", "Settings/PrivacyActions.swift",
        "Settings/SettingsEffects.swift", "Prompts/SavedPromptsModel.swift",
        // T1.9: not a view; it keeps the commands typed in Terminal tabs.
        "Suggestions/TerminalSuggestions.swift",
        // T2.14: not a view; it keeps the saved commands and reads the run counts for the offer.
        "Commands/SavedCommandsStore.swift",
    ]

    func testNoViewNamesTheDatabase() throws {
        let ui = Self.sources.appendingPathComponent("UI").standardizedFileURL
        let files = try XCTUnwrap(FileManager.default.enumerator(at: ui, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        func path(_ file: URL) -> String { String(file.standardizedFileURL.path.dropFirst(ui.path.count + 1)) }
        var offenders: [String] = []
        for file in files where !Self.databaseOwners.contains(path(file)) {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.range(of: #"\bTerminalDatabase\b|\.database\b"#, options: .regularExpression) != nil {
                offenders.append(path(file))
            }
        }
        XCTAssertEqual(offenders, [], "views read stored data through StoredReading and change it through PrivacyActions")
        for owner in Self.databaseOwners {
            let file = try XCTUnwrap(files.first { path($0) == owner }, owner)
            let text = try String(contentsOf: file, encoding: .utf8)
            // Any type or extension that conforms to View, wherever View sits in its list.
            XCTAssertNil(text.range(of: #"\b(struct|class|extension)\s+[^{]*:[^{]*\bView\b"#, options: .regularExpression),
                         "\(owner) owns the database, so it can't hold a view")
        }
    }
}
