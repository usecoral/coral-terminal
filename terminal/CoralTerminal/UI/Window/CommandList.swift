import CoralParts
import Foundation

/// ⌘K's actions (P0.2, Figma "⌘K command list · P0.2", option A): every named action a person can run from the box,
/// with its title, its Shortcuts page section and what it acts on. The list is the actions registry (`CoralAction.Name`):
/// an action is either here or reached another way (a tab or project result, the box itself), never left out by
/// accident, because `entry(for:)` switches over every name.
struct CommandItem: Identifiable, Hashable, Sendable {
    let name: CoralAction.Name
    let title: String
    /// The Shortcuts page section it belongs to ("Tabs", "Split"); typing it finds the action too.
    let section: String
    let target: CommandTarget
    var id: String { name.rawValue }
    /// What its second step lists; nil when it runs at once.
    var pick: CommandPick? { if case .pick(let pick) = target { pick } else { nil } }
}

/// What an action runs on.
enum CommandTarget: Hashable, Sendable {
    /// Nothing: it runs as it is.
    case none
    /// The open tab.
    case tab
    /// The open tab's group.
    case group
    /// A second step picks one, with the action as a chip in the field (A3).
    case pick(CommandPick)
}

/// What a second step lists.
enum CommandPick: Hashable, Sendable {
    /// Another tab in the open project, not already in a pair: "Put a tab beside".
    case otherTab
    /// A group in the open project, or no group: "Move to group".
    case group
    /// A group color: "Group color".
    case tint
    /// A project color: "Project color".
    case projectColor
    /// How the sidebar lists tabs.
    case sidebarMode
    /// How All lists tabs.
    case allSort
    /// A view of the person's own that the layout places somewhere it can be brought forward (P4.1).
    case yoursView
    /// A view of the person's own and a slot it isn't in: "Move a mod".
    case yoursPlace
    /// Light, Dark or Match Mac: "Appearance".
    case appearance
    /// Another tab of the open project to look at without switching: "Peek at a tab" (K3+).
    case peekTab
    /// The top or the bottom of the open tab's history: "Scroll the terminal" (K3+).
    case scroll
    /// The themes (Figma TH3): "Theme". ↑ ↓ try each on the windows; ↵ keeps it, esc puts back the one picked.
    case theme
    /// AS9: when the open tab comes back: "Snooze tab…".
    case snoozeTime
    /// AS9: a snoozed tab of the list on screen, or all of them: "Wake snoozed tabs".
    case snoozedTab

    /// The field's placeholder while it lists.
    var prompt: String {
        switch self {
        case .otherTab: "Which tab?"
        case .group: "Which group?"
        case .tint, .projectColor: "Which color?"
        case .sidebarMode, .allSort: "How?"
        case .yoursView: "Which one?"
        case .yoursPlace: "Which one, and where?"
        case .appearance: "Light or Dark?"
        case .peekTab: "Which tab?"
        case .scroll: "Where to?"
        case .theme: "Which theme?"
        case .snoozeTime: "Until when?"
        case .snoozedTab: "Which tab?"
        }
    }

    /// The footer's word for ↵.
    var verb: String {
        switch self {
        case .otherTab: "put beside"
        case .group: "move"
        case .tint, .projectColor: "color"
        case .sidebarMode, .allSort, .yoursView: "show"
        case .yoursPlace: "move"
        case .appearance, .theme: "use"
        case .peekTab: "peek"
        case .scroll: "scroll"
        case .snoozeTime: "snooze"
        case .snoozedTab: "wake"
        }
    }
}

/// One row a second step lists: what it says and the argument it gives the action.
struct CommandChoice: Identifiable, Hashable, Sendable {
    /// The argument: a tab id, a group id ("" for no group), a tint or a sidebar mode.
    let id: String
    let title: String
    let detail: String?
}

@MainActor
enum CommandList {
    /// The actions empty ⌘K suggests when nothing has been run from it yet, in order.
    static let defaultSuggestions: [CoralAction.Name] = [.agentNew, .splitNew, .agentFace, .terminalNew, .tabNew]
    /// How many it suggests.
    static let suggestionCount = 3
    /// The most actions a search lists under results; a query that names an action lists more, first.
    static let mixedLimit = 4
    static let leadingLimit = 8

