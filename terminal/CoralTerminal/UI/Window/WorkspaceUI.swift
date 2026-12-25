import AppKit
import CoralKit
import CoralParts
import Observation
import SwiftUI

/// How a tab shows its changes (Figma "Changes view · options"): A, a pane beside the chat; B, full width
/// with a "Chat" strip; C, their own window.
enum ChangesPresentation: Sendable {
    case pane, full, window
}

/// One window's view state that isn't workspace data: the hover card, the open context menu, the search
/// box, Overview, the floating composer, the side panels and focus requests. The model holds what the window shows; this holds how the pointer and keys
/// are moving through it.
@MainActor
@Observable
final class WorkspaceUI {
    /// SZ4: the limit resets each tab's card was put off for with Not now (this launch).
    var limitNotNow: [String: Date] = [:]
    /// Which window's state this is, counted from 1 as windows open. A layout's header runs a copy for each side of
    /// each window (L8) and names it by this.
    let serial: Int = WorkspaceUI.nextSerial()
    private static var serials = 0

    private static func nextSerial() -> Int {
        serials += 1
        return serials
    }

    /// Told as the Servers list opens, so it reads the ports now (T6.4).
    @ObservationIgnored var serversOpened: (() -> Void)?

    /// The closed tabs the menus list (T4.3). Its database comes with the real workspace; a sample window has none.
    let recentlyClosed = RecentlyClosed()

    /// The row the About and Last card is open for (screen 2).
    private(set) var hoverCardTabID: String?
    /// The row whose right-click menu is open (screen 5): a tab's, or a group header's or project row's id (T2.5,
    /// R.8). It gets a border while the menu shows.
    var menuTabID: String?
    /// The search box (⌘K, ⇧⌘F): open, what's typed, the highlighted result.
    private(set) var searchShown = false
    var searchQuery = ""
    #if CORAL_MEMORY
    /// Live debounced search over `Memory/` notes and `SessionIndex` past sessions (`MEM5.2`).
    let memorySearch = MemoryQuickSearch()
    #endif
    var searchSelection = 0 {
        didSet { if searchStep?.pick == .theme, searchSelection != themeStepStart { themeStepMoved = true } }
    }
    /// ⌘K "Theme…" (Figma TH3): where the highlight started, and whether the person moved it since. The windows try
    /// a theme only once it moved, so opening the step changes nothing on screen.
    @ObservationIgnored private var themeStepStart = 0
    private(set) var themeStepMoved = false
    /// The theme this window tries while ⌘K "Theme…" lists (`.some(nil)`: Coral's own), over the person's pick. This
    /// window's alone: another window keeps the pick.
    var themePreview: LayoutLook.ThemeChoice??
    /// What this window shows: what it tries in ⌘K, else a theme Settings tries in every window (Random, More themes),
    /// else the person's pick. A theme file shows only in a build that lists them (`LookThemes.theme`).
    var shownTheme: LayoutLook.ThemeChoice? {
        if let themePreview { return themePreview }
        if let trying = ThemeTrial.shared.trying { return trying }
        return TerminalSettings.shared.colorTheme
    }
    /// ⌘K lists actions with the results; ⇧⌘F only searches (P0.2).
    private(set) var searchCommands = true
    /// The action a second step picks a target for, shown as a chip in the field (Figma A3); nil lists as usual.
    private(set) var searchStep: CommandItem?
    /// How often each action ran from ⌘K in this window, for empty ⌘K's suggestions.
    private(set) var commandUses: [CoralAction.Name: Int] = [:]
    /// When ↑ or ↓ last moved a highlight (the search box's or a dropdown's). Rows the list scrolls under a
    /// still pointer don't take the highlight back for a moment after.
    @ObservationIgnored var keyboardNavigatedAt: Date?
    /// Bumped to move keyboard focus; the views watch the numbers, so asking twice works twice.
    private(set) var searchFocusRequest = 0
    private(set) var terminalFocusRequest = 0
    /// The agent a layout's agent block shows (L12), picked in a list of the layout's (`agent.focus`, `agent.next`);
    /// nil: the open tab's, else the first. Set through `pickAgent`.
    var agentPick: String?
    /// The order `agent.next` and `agent.previous` follow here (`agents.order`, herdr's `setAgentOrder`): these tabs
    /// first, the others after them in the list's order. Empty: the list's own.
    var agentOrder: [String] = []
    /// The canvas's tab that Show here moved into a layout's block (L12): the canvas says where it is until another
    /// tab opens there or the canvas's own Show here takes it back.
    var movedToBlock: String?
    /// What each layout block holds as the window last drew it (L12), for the keys (`WorkspaceWindowController`).
    @ObservationIgnored var blockHolding = BlockHolding.none
    /// The held tabs whose block is too small to draw an ask card (`HeldTab.drawsCard`): their keys answer nothing.
    @ObservationIgnored var cardlessHeld: Set<String> = []
    /// The frames the window shows a tree layout at (P8.11): where a press moves the window (`window_drag`). Nil while
    /// Coral's own list layout shows, which has none.
    @ObservationIgnored var shownFrames: LayoutFrames?
    /// Told when a block's tab changes while the keyboard may be in it: the window takes the keyboard back to the
    /// canvas, so keys meant for one agent never reach another (L12, docs/36 §12.1).
    @ObservationIgnored var blockTabsChanged: ((_ gone: Set<String>) -> Void)?
    /// A tab or group being dragged in the sidebar (U.5).
    let sidebarDrag = SidebarDragState()
    /// The window's tooltips.
    let tips = TipCenter()

    /// Where each visible row sits in window coordinates (top-left origin). Read by the right-click
    /// monitor; not observed, so updating it never redraws anything.
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    /// Which list last wrote each row's frame: the sidebar, the rail or the strip (T2.8). While the layout
    /// switches, the list leaving can't clear a frame the list coming in has just written.
    @ObservationIgnored private var rowFrameOwners: [String: RowList] = [:]

    enum RowList: Sendable { case sidebar, rail, strip }

    /// A row of `list` was laid out (a frame) or went away (nil).
    func setRowFrame(_ id: String, _ frame: CGRect?, from list: RowList) {
        if let frame {
            rowFrames[id] = frame
            rowFrameOwners[id] = list
        } else if rowFrameOwners[id] == list {
            rowFrames[id] = nil
            rowFrameOwners[id] = nil
        }
    }
    /// The part of the sidebar where rows can be seen; a row scrolled out of it can't be right-clicked.
    @ObservationIgnored var rowsViewport: CGRect = .zero
    /// Where each sidebar group header and Projects row sits, and the part of Projects that shows, for their
    /// right-click menus (T2.5, R.8). Window coordinates, top-left origin; not observed.
    @ObservationIgnored var groupHeaderFrames = OwnedFrames()
    @ObservationIgnored var projectRowFrames = OwnedFrames()
    @ObservationIgnored var projectsViewport: CGRect = .zero
    /// The toast's frame, so ⌘M opens the Move menu right above it.
    @ObservationIgnored var toastFrame: CGRect = .zero

    @ObservationIgnored private var hoveredRow: String?
    @ObservationIgnored private var hoveringCard = false
    @ObservationIgnored private var showTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// ⌘K, ⇧⌘F, the bar's field and the rail's search square: the search box opens empty, focused, with actions
    /// unless `commands` is false (⇧⌘F). An open dropdown and the hover card go.
    func openSearch(commands: Bool = true) {
        closePeek()
        releaseListKeys()
        closeTopMenu()
        hideCard()
        // Pick mode and the request box give way to the box; the request's words are dropped.
        endPick()
        closeAsk(refocus: false)
        searchQuery = ""
        searchSelection = 0
        searchCommands = commands
        searchStep = nil
        #if CORAL_MEMORY
        memorySearch.clear()
        #endif
        if !searchShown { withAnimation(Motion.standard) { searchShown = true } }
        // Next turn: the field only now comes in and must be there to take it.
        DispatchQueue.main.async { self.searchFocusRequest += 1 }
    }

    /// Esc, a click outside, or a result opened: the box closes and the terminal (or the face's text box)
    /// takes the keyboard back. `refocus` false leaves the keyboard where it goes next (a rename's field).
    func closeSearch(refocus: Bool = true) {
        guard searchShown else { return }
        #if CORAL_MEMORY
        memorySearch.clear()
        #endif
        // The step stays until the box opens again, so the card fades out as it was.
        withAnimation(Motion.standard) { searchShown = false }
        if refocus { focusTerminal() }
    }

    /// ⌘K while ⇧⌘F's box is open, or the other way: the box stays, with or without actions, keeping what's typed.
    func setSearchCommands(_ commands: Bool) {
        guard searchCommands != commands else { return }
        withAnimation(Motion.hover) {
            searchCommands = commands
            searchStep = nil
            searchSelection = 0
        }
    }

    /// An action that needs a target was picked: the field empties and lists its targets. Nil goes back (⌫).
    func setSearchStep(_ item: CommandItem?) {
        withAnimation(Motion.standard) { searchStep = item }
        searchQuery = ""
        themeStepStart = item?.pick == .theme ? CommandList.themeStart() : 0
        themeStepMoved = false
        searchSelection = themeStepStart
        DispatchQueue.main.async { self.searchFocusRequest += 1 }
    }

    /// An action ran from ⌘K.
    func countCommandUse(_ name: CoralAction.Name) { commandUses[name, default: 0] += 1 }

    /// Whether the pointer may move a highlight: not within 0.3 s of a key moving it.
    var hoverMaySelect: Bool {
        guard let at = keyboardNavigatedAt else { return true }
        return Date().timeIntervalSince(at) >= 0.3
    }

    /// A bar button or a right-click on a row: the open dropdown and the search box go. `refocus` false
    /// when the caller gives the keyboard somewhere else next.
    /// Any of what `closeOverlays` closes is open: an outside share ask waits rather than close it (P8.2).
    var overlaysOpen: Bool { peek != nil || layoutList != nil || topMenu != nil || searchShown || allCodeShown }

    func closeOverlays(refocus: Bool = true) {
        closePeek()
        closeLayoutList(refocus: false)
        closeTopMenu()
        closeSearch(refocus: refocus)
        closeAllCode(refocus: false)
    }

    /// A rename started or ended. With the sidebar folded, it comes out while the title is edited. Tabs on top
    /// edit the title in the strip: there is no sidebar to bring out.
    func peekForRename(_ renaming: Bool) {
        if renaming, sidebarHidden, layout.columns.contains(.sidebar) {
            peekingSidebar = true
            setSidebar(hidden: false, remember: false)
        } else if !renaming, peekingSidebar {
            peekingSidebar = false
            setSidebar(hidden: true, remember: false)
        }
    }

    /// True on macOS 26 with transparency allowed: the chrome is glass, tinted toward its solid color.
    var glassChrome = false

    // MARK: Project home

    /// The start card's copy on its way into the sidebar (`LaunchFlight`), while it flies.
    var launchFlight: LaunchFlight?

    /// Overview (O1) shows in the canvas: the sidebar's Overview, ⌘1. Selecting a tab hides it. A project
    /// with no tabs shows it regardless.
    private(set) var homeShown = false
    /// Bumped to give the keyboard to the start card's task box on an empty Overview.
    private(set) var homeFocusRequest = 0

    /// Overview comes in; a floating composer over the canvas goes.
    func showHome(focus: Bool = false) {
        hideCard()
        if composerShown, !composerLifted { hideComposer(refocus: false) }
        if !homeShown || connectionsShown || yoursTab != nil {
            withAnimation(Motion.standard) {
                homeShown = true
                connectionsShown = false
                connectionsDetail = nil
                yoursTab = nil
            }
        }
        // Next turn, so a task box that only now comes in takes the keyboard too.
        if focus { DispatchQueue.main.async { self.homeFocusRequest += 1 } }
    }

    /// A tab opens: Overview, the Connections page and a view of the person's that took the canvas (P4.1) all go.
    func hideHome() {
        guard homeShown || connectionsShown || yoursTab != nil else { return }
        withAnimation(Motion.standard) {
            homeShown = false
            connectionsShown = false
            connectionsDetail = nil
            yoursTab = nil
        }
    }

    // MARK: Floating composer (B1)

    /// ⌘N, New agent: the start card floats over the canvas and the inspector; the open tab stays under it.
    private(set) var composerShown = false
    /// The group the composer's start files its tab into; nil is "No group" (loose in the project).
    private(set) var composerGroup: String?
    /// "New group…" was picked: the start makes a group for its tab, renamed in place once it is in.
    private(set) var composerNewGroup = false
    /// ↵ was pressed: the card's copy flies and the layer has faded out. The card stays, keeping its text in
    /// case nothing starts.
    private(set) var composerLifted = false
    /// Bumped to give the keyboard to the composer's task box.
    private(set) var composerCardFocusRequest = 0
    /// K10: a start a mod asked for, filling the composer until the person's Start or until it closes.
    private(set) var composerOffer: ModStartOffer?
    /// Coral's surface over every mod's: while a mod's offer shows, the person's floating panels (mods' surfaces that
    /// float above the composer otherwise) step away.
    var composerHoldsOffer: Bool { composerShown && composerOffer != nil }

    /// ⌘N, New agent, a group's "New agent…": the composer comes in, its task box focused, on `group` (a
    /// group's own "New agent…"), else on No group: ⌘N and New agent land the tab loose, at the top of the
    /// loose tabs right under Overview. With no group asked for, an Overview showing its own start card (a
    /// project with nothing to show) focuses that card instead of floating a second one: that card starts loose
    /// too, so a group's own "New agent…" always floats the composer on its group. Nothing happens while a
    /// start is in flight (the composer lifted).
    func showComposer(model: any WorkspaceReading, group: String? = nil, task: String? = nil) {
        closePeek()
        guard !composerLifted else { return }
        // The person's own ⌘N: a mod's fill that shows goes, and nothing of it starts.
        if let offer = composerOffer {
            composerOffer = nil
            offer.close()
        }
        guard let project = model.selectedProject, !model.isHome(project.id) else {
            // No project to start in (Home, or none yet): the agent's folder is asked for first.
            pickProjectForAgent?()
            return
        }
        // A request turned into a new agent's task (the request box's "New agent…"): the card takes it as it shows.
        if let task { composerPreset = task }
        hideCard()
        endPick()
        closeAsk(refocus: false)
        closeSearch(refocus: false)
        closeTopMenu()
        releaseListKeys()
        if group == nil, Self.overviewShowsCard(model: model, ui: self) {
            showHome(focus: true)
            return
        }
        let picked = group.flatMap { model.group($0) }?.id
        withAnimation(Motion.standard) {
            composerGroup = picked
            composerNewGroup = false
            composerLifted = false
            composerShown = true
        }
        // Next turn: the task box only now comes in and must be there to take it.
        DispatchQueue.main.async { self.composerCardFocusRequest += 1 }
    }

    /// K10: Coral's composer filled in from a mod's start (Figma K10b.1, K10b.2), in the offer's project, above every
    /// mod's surface. Only when no composer shows and no start is in flight, so nothing the person typed is replaced;
    /// false then. It comes in as ⌘N's does; Esc, ⌘N or a click on the dim closes it and the offer hears it.
    func showComposer(model: any WorkspaceReading, offer: ModStartOffer) -> Bool {
        guard !composerShown, !composerLifted, model.projects.contains(where: { $0.id == offer.projectID }), !model.isHome(offer.projectID) else {
            return false
        }
        closePeek()
        hideCard()
        endPick()
        closeAsk(refocus: false)
        closeSearch(refocus: false)
        closeTopMenu()
        releaseListKeys()
        let group = offer.group.flatMap { model.group($0) }.flatMap { $0.projectID == offer.projectID ? $0.id : nil }
        composerOffer = offer
        withAnimation(Motion.standard) {
            composerGroup = group
            composerNewGroup = false
            composerLifted = false
            composerShown = true
        }
        DispatchQueue.main.async { self.composerCardFocusRequest += 1 }
        return true
    }

    /// Asks for a project's folder before an agent starts where there is none (the window's Add project panel).
    @ObservationIgnored var pickProjectForAgent: (() -> Void)?
    /// Send now on a queued message (docs/42 item 3): typed into the agent while it works.
    @ObservationIgnored var sendQueuedNow: ((TabItem, PromptQueue.Item) -> Void)?
    /// A queued message's edit box closed: the queue goes on if the agent already stopped.
    @ObservationIgnored var queueEdited: ((String) -> Void)?

    /// Text the next start card to show takes as its task, once (`takeComposerPreset`). Observed, so a card already
    /// showing takes it too.
    private(set) var composerPreset: String?

    /// The start card's side of `composerPreset`: the text, and it is gone.
    func takeComposerPreset() -> String? {
        defer { composerPreset = nil }
        return composerPreset
    }

    /// ⌘N and the New agent button: the composer comes in, or goes when it shows.
    func toggleComposer(model: any WorkspaceReading) {
        if composerShown { hideComposer() } else { showComposer(model: model) }
    }

    /// Esc, ⌘N again, a click on the dim: a quick fade, and the keyboard goes back to the open tab's terminal
    /// or message box. `refocus` false when the caller gives it somewhere else next.
    func hideComposer(refocus: Bool = true) {
        guard composerShown else { return }
        if let offer = composerOffer {
            composerOffer = nil
            offer.close()
        }
        withAnimation(.easeOut(duration: 0.12)) {
            composerShown = false
            composerLifted = false
        }
        if refocus { focusTerminal() }
    }

    /// The Group chip: a group of the project, or nil for "No group".
    func setComposerGroup(_ id: String?) {
        withAnimation(Motion.standard) {
            composerGroup = id
            composerNewGroup = false
        }
    }

    /// The Group chip's "New group…": the start makes the group.
    func pickComposerNewGroup() {
        withAnimation(Motion.standard) { composerNewGroup = true }
    }

    /// ↵ on the composer: the layer fades as the card's copy lifts, so only the copy flies. Its hidden task box
    /// gives up the keyboard (the window's keys take every other key meanwhile).
    func liftComposer() {
        guard composerShown else { return }
        withAnimation(.easeOut(duration: 0.12)) { composerLifted = true }
        releaseKeyboard?()
    }

    /// Set by the window: nothing holds the keyboard (its first responder goes).
    @ObservationIgnored var releaseKeyboard: (@MainActor () -> Void)?

