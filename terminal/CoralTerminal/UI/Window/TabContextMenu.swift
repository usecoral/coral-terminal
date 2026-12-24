import AppKit
import SwiftUI
import TerminalKit

/// The native menus on a tab (screen 5): the right-click menu with Move to group and the color swatches,
/// and the Move menu the "filed" toast opens; and the menus of a group header and a project (T2.5, R.8). One per
/// window.
@MainActor
final class TabMenus: NSObject, NSMenuDelegate {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    weak var window: NSWindow?
    /// Hand off (T5.14): whether a tab can hand off now. Sample tabs keep "Not in this build yet".
    weak var handoffs: TerminalHandoffs?
    /// The agent's own session id and the folder it runs in, for Copy resume command (S.3); nil while it isn't known.
    /// The window reads it from the agent's hooks and its launch.
    var resumeSession: @MainActor (TabItem) -> (id: String, folder: String)? = { _ in nil }
    /// Opens tabs for a group's New Terminal and New agent.
    weak var starter: TabStarter?

    init(actions: CoralActions, ui: WorkspaceUI) {
        self.actions = actions
        self.ui = ui
    }

    func notInBuild() {
        actions.showToast(Toast(text: "Not in this build yet", plain: true))
    }

    // MARK: Showing

    /// Right-click on a row: the menu opens at the pointer and the row is outlined while it shows.
    func popContextMenu(for tab: String, with event: NSEvent) {
        guard let view = window?.contentView, let menu = contextMenu(for: tab) else { return }
        ui.hideCard()
        withAnimation(Motion.hover) { ui.menuTabID = tab }
        menu.delegate = self
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    /// ⋯ on a hovered tab (T2.12, Figma HV2, HV5): the same menu as a right-click, under the button (`frame`, window
    /// coordinates, top-left origin), the tab outlined while it shows.
    func popTabMenu(for tab: String, under frame: CGRect) {
        guard let view = window?.contentView, let menu = contextMenu(for: tab) else { return }
        let x = frame.minX, y = frame.maxY + 4
        pop(menu, for: tab) {
            menu.popUp(positioning: nil, at: CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), in: view)
        }
    }

    /// Right-click on a group header or a project row: its menu at the pointer, the header or row outlined while it
    /// shows (`menuTabID` holds its id).
    func popContextMenu(forGroup group: String, with event: NSEvent) {
        guard let view = window?.contentView, let menu = groupMenu(for: group) else { return }
        pop(menu, for: group) { NSMenu.popUpContextMenu(menu, with: event, for: view) }
    }

    func popContextMenu(forProject project: String, with event: NSEvent) {
        guard let view = window?.contentView, let menu = projectMenu(for: project, inHeader: false) else { return }
        pop(menu, for: project) { NSMenu.popUpContextMenu(menu, with: event, for: view) }
    }