    /// The row for `name`, or nil when ⌘K reaches it another way or never runs it.
    static func entry(for name: CoralAction.Name) -> CommandItem? {
        func item(_ title: String, _ section: String, _ target: CommandTarget = .none) -> CommandItem {
            CommandItem(name: name, title: title, section: section, target: target)
        }
        switch name {
        // Reached as results, or the box itself.
        case .tabFocus, .projectSwitch, .projectJump, .searchOpen, .searchFind: return nil
        // Only the window's own menus run it.
        case .clipboardWrite: return nil
        // A server's row runs these.
        case .serverStop, .serverStart, .serverOpen, .serverPreview: return nil
        // The tab menu's own (T2.12): they name a tab you right-clicked, not the open one.
        case .tabCloseOthers, .tabCloseAfter, .tabKeep: return nil
        // A node's id is the layout file's own word, not a person's: a view's button, a key or the command line
        // runs these.
        case .layoutShow, .layoutHide, .layoutToggle, .layoutSelect, .layoutResize: return nil
        // What a layout's agent block shows (L12): picked in a list of the layout's, never a row of ⌘K's.
        case .agentFocus, .agentNext, .agentPrevious: return nil
        // Reached through the list of layouts ("Choose a layout"), which names each one as a person reads it.
        case .layoutUse: return nil
        // Not in this build: it only says so.
        case .recipeSave: return nil
        // A place in a list, or an order of tabs: a drag, ⌥⌘↑ ↓, a view's button or the command line gives them.
        case .tabMove, .agentsOrder: return nil
        // A project's ⌃ place is its menu's Shortcut; a mod opens where Move a mod moves it; a whole layout is a
        // file; Hide is the app menu's ⌘H.
        case .projectMove, .yoursOpen, .layoutSet, .appHide: return nil
        // K3++: Settings › Keyboard shortcuts is "Open Settings"; What's new is About's; the peek's Esc and a panel's ×
        // close what floats.
        case .appHelp, .appWhatsNew, .overlayClose: return nil
        case .projectRemove: return item("Remove project from Coral…", "Window")
        case .projectEnv: return item("Environment variables", "Window")
        case .projectCommands: return item("Saved commands", "Window")
        case .commandRun: return item("Run a saved command", "Window")
        case .sqlOpen: return item("Open SQL from the last reply", "Tabs")
        case .tabPeek: return item("Peek at a tab", "Tabs", .pick(.peekTab))
        case .terminalScroll: return item("Scroll the terminal", "Tabs", .pick(.scroll))
        // K3+++: View's three, Edit › Find… and Help › Send Feedback….
        case .appZoomIn: return item("Bigger text", "Window")
        case .appZoomOut: return item("Smaller text", "Window")
        case .appZoomReset: return item("Actual size", "Window")
        case .terminalSearch: return item("Find in the terminal", "Tabs")
        case .appFeedback: return item("Send feedback", "Window")
        case .appRate: return item("Rate Coral Terminal", "Window")
        case .windowMinimize: return item("Minimize window", "Window")
        case .windowZoom: return item("Zoom window", "Window")
        case .windowFullscreen: return item("Enter or exit full screen", "Window")
        case .windowClose: return item("Close window", "Window")
        case .settingsOpen: return item("Open Settings", "Window")
        case .lookAppearance: return item("Appearance", "Window", .pick(.appearance))
        case .lookTheme: return item("Theme", "Window", .pick(.theme))
        case .agentNew: return item("New agent", "Agents")
        case .agentFace: return item("Switch Chat and Terminal", "Agents")
        case .tabHandOff: return item("Hand off", "Agents", .tab)
        case .tabNew: return item("New tab", "Tabs")
        case .terminalNew: return item("New Terminal", "Tabs")
        case .terminalHome: return item("New Terminal in Home", "Tabs")
        case .tabClose: return item("Close tab", "Tabs", .tab)
        case .tabReopen: return item("Reopen closed tab", "Tabs")
        case .tabRename: return item("Rename tab", "Tabs", .tab)
        case .tabPin: return item("Pin or unpin tab", "Tabs", .tab)
        case .tabSettle: return item("Put away tab", "Tabs", .tab)
        case .tabUnsettle: return item("Bring back put-away tabs", "Tabs")
        case .tabSnooze: return item("Snooze tab…", "Tabs", .pick(.snoozeTime))
        case .tabWake: return item("Wake snoozed tabs", "Tabs", .pick(.snoozedTab))
        case .tabMoveUp: return item("Move tab up", "Tabs")
        case .tabMoveDown: return item("Move tab down", "Tabs")
        case .tabNext: return item("Next tab", "Tabs")
        case .tabPrevious: return item("Previous tab", "Tabs")
        case .tabBack: return item("Back", "Tabs")
        case .tabForward: return item("Forward", "Tabs")
        case .moveUndo: return item("Undo move", "Tabs")
        case .tabFile: return item("Move to group", "Groups", .pick(.group))
        case .groupNew: return item("New group with this tab", "Groups", .tab)
        case .groupRename: return item("Rename group", "Groups", .group)
        case .groupToggle: return item("Fold or unfold group", "Groups", .group)
        case .groupTint: return item("Group color", "Groups", .pick(.tint))
        case .groupUngroup: return item("Ungroup", "Groups", .group)
        case .groupBranch: return item("Group tabs on this branch", "Groups", .tab)
        case .groupClose: return item("Close the group's tabs", "Groups", .group)
        case .projectRename: return item("Rename project", "Window")
        case .projectColor: return item("Project color", "Window", .pick(.projectColor))
        case .splitNew: return item("New Terminal beside", "Split")
        case .splitWith: return item("Put a tab beside", "Split", .pick(.otherTab))
        case .splitZoom: return item("Show one side", "Split")
        case .splitSwap: return item("Swap sides", "Split", .tab)
        case .splitSeparate: return item("Separate the tabs", "Split", .tab)
        case .splitFocusLeft: return item("Left side", "Split")
        case .splitFocusRight: return item("Right side", "Split")
        case .overview: return item("Overview", "Window")
        case .projectAdd: return item("Add project", "Window")
        case .sidebarToggle: return item("Show or hide the sidebar", "Window")
        case .sidebarMode: return item("Sort the sidebar", "Window", .pick(.sidebarMode))
        // While All shows, in place of the line above: one of the two is listed at a time.
        case .sidebarAll: return item("Sort All", "Window", .pick(.allSort))
        case .projectAll: return item("Go to All", "Window")
        case .inspectorToggle: return item("Show or hide the inspector", "Window")
        case .imagesShow: return item("Show images", "Window")
        case .screenshotTake: return item("Take a screenshot", "Window")
        case .focusToggle: return item("Focus", "Window")
        case .yoursPick: return item("Pick what to change", "Window")
        case .yoursAsk: return item("Make it yours…", "Window")
        case .yoursShow: return item("Show a mod", "Window", .pick(.yoursView))
        case .yoursMove: return item("Move a mod", "Window", .pick(.yoursPlace))
        case .yoursFloating: return item("Show or hide floating panels", "Window")
        case .layoutReset: return item("Reset layout to default", "Window")
        case .tabBarBack: return item("Back to Coral's tab bar", "Window")
        case .layoutChoose: return item("Choose a layout", "Window")
        case .layoutClone: return item("Duplicate this layout", "Window")
        case .layoutAdd: return item("Add a layout from a file…", "Window")
        // P8.8: "import", "GitHub" and "herdr" find it, as its title says each (a Coral repo goes to the install card).
        case .modsBring: return item("Import from GitHub or herdr…", "Mods")
        case .historyOpen: return item("History", "Mods")
        }
    }

