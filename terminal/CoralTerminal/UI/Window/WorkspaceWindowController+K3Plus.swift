import AppKit
import CoralKit
import CoralParts

// K3+ · more window actions (docs/39 "As built (K3+)"; Figma row "K3+ · more window actions"): each is the person's own
// first, with its own words and Undo, and then a name a mod's view may run (`CoralAction.Name.fromViews`).

/// What a project held when its Remove was asked: the card or the sheet said so, and Remove runs only while it still
/// does (K3+ review).
struct RemoveSnapshot: Equatable {
    var tabs: Set<String>
    var busy: Set<String>
    var servers: Int

    @MainActor
    init(_ project: String, in model: any WorkspaceReading) {
        let all = model.tabs(in: project)
        tabs = Set(all.map(\.id))
        busy = Set(all.filter { $0.isAgent && ($0.status == .working || $0.status == .needsYou) }.map(\.id))
        servers = all.reduce(0) { $0 + model.serverItems(for: $1.id).count }
    }
}

extension WorkspaceWindowController {
    /// The project's ⌃ place (the project menu's Shortcut, `project.move`): `place` from 0 among the listed projects,
    /// said with Undo.
    func moveProjectSaying(_ id: String, toPlace place: Int, mod: String? = nil) -> Bool {
        guard let from = model.listedProjects.firstIndex(where: { $0.id == id }), let project = model.projects.first(where: { $0.id == id }) else { return false }
        // Already there: nothing to say, and it counts as done.
        guard actions.moveProject(id, toPlace: place) else { return true }
        let now = model.listedProjects.firstIndex { $0.id == id }
        let words = now.map { $0 < 9 ? "\(project.name) is ⌃\($0 + 1) now" : "Moved \(project.name)" } ?? "Moved \(project.name)"
        ui.showChange(words, mod: mod) { [weak self] in
            guard let self, self.model.projects.contains(where: { $0.id == id }) else { return false }
            self.actions.moveProject(id, toPlace: from)
            return true
        }
        return true
    }