    /// The sidebar header's menu, under the header (`frame`, window coordinates, top-left origin).
    func popProjectMenu(for project: String, under frame: CGRect) {
        guard let view = window?.contentView, let menu = projectMenu(for: project, inHeader: true) else { return }
        let x = frame.minX + 4, y = frame.maxY + 4
        pop(menu, for: nil) {
            menu.popUp(positioning: nil, at: CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), in: view)
        }
    }

    /// All's header menu (Figma "All · 4"), under the header: how All lists its tabs, and Add project….
    func popAllMenu(under frame: CGRect) {
        guard let view = window?.contentView else { return }
        let menu = allMenu()
        let x = frame.minX + 4, y = frame.maxY + 4
        pop(menu, for: nil) {
            menu.popUp(positioning: nil, at: CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), in: view)
        }
    }

    private func pop(_ menu: NSMenu, for id: String?, show: () -> Void) {
        ui.hideCard()
        if let id { withAnimation(Motion.hover) { ui.menuTabID = id } }
        menu.delegate = self
        show()
    }

    /// The toast's Move (button or ⌘M): the groups of the tab's project, just above the toast.
    func popMoveMenu(for tab: String) {
        guard let view = window?.contentView, let menu = moveMenu(for: tab, announce: .canvas) else { return }
        ui.hideCard()
        withAnimation(Motion.hover) { ui.menuTabID = tab }
        menu.delegate = self
        let frame = ui.toastFrame
        let anchor = CGPoint(x: frame.maxX - 120, y: frame.minY - 8)
        let height = view.bounds.height
        // The menu grows down from the point; start it high enough that it ends just above the toast.
        let menuHeight = menu.size.height
        let top = view.isFlipped ? anchor.y - menuHeight : height - anchor.y + menuHeight
        menu.popUp(positioning: nil, at: CGPoint(x: anchor.x, y: top), in: view)
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            withAnimation(Motion.hover) { ui.menuTabID = nil }
        }
    }

    // MARK: Building

    /// The row's menu. Every item runs a named action (F.2).
    func contextMenu(for id: String) -> NSMenu? {
        let model = model
        guard let tab = model.tabs.first(where: { $0.id == id }),
              let project = model.projects.first(where: { $0.id == tab.projectID }) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // A look without switching (K3+): never at the open tab, which already shows.
        if id != model.selectedTabID {
            menu.addItem(item("Peek", .tabPeek(id)))
            menu.addItem(.separator())
        }
        menu.addItem(item(tab.pinned ? "Unpin tab" : "Pin tab", .tabPin(id)))
        let move = NSMenuItem(title: "Move to group", action: nil, keyEquivalent: "")
        move.submenu = moveMenu(for: id, announce: .sidebar)
        menu.addItem(move)
        if tab.groupID != nil {
            menu.addItem(item("Remove from group", .tabFile(id, group: nil, announce: .sidebar)))
        }
        menu.addItem(item("New group with tab", .groupNew(tab: id, announce: .sidebar)))
        menu.addItem(.separator())
        addSplitItems(to: menu, tab: tab)
        menu.addItem(item("Rename tab", .tabRename(id), key: "\r", mods: []))
        if let group = tab.groupID {
            menu.addItem(item("Rename group", .groupRename(group)))
        }
        // Moves as the list shows it (T2.12): up and down beside the tabs, left and right on the strip.
        let across = ui.layout.tabbar.contains(.tabStrip)
        for (title, step, action, key) in [(across ? "Move left" : "Move up", -1, CoralAction.tabMoveUp(id), NSUpArrowFunctionKey),
                                           (across ? "Move right" : "Move down", 1, .tabMoveDown(id), NSDownArrowFunctionKey)] {
            // ⌥⌘↑ and ⌥⌘↓ move the open tab: shown on its own menu, in the list beside the tabs, where they do the same.
            let shown = id == model.selectedTabID && !across ? UnicodeScalar(key).map { String(Character($0)) } : nil
            let move = item(title, action, key: shown ?? "", mods: shown == nil ? [] : [.option, .command])
            move.isEnabled = CommandList.canMove(tab, by: step, in: model)
            menu.addItem(move)
        }
        menu.addItem(.separator())
        if !tab.branch.isEmpty { menu.addItem(item("Copy branch", .clipboardWrite(tab.branch))) }
        menu.addItem(item("Copy title", .clipboardWrite(tab.title)))
        // T5.24: another agent takes it as a mention, pasted in its message box or at its prompt. Never a
        // named action: only the person's click may copy one.
        if tab.isAgent, PartAsks.route(for: tab.kind) == .type {
            let copy = NSMenuItem(title: "Copy mention", action: #selector(copyMention(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = id
            menu.addItem(copy)
        }
        let folder = (project.path as NSString).expandingTildeInPath
        menu.addItem(item("Copy folder path", .clipboardWrite(folder)))
        // Copilot and opencode get no item: no resume of theirs has been checked against the id their hooks send.
        if Self.resumes(tab.kind) {
            let here = model.launches[id]?.workingFolder ?? folder
            if let command = Self.resumeCommand(tab, folder: here, session: resumeSession(tab)) {
                menu.addItem(item("Copy resume command", .clipboardWrite(command)))
            } else {
                // The agent's session id isn't known yet: nothing to copy would resume it.
                let resume = item("Copy resume command", .clipboardWrite(""))
                resume.isEnabled = false
                menu.addItem(resume)
            }
        }
        menu.addItem(.separator())
        let handoff = item("Hand off to a fresh session", .tabHandOff(id), key: "h", mods: [.shift])
        // Sample agent tabs have no launch and keep "Not in this build yet"; a Terminal tab never hands off.
        if let handoffs, model.launches[id] != nil || !tab.isAgent { handoff.isEnabled = handoffs.canHandOff(tab) }
        menu.addItem(handoff)
        if Unfinished.shows(.recipe) { menu.addItem(item("Save as recipe", .recipeSave(id))) }
        menu.addItem(.separator())
        // PA1: the soft close, next to Close: off the list, still running. ⌘. puts the open tab away.
        let open = id == model.selectedTabID
        if model.isSnoozed(id) {
            // AS9 (Figma SZ1): a snoozed tab's Bring back is Wake now.
            menu.addItem(item("Wake now", .tabWake(id)))
        } else {
            if model.isPutAway(id) {
                menu.addItem(item("Bring back", .tabUnsettle(id)))
            } else {
                menu.addItem(item(model.split(of: id) == nil ? "Put away" : "Put away both sides", .tabSettle(id),
                                  key: open ? "." : "", mods: open ? [.command] : []))
            }
            // Put away with a time. ⌥⌘. snoozes the open tab until tomorrow.
            let snooze = NSMenuItem(title: "Snooze", action: nil, keyEquivalent: "")
            snooze.submenu = SnoozeMenu.submenu(for: tab, actions: actions)
            snooze.isEnabled = tab.status != .needsYou && model.ask(for: id) == nil
            menu.addItem(snooze)
        }
        // AP1: the automatic rules leave a tab kept in the list alone.
        let keep = item("Keep in the list", .tabKeep(id))
        keep.state = model.isKeptInList(id) ? .on : .off
        menu.addItem(keep)
        menu.addItem(item(model.split(of: id) == nil ? "Close tab" : "Close this side", .tabClose(id), key: "w",
                          mods: [.command]))
        let strip = ui.layout.hasTabStrip
        let closeOthers = item("Close other tabs…", .tabCloseOthers(id))
        closeOthers.isEnabled = !Self.otherTabs(than: id, in: model, strip: strip).isEmpty
        menu.addItem(closeOthers)
        let closeAfter = item(across ? "Close tabs to the right…" : "Close tabs below…", .tabCloseAfter(id))
        closeAfter.isEnabled = !Self.tabsAfter(id, in: model, strip: strip).isEmpty
        menu.addItem(closeAfter)
        if let group = model.group(tab.groupID) {
            menu.addItem(.separator())
            let swatches = NSMenuItem()
            swatches.view = SwatchRow(group: group.tint) { [actions] tint in
                actions.perform(.groupTint(group.id, tint))
            }
            menu.addItem(swatches)
        }
        addTabBarBack(to: menu)
        return menu
    }

    /// The strip's own right-click (D14.4): while it is drawn from the person's edited copy, the way back to Coral's.
    /// Nothing marks the change; this is where the way back is.
    private func addTabBarBack(to menu: NSMenu) {
        guard TabStripPiece.editedInUse(ui, model: model) else { return }
        menu.addItem(.separator())
        menu.addItem(item("Back to Coral's tab bar", .tabBarBack))
    }

    /// Close other tabs (T2.12): every other tab of the list the tab is in (its project, or All; on the strip, the
    /// strip's), pinned and put-away ones kept: only what the list shows closes.
    static func otherTabs(than id: String, in model: any WorkspaceReading, strip: Bool) -> [String] {
        guard let tab = model.tabs.first(where: { $0.id == id }) else { return [] }
        let list = strip ? stripOrder(model)
            : model.allShown ? model.visibleTabOrder() : model.shown(model.tabs.filter { $0.projectID == tab.projectID }).map(\.id)
        let pinned = Set(model.tabs.filter(\.pinned).map(\.id))
        return list.filter { $0 != id && !pinned.contains($0) }
    }

    /// Close tabs below (to the right on the strip): the tabs after it in the order the list shows, pinned ones kept.
    /// A folded group's tabs aren't shown, so they stay. The strip always draws group order, whatever the sidebar's
    /// Groups / By state switch says, so on the strip its own order counts.
    static func tabsAfter(_ id: String, in model: any WorkspaceReading, strip: Bool) -> [String] {
        let order = strip ? stripOrder(model) : model.visibleTabOrder()
        guard let i = order.firstIndex(of: id) else { return [] }
        let pinned = Set(model.tabs.filter(\.pinned).map(\.id))
        return order[(i + 1)...].filter { !pinned.contains($0) }
    }

    /// The strip's tabs, left to right.
    private static func stripOrder(_ model: any WorkspaceReading) -> [String] {
        TabStrip.items(project: model.selectedProjectID, model: model).compactMap(\.tabID)
    }

    /// "Close 3 other tabs?", "Close the tab below?".
    nonisolated static func closeTitle(_ count: Int, which: String) -> String {
        if count == 1 { return which == "other" ? "Close the other tab?" : "Close the tab \(which)?" }
        return which == "other" ? "Close \(count) other tabs?" : "Close \(count) tabs \(which)?"
    }

    /// A group header's menu (T2.5, Figma "Groups · G1"): start something in it, rename, fold, ungroup, close its
    /// tabs, and its color.
    func groupMenu(for id: String) -> NSMenu? {
        guard let group = model.group(id) else { return nil }
        let count = model.tabs(inGroup: id).count
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let starter, model.projects.contains(where: { $0.id == group.projectID }) {
            menu.addItem(ClosureMenuItem(title: "New Terminal in group") { [ui] in
                GroupStart.terminal(in: group, ui: ui, starter: starter)
            })
            menu.addItem(ClosureMenuItem(title: "New agent in group…") { [ui, model] in
                GroupStart.newAgent(in: id, model: model, ui: ui)
            })
            menu.addItem(.separator())
        }
        menu.addItem(item("Rename group", .groupRename(id)))
        menu.addItem(item(model.isCollapsed(id) ? "Open group" : "Fold group", .groupToggle(id)))
        menu.addItem(.separator())
        menu.addItem(item("Ungroup", .groupUngroup(id, announce: .sidebar)))
        menu.addItem(item(count == 1 ? "Close 1 tab…" : "Close \(count) tabs…", .groupClose(id)))
        menu.addItem(.separator())
        let swatches = NSMenuItem()
        swatches.view = SwatchRow(group: group.tint) { [actions] tint in actions.perform(.groupTint(id, tint)) }
        menu.addItem(swatches)
        return menu
    }

    /// A project's menu (R.8, Figma "Projects · A1" and "A+C 1"): Rename…, Open in Finder and its color; from the
    /// sidebar's header also how the list shows and Add project….
    func projectMenu(for id: String, inHeader: Bool) -> NSMenu? {
        guard let project = model.projects.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Renamed where it was asked for: the header, or this row in Projects.
        menu.addItem(item("Rename…", .projectRename(id, inList: !inHeader)))
        let finder = ClosureMenuItem(title: "Open in Finder") { [actions] in
            guard let folder = project.folder else { return }
            if !NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder) {
                actions.showToast(Toast(text: "Can't find \(project.path)"))
            }
        }
        finder.isEnabled = project.folder != nil
        menu.addItem(finder)
        // Its .env keys and the ones its code needs, on the right (Figma EV4). Not Home's: that's the whole home folder.
        if !model.isHome(id) {
            let env = item("Environment variables…", .projectEnv(id))
            env.isEnabled = project.folder != nil
            menu.addItem(env)
        }
        // Its saved commands and the ones found in it (Figma SC2); Home's are Everywhere's.
        menu.addItem(item("Commands…", .projectCommands(id)))
        if inHeader {
            menu.addItem(.separator())
            for (title, mode) in [("Show by group", SidebarMode.groups), ("Show by state", .byState)] {
                let entry = item(title, .sidebarMode(mode))
                entry.state = model.sidebarMode == mode ? .on : .off
                menu.addItem(entry)
            }
            menu.addItem(.separator())
            menu.addItem(item("Add project…", .projectAdd, key: "o", mods: [.command, .shift]))
        }
        // Its ⌃ place (K3+): the list itself sorts by last use, so the place is the key that opens it. Then Remove,
        // for any project but Home, even the only one.
        let listed = model.listedProjects
        let place = listed.firstIndex { $0.id == id }
        if place != nil || !model.isHome(id) { menu.addItem(.separator()) }
        if let place, listed.count > 1 {
            let shortcut = NSMenuItem(title: "Shortcut", action: nil, keyEquivalent: "")
            let places = NSMenu(title: "Shortcut")
            places.autoenablesItems = false
            for (i, other) in listed.prefix(9).enumerated() {
                let entry = item("⌃\(i + 1)  \(other.name)", .projectMove(id, index: i))
                entry.state = i == place ? .on : .off
                // Pinned projects keep ahead of the others: a place across that line can't be taken.
                entry.isEnabled = i == place || other.pinned == project.pinned
                entry.setAccessibilityLabel("Shortcut Control \(i + 1), now \(other.name)")
                places.addItem(entry)
            }
            shortcut.submenu = places
            menu.addItem(shortcut)
        }
        if !model.isHome(id) { menu.addItem(item("Remove from Coral…", .projectRemove(id))) }
        menu.addItem(.separator())
        let swatches = NSMenuItem()
        swatches.view = SwatchRow(project: project.color) { [actions] color in actions.perform(.projectColor(id, color)) }
        menu.addItem(swatches)
        return menu
    }

    /// All's menu (Figma "All · 4"): Show by project, Show by state, Show as one list, the current one ticked, then
    /// where new Terminals start (T2.11, Figma K6), then Add project…. No Rename, color or Open in Finder: All is not
    /// a folder.
    func allMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for sort in AllSort.allCases {
            let entry = item(sort.title, .sidebarAll(sort))
            entry.state = model.allSort == sort ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        // One project order everywhere: All's sections, the Projects list and ⌃1 to ⌃9. Dragging a project picks yours.
        for (title, az) in [("Projects A to Z", true), ("Projects in Your Order", false)] {
            let entry = ClosureMenuItem(title: title) { [weak self] in self?.actions.setProjectsAZ(az) }
            entry.state = model.projectsAZ == az ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        addStartFolderItems(to: menu)
        menu.addItem(.separator())
        menu.addItem(item("Add project…", .projectAdd, key: "o", mods: [.command, .shift]))
        return menu
    }

    /// "New Terminals start in": the folder most projects sit in (the default), the home folder, the one picked, then
    /// Choose a Folder…. The one in use is ticked.
    private func addStartFolderItems(to menu: NSMenu) {
        let settings = TerminalSettings.shared
        let home = model.homeFolder
        let auto = HomeStart.automatic(projectFolders: model.listedProjects.compactMap(\.folder), home: home)
        let chosen = settings.homeStartFolder.flatMap { HomeStart.isFolder($0) ? $0 : nil }
        let heading = NSMenuItem(title: "New Terminals start in", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        var folders: [(path: String, title: String, pick: String?)] = [(auto, Project.shownPath(auto), nil)]
        if auto != home { folders.append((home, "~  (your home folder)", home)) }
        if let chosen, chosen != auto, chosen != home { folders.append((chosen, Project.shownPath(chosen), chosen)) }
        let inUse = chosen ?? auto
        for folder in folders {
            let entry = ClosureMenuItem(title: folder.title) { [weak self] in
                // The automatic one is kept as "automatic", so it follows the projects as they change.
                settings.homeStartFolder = folder.pick
                self?.ui.focusTerminal()
            }
            entry.state = folder.path == inUse ? .on : .off
            entry.indentationLevel = 1
            menu.addItem(entry)
        }
        let choose = ClosureMenuItem(title: "Choose a Folder…") { [weak self] in self?.chooseStartFolder() }
        choose.indentationLevel = 1
        menu.addItem(choose)
    }

    /// A folder panel as a sheet on the window: the folder picked is where Home's Terminals start from now on.
    private func chooseStartFolder() {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.message = "New Terminals in Home start in this folder."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Use"
        TrustSheets.run(panel, on: window) { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                if response == .OK, let url = panel?.url {
                    TerminalSettings.shared.homeStartFolder = Worktrees.canonical(url.path)
                }
                self?.ui.focusTerminal()
            }
        }
    }

    /// Split tabs (T1.2, Figma C2): New Terminal beside and Put a tab beside; in a pair also Swap sides, Show one side
    /// and Separate the tabs. The same verbs as Chrome's split view, plus the terminal's zoom.
    private func addSplitItems(to menu: NSMenu, tab: TabItem) {
        menu.addItem(item("New Terminal beside", .splitNew(tab.id), key: "d", mods: [.command]))
        let others = model.sidebarOrder(tab.projectID).filter { $0.id != tab.id && model.split(of: tab.id)?.contains($0.id) != true }
        let beside = NSMenuItem(title: "Put a tab beside", action: nil, keyEquivalent: "")
        let list = NSMenu(title: "Put a tab beside")
        list.autoenablesItems = false
        for other in others {
            list.addItem(item(other.title, .splitWith(tab.id, other.id)))
        }
        beside.submenu = list
        beside.isEnabled = !others.isEmpty
        menu.addItem(beside)
        if model.split(of: tab.id) != nil {
            menu.addItem(.separator())
            menu.addItem(item("Swap sides", .splitSwap(tab.id)))
            let zoomed = model.split(of: tab.id)?.zoomed == true
            menu.addItem(item(zoomed ? "Show both sides" : "Show one side", .splitZoom(tab.id), key: "\r",
                              mods: [.command, .shift]))
            menu.addItem(item("Separate the tabs", .splitSeparate(tab.id)))
        }
        menu.addItem(.separator())
    }

    /// The project's groups and "New group…". `announce`: where the "Moved to …" toast shows, by the menu
    /// the move came from.
    func moveMenu(for id: String, announce: ToastPlace) -> NSMenu? {
        guard let tab = model.tabs.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu(title: "Move to group")
        menu.autoenablesItems = false
        for group in model.groups(in: tab.projectID) {
            let entry = item(group.name, .tabFile(id, group: group.id, announce: announce))
            entry.image = Self.dot(group.tint)
            entry.state = group.id == tab.groupID ? .on : .off
            menu.addItem(entry)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item("New group…", .groupNew(tab: id, announce: announce)))
        return menu
    }

    @objc private func copyMention(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        guard MentionMenu.isOn else {
            // Never copies words that would allow nothing.
            return actions.showToast(Toast(text: "Turn on Agents can start agents in Settings › Agents first"))
        }
        Task { @MainActor [ui, actions] in
            if ui.mention(of: id) == nil { await MentionAliases.shared.refresh() }
            guard let mention = ui.mention(of: id) else {
                return actions.showToast(Toast(text: "Its agent isn't running yet"))
            }
            MentionPasteboard.write(mention)
            actions.showToast(Toast(text: "Copied. Paste it in another agent's message."))
        }
    }

    private func item(_ title: String, _ action: CoralAction, key: String = "",
                      mods: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = CoralActionMenuItem(title: title, action: action, actions: actions)
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = mods
        return item
    }

    nonisolated static func resumes(_ kind: AgentKind) -> Bool { [.shell, .claudeCode, .codex, .pi].contains(kind) }

    /// The command that opens the agent's conversation again (S.3): a shell's folder, or the agent's own session id in
    /// the folder it ran in (Claude Code and Codex look up a session by folder). nil for an agent whose id isn't known:
    /// Copilot and opencode report none. The id comes from hooks, so it is checked and quoted like the folder: a pasted
    /// command never runs more than the resume.
    nonisolated static func resumeCommand(_ tab: TabItem, folder: String,
                                          session: (id: String, folder: String)?) -> String? {
        if tab.kind == .shell { return "cd \(Shell.quote(folder))" }
        // Quoting stops the shell, not the agent: an id starting with "-" would read as one of its options.
        guard let session, StartCommand.resumable(session.id) != nil else { return nil }
        let cd = "cd \(Shell.quote(session.folder)) && "
        let id = Shell.quote(session.id)
        return switch tab.kind {
        case .claudeCode: cd + "claude --resume \(id)"
        case .codex: cd + "codex resume \(id)"
        case .antigravity: cd + "agy --conversation \(id)"
        case .pi: cd + "pi --session-id \(id)"
        case .copilot, .openCode, .shell: nil
        }
    }

    /// The group's color as a small dot for its menu item. `none` is an empty ring.
    private static func dot(_ tint: GroupTint) -> NSImage {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
            if let rgb = tint.rgb {
                NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).setFill()
                path.fill()
            } else {
                Theme.textTertiaryNS.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
            return true
        }
        return image
    }
}