    /// Every row, in the registry's order.
    static var all: [CommandItem] { CoralAction.Name.allCases.compactMap(entry(for:)) }

    /// Whether what it opens takes the keyboard (a rename's field, the composer, a sheet, a new tab), so the box
    /// closing doesn't hand it back to the terminal first.
    static func takesFocus(_ name: CoralAction.Name) -> Bool {
        switch name {
        case .tabRename, .groupRename, .projectRename, .groupClose, .groupNew, .agentNew, .projectAdd, .tabHandOff, .tabNew, .terminalNew, .terminalHome, .splitNew,
             .overview, .tabClose, .yoursAsk, .yoursShow, .yoursMove, .imagesShow, .settingsOpen, .windowClose, .windowMinimize,
             .projectRemove, .projectEnv, .projectCommands, .commandRun, .sqlOpen, .historyOpen: true
        default: false
        }
    }

    /// The keys that run it, as the Shortcuts page shows them with the person's own; nil when it has none.
    static func keys(_ name: CoralAction.Name) -> String? {
        // ⇧⌘T is fixed, as in a browser: not on the Shortcuts page.
        if name == .tabReopen { return RecentlyClosed.key }
        return name.shortcuts.first.map(ShortcutMap.shown)
    }

    // MARK: What can run now

    /// Whether this build shows what a person changes of their own Coral (`PartsManager.isAvailable`). Tests turn it off.
    static var partsAvailable: @MainActor () -> Bool = { PartsManager.shared.isAvailable }
    /// Whether History runs (V1.2: its store is open). Tests set it.
    static var historyRuns: @MainActor () -> Bool = { PartHistory.shared.isRunning }