    /// A tab the start card opened, a real start (the starter's `onOpened`) or a sample one: the card's copy flies
    /// into the new row first; then Overview (or the faded composer) steps aside for the tab, whose terminal takes
    /// the keyboard, unless a new group's name is being typed.
    func landStartedTab(_ id: String, model: any WorkspaceReading) {
        guard let tab = model.tabs.first(where: { $0.id == id }) else { return }
        landLaunch(on: tab) { [weak self, weak model] in
            guard let self else { return }
            self.hideHome()
            self.endComposerStart()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if model?.renamingGroupID == nil { self.focusTerminal() } }
            }
        }
    }

    /// Nothing started: the composer comes back with its text, its task box focused.
    func dropComposer() {
        guard composerLifted else { return }
        withAnimation(Motion.standard) { composerLifted = false }
        composerCardFocusRequest += 1
    }

    /// The new tab is in (its row landed): the faded composer goes for good.
    func endComposerStart() {
        guard composerShown, composerLifted else { return }
        composerOffer = nil
        withAnimation(.easeOut(duration: 0.12)) {
            composerShown = false
            composerLifted = false
        }
    }

    /// Gives the keyboard to the composer's task box (a click on its card).
    func focusComposerCard() { composerCardFocusRequest += 1 }

    /// Whether the canvas shows Overview's empty state, with its own start card: a project with no tabs, or
    /// none Overview lists.
    static func overviewShowsCard(model: any WorkspaceReading, ui: WorkspaceUI) -> Bool {
        // All's Overview has no start card: its empty state asks for a folder through New agent (AO3).
        guard let project = model.selectedProject, !ui.connectionsShown, !model.allShown,
              ui.homeShown || model.selectedTab == nil else { return false }
        return OverviewSections(model: model, ui: ui, project: project).isEmpty
    }

    // MARK: Connections (T6.5)

    /// The window's connection checks and the user's yes to them.
    let connections: ConnectionsStore
    /// The Connections page (C1) takes the canvas, like the home. Opened from the top bar's plug button; a
    /// tab opened, Overview or ⌘N closes it. Switching projects keeps it, showing that project's.
    private(set) var connectionsShown = false
    /// "All agents" (nil) or one agent tab's id.
    var connectionsAgent: String?
    /// The permissions page (C2) for one connection, by item id ("tool:supabase"), over C1. nil: C1 shows.
    private(set) var connectionsDetail: String?

    /// What Esc and ↵ do while a sheet shows on a secret's page (C2e, C2f).
    struct SheetKeys {
        let cancel: () -> Void
        let confirm: () -> Void
        /// Who set them, so one that goes clears only its own.
        var id = UUID()
    }

    /// The open sheet's keys, set by the sheet while it shows. They come before the page's own keys, even while
    /// the sheet's field has the keyboard.
    @ObservationIgnored var connectionsSheet: SheetKeys?

    /// The plug button, the inspector's See all: the page shows, filtered to one agent tab or not. The hover
    /// card, the search box and an open dropdown go; the sidebar lists give the keys back.
    func showConnections(agent: String? = nil) {
        hideCard()
        closeSearch(refocus: false)
        closeTopMenu()
        releaseListKeys()
        withAnimation(Motion.standard) {
            leaveYoursTab()
            connectionsAgent = agent
            connectionsDetail = nil
            connectionsShown = true
        }
    }

    /// A Connections row or a "Can reach" row: the permissions page (C2) for that item, with the Connections
    /// page under it. `clearAgent`: the page under it shows all agents (from the inspector, where no filter was
    /// picked); a C1 row keeps its filter.
    func showConnectionDetail(_ id: String, clearAgent: Bool = false) {
        hideCard()
        closeSearch(refocus: false)
        closeTopMenu()
        releaseListKeys()
        withAnimation(Motion.standard) {
            leaveYoursTab()
            if clearAgent { connectionsAgent = nil }
            connectionsDetail = id
            connectionsShown = true
        }
    }

    /// Another project opened: its Connections page shows, not the last project's permissions page.
    func projectChanged() {
        guard connectionsDetail != nil else { return }
        withAnimation(Motion.standard) { connectionsDetail = nil }
    }

    /// The back link, Esc and ⌘[: back to the Connections page.
    func hideConnectionDetail() {
        guard connectionsDetail != nil else { return }
        withAnimation(Motion.standard) { connectionsDetail = nil }
    }

    func hideConnections() {
        guard connectionsShown else { return }
        withAnimation(Motion.standard) {
            connectionsShown = false
            connectionsDetail = nil
        }
    }

    /// The plug button: shows the page, or hides it when it shows.
    func toggleConnections() {
        if connectionsShown { hideConnections() } else { showConnections() }
    }

    /// The open tab's terminal (or, through the main pane, its message box or Overview's task box) takes the
    /// keyboard; while the composer floats, its task box does.
    func focusTerminal() {
        if composerShown, !composerLifted {
            composerCardFocusRequest += 1
            return
        }
        terminalFocusRequest += 1
    }

    // MARK: Sidebar list keys

    /// Which sidebar list has the keys after a click on it, as in Mail and Finder: ↑ ↓ move in it, ↵ and Esc
    /// go back to the tab, any other key ends it and reaches the tab. nil: the keys go to the tab as usual.
    enum ListKeys: Sendable { case tabs, projects }

    /// The tab still holds the keyboard; the window's key monitor reads this to take ↑ ↓ ↵ Esc first.
    private(set) var listKeys: ListKeys?
    /// The Projects list's keyboard highlight while it has the keys; ↵ switches to it.
    private(set) var projectsHighlight: String?
    /// All's row in Projects, as the highlight names it.
    static let allRowID = "scope:all"

    /// A click on a row of the list: it has the keys (and, in Projects, the highlight) until something else.
    func takeListKeys(_ list: ListKeys, highlight: String? = nil) {
        let mark = list == .projects ? highlight : nil
        guard listKeys != list || projectsHighlight != mark else { return }
        withAnimation(Motion.hover) {
            listKeys = list
            projectsHighlight = mark
        }
    }

    /// Esc, ↵ in the tab list, any other key, a click elsewhere: the keys go back to the tab alone.
    func releaseListKeys() {
        guard listKeys != nil || projectsHighlight != nil else { return }
        withAnimation(Motion.hover) {
            listKeys = nil
            projectsHighlight = nil
        }
    }

    /// ↑ (-1) / ↓ (+1) in the list that has the keys. In the tab list each stop opens (Overview, then the
    /// visible tabs in order); in Projects only the highlight moves. Both stop at the ends.
    func moveInList(_ step: Int, actions: CoralActions) {
        let model = actions.workspace
        guard step != 0, let list = listKeys else { return }
        switch list {
        case .tabs:
            // On top the strip always draws group order, whatever the sidebar's Groups / By state switch says.
            let order = layout.hasTabStrip
                ? TabStrip.items(project: model.selectedProjectID, model: model).compactMap(\.tabID)
                : model.visibleTabOrder()
            let stops: [String?] = [nil] + order.map(Optional.some)
            let current: Int
            if homeShown || model.selectedTab == nil {
                current = 0
            } else if let id = model.selectedTabID, let index = stops.firstIndex(of: id) {
                current = index
            } else {
                // The open tab is in a collapsed group: ↓ goes to the first tab, ↑ to Overview.
                current = step > 0 ? 0 : 1
            }
            let next = min(max(current + step, 0), stops.count - 1)
            guard next != current else { return }
            keyboardNavigatedAt = Date()
            if let id = stops[next] {
                hideCard()
                hideHome()
                actions.perform(.tabFocus(id))
                focusTerminal()
            } else {
                showHome()
            }
        case .projects:
            // ↑↓ walk the rows as they're drawn: All, then the current project, then by last use.
            let ids = [Self.allRowID] + model.projectsByRecent.map(\.project.id)
            let from = projectsHighlight ?? (model.allShown ? Self.allRowID : model.selectedProjectID)
            let current = ids.firstIndex(of: from) ?? 0
            let next = min(max(current + step, 0), ids.count - 1)
            guard ids[next] != projectsHighlight else { return }
            keyboardNavigatedAt = Date()
            withAnimation(Motion.hover) { projectsHighlight = ids[next] }
        }
    }

    /// What a key does while a sidebar list has the keys. Pure, so the window's order is tested.
    enum ListKeyAction: Equatable, Sendable {
        /// ↑ (-1) / ↓ (+1): the next stop, even past a tab that needs you.
        case move(Int)
        /// ↵: go in.
        case enter
        /// Esc: the keys go back to the tab.
        case leave
        /// Any other key ends the list's keys and goes on (a digit then picks in the open tab's card).
        case release
    }

    static func listAction(keyCode: UInt16, mods: NSEvent.ModifierFlags) -> ListKeyAction {
        let plain = mods.intersection([.command, .control, .option, .shift]).isEmpty
        switch keyCode {
        case 125 where plain: return .move(1)
        case 126 where plain: return .move(-1)
        case 36 where plain, 76 where plain: return .enter
        case 53: return .leave
        default: return .release
        }
    }

    /// ↵ in the list that has the keys: the tab list hands them back to the open tab (it holds the keyboard
    /// already), to its picker when it needs you; Projects switches to the highlighted project and keeps the
    /// keys, so ↑ ↓ go on working.
    func enterList(actions: CoralActions) {
        let model = actions.workspace
        switch listKeys {
        case .tabs:
            releaseListKeys()
            // On Overview the keyboard goes to its task box, not the hidden tab. A view of the person's own in
            // Overview's place (P4.1) keeps the canvas.
            if yoursTab != nil {
                break
            } else if homeShown {
                showHome(focus: true)
            } else if let tab = model.selectedTab, model.ask(for: tab.id) != nil {
                giveKeysToPicker(of: tab, model: model)
            }
        case .projects:
            if projectsHighlight == Self.allRowID {
                actions.perform(.projectAll)
            } else if let highlight = projectsHighlight, highlight != model.selectedProjectID || model.allShown {
                actions.perform(.projectSwitch(highlight))
            }
            focusTerminal()
        case nil:
            break
        }
    }

    // MARK: Who has the keys (5k)

    /// A tab that needs you, opened with a click or entered with ↵ in the sidebar: the keys go to its picker,
    /// never the sidebar list. In Chat that is the card (an empty, focused message box hands it ↑ ↓ ↵); in
    /// Terminal the agent's own screen. The terminal request does both: the main pane passes it to the message
    /// box in Chat, after the tab's new box is in the window. VoiceOver hears what is asked.
    func giveKeysToPicker(of tab: TabItem, model: any WorkspaceReading) {
        releaseListKeys()
        focusTerminal()
        if let request = model.ask(for: tab.id) { announce(request.announcement) }
    }

    /// After a click or ↵ opened the tab: one that needs you gives the keys to its picker; any other takes the
    /// keyboard as before.
    func focusOpened(_ id: String, model: any WorkspaceReading) {
        if model.ask(for: id) != nil, let tab = model.tabs.first(where: { $0.id == id }) {
            giveKeysToPicker(of: tab, model: model)
        } else {
            focusTerminal()
        }
    }

    /// Says a line to VoiceOver. Tests swap it to hear what would be said.
    @ObservationIgnored var announce: @MainActor (String) -> Void = WorkspaceUI.postAnnouncement

    /// A high-priority announcement, a moment after the keyboard moved so the focus change doesn't cut it off.
    static func postAnnouncement(_ text: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MainActor.assumeIsolated {
                let element: Any = NSApp.mainWindow.map { $0 as Any } ?? NSApp as Any
                NSAccessibility.post(element: element, notification: .announcementRequested,
                                     userInfo: [.announcement: text,
                                                .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    /// Tabs whose message box holds text. Kept apart from `chats.drafts` (not observed) so the card's keys
    /// ring follows typing; written only when a box turns empty or not.
    private(set) var composersWithText: Set<String> = []

    func setComposerHasText(_ hasText: Bool, for tabID: String) {
        guard composersWithText.contains(tabID) != hasText else { return }
        if hasText { composersWithText.insert(tabID) } else { composersWithText.remove(tabID) }
    }

    /// Bumped per tab when its message box should empty (a message went out); the box watches it.
    private(set) var composerClears: [String: Int] = [:]
    /// Bumped per tab when a message that didn't go out comes back; the box then reads `chats.drafts`.
    private(set) var composerRestores: [String: Int] = [:]

    /// Empties the tab's message box, as a sent message does.
    func clearComposer(_ tabID: String) {
        chats.drafts[tabID] = nil
        chats.mentions.clearBox(tabID)
        setComposerHasText(false, for: tabID)
        composerClears[tabID, default: 0] += 1
    }

    /// Puts a message that didn't go out back in the tab's box, in front of anything typed there since.
    func restoreComposer(_ tabID: String, text: String) {
        // Its files are chips again, not paths in the words.
        let words = chats.draftFiles.takeBack(text, tab: tabID)
        let current = chats.drafts[tabID] ?? ""
        let merged = words.isEmpty ? current : ChatLive.restored(words, into: current)
        chats.drafts[tabID] = merged
        setComposerHasText(!merged.isEmpty, for: tabID)
        composerRestores[tabID, default: 0] += 1
    }

    /// Undo of words `restoreComposer` put in front: they come out again, if the box still starts with them.
    func takeBackComposer(_ tabID: String, text: String) {
        let current = chats.drafts[tabID] ?? ""
        guard !text.isEmpty, current.hasPrefix(text) else { return }
        var rest = String(current.dropFirst(text.count))
        if rest.hasPrefix("\n\n") { rest.removeFirst(2) }
        chats.drafts[tabID] = rest.isEmpty ? nil : rest
        setComposerHasText(!rest.isEmpty, for: tabID)
        composerRestores[tabID, default: 0] += 1
    }

    /// A text field other than a message box has the keyboard (the search box, a rename, a sheet's field).
    /// The window sets it as its first responder changes.
    private(set) var otherTextFocused = false

    func setOtherTextFocused(_ focused: Bool) {
        guard otherTextFocused != focused else { return }
        otherTextFocused = focused
    }

    /// Whether the open tab's card has ↑ ↓ ↵ now (`AskKeyRoute.cardHasArrowKeys`), from observed state.
    func cardHasArrowKeys(for tab: TabItem) -> Bool {
        AskKeyRoute.cardHasArrowKeys(face: face(for: tab), composerEmpty: !composersWithText.contains(tab.id),
                                     focus: otherTextFocused ? .otherText : .other, listHasKeys: listKeys != nil)
    }

    // MARK: Faces (screens 18, 20, 21)

    /// Each agent tab's face. Agent tabs start on `newAgentFace` (Terminal unless Settings says Chat, like the
    /// agents' own CLIs); ⌘E flips. Shells only have the terminal.
    private(set) var faces: [String: TabFace] = [:]
    /// The face an agent tab with none of its own shows (Settings › General › Open new agents in). The window
    /// points it at the app's settings; tests keep Terminal.
    @ObservationIgnored var newAgentFace: @MainActor () -> TabFace = { .terminal }
    /// Told after a tab's face changes (the window hands a Terminal tab's asks back to its agent).
    @ObservationIgnored var faceChanged: (@MainActor (String, TabFace) -> Void)?
    /// Bumped to give the keyboard to the Chat face's message box.
    private(set) var composerFocusRequest = 0
    /// The window's chat sessions, one per agent tab.
    @ObservationIgnored let chats: ChatStore
    /// Types one line into a tab's agent with a Return, on the person's click (the file pane's Tell, FE4); the window
    /// sets it and says what went wrong in a toast.
    @ObservationIgnored var tellAgent: ((String, String) -> Void)?
    /// The rules each tab's agent asked to allow and what the person did (AL1 to AL5), for both faces.
    @ObservationIgnored let allowAsks = AllowAsks()
    /// About and Last for each agent tab (T4.4), for the hover card.
    @ObservationIgnored let stories = TabStories()
    /// The images pasted into tabs (T5.7): the app's one store (`ImageWiring` has what the window does with it).
    @ObservationIgnored let images: PastedImageStore
    /// The inspector's Images: which tabs show them all, and Show Images' ask for the keyboard (`InspectorImages`).
    @ObservationIgnored let imagesPanel = ImagesPanel()
    /// The session id of the Claude Code running in a tab (the window's). nil in renders and tests.
    @ObservationIgnored var claudeSession: @MainActor (String) -> String? = { _ in nil }

    func face(for tab: TabItem?) -> TabFace {
        guard let tab, tab.isAgent, !isTerminalOnly(tab.id) else { return .terminal }
        return faces[tab.id] ?? newAgentFace()
    }

    /// Pins each of these tabs to `face` unless it has its own, so a new default only reaches tabs opened after
    /// it (the window calls it just before Settings' choice changes).
    func keepFaces(of tabIDs: [String], as face: TabFace) {
        for id in tabIDs where faces[id] == nil { faces[id] = face }
    }

    /// Whether this agent tab has its Terminal face only: one the start card started (T2.4) whose agent Chat can't
    /// follow live (`ChatLive.allows`). The window points it at the model's launches and `liveChat`, so views reading
    /// a face follow them.
    @ObservationIgnored var isTerminalOnly: @MainActor (String) -> Bool = { _ in false }
    /// What the tab's Claude Code screen says of its context ("2% until auto-compact", `ContextUse.claudeScreen`); nil
    /// when the tab has no terminal to read. The window points it at the tab's terminal.
    @ObservationIgnored var contextOnScreen: @MainActor (String) -> ContextUse.Screen? = { _ in nil }
    /// What each tab's agent asks on its own screen that Chat has no card for (`watchTerminalAsk`).
    private(set) var terminalAsks: [String: ChatLive.TerminalAsk] = [:]
    /// Reads that from the tab's screen, never making a terminal. nil in tests and renders.
    @ObservationIgnored var terminalAskOnScreen: @MainActor (String) -> ChatLive.TerminalAsk? = { _ in nil }

    /// The next prompt each tab's agent suggests in its own prompt row (`ChatLive.suggestion`), offered in the empty
    /// message box.
    private(set) var suggestions: [String: String] = [:]
    /// Reads that from the tab's screen, never making a terminal. nil in tests and renders.
    @ObservationIgnored var suggestionOnScreen: @MainActor (String) -> String? = { _ in nil }

    /// The message box used it or sent something else: it leaves without waiting for the next look.
    func dropSuggestion(_ tab: String) { suggestions[tab] = nil }

    /// Looks every half second while the tab's Chat shows. A card for the same ask may come right after its state, so
    /// an ask counts once two looks in a row saw it.
    func watchTerminalAsk(_ tab: TabItem) async {
        var last: ChatLive.TerminalAsk?
        var lastSuggestion: String?
        while !Task.isCancelled {
            // Two looks in a row for this one too: a screen half drawn, or a message on its way in, is neither.
            let suggestion = suggestionOnScreen(tab.id)
            if suggestion == lastSuggestion, suggestions[tab.id] != suggestion { suggestions[tab.id] = suggestion }
            lastSuggestion = suggestion
            let now = terminalAskOnScreen(tab.id)
            if now == last, terminalAsks[tab.id] != now {
                withAnimation(Motion.standard) { terminalAsks[tab.id] = now }
                if let now { announce("\(now.line(tab.agentName)). Command E opens Terminal.") }
            }
            last = now
            try? await Task.sleep(for: .milliseconds(500))
        }
        // Read again when Chat comes back: it may be answered by then.
        terminalAsks[tab.id] = nil
        suggestions[tab.id] = nil
    }

    // MARK: Mentions (T5.24)

    /// The other agents a tab's message box may mention. None in tests and renders.
    @ObservationIgnored var mentionCandidates: @MainActor (TabItem) -> [MentionMenu.Candidate] = { _ in [] }
    @ObservationIgnored var mentionTab: @MainActor (String) -> TabItem? = { _ in nil }
    /// The host's short id for a tab's session, when Coral knows it.
    @ObservationIgnored var mentionAlias: @MainActor (String) -> String? = { _ in nil }

    /// Cancel on a mention's receipt (the window's `cancelMention`).
    @ObservationIgnored var cancelMention: @MainActor (MentionGrant) -> Void = { _ in }

    /// `tab` as a mention; nil while its short id isn't known (`known`: the one it was copied with).
    func mention(of tab: String, known: String? = nil) -> AgentMention? {
        guard let item = mentionTab(tab), let alias = mentionAlias(tab) ?? known else { return nil }
        return AgentMention(tab: tab, alias: alias, title: item.otherName, run: chats.mentions.current(tab))
    }

    /// T5.1: sends the tab's message box into its agent (the window's `sendMessage`). nil in tests and renders.
    @ObservationIgnored var sendMessage: (@MainActor (TabItem) -> Void)?
    /// A model or effort picked in the message box goes into the tab's agent. nil in tests and renders.
    @ObservationIgnored var changeModel: (@MainActor (TabItem, ModelChange, @escaping @MainActor (ModelSwitch.Outcome) -> Void) -> Void)?
    #if DEBUG
    /// `-SampleModel`: how the message box's model and effort show in a render.
    var sampleDial: String?
    #endif
    /// What Claude Code asks before a picked model goes in, by tab, until the person answers: the message box shows it
    /// whenever its tab does.
    var modelAsks: [String: ModelChange] = [:]
    /// The open effort line or model list takes the arrows, Return and Esc first; true when it used the key.
    @ObservationIgnored var dialKeys: (@MainActor (NSEvent) -> Bool)?
    /// T5.1: the session host takes messages for agents (`AgentLink`'s `.linked`), so started Claude Code and Codex
    /// tabs get Chat. Observed, so faces are read again when it changes.
    var liveChat = false
    /// Bumped whenever any host's link starts or stops taking messages: each tab's Chat follows its own session's
    /// link (`AgentLink.typing(forSession:)`), which can change while `liveChat` stays the same.
    var liveChatRevision = 0

    // MARK: Close worktree sheet (S6)

    /// The S6 sheet's buttons, in Tab order.
    enum CloseSheetChoice: Int, CaseIterable, Sendable {
        case cancel, remove, keep
    }

    /// The button with the keyboard focus ring while the sheet shows; ↵ presses it. Keep when it opens.
    var closeSheetFocus: CloseSheetChoice = .keep

    /// Tab and ⇧Tab through the sheet's buttons, round.
    func moveCloseSheetFocus(_ step: Int) {
        let all = CloseSheetChoice.allCases
        let next = (closeSheetFocus.rawValue + step + all.count) % all.count
        withAnimation(Motion.hover) { closeSheetFocus = all[next] }
    }

    // MARK: A new worktree's ask: .env files, setup (docs/42 item 1)

    enum EnvSheetChoice: Int, CaseIterable, Sendable {
        case skip, copy
    }

    /// The ringed button while the sheet shows; Copy when it opens.
    var envSheetFocus: EnvSheetChoice = .copy
    /// A setup's Run it answers only once its card has been up a moment in the key window.
    let worktreeArm = CardArm()
    /// The ask the arm is up for: a card fading out never disarms the one that took its place.
    var worktreeArmFor: UUID?

    func moveEnvSheetFocus(_ step: Int) {
        let all = EnvSheetChoice.allCases
        let next = (envSheetFocus.rawValue + step + all.count) % all.count
        withAnimation(Motion.hover) { envSheetFocus = all[next] }
    }

    // MARK: Restore agents? (T4.2)

    /// The restore offer this window asks about after the Mac restarted, while it is asked.
    var restoreAgents: RestoreAgents?

    // MARK: Crash report sheet (T8.3)

    /// The crash being asked about in this window (`CrashAsk`), nil while none is.
    var crashAsk: CrashAskModel?

    func askAboutCrash(_ model: CrashAskModel) {
        model.onFinish = { [weak self, weak model] in
            guard let self, self.crashAsk === model else { return }
            self.crashAsk = nil
        }
        model.shownAt = Date()
        crashAsk = model
    }

    // MARK: Add project sheet (T2.11)

    /// The Add project sheet (⇧⌘O, Figma K4) while it shows: a Git link to clone, or a folder to open.
    var cloneAsk: CloneAsk?

    /// Help › Send Feedback… while its sheet shows (K3+++, Figma FB2).
    var feedbackAsk: FeedbackAsk?

    /// The "Rate Coral Terminal" card while it shows (Figma RV1 to RV4): not a sheet, nothing dims.
    var ratingAsk: RatingAsk?
    /// Where the card is, in the window's coordinates from the top left: a click there gives it the keys.
    @ObservationIgnored var ratingFrame: CGRect = .zero
    /// 🥰 falling over the window (Figma RV3a) while it falls.
    var ratingRain: (start: Date, seed: UInt64)?

    /// The share sheet while it shows (P8.2, Figma D16.1).
    var shareAsk: ShareAsk?

    /// The install card while it shows (P8.4, Figma D16.8).
    var galleryAsk: GalleryAsk?

    /// Bring in from herdr's sheet and cards while they show (P8.8, Figma D17).
    var herdrAsk: HerdrAsk?

    #if MAKE_IT_YOURS
    /// Where a herdr share and herdr's own mods are fetched from: GitHub, or a test's own.
    var herdrGitHub: any HerdrFetching = GalleryGitHub()
    #endif

    // MARK: First run

    /// The first run's steps over the whole window (`OnboardingFlow`) while they show.
    var onboarding: OnboardingFlow?

    // MARK: Agent hooks sheet (T3.5)

    /// What opened the agent hooks sheet: a tab's "Turn on", or `firstLaunchAsk`; nil while it's closed.
    var hooksAsk: String?
    /// Each tab's find bar while it is open (⌘F, K3+++), by tab: a tab keeps its bar while another one shows.
    var finds: [String: FindState] = [:]
    /// `hooksAsk` when first launch asked, not a tab.
    static let firstLaunchAsk = "first-launch"

    enum HooksSheetChoice: Int, CaseIterable, Sendable {
        case notNow, turnOn
    }

    /// The button with the keyboard ring while the sheet shows; ↵ presses it. Turn on when it opens.
    var hooksSheetFocus: HooksSheetChoice = .turnOn

    func moveHooksSheetFocus(_ step: Int) {
        let all = HooksSheetChoice.allCases
        let next = (hooksSheetFocus.rawValue + step + all.count) % all.count
        withAnimation(Motion.hover) { hooksSheetFocus = all[next] }
    }

    /// The agents Coral's hooks would reach while they're off (no Coral Island hooks of their own), as last looked;
    /// empty while they're on. An agent tab of one of these offers to turn them on.
    var hooklessKinds: Set<AgentKind> = []
    /// Turns them on and says how it went (the window sets it).
    @ObservationIgnored var turnOnAgentHooks: () -> Void = {}

    /// "Turn on" in a tab's header: the sheet asks first.
    func askAgentHooks(for tab: String) {
        hooksSheetFocus = .turnOn
        hooksAsk = tab
    }

    /// Once, when the first project comes in (first launch): the same sheet, if an agent could use the hooks.
    func askAgentHooksOnce(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: Self.agentHooksAskedKey), !hooklessKinds.isEmpty, hooksAsk == nil else { return }
        defaults.set(true, forKey: Self.agentHooksAskedKey)
        askAgentHooks(for: Self.firstLaunchAsk)
    }

    static let agentHooksAskedKey = "CoralTerminalAgentHooksAsked"

    func closeHooksSheet() {
        hooksAsk = nil
    }

    /// ⌘E and the header switch. The terminal's surface lives on either way; only the face changes.
    func toggleFace(_ tab: TabItem) {
        setFace(face(for: tab) == .chat ? .terminal : .chat, for: tab)
    }

    /// Applies `change` (the link coming or going, a launch's state) and tells `faceChanged` of each tab in `tabs`
    /// whose face it moved, as `setFace` would: a tab now on Terminal hands its asks back to its agent. The selected
    /// tab's new face takes the keyboard.
    func changingFaces(of tabs: [TabItem], selected: String?, _ change: () -> Void) {
        let before = Dictionary(tabs.map { ($0.id, face(for: $0)) }, uniquingKeysWith: { first, _ in first })
        withAnimation(Motion.standard) { change() }
        for tab in tabs {
            let now = face(for: tab)
            guard let was = before[tab.id], was != now else { continue }
            faceChanged?(tab.id, now)
            guard tab.id == selected else { continue }
            if now == .terminal { terminalFocusRequest += 1 } else { composerFocusRequest += 1 }
        }
    }

    /// `focus`: the face that shows takes the keyboard. Not for a tab a layout's block holds (L12): the requests are
    /// the canvas's, and would hand the keyboard to its open tab, another agent.
    func setFace(_ face: TabFace, for tab: TabItem, focus: Bool = true) {
        guard tab.isAgent, !isTerminalOnly(tab.id), self.face(for: tab) != face else { return }
        withAnimation(Motion.standard) { faces[tab.id] = face }
        faceChanged?(tab.id, face)
        guard focus else { return }
        if face == .terminal { terminalFocusRequest += 1 } else { composerFocusRequest += 1 }
    }

    /// The Chat face's message box takes the keyboard; while the composer floats, its task box does.
    func focusComposer() {
        if composerShown, !composerLifted {
            composerCardFocusRequest += 1
            return
        }
        composerFocusRequest += 1
    }

    // MARK: Ask cards (U.4)

    /// The live card of each tab's ask, kept while the ask waits so its picks and typing survive redraws.
    /// The window's key monitor and the main pane share it.
    @ObservationIgnored private var askCards: [String: AskCardState] = [:]

    /// The card for the tab's ask, made on first use: an answer goes to the model (the card leaves, a toast
    /// says what was chosen); a secret's "Type it in Terminal" flips the tab to its Terminal face. Nil when
    /// the tab waits on nothing.
    func askCard(for tab: TabItem, in actions: CoralActions) -> AskCardState? {
        let model = actions.workspace
        guard let request = model.ask(for: tab.id) else {
            askCards[tab.id] = nil
            return nil
        }
        if let card = askCards[tab.id], card.request.id == request.id {
            // Asked while a view draws: the newer copy lands just after, never during the update.
            if card.takes(request) { Task { @MainActor in card.refresh(request) } }
            return card
        }
        let card = AskCardState(request: request)
        let id = tab.id
        card.onAnswer = { [weak actions] answer in actions?.answerAsk(for: id, with: answer) }
        card.onFlipToTerminal = { [weak self] in self?.setFace(.terminal, for: tab) }
        askCards[id] = card
        return card
    }

    // MARK: Changes (U.6)

    /// Each agent tab's changes view: a real tab's from git (R.3), a sample tab's from its sample changes. Not
    /// observed: a state is made once and is observable itself; `changesRevision` says when one comes or goes.
    @ObservationIgnored private var changeStates: [String: ChangesState] = [:]
    /// Tabs already asked for their changes, so a tab with none isn't asked on every redraw.
    @ObservationIgnored private var changesAsked: Set<String> = []
    /// Bumped when a real tab's changes come or go, so the chip and the inspector look again.
    private(set) var changesRevision = 0
    /// Reads real tabs' changes with git.
    @ObservationIgnored let changesFeed: ChangesFeed
    /// The folder a real agent tab works in (its launch's); nil for a sample tab, a shell, or a tab not started from
    /// Coral Terminal. Set by the window controller.
    @ObservationIgnored var changesFolder: (TabItem) -> String? = { _ in nil }
    /// Every tab in the window, for Undo turn's look at other agents in the same folder.
    @ObservationIgnored var allTabs: () -> [TabItem] = { [] }
    /// Each real tab's agent name, for a state made when its read comes back.
    @ObservationIgnored private var changesAgents: [String: String] = [:]
    /// How each tab shows its changes: beside the chat, full width, or in their own window. Absent: hidden.
    /// Each tab keeps its own while you switch.
    private(set) var changesShown: [String: ChangesPresentation] = [:]
    /// The pane width the divider was left at, for every tab of this window; nil is the default.
    private(set) var paneWidth: CGFloat?
    /// The pane's frame in window points (top-left origin): a click in it takes the keyboard from the
    /// composer so J, K, N and P reach the pane.
    @ObservationIgnored var changesPaneFrame: CGRect = .zero
    /// Opens (true) or closes (false) a tab's changes window (C). Set by the window controller, which owns them.
    @ObservationIgnored var changesWindow: ((String, Bool) -> Void)?
    /// Shows a toast on the window. Set by the window controller.
    @ObservationIgnored var toastSink: ((Toast) -> Void)?
    /// The open toast's action (Redo), by the toast's id.
    @ObservationIgnored private var pendingToastAction: (id: UUID, run: () -> Void)?
    /// The open toast's second pill (V1.2: History), by the toast's id.
    @ObservationIgnored private var pendingToastSecond: (id: UUID, run: () -> Void)?
    /// The sidebar folded to the rail for the pane; it comes back when the pane closes, unless the user
    /// changed it in between.
    @ObservationIgnored private var sidebarFoldedForChanges = false
    /// The inspector stepped aside for the changes on the canvas; it comes back when they close, unless the
    /// user showed it again in between (⌥⌘0).
    private(set) var inspectorHiddenForChanges = false

    /// The tab's changes, or nil when it changed nothing (shells, idle agents, the home, a folder that isn't a git
    /// repository): no chip, no pane. A real tab's first ask starts its read; the chip comes when it's back.
    func changes(for tab: TabItem?) -> ChangesState? {
        guard let tab, tab.isAgent else { return nil }
        _ = changesRevision
        if let state = changeStates[tab.id] { return state }
        guard !changesAsked.contains(tab.id) else { return nil }
        changesAsked.insert(tab.id)
        if let folder = changesFolder(tab) {
            changesAgents[tab.id] = tab.shortName
            changesFeed.read(tab.id, folder: folder)
            return nil
        }
        guard let sets = SampleChanges.sets(for: tab.id) else { return nil }
        let state = ChangesState(sets: sets, agentName: tab.shortName)
        attach(state, for: tab.id)
        changeStates[tab.id] = state
        return state
    }

    /// A real tab's read came back: its changes view is made, refreshed in place, or let go when nothing changed
    /// and it isn't showing (the chip fades).
    private func changesRead(_ tabID: String, _ read: GitChanges.Read?) {
        // Git failing once (a timeout, a lock) leaves what shows as it was.
        guard let read else { return }
        let changed = read.sets.values.contains { !$0.files.isEmpty }
        if let state = changeStates[tabID] {
            if changed || changesShown[tabID] != nil {
                state.update(read.sets)
            } else {
                withAnimation(Motion.standard) {
                    changeStates[tabID] = nil
                    changesRevision += 1
                }
            }
        } else if changed {
            let state = ChangesState(sets: read.sets, agentName: changesAgents[tabID] ?? "the agent", canUndo: false)
            attach(state, for: tabID)
            state.undoTurn = { [weak self] in self?.undoTurn(tabID) }
            withAnimation(Motion.standard) {
                changeStates[tabID] = state
                changesRevision += 1
            }
        }
    }

    /// Reads a real tab's changes again: its agent's state changed (a turn ended, an ask came), or the person opened
    /// them. Nothing for a tab never asked: its first ask reads.
    func refreshChanges(_ tab: TabItem) {
        guard changesAsked.contains(tab.id), let folder = changesFolder(tab) else { return }
        changesAgents[tab.id] = tab.shortName
        changesFeed.read(tab.id, folder: folder)
    }

    /// A prompt started the tab's turn: the folder's tree now is where This turn starts, then the changes are read.
    func changesTurnStarted(_ tab: TabItem) {
        guard let folder = changesFolder(tab) else { return }
        changesFeed.snapshots.turnStarted(tab.id, folder: folder) { [weak self] in self?.refreshChanges(tab) }
    }

    // MARK: Undo turn (docs/42 item 2)

    /// Why Undo turn can't run for `tab` now, in the toast's words; nil when it can. Not while its agent works (it
    /// would write over the files being put back), nor while another agent works in the same repository (its files
    /// are in the same trees).
    func undoTurnBlocker(_ tab: TabItem) -> String? {
        if tab.status == .working || tab.status == .needsYou { return "Wait for \(tab.shortName) to finish this turn" }
        guard let start = changesFeed.snapshots.turn(tab.id) else { return "There's no turn to undo yet" }
        let busy = allTabs().first { other in
            other.id != tab.id && other.isAgent && (other.status == .working || other.status == .needsYou)
                && (changesFolder(other).map { GitChanges.contains(start.root, $0) } ?? false)
        }
        return busy.map { "Wait for \($0.otherName): it's working in the same repo" }
    }

    /// Puts the tab's folder back to where This turn started (`TurnCheckpoints.restore`). A toast says how many files
    /// went back, with Redo, and the next message tells the agent.
    func undoTurn(_ tabID: String) {
        guard let tab = allTabs().first(where: { $0.id == tabID }), let state = changeStates[tabID], !state.undoingTurn,
              let folder = changesFolder(tab) else { return }
        if let why = undoTurnBlocker(tab) {
            showToast(Toast(text: why, changesTab: tabID))
            return
        }
        withAnimation(Motion.standard) { state.undoingTurn = true }
        Task { @MainActor [weak self] in
            // This turn's own start, never the one before: a save still running is waited for, and one that failed
            // left none (`ChangesSnapshots.turnStarted`).
            await self?.changesFeed.snapshots.settled(tabID)
            guard let self, let start = self.changesFeed.snapshots.turn(tabID) else {
                withAnimation(Motion.standard) { state.undoingTurn = false }
                return
            }
            let done = await TurnCheckpoints.restore(folder: folder, to: start.tree, tab: tabID, since: start.at)
            withAnimation(Motion.standard) { state.undoingTurn = false }
            self.refreshChanges(tab)
            guard let done else {
                self.showToast(Toast(text: "Coral couldn't undo the turn: git couldn't read the folder", changesTab: tabID))
                return
            }
            guard done.count > 0 else {
                self.showToast(Toast(text: "Nothing to undo: the files are as the turn found them", changesTab: tabID))
                return
            }
            let note = state.addNote(Self.undoTurnNote(done))
            let undoneAt = Date()
            self.showToast(Toast(text: Self.undoTurnToast(done), action: "Redo", changesTab: tabID)) { [weak self] in
                self?.redoTurn(tabID, folder: folder, back: done.before, since: undoneAt, note: note)
            }
        }
    }

    /// Redo after Undo turn: the files come back as they were just before it, and its note leaves the message box.
    private func redoTurn(_ tabID: String, folder: String, back tree: String, since: Date, note: UUID) {
        guard let tab = allTabs().first(where: { $0.id == tabID }), let state = changeStates[tabID], !state.undoingTurn
        else { return }
        if let why = undoTurnBlocker(tab) {
            showToast(Toast(text: why, changesTab: tabID))
            return
        }
        withAnimation(Motion.standard) { state.undoingTurn = true }
        Task { @MainActor [weak self] in
            let done = await TurnCheckpoints.restore(folder: folder, to: tree, tab: tabID, since: since.addingTimeInterval(-5))
            guard let self else { return }
            withAnimation(Motion.standard) { state.undoingTurn = false }
            self.refreshChanges(tab)
            guard done != nil else {
                // The files are still undone: the note stays for the agent.
                self.showToast(Toast(text: "Coral couldn't redo: git couldn't read the folder", changesTab: tabID))
                return
            }
            state.removeNote(note)
        }
    }

    /// "Undid the turn: 12 files put back" (and "2 left as they were" when some stayed).
    nonisolated static func undoTurnToast(_ done: TurnCheckpoints.Restore) -> String {
        let n = done.count
        var text = "Undid the turn: \(n) \(n == 1 ? "file" : "files") put back"
        if !done.left.isEmpty { text += ", \(done.left.count) left as \(done.left.count == 1 ? "it was" : "they were")" }
        return text
    }

    /// What the agent reads with the next message.
    nonisolated static func undoTurnNote(_ done: TurnCheckpoints.Restore) -> String {
        done.count == 1 ? "I undid your last turn: the file you changed is back to how it was before it."
            : "I undid your last turn: the \(done.count) files you changed are back to how they were before it."
    }

    /// The open tab's changes follow its folder while it shows (the window's task for the selected tab).
    func followChanges(of tab: TabItem) async {
        guard tab.isAgent, let folder = changesFolder(tab) else { return }
        // Asked now: the follow's own first read is the one `changes(for:)` would start.
        changesAsked.insert(tab.id)
        changesAgents[tab.id] = tab.shortName
        await changesFeed.follow(tab.id, folder: folder)
    }

    /// The tab closed: its changes, their reads and saved trees go.
    func forgetChanges(_ tabID: String) {
        changesFeed.forget(tabID)
        changesFeed.snapshots.forget(tabID)
        changesAsked.remove(tabID)
        changesAgents[tabID] = nil
        if changeStates.removeValue(forKey: tabID) != nil { changesRevision += 1 }
    }

    /// The inspector's Changes rows for a real tab: This turn's files and counts, the biggest first, at most five.
    func changeRows(for tab: TabItem?) -> [TabInspector.Row] {
        guard let tab, changesFeed.reads[tab.id] != nil, let tabChanges = changes(for: tab),
              let set = tabChanges.session.sets[.thisTurn], !set.files.isEmpty else { return [] }
        let files = set.files.sorted { $0.added + $0.removed > $1.added + $1.removed }
        var rows = files.prefix(5).map { TabInspector.Row(label: $0.name, value: $0.counts, path: $0.path) }
        if files.count > 5 {
            let rest = files.dropFirst(5)
            // Clicked, the diff opens on the first of them; its list holds the rest.
            rows.append(TabInspector.Row(label: "\(rest.count) more", value: ChangeSet.counts(
                added: rest.reduce(0) { $0 + $1.added }, removed: rest.reduce(0) { $0 + $1.removed }),
                path: rest.first?.path))
        }
        return rows
    }

    /// Puts a tab's changes in place of its sample ones (tests, renders); nil takes them away.
    func setChangesState(_ state: ChangesState?, for tabID: String) {
        changesAsked.insert(tabID)
        changeStates[tabID] = state
        if let state { attach(state, for: tabID) }
    }

    private func attach(_ state: ChangesState, for tabID: String) {
        state.toast = { [weak self] toast, action in
            var toast = toast
            toast.changesTab = tabID
            self?.showToast(toast, action: action)
        }
    }

    /// The header chip and ⌥D: shows the pane, or hides the changes however they show.
    func toggleChanges(for tab: TabItem) {
        if changesShown[tab.id] == nil {
            setChanges(.pane, for: tab)
        } else {
            closeChanges(for: tab)
        }
    }

    /// Shows the tab's changes one way. Opening the pane folds a wide sidebar to the rail (not remembered);
    /// leaving the canvas (closing, or going to a window) brings it back. A file on the right gives way.
    func setChanges(_ presentation: ChangesPresentation, for tab: TabItem) {
        guard changes(for: tab) != nil else { return }
        if changesShown[tab.id] == nil { refreshChanges(tab) }
        if presentation != .window, fileShown[tab.id] != nil || partShown[tab.id] != nil || envShown[tab.id] != nil
            || sqlShown[tab.id] != nil || commandsShown[tab.id] != nil || previewShown[tab.id] != nil {
            // Changes take the pane: a file or a Part there closes, so it doesn't come back when they leave.
            withAnimation(ChangesState.motion) {
                fileShown[tab.id] = nil
                partShown[tab.id] = nil
                envShown[tab.id] = nil
            commandsShown[tab.id] = nil
            dropPreview(tab.id)
                sqlShown[tab.id] = nil
            }
        }
        present(presentation, for: tab.id)
    }

    /// An inspector Changes row: the tab's changes on This turn with that file picked, in the pane unless they
    /// already show.
    func openChange(_ path: String, for tab: TabItem) {
        guard let state = changes(for: tab) else { return }
        state.setScope(.thisTurn)
        state.select(path)
        if changesShown[tab.id] == nil { setChanges(.pane, for: tab) }
    }

    // MARK: All code (T5.4)

    /// All code (⇧⌘C) shows over the open tab's chat.
    private(set) var allCodeShown = false
    var allCodeQuery = ""
    /// The picked block, by id, so a block arriving from a working agent never moves the pick. nil: the first.
    var allCodeSelection: String?
    /// The blocks the panel lists now, in order, so ↑ ↓ walk them. Set by the panel.
    var allCodeIDs: [String] = []
    private(set) var allCodeFocusRequest = 0
    /// The last key the window sent the panel, with a serial so the same key twice runs twice.
    private(set) var allCodeCommand: (command: AllCodeCommand, serial: Int)?

    func openAllCode() {
        releaseListKeys()
        closeTopMenu()
        hideCard()
        closeSearch(refocus: false)
        allCodeQuery = ""
        allCodeSelection = nil
        if !allCodeShown { withAnimation(Motion.standard) { allCodeShown = true } }
        DispatchQueue.main.async { self.allCodeFocusRequest += 1 }
    }

    /// Esc, a click outside, or a block used: the panel closes and the chat's message box takes the keys back
    /// (`refocus` false: what comes next takes them, a new Terminal).
    func closeAllCode(refocus: Bool = true) {
        guard allCodeShown else { return }
        withAnimation(Motion.standard) { allCodeShown = false }
        if refocus { focusComposer() }
    }

    func moveAllCodeSelection(_ step: Int) {
        guard !allCodeIDs.isEmpty else { return }
        let current = allCodeSelection.flatMap { allCodeIDs.firstIndex(of: $0) } ?? 0
        let next = allCodeIDs[min(max(current + step, 0), allCodeIDs.count - 1)]
        if next != allCodeSelection { withAnimation(Motion.hover) { allCodeSelection = next } }
    }

    /// The header's button and ⇧⌘C: All code over the tab's chat (its Chat face first), or closed when it shows.
    func toggleAllCode(for tab: TabItem) {
        if allCodeShown {
            closeAllCode()
            return
        }
        hideCard()
        if face(for: tab) != .chat { setFace(.chat, for: tab) }
        openAllCode()
    }

    func sendAllCode(_ command: AllCodeCommand) {
        allCodeCommand = (command, (allCodeCommand?.serial ?? 0) + 1)
    }

    // MARK: A file on the right (T5.4)

    /// The file each tab shows on the right, where the changes pane goes. One or the other.
    private(set) var fileShown: [String: FileDoc] = [:]

    /// "Open on the right": shows the file, or closes it when it already shows. Changes on the canvas give way.
    func toggleFile(_ path: String, for tab: TabItem) {
        if fileShown[tab.id]?.path == path {
            closeFile(for: tab)
            return
        }
        let wasOnCanvas = anyOnCanvas
        // The file takes the canvas first, so the changes leaving it never brings the sidebar back in between.
        withAnimation(ChangesState.motion) {
            fileShown[tab.id] = FileDoc(path: path, agentName: tab.shortName)
            partShown[tab.id] = nil
            envShown[tab.id] = nil
            commandsShown[tab.id] = nil
            dropPreview(tab.id)
            sqlShown[tab.id] = nil
        }
        if let shown = changesShown[tab.id], shown == .pane || shown == .full { present(nil, for: tab.id) }
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    func closeFile(for tab: TabItem) {
        withAnimation(ChangesState.motion) { forgetFile(tab.id) }
    }

    /// The tab closed: its file on the right goes with it.
    func forgetFile(_ tabID: String) {
        guard fileShown[tabID] != nil else { return }
        let wasOnCanvas = anyOnCanvas
        fileShown[tabID] = nil
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    /// Whether any tab shows something on the right of its canvas (changes, a file or a Part).
    private var anyOnCanvas: Bool {
        changesShown.values.contains { $0 == .pane || $0 == .full } || !fileShown.isEmpty || !partShown.isEmpty
            || !envShown.isEmpty || !sqlShown.isEmpty || !commandsShown.isEmpty || !previewShown.isEmpty
    }

    // MARK: A Part on the right (P2.6)

    /// The Part each tab shows in its right pane (docs/36 §10.2 `pane`), by the Part's id. Where the changes pane
    /// and a file go: one of the three.
    private(set) var partShown: [String: String] = [:]

    /// Shows the Part on the right, or closes it when it already shows. A file or changes on the canvas give way.
    func togglePart(_ id: String, for tab: TabItem) {
        // Coral's own pieces drawn from files are never a pane's (P4.6).
        guard !BundledMods.coralsOwn.contains(id) else { return }
        if partShown[tab.id] == id {
            closePart(for: tab)
            return
        }
        let wasOnCanvas = anyOnCanvas
        withAnimation(ChangesState.motion) {
            partShown[tab.id] = id
            fileShown[tab.id] = nil
            envShown[tab.id] = nil
            commandsShown[tab.id] = nil
            dropPreview(tab.id)
            sqlShown[tab.id] = nil
        }
        if let shown = changesShown[tab.id], shown == .pane || shown == .full { present(nil, for: tab.id) }
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    func closePart(for tab: TabItem) {
        withAnimation(ChangesState.motion) { forgetPart(tab.id) }
    }

    // MARK: Environment variables on the right (Figma EV1 to EV9)

    /// The project's .env keys each tab shows on the right: where changes, a file or a Part go, one of the four.
    private(set) var envShown: [String: EnvModel] = [:]
    /// Opens a project's environment variables beside the tab the window picks (set by the window).
    @ObservationIgnored var openEnv: ((TabItem) -> Void)?

    /// Shows the project's environment variables beside the tab (open, not toggled); the others give way.
    func showEnv(root: String, project: String, for tab: TabItem) {
        if envShown[tab.id]?.root == root { return }
        let wasOnCanvas = anyOnCanvas
        withAnimation(ChangesState.motion) {
            envShown[tab.id] = EnvModel(root: root, projectName: project)
            fileShown[tab.id] = nil
            partShown[tab.id] = nil
            sqlShown[tab.id] = nil
            commandsShown[tab.id] = nil
            dropPreview(tab.id)
        }
        if let shown = changesShown[tab.id], shown == .pane || shown == .full { present(nil, for: tab.id) }
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    func closeEnv(for tab: TabItem) {
        withAnimation(ChangesState.motion) { forgetEnv(tab.id) }
    }

    /// Environment's Edit: the .env in the file pane's editor, the cursor on that line. Save stays inside the project.
    func editEnvLine(_ path: String, line: Int, for tab: TabItem) {
        let root = envShown[tab.id]?.root
        if fileShown[tab.id]?.path != path { toggleFile(path, for: tab) }
        guard let doc = fileShown[tab.id] else { return }
        doc.root = root
        Task { @MainActor in
            if let problem = await doc.startEditing(at: line) { self.showToast(Toast(text: problem)) }
        }
    }

    /// The tab closed: its environment pane goes with it.
    func forgetEnv(_ tabID: String) {
        guard envShown[tabID] != nil else { return }
        let wasOnCanvas = anyOnCanvas
        envShown[tabID] = nil
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    // MARK: Saved commands on the right (T2.14, Figma SC2 and SC3)

    /// The Commands pane each tab shows on the right, one of the pane's kinds.
    private(set) var commandsShown: [String: CommandsModel] = [:]
    /// Opens the Commands pane beside the open tab (set by the window): nil project for its own, and a line to save.
    @ObservationIgnored var openCommands: ((_ project: String?, _ save: String?) -> Void)?
    /// What a tab's Commands pane can do (set by the window).
    @ObservationIgnored var commandsActions: ((TabItem) -> CommandsPaneActions)?

    /// Shows the Commands pane beside the tab (open, not toggled); the others give way. `draft`: the Save form, filled.
    func showCommands(project: String?, name: String, draft: CommandsModel.Draft? = nil, for tab: TabItem) {
        if let shown = commandsShown[tab.id], shown.project == project {
            if let draft { shown.draft = draft }
            return
        }
        let wasOnCanvas = anyOnCanvas
        withAnimation(ChangesState.motion) {
            commandsShown[tab.id] = CommandsModel(project: project, projectName: name, draft: draft)
            fileShown[tab.id] = nil
            dropPreview(tab.id)
            partShown[tab.id] = nil
            envShown[tab.id] = nil
            sqlShown[tab.id] = nil
        }
        if let shown = changesShown[tab.id], shown == .pane || shown == .full { present(nil, for: tab.id) }
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    func closeCommands(for tab: TabItem) {
        withAnimation(ChangesState.motion) { forgetCommands(tab.id) }
    }

    /// The tab closed: its Commands pane goes with it.
    func forgetCommands(_ tabID: String) {
        guard commandsShown[tabID] != nil else { return }
        let wasOnCanvas = anyOnCanvas
        commandsShown[tabID] = nil
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    // MARK: Preview on the right (T5.21, Figma LP1, S1, S2)

    /// The running app each tab shows on the right, one of the pane's kinds. Its header sits on the agent's header
    /// line, and the agent's header keeps only its name, face switch and changes (S1).
    private(set) var previewShown: [String: PreviewModel] = [:]
    /// Focus (S2): the preview has the whole canvas, with the Chat strip to come back.
    private(set) var previewFocused: Set<String> = []

    /// Shows `url` beside the tab: a preview already open there goes to it; the other kinds give way.
    func showPreview(_ url: URL, project: String?, for tab: TabItem) {
        guard PreviewPolicy.allowed(url) else { return }
        if let shown = previewShown[tab.id] {
            if shown.url != url { shown.load(url) }
            return
        }
        let wasOnCanvas = anyOnCanvas
        withAnimation(ChangesState.motion) {
            let preview = PreviewModel(url: url, projectID: project)
            // Settings › General › Preview › Start size.
            if let start = PreviewModel.Zoom(rawValue: TerminalSettings.shared.previewStartSize) { preview.zoom = start }
            previewShown[tab.id] = preview
            fileShown[tab.id] = nil
            partShown[tab.id] = nil
            envShown[tab.id] = nil
            sqlShown[tab.id] = nil
            commandsShown[tab.id] = nil
        }
        if let shown = changesShown[tab.id], shown == .pane || shown == .full { present(nil, for: tab.id) }
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    func closePreview(for tab: TabItem) {
        withAnimation(ChangesState.motion) { forgetPreview(tab.id) }
    }

    /// Mark's Send (phase 2): the marks' pictures and words to the tab's agent as one message (set by the window).
    /// Nil when the message went; else what to say, and the marks stay drafts.
    @ObservationIgnored var sendPreviewMarks: ((TabItem, [PreviewMark], URL) -> String?)?
    /// A clip's Send (phase 5, LP6): its key frames as pasted images and the message made for them, scrubbed first
    /// (set by the window). Nil when it is on its way (the last closure says whether it went); else what to say.
    @ObservationIgnored var sendPreviewClip: ((TabItem, PreviewClip, @escaping @MainActor (Int) -> String,
                                               @escaping @MainActor (String?) -> Void) -> String?)?
    /// The Network and Console drawer's Copy (false) and Send (true), scrubbed first (set by the window).
    @ObservationIgnored var previewLogOut: ((TabItem, @escaping PreviewDrawerActions.Make, Bool) -> Void)?

    /// ⌥⌘I: the Network and Console drawer of the tab's preview.
    func togglePreviewDrawer(for tab: TabItem) {
        previewShown[tab.id]?.toggleDrawer()
    }

    /// Focus and back (the pane's focus button, S2).
    func togglePreviewFocus(for tab: TabItem) {
        guard previewShown[tab.id] != nil else { return }
        withAnimation(ChangesState.motion) {
            if previewFocused.contains(tab.id) { previewFocused.remove(tab.id) } else { previewFocused.insert(tab.id) }
        }
    }

    /// Another kind took the pane: the page stops and Focus goes with it.
    private func dropPreview(_ tabID: String) {
        previewShown[tabID]?.close()
        previewShown[tabID] = nil
        previewFocused.remove(tabID)
    }

    /// The tab closed, or another kind took the pane: the page stops.
    func forgetPreview(_ tabID: String) {
        previewFocused.remove(tabID)
        guard let shown = previewShown[tabID] else { return }
        let wasOnCanvas = anyOnCanvas
        shown.close()
        previewShown[tabID] = nil
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    // MARK: Run a command (⇧⌘R, Figma SC1)

    private(set) var runShown = false
    var runQuery = ""
    var runSelection = 0
    private(set) var runFocusRequest = 0
    /// A row picked in the Run box: run it (`here`: in this tab), or Save for a found one (set by the window).
    @ObservationIgnored var runPick: ((RunPanel.Row, Bool) -> Void)?
    /// The offer to save a line run 3 times (Figma SC4), on the tab it ran in.
    var commandOffer: CommandOffer?

    struct CommandOffer: Equatable {
        var tab: String
        var text: String
        var project: String
        /// Times it ran in the project this week.
        var count: Int = 3
    }

    func openRun() {
        closeSearch(refocus: false)
        closePeek()
        releaseListKeys()
        closeTopMenu()
        hideCard()
        runQuery = ""
        runSelection = 0
        if !runShown { withAnimation(Motion.standard) { runShown = true } }
        DispatchQueue.main.async { self.runFocusRequest += 1 }
    }

    func closeRun(refocus: Bool = true) {
        guard runShown else { return }
        withAnimation(Motion.standard) { runShown = false }
        if refocus { focusTerminal() }
    }

    // MARK: SQL on the right (Figma SQ2 to SQ7)

    /// The SQL editor each tab shows on the right, one of the five.
    private(set) var sqlShown: [String: SQLModel] = [:]
    /// A tab's editors, newest last: opening the same SQL again finds its edits and its run.
    @ObservationIgnored private var sqlKept: [String: [SQLModel]] = [:]
    /// What a block of SQL in a tab can do (set by the window).
    @ObservationIgnored var sqlActions: ((String) -> SQLBlockActions?)?
    /// Puts text in the tab's message box or prompt, unsent; types a command into a new Terminal (set by the window).
    @ObservationIgnored var draftAgent: ((String, String) -> Void)?
    @ObservationIgnored var typeInTerminal: ((String, String) -> Void)?

    /// The tab's editor for this SQL, kept or made. Nothing shows.
    func sqlModel(_ sql: String, folder: String?, for tab: TabItem) -> SQLModel {
        let model = sqlKept[tab.id]?.first { $0.original == sql && $0.folder == folder }
            ?? SQLModel(sql: sql, agent: tab.shortName, folder: folder, gitBranch: tab.branch)
        var kept = (sqlKept[tab.id] ?? []).filter { $0 !== model }
        kept.append(model)
        // The one that shows and any at work stay, so the same SQL never has two.
        let spare = kept.filter { $0 !== model && $0 !== sqlShown[tab.id] && !$0.running && !$0.making }
        let drop = Set(spare.prefix(max(0, kept.count - 8)).map(ObjectIdentifier.init))
        sqlKept[tab.id] = kept.filter { !drop.contains(ObjectIdentifier($0)) }
        return model
    }

    func showSQL(_ sql: String, folder: String?, for tab: TabItem) {
        let model = sqlModel(sql, folder: folder, for: tab)
        if sqlShown[tab.id] === model { return }
        let wasOnCanvas = anyOnCanvas
        model.clearSelection()
        withAnimation(ChangesState.motion) {
            sqlShown[tab.id] = model
            fileShown[tab.id] = nil
            partShown[tab.id] = nil
            envShown[tab.id] = nil
            commandsShown[tab.id] = nil
            dropPreview(tab.id)
        }
        if let shown = changesShown[tab.id], shown == .pane || shown == .full { present(nil, for: tab.id) }
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    func closeSQL(for tab: TabItem) {
        withAnimation(ChangesState.motion) { hideSQL(tab.id) }
    }

    private func hideSQL(_ tabID: String) {
        guard sqlShown[tabID] != nil else { return }
        let wasOnCanvas = anyOnCanvas
        sqlShown[tabID] = nil
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    /// The tab closed: its SQL goes with it.
    func forgetSQL(_ tabID: String) {
        hideSQL(tabID)
        sqlKept[tabID] = nil
    }

    /// The tab closed: its Part on the right goes with it.
    func forgetPart(_ tabID: String) {
        guard partShown[tabID] != nil else { return }
        let wasOnCanvas = anyOnCanvas
        partShown[tabID] = nil
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    func closeChanges(for tab: TabItem) {
        present(nil, for: tab.id)
    }

    /// ⌥⇧D and "Open in a window": the window comes forward (made once per tab), the pane leaves the canvas.
    func popOutChanges(for tab: TabItem) {
        guard changes(for: tab) != nil else { return }
        if changesShown[tab.id] == .window {
            changesWindow?(tab.id, true)
        } else {
            present(.window, for: tab.id)
        }
    }

    /// The tab's changes window closed (its red button, or the window going away).
    func changesWindowClosed(_ tabID: String) {
        guard changesShown[tabID] == .window else { return }
        present(nil, for: tabID, closeWindow: false)
    }

    private func present(_ presentation: ChangesPresentation?, for tabID: String, closeWindow: Bool = true) {
        let old = changesShown[tabID]
        guard old != presentation else { return }
        // A real tab's changes closing: what they showed is where Since you last looked starts next time.
        if presentation == nil, let read = changesFeed.reads[tabID] {
            changesFeed.snapshots.lookedAt(tabID, root: read.root, tree: read.tree)
        }
        let wasOnCanvas = anyOnCanvas
        withAnimation(ChangesState.motion) { changesShown[tabID] = presentation }
        if old == .window, closeWindow { changesWindow?(tabID, false) }
        if presentation == .window { changesWindow?(tabID, true) }
        canvasPanesChanged(wasOnCanvas: wasOnCanvas)
    }

    /// The first pane on a canvas (changes or a file) folds a wide sidebar and steps the inspector aside;
    /// the last one leaving brings back what it moved, unless the user changed it in between.
    private func canvasPanesChanged(wasOnCanvas: Bool) {
        let isOnCanvas = anyOnCanvas
        if !wasOnCanvas, isOnCanvas {
            if sidebarWide, !sidebarHidden {
                sidebarFoldedForChanges = true
                setSidebar(hidden: true, remember: false)
            }
            if inspectorShown {
                inspectorHiddenForChanges = true
                applyInspector()
            }
        } else if wasOnCanvas, !isOnCanvas {
            if sidebarFoldedForChanges {
                sidebarFoldedForChanges = false
                if sidebarHidden { setSidebar(hidden: false, remember: false) }
            }
            if inspectorHiddenForChanges {
                inspectorHiddenForChanges = false
                applyInspector()
            }
        }
    }

    /// The divider was let go: every tab's pane opens this wide from now on.
    func setPaneWidth(_ width: CGFloat) {
        paneWidth = width
    }

    /// A double-click on the divider: back to the default width.
    func forgetPaneWidth() {
        guard paneWidth != nil else { return }
        withAnimation(ChangesState.motion) { paneWidth = nil }
    }

    // MARK: The person's views in the window's slots (P4.1)

    /// Where the window's layout is the person's to change. Tests pass their own, over a temp folder.
    @ObservationIgnored var yoursLayout: YoursLayout = .shared

    /// The view that takes the canvas as a whole tab (`tab`, Figma P3), by its folder's name. Its row is the open one
    /// until a tab, Overview or the Connections page is. While it is set `homeShown` is too.
    private(set) var yoursTab: String?
    /// Sidebar sections folded shut (Figma P1), kept for next time.
    private(set) var yoursFolded: Set<String> = []
    /// Every floating panel put away at once (⌥⌘F).
    private(set) var floatingHidden = false
    /// Floating panels closed by their ×, until shown again.
    private(set) var floatingClosed: Set<String> = []
    /// The floating panel a mod just opened (`yours.open`), which holds the keys as herdr's dialog does: Esc closes it
    /// while the tab doesn't have them back. Per window, never saved.
    var floatingKeys: String?
    /// What each view opened by `yours.open` reads as `props` (herdr's `openOverlay({ props })`), by its folder's name,
    /// until the next open. Per window, memory only.
    private(set) var yoursProps: [String: JSONValue] = [:]

    func setYoursProps(_ id: String, _ props: JSONValue?) { yoursProps[id] = props }

    /// The panel a mod opened gives up the keys (the person typed, clicked or pressed Esc elsewhere).
    func releaseFloatingKeys() { floatingKeys = nil }
    /// Where each floating panel was dragged to: its top-left corner in window points. Kept for next time.
    private(set) var floatingPlaces: [String: CGPoint] = [:]
    /// Where each mod floating over the tree (L10) is drawn, by its id: what one of the bar's items that is a block
    /// may have behind it.
    var floatFrames: [String: CGRect] = [:]
    /// The mod floating over the tree that is being dragged, by its id.
    var floatDragged: String?

    // MARK: A layout's menu (L11)

    /// The notice a layout's notices mod draws, and its action: what the mod's `notice.act` runs (L11).
    @ObservationIgnored var noticeRun: (id: UUID, run: () -> Void)?

    /// A layout's menu while it is open on a terminal (`TerminalMenuLayer`).
    private(set) var terminalMenu: TerminalMenuOpen?
    @ObservationIgnored private var menuKeys: Any?
    /// The open menu that has been on screen long enough to take a press (`menuArming` after it drew).
    private(set) var menuArmed: UUID?
    /// Something was typed or pressed since the right-click: Coral's own menu doesn't pop up late under it.
    @ObservationIgnored private var menuInterrupted = false
    static let menuArming = Duration.milliseconds(250)

    func armMenu(_ id: UUID) { if terminalMenu?.id == id { menuArmed = id } }
    @ObservationIgnored private var menuWait: Task<Void, Never>?
    /// How long a menu waits for its copy to draw for the terminal clicked before Coral's own opens instead.
    static let menuWait = Duration.milliseconds(400)

    /// Opens a layout's menu in `window`. Esc there closes it; `fallback` runs when its copy hasn't drawn a button
    /// for this right-click in time.
    func openTerminalMenu(_ open: TerminalMenuOpen, in window: NSWindow, fallback: @escaping @MainActor () -> Void) {
        closeTerminalMenu()
        terminalMenu = open
        menuInterrupted = false
        menuKeys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self, weak window] event in
            guard let self, self.terminalMenu != nil else { return event }
            self.menuInterrupted = true
            guard event.type == .keyDown, event.keyCode == 53, event.window === window else { return event }
            self.closeTerminalMenu()
            return nil
        }
        menuWait = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.menuWait)
            guard !Task.isCancelled, let self, self.terminalMenu?.id == open.id, let view = self.layout.menuView,
                  !WorkspaceWindowController.menuDraws(self.menuPlace(of: view), for: open) else { return }
            let interrupted = self.menuInterrupted
            self.closeTerminalMenu()
            // Not under typing or a click that came since: a native menu takes the keys, and Return would pick.
            if !interrupted { fallback() }
        }
    }

    func closeTerminalMenu() {
        menuWait?.cancel()
        menuWait = nil
        if let menuKeys { NSEvent.removeMonitor(menuKeys) }
        menuKeys = nil
        menuArmed = nil
        guard terminalMenu != nil else { return }
        withAnimation(.easeOut(duration: 0.08)) { terminalMenu = nil }
    }

    private static let yoursFoldedKey = "CoralTerminalYoursFolded"
    private static let floatingPlacesKey = "CoralTerminalFloatingPlaces"

    private func loadYours() {
        yoursFolded = Set(defaults.stringArray(forKey: Self.yoursFoldedKey) ?? [])
        let places = defaults.dictionary(forKey: Self.floatingPlacesKey) as? [String: [Double]] ?? [:]
        floatingPlaces = places.compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
    }

    /// The view under its chip in the top bar, if one is open.
    var yoursMenu: String? {
        if case .yours(let id) = topMenu { id } else { nil }
    }

    /// A whole-tab view's row, or "Show": it takes the canvas. The open tab stays the model's; it comes back with a
    /// click on any tab.
    func showYoursTab(_ id: String) {
        guard layout.slot(of: id) == .tab, yoursTab != id else { return }
        hideCard()
        closeOverlays(refocus: false)
        if composerShown, !composerLifted { hideComposer(refocus: false) }
        // It shows where Overview would: to the rest of the window the open tab is as hidden as under Overview, so
        // no key reaches its terminal or answers its card while it can't be seen.
        if yoursTab == nil { homeUnderYours = homeShown }
        withAnimation(Motion.standard) {
            homeShown = true
            connectionsShown = false
            connectionsDetail = nil
            yoursTab = id
        }
    }

    /// A view's `tab.focus` (an agent board's card): the tab opens as a click on its row opens it. Over Overview, the
    /// Connections page or a whole-tab view (the board itself), the page steps aside first; else the model picked the
    /// tab under the page and the press seemed to do nothing. False when there is no such tab.
    func openTabForView(_ id: String) -> Bool {
        guard let actions, actions.workspace.tabs.contains(where: { $0.id == id }) else { return false }
        let covered = homeShown || connectionsShown || yoursTab != nil
        if covered { hideHome() }
        guard actions.perform(.tabFocus(id)) else { return false }
        if covered { focusOpened(id, model: actions.workspace) }
        return true
    }

    /// Whether Overview showed when a whole-tab view took the canvas.
    @ObservationIgnored private var homeUnderYours = false

    /// The whole-tab view lets go of the canvas for another page: Overview's own flag goes back to what it was before
    /// the view borrowed it, so closing that page shows what the person had open.
    private func leaveYoursTab() {
        guard yoursTab != nil else { return }
        yoursTab = nil
        homeShown = homeUnderYours
    }

    func toggleYoursFold(_ id: String) {
        // Folding moves everything under the section: with Reduce Motion it is there at once.
        withAnimation(Motion.reduce ? nil : Motion.standard) {
            if yoursFolded.contains(id) { yoursFolded.remove(id) } else { yoursFolded.insert(id) }
        }
        defaults.set(yoursFolded.sorted(), forKey: Self.yoursFoldedKey)
    }

    /// ⌥⌘F, View › Hide Floating Panels: all of them go, or come back, the closed ones too.
    func toggleFloating() {
        let shown = floatingShown
        withAnimation(Motion.standard) {
            floatingHidden = shown
            if !shown { floatingClosed = [] }
        }
        if shown {
            floatingKeys = nil
            for view in layout.views(in: .floating) { yoursProps[view.part] = nil }
        }
        if !layout.floating.isEmpty || !layout.root.floats.isEmpty { announce(floatingHidden ? "Floating panels hidden" : "Floating panels shown") }
    }

    /// Whether any floating panel is on screen: the key and the menu hide them then, and bring every one back
    /// (the ones closed by their × too) when none is.
    var floatingShown: Bool {
        // A mod floating over the tree (L10) has no × of its own: ⌥⌘F alone puts it away. Only one that is drawn
        // counts: one over a hidden node or a stack's other face is not on screen.
        !floatingHidden && (layout.views(in: .floating).contains { !floatingClosed.contains($0.part) }
            || !floatFrames.isEmpty)
    }

    /// A floating panel's ×: it goes until ⌥⌘F or "Show" brings it back. The layout still places it.
    func closeFloating(_ id: String) {
        if floatingKeys == id { floatingKeys = nil }
        // Closed is gone, as herdr's overlay: brought back by ⌥⌘F or Show, it draws as itself, not the last detail.
        yoursProps[id] = nil
        withAnimation(Motion.standard) { _ = floatingClosed.insert(id) }
    }

    /// Whether a floating panel in this layout shows: not closed by its ×, not put away by ⌥⌘F.
    func floatingIsShown(_ id: String) -> Bool {
        !floatingHidden && !floatingClosed.contains(id) && layout.views(in: .floating).contains { $0.part == id }
    }

    /// A drag let go: the panel stays there, here and next time.
    func placeFloating(_ id: String, at point: CGPoint) {
        floatingPlaces[id] = point
        defaults.set(floatingPlaces.mapValues { [Double($0.x), Double($0.y)] }, forKey: Self.floatingPlacesKey)
    }

    /// A mod floating over the tree let go (L10): it takes the spot it was dropped on, kept over the file as a click
    /// is. False when nothing changed or the window can't show it there.
    @discardableResult
    func placeFloat(_ id: String, edge: LayoutFloat.Edge, align: LayoutFloat.Align) -> Bool {
        changeLayout(.place(id, edge, align))
    }

    /// Brings a placed view in front of the person, whatever its slot (⌘K "Show …", and after "Move to"): a pane
    /// opens beside the open tab, a tab takes the canvas, a chip opens, a folded section unfolds, a closed panel
    /// comes back. A strip is always there.
    func showYours(_ id: String, tab: TabItem?) {
        switch layout.slot(of: id) {
        case .pane:
            // Beside the open tab, which comes out from under Overview for it.
            guard let tab else { break }
            hideHome()
            if partShown[tab.id] != id { togglePart(id, for: tab) }
        case .tab: showYoursTab(id)
        case .topbar:
            if topMenu != .yours(id) { toggleTopMenu(.yours(id)) }
        case .sidebar:
            if sidebarHidden { setSidebar(hidden: false, remember: true) }
            if yoursFolded.contains(id) { toggleYoursFold(id) }
        case .floating:
            withAnimation(Motion.standard) {
                floatingHidden = false
                floatingClosed.remove(id)
            }
        // A strip and a block of the tree are always there.
        case .statusbar, .columns, .tabbar, .window, nil: break
        }
    }

    /// "Move to" (docs/36 §10.2): the person's layout file is written with the view in `slot`, and nothing else
    /// changes; the window follows the file. A refusal (the slot is full) is said in a toast.
    /// `alsoUndo`: what else Undo puts back (a floating panel's place, for a drop). `saying`, `mod`: a mod's press
    /// asked (`yours.open`, K3+): its words, and its step counted as the mod's. False when it was refused.
    @discardableResult
    func moveYours(_ id: String, to slot: LayoutSlot, tab: TabItem?, leading: Bool = false, saying: String? = nil,
                   mod: String? = nil, alsoUndo: (() -> Void)? = nil) -> Bool {
        // Already there: only a drop on the bar's other side is still a move.
        let sameSide = slot != .topbar || layout.topbar.leading.contains { $0.view?.part == id } == leading
        guard layout.slot(of: id) != slot || !sameSide else {
            showYours(id, tab: tab)
            return true
        }
        let before = layoutAsFiled
        let written: YoursLayout.Written
        do {
            written = try yoursLayout.move(id, to: slot, leading: leading, in: before)
        } catch {
            showToast(Toast(text: Self.words(error)))
            return false
        }
        let moved = { [weak self] in
            guard let self else { return }
            self.showYours(id, tab: tab)
        }
        setLayout(yoursLayout.shown, keepingSteps: true, fade: false)
        if layoutAsFiled != before {
            showChange(saying ?? "\(Self.toastName(id)) moved to the \(slot.title.lowercased())", mod: mod) { [weak self] in
                guard let self, self.putLayoutBack(before, undoing: written) else { return false }
                alsoUndo?()
                return true
            }
        }
        // Under Reduce Motion the layout lands once the window has faded out: the view is brought forward then, from
        // the slot it is in by then.
        if layout.slot(of: id) == slot { moved() } else { afterLayout = moved }
        return true
    }

    /// What waits for a layout that lands a moment later (`setLayout` under Reduce Motion).
    @ObservationIgnored private var afterLayout: (() -> Void)?

    // MARK: Dragging a view into place (D16, Figma V1 to V4)

    /// A view of the person's own being carried: which one, where the pointer is (window points), and where on the
    /// thing it was picked up.
    struct YoursDrag: Equatable {
        var id: String
        var name: String
        var point: CGPoint
        /// The place it was lifted from; nil for one no layout placed (a pane opened from the Sample menu).
        var from: LayoutSlot?
        /// A floating panel moves itself under the pointer: no card is drawn for it.
        var isPanel = false
    }

    private(set) var yoursDrag: YoursDrag?
    /// The room the top bar's groups leave on either side of search, as the bar last laid out (`TopBar`).
    @ObservationIgnored var barRooms = BarRooms()
    /// The places the drag can land, as the window last laid them out (`YoursDropLayer`).
    @ObservationIgnored var yoursZones: [YoursDropZone] = []
    /// Esc during a drag: the gesture goes on under the pointer, and nothing more comes of it.
    @ObservationIgnored private var yoursDragCancelled = false
    /// Where the gesture that carries the view began, and where the one Esc ended began: a press somewhere else is
    /// another gesture, so a gesture that died without letting go (its view left the window) can't hold the next one up.
    @ObservationIgnored private var yoursDragStart: CGPoint?
    @ObservationIgnored private var yoursDragCancelledStart: CGPoint?

    /// The pointer moved 4 pt with a view's own name, chip or bar held: it lifts, and every place it can go lights up.
    func dragYours(_ id: String, at point: CGPoint, panel: Bool = false, start: CGPoint? = nil) {
        if yoursDragCancelled, let start, start != yoursDragCancelledStart { yoursDragCancelled = false }
        guard partsAvailable(), !yoursDragCancelled else { return }
        if yoursDrag == nil {
            yoursDragStart = start
            closeOverlays(refocus: false)
            hideCard()
            endPick()
            closeAsk(refocus: false)
            let name = PartsManager.shared.parts[id]?.name ?? id
            withAnimation(Motion.reduce ? nil : Motion.hover) {
                yoursDrag = YoursDrag(id: id, name: name, point: point, from: layout.slot(of: id), isPanel: panel)
            }
        } else {
            yoursDrag?.point = point
        }
    }

    /// Esc: it goes back where it was.
    func cancelYoursDrag() {
        guard yoursDrag != nil else { return }
        yoursDragCancelled = true
        yoursDragCancelledStart = yoursDragStart
        withAnimation(Motion.standard) { yoursDrag = nil }
        announce("Put back")
    }

    /// The pointer let go. Over a lit place the view moves there (the layout file is written, as "Move to" writes it)
    /// and a toast says so with Undo; anywhere else it stays where it was. True when it moved to another place.
    /// `panelOrigin`: where a floating panel's own corner is, for one dropped on the canvas.
    @discardableResult
    func dropYours(at point: CGPoint, tab: TabItem?, panelOrigin: CGPoint? = nil) -> Bool {
        defer { yoursDragCancelled = false }
        guard let drag = yoursDrag else { return false }
        withAnimation(Motion.standard) { yoursDrag = nil }
        guard let zone = YoursDropZone.under(point, in: yoursZones), !zone.full else {
            // A panel let go where nothing is lit stays where it was let go, inside the window, as before.
            if drag.isPanel, let panelOrigin { placeFloating(drag.id, at: panelOrigin) }
            return false
        }
        let before = layoutAsFiled
        let place = floatingPlaces[drag.id]
        if zone.slot == .floating {
            // On the canvas it floats where it was let go.
            placeFloating(drag.id, at: panelOrigin ?? CGPoint(x: point.x - 40, y: point.y - 16))
            if drag.from == .floating { return false }
        }
        guard drag.from != zone.slot || zone.slot == .topbar else { return false }
        moveYours(drag.id, to: zone.slot, tab: tab, leading: zone.leading) { [weak self] in
            if let place { self?.floatingPlaces[drag.id] = place }
        }
        return layoutAsFiled != before
    }

    /// "Remove from window": the layout no longer places the view. Its files stay.
    func removeYours(_ id: String) {
        let before = layoutAsFiled
        let written: YoursLayout.Written
        do {
            written = try yoursLayout.remove(id, in: before)
        } catch {
            showToast(Toast(text: Self.words(error)))
            return
        }
        setLayout(yoursLayout.shown, keepingSteps: true, fade: false)
        guard layoutAsFiled != before else { return }
        showChange("\(Self.toastName(id)) removed from the window") { [weak self] in
            self?.putLayoutBack(before, undoing: written) ?? false
        }
    }

    /// "Remove from window" and "Move to" for one block of the window's tree (P4.2 L3): the block goes from the
    /// person's layout file, the rest of the tree takes its room, and with `slot` the view lands there. A toast has
    /// Undo, which writes the layout back as it was.
    func removeYoursBlock(_ block: LayoutFrames.Block, movingTo slot: LayoutSlot? = nil) {
        // The file's own words, without what commands changed over them, and never an older layout written back.
        let before = layoutAsFiled
        let written: YoursLayout.Written
        do {
            written = try yoursLayout.removeBlock(at: block.path, expecting: block.place, movingTo: slot, in: before)
        } catch {
            showToast(Toast(text: Self.words(error)))
            return
        }
        setLayout(yoursLayout.shown, keepingSteps: true, fade: false)
        guard layoutAsFiled != before else { return }
        let name = Self.toastName(block.view.part)
        let words = slot.map { "\(name) moved to the \($0.title.lowercased())" } ?? "\(name) removed from the window"
        showChange(words) { [weak self] in self?.putLayoutBack(before, undoing: written) ?? false }
    }

    /// "Remove from window" on a mod floating over the tree (L10): the layout's file without it, with Undo.
    func removeYoursFloat(_ float: LayoutFloat) {
        let before = layoutAsFiled
        let written: YoursLayout.Written
        do {
            written = try yoursLayout.removeFloat(float.id, expecting: float.place, in: before)
        } catch {
            showToast(Toast(text: Self.words(error)))
            return
        }
        setLayout(yoursLayout.shown, keepingSteps: true, fade: false)
        guard layoutAsFiled != before else { return }
        showChange("\(Self.toastName(float.view.part)) removed from the window") { [weak self] in
            self?.putLayoutBack(before, undoing: written) ?? false
        }
    }

    /// A view's name as one of Coral's own toasts may say it: the view wrote it, so it is held as its chip's words
    /// are (one plain line, cut, none of the words of Coral's asks), else "View".
    private static func toastName(_ id: String) -> String {
        YoursChipModel.label(chip: nil, name: PartsManager.shared.parts[id]?.name ?? id)
    }

    // MARK: Always one step back (P3.7, docs/36 §14.2, Figma G4)

    /// What ⌘Z takes back, newest last: every change to the window made while it is open, whoever made it.
    @ObservationIgnored private var changes: [Change] = [] {
        didSet { changesSeen &+= 1 }
    }
    /// Goes up with every change to `changes` (V1.2): what reads the list (the changed bar's ⌘Z) follows it.
    private(set) var changesSeen = 0

    /// One step ⌘Z can take back. `mod`: the mod whose press made it (K3+), so a mod's run of steps can't push the
    /// person's own off the list. `discard`: what happens once it can't be undone any more (pushed off the list, the
    /// list cleared, the window closing): a project's removal is only written then.
    private struct Change {
        var id: UUID
        var words: String
        var at: ContinuousClock.Instant
        var outside: CoralLayout?
        var undo: () -> Bool
        var mod: String? = nil
        var kind: String? = nil
        var discard: (() -> Void)? = nil
        /// A step History takes back (V1.1): it runs on History's line and says how it went when it is done. Nil
        /// for the window's own steps, which `undo` takes back at once.
        var later: (@MainActor () async -> Result<String, PartHistory.Refusal>)? = nil
        /// History is taking it back now: it stays on the list until History says how it went.
        var pending = false
        /// The commit History kept for it (V1.2): its toast's History opens with it picked.
        var historyID: String? = nil
    }

    /// The most steps one mod keeps on the list (K3+): its oldest goes first, never the person's.
    static let modChanges = 3

    /// Takes steps off the list for good: each one's `discard` runs.
    private func dropChanges(where gone: (Change) -> Bool) {
        let dropped = changes.filter(gone)
        guard !dropped.isEmpty else { return }
        changes.removeAll(where: gone)
        dropped.forEach { $0.discard?() }
    }

    /// The window closes: no step can be undone any more.
    func dropAllChanges() { dropChanges { _ in true } }

    /// When the change ⌘Z would take back was made; nil when there is none.
    var lastChangeAt: ContinuousClock.Instant? { changes.last?.at }

    enum Undoable: Equatable { case move, change }

    /// What ⌘Z takes back: the newer of the last move of a tab or group and the last change to the window.
    static func newest(move: ContinuousClock.Instant?, change: ContinuousClock.Instant?) -> Undoable? {
        switch (move, change) {
        case (let move?, let change?): change > move ? .change : .move
        case (_?, nil): .move
        case (nil, _?): .change
        case (nil, nil): nil
        }
    }

    /// Every change to the person's Coral ends here: said once, shown in a toast with Undo for 10 seconds, and kept,
    /// so ⌘Z takes it back after the toast has gone. Until History (P3.6) keeps them, the last 20 of this window.
    /// `undo`: false when it couldn't take the change back (and said why).
    /// `outside`: for a save the window didn't make, the layout before the first of a run of them.
    /// `mod`, `kind`: who made it and what it was (K3+), so a mod's steps are capped. `discard`: see `Change`.
    func showChange(_ words: String, outside: CoralLayout? = nil, mod: String? = nil, kind: String? = nil,
                    discard: (() -> Void)? = nil, undo: @escaping () -> Bool) {
        showChange(Change(id: UUID(), words: words, at: .now, outside: outside, undo: undo, mod: mod, kind: kind, discard: discard))
    }

    private func showChange(_ change: Change) {
        var change = change
        let words = change.words, mod = change.mod
        // Where History runs, a second pill opens it (V1.2, Figma G4), with this change picked when it is History's.
        let historyRuns = history?.isRunning == true
        let toast = Toast(text: words, action: "Undo", key: "⌘Z", seconds: 10, second: historyRuns ? "History" : nil)
        let picked = change.historyID
        change.id = toast.id
        changes.append(change)
        if let mod {
            let theirs = changes.filter { $0.mod == mod }
            if theirs.count > Self.modChanges {
                let oldest = Set(theirs.prefix(theirs.count - Self.modChanges).map(\.id))
                dropChanges { oldest.contains($0.id) }
            }
        }
        if changes.count > 20, let first = changes.first { dropChanges { $0.id == first.id } }
        announce(words)
        showToast(toast, action: { [weak self] in self?.undoLastChange() },
                  second: historyRuns ? { [weak self] in self?.openHistory(select: picked) } : nil)
    }

    /// Whether ⌘Z would take back History's step for this mod right now: the window's newest step is it (the bar's
    /// Undo then shows ⌘Z).
    func newestStepIsHistory(of mod: String) -> Bool {
        _ = changesSeen
        guard let last = changes.last else { return false }
        return last.kind == "history" && last.mod == mod
    }

    /// Whether the newest change's toast is still on screen: "right after" the change.
    var changeToastShows: Bool {
        guard let last = changes.last else { return false }
        return actions?.workspace.toast?.id == last.id
    }

    /// ⌘Z and the toast's Undo: the newest change is taken back, and a toast says which. False when there is none,
    /// or when it couldn't be taken back: it stays the newest then, to try again.
    @discardableResult
    func undoLastChange() -> Bool {
        guard let change = changes.last else { return false }
        if let later = change.later {
            // On the list while History works, so nothing is lost; a second ⌘Z meanwhile asks nothing more. Taken off
            // once it is undone; refused, it stays the newest, to try again.
            guard !change.pending, let index = changes.firstIndex(where: { $0.id == change.id }) else { return true }
            changes[index].pending = true
            let id = change.id
            Task { [weak self] in
                let result = await later()
                guard let self else { return }
                if case .success = result {
                    self.changes.removeAll { $0.id == id }
                } else if let index = self.changes.firstIndex(where: { $0.id == id }) {
                    self.changes[index].pending = false
                }
                self.sayHistory(result)
            }
            return true
        }
        guard change.undo() else {
            if stepGone {
                stepGone = false
                dropChanges { $0.id == change.id }
            }
            return false
        }
        took(change)
        return true
    }

    /// A step taken back: off the list, and said.
    private func took(_ change: Change) {
        changes.removeAll { $0.id == change.id }
        announce("Undid: \(change.words)")
        showToast(Toast(text: "Undid: \(change.words)", plain: true))
    }

    // MARK: History (V1.1, docs/36 §14)

    /// The app's History (`PartHistory.shared`) where Parts run; nil in renders and tests that don't set one.
    @ObservationIgnored var history: PartHistory?

    /// History kept a change. One that touched a mod's own files and wasn't made by the window (an agent's edit of
    /// `view.tsx`, one by hand) is said as the window's own changes are: a toast with Undo, kept for ⌘Z, which takes
    /// it back through History. A change to the layout alone keeps the window's own toast (`followFile`), and is
    /// kept by History too.
    func historyKept(_ kept: PartHistory.Kept) {
        guard let history, kept.action == .change, kept.who == .outside, let mod = kept.mods.first else { return }
        let id = kept.id
        // A save that joins a run (`PartHistory.runs`) takes the run's place on ⌘Z: its Undo takes the whole run
        // back, so the earlier saves' steps would have nothing left to undo.
        if let last = changes.last, last.kind == "history", last.mod == mod, kept.mods == [mod],
           ContinuousClock.now - last.at <= .seconds(PartHistory.runGap) {
            dropChanges { $0.id == last.id }
        }
        showChange(Change(id: UUID(), words: kept.subject, at: .now, outside: nil, undo: { false }, mod: mod, kind: "history",
                          later: { [weak history] in
                              // The whole run of saves this one ends, as History lists it.
                              await history?.undoRun(endingAt: id) ?? .failure(PartHistory.Refusal(words: "History isn't running."))
                          }, historyID: id))
    }

    // MARK: The History panel (V1.2, Figma H2)

    /// The panel over the window while it shows.
    private(set) var historyPanel: HistoryPanelModel?
    /// Set by the window controller: notes where the keyboard is when the panel opens, and gives back what puts it
    /// there again when it closes.
    @ObservationIgnored var holdFocus: (() -> (() -> Void))?
    @ObservationIgnored private var historyFocusBack: (() -> Void)?

    /// Opens History over the window, with the commit `id` picked (the tip when nil or unknown). Open already: picks it.
    func openHistory(select id: String? = nil) {
        if let panel = historyPanel {
            Task { await panel.reload(select: id) }
            return
        }
        endPick()
        closeAsk(refocus: false)
        closeOverlays(refocus: false)
        let panel = HistoryPanelModel(history: history)
        panel.say = { [weak self] in self?.sayHistory($0) }
        panel.announce = { [weak self] in self?.announce($0) }
        panel.close = { [weak self] in self?.closeHistory() }
        if let history, partsAvailable() {
            panel.drawVersion = { @MainActor [weak self] mod, commit in
                guard let self, let store = history.store else { return .couldntDraw }
                return await ModVersion.draw(mod, at: commit, store: store, data: self.versionData(), client: PartsManager.shared.client,
                                              scratch: ModVersion.scratch(beside: history.folder))
            }
        }
        historyFocusBack = holdFocus?()
        // Rises 8 pt and fades in (180 ms); the layer's transition fades only with Reduce Motion.
        withAnimation(.easeOut(duration: 0.18)) {
            historyPanel = panel
        }
        Task { await panel.start(select: id) }
        announce("History. Up and down pick a change, Return runs it, Space reads its Before and After, Escape closes.")
    }

    func closeHistory(refocus: Bool = true) {
        guard let panel = historyPanel else { return }
        panel.stop()
        withAnimation(.easeOut(duration: 0.12)) { historyPanel = nil }
        let back = historyFocusBack
        historyFocusBack = nil
        if refocus { if let back { back() } else { focusTerminal() } }
    }

    /// The free data a version is drawn with: the open project's, as a pane beside its tab has it.
    private func versionData() -> JSONValue {
        guard let workspace = actions?.workspace else { return PartData.empty }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return PartData.snapshot(workspace, project: workspace.selectedProjectID, dark: dark, slot: .pane)
    }

    /// History reached its cap and started over: said once, as a plain notice.
    func historyStartedOver() {
        announce(PartHistory.startedOverWords)
        showToast(Toast(text: PartHistory.startedOverWords, plain: true))
    }

    /// Whether ⇧⌘Z has something of History's to put back.
    var canRedoHistory: Bool { history?.canRedo == true }

    /// ⇧⌘Z: History puts back what its last undo took back, and a toast says what ("Redid: …").
    func redoHistory() {
        guard let history else { return }
        Task { [weak self] in
            let result = await history.redo()
            self?.sayHistory(result)
        }
    }

    /// What History's undo or redo came to, said: "Undid: …" as a plain notice; why not as Coral's own, since its
    /// reason may name a file.
    func sayHistory(_ result: Result<String, PartHistory.Refusal>) {
        switch result {
        case .success(let words):
            announce(words)
            showToast(Toast(text: words, plain: true))
        case .failure(let refusal):
            announce(refusal.words)
            showToast(Toast(text: refusal.words))
        }
    }

    /// The layout written back as it was before a change, and shown. `made`: the copy of Coral's own the change made,
    /// which goes as Coral's own comes back into use. `undoing`: what the change wrote (its copy, and whether the
    /// layout was kept as it showed before). `fade`: the change had brought in another layout altogether.
    /// False, with a toast, when it can't be.
    @discardableResult
    func putLayoutBack(_ before: CoralLayout, made: String? = nil, undoing: YoursLayout.Written? = nil, fade: Bool = false) -> Bool {
        do {
            try yoursLayout.restore(before, made: undoing?.made ?? made, undoing: undoing)
        } catch {
            showToast(Toast(text: Self.words((error as? YoursLayout.Failure) ?? .notWritten)))
            return false
        }
        setLayout(yoursLayout.shown, keepingSteps: true, fade: fade)
        return true
    }

    /// The person's layout file changed and this window didn't write it (an agent's save, an edit by hand): the
    /// window follows it, and says what changed with Undo, as it does for its own changes. A run of saves while the
    /// toast shows is one change, from before the first to after the last: twenty saves in a second are one step
    /// back, not twenty toasts that push the person's own steps off the list.
    /// `quiet`: the file holds exactly what History wrote (an undo, a redo, a restore): followed the same way, with
    /// History's toast and no step of the window's own.
    func followFile(_ new: CoralLayout, quiet: Bool = false) {
        var before = layoutAsFiled
        // A theme the edit names, or names anew, becomes the pick as a switch's does (last pick wins).
        let theme = before.name == new.name && before.root.look.theme != new.root.look.theme
            ? takeTheme(of: new, title: yoursLayout.chosenEntry.title) : nil
        setLayout(new)
        guard before != new, before.name == new.name, !quiet else { return }
        if changeToastShows, let first = changes.last?.outside {
            changes.removeLast()
            before = first
            // Saved back to where the run began: nothing changed after all.
            if before == new {
                actions?.dismissToast()
                return
            }
        }
        let was = before
        showChange(LayoutChange.words(from: was, to: new, name: Self.toastName), outside: was) { [weak self] in
            theme?.undo()
            return self?.putLayoutBack(was) ?? false
        }
    }

    /// The person's layout file was refused (`YoursLayout.problems`): said once, since the window itself shows no
    /// sign of it, only the last version that loaded.
    func layoutRefused() {
        showToast(Toast(text: "Your layout file didn't load. The last one that did still shows."))
    }

    private static func words(_ failure: YoursLayout.Failure, doing done: String = "moved") -> String {
        switch failure {
        case .noFile: "This layout is a sample. Nothing was \(done)."
        case .refused(let why): "Not \(done): \(why)."
        case .notWritten: "The layout file couldn't be written. Nothing was \(done)."
        }
    }

    /// The layout changed under the window: what it no longer places lets go of the canvas, the bar and the panes.
    private func yoursFollowLayout(from before: CoralLayout) {
        if let id = yoursTab, layout.slot(of: id) != .tab {
            yoursTab = nil
            homeShown = homeUnderYours
        }
        if let id = yoursMenu, layout.slot(of: id) != .topbar { topMenu = nil }
        // A pane goes when its view was placed and no longer is in the pane slot: moved elsewhere, or taken out of
        // the window. One opened from the Sample menu (Debug) that no layout ever placed stays.
        let known = Set(before.views.map(\.part)).union(layout.views.map(\.part))
        for (tab, id) in partShown where known.contains(id) && layout.slot(of: id) != .pane { forgetPart(tab) }
        floatingClosed.formIntersection(Set(layout.views(in: .floating).map(\.part)))
        if let waiting = afterLayout {
            afterLayout = nil
            waiting()
        }
    }

    // MARK: Make it yours (P3.3)

    /// Pick mode (⇧⌘E, the bar's button): everything that can be changed is outlined, and a click or ↵ on one opens
    /// the request box beside it.
    private(set) var pickMode = false
    /// The target with the full border and the name chip: under the pointer, or moved to with the keys.
    var pickFocus: PickTarget?
    /// What the pick layer last saw on screen, in reading order (top to bottom, then leading to trailing). Set by the
    /// layer.
    private(set) var pickTargets: [PickTarget] = []
    /// Each target's shown name, as the layer last saw it.
    @ObservationIgnored private(set) var pickNames: [PickTarget: String] = [:]
    /// The open request box, if any.
    var partAsk: PartAsk?
    /// The box's text field has the keyboard (set by the box): the window's keys give it ↵, ⇧↵ and Esc.
    @ObservationIgnored var askFieldFocused = false
    /// Bumped to give the box's text field the keyboard.
    private(set) var askFocusRequest = 0
    /// The window's dispatcher, for the tabs a request can go to and the tab a toast's Show opens. Set by the window.
    @ObservationIgnored weak var actions: CoralActions?
    /// Types or pastes a request into a tab's agent (the window's). nil in renders: nothing is sent.
    @ObservationIgnored var sendToAgent: (@MainActor (String, TabItem) async -> PartAskSent)?
    /// Whether this build shows any of it (`PartsManager.isAvailable`). Tests turn it off.
    @ObservationIgnored var partsAvailable: @MainActor () -> Bool = { PartsManager.shared.isAvailable }
    /// Views a Fix is on its way for, so a second click doesn't type it twice.
    @ObservationIgnored private var fixing: Set<String> = []
    /// A request reached an agent's tab (typed or pasted): the window tells the skill offer (`SkillOfferFlow`), which
    /// waits for this before it ever asks. Nothing in renders and tests.
    @ObservationIgnored var requestWentOut: @MainActor () -> Void = {}

    /// ⇧⌘E, the bar's button, the menu bar and ⌘K. On: Esc's way out. Off: whatever floats goes; with nothing on screen
    /// to point at, the box opens for something new instead. Nothing at all in a build without Parts.
    func togglePick() {
        if pickMode {
            endPick()
            return
        }
        guard partsAvailable() else { return }
        closeOverlays(refocus: false)
        hideCard()
        releaseListKeys()
        if composerShown, !composerLifted { hideComposer(refocus: false) }
        closeAsk(refocus: false)
        guard let first = pickTargets.first else {
            openAsk(.new, anchor: nil)
            return
        }
        withAnimation(Motion.standard) {
            pickMode = true
            pickFocus = first
        }
        announce("Pick what to change. \(pickName(first)), 1 of \(pickTargets.count).")
    }

    func endPick() {
        guard pickMode else { return }
        withAnimation(Motion.standard) {
            pickMode = false
            pickFocus = nil
        }
    }

    /// ← ↑ ⇧⇥ (-1), → ↓ ⇥ (+1): the next target, round, said to VoiceOver.
    func movePick(_ step: Int) {
        guard pickMode, !pickTargets.isEmpty, step != 0 else { return }
        let count = pickTargets.count
        let current = pickFocus.flatMap { pickTargets.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
        let next = ((current + step) % count + count) % count
        withAnimation(Motion.hover) { pickFocus = pickTargets[next] }
        announce("\(pickName(pickTargets[next])), \(next + 1) of \(count).")
    }

    /// A click or ↵ on a target: the mode ends and the box opens beside it. nil (a click on nothing): the box opens for
    /// something new.
    func pick(_ target: PickTarget?) {
        endPick()
        guard let target else {
            openAsk(.new, anchor: nil)
            return
        }
        openAsk(.part(id: target.id, name: pickName(target)), anchor: target)
    }

    /// The pick layer saw these targets (`PickOrder`). The mode ends when the last one leaves the screen; a focus that
    /// left moves to the first one.
    func setPickTargets(_ targets: [PickTarget], names: [PickTarget: String]) {
        pickNames = names
        guard targets != pickTargets else { return }
        pickTargets = targets
        guard pickMode else { return }
        if targets.isEmpty {
            endPick()
        } else if let focus = pickFocus, !targets.contains(focus) {
            pickFocus = targets.first
        }
    }

    /// The needs count changed: one rising means an agent's ask came in, which is never covered or picked.
    func needsCountChanged(from old: Int, to new: Int) {
        guard new > old else { return }
        endPick()
        // Nor does a floating panel of the person's own stay over it (P4.1): they all step aside, and say so.
        if floatingShown {
            withAnimation(Motion.standard) { floatingHidden = true }
            showToast(Toast(text: "Floating panels hidden: an agent needs you. ⌥⌘F shows them."))
        }
    }

    /// A target's shown name: what its view said, else the view's own, else its folder's.
    func pickName(_ target: PickTarget) -> String {
        if let name = pickNames[target], !name.isEmpty { return name }
        return PartsManager.shared.parts[target.id]?.name ?? target.id
    }

    /// Opens the request box, in place of one already open: beside `anchor`, or centered with nothing pointed at. The
    /// open tab's agent gets it unless the person picks another. Search, a dropdown and pick mode go.
    func openAsk(_ target: PartRequest.Target, anchor: PickTarget?, words: String = "") {
        guard partsAvailable() else { return }
        closePeek()
        endPick()
        closeSearch(refocus: false)
        closeTopMenu()
        hideCard()
        releaseListKeys()
        if composerShown, !composerLifted { hideComposer(refocus: false) }
        let recipient = actions.flatMap { PartAsks.defaultRecipient(in: $0.workspace) }
        withAnimation(Motion.standard) {
            partAsk = PartAsk(target: target, anchor: anchor, words: words, toTab: recipient)
        }
        // Next turn: the field only now comes in and must be there to take it.
        DispatchQueue.main.async { self.askFocusRequest += 1 }
    }

    /// Esc or a send: the box goes and the keyboard goes back to the open tab's terminal or message box.
    func closeAsk(refocus: Bool = true) {
        guard partAsk != nil else { return }
        withAnimation(Motion.standard) { partAsk = nil }
        askFieldFocused = false
        if refocus { focusTerminal() }
    }

    /// The box's "To" menu. Not while a send is on its way: it went to the one shown when ↵ was pressed.
    func setAskRecipient(_ tab: String) {
        guard let ask = partAsk, !ask.sending else { return }
        withAnimation(Motion.hover) {
            partAsk?.toTab = tab
            partAsk?.chose = true
        }
    }

    /// Another tab or project opened while the box shows. The request goes to the open tab's agent, so the box
    /// follows the tab unless the person picked someone in its menu; a pick from a project that is no longer the
    /// open one is let go too, since its menu no longer lists it.
    func askFollowsTab() {
        guard let ask = partAsk, !ask.sending, let model = actions?.workspace else { return }
        let listed = ask.toTab.map { id in PartAsks.recipients(in: model).contains { $0.id == id } } ?? false
        guard !ask.chose || !listed else { return }
        withAnimation(Motion.hover) {
            partAsk?.toTab = PartAsks.defaultRecipient(in: model)
            partAsk?.chose = false
        }
    }

    /// The box's message, as it would go: nil while its words are blank.
    var askMessage: String? {
        guard let ask = partAsk else { return nil }
        return PartRequest.message(ask.words, about: ask.target, guide: PartAsks.guidePath(PartsManager.shared.folder))
    }

    /// The box's "New agent…": the whole request becomes a new agent's task in the ⌘N composer. Blank words do nothing.
    func askNewAgent() {
        guard let message = askMessage, let model = actions?.workspace else { return }
        // Only where the composer will take it: with no project to start in, or a start in flight, the words stay
        // in the box rather than go nowhere.
        guard !composerLifted, let project = model.selectedProject, !model.isHome(project.id) else {
            showToast(Toast(text: "Open a project first. Your words are still here."))
            return
        }
        showComposer(model: model, task: message)
    }

    /// ↵ or the send button: the request goes to the picked agent. Sent: the box goes (a toast says where, when it
    /// went to another tab). Pasted: the box goes and the tab opens with it waiting. Failed: the box and the words
    /// stay. A recipient closed meanwhile sends nothing and goes back to the default. Only from the person's own ↵ or
    /// click; never into a Terminal tab.
    func sendAsk() async {
        guard let ask = partAsk, !ask.sending, let model = actions?.workspace, let message = askMessage else { return }
        guard let id = ask.toTab, let tab = model.tabs.first(where: { $0.id == id }) else {
            partAsk?.toTab = PartAsks.defaultRecipient(in: model)
            return
        }
        guard tab.isAgent, let send = sendToAgent else {
            couldNotReach(tab, wordsKept: true)
            return
        }
        let openTab = model.selectedTabID
        partAsk?.sending = true
        let result = await send(message, tab)
        if result != .failed { requestWentOut() }
        // The box may have closed or been replaced while it went (Esc, ⌘K): only its own end is shown in it.
        let same = partAsk?.id == ask.id
        switch result {
        case .sent:
            if same { closeAsk() }
            if tab.id != openTab { sentToast(tab) }
        case .pasted:
            if same { closeAsk(refocus: false) }
            showToast(Toast(text: "Pasted into \(tab.shortName). Press ↵ there to send."))
        case .unconfirmed:
            // It may have gone in: the box goes, so the next ↵ can't type it a second time.
            if same { closeAsk() }
            couldNotConfirm(tab)
        case .failed:
            if same { partAsk?.sending = false }
            couldNotReach(tab, wordsKept: same)
        }
    }

    /// The pane's "Fix with <agent>": the fixing message, for what went wrong, into the pane's own tab.
    func fix(_ id: String, name: String, trouble: PartRequest.Trouble, tab: TabItem) async {
        guard partsAvailable(), !fixing.contains(id),
              let message = PartRequest.message(PartRequest.fixWords(trouble), about: .part(id: id, name: name),
                                                fixing: true, guide: PartAsks.guidePath(PartsManager.shared.folder))
        else { return }
        guard tab.isAgent, let send = sendToAgent else {
            couldNotReach(tab, wordsKept: false)
            return
        }
        let openTab = actions?.workspace.selectedTabID
        fixing.insert(id)
        defer { fixing.remove(id) }
        let result = await send(message, tab)
        if result != .failed { requestWentOut() }
        switch result {
        case .sent: if tab.id != openTab { sentToast(tab) }
        case .pasted: showToast(Toast(text: "Pasted into \(tab.shortName). Press ↵ there to send."))
        case .unconfirmed: couldNotConfirm(tab)
        case .failed: couldNotReach(tab, wordsKept: false)
        }
    }

    private func sentToast(_ tab: TabItem) {
        let id = tab.id
        showToast(Toast(text: "Sent to \(tab.shortName)", action: "Show")) { [weak self] in
            guard let self, let actions = self.actions, actions.workspace.tabs.contains(where: { $0.id == id }) else {
                return
            }
            self.hideHome()
            actions.perform(.tabFocus(id))
            self.focusTerminal()
        }
    }

    /// Chat's own words for a message that was written but never answered.
    private func couldNotConfirm(_ tab: TabItem) {
        showToast(Toast(text: "Coral couldn't confirm it reached \(tab.shortName). Check before sending again."))
    }

    /// `wordsKept`: the box is still open with what was typed (a Fix has no words to keep).
    private func couldNotReach(_ tab: TabItem, wordsKept: Bool) {
        showToast(Toast(text: "Couldn't reach \(tab.shortName)." + (wordsKept ? " Your words are still here." : "")))
    }

    // MARK: Toasts with an action

    /// A toast whose pill runs `action` (Redo). The window's own toasts (Move) keep their menus. `second`: what its
    /// second pill (`Toast.second`) runs.
    func showToast(_ toast: Toast, action: (() -> Void)? = nil, second: (() -> Void)? = nil) {
        pendingToastAction = action.map { (toast.id, $0) }
        pendingToastSecond = second.map { (toast.id, $0) }
        toastSink?(toast)
    }

    /// What the toast's pill does, when `showToast(_:action:)` gave it something.
    func toastAction(for id: UUID) -> (() -> Void)? {
        pendingToastAction?.id == id ? pendingToastAction?.run : nil
    }

    /// What the toast's second pill does (V1.2: opens History).
    func toastSecondAction(for id: UUID) -> (() -> Void)? {
        pendingToastSecond?.id == id ? pendingToastSecond?.run : nil
    }

    /// The row under a point in window coordinates, if a visible one is there.
    func row(at point: CGPoint) -> String? {
        // The strip's own tabs where a strip is drawn; the sidebar's rows, or the marks of the strip's column form (L5).
        guard (layout.hasTabStrip && !stripRowsViewport.isEmpty ? stripRowsViewport : rowsViewport).contains(point) else { return nil }
        return rowFrames.first { $0.value.contains(point) }?.key
    }

    /// The sidebar group header under a point, if a visible one is there.
    func groupHeader(at point: CGPoint) -> String? {
        guard !layout.tabbar.contains(.tabStrip), rowsViewport.contains(point) else { return nil }
        return groupHeaderFrames.id(at: point)
    }

    /// The Projects row under a point, if a visible one is there.
    func projectRow(at point: CGPoint) -> String? {
        guard projectsViewport.contains(point) else { return nil }
        return projectRowFrames.id(at: point)
    }

    // MARK: Side panels (focus view)

    /// How a side panel is laid out right now. `open` drives its width and `opaque` its fade; they only
    /// part ways with Reduce Motion, where the panel fades first and its width jumps after.
    struct Panel: Equatable {
        var open: Bool
        var opaque: Bool
        init(_ shown: Bool) { open = shown; opaque = shown }
    }

    private static let sidebarKey = "CoralTerminalSidebarHidden"
    private static let inspectorKey = "CoralTerminalInspectorHidden"
    /// Below this window width the inspector steps aside on its own, so the terminal keeps its room.
    static let inspectorMinWindowWidth: CGFloat = 1180

    /// The user's choice: folded to the agent rail. The sidebar may still come out for a rename.
    private(set) var sidebarHidden: Bool
    /// The leading column's width: the full sidebar or the rail.
    private(set) var sidebarWide: Bool
    /// Which of the two the column shows. Moves with `sidebarWide`, except with Reduce Motion, where the
    /// width jumps and only this crossfades.
    private(set) var sidebarShown: Bool
    /// The user's choice; a manual hide wins over a wide window.
    private(set) var inspectorHidden: Bool
    private(set) var inspector: Panel
    @ObservationIgnored private var peekingSidebar = false
    /// True while the window is too narrow and the user hasn't asked for the inspector since.
    @ObservationIgnored private var inspectorAutoHidden = false
    @ObservationIgnored private(set) var windowWidth: CGFloat = 0
    /// The window width when the user showed the inspector on a narrow window; narrower than this hides it.
    @ObservationIgnored private var narrowShowWidth: CGFloat?

    /// Where the sidebar and inspector choices are kept.
    @ObservationIgnored private let defaults: UserDefaults

    /// Which slot each part of the window fills (F.3). Settings › Appearance › Tabs swaps it (`setLayout`).
    private(set) var layout: CoralLayout {
        didSet { refreshLook() }
    }
    /// The look of the layout that is drawn (L7, docs/36 §10.9): its theme's colors, held, and its fonts. Nil: Coral's
    /// own. It changes with the layout, in the same step, so no frame shows one layout in another's colors.
    private(set) var shownLook: ShownLook?

    /// Reads the drawn layout's look again: the layout changed, a theme or a font of the folder did, or the layout
    /// was kept. The fonts of a layout that only shows behind the list and was never kept are not used, as its views
    /// don't run.
    func refreshLook() {
        let kept = !layoutPreviewHoldsViews
        // A font it names is used once it is there to draw with: on the Mac, or loaded from a file the person kept
        // the layout with (`lookFontAsk`). A layout they never kept gets none.
        // The theme is the person's pick (Settings › Appearance › Theme), whatever the layout names, except a layout
        // the list shows behind itself, which shows in its own theme as its card does. A font they picked themselves
        // stays over the layout's.
        let settings = TerminalSettings.shared
        let previewing = layout.name != layoutAsFiled.name && layout.root.look.theme != nil
        let look = LookThemes.shared.shown(for: layout, fonts: kept, in: yoursLayout.folder, picked: previewing ? nil : .some(shownTheme),
                                           ownFont: settings.terminalFont != nil)
        // Why a theme it names isn't shown goes beside the theme, for a layout in use; nothing is written for one
        // that only shows behind the list.
        LookThemes.shared.say(kept ? layout : nil, by: ObjectIdentifier(self), in: yoursLayout.folder)
        if look != shownLook { shownLook = look }
    }

    /// The fonts the drawn layout brings, or nil when it brings none: it names no font, or the person never kept it
    /// as it is (one that only shows behind the list, one `layout.json` names that they never picked, a Debug
    /// sample). Only the font files that were there when they kept it are asked for, each by its bytes.
    var lookFontAsk: LookFonts.Ask? {
        let said = layout.root.look
        let families = [said.font, said.uiFont].compactMap { $0 }.filter { !LookFont.isSystem($0) }
        guard !families.isEmpty, !layoutPreviewHoldsViews, !YoursLayout.isOwn(layout.name), yoursLayout.wasUsed(layout.name),
              let kept = yoursLayout.record.fonts[layout.name], !kept.isEmpty else { return nil }
        // Every view it places, the one it draws on each side of a tab too: the ones the card counts.
        return LookFonts.Ask(views: Array(Set(layout.viewsWithHeader.map(\.part))).sorted(), families: families, kept: kept)
    }

    /// The window's content while a layout swaps under Reduce Motion: it fades out and back in, nothing moves.
    private(set) var layoutOpacity: Double = 1

    /// The window's top: the bar, and the tab strip under it when the layout has one.
    var columnsTop: CGFloat { TopBar.height + LayoutTabBar.room(layout.tabbar) }

    /// Settings › Appearance › Tabs (T2.8): side or top. Every tab, group, order and selection stays, since
    /// they are the model's; the sidebar folds away and the tabs slide up into the strip (Reduce Motion: the
    /// window fades out and back in).
    /// `keepingSteps`: the switch to another layout is this window's own step (a pick from the list, its Undo, the
    /// copy a change to Coral's own makes), so the steps before it stay for ⌘Z. `clicks`: what commands had changed
    /// over the layout that comes back, put back with it. `fade`: false for the same window under another name
    /// (the copy a move makes of Coral's own, and its Undo), which changes in place as any move does.
    func setLayout(_ new: CoralLayout, keepingSteps: Bool = false, clicks: LayoutClicks? = nil, fade: Bool? = nil) {
        // What only showed behind the list gives way to what is in use, without a stop at the layout before it.
        layoutPreview = nil
        let switched = layoutAsFiled.name != new.name
        let wasOwn = YoursLayout.isOwn(layoutAsFiled.name)
        // What commands showed, hid and turned stays over the file while the file still says what it said then (L3):
        // an edit to the file wins. A click the new file makes impossible (a node it would hide must now show) goes.
        // They are one layout's: another layout (tabs on top) has its own nodes, whatever they are called.
        // So are the steps ⌘Z takes back when the switch came from outside: each holds a layout that showed then.
        // The same window under another name (the copy a move makes of Coral's own, and its Undo: `fade` false)
        // keeps what was dragged over it: the sizes stand over the copy where its tree is the same (L4).
        let carried = switched && fade == false && clicks == nil ? layoutClicks : nil
        if switched {
            layoutClicks = LayoutClicks()
            if !keepingSteps { dropAllChanges() }
        }
        // Another layout comes with what was clicked and dragged over it before (L4), unless the caller brings its own.
        if let clicks = clicks ?? carried { layoutClicks = clicks } else if switched { layoutClicks = keptClicks(over: new) }
        layoutFile = new
        let brought = layoutClicks
        layoutClicks.settle(over: new)
        // Kept again only when this window changed them: what was brought, or what the file overtook. A window that
        // merely follows a file leaves alone what is kept for the layout.
        if clicks != nil || carried != nil || layoutClicks != brought { keepClicks() }
        // Another layout fades in (Figma Z1, Z2): nothing of one slides into a place of the other's. Between Coral's
        // own two the tabs slide, as they always did (Settings › Appearance › Tabs, T2.8).
        showLayout(layoutClicks.applied(to: new), fade: fade ?? (switched && !(wasOwn && YoursLayout.isOwn(new.name))))
    }

    /// The layout as its file says it: what "Move to", a drop and "Remove from window" change and write back, so
    /// nothing a command showed or hid is ever written into the person's file.
    var layoutAsFiled: CoralLayout { layoutFile ?? layoutTarget ?? layout }

    /// Whether the window is anything but Coral's own layout as it ships: the person's version of it shows, or a
    /// command changed what shows.
    var layoutIsChanged: Bool { !layoutClicks.isEmpty || !layoutIsOwn }

    /// Whether the window shows Coral's own layout (or a Debug sample, which is no layout of the list).
    private var layoutIsOwn: Bool { yoursLayout.chosen == nil || yoursLayout.chosen != layoutAsFiled.name }

    /// Back to Coral's own layout (herdr's `layout.reset`): Coral's own is in use again, whichever of its two was
    /// used last, and everything commands and views' buttons showed, hid and turned is forgotten. The layout that was
    /// on stays in the list. A toast says so with Undo, which brings it back with what commands had changed. False
    /// when the window was Coral's own already. The shortcuts stay: `resetToDefault` is the one that takes both back.
    @discardableResult
    func resetLayout() -> Bool {
        closeLayoutChoices()
        guard let undo = layoutBack() else { return false }
        showChange("Layout reset to default") { undo(nil) }
        return true
    }

    /// "Back to Coral's tab bar" (P4.6 c, D14.4): only while this window's strip is drawn from the person's edited copy,
    /// which is set aside (never deleted); the toast says so with Undo (⌘Z after it has gone), which brings it back.
    @discardableResult
    func backToCoralsTabBar(model: any WorkspaceReading, parts: PartsManager = .shared) -> Bool {
        guard TabStripPiece.editedInUse(self, model: model, manager: parts), let undo = TabStripPiece.setEditedAside(manager: parts) else { return false }
        showChange("Back to Coral's tab bar", undo: undo)
        return true
    }

    /// The way home (⌃⌥⇧Esc, docs/36 §10.4): Coral's own layout and Coral's own shortcuts, whatever the window was
    /// made into. The layout that was on stays in the list and `keys.json` is set aside (`.previous`), never
    /// deleted, and the toast's one Undo (⌘Z after it has gone) puts back everything the press changed. False when
    /// all of it was Coral's own already.
    @discardableResult
    func resetToDefault(settings: TerminalSettings, parts: PartsManager = .shared) -> Bool {
        closeLayoutChoices()
        let layoutUndo = layoutBack()
        // Whatever became of the layout, the shortcuts go back: one half never holds up the other.
        let keysUndo = settings.setShortcutsAside()
        // The person's edited tab strip (P4.6 c) too, loaded or broken: set aside only when there is one, and named.
        let stripUndo = TabStripPiece.setEditedAside(manager: parts)
        let words = Self.resetToast(layout: layoutUndo != nil, shortcuts: keysUndo != nil, tabBar: stripUndo != nil)
        guard layoutUndo != nil || keysUndo != nil || stripUndo != nil else {
            // Nothing changed. Over the first press's toast it says nothing, so that Undo stays where it is.
            if resetWords == nil || actions?.workspace.toast?.text != resetWords {
                announce(words)
                showToast(Toast(text: words))
            }
            return false
        }
        resetWords = words
        // One step: ⌘Z after a second press takes that press back, and again the first.
        showChange(words) { [weak self] in
            // The tab bar on its own path: whatever becomes of the layout's, it comes back (once).
            _ = stripUndo?()
            // The layout first: when it can't come back this time, the shortcuts stay too, and the step is there to
            // try again. A layout that has left the folder never can: the shortcuts come back without it.
            // The shortcuts come back with the layout, also when its card's Use it takes the step later.
            guard let layoutUndo else {
                keysUndo?()
                return true
            }
            if layoutUndo({ keysUndo?() }) { return true }
            guard let self, self.stepGone, let keysUndo else { return false }
            self.stepGone = false
            keysUndo()
            return true
        }
        return true
    }

    /// What the way home's toast says: what it put back, in the order the window has them, or that all of it was Coral's
    /// own already ("Layout and shortcuts reset to default", "Tab bar reset to default").
    nonisolated static func resetToast(layout: Bool, shortcuts: Bool, tabBar: Bool) -> String {
        let parts = [layout ? "layout" : nil, tabBar ? "tab bar" : nil, shortcuts ? "shortcuts" : nil].compactMap { $0 }
        guard let first = parts.first else { return "Layout and shortcuts are already the default" }
        let named = parts.count == 1 ? first : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        return named.prefix(1).uppercased() + named.dropFirst() + " reset to default"
    }

    /// What the toast of the last `resetToDefault` that changed something says.
    @ObservationIgnored private var resetWords: String?

    /// The way back first puts away whatever was offering another layout: the list (with the layout it showed behind
    /// itself) and the card, whose ringed "Use it" would take the next Return.
    private func closeLayoutChoices() {
        closeLayoutList(refocus: false)
        layoutAsk = nil
    }

    /// Puts Coral's own layout back in use. Nil when the window was Coral's own already; else what brings back the
    /// layout that was on and what commands had shown, hidden and turned over it, then runs `then` (the rest of the
    /// step), at once or on its card's Use it (`goBack`).
    private func layoutBack() -> (((() -> Void)?) -> Bool)? {
        guard layoutIsChanged else { return nil }
        let before = layoutAsFiled
        let clicks = layoutClicks
        let was = layoutIsOwn ? nil : yoursLayout.chosen
        if was != nil { yoursLayout.choose(nil) }
        // Coral's own as it ships: what was dragged over it another day is forgotten too (L4), and comes back with
        // the step's Undo.
        let own = was == nil ? before : yoursLayout.shown
        // Both of Coral's own two: the one that isn't on would bring its own back when Settings › Tabs turns to it.
        var ownKept: [String: Data] = [:]
        if keepsLayoutClicks, yoursLayout.available() {
            for name in CoralLayout.builtIn.map(\.name) where !(was == nil && name == before.name) {
                ownKept[name] = PartFiles.layoutState(name, in: yoursLayout.folder)
                PartFiles.setLayoutState(nil, name: name, in: yoursLayout.folder)
            }
        }
        setLayout(own, keepingSteps: true, clicks: LayoutClicks())
        return { [weak self] then in
            guard let self else { return false }
            for (name, data) in ownKept { PartFiles.setLayoutState(data, name: name, in: self.yoursLayout.folder) }
            guard let was else {
                // What commands had changed comes back over the file, held to what the file says now as it always is.
                self.setLayout(before, keepingSteps: true, clicks: clicks)
                then?()
                return true
            }
            // The layout left the folder since: Coral's own stays. (The shortcuts' half of a reset key's step is
            // the caller's to decide.)
            return self.goBack(to: was, clicks: clicks, then: then)
        }
    }

    private static let layoutGone = "That layout isn't in the layouts folder any more."

    // MARK: Switching layouts (L9, docs/36 §10.6; Figma Z1 to Z3)

    /// Uses the layout called `name` in the list (nil: Coral's own): one step, said in a toast with Undo, which goes
    /// back to the one that was on with what commands had changed over it. False when it was on already or isn't
    /// there.
    /// `fonts`: the font files a card's Use it said yes to, by the hashes it showed (nil: as they are now).
    @discardableResult
    func useLayout(_ name: String?, fonts: [String: String]? = nil) -> Bool {
        guard yoursLayout.layout(named: name) != nil else {
            endLayoutPreview()
            showToast(Toast(text: Self.layoutGone))
            return false
        }
        let was = layoutIsOwn ? nil : yoursLayout.chosen
        let clicks = layoutClicks
        // One the person never kept as it is now starts as its file says: whatever sits under its name in
        // `layouts/.state/` came with the file, or was another layout's (L4).
        if let name, keepsLayoutClicks, !yoursLayout.wasUsed(name) { PartFiles.setLayoutState(nil, name: name, in: yoursLayout.folder) }
        guard yoursLayout.choose(name, keeping: true, fonts: fonts) || layoutAsFiled != yoursLayout.shown else { return false }
        let theme = takeTheme(of: yoursLayout.shown, title: yoursLayout.chosenEntry.title)
        setLayout(yoursLayout.shown, keepingSteps: true)
        showChange(switchedWords(yoursLayout.chosenEntry.named, theme: theme)) { [weak self] in
            self?.goBack(to: was, clicks: clicks) { theme?.undo() } ?? false
        }
        return true
    }

    /// The way back of a step (a switch, a reset, a switch made elsewhere) to the layout `was` (nil: Coral's own),
    /// then `then` (the theme the step moved). It never says yes for the person: a layout not kept as its file is now
    /// (from someone else and never used, or rewritten since, its fonts too) asks with its card first, and the step
    /// is taken only on Use it (`backAsk`); Not now leaves the step for ⌘Z to try again. Any other is shown again
    /// without being recorded as kept. False while the step isn't taken.
    private func goBack(to was: String?, clicks: LayoutClicks? = nil, then: (() -> Void)? = nil) -> Bool {
        guard yoursLayout.layout(named: was) != nil else { return stepIsGone() }
        if let name = was, let asked = yoursLayout.asking(name, madeHereToo: true) {
            guard partsAvailable() else { return false }
            endLayoutPreview()
            backAsk = BackAsk(name: name, step: changes.last?.id, clicks: clicks, then: then)
            askLayout(LayoutAsk(entry: asked.entry, layout: asked.layout, source: .list(name)))
            return false
        }
        yoursLayout.choose(was)
        setLayout(yoursLayout.shown, keepingSteps: true, clicks: clicks)
        then?()
        return true
    }

    /// A step's way back waiting on the card's answer (`goBack`): the layout, the step, and what follows on Use it.
    private struct BackAsk {
        var name: String
        var step: UUID?
        var clicks: LayoutClicks?
        var then: (() -> Void)?
    }

    @ObservationIgnored private var backAsk: BackAsk?

    /// The card said Use it to a step's way back: the layout is used and kept, with the font files the card showed,
    /// and the step is taken as ⌘Z takes one.
    private func finishBack(_ back: BackAsk, fonts: [String: String]) {
        yoursLayout.choose(back.name, keeping: true, fonts: fonts)
        setLayout(yoursLayout.shown, keepingSteps: true, clicks: back.clicks)
        back.then?()
        guard let id = back.step, let change = changes.first(where: { $0.id == id }) else { return }
        took(change)
    }

    /// The theme a layout brought when it was switched to, and the pick it replaced.
    struct TakenTheme {
        var theme: LayoutLook.ThemeChoice?
        var before: LayoutLook.ThemeChoice?

        /// Puts the pick back, unless the person picked another theme since.
        @MainActor func undo() {
            let settings = TerminalSettings.shared
            if settings.colorTheme == theme { settings.colorTheme = before }
        }
    }

    /// Last pick wins (Figma TH2): a layout that names a theme moves the person's pick to it as it is switched to,
    /// and the line under the themes in Settings says so, with the way back. Only a theme that shows: one of Coral's
    /// own, or a file that loads (for a pair, one side at least). Nil when nothing moved.
    func takeTheme(of layout: CoralLayout, title: String) -> TakenTheme? {
        Self.takeTheme(of: layout, title: title, in: yoursLayout.folder)
    }

    /// `takeTheme` for the layouts of `folder`, before any window: a switch `layout.json` made while Coral was closed
    /// is taken before the first window draws, so it never shows in the old theme first.
    static func takeTheme(of layout: CoralLayout, title: String, in folder: ConfigFolder) -> TakenTheme? {
        guard let said = layout.root.look.theme else { return nil }
        // "coral" is Coral's own: nothing picked.
        let theme = said.picked
        let shows = said.names.contains { CoralTheme(name: $0) != nil || LookThemes.shared.theme($0, in: folder) != nil }
        let settings = TerminalSettings.shared
        guard shows, settings.colorTheme != theme else { return nil }
        let before = settings.colorTheme
        settings.switchTheme(to: theme, byLayout: title)
        return TakenTheme(theme: theme, before: before)
    }

    /// "Switched to Cockpit", and its theme when it brought one.
    private func switchedWords(_ named: String, theme: TakenTheme?) -> String {
        guard let theme else { return "Switched to \(named)" }
        let title = LookThemes.shared.entries(in: yoursLayout.folder, added: TerminalSettings.shared.addedThemes, extra: theme.theme).first { $0.pick == theme.theme }?.title
            ?? (theme.theme == nil ? CoralTheme.coral.title : nil)
        return "Switched to \(named), with its theme" + (title.map { " \($0)" } ?? "")
    }

    /// A step back whose layout has left the folder can't be taken, ever: it says so and gets out of the way, so ⌘Z
    /// still reaches the steps before it.
    private func stepIsGone() -> Bool {
        showToast(Toast(text: Self.layoutGone))
        stepGone = true
        return false
    }

    @ObservationIgnored private var stepGone = false

    /// The layout in use is called `title` now and the window didn't choose it (`layout.json` was edited, another
    /// window or Settings picked it): the window follows, and says so once.
    /// `quiet`: History wrote `layout.json` as it is (an undo, a redo, a restore): the theme moves as for any switch,
    /// and only the window's own words are left out.
    func followChoice(_ new: CoralLayout, title: String, quiet: Bool = false) {
        let before = layoutAsFiled
        guard before.name != new.name else { return setLayout(new) }
        // A Debug sample layout is no layout of the list: there is nothing to go back to by name.
        let was: String?? = YoursLayout.isOwn(before.name) ? .some(nil) : yoursLayout.layouts[before.name] != nil ? .some(before.name) : nil
        followSwitch(to: new, title: title, from: was, quiet: quiet)
    }

    /// What the first window says of a switch `layout.json` made while Coral was closed
    /// (`TerminalSettings.switchedWhileClosed`), decided once, before it draws.
    enum ClosedSwitch {
        /// A switch made elsewhere, said as `followChoice` says one: Undo back to `was` (nil inside for Coral's own),
        /// none when it is gone; `theme` already moved the pick.
        case switched(title: String, was: String??, theme: TakenTheme?)
        /// The layout it names isn't there, or didn't load: nothing changed in sight, and that is what is said.
        case left, refused
    }

    /// Decides what the first window says of a switch made while Coral was closed from `before` (nil: Coral's own),
    /// and only when it will be said takes the theme the layout names, so the window draws in it from the start and
    /// the pick never moves unsaid. Nil, and nothing taken, with no Parts (no layouts of the folder) or a Debug sample
    /// layout (`-SampleLayout`) in its place.
    func takeSwitchWhileClosed(from before: String?) -> ClosedSwitch? {
        guard partsAvailable() else { return nil }
        if let name = yoursLayout.chosen, yoursLayout.layout(named: name) == nil {
            return yoursLayout.problems[name] != nil ? .refused : .left
        }
        guard layoutAsFiled.name == yoursLayout.shown.name else { return nil }
        let was: String?? = if let before { yoursLayout.layouts[before] != nil ? .some(before) : nil } else { .some(nil) }
        let title = yoursLayout.chosenEntry.named
        let theme = takeTheme(of: yoursLayout.shown, title: title)
        refreshLook()
        return .switched(title: title, was: was, theme: theme)
    }

    /// Says what `takeSwitchWhileClosed` decided.
    func say(_ closed: ClosedSwitch) {
        switch closed {
        case .switched(let title, let was, let theme): saySwitch(title, theme: theme, from: was)
        case .left: layoutLeft()
        case .refused: layoutRefused()
        }
    }

    /// A switch to `new` made elsewhere, said once: `was` is the layout to go back to (nil inside for Coral's own),
    /// nil when there is none.
    private func followSwitch(to new: CoralLayout, title: String, from was: String??, quiet: Bool = false) {
        // Another window or Settings picked it, or `layout.json` was edited: the theme it names moves the pick once,
        // in the first window that follows (the others find it picked already).
        let theme = takeTheme(of: new, title: title)
        setLayout(new)
        if !quiet { saySwitch(title, theme: theme, from: was) }
    }

    /// "Switched to …", with Undo back to `was` when there is one (`goBack`).
    private func saySwitch(_ title: String, theme: TakenTheme?, from was: String??) {
        guard let was else { return showToast(Toast(text: switchedWords(title, theme: theme), plain: true)) }
        showChange(switchedWords(title, theme: theme)) { [weak self] in
            self?.goBack(to: was) { theme?.undo() } ?? false
        }
    }

    /// The layout in use left the layouts folder: Coral's own stands in, and the window says so.
    /// `quiet`: History took it away (an undo of the change that made it).
    func layoutLeft(quiet: Bool = false) {
        guard !quiet else { return }
        showToast(Toast(text: "The layout in use is gone from the layouts folder. Coral's own shows."))
    }

    /// An edit to one of Coral's own layout files became a layout of its own (docs/36 §10.5): said, with a way to
    /// use it, so an agent that edited the wrong file doesn't leave the person looking at a window that didn't change.
    func layoutEditKept(_ name: String) {
        guard let entry = yoursLayout.entries.first(where: { $0.name == name }) else { return }
        let toast = Toast(text: "Edit kept as a new layout: \(entry.named)", action: "Use it", seconds: 10)
        announce(toast.text)
        // As from the list: an edit that says someone else made it asks with the card first.
        showToast(toast) { [weak self] in
            guard let self, let entry = self.yoursLayout.entries.first(where: { $0.name == name }) else { return }
            self.takeLayout(entry)
        }
    }

    // MARK: The list of layouts (⌃⇧L, Figma Z2)

    /// The list over the window: every layout, then "Build your own layout…". Arrows show each layout in the window
    /// behind without keeping it, Return keeps the lit one, Esc goes back to the one that was on.
    struct LayoutList: Equatable {
        enum Row: Equatable, Identifiable {
            case layout(LayoutEntry)
            case build

            var id: String {
                switch self {
                case .layout(let entry): "layout." + entry.id
                case .build: "build"
                }
            }
        }

        var rows: [Row]
        var selection: Int
        /// The layout in use when it opened, by its name in the list.
        var onNow: String?
    }

    private(set) var layoutList: LayoutList?

    // MARK: Peek (K3+, herdr's `terminal.peek`; Figma K3+.3)

    /// A look at another tab over the canvas, without switching: Coral's own card, text only, and never the keys.
    struct Peek: Equatable {
        var tab: String
        /// The mod whose press opened it, by its name; nil when the person did.
        var by: String?
    }

    private(set) var peek: Peek?

    /// Opens the card on `tab`; another peek gives way to it. False for the open tab, which shows already.
    @discardableResult
    func openPeek(_ tab: String, by mod: String? = nil, name: String) -> Bool {
        guard actions?.workspace.selectedTabID != tab else { return false }
        closeLayoutList(refocus: false)
        closeTopMenu()
        closeSearch(refocus: false)
        withAnimation(Motion.reduce ? .easeOut(duration: 0.16) : Motion.standard) {
            peek = Peek(tab: tab, by: mod)
        }
        announce("Peek at \(name). Command Return opens it, Escape closes.")
        return true
    }

    func closePeek() {
        guard peek != nil else { return }
        withAnimation(.easeOut(duration: 0.12)) { peek = nil }
    }

    /// `overlay.close` (K3++, herdr's): with no id and a mod's view, its own floating panel as its × puts it away;
    /// else the peek, as its Esc closes it. Nothing else that floats (a card, a sheet, the search box, the composer)
    /// is anyone's to close by name. Why not, or nil.
    func closeOverlay(_ id: String?, of mod: String?) -> String? {
        if id == nil, let mod, !floatingHidden, !floatingClosed.contains(mod),
           layout.views(in: .floating).contains(where: { $0.part == mod }) {
            closeFloating(mod)
            return nil
        }
        guard peek != nil else { return mod == nil ? "no peek is open" : "neither a peek nor this view's floating panel is open" }
        closePeek()
        return nil
    }

    func toggleLayoutList() {
        if layoutList != nil { closeLayoutList() } else { openLayoutList() }
    }

    func openLayoutList() {
        guard partsAvailable(), layoutList == nil else { return }
        endPick()
        closeAsk(refocus: false)
        closeOverlays(refocus: false)
        hideCard()
        releaseListKeys()
        if composerShown, !composerLifted { hideComposer(refocus: false) }
        let entries = yoursLayout.entries
        let onNow = layoutIsOwn ? nil : yoursLayout.chosen
        let list = LayoutList(rows: entries.map(LayoutList.Row.layout) + [.build],
                              selection: entries.firstIndex { $0.name == onNow } ?? 0, onNow: onNow)
        withAnimation(Motion.reduce ? nil : Motion.standard) { layoutList = list }
        announce("Choose a layout. \(entries.count) in the list. Up and down show each one, Return keeps it, Escape goes back.")
    }

    /// ↑ and ↓: the next row lights, and when it is a layout the window behind shows it.
    func moveLayoutList(_ step: Int) {
        guard let list = layoutList, !list.rows.isEmpty else { return }
        selectLayoutRow(min(max(list.selection + step, 0), list.rows.count - 1))
    }

    /// Lights a row (an arrow, a click): a layout shows in the window behind, not kept yet.
    func selectLayoutRow(_ index: Int) {
        guard let list = layoutList, list.rows.indices.contains(index), index != list.selection else { return }
        layoutList?.selection = index
        switch list.rows[index] {
        case .layout(let entry):
            previewLayout(entry.name)
            announce(entry.name == list.onNow ? "\(entry.title), \(entry.by), on now"
                     : "Showing \(entry.title), \(entry.by), not kept yet")
        case .build:
            endLayoutPreview()
            announce("Build your own layout")
        }
    }

    /// Return, or a click on the lit row: its layout is kept, or the request box opens for a new one.
    func keepLayoutList() {
        guard let list = layoutList, list.rows.indices.contains(list.selection) else { return }
        let row = list.rows[list.selection]
        withAnimation(Motion.reduce ? nil : Motion.standard) { layoutList = nil }
        switch row {
        case .layout(let entry):
            if entry.name == list.onNow {
                endLayoutPreview()
            } else {
                takeLayout(entry)
            }
            focusTerminal()
        case .build:
            endLayoutPreview()
            openAsk(.new, anchor: nil)
        }
    }

    /// Esc, a click outside: the layout that was on shows again.
    func closeLayoutList(refocus: Bool = true) {
        guard layoutList != nil else { return }
        withAnimation(Motion.reduce ? nil : Motion.standard) { layoutList = nil }
        endLayoutPreview()
        if refocus { focusTerminal() }
    }

    /// Uses a layout of the list. One from someone else that was never kept asks first, once, with Coral's own card
    /// (Figma Z3); any other is in use at once.
    /// `byName`: asked for by a named action (the command line, an agent), not by the person's own click or key in
    /// this window. The card then comes with "Not now" ringed, so a Return or a Space on its way to the terminal
    /// never says yes. `madeHereToo`: Settings, where only a drawing was looked at: a layout made here and rewritten
    /// since it was kept asks too, as on a way back.
    func takeLayout(_ entry: LayoutEntry, byName: Bool = false, madeHereToo: Bool = false) {
        // As the list says it now: the row may be older than the file (an author added while the list was open).
        guard let name = entry.name, let now = yoursLayout.entries.first(where: { $0.name == name }) else {
            useLayout(entry.name)
            return
        }
        guard let asked = yoursLayout.asking(name, madeHereToo: madeHereToo) else {
            useLayout(name)
            return
        }
        endLayoutPreview()
        askLayout(LayoutAsk(entry: asked.entry, layout: asked.layout, source: .list(name), focus: byName ? .notNow : .use))
    }


    // MARK: A layout from someone else (Figma Z3)

    /// The ask before a layout from someone else is used for the first time: Coral's own card, once a layout.
    struct LayoutAsk: Equatable {
        enum Source: Equatable {
            /// One already in the layouts folder, by its file's name.
            case list(String)
            /// A file from outside (Settings, the menu bar): where it is, for "Show the file". What is copied in is
            /// `layout` as Coral read it, never the file's own bytes.
            case file(URL)
            #if MAKE_IT_YOURS
            /// A layout of a herdr share (P8.8, Figma D17.2a): copied in as Coral read and translated it, like `.file`,
            /// with what it places that isn't here listed and, for each with its recipe, Build it.
            case herdr(HerdrLayoutSource)
            #endif
        }

        enum Choice: Int, CaseIterable, Sendable { case notNow, use }

        var entry: LayoutEntry
        var layout: CoralLayout
        var source: Source
        /// The button with the keyboard ring; ↵ presses it.
        var focus: Choice = .use
        /// How many font files using it would load (L7): counted once, as the card comes up, and said on it.
        var fontFiles = 0
        /// Those font files by a hash of their bytes as the card came up (read off the main actor: nil for the
        /// moment that takes): what Use it says yes to. Files swapped before the answer are asked about again.
        var fonts: [String: String]?
        /// A herdr file translated on the way in (P8.8, `HerdrLayout`): what of the author's Coral won't show, and
        /// Coral's own pieces it put in, in plain words for the card. Empty for a file already Coral's.
        var setAside: [String] = []
        var added: [String] = []

        /// The views it places, by their folders' names, in the order they read. The one it draws on every side of
        /// a tab (L8) is one of them.
        var views: [String] {
            var seen: Set<String> = []
            return layout.viewsWithHeader.map(\.part).filter { seen.insert($0).inserted }
        }
    }

    /// Set aside while a herdr layout's Build it shows its recipe card (P8.8), then asked again.
    var layoutAsk: LayoutAsk?
    /// Use it answers only once the card has armed (`CardArm`), whatever brought it up.
    let layoutArm = CardArm()
    /// The keyboard's stop on the card besides Not now and Use it: "file" (Show the file) or `buildAllStop` (NOT HERE
    /// YET's one build button). Nil: the ring is on `layoutAsk.focus`.
    var layoutAskStop: String?
    static let buildAllStop = "buildAll"

    func askLayout(_ ask: LayoutAsk) {
        guard partsAvailable() else { return }
        closeLayoutList(refocus: false)
        endPick()
        closeAsk(refocus: false)
        closeOverlays(refocus: false)
        layoutAsk = countingFonts(ask)
        layoutAskStop = nil
        // Asked from Settings: the window comes in front so the card isn't hidden behind it.
        WorkspaceWindowController.all.first { $0.ui === self }?.bringForwardForCard()
        // Up again (a herdr card after Build it): armed from zero, and only in the key window.
        layoutArm.inKeyWindow = WorkspaceWindowController.all.first { $0.ui === self }?.window.isKeyWindow ?? true
        layoutArm.rearm()
        // A herdr layout whose mods the share can run: the ring starts on Run, the card's main button.
        if let ask = layoutAsk, LayoutAskSheet.runTitle(ask) != nil { layoutAskStop = Self.buildAllStop }
    }

    /// The ask with the font files its layout would load counted (L7): the folder's `fonts/` and its views' own, only
    /// for a look that names a font, each by a hash of its bytes so Use it is a yes to these files. Read for the hash
    /// only: nothing is loaded before the yes.
    private func countingFonts(_ ask: LayoutAsk) -> LayoutAsk {
        var ask = ask
        ask.fontFiles = yoursLayout.fontFileCount(for: ask.layout)
        ask.fonts = yoursLayout.cachedFontHashes(for: ask.layout)
        fontsReading?.cancel()
        if ask.fonts == nil {
            let layout = ask.layout
            fontsReading = Task { [weak self] in
                guard let fonts = await self?.yoursLayout.readFontHashes(for: layout), !Task.isCancelled,
                      let self, self.layoutAsk?.layout == layout, self.layoutAsk?.fonts == nil else { return }
                self.layoutAsk?.fonts = fonts
            }
        }
        return ask
    }

    /// The font files of the card that shows, being read for their hashes.
    @ObservationIgnored private var fontsReading: Task<Void, Never>?

    func moveLayoutAskFocus(_ step: Int) {
        guard let ask = layoutAsk else { return }
        let stops = layoutAskStops(ask)
        let now = layoutAskStop ?? (ask.focus == .use ? "use" : "notNow")
        let index = stops.firstIndex(of: now) ?? 0
        let next = stops[(index + step + stops.count) % stops.count]
        withAnimation(Motion.hover) {
            switch next {
            case "notNow": layoutAsk?.focus = .notNow; layoutAskStop = nil
            case "use": layoutAsk?.focus = .use; layoutAskStop = nil
            default: layoutAskStop = next
            }
        }
    }

    /// Where Tab goes on the layout card, in reading order: NOT HERE YET's build button when it shows, Show the file,
    /// Not now, Use it.
    func layoutAskStops(_ ask: LayoutAsk) -> [String] {
        var stops: [String] = []
        #if MAKE_IT_YOURS
        // Run is the footer's last button, after Use without them; Build sits in NOT HERE YET, before Show the file.
        if case .herdr(let source) = ask.source {
            if source.runCount(ask.views) > 0 { return ["file", "notNow", "use", Self.buildAllStop] }
            if !HerdrBringIn.buildable(source.missing(ask.views), building: source.building).isEmpty { stops.append(Self.buildAllStop) }
        }
        #endif
        return stops + ["file", "notNow", "use"]
    }

    /// A key on the layout card (L9, Figma Z3). Esc is Not now. ↵ presses what has the ring: Use it only once the card
    /// has armed, never on a held key's repeat; Space presses nothing. Tab and the arrows move the ring. Any other key
    /// starts the wait over. True when the card used it.
    @discardableResult
    func layoutAskKey(_ keyCode: UInt16, isRepeat: Bool, shift: Bool) -> Bool {
        guard let ask = layoutAsk else { return false }
        switch keyCode {
        case 53:
            answerLayoutAsk(use: false)
        case 36, 76:
            guard !isRepeat else { return true }
            switch layoutAskStop {
            case "file"?:
                LayoutAskSheet.showFile(ask, in: yoursLayout.folder)
            case Self.buildAllStop?:
                #if MAKE_IT_YOURS
                if case .herdr(let source) = ask.source, source.runCount(ask.views) > 0 {
                    // Run is the card's main button, where the ring starts: ↵ waits for the card to arm, as Use it does.
                    if layoutArm.canPress { runAllFromLayoutAsk() } else { layoutArm.rearm() }
                } else {
                    buildAllFromLayoutAsk()
                }
                #endif
            default:
                if ask.focus == .notNow {
                    answerLayoutAsk(use: false)
                } else if layoutArm.canPress {
                    answerLayoutAsk(use: true)
                } else {
                    layoutArm.rearm()
                }
            }
        case 48: moveLayoutAskFocus(shift ? -1 : 1)
        case 123: moveLayoutAskFocus(-1)
        case 124: moveLayoutAskFocus(1)
        default:
            layoutArm.rearm()
            return false
        }
        return true
    }

    /// The card's Use it, clicked: only once armed; a click before starts the wait over.
    func pressLayoutUse() {
        guard layoutAsk != nil else { return }
        if layoutArm.canPress { answerLayoutAsk(use: true) } else { layoutArm.rearm() }
    }

    /// "Not now" (Esc, a click outside) or "Use it": the layout is in use, with Undo in the toast. One from a file
    /// is copied into the folder first, as Coral read it; its Undo takes it out again.
    func answerLayoutAsk(use: Bool) {
        guard let ask = layoutAsk else { return }
        layoutAsk = nil
        defer { focusTerminal() }
        // A step's way back asked (`goBack`): Not now leaves the step where it was.
        let back = backAsk.flatMap { back in ask.source == .list(back.name) ? back : nil }
        backAsk = nil
        guard use else { return }
        switch ask.source {
        case .list(let name):
            // The card showed the layout as it was read then. A file saved since is another layout: it is asked
            // about as it is now, never used on a yes given to the one before.
            guard let now = yoursLayout.layout(named: name) else {
                showToast(Toast(text: Self.layoutGone))
                return
            }
            // Still being read as the card was answered: what is there now is what it showed.
            let fonts = yoursLayout.fontHashes(for: now)
            guard now == ask.layout, fonts == (ask.fonts ?? fonts) else {
                let fontsOnly = now == ask.layout
                layoutAsk = countingFonts(LayoutAsk(entry: yoursLayout.entries.first { $0.name == name } ?? ask.entry, layout: now,
                                                    source: ask.source, focus: ask.focus))
                backAsk = back
                return sayAskedAgain(fontsOnly: fontsOnly)
            }
            if let back { return finishBack(back, fonts: fonts) }
            useLayout(name, fonts: fonts)
        default:
            // A file from outside, or a herdr share's layout (P8.8).
            // The fonts it would load are the folder's: swapped while the card was open, they are asked about again.
            let fonts = yoursLayout.fontHashes(for: ask.layout)
            guard fonts == (ask.fonts ?? fonts) else {
                layoutAsk = countingFonts(LayoutAsk(entry: ask.entry, layout: ask.layout, source: ask.source, focus: ask.focus,
                                                    setAside: ask.setAside, added: ask.added))
                return sayAskedAgain(fontsOnly: true)
            }
            let before = layoutAsFiled
            let clicks = layoutClicks
            let made: String
            do {
                made = try yoursLayout.add(ask.layout, fonts: fonts)
            } catch {
                showToast(Toast(text: Self.words(error, doing: "added")))
                return
            }
            #if MAKE_IT_YOURS
            // Where its mods can be fetched from later: an empty place's Get it reads the share again (`getMissing`).
            if case .herdr(let source) = ask.source { rememberLayoutSource(source, as: made) }
            #endif
            setLayout(yoursLayout.shown, keepingSteps: true)
            showChange(Self.switchedWords(ask, name: yoursLayout.chosenEntry.named)) { [weak self] in
                guard let self, self.putLayoutBack(before, made: made, fade: true) else { return false }
                self.setLayout(self.yoursLayout.shown, keepingSteps: true, clicks: clicks)
                return true
            }
        }
    }

    #if MAKE_IT_YOURS
    static let layoutSourcesKey = "CoralTerminalLayoutSources"

    /// The share a herdr layout was brought in from, by the layout's name in the folder: a GitHub link or a folder.
    private func rememberLayoutSource(_ source: HerdrLayoutSource, as name: String) {
        // From a folder, the folder itself (its mods are beside the layout), not the layout's file inside it.
        var local = source.local
        if case .folder = source.read.origin {
            for _ in source.path.split(separator: "/") { local?.deleteLastPathComponent() }
        }
        guard let link = HerdrBringIn.link(source.read.origin, local: local) else { return }
        var all = defaults.dictionary(forKey: Self.layoutSourcesKey) as? [String: String] ?? [:]
        all[name] = link
        defaults.set(all, forKey: Self.layoutSourcesKey)
    }

    /// Where the layout in use came from, when it was brought in from a herdr share; nil otherwise.
    var layoutSourceLink: String? {
        (defaults.dictionary(forKey: Self.layoutSourcesKey) as? [String: String])?[layoutAsFiled.name]
    }

    /// An empty place's Get it: Import reads the layout's share again, straight to its card, where Run fetches the
    /// mods it needs. Import empty when Coral doesn't know where it came from.
    func getMissing() {
        let link = layoutSourceLink
        guard openHerdr(link: link), link != nil else { return }
        herdrAsk?.next()
    }
    #endif

    /// "Switched to Crew", and for a herdr layout what it places that isn't here (D17.5).
    static func switchedWords(_ ask: LayoutAsk, name: String) -> String {
        #if MAKE_IT_YOURS
        if case .herdr(let source) = ask.source { return HerdrBringIn.switched(name, missing: source.missing(ask.views).count) }
        #endif
        return "Switched to \(name)"
    }

    /// The card came back up because what it showed changed under it: the layout's file, or only the font files it
    /// would load.
    private func sayAskedAgain(fontsOnly: Bool) {
        let what = fontsOnly ? "The layout's font files" : "The layout's file"
        announce("\(what) changed. Here it is as it is now.")
        showToast(Toast(text: "\(what) changed while you looked. Here it is as it is now."))
    }

    /// A layout file picked from outside the folder (Settings, View › Layout): read as any layout file is, and
    /// asked about with the card. One that doesn't load is said, with the reason, and nothing is copied.
    func addLayout(from url: URL) {
        guard partsAvailable() else { return }
        do {
            // A herdr file is translated as it is read: what that changed is said on the card, never done quietly.
            let read = try yoursLayout.readOutsideNoted(url)
            askLayout(LayoutAsk(entry: LayoutEntry(read.layout, added: true), layout: read.layout, source: .file(url),
                                setAside: read.setAside, added: read.added))
        } catch {
            let why = (error as? YoursLayout.Failure).flatMap { failure -> String? in
                if case .refused(let why) = failure { return why }
                return nil
            }
            showToast(Toast(text: why.map { "That file isn't a layout Coral can use: \($0)." } ?? "That file couldn't be read.",
                            seconds: 10))
        }
    }

    /// `layout.set` (K3+; Figma K3+.5): the layout that shows becomes `text`, a whole layout file, held to every rule a
    /// file is, written to the person's own layout (a copy when Coral's own shows; a mod's over a file of the list sets
    /// that file aside first) and said with Undo. What commands had clicked over the old tree doesn't carry over a new
    /// one; Undo puts it back. A mod's run of sets is one step: its next set while the toast shows merges into it.
    /// Why it wasn't, said in a toast too; nil once it is in use. `mod`: the mod whose press asked, its id and name.
    func setWholeLayout(_ text: String, by mod: (id: String, name: String)?) -> String? {
        endLayoutPreview()
        let current = layoutAsFiled
        let clicks = layoutClicks
        let layout: CoralLayout
        do {
            layout = try CoralLayout.load(Data(text.utf8))
        } catch {
            let why = (error as? CoralLayout.LoadError)?.words ?? "it isn't a layout"
            showToast(Toast(text: "Not changed: \(why)."))
            return why
        }
        // The same mod's set right before, still on the toast: one step, back to before the first.
        let merging = mod.flatMap { mod in changes.last.flatMap { $0.mod == mod.id && $0.kind == "layout.set" && changeToastShows ? $0 : nil } }
        let written: YoursLayout.Written
        do {
            written = try yoursLayout.replace(with: layout, over: current, by: mod?.id, asideFirst: merging == nil)
        } catch {
            showToast(Toast(text: Self.words(error, doing: "changed")))
            if case .refused(let why) = error { return why }
            return "the layout file couldn't be written"
        }
        setLayout(yoursLayout.shown, keepingSteps: true, clicks: LayoutClicks(), fade: false)
        guard layoutAsFiled != current else { return nil }
        var undo: () -> Bool = { [weak self] in
            guard let self, self.putLayoutBack(current, undoing: written) else { return false }
            self.setLayout(self.yoursLayout.shown, keepingSteps: true, clicks: clicks, fade: false)
            return true
        }
        if let merging {
            changes.removeAll { $0.id == merging.id }
            // Back to before the first set of the run, which the first step already knows how to do; this set's
            // copy of Coral's own, if it made one, is the same layout the first step goes back from.
            undo = merging.undo
        }
        showChange(mod.map { "Mod “\($0.name)” changed your layout" } ?? "Layout changed", mod: mod?.id, kind: "layout.set", undo: undo)
        return nil
    }

    /// A copy of the layout that shows, as a layout of its own, in use at once (herdr's `layout.clone`).
    @discardableResult
    func duplicateLayout() -> Bool {
        endLayoutPreview()
        let before = layoutAsFiled
        let clicks = layoutClicks
        let made: String
        do {
            made = try yoursLayout.duplicate(before)
        } catch {
            showToast(Toast(text: Self.words(error, doing: "copied")))
            return false
        }
        // The same window under another name: what commands had changed over it stays.
        setLayout(yoursLayout.shown, keepingSteps: true, clicks: clicks, fade: false)
        showChange("Copied as \(yoursLayout.chosenEntry.title)") { [weak self] in
            guard let self else { return false }
            guard self.putLayoutBack(before, made: made) else { return false }
            self.setLayout(self.yoursLayout.shown, keepingSteps: true, clicks: clicks)
            return true
        }
        return true
    }

    /// The layout the list is showing behind itself and hasn't kept (Z2), by its name in the list (nil inside:
    /// Coral's own). Nil: no preview.
    private(set) var layoutPreview: String??
    /// True while the layout that is drawn is not the one in use and was never kept: its views stay off, their blocks
    /// drawn empty. It goes by what is drawn, not by what was asked for: a layout fades in and out a moment after it
    /// is asked for, and nothing of it may run in between.
    var layoutPreviewHoldsViews: Bool {
        layout.name != layoutAsFiled.name && !yoursLayout.wasUsed(YoursLayout.isOwn(layout.name) ? nil : layout.name)
    }
    /// The layout that was drawn when a preview began: what the window's own state (an open pane, a whole tab, a
    /// closed panel) is measured against once a layout is kept. A preview itself changes none of it.
    @ObservationIgnored private var previewBase: CoralLayout?

    /// Shows the layout called `name` in the window without keeping it: `layout.json` is not written, and nothing
    /// commands changed is forgotten. The views of a layout that was never kept stay off: none of their code draws
    /// before the person says keep.
    func previewLayout(_ name: String?) {
        guard let layout = yoursLayout.layout(named: name) else { return }
        if layoutFile == nil { layoutFile = layoutAsFiled }
        let onNow = layoutAsFiled
        if layout.name == onNow.name {
            // Back on the one in use: as it was, with what commands changed.
            layoutPreview = nil
            showLayout(layoutClicks.applied(to: onNow), preview: true)
            previewBase = nil
            return
        }
        let held = !yoursLayout.wasUsed(name)
        // The stripped layout is held to all a file is, as the whole one was when it was read.
        let shown = held ? layout.withoutListedViews : layout
        guard !held || LayoutClicks.problem(shown, over: shown) == nil else { return }
        if previewBase == nil { previewBase = layoutTarget ?? self.layout }
        layoutPreview = .some(name)
        showLayout(shown, preview: true)
    }

    /// Ends a preview with nothing kept: the layout in use shows again, as it was.
    func endLayoutPreview() {
        guard layoutPreview != nil else { return }
        layoutPreview = nil
        if let file = layoutFile { showLayout(layoutClicks.applied(to: file), preview: true) }
        previewBase = nil
        announce("Back on \(yoursLayout.chosenEntry.named)")
    }

    /// The blocks whose views run (`PartsManager.holdBlocks`): those of the layout that is drawn, but none of a
    /// preview's that was never kept; and those of the layout in use while another is drawn over it (a preview, a
    /// fade), so its views keep their copies and their state until the person comes back to it.
    var heldBlockPlaces: [PartPlace: JSONValue?] {
        // A layout's header (L8) runs as a block's copy does, one for each side of the canvas.
        func places(_ layout: CoralLayout) -> [PartPlace: JSONValue?] {
            layout.blockPlaces.merging(headerPlaces(of: layout)) { block, _ in block }
                // Its menu's and its notices' copies (L11) too.
                .merging(chromePlaces(of: layout)) { block, _ in block }
        }
        let drawn = layoutPreviewHoldsViews ? [:] : places(layout)
        guard let file = layoutFile, file.name != layout.name else { return drawn }
        return drawn.merging(places(layoutClicks.applied(to: file))) { _, inUse in inUse }
    }

    /// Whether the layout in use lists tabs in its sidebar, where All lives. A preview doesn't say: All is not
    /// turned off for a layout that only shows.
    var listsTabs: Bool { (layoutPreview != nil ? layoutFile ?? layout : layout).sidebar.contains(.tabs) }

    /// The layout as its file says it, under what commands changed since (`layoutClicks`). Nil until one is set.
    @ObservationIgnored private var layoutFile: CoralLayout?
    /// What commands and views' buttons showed, hid and turned over the file (`layout.show`, `hide`, `toggle`,
    /// `select`): kept while the window is open.
    @ObservationIgnored private(set) var layoutClicks = LayoutClicks()

    /// `layout.show`, `hide`, `toggle` and `select` (P4.2 L3, herdr's own): a node of the layout shown or hidden by
    /// its id, or a stack turned to another child. The file is not written. What it would make is held to every rule
    /// a file is, so nothing that always shows can be hidden this way; a refusal is said in a toast. False when
    /// nothing changed.
    @discardableResult
    func changeLayout(_ change: LayoutClicks.Change) -> Bool { changeLayout([change]) }

    /// Brings the open tab's block on screen when the layout shows none (P8.11, decided 2026-11-24: a herdr layout may
    /// keep it in a stack's other face or hidden, and needs you stays on screen to bring it back): the first block of it
    /// in the tree, each stack on the way turned to it and each hidden node on the way shown, as one change.
    func revealCanvas() {
        guard !layout.isLists, layoutPreview == nil, let frames = shownFrames, frames[.canvas] == nil,
              let changes = layout.root.canvasReveal, !changes.isEmpty else { return }
        _ = changeLayout(changes)
    }

    /// Why `changes` would not land as one, in the words a toast says; nil when they would. Changes nothing, follows
    /// nothing, says nothing: a view's list of actions is tried this way before any of it runs.
    func layoutProblem(_ changes: [LayoutClicks.Change]) -> String? {
        guard layoutPreview == nil else { return "the layout in use is behind the list of layouts" }
        let file = layoutFile ?? layoutTarget ?? layout
        var clicks = layoutClicks
        do {
            for change in changes { try clicks.record(change, over: file) }
        } catch {
            return error.words
        }
        let next = clicks.applied(to: file)
        // A mod never takes the open tab off screen (P8.11 security review): it could turn the window to a face of
        // its own drawn as a terminal and take what is typed. The person's own clicks and Coral's commands still may.
        if layout.root.showsCanvas, !next.root.showsCanvas { return "the open tab stays on screen: only you turn it away" }
        return LayoutClicks.problem(next, over: file)
    }

    /// Several changes as one (a view's button with a list of actions, docs/39 section 1.1): each is recorded over
    /// what the ones before it made, the whole is held to every rule once, and it lands at once or not at all.
    @discardableResult
    func changeLayout(_ changes: [LayoutClicks.Change]) -> Bool {
        // A layout that only shows behind the list is not the one in use: nothing of it is changed.
        guard layoutPreview == nil, !changes.isEmpty else { return false }
        followIfLate()
        let file = layoutFile ?? layoutTarget ?? layout
        var clicks = layoutClicks
        do {
            for change in changes { try clicks.record(change, over: file) }
        } catch {
            showToast(Toast(text: "Not changed: \(error.words)."))
            return false
        }
        let next = clicks.applied(to: file)
        if let problem = LayoutClicks.problem(next, over: file) {
            showToast(Toast(text: "Not changed: \(problem)."))
            return false
        }
        layoutFile = file
        layoutClicks = clicks
        keepClicks()
        guard next != (layoutTarget ?? layout) else { return false }
        showLayout(next, inPlace: true)
        return true
    }

    // MARK: Sizes by hand (L4, docs/36 §10.10)

    /// Whether this window keeps what is clicked and dragged over a layout beside the layouts, and reads it back
    /// (`layouts/.state/`). A window says so (`WorkspaceWindowController`); a state made for a test or a render keeps
    /// nothing unless it asks.
    @ObservationIgnored var keepsLayoutClicks = false {
        didSet { if keepsLayoutClicks != oldValue { watchKeptClicks() } }
    }

    /// The file what is clicked over the layout in use is kept by: a layout of the list, or one of Coral's own two.
    /// A Debug sample is no layout of the folder and has none.
    private var keptName: String? {
        guard keepsLayoutClicks, yoursLayout.available() else { return nil }
        let name = layoutAsFiled.name
        return YoursLayout.isOwn(name) || yoursLayout.chosen == name ? name : nil
    }

    /// What was kept for `file`, held to what the file says now. Nothing for a layout with no file of the folder.
    /// Only for Coral's own and for a layout the person kept as its file is now (`YoursLayout.wasUsed`): a file
    /// that came with a `.state` of its own, or took a name that had one, starts as the file says. And what was
    /// kept stands whole or not at all: bytes from the folder are not tried click by click, 32 solves a try.
    private func keptClicks(over file: CoralLayout) -> LayoutClicks {
        guard keepsLayoutClicks, yoursLayout.available(),
              YoursLayout.isOwn(file.name) || (yoursLayout.chosen == file.name && yoursLayout.wasUsed(file.name)),
              let data = PartFiles.layoutState(file.name, in: yoursLayout.folder) else { return LayoutClicks() }
        let kept = LayoutClicks(kept: data, over: file)
        guard kept.isEmpty || LayoutClicks.problem(kept.applied(to: file), over: file) == nil else {
            PartFiles.setLayoutState(nil, name: file.name, in: yoursLayout.folder)
            return LayoutClicks()
        }
        return kept
    }

    /// Keeps what is clicked over the layout in use, or takes away what was kept once nothing is. One file a
    /// layout, for every window: the other windows on the same layout are told and take what was kept
    /// (`followKeptClicks`), so no window's later drag writes over this one with an older set.
    private func keepClicks() {
        guard layoutPreview == nil, let name = keptName else { return }
        PartFiles.setLayoutState(layoutClicks.kept, name: name, in: yoursLayout.folder)
        NotificationCenter.default.post(name: Self.clicksKept, object: self, userInfo: ["name": name, "folder": yoursLayout.folder.url])
    }

    /// Posted by the window that kept a layout's clicks, with the layout's name and its folder.
    private static let clicksKept = Notification.Name("CoralTerminal.layoutClicksKept")
    @ObservationIgnored nonisolated(unsafe) private var clicksObserver: NSObjectProtocol?

    deinit {
        if let clicksObserver { NotificationCenter.default.removeObserver(clicksObserver) }
    }

    private func watchKeptClicks() {
        if let clicksObserver { NotificationCenter.default.removeObserver(clicksObserver) }
        clicksObserver = nil
        guard keepsLayoutClicks else { return }
        clicksObserver = NotificationCenter.default.addObserver(forName: Self.clicksKept, object: nil, queue: nil) { [weak self] note in
            let name = note.userInfo?["name"] as? String, folder = note.userInfo?["folder"] as? URL
            let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
            // Posted on the main thread, by a window's own state.
            MainActor.assumeIsolated {
                guard let self, sender != ObjectIdentifier(self), let name, folder == self.yoursLayout.folder.url else { return }
                self.followKeptClicks(name)
            }
        }
    }

    /// Whether another window kept this layout's clicks while this one could not take them.
    @ObservationIgnored private var followsLate = false

    /// Takes what another window kept in the meantime, before this one changes anything of its own.
    private func followIfLate() {
        guard followsLate, let name = keptName else { return }
        followKeptClicks(name)
    }

    /// Another window kept the clicks of the layout this one is on: this one shows them too. Nothing is written.
    private func followKeptClicks(_ name: String) {
        guard keptName == name else { return }
        // Behind the list of layouts, or mid-fade: it follows before it next changes or keeps anything.
        guard layoutPreview == nil, layoutTarget == nil else {
            followsLate = true
            return
        }
        followsLate = false
        let file = layoutAsFiled
        var kept = keptClicks(over: file)
        kept.settle(over: file)
        guard kept != layoutClicks else { return }
        layoutFile = file
        layoutClicks = kept
        dragLimit = nil
        showLayout(kept.applied(to: file), inPlace: true)
    }

    /// What was clicked and dragged over the layout the window opens with, put back (a window's start).
    func restoreLayoutClicks() {
        let file = layoutAsFiled
        let read = keptClicks(over: file)
        var kept = read
        kept.settle(over: file)
        // What the file has overtaken is not read again by the next window.
        if kept != read, let name = keptName { PartFiles.setLayoutState(kept.kept, name: name, in: yoursLayout.folder) }
        guard !kept.isEmpty else { return }
        // Before the first frame: nothing moves into place.
        layoutFile = file
        layoutClicks = kept
        layout = kept.applied(to: file)
    }

    /// Whether the lines between the layout's pieces drag: in a build that places views, and never in a layout that
    /// only shows behind the list.
    var layoutLinesDrag: Bool { yoursLayout.available() && layoutPreview == nil }

    /// A line of the layout dragged `delta` points from where it was as the drag began (`handle`, with the two
    /// lengths it had then). The file is not written: the sizes lie over it as a command's change does, and are kept
    /// beside the layouts as the drag ends (`endLayoutDrag`). Where the window can't show the result (the canvas too
    /// narrow for a prompt, the bar squeezed) the line is not moved: it stays at the last place it could be.
    /// `window`: the window's size now. A side gives way in a window too narrow for it (`LayoutFrames`). A drag is
    /// made from what the window shows: in a window where the sides give way, each side's kept width first becomes
    /// the width that shows, and then no drag makes a side wider than this window shows whole. So the line stops
    /// there, and what is kept is always where the lines are.
    func dragLayoutLine(_ handle: LayoutFrames.Handle, by delta: CGFloat, measures: LayoutFrames.Measures, window: CGSize? = nil) {
        guard layoutLinesDrag, layoutTarget == nil else { return }
        followIfLate()
        let file = layoutAsFiled
        var base = layoutClicks
        var shown = base.applied(to: file)
        if let window, !LayoutFrames.showsWhole(shown.root, in: window, measures: measures) {
            // Not for a press that moved nothing: a wish for a wider window is kept until a line is really dragged.
            guard abs(delta) >= 1 || dragMoved else { return }
            base.resize(LayoutFrames(shown.root, size: window, measures: measures).wishes, over: file)
            shown = base.applied(to: file)
        }
        // What the line dragged `points` from its start would make, when the window can show it, whole.
        func made(_ points: CGFloat) -> (clicks: LayoutClicks, layout: CoralLayout)? {
            guard let changes = LayoutResize.sizes(shown.root, handle: handle, by: points, measures: measures) else { return nil }
            var clicks = base
            clicks.resize(changes, over: file)
            let next = clicks.applied(to: file)
            guard LayoutClicks.problem(next, over: file) == nil else { return nil }
            if let window, !LayoutFrames.showsWhole(next.root, in: window, measures: measures) { return nil }
            return (clicks, next)
        }
        // A pointer that keeps going past the limit this drag already found asks for nothing new.
        let limit = dragLimit.flatMap { $0.line == handle && $0.forward == (delta > 0) ? $0.points : nil }
        if let limit, abs(delta) >= limit {
            guard let (clicks, next) = made(delta < 0 ? -limit : limit), next != layout else { return }
            return take(clicks, next, over: file)
        }
        var result = made(delta)
        if result == nil, delta.isFinite, abs(delta) >= 1 {
            // Past where the window can show it: the furthest whole point on the way there that it can, so the line
            // stops at the limit and not at the last place the pointer happened to report.
            var near: CGFloat = 0, far = min(abs(delta).rounded(.down), limit ?? 10_000)
            while far - near > 1 {
                let middle = ((near + far) / 2).rounded(.down)
                if made(delta < 0 ? -middle : middle) != nil { near = middle } else { far = middle }
            }
            dragLimit = (handle, delta > 0, near)
            // At a limit of nothing the line goes back to where the drag began, wherever it was dragged since.
            result = made(delta < 0 ? -near : near)
        }
        guard let (clicks, next) = result, next != layout else { return }
        take(clicks, next, over: file)
    }

    /// How far the line being dragged can go one way before the window can't show the result, in whole points from
    /// where the drag began: found once, and good while that drag lasts.
    @ObservationIgnored private var dragLimit: (line: LayoutFrames.Handle, forward: Bool, points: CGFloat)?

    private func take(_ clicks: LayoutClicks, _ next: CoralLayout, over file: CoralLayout) {
        layoutFile = file
        layoutClicks = clicks
        dragMoved = true
        // The line follows the pointer: nothing eases behind it.
        var jump = Transaction()
        jump.disablesAnimations = true
        withTransaction(jump) { layout = next }
    }

    /// The drag ended: where the line was left is kept. One that moved nothing keeps nothing.
    func endLayoutDrag() {
        dragLimit = nil
        guard dragMoved else { return }
        dragMoved = false
        keepClicks()
    }

    /// Whether the drag under way has moved its line.
    @ObservationIgnored private var dragMoved = false

    /// A line moved by an arrow key or by VoiceOver: one step, kept at once.
    func nudgeLayoutLine(_ handle: LayoutFrames.Handle, by delta: CGFloat, measures: LayoutFrames.Measures, window: CGSize? = nil) {
        dragLayoutLine(handle, by: delta, measures: measures, window: window)
        endLayoutDrag()
    }

    /// A double-click on a line: the two beside it are the sizes the file says again.
    func resetLayoutLine(_ handle: LayoutFrames.Handle) {
        guard layoutLinesDrag, layoutTarget == nil else { return }
        followIfLate()
        let file = layoutAsFiled
        var clicks = layoutClicks
        clicks.forgetSizes(at: [handle.path + [handle.before], handle.path + [handle.after]], over: file)
        let next = clicks.applied(to: file)
        guard clicks != layoutClicks, LayoutClicks.problem(next, over: file) == nil else { return }
        layoutFile = file
        layoutClicks = clicks
        keepClicks()
        withAnimation(Motion.reduce ? nil : Motion.standard) { layout = next }
    }

    #if DEBUG
    /// Render hook (`-SampleLineDrag`): the layout's lines as the window last drew them, with its measures.
    @ObservationIgnored var sampleLines: (handles: [LayoutFrames.Handle], measures: LayoutFrames.Measures, window: CGSize)?

    /// Drags the `index`th line `points` and lets go, as a person's drag does: the same calls, with no pointer.
    func sampleDragLine(_ index: Int, by points: CGFloat) {
        guard let lines = sampleLines, lines.handles.indices.contains(index) else {
            NSLog("Coral Terminal: -SampleLineDrag found no line %d", index)
            return
        }
        dragLayoutLine(lines.handles[index], by: points, measures: lines.measures, window: lines.window)
        endLayoutDrag()
    }
    #endif

    /// The width the sidebar's column and the inspector's were given in the window an `api: 1` file means (a line
    /// dragged, or a file: L4), else Coral's own. What they wish for: a narrow window shows less (`LayoutFrames`).
    var sidebarWidth: CGFloat { layout.root.sideWidth(of: .sidebar) ?? Sidebar.width }
    var inspectorWidth: CGFloat { layout.root.sideWidth(of: .inspector) ?? WorkspaceView.inspectorWidth }

    /// `inPlace`: a command's change to the layout that shows. Under Reduce Motion it lands at once, with no fade
    /// of the whole window for one block shown or hidden.
    /// `fade`: another layout altogether, which fades in. `preview`: shown behind the list of layouts (Z2), which
    /// stays open with the keyboard; under Reduce Motion it lands at once, a cut.
    private func showLayout(_ new: CoralLayout, inPlace: Bool = false, fade: Bool = false, preview: Bool = false) {
        guard new != (layoutTarget ?? layout) else {
            // The layout a preview already drew (or is fading to) is in use now: what it no longer places lets go.
            layoutTargetIsPreview = preview
            if !preview, layoutTarget == nil, let base = previewBase {
                previewBase = nil
                yoursFollowLayout(from: base)
            }
            return
        }
        layoutTargetIsPreview = preview
        if !preview {
            closeOverlays(refocus: false)
            hideCard()
            releaseListKeys()
        }
        // A view held mid-drag while the file changed under it (an agent's edit, a save): what it was picked up by may
        // be gone and its places have moved, so it goes back. Seen 2026-11-12: the drag stayed up with the old places lit.
        // Ended as Esc ends one: the gesture may go on under the pointer, and nothing more comes of it.
        if yoursDrag != nil {
            yoursDragCancelled = true
            yoursDragCancelledStart = yoursDragStart
            withAnimation(Motion.standard) { yoursDrag = nil }
            announce("Put back")
        }
        // Between the window an `api: 1` file means and any other tree, every piece is held another way (stacks, or
        // frames): nothing can slide from one to the other, so the window fades out and back in, as under Reduce Motion.
        // A switch that lands while a fade is under way joins it, so the last one asked for is the one that lands.
        let reduceMotion = Motion.reduce
        let cut = reduceMotion && preview && layoutTarget == nil
        guard !cut, (reduceMotion && !inPlace) || fade || preview || layoutTarget != nil || new.isLists != layout.isLists else {
            let before = layout
            withAnimation(reduceMotion ? nil : Motion.standard) {
                layout = new
                landed(from: before)
            }
            return
        }
        // A second switch inside the fade replaces the first: the last one asked for is the one that lands.
        let starting = layoutTarget == nil
        layoutTarget = new
        guard starting else { return }
        // The swap and the fade back in run from the fade out's own end, in SwiftUI's drawing pass: a timed task's
        // fade back in was never drawn (seen 2026-12-14 on macOS 27.2, the window left blank).
        withAnimation(.easeOut(duration: 0.12), completionCriteria: .logicallyComplete) {
            layoutOpacity = 0
        } completion: { [weak self] in
            self?.landFade()
        }
        // Should the fade out's end never come (a window closing under it), the layout lands all the same: the window
        // is never left faded out.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.landFade()
        }
    }

    /// The end of a fade (`showLayout`): the layout it was going to lands, and the window fades back in. Nothing when
    /// it has landed already.
    private func landFade() {
        guard let target = layoutTarget else { return }
        layoutTarget = nil
        var jump = Transaction()
        jump.disablesAnimations = true
        let before = layout
        withTransaction(jump) {
            layout = target
            landed(from: before)
        }
        withAnimation(.easeOut(duration: 0.18)) { layoutOpacity = 1 }
    }

    /// A layout was just drawn. One in use: what it no longer places lets go of the canvas, the bar and the panes,
    /// measured from the layout that was drawn before any preview. One that only shows behind the list changes
    /// nothing of the window's own: Esc must find every pane, tab and panel where it was.
    private func landed(from before: CoralLayout) {
        guard !layoutTargetIsPreview else { return }
        yoursFollowLayout(from: previewBase ?? before)
        previewBase = nil
    }

    /// The layout a Reduce Motion swap lands on once the window has faded out.
    @ObservationIgnored private var layoutTarget: CoralLayout?
    /// Whether the layout asked for last (drawn, or on its way in) is a preview's.
    @ObservationIgnored private var layoutTargetIsPreview = false

    // MARK: Tab strip (T2.8)

    /// Where the bar's items sit when the layout places them as blocks of their own (L5), in window points: pick
    /// mode's click catcher leaves them their clicks.
    var pieceRects: [CGRect] = []
    /// Whether a tab's name is on screen to be edited: in the sidebar's tab list, or on a strip of tabs that is drawn.
    var showsTabNames: Bool {
        (layout.columns.contains(.sidebar) && layout.sidebar.contains(.tabs)) || !stripFrame.isEmpty
    }
    /// The strip's tabs that are scrolled out of sight, in strip order: "N more" lists them.
    var stripHidden: [String] = []
    /// The tab strip in window points, as last laid out: a click there keeps the tab list's keys.
    @ObservationIgnored var stripFrame: CGRect = .zero
    /// The strip's scroll area in window points: right-clicks there find its tabs (`row(at:)`).
    @ObservationIgnored var stripRowsViewport: CGRect = .zero
    /// The sidebar's column in window points, as last laid out: a click there keeps its lists' keys.
    @ObservationIgnored var sidebarFrame: CGRect = .zero

    /// `chats`: where Chat faces read sessions (tests and renders pass one over a temp folder). `defaults`:
    /// where the panel choices and the yes to Connections are kept (tests pass their own, so they never touch
    /// the app's). `connections`: the checks; nil shares the app's one store when `defaults` is the app's (a yes
    /// and a check count for every window), else makes one on these defaults.
    /// `layout`: checked already (`CoralLayout.check()`). `images`: nil shares the app's store on the app's defaults,
    /// else makes one over a temp folder of its own.
    init(chats: ChatStore = ChatStore(), defaults: UserDefaults = .standard, connections: ConnectionsStore? = nil,
         layout: CoralLayout = .coral, images: PastedImageStore? = nil) {
        self.chats = chats
        self.images = images ?? (defaults === UserDefaults.standard ? .app : PastedImageStore(
            folder: FileManager.default.temporaryDirectory.appendingPathComponent("CoralImages-\(UUID().uuidString)")))
        self.layout = layout
        self.defaults = defaults
        if let connections {
            self.connections = connections
        } else if defaults === UserDefaults.standard {
            self.connections = ConnectionsStore.app
        } else {
            self.connections = ConnectionsStore(source: ConnectionsStore.defaultSource(), defaults: defaults)
        }
        let sidebarHidden = defaults.bool(forKey: Self.sidebarKey)
        let inspectorHidden = defaults.bool(forKey: Self.inspectorKey)
        self.sidebarHidden = sidebarHidden
        self.inspectorHidden = inspectorHidden
        sidebarWide = !sidebarHidden
        sidebarShown = !sidebarHidden
        inspector = Panel(!inspectorHidden)
        // A test's window keeps its saved trees in memory, never in the app's file.
        changesFeed = ChangesFeed(snapshots: defaults === UserDefaults.standard ? .shared : ChangesSnapshots(fileURL: nil))
        loadYours()
        changesFeed.onRead = { [weak self] tab, read in self?.changesRead(tab, read) }
    }

    var inspectorShown: Bool { !inspectorHidden && !inspectorAutoHidden && !inspectorHiddenForChanges }

    // MARK: Title row

    /// Full screen hides the traffic lights, so the top bar drops their slot and its sidebar toggle moves left.
    private(set) var fullScreen = false

    func setFullScreen(_ on: Bool) {
        guard fullScreen != on else { return }
        if Motion.reduce {
            fullScreen = on
        } else {
            withAnimation(Motion.standard) { fullScreen = on }
        }
    }

    /// ⌘0. Tabs on top have no sidebar: the bar's sidebar button lists the projects instead, starting on the
    /// open one (`projectRow`).
    /// `switchRow`: the open project's row in the tab strip's own list (L5), for a look that draws its own bar with
    /// neither the sidebar's button nor the strip's project chip: ⌘0 then opens that list on it.
    func toggleSidebar(projectRow: Int = 0, switchRow: Int = 0) {
        guard layout.columns.contains(.sidebar) else {
            if layout.isLists || topMenuAnchors[.projects] != nil {
                toggleTopMenu(.projects, selection: projectRow)
            } else if topMenuAnchors[.switcher] != nil {
                toggleTopMenu(.switcher, selection: projectRow)
            } else {
                toggleTopMenu(.switchList, selection: switchRow)
            }
            return
        }
        peekingSidebar = false
        sidebarFoldedForChanges = false
        setSidebar(hidden: !sidebarHidden, remember: true)
    }

    /// ⌥⌘0. Showing it on a narrow window holds until the window gets narrower or the user hides it.
    func toggleInspector() {
        // Stepped aside for the changes: ⌥⌘0 brings it back beside them, and it stays when they close.
        if inspectorHiddenForChanges {
            inspectorHiddenForChanges = false
            applyInspector()
            return
        }
        if inspectorShown {
            inspectorHidden = true
        } else {
            inspectorHidden = false
            if inspectorAutoHidden {
                inspectorAutoHidden = false
                narrowShowWidth = windowWidth
            }
        }
        defaults.set(inspectorHidden, forKey: Self.inspectorKey)
        applyInspector()
    }

    /// ⌃⌘0: hide both; with both already hidden, show both.
    func toggleFocus() {
        let bothHidden = sidebarHidden && !inspectorShown
        if bothHidden {
            setSidebar(hidden: false, remember: true)
            if !inspectorShown { toggleInspector() }
        } else {
            setSidebar(hidden: true, remember: true)
            if inspectorShown { toggleInspector() }
        }
        peekingSidebar = false
        sidebarFoldedForChanges = false
    }

    func windowWidthChanged(_ width: CGFloat) {
        defer { windowWidth = width }
        let wide = width >= Self.inspectorMinWindowWidth
        if wide {
            narrowShowWidth = nil
            guard inspectorAutoHidden else { return }
            inspectorAutoHidden = false
        } else if let shownAt = narrowShowWidth {
            guard width < shownAt - 0.5 else { return }
            narrowShowWidth = nil
            inspectorAutoHidden = true
        } else {
            guard !inspectorAutoHidden, windowWidth == 0 || windowWidth >= Self.inspectorMinWindowWidth else { return }
            inspectorAutoHidden = true
        }
        applyInspector()
    }

    private func setSidebar(hidden: Bool, remember: Bool) {
        sidebarHidden = hidden
        if remember { defaults.set(hidden, forKey: Self.sidebarKey) }
        hideCard()
        // Its lists can't have the keys while they can't be seen.
        if hidden { releaseListKeys() }
        guard sidebarShown == hidden || sidebarWide == hidden else { return }
        guard Motion.reduce else {
            withAnimation(Motion.standard) {
                sidebarWide = !hidden
                sidebarShown = !hidden
            }
            return
        }
        // Reduce Motion: no sliding. The column takes its new width at once and its content crossfades.
        var jump = Transaction()
        jump.disablesAnimations = true
        withTransaction(jump) { sidebarWide = !hidden }
        withAnimation(.easeOut(duration: 0.18)) { sidebarShown = !hidden }
    }

    private func applyInspector() {
        animate(\.inspector, to: inspectorShown)
    }

    private func animate(_ panel: ReferenceWritableKeyPath<WorkspaceUI, Panel>, to shown: Bool) {
        guard self[keyPath: panel] != Panel(shown) else { return }
        guard Motion.reduce else {
            withAnimation(Motion.standard) { self[keyPath: panel] = Panel(shown) }
            return
        }
        // Reduce Motion: fade, and let the width jump while the panel can't be seen.
        if shown {
            self[keyPath: panel].open = true
            withAnimation(.easeOut(duration: 0.18)) { self[keyPath: panel].opaque = true }
        } else {
            withAnimation(.easeOut(duration: 0.18)) { self[keyPath: panel].opaque = false }
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, !self[keyPath: panel].opaque else { return }
                self[keyPath: panel].open = false
            }
        }
    }

    // MARK: Top bar dropdowns

    /// The top bar's two dropdowns.
    /// The bar's dropdowns, and the tab strip's: the project switcher and "N more" (T2.8). `projects` hangs
    /// from the bar's sidebar button (tabs on top), `switcher` from the strip's project chip.
    /// `yours`: a view of the person's own, open under its chip in the bar (P4.1), by its folder's name.
    /// `switchList`: the open project's tabs and then the projects, from the tab strip drawn as a chip or a square
    /// (L5, Figma Q4). `putAway`: the strip's put-away tabs (Figma PA5).
    enum TopMenu: Hashable {
        case needs, servers, usage, updates, projects, switcher, moreTabs, switchList, putAway
        case yours(String)
    }

    /// The open dropdown, if any.
    private(set) var topMenu: TopMenu?
    /// The highlighted row in the open dropdown (↑ ↓), from 0.
    var topMenuSelection = 0
    /// Each bar button's frame in window points (top-left origin).
    @ObservationIgnored var topMenuAnchors: [TopMenu: CGRect] = [:]
    /// The Servers dropdown shows only the open project's servers.
    var serversThisProjectOnly = false

    /// A bar button: opens its dropdown (first row highlighted, the hover card gone), or closes it when it's
    /// the open one. Another one open switches to this one.
    /// `selection`: the row highlighted first (the project list starts on the open project).
    func toggleTopMenu(_ menu: TopMenu, selection: Int = 0) {
        closePeek()
        if topMenu == menu {
            closeTopMenu()
            return
        }
        if menu == .servers { serversOpened?() }
        closeSearch()
        hideCard()
        releaseListKeys()
        endPick()
        closeAsk(refocus: false)
        withAnimation(Motion.standard) {
            topMenu = menu
            topMenuSelection = selection
        }
    }

    func closeTopMenu() {
        guard topMenu != nil else { return }
        withAnimation(Motion.standard) { topMenu = nil }
    }

    // MARK: Hover card

    /// The card opens after the pointer rests on a row for half a second.
    func rowHover(_ tab: String, _ inside: Bool) {
        if inside {
            hoveredRow = tab
            hideTask?.cancel()
            if hoverCardTabID == tab { return }
            if hoverCardTabID != nil {
                // Moving from row to row while a card is open: follow at once, as menus do.
                showCard(tab)
                return
            }
            showTask?.cancel()
            showTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.hoveredRow == tab, self.menuTabID == nil else { return }
                self.showCard(tab)
            }
        } else if hoveredRow == tab {
            hoveredRow = nil
            showTask?.cancel()
            scheduleHide()
        }
    }

    func cardHover(_ inside: Bool) {
        hoveringCard = inside
        if inside { hideTask?.cancel() } else { scheduleHide() }
    }

    func hideCard() {
        showTask?.cancel()
        hideTask?.cancel()
        hoveringCard = false
        guard hoverCardTabID != nil else { return }
        withAnimation(Motion.hover) { hoverCardTabID = nil }
    }

    /// → on a row with background work (BG-A): its card, at once.
    func showCardFromKeys(_ tab: String) {
        showTask?.cancel()
        hideTask?.cancel()
        showCard(tab)
    }

    private func showCard(_ tab: String) {
        // Read once the pointer rests, not while it sweeps past rows; the words fade in if the read ends after the card.
        stories.refresh(tab)
        withAnimation(Motion.hover) { hoverCardTabID = tab }
    }

    /// Leaving the row and the card closes it a moment later, so crossing the gap between them doesn't.
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.hoveredRow == nil, !self.hoveringCard else { return }
            self.hideCard()
        }
    }
}

/// Frames by id, each kept by the view that wrote it: a view leaving can't clear the frame a new view for the same id
/// has just written (as `setRowFrame(_:_:from:)` does for rows).
struct OwnedFrames {
    private var frames: [String: (owner: UUID, frame: CGRect)] = [:]

    mutating func set(_ id: String, _ frame: CGRect, owner: UUID) { frames[id] = (owner, frame) }

    mutating func clear(_ id: String, owner: UUID) {
        if frames[id]?.owner == owner { frames[id] = nil }
    }

    func id(at point: CGPoint) -> String? { frames.first { $0.value.frame.contains(point) }?.key }
}