/// A menu item that runs a named action.
final class CoralActionMenuItem: NSMenuItem {
    let coralAction: CoralAction
    private let actions: CoralActions

    init(title: String, action: CoralAction, actions: CoralActions) {
        coralAction = action
        self.actions = actions
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() {
        let actions = actions, action = coralAction
        MainActor.assumeIsolated { actions.perform(action) }
    }
}

/// A menu item that runs a closure: the steps that aren't named actions (opening a tab here, Finder).
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() {
        let run = run
        MainActor.assumeIsolated { run() }
    }
}

/// A row of colors at the bottom of a menu: a group's eight tints (the tab menu, a group header) or a project's six
/// tile colors (R.8). Clicking one picks it and closes the menu. The current one has a ring. VoiceOver reads each as a
/// button with its color's name, "selected" on the current one; ⌘K's Group color and Project color are the keyboard
/// way.
final class SwatchRow: NSView {
    struct Swatch {
        /// nil: no color, an empty ring.
        let color: RGB?
        let name: String
    }

    private let swatches: [Swatch]
    private let current: Int?
    private let pick: @MainActor (Int) -> Void
    private var hovered: Int?
    private lazy var elements: [NSAccessibilityElement] = swatches.indices.map { i in
        let element = SwatchElement(row: self, index: i)
        element.setAccessibilityRole(.button)
        element.setAccessibilityLabel(swatches[i].name + (i == current ? ", selected" : ""))
        element.setAccessibilityParent(self)
        return element
    }