    /// Whether `item` can run in this window now: the tab or group it needs is on screen, a split action has a pair,
    /// a move has somewhere to go. A row that can't run isn't listed, so ↵ almost never does nothing (the window
    /// can still refuse one, a sheet being up). `tabShown` false (Overview or Connections covers the canvas): nothing
    /// that acts on the open tab, which isn't on screen.
    /// `layout`: the window's, for what acts on the person's own views (P4.1); without one none of that is listed.
    /// `hasImages`: the open tab has pasted images (T5.7), which Show images needs. `tabBarEdited`: the window's strip
    /// is drawn from the person's edited copy (`TabStripPiece.editedInUse`, the predicate the action itself runs on).
    static func available(_ item: CommandItem, in model: any WorkspaceReading, tabShown: Bool = true,
                          layout: CoralLayout? = nil, hasImages: Bool = false, tabBarEdited: Bool = false) -> Bool {
        let tab = tabShown ? model.selectedTab : nil
        let paired = tab.flatMap { model.split(of: $0.id) } != nil
        switch item.name {
        case .agentFace, .tabHandOff: return tab?.isAgent == true
        case .tabClose, .tabRename, .tabPin, .groupNew, .splitNew, .tabSettle: return tab != nil
        case .tabUnsettle: return !(model.allShown ? model.putAwayEverywhere() : model.putAway(in: model.selectedProjectID)).isEmpty
        // A tab that needs you is never put away, so never snoozed.
        case .tabSnooze: return tab.map { $0.status != .needsYou && model.ask(for: $0.id) == nil } ?? false
        case .tabWake: return !model.snoozedShown().isEmpty
        case .tabMoveUp: return tab != nil && canMove(-1, in: model)
        case .tabMoveDown: return tab != nil && canMove(1, in: model)
        case .tabNext, .tabPrevious: return model.visibleTabOrder().count > 1
        case .tabBack: return model.canGoBack
        case .tabForward: return model.canGoForward
        case .moveUndo: return model.canUndoMove(in: model.selectedProjectID)
        case .tabFile: return tab != nil && !choices(.group, in: model).isEmpty
        case .groupRename, .groupToggle, .groupTint, .groupUngroup, .groupClose: return model.group(tab?.groupID) != nil
        case .projectRename, .projectColor: return model.selectedProject != nil
        case .projectRemove: return model.selectedProject.map { !model.isHome($0.id) } ?? false
        case .projectEnv: return model.selectedProject.map { $0.folder != nil && !model.isHome($0.id) } ?? false
        case .projectCommands, .commandRun: return true
        case .sqlOpen: return tab?.kind == .claudeCode || tab?.kind == .codex
        case .tabPeek: return !choices(.peekTab, in: model).isEmpty
        case .terminalScroll, .appZoomIn, .appZoomOut, .appZoomReset, .terminalSearch: return tab != nil
        case .groupBranch: return tab.map { !model.looseTabs(sharingBranchWith: $0.id).isEmpty } ?? false
        case .splitWith: return tab != nil && !paired && !choices(.otherTab, in: model).isEmpty
        case .splitZoom, .splitSwap, .splitSeparate, .splitFocusLeft, .splitFocusRight: return paired
        case .sidebarMode, .projectAll: return !model.allShown
        case .sidebarAll: return model.allShown
        case .imagesShow: return tab != nil && hasImages
        case .screenshotTake: return true
        // Only in a build with Parts: nothing of it shows anywhere else.
        case .yoursPick, .yoursAsk: return partsAvailable()
        case .yoursShow: return partsAvailable() && !choices(.yoursView, in: model, layout: layout).isEmpty
        case .yoursMove: return partsAvailable() && !choices(.yoursPlace, in: model, layout: layout).isEmpty
        case .yoursFloating: return partsAvailable() && (layout?.floating.isEmpty == false || layout?.root.floats.isEmpty == false)
        // Only while the window is anything but Coral's own layout: another layout of the list, or one a command
        // changed.
        case .layoutReset:
            guard let layout, partsAvailable() else { return false }
            return layout != CoralLayout.builtIn.first { $0.name == layout.name }
        case .layoutChoose, .layoutClone, .layoutAdd: return partsAvailable()
        // Only in a build that brings things in (P8.8 is Debug-only for now), where Parts run.
        case .modsBring: return partsAvailable() && HerdrBringIn.isBuilt
        // V1.2: only where History runs.
        case .historyOpen: return partsAvailable() && historyRuns()
        // Only while the strip is drawn from the person's edited copy (P4.6 c).
        case .tabBarBack: return partsAvailable() && tabBarEdited
        default: return true
        }
    }

    /// Whether the open tab can move a place up (-1) or down (1) in the sidebar: only while it lists groups, All by
    /// project or All as one list, and not past either end (the same rule the move itself keeps).
    static func canMove(_ step: Int, in model: any WorkspaceReading) -> Bool {
        guard let tab = model.selectedTab else { return false }
        return canMove(tab, by: step, in: model)
    }

    /// Whether `tab` can go one place up or down the list, by the rules a move follows (`tab.move.up`).
    static func canMove(_ tab: TabItem, by step: Int, in model: any WorkspaceReading) -> Bool {
        guard model.allShown ? model.allSort != .byState : model.sidebarMode == .groups else { return false }
        if model.allShown, model.allSort == .list {
            let order = model.visibleTabOrder()
            guard let i = order.firstIndex(of: tab.id) else { return false }
            return step < 0 ? i > 0 : i < order.count - 1
        }
        // Put-away tabs are skipped, as the move skips them.
        guard let (sections, s, members, i) = model.stepPlaces(of: tab) else { return false }
        return step < 0 ? (i > 0 || s > 0) : (i < members.count - 1 || s < sections.count - 1)
    }