    /// Remove from Coral… (the project menu, ⌘K, `project.remove`): asks on the window's own sheet, as closing a group
    /// does, and removes only what the sheet said: a tab opened, closed or started working meanwhile stops it.
    func removeProjectAsking(_ id: String) -> Bool {
        guard let project = model.projects.first(where: { $0.id == id }), !model.isHome(id), window.attachedSheet == nil,
              starter.closing == nil else { return false }
        let tabs = model.tabs(in: id)
        let snapshot = RemoveSnapshot(id, in: model)
        let alert = NSAlert()
        alert.messageText = "Remove \(project.name) from Coral?"
        alert.informativeText = Self.removeProjectDetail(tabs, worktrees: tabs.contains { model.launches[$0.id]?.worktree != nil },
                                                         folder: project.folder.map(ModWindowActions.shownFolder), servers: snapshot.servers)
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let response = await TrustSheets.present(alert, on: self.window, escapeButton: 1)
            guard response == .alertFirstButtonReturn else { return }
            if self.removeProjectNow(id, expecting: snapshot) != nil {
                self.ui.showToast(Toast(text: "Not removed: \(project.name) changed while you were asked."))
            }
        }
        return true
    }

    /// "Its 3 tabs close and what runs in them stops. Claude 1 is still working. 2 servers run in it. Worktrees stay
    /// on disk. ~/code/core-api stays on disk."
    nonisolated static func removeProjectDetail(_ tabs: [TabItem], worktrees: Bool, folder: String? = nil, servers: Int = 0) -> String {
        let closing = switch tabs.count {
        case 0: ""
        case 1: "Its tab closes and what runs in it stops."
        default: "Its \(tabs.count) tabs close and what runs in them stops."
        }
        let serving = switch servers {
        case 0: ""
        case 1: "A server runs in it."
        default: "\(servers) servers run in it."
        }
        let files = folder.map { "\($0) stays on disk." } ?? "Files stay on disk."
        return [closing, closeGroupDetail(tabs, worktrees: worktrees), serving, files].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The project's tabs close and it leaves the window, with Undo: the person said Remove, here or on Coral's card
    /// for a mod. Undo brings back its row, place, groups and Recently closed; the database lets it go only once the
    /// step leaves the list or the window closes. `expecting`: what the sheet or the card said it held. `mod`: the mod
    /// whose card it was, so its step counts as the mod's and the keyboard goes nowhere after. Why not, or nil.
    func removeProjectNow(_ id: String, expecting: RemoveSnapshot? = nil, mod: String? = nil) -> String? {
        guard let project = model.projects.first(where: { $0.id == id }), !model.isHome(id) else { return "what it names is gone" }
        if let expecting, RemoveSnapshot(id, in: model) != expecting { return "the project changed while the card was up" }
        let wasOpen = model.selectedProjectID == id
        ui.closePeek()
        starter.closeAsked(model.tabs(in: id).map(\.id))
        guard let removed = actions.removeProject(id) else { return "its tabs didn't close" }
        ui.showChange("Removed \(project.name)", mod: mod, kind: "project.remove", discard: { [weak self] in
            self?.actions.forgetRemoved(id)
        }) { [weak self] in
            self?.actions.restoreProject(removed) ?? false
        }
        // A mod removed the open project: the keys go nowhere, not into another project's tab the person didn't pick.
        if mod != nil, wasOpen {
            DispatchQueue.main.async { [weak self] in self?.window.makeFirstResponder(nil) }
        }
        return nil
    }

    /// Peek (the tab menu, ⌘K, `tab.peek`): Coral's card over the canvas. `by`: the mod whose press opened it.
    func peek(_ id: String, by mod: String?) -> Bool {
        guard let tab = model.tabs.first(where: { $0.id == id }), window.attachedSheet == nil else { return false }
        return ui.openPeek(id, by: mod, name: tab.isAgent ? tab.agentName : tab.title)
    }

    /// The open tab's terminal scrolled (`terminal.scroll`): Coral's view of its history; the program sees nothing.
    func scrollOpenTerminal(_ how: CoralAction.TerminalScroll) -> Bool {
        guard let id = model.selectedTabID, let surface = store.existing(id) else { return false }
        return surface.scrollHistory(how)
    }

    /// `yours.open`: the view moved to the slot as "Move to" does, then shown, said with the mod's name when one
    /// asked. Only a view the folder holds, into a slot this layout has. Why not, or nil.
    func openYours(_ id: String, as slot: LayoutSlot, props: JSONValue? = nil, by mod: (id: String, name: String)?) -> String? {
        guard PartsManager.shared.isAvailable, canOpenTerminal else { return "the window can't open a mod now" }
        guard PartsManager.shared.parts[id] != nil else { return "there is no mod \(PartFinding.plain(id, limit: 40))" }
        guard !BundledMods.coralsOwn.contains(id) else { return CoralLayout.coralsOwnWords(id) }
        guard ui.layout.slotsForViews.contains(slot) else { return "this layout has no \(slot.title.lowercased())" }
        let name = PartsManager.shared.parts[id]?.name ?? id
        let place = slot == .pane ? "the right pane" : slot == .tab ? "a whole tab" : "a floating panel"
        let propsBefore = ui.yoursProps[id]
        ui.setYoursProps(id, props)
        guard ui.moveYours(id, to: slot, tab: model.selectedTab, saying: mod.map { "Mod “\($0.name)” opened \(name) as \(place)" },
                           mod: mod?.id) else {
            ui.setYoursProps(id, propsBefore)
            return "the layout refused it (its toast says why)"
        }
        if slot == .floating {
            // As herdr's dialog: the panel holds the keys until Esc or its ×, so Esc closes it and never reaches the
            // tab. A click on the tab gives the keys back to it.
            window.makeFirstResponder(nil)
            ui.floatingKeys = id
        } else if slot != .topbar {
            ui.focusTerminal()
        }
        return nil
    }

    /// `layout.set`: the layout that shows, as this whole file instead. Why not, or nil once it is in use.
    func setWholeLayout(_ text: String, by mod: (id: String, name: String)?) -> String? {
        guard PartsManager.shared.isAvailable, canOpenTerminal else { return "this build changes no layout" }
        return ui.setWholeLayout(text, by: mod)
    }

    /// What a mod's press runs here with the mod in its words and steps; nil for an action that is the same either way.
    func runForMod(_ action: CoralAction, mod: String, modName: String) -> ModActionRun? {
        func run(_ why: String?) -> ModActionRun { why.map(ModActionRun.refused) ?? .ran }
        switch action {
        case .tabPeek(let id): return peek(id, by: modName) ? .ran : .refused("the window can't peek now")
        case .yoursOpen(let id, let slot, let props): return run(openYours(id, as: slot, props: props, by: (mod, modName)))
        case .layoutSet(let text): return run(setWholeLayout(text, by: (mod, modName)))
        case .projectMove(let id, let index): return moveProjectSaying(id, toPlace: index, mod: mod) ? .ran : .refused("project.move: it isn't listed")
        case .overlayClose(let id): return run(ui.closeOverlay(id, of: mod))
        case .tabFocus(let id): return ui.openTabForView(id) ? .ran : .refused("there is no tab \(PartFinding.plain(id, limit: 40))")
        default: return nil
        }
    }

    /// What's new (`app.whats_new`, K3++): the page About's "What's new ↗" opens, and only that page.
    func openWhatsNew() -> Bool {
        guard let url = URL(string: CoralAction.whatsNewPage) else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// The window is on screen and Coral isn't hidden: a mod acts only on a window the person can see.
    var isShownForMods: Bool { !NSApp.isHidden && window.isVisible && !window.isMiniaturized }
}