    private static let diameter: CGFloat = 14
    private static let gap: CGFloat = 8
    private static let inset: CGFloat = 14

    convenience init(group current: GroupTint, pick: @escaping @MainActor (GroupTint) -> Void) {
        let tints = GroupTint.allCases
        self.init(swatches: tints.map { Swatch(color: $0.rgb, name: CommandList.tintName($0)) },
                  current: tints.firstIndex(of: current)) { pick(tints[$0]) }
    }

    convenience init(project current: RGB, pick: @escaping @MainActor (ProjectColor) -> Void) {
        let colors = ProjectColor.allCases
        self.init(swatches: colors.map { Swatch(color: $0.rgb, name: $0.title) },
                  current: ProjectColor(current).flatMap { colors.firstIndex(of: $0) }) { pick(colors[$0]) }
    }

    init(swatches: [Swatch], current: Int?, pick: @escaping @MainActor (Int) -> Void) {
        self.swatches = swatches
        self.current = current
        self.pick = pick
        let count = CGFloat(swatches.count)
        let width = Self.inset * 2 + count * Self.diameter + (count - 1) * Self.gap
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    fileprivate func rect(_ index: Int) -> NSRect {
        NSRect(x: Self.inset + CGFloat(index) * (Self.diameter + Self.gap), y: (bounds.height - Self.diameter) / 2,
               width: Self.diameter, height: Self.diameter)
    }

    private func index(at point: NSPoint) -> Int? {
        swatches.indices.first { rect($0).insetBy(dx: -Self.gap / 2, dy: -6).contains(point) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, swatch) in swatches.enumerated() {
            let r = rect(i)
            if let rgb = swatch.color {
                NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).setFill()
                NSBezierPath(ovalIn: r).fill()
            } else {
                let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                Theme.textTertiaryNS.setStroke()
                ring.stroke()
            }
            if i == current || i == hovered {
                let ring = NSBezierPath(ovalIn: r.insetBy(dx: -2.5, dy: -2.5))
                ring.lineWidth = 2
                (i == current ? Theme.textPrimaryNS : Theme.textTertiaryNS).setStroke()
                ring.stroke()
            }
        }
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways,
                                                              .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }

    override func mouseMoved(with event: NSEvent) { setHovered(index(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    private func setHovered(_ index: Int?) {
        guard index != hovered else { return }
        hovered = index
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let index = index(at: convert(event.locationInWindow, from: nil)) else { return }
        choose(index)
    }

    fileprivate func choose(_ index: Int) {
        enclosingMenuItem?.menu?.cancelTracking()
        // Let the menu finish closing so the recolor animates in the window, not behind the menu.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.pick(index) } }
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { elements }
}

/// One color of a `SwatchRow`, for VoiceOver: a button that picks it.
private final class SwatchElement: NSAccessibilityElement {
    private weak var row: SwatchRow?
    private let index: Int

    init(row: SwatchRow, index: Int) {
        self.row = row
        self.index = index
        super.init()
    }

    override func accessibilityFrame() -> NSRect {
        guard let row, let window = row.window else { return .zero }
        return window.convertToScreen(row.convert(row.rect(index), to: nil))
    }

    override func accessibilityPerformPress() -> Bool {
        guard let row else { return false }
        row.choose(index)
        return true
    }
}