    /// The rows a second step lists for the open tab.
    /// ⌘K "Theme…"'s rows: each theme by the name `look.theme` takes, then every one of the gallery's by its title; a
    /// pair (a family of the grid, one a layout named) has none, so it isn't listed: its two themes are.
    static func themeChoices() -> [CommandChoice] {
        let settings = TerminalSettings.shared
        let listed = LookThemes.shared.entries(in: YoursLayout.shared.folder, added: settings.addedThemes).compactMap { entry -> CommandChoice? in
            let id: String
            switch entry.pick {
            case nil: id = CoralTheme.coral.rawValue
            case .one(let name)?: id = name
            case .pair?: return nil
            }
            let now = entry.pick == settings.colorTheme
            return CommandChoice(id: id, title: entry.title, detail: entry.sides + (entry.pick == nil || entry.detail.contains("only") ? "" : " · \(entry.detail)") + (now ? " · now" : ""))
        }
        let ids = Set(listed.map(\.id))
        return listed + BundledThemes.all.filter { !ids.contains($0.slug) }.map { theme in
            let now = settings.colorTheme == .one(theme.slug)
            return CommandChoice(id: theme.slug, title: theme.title, detail: theme.sides + (now ? " · now" : ""))
        }
    }

    /// Where "Theme…" starts: the theme picked now, or the first row for a pair, which isn't listed.
    static func themeStart() -> Int {
        let current: String? = switch TerminalSettings.shared.colorTheme {
        case nil: CoralTheme.coral.rawValue
        case .one(let name)?: name
        case .pair?: nil
        }
        return themeChoices().firstIndex { $0.id == current } ?? 0
    }

    static func choices(_ pick: CommandPick, in model: any WorkspaceReading, layout: CoralLayout? = nil) -> [CommandChoice] {
        let tab = model.selectedTab
        /// A view's name as the person reads it, its folder's when it never loaded.
        func name(_ id: String) -> String { PartsManager.shared.parts[id]?.name ?? id }
        switch pick {
        case .yoursView:
            // A strip is always there: nothing to bring forward. A pane opens beside a tab, so it needs one.
            return (layout?.placed ?? []).compactMap { entry -> CommandChoice? in
                guard let view = entry.element.view, entry.slot != .statusbar, entry.slot != .pane || tab != nil else { return nil }
                return CommandChoice(id: view.part, title: name(view.part), detail: entry.slot.title)
            }
        case .yoursPlace:
            guard let layout else { return [] }
            // Each view to each place it isn't in, and out of the window: what a right-click's menu has, for the keyboard.
            return layout.views.flatMap { view in
                layout.slotsForViews.filter { $0 != layout.slot(of: view.part) }.map {
                    CommandChoice(id: "\(view.part) \($0.rawValue)", title: "\(name(view.part)) to \($0.title.lowercased())", detail: nil)
                } + [CommandChoice(id: "\(view.part) \(CoralAction.yoursOut)", title: "\(name(view.part)) out of the window", detail: nil)]
            }
        case .otherTab:
            return model.sidebarOrder(model.selectedProjectID)
                .filter { $0.id != tab?.id && model.split(of: $0.id) == nil }
                .map { CommandChoice(id: $0.id, title: $0.title, detail: $0.agentName) }
        case .group:
            var out = model.groups(in: model.selectedProjectID)
                .filter { $0.id != tab?.groupID }
                .map { CommandChoice(id: $0.id, title: $0.name, detail: nil) }
            if tab?.groupID != nil { out.append(CommandChoice(id: "", title: "No group", detail: nil)) }
            return out
        case .tint:
            return GroupTint.allCases.map { CommandChoice(id: $0.rawValue, title: tintName($0), detail: nil) }
        case .projectColor:
            return ProjectColor.allCases.map { CommandChoice(id: $0.rawValue, title: $0.title, detail: nil) }
        case .peekTab:
            return model.sidebarOrder(model.selectedProjectID)
                .filter { $0.id != tab?.id }
                .map { CommandChoice(id: $0.id, title: $0.title, detail: $0.agentName) }
        case .scroll:
            return [CommandChoice(id: "top", title: "To the top", detail: nil), CommandChoice(id: "bottom", title: "To the bottom", detail: nil)]
        case .appearance:
            return [CommandChoice(id: "light", title: "Light", detail: nil), CommandChoice(id: "dark", title: "Dark", detail: nil),
                    CommandChoice(id: "system", title: "Match Mac", detail: nil)]
        case .theme:
            return themeChoices()
        case .snoozeTime:
            guard let tab else { return [] }
            let now = model.clock()
            return SnoozeMenu.choices(for: tab, now: now).map { preset, date in
                CommandChoice(id: preset.rawValue, title: preset.title, detail: SnoozeMenu.shownTime(date, now: now))
            }
        case .snoozedTab:
            let now = model.clock()
            let snoozed = model.snoozedShown()
            guard !snoozed.isEmpty else { return [] }
            return [CommandChoice(id: "", title: "All snoozed tabs", detail: snoozed.count == 1 ? "1 tab" : "\(snoozed.count) tabs")]
                + snoozed.map { tab in
                    CommandChoice(id: tab.id, title: tab.title,
                                  detail: model.snoozeTime(tab.id).map { SnoozeText.left(until: $0, now: now) + " left" })
                }
        case .sidebarMode:
            return [CommandChoice(id: SidebarMode.groups.rawValue, title: "By group", detail: nil),
                    CommandChoice(id: SidebarMode.byState.rawValue, title: "By state", detail: nil)]
        case .allSort:
            return [CommandChoice(id: AllSort.byProject.rawValue, title: "By project", detail: nil),
                    CommandChoice(id: AllSort.byState.rawValue, title: "By state", detail: nil),
                    CommandChoice(id: AllSort.list.rawValue, title: "One list", detail: nil)]
        }
    }

    static func tintName(_ tint: GroupTint) -> String {
        tint == .none ? "No color" : tint.rawValue.prefix(1).uppercased() + tint.rawValue.dropFirst()
    }

    /// The action `item` runs with `choice` (a second step's pick), for the open tab; nil when what it needs is gone.
    static func action(_ item: CommandItem, choice: String? = nil, in model: any WorkspaceReading) -> CoralAction? {
        let tab = model.selectedTab?.id
        let group = model.selectedTab?.groupID
        switch item.name {
        case .agentNew: return .agentNew
        case .agentFace: return .agentFace
        case .tabNew: return .tabNew
        case .terminalNew: return .terminalNew
        case .terminalHome: return .terminalHome
        case .tabMoveUp: return .tabMoveUp(nil)
        case .tabMoveDown: return .tabMoveDown(nil)
        // Not listed (`entry`): the tab menu runs them.
        case .tabCloseOthers, .tabCloseAfter, .tabKeep: return nil
        case .tabNext: return .tabNext
        case .tabPrevious: return .tabPrevious
        case .tabBack: return .tabBack
        case .tabForward: return .tabForward
        case .moveUndo: return .moveUndo
        case .splitNew: return .splitNew(nil)
        case .splitZoom: return .splitZoom(nil)
        case .splitFocusLeft: return .splitFocusLeft
        case .splitFocusRight: return .splitFocusRight
        case .overview: return .overview
        case .projectAdd: return .projectAdd
        case .projectAll: return .projectAll
        case .sidebarToggle: return .sidebarToggle
        case .inspectorToggle: return .inspectorToggle
        case .imagesShow: return .imagesShow
        case .screenshotTake: return .screenshotTake
        case .focusToggle: return .focusToggle
        case .appZoomIn: return .appZoomIn
        case .appZoomOut: return .appZoomOut
        case .appZoomReset: return .appZoomReset
        case .terminalSearch: return .terminalSearch(nil)
        case .appFeedback: return .appFeedback
        case .appRate: return .appRate
        case .yoursPick: return .yoursPick
        case .yoursAsk: return .yoursAsk
        case .yoursFloating: return .yoursFloating
        case .layoutReset: return .layoutReset
        case .tabBarBack: return .tabBarBack
        case .layoutChoose: return .layoutChoose
        case .layoutClone: return .layoutClone
        case .layoutAdd: return .layoutAdd
        case .modsBring: return .herdrBring(nil)
        case .historyOpen: return .historyOpen
        case .windowMinimize: return .windowMinimize
        case .windowZoom: return .windowZoom
        case .windowFullscreen: return .windowFullscreen
        case .windowClose: return .windowClose
        case .settingsOpen: return .settingsOpen(nil)
        case .lookTheme: return choice.map { .lookTheme($0) }
        case .lookAppearance:
            switch choice {
            case "light": return .lookAppearance(.light)
            case "dark": return .lookAppearance(.dark)
            case "system": return .lookAppearance(.matchMac)
            default: return nil
            }
        case .yoursShow: return choice.map { .yoursShow($0) }
        case .projectRemove: return model.selectedProject.map { .projectRemove($0.id) }
        case .projectEnv: return model.selectedProject.map { .projectEnv($0.id) }
        case .projectCommands: return .projectCommands(model.selectedProject?.id)
        case .commandRun: return .commandRun
        case .sqlOpen: return .sqlOpen
        case .tabPeek: return choice.map { .tabPeek($0) }
        case .terminalScroll:
            switch choice {
            case "top": return .terminalScroll(.top)
            case "bottom": return .terminalScroll(.bottom)
            default: return nil
            }
        case .yoursMove:
            // "<view> <slot>", as `choices(.yoursPlace)` gives it.
            guard let words = choice?.split(separator: " "), words.count == 2 else { return nil }
            return .yoursMove(String(words[0]), slot: String(words[1]))
        case .tabHandOff: return tab.map { .tabHandOff($0) }
        case .tabClose: return tab.map { .tabClose($0) }
        case .tabReopen: return .tabReopen(nil)
        // Not listed (`entry`): a server's row runs them.
        case .serverStop, .serverStart, .serverOpen, .serverPreview: return nil
        case .tabRename: return tab.map { .tabRename($0) }
        case .tabPin: return tab.map { .tabPin($0) }
        case .tabSettle: return tab.map { .tabSettle($0) }
        case .tabUnsettle: return .tabUnsettle(nil)
        case .tabSnooze:
            guard let tab, let preset = choice.flatMap(SnoozePreset.init(rawValue:)) else { return nil }
            if preset == .custom { return .tabSnoozeCustom(tab) }
            guard let selected = model.selectedTab,
                  let date = SnoozeMenu.choices(for: selected, now: model.clock()).first(where: { $0.preset == preset })?.date
            else { return nil }
            return .tabSnooze(tab, until: date)
        case .tabWake:
            guard let choice else { return nil }
            return .tabWake(choice.isEmpty ? nil : choice)
        case .groupNew: return tab.map { .groupNew(tab: $0, announce: .canvas) }
        case .splitSwap: return tab.map { .splitSwap($0) }
        case .splitSeparate: return tab.map { .splitSeparate($0) }
        case .groupRename: return group.map { .groupRename($0) }
        case .groupToggle: return group.map { .groupToggle($0) }
        case .groupUngroup: return group.map { .groupUngroup($0, announce: .canvas) }
        case .groupClose: return group.map { .groupClose($0) }
        case .groupBranch: return tab.map { .groupBranch(tab: $0, name: nil, announce: .canvas) }
        case .projectRename: return model.selectedProject.map { .projectRename($0.id, inList: false) }
        case .projectColor:
            guard let project = model.selectedProject, let color = choice.flatMap(ProjectColor.init(rawValue:)) else {
                return nil
            }
            return .projectColor(project.id, color)
        case .tabFile:
            guard let tab, let choice else { return nil }
            return .tabFile(tab, group: choice.isEmpty ? nil : choice, announce: .canvas)
        case .groupTint:
            guard let group, let tint = choice.flatMap(GroupTint.init(rawValue:)) else { return nil }
            return .groupTint(group, tint)
        case .splitWith:
            guard let tab, let choice else { return nil }
            return .splitWith(tab, choice)
        case .sidebarMode:
            guard let mode = choice.flatMap(SidebarMode.init(rawValue:)) else { return nil }
            return .sidebarMode(mode)
        case .sidebarAll:
            guard let sort = choice.flatMap(AllSort.init(rawValue:)) else { return nil }
            return .sidebarAll(sort)
        case .tabFocus, .projectSwitch, .projectJump, .searchOpen, .searchFind, .clipboardWrite, .recipeSave,
             .layoutShow, .layoutHide, .layoutToggle, .layoutSelect, .layoutResize, .layoutUse,
             .agentFocus, .agentNext, .agentPrevious, .tabMove, .agentsOrder, .projectMove, .yoursOpen, .layoutSet, .appHide,
             .appHelp, .appWhatsNew, .overlayClose:
            return nil
        }
    }

    // MARK: Matching

    /// How well `query` names `item`: 3 the title starts with it, 2 a word of the title does, 1 the title or
    /// section has it inside; nil no match. Case and accents don't count. Words split as tab search splits titles.
    static func score(_ item: CommandItem, query: String) -> Int? { score(title: item.title, section: item.section, query: query) }

    static func score(title: String, section: String, query: String) -> Int? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
        if title.range(of: q, options: options) != nil { return 3 }
        let words = title.split(whereSeparator: { $0.isWhitespace || "-_/.".contains($0) })
        if words.contains(where: { $0.range(of: q, options: options) != nil }) { return 2 }
        if title.localizedStandardContains(q) || section.localizedStandardContains(q) { return 1 }
        return nil
    }

    /// What ⌘K lists for `query`: the matching actions that can run, best first (registry order breaks ties), and
    /// whether they lead the results. They lead when one names the query (a title or a title's word starts with it);
    /// then up to 8 show, else up to 4 after the results.
    static func matches(_ query: String, in model: any WorkspaceReading, tabShown: Bool = true,
                        layout: CoralLayout? = nil, hasImages: Bool = false, tabBarEdited: Bool = false) -> (items: [CommandItem], lead: Bool) {
        let scored = all.enumerated()
            .compactMap { offset, item in score(item, query: query).map { (item, $0, offset) } }
            .filter { available($0.0, in: model, tabShown: tabShown, layout: layout, hasImages: hasImages, tabBarEdited: tabBarEdited) }
            .sorted { ($1.1, $0.2) < ($0.1, $1.2) }
        let lead = (scored.first?.1 ?? 0) >= 2
        return (scored.prefix(lead ? leadingLimit : mixedLimit).map(\.0), lead)
    }

    /// Empty ⌘K's suggestions: the actions run most from ⌘K in this window, then the defaults, that can run now.
    static func suggestions(uses: [CoralAction.Name: Int], in model: any WorkspaceReading, tabShown: Bool = true,
                            layout: CoralLayout? = nil, hasImages: Bool = false, tabBarEdited: Bool = false) -> [CommandItem] {
        let used = uses.sorted { ($1.value, $0.key.rawValue) < ($0.value, $1.key.rawValue) }.map(\.key)
        var seen = Set<CoralAction.Name>()
        return (used + defaultSuggestions)
            .filter { seen.insert($0).inserted }
            .compactMap(entry(for:))
            .filter { available($0, in: model, tabShown: tabShown, layout: layout, hasImages: hasImages, tabBarEdited: tabBarEdited) }
            .prefix(suggestionCount)
            .map { $0 }
    }
}

// MARK: Rows from elsewhere (docs/39 section 10.2: Lane D's mod commands)

/// A mod's command as a row of ⌘K (K5). It names its mod, which is its section ("Mod · Orrery"), so it never passes
/// for one of Coral's own; a title that is one of Coral's is left out, and keys Coral or the card uses are not shown.
struct ProvidedCommand: Identifiable, Hashable, Sendable {
    /// The mod's folder id, and its name as `mod.json` gives it.
    let mod: String
    let modName: String
    /// The command's name, as `onEvent("command", { name })` gets it.
    let id: String
    let title: String
    /// The keys bound to it, as the Shortcuts page shows them; nil for none.
    var keys: String?

    var section: String { "Mod · " + PartFinding.plain(modName, limit: 40) }
}

/// Something that adds mods' commands to ⌘K (`CommandList.register`). It is asked for its rows each time the box
/// lists, and is handed nothing of the window. Picking a row never runs the provider's own code: Coral sends the
/// command to the mod's copies on screen as a person's `.command` activation (`PartsManager.sendCommand`), so every
/// act it causes goes through `admit`.
@MainActor
struct CommandProvider {
    let id: String
    let rows: @MainActor () -> [ProvidedCommand]
}

/// One provided row as the box lists it.
struct ProvidedRow: Hashable, Sendable {
    let provider: String
    let row: ProvidedCommand
    /// What the box keys it by (`PanelRow.provided`).
    var key: String { [provider, row.mod, row.id].joined(separator: "\u{0}") }
}

extension CommandList {
    private(set) static var providers: [CommandProvider] = []
    /// Sends a picked row's command to its mod. Tests stand one in.
    static var sendCommand: @MainActor (_ command: String, _ mod: String) -> Void = { PartsManager.shared.sendCommand($0, of: $1) }

    /// Adds `provider`'s rows to ⌘K from the next listing on. One per id: a later one replaces it.
    static func register(_ provider: CommandProvider) {
        providers.removeAll { $0.id == provider.id }
        providers.append(provider)
    }

    static func unregister(_ id: String) { providers.removeAll { $0.id == id } }

    /// Every provided row, each provider's in its own order. Left out: a row with no title or one seen before from the
    /// same mod, and one whose title is one of Coral's actions'. Keys Coral's own actions or the card use are dropped.
    static func provided() -> [ProvidedRow] {
        let coralTitles = Set(all.map { $0.title.lowercased() })
        let coralKeys = Set(CoralAction.Name.allCases.compactMap(keys)).union(ModActionAsks.reservedKeys)
        return providers.flatMap { provider in
            var seen = Set<String>()
            return provider.rows().compactMap { row -> ProvidedRow? in
                let title = PartFinding.plain(row.title, limit: 80).trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty, PartFiles.isID(row.mod), !coralTitles.contains(title.lowercased()),
                      seen.insert(row.mod + "\u{0}" + row.id).inserted else { return nil }
                var kept = ProvidedCommand(mod: row.mod, modName: row.modName, id: row.id, title: title, keys: row.keys)
                if let keys = row.keys, coralKeys.contains(keys) { kept.keys = nil }
                return ProvidedRow(provider: provider.id, row: kept)
            }
        }
    }

    /// The provided rows `query` names, best first, at most `limit`; none for an empty query (empty ⌘K suggests
    /// Coral's own actions only).
    static func providedMatches(_ query: String, limit: Int = leadingLimit) -> [ProvidedRow] {
        provided().enumerated()
            .compactMap { offset, row in score(title: row.row.title, section: row.row.section, query: query).map { (row, $0, offset) } }
            .sorted { ($1.1, $0.2) < ($0.1, $1.2) }
            .prefix(limit).map(\.0)
    }

    /// Sends a provided row's command to its mod, by its key; false when its provider or the row is gone.
    @discardableResult
    static func runProvided(_ key: String) -> Bool {
        guard let row = provided().first(where: { $0.key == key }) else { return false }
        sendCommand(row.row.id, row.row.mod)
        return true
    }
}
