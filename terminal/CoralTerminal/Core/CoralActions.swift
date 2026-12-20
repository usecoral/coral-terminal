import AppKit
import CoralKit
import Foundation
import TerminalKit

// Coral's actions (plan F.2, `docs/36-parts-architecture.md` §6): every window command is a named action with typed
// arguments, and one dispatcher runs them. Keys, menus and buttons call it; later Parts, ⌘K and `coral-terminal do`
// call the same names. The window's views read through `WorkspaceReading` and change things only here.

/// A window command, with its arguments.
enum CoralAction: Hashable, Sendable {
    case tabFocus(String)
    case tabNext
    case tabPrevious
    /// Back and forward through the tabs opened, as a browser's history (⌃⌘← and ⌃⌘→).
    case tabBack
    case tabForward
    /// A new tab after the open one: a Terminal, or an agent when Settings say so (⌘T).
    case tabNew
    /// `tab.new` with what it takes (docs/39 section 3.2): a new tab in `project` (nil: the open one), made the open
    /// project first; a plain Terminal when `terminal`, else as Settings say. A view's is always a Terminal.
    case tabNewIn(project: String?, terminal: Bool)
    /// Closes a tab; a tab in its own worktree asks first.
    case tabClose(String)
    /// Starts renaming a tab in the sidebar.
    case tabRename(String)
    /// `tab.rename` with a name: the tab is called that at once (herdr's `tab.rename`).
    case tabRenameTo(String, name: String)
    /// A tab moved to a place among its group's tabs (or the loose ones), from 0, with the Undo moves have.
    case tabMove(String, index: Int)
    case tabPin(String)
    /// Put away (PA1, herdr's `tab.settle`): the tab named, else the open one, off the list while it keeps running.
    case tabSettle(String?)
    /// Back in the list (herdr's `tab.unsettle`): the tab named; nil, every put-away tab of the list on screen (⌘K).
    case tabUnsettle(String?)
    /// Snooze (AS9): the tab named, else the open one, put away until a time (`.distantFuture`: until woken); nil is
    /// tomorrow at 9:00, as ⌥⌘. snoozes.
    case tabSnooze(String?, until: Date?)
    /// The tab menu's and ⌘K's Custom…: the window asks for the time.
    case tabSnoozeCustom(String)
    /// Back from its snooze now: the tab named; nil, every snoozed tab of the list on screen (⌘K).
    case tabWake(String?)
    /// The tab menu's Keep in the list (AP1): the automatic rules leave the tab alone, or may again.
    case tabKeep(String)
    /// One place up or down the list: the tab named (the tab menu's Move up and Move down, T2.12), else the open one
    /// (⌥⌘↑ / ⌥⌘↓).
    case tabMoveUp(String?)
    case tabMoveDown(String?)
    /// Close other tabs and Close tabs below (to the right on the strip), from the tab menu (T2.12): the window asks
    /// first. The person's own click only: never by name, never from a view.
    case tabCloseOthers(String)
    case tabCloseAfter(String)
    /// Files a tab under a group, or under none. `announce`: where the "Moved to" toast shows.
    case tabFile(String, group: String?, announce: ToastPlace)
    case tabHandOff(String)
    /// Reopen (T4.3): the closed tab with this id, or with none the newest one (in the open project; in All, anywhere).
    case tabReopen(String?)
    /// Running servers (T6.4), by server id (`ServerItem.id`): stop its processes, run its command again, open it in
    /// the browser.
    case serverStop(String)
    case serverStart(String)
    case serverOpen(String)
    /// The server's page in Coral's preview beside its tab (T5.21).
    case serverPreview(String)
    /// A new Terminal beside a tab (nil: the open one), in its folder, as one pair (⌘D, T1.2).
    case splitNew(String?)
    /// Shows the second tab beside the first (Put a tab beside).
    case splitWith(String, String)
    case splitSwap(String)
    /// Both tabs stay open, each a plain tab again.
    case splitSeparate(String)
    /// Show one side of a pair (nil: the open tab's), or both again (⇧⌘↩).
    case splitZoom(String?)
    /// The open pair's left or right side (⌘[ and ⌘]).
    case splitFocusLeft
    case splitFocusRight
    /// A new group holding the tab.
    case groupNew(tab: String, announce: ToastPlace)
    case groupRename(String)
    case groupToggle(String)
    case groupTint(String, GroupTint)
    /// The group's tabs go loose and the group goes (⌘Z puts it back). `announce`: where its toast shows.
    case groupUngroup(String, announce: ToastPlace)
    /// Closes every tab in the group, after asking.
    case groupClose(String)
    /// Groups the loose tabs on `tab`'s branch (T2.6), named `name` or after the branch.
    case groupBranch(tab: String, name: String?, announce: ToastPlace)
    /// Starts renaming a project where it was asked for: in its Projects row (`inList`), else in the sidebar's header
    /// when it is the current project (another one renames in its row).
    case projectRename(String, inList: Bool)
    /// `project.rename` with a name: the project is called that at once.
    case projectRenameTo(String, name: String)
    case projectColor(String, ProjectColor)
    case projectSwitch(String)
    /// The project at a place in the list, from 1 (⌃1 to ⌃9).
    case projectJump(Int)
    /// All (⌃0): the sidebar lists every project's tabs.
    case projectAll
    case projectAdd
    /// `project.add` with a folder (herdr's `space.new` with one): that folder becomes a project and opens. From a
    /// view only after Coral's card, and no yes carries over to it (docs/39 section 3.3).
    case projectAddFolder(String)
    /// The project's ⌃ place (herdr's `space.move`): `index` counts from 0 (⌃1) among the projects Projects lists
    /// (Home is not one), counted without it, with Undo.
    case projectMove(String, index: Int)
    /// Takes the project out of Coral after asking (herdr's `space.close`): its tabs close, its files stay, with Undo.
    case projectRemove(String)
    /// The project's environment variables on the right (Figma EV1): its .env keys and the ones its code needs.
    /// nil: the open project.
    case projectEnv(String?)
    /// The project's saved commands on the right (T2.14, Figma SC2); nil: the open project.
    case projectCommands(String?)
    /// The newest SQL of the open agent's replies in the editor on the right (SQ1). Opens; never runs.
    case sqlOpen
    /// The floating composer over the open tab (⌘N).
    case agentNew
    /// The open agent tab's other face: Chat or Terminal (⌘E).
    case agentFace
    /// The agent a layout's agent block shows (L12; herdr's `agent.focus`), by its tab. The canvas doesn't change.
    case agentFocus(String)
    /// The next or the previous agent of the list in a layout's agent block (herdr's `agent.next`, `agent.prev`).
    case agentNext
    case agentPrevious
    /// The order `agent.next` and `agent.previous` follow in this window (herdr's `setAgentOrder`): these tabs first,
    /// in this order, the others after them as the list has them. Empty: the list's own order again.
    case agentsOrder([String])
    /// A plain Terminal where ⌘T puts one (File › New Terminal).
    case terminalNew
    /// A look at another tab's terminal over the canvas without switching to it (herdr's `terminal.peek`): Coral's
    /// own card, text only, never the keys. Open switches to it; Esc closes it.
    case tabPeek(String)
    /// The open tab's terminal scrolled (herdr's `terminal.scroll`): Coral's view of its history, not the program.
    case terminalScroll(TerminalScroll)
    /// Coral Terminal › Hide (herdr's `app.hide`).
    case appHide
    /// What's new in Coral Terminal, as About's "What's new ↗" opens it (herdr's `app.whats_new`): Coral's own fixed
    /// page in the browser, nothing of a mod's in it.
    case appWhatsNew
    /// The open tab's text a step bigger or smaller, or back to Settings' size (herdr's `app.zoom_in`, `app.zoom_out`,
    /// `app.zoom_reset`; View › Bigger, Smaller, Actual Size, Figma TS1). In Chat, the chat's text.
    case appZoomIn, appZoomOut, appZoomReset
    /// Help › Send Feedback… (herdr's `app.feedback`, Figma FB2): Coral's own sheet, empty. Only the person's Send sends.
    case appFeedback
    /// Help › Rate Coral Terminal… (Figma RV5): Coral's own card at the stars, whatever its schedule says. The person's
    /// own menu or ⌘K only: no mod or script opens it.
    case appRate
    /// The open tab's find bar (herdr's `terminal.search`, Figma FD1), with this text in it, or the text it had.
    case terminalSearch(String?)
    /// What floats over the window put away (herdr's `overlay.close`): Coral's peek (`overlayPeek`) as its Esc does,
    /// and for a mod's view, its own floating panel as its × does. Nil: the view's own panel, else the peek.
    case overlayClose(String?)
    /// A Terminal in Home, in its start folder, from any project (⌥⌘T, T2.11): All opens to show it.
    case terminalHome
    case overview
    /// The window: into the Dock, zoomed, in or out of full screen, closed (closing asks first from a view while an
    /// agent works or needs you).
    case windowMinimize
    case windowZoom
    case windowFullscreen
    case windowClose
    /// Settings, at a page (nil: where it was).
    case settingsOpen(SettingsPage?)
    /// Light, Dark or as the Mac is (Settings › Appearance).
    case lookAppearance(TerminalSettings.ThemeChoice)
    /// The theme every window shows, by its name: one of Coral's own (`coral`, `black`) or a theme file of `themes/`
    /// (Settings › Appearance › Theme).
    case lookTheme(String)
    /// Opens the box over tabs, projects, sessions and actions (⌘K; pressed again, the key closes it).
    case searchOpen
    /// Opens the same box for search only, no actions (⇧⌘F).
    case searchFind
    /// Run a saved command (⇧⌘R, Figma SC1).
    case commandRun
    case sidebarToggle
    case sidebarMode(SidebarMode)
    /// How All lists its tabs: by project, by state, or as one list.
    case sidebarAll(AllSort)
    case inspectorToggle
    /// The inspector's Images with the keyboard on the first one, opening the inspector when it is closed (⇧⌘I,
    /// T5.7). Only while the open tab has pasted images.
    case imagesShow
    /// Screenshot anywhere (T5.21 phase 4): the overlay over every screen. Only the person's own key, menu or ⌘K
    /// starts it: never by name, never from a view.
    case screenshotTake
    case focusToggle
    /// Undoes the last move of a tab or group in the open project.
    case moveUndo
    /// Copies text and says so. From the tab menu only: never by name, so no Part, agent or CLI call can swap what the
    /// user is about to paste.
    case clipboardWrite(String)
    /// Not in this build yet.
    case recipeSave(String)
    /// Pick mode on or off: point at what to change (⇧⌘E, P3.3). Only in a build with Parts.
    case yoursPick
    /// The request box with nothing pointed at: ask for something new (⌘K's "Make it yours…").
    case yoursAsk
    /// Brings a view of the person's own in front of them, wherever the layout places it (P4.1): by its folder's name.
    case yoursShow(String)
    /// "Move to" (P4.1): the view, and the slot's name (`LayoutSlot`), or `yoursOut` to take it out of the window.
    /// Only the person's layout file changes.
    case yoursMove(String, slot: String)
    /// Every floating panel hidden, or back (⌥⌘F, P4.1).
    case yoursFloating
    /// A view of the person's own opened as a whole tab, beside the open tab, or floating (herdr's `mod.open`,
    /// `tab.new {mod}`, `pane.split {mod}`): "Move to" that slot, then shown. Only the person's layout file changes.
    /// `props` (herdr's `openOverlay({ props })`) is what the opened view reads as `props` until the next open; only a
    /// mod's press gives one (`ModWindowActions`).
    case yoursOpen(String, as: LayoutSlot, props: JSONValue? = nil)
    /// A node of the layout shown (`hidden` false), hidden (true) or flipped (nil), by its id in the layout's file
    /// (P4.2 L3; herdr's `layout.show`, `layout.hide`, `layout.toggle`). The file is not written.
    case layoutNode(String, hidden: Bool?)
    /// A stack of the layout turned to one of its children, both by id (`layout.select`).
    case layoutSelect(stack: String, child: String)
    /// A node of the layout given its room along its row or its column, by id (L4; herdr's `layout.resize`): points,
    /// or a share of what the fixed ones leave. The file is not written.
    case layoutResize(String, LayoutSize)
    /// Back to Coral's own layout (`layout.reset`): what commands changed is forgotten and Coral's own is in use
    /// again, with Undo. The layout that was on stays in the list.
    case layoutReset
    /// Back to Coral's tab bar (P4.6 c, D14.4): the person's edited copy of the strip is set aside (never deleted) and
    /// Coral's own draws it again. The strip's own right-click, while an edited copy is in use.
    case tabBarBack
    /// The list of layouts over the window (⌃⇧L, L9; Figma Z2): arrows show each one, Return keeps it.
    case layoutChoose
    /// Uses a layout of the list by its file's name (`layout.use`), `coral` for Coral's own, with Undo.
    case layoutUse(String)
    /// The layout that shows, as this whole file instead (herdr's `layout.set`): held to every rule a layout file is,
    /// written to the person's own layout (a copy when Coral's own shows, never Coral's file), with Undo.
    case layoutSet(String)
    /// A copy of the layout that shows, as a layout of its own, in use at once (herdr's `layout.clone`).
    case layoutClone
    /// A layout file picked from anywhere on disk (`layout.add`): a file panel, then Coral's card asks before
    /// anything is copied (Figma Z3).
    case layoutAdd
    /// Bring in from herdr (P8.8, `mods.bring`): Coral's sheet, its field filled with `link` when one is given. Nothing
    /// is fetched before the person's Next.
    case herdrBring(String?)
    /// The History panel over the window (V1.2, Figma H2): every change to the person's Coral, kept.
    case historyOpen

    /// herdr's id for its peek overlay: the one `overlay.close` names besides a view's own panel.
    static let overlayPeek = "terminal-peek"

    /// The page About's "What's new ↗" opens (`app.whats_new`).
    static let whatsNewPage = "https://usecoral.app/log"
    /// The gallery on Coral's site (P8.3), opened on a kind's tab.
    static let galleryLayouts = "https://usecoral.app/gallery#layouts"
    static let galleryThemes = "https://usecoral.app/gallery#themes"
    /// Help › Coral Terminal Help.
    static let helpPage = "https://usecoral.app/terminal/docs"
    /// About's "Source code" row: the app's own code, GPL-3.0.
    static let sourceCode = "https://github.com/usecoral/coral-terminal"
    /// Flip at launch, when the repo goes public: until then the row shows only in Debug, so
    /// no release links to a page people can't open.
    static let sourceIsPublic = true
    static var showsSourceCode: Bool {
        #if DEBUG
        true
        #else
        sourceIsPublic
        #endif
    }
    /// Help › Follow Coral on X and About's "Follow on X ↗".
    static let xPage = "https://x.com/coralagents"

    /// `yours.move`'s slot for "out of the window": the layout no longer places the view; its files stay.
    static let yoursOut = "none"

    /// Where `yours.open` opens a view, by herdr's words: a whole tab, beside the open tab, or floating.
    static let yoursOpenSlots: [String: LayoutSlot] = ["tab": .tab, "pane": .pane, "floating": .floating]

    /// How `terminal.scroll` moves: to the top or the bottom of the history, or by pages (up is negative).
    enum TerminalScroll: Hashable, Sendable {
        case top, bottom
        case pages(Int)
    }

    /// A step of the open tab's text: 1 pt bigger or smaller, or Settings' size again.
    enum TextStep: Hashable, Sendable { case bigger, smaller, actual }

    /// The action's name, as keys, menus, Parts and the CLI know it.
    var name: Name {
        switch self {
        case .tabFocus: .tabFocus
        case .tabNext: .tabNext
        case .tabPrevious: .tabPrevious
        case .tabBack: .tabBack
        case .tabForward: .tabForward
        case .tabNew, .tabNewIn: .tabNew
        case .tabClose: .tabClose
        case .tabRename, .tabRenameTo: .tabRename
        case .tabMove: .tabMove
        case .tabPin: .tabPin
        case .tabSettle: .tabSettle
        case .tabUnsettle: .tabUnsettle
        case .tabSnooze, .tabSnoozeCustom: .tabSnooze
        case .tabWake: .tabWake
        case .tabKeep: .tabKeep
        case .tabMoveUp: .tabMoveUp
        case .tabMoveDown: .tabMoveDown
        case .tabCloseOthers: .tabCloseOthers
        case .tabCloseAfter: .tabCloseAfter
        case .tabFile: .tabFile
        case .tabHandOff: .tabHandOff
        case .tabReopen: .tabReopen
        case .serverStop: .serverStop
        case .serverStart: .serverStart
        case .serverOpen: .serverOpen
        case .serverPreview: .serverPreview
        case .splitNew: .splitNew
        case .splitWith: .splitWith
        case .splitSwap: .splitSwap
        case .splitSeparate: .splitSeparate
        case .splitZoom: .splitZoom
        case .splitFocusLeft: .splitFocusLeft
        case .splitFocusRight: .splitFocusRight
        case .groupNew: .groupNew
        case .groupRename: .groupRename
        case .groupToggle: .groupToggle
        case .groupTint: .groupTint
        case .groupUngroup: .groupUngroup
        case .groupClose: .groupClose
        case .groupBranch: .groupBranch
        case .projectRename, .projectRenameTo: .projectRename
        case .projectColor: .projectColor
        case .projectSwitch: .projectSwitch
        case .projectJump: .projectJump
        case .projectAll: .projectAll
        case .projectAdd, .projectAddFolder: .projectAdd
        case .projectMove: .projectMove
        case .projectRemove: .projectRemove
        case .projectEnv: .projectEnv
        case .projectCommands: .projectCommands
        case .sqlOpen: .sqlOpen
        case .tabPeek: .tabPeek
        case .terminalScroll: .terminalScroll
        case .appHide: .appHide
        case .appWhatsNew: .appWhatsNew
        case .appZoomIn: .appZoomIn
        case .appZoomOut: .appZoomOut
        case .appZoomReset: .appZoomReset
        case .appFeedback: .appFeedback
        case .appRate: .appRate
        case .terminalSearch: .terminalSearch
        case .overlayClose: .overlayClose
        case .yoursOpen: .yoursOpen
        case .layoutSet: .layoutSet
        case .agentNew: .agentNew
        case .agentFace: .agentFace
        case .agentFocus: .agentFocus
        case .agentNext: .agentNext
        case .agentPrevious: .agentPrevious
        case .agentsOrder: .agentsOrder
        case .windowMinimize: .windowMinimize
        case .windowZoom: .windowZoom
        case .windowFullscreen: .windowFullscreen
        case .windowClose: .windowClose
        case .settingsOpen: .settingsOpen
        case .lookAppearance: .lookAppearance
        case .lookTheme: .lookTheme
        case .terminalNew: .terminalNew
        case .terminalHome: .terminalHome
        case .overview: .overview
        case .searchOpen: .searchOpen
        case .searchFind: .searchFind
        case .commandRun: .commandRun
        case .sidebarToggle: .sidebarToggle
        case .sidebarMode: .sidebarMode
        case .sidebarAll: .sidebarAll
        case .inspectorToggle: .inspectorToggle
        case .imagesShow: .imagesShow
        case .screenshotTake: .screenshotTake
        case .focusToggle: .focusToggle
        case .moveUndo: .moveUndo
        case .clipboardWrite: .clipboardWrite
        case .recipeSave: .recipeSave
        case .yoursPick: .yoursPick
        case .yoursAsk: .yoursAsk
        case .yoursShow: .yoursShow
        case .yoursMove: .yoursMove
        case .yoursFloating: .yoursFloating
        case .layoutNode(_, let hidden): hidden == nil ? .layoutToggle : hidden == true ? .layoutHide : .layoutShow
        case .layoutSelect: .layoutSelect
        case .layoutResize: .layoutResize
        case .layoutReset: .layoutReset
        case .tabBarBack: .tabBarBack
        case .layoutChoose: .layoutChoose
        case .layoutUse: .layoutUse
        case .layoutClone: .layoutClone
        case .layoutAdd: .layoutAdd
        case .herdrBring: .modsBring
        case .historyOpen: .historyOpen
        }
    }

    /// Every action's name, with what it takes.
    enum Name: String, CaseIterable, Sendable {
        case tabFocus = "tab.focus"
        case tabNext = "tab.next"
        case tabPrevious = "tab.previous"
        case tabBack = "tab.back"
        case tabForward = "tab.forward"
        case tabNew = "tab.new"
        case tabClose = "tab.close"
        case tabRename = "tab.rename"
        case tabPin = "tab.pin"
        case tabSettle = "tab.settle"
        case tabUnsettle = "tab.unsettle"
        case tabSnooze = "tab.snooze"
        case tabWake = "tab.wake"
        case tabKeep = "tab.keep"
        case tabMove = "tab.move"
        case tabMoveUp = "tab.move.up"
        case tabMoveDown = "tab.move.down"
        case tabCloseOthers = "tab.close.others"
        case tabCloseAfter = "tab.close.after"
        case tabFile = "tab.file"
        case tabHandOff = "tab.handoff"
        case tabReopen = "tab.reopen"
        case serverStop = "server.stop"
        case serverStart = "server.start"
        case serverOpen = "server.open"
        case serverPreview = "server.preview"
        case splitNew = "split.new"
        case splitWith = "split.with"
        case splitSwap = "split.swap"
        case splitSeparate = "split.separate"
        case splitZoom = "split.zoom"
        case splitFocusLeft = "split.focus.left"
        case splitFocusRight = "split.focus.right"
        case groupNew = "group.new"
        case groupRename = "group.rename"
        case groupToggle = "group.toggle"
        case groupTint = "group.tint"
        case groupUngroup = "group.ungroup"
        case groupClose = "group.close"
        case groupBranch = "group.branch"
        case projectRename = "project.rename"
        case projectColor = "project.color"
        case projectSwitch = "project.switch"
        case projectJump = "project.jump"
        case projectAll = "project.all"
        case projectAdd = "project.add"
        case projectMove = "project.move"
        case projectRemove = "project.remove"
        case projectEnv = "project.env"
        case projectCommands = "project.commands"
        case sqlOpen = "sql.open"
        case tabPeek = "tab.peek"
        case terminalScroll = "terminal.scroll"
        case appHide = "app.hide"
        /// herdr's `app.help` (its keys screen): Settings › Keyboard shortcuts, the person's own. A name only: it runs
        /// as `settings.open` at that page.
        case appHelp = "app.help"
        case appWhatsNew = "app.whats_new"
        case appZoomIn = "app.zoom_in"
        case appZoomOut = "app.zoom_out"
        case appZoomReset = "app.zoom_reset"
        case appFeedback = "app.feedback"
        case appRate = "app.rate"
        case terminalSearch = "terminal.search"
        case overlayClose = "overlay.close"
        case yoursOpen = "yours.open"
        case layoutSet = "layout.set"
        case agentNew = "agent.new"
        case agentFace = "agent.face"
        case agentFocus = "agent.focus"
        case agentNext = "agent.next"
        case agentPrevious = "agent.previous"
        case agentsOrder = "agents.order"
        case windowMinimize = "window.minimize"
        case windowZoom = "window.zoom"
        case windowFullscreen = "window.fullscreen"
        case windowClose = "window.close"
        case settingsOpen = "settings.open"
        case lookAppearance = "look.appearance"
        case lookTheme = "look.theme"
        case terminalNew = "terminal.new"
        case terminalHome = "terminal.home"
        case overview = "window.overview"
        case searchOpen = "search.open"
        case searchFind = "search.find"
        case commandRun = "command.run"
        case sidebarToggle = "sidebar.toggle"
        case sidebarMode = "sidebar.mode"
        case sidebarAll = "sidebar.all"
        case inspectorToggle = "inspector.toggle"
        case imagesShow = "images.show"
        case screenshotTake = "screenshot.take"
        case focusToggle = "focus.toggle"
        case moveUndo = "move.undo"
        case clipboardWrite = "clipboard.write"
        case recipeSave = "recipe.save"
        case yoursPick = "yours.pick"
        case yoursAsk = "yours.ask"
        case yoursShow = "yours.show"
        case yoursMove = "yours.move"
        case yoursFloating = "yours.floating"
        case layoutShow = "layout.show"
        case layoutHide = "layout.hide"
        case layoutToggle = "layout.toggle"
        case layoutSelect = "layout.select"
        case layoutResize = "layout.resize"
        case layoutReset = "layout.reset"
        case tabBarBack = "tabbar.back"
        case layoutChoose = "layout.choose"
        case layoutUse = "layout.use"
        case layoutClone = "layout.clone"
        case layoutAdd = "layout.add"
        case modsBring = "mods.bring"
        case historyOpen = "history.open"

        /// The arguments it takes, in order; a trailing "?" marks one that may be left out.
        var arguments: [String] {
            switch self {
            case .tabFocus, .tabClose, .tabPin, .tabHandOff, .recipeSave, .splitSwap, .splitSeparate, .agentFocus,
                 .tabCloseOthers, .tabCloseAfter: ["tab"]
            case .tabRename: ["tab", "name?"]
            // herdr's own: settle with no tab is the open one's; unsettle names its tab (⌘K's "every one" is the window's).
            case .tabSettle: ["tab?"]
            case .tabUnsettle: ["tab"]
            // AS9: `until` is an ISO 8601 time or "indefinitely"; none is tomorrow at 9:00.
            case .tabSnooze: ["tab?", "until?"]
            case .tabWake, .tabKeep: ["tab"]
            case .tabMove: ["tab", "index"]
            case .tabNew: ["project?", "kind?"]
            case .projectAdd: ["folder?"]
            case .projectMove: ["project", "index"]
            case .projectRemove: ["project"]
            case .projectEnv: ["project?"]
            case .projectCommands: ["project?"]
            case .sqlOpen: []
            case .tabPeek: ["tab"]
            case .terminalScroll: ["to?", "pages?"]
            case .appHide, .appHelp, .appWhatsNew, .appZoomIn, .appZoomOut, .appZoomReset, .appFeedback, .appRate: []
            case .terminalSearch: ["text?"]
            case .overlayClose: ["id?"]
            case .yoursOpen: ["view", "as"]
            case .layoutSet: ["layout"]
            case .agentsOrder: ["tabs?"]
            case .settingsOpen: ["section?"]
            case .lookAppearance: ["appearance"]
            case .lookTheme: ["theme"]
            case .splitWith: ["tab", "other"]
            case .tabFile: ["tab", "group?"]
            case .groupNew: ["tab"]
            case .groupRename, .groupToggle, .groupUngroup, .groupClose: ["group"]
            case .groupTint: ["group", "tint"]
            case .groupBranch: ["tab", "name?"]
            case .projectSwitch: ["project"]
            case .projectRename: ["project", "name?"]
            case .projectColor: ["project", "color"]
            case .projectJump: ["place"]
            case .sidebarMode: ["mode"]
            case .sidebarAll: ["sort"]
            case .clipboardWrite: ["text"]
            case .yoursShow: ["view"]
            case .yoursMove: ["view", "slot"]
            case .layoutShow, .layoutHide, .layoutToggle: ["node"]
            case .layoutSelect: ["stack", "child"]
            case .layoutResize: ["node", "unit", "amount"]
            case .layoutUse: ["layout"]
            case .modsBring: ["link?"]
            case .tabNext, .tabPrevious, .tabBack, .tabForward, .projectAll, .agentNew, .agentFace,
                 .agentNext, .agentPrevious, .windowMinimize, .windowZoom, .windowFullscreen, .windowClose,
                 .terminalNew, .terminalHome, .overview, .searchOpen, .searchFind, .commandRun, .sidebarToggle, .inspectorToggle, .imagesShow, .screenshotTake,
                 .focusToggle, .moveUndo, .splitFocusLeft, .splitFocusRight, .yoursPick, .yoursAsk, .yoursFloating, .layoutReset,
                 .tabBarBack, .layoutChoose, .layoutClone, .layoutAdd, .historyOpen: []
            case .splitNew, .splitZoom, .tabMoveUp, .tabMoveDown: ["tab?"]
            case .tabReopen: ["closed?"]
            case .serverStop, .serverStart, .serverOpen, .serverPreview: ["server"]
            }
        }

        /// What a mod's view may do with it (docs/39 section 3.1): run it on a person's press (`free`), run it after
        /// Coral's own confirm card names the mod (`confirm`), or never. An exhaustive switch, so no action ships
        /// without a decision. What it takes and when it is refused besides (activation, an ask that is up, the rate,
        /// the window of the copy) is `ModWindowActions`' (Lane B), which may narrow a tier, never widen it.
        var fromViews: ViewTier {
            switch self {
            // Moving the person's focus, switching and showing: free on a press.
            case .tabFocus, .tabNext, .tabPrevious, .tabBack, .tabForward, .splitFocusLeft, .splitFocusRight, .projectSwitch,
                 .projectJump, .projectAll, .agentFocus, .agentNext, .agentPrevious, .agentFace, .overview, .searchOpen, .searchFind, .commandRun, .sidebarToggle,
                 .sidebarMode, .sidebarAll, .inspectorToggle, .imagesShow, .focusToggle, .agentsOrder: .free
            // New tabs and pairs with no command in them, renames, pins, moves, groups and colors: free, with the Undo
            // moves already have.
            case .tabNew, .terminalNew, .terminalHome, .agentNew, .splitNew, .splitWith, .splitSwap, .splitSeparate, .splitZoom, .tabRename,
                 .tabPin, .tabMoveUp, .tabMoveDown, .tabFile, .moveUndo, .groupNew, .groupRename, .groupToggle, .groupTint,
                 .groupUngroup, .groupBranch, .projectRename, .projectColor, .tabMove, .projectMove: .free
            // Put away and back (herdr's settle): nothing stops or closes, and ⌘Z brings it back.
            case .tabSettle, .tabUnsettle, .tabSnooze, .tabWake: .free
            // K3+: a look at another tab, the open tab's scroll, hiding the app, a view opened where the person's
            // layout can hold it, the person's own layout set whole (held to every layout rule, with Undo).
            case .tabPeek, .terminalScroll, .appHide, .yoursOpen, .layoutSet: .free
            // K3++: Settings › Keyboard shortcuts, About's What's new (a fixed page of Coral's), and closing the peek or
            // the view's own floating panel, as their Esc and × do.
            case .appHelp, .appWhatsNew, .overlayClose: .free
            // K3+++: the open tab's text size (Actual Size is its own undo), Coral's feedback sheet opened empty (only
            // the person's Send sends), and the open tab's find bar (the view learns nothing of what it finds).
            case .appZoomIn, .appZoomOut, .appZoomReset, .appFeedback, .terminalSearch: .free
            // The window's own buttons, Settings and Appearance: free (herdr's window.*, app.settings, app.theme).
            case .windowMinimize, .windowZoom, .windowFullscreen, .settingsOpen, .lookAppearance, .lookTheme: .free
            // The window's own pieces and the person's own mods and layouts: free (herdr's layout.* and mod.open).
            case .layoutShow, .layoutHide, .layoutToggle, .layoutSelect, .layoutResize, .layoutUse, .layoutChoose, .yoursShow,
                 .yoursMove, .yoursFloating, .yoursPick, .yoursAsk: .free
            // Closing a working agent's tab, a group's tabs, or adding a folder as a project: Coral's card asks first
            // (section 3.3). `tab.close` of an idle tab with no servers may skip it (Lane B).
            // `window.close` with no agent at work may skip it.
            case .tabClose, .groupClose, .projectAdd, .windowClose: .confirm
            // Removing a project closes its tabs: Coral's card always asks first (K3+).
            case .projectRemove: .confirm
            // A project's .env values are the person's secrets: only their own click or key opens them.
            case .projectEnv: .never
            // What is on the person's screen is theirs: only their own key, menu or ⌘K takes it.
            case .screenshotTake: .never
            case .projectCommands: .never
            // The editor has the person's database behind it: only their own click or key opens it.
            case .sqlOpen: .never
            // Asking the person for stars is Coral's own, from its menu or ⌘K: never a view's.
            case .appRate: .never
            // The way home and the person's own clicks stay theirs (section 3.2): the clipboard by name, processes,
            // a hand-off, a recipe, the reset, a layout file from disk or a copy written as one. Reopening a closed
            // tab starts its agent again, which is agents.start's to decide (K10); a server's page is a link, which
            // is `opens: ["links"]`' (section 3.4).
            case .clipboardWrite, .serverStop, .serverStart, .serverOpen, .serverPreview, .tabHandOff, .tabReopen, .recipeSave, .layoutReset,
                 .tabBarBack, .layoutClone, .layoutAdd, .modsBring: .never
            // V1.2: what was kept of the person's Coral and its way back are theirs to open.
            case .historyOpen: .never
            // AP1: which tabs the rules leave alone is the person's own tick.
            case .tabKeep: .never
            // Closing many tabs at once stays the person's own click on the tab menu (T2.12).
            case .tabCloseOthers, .tabCloseAfter: .never
            }
        }

        enum ViewTier: Equatable, Sendable { case free, confirm, never }

        /// Whether it moves the person's focus, or opens or switches something (docs/39 section 1.2): from a view only
        /// on a press, a menu item, a mod command or a pointer down (`ModActivationRules.opening`), never on a key, a
        /// field's Return or a pointer's up. An exhaustive switch, as `fromViews` is.
        var opensOrMoves: Bool {
            switch self {
            case .tabFocus, .tabNext, .tabPrevious, .tabBack, .tabForward, .tabNew, .tabClose, .tabRename, .tabHandOff, .tabReopen, .serverOpen, .serverPreview, .splitNew,
                 .splitWith, .splitSwap, .splitSeparate, .splitZoom, .splitFocusLeft, .splitFocusRight, .groupRename, .groupClose,
                 .projectRename, .projectSwitch, .projectJump, .projectAll, .projectAdd, .agentNew, .agentFace, .agentFocus,
                 .agentNext, .agentPrevious, .terminalNew, .terminalHome, .overview, .searchOpen, .searchFind, .commandRun, .imagesShow, .yoursPick, .yoursAsk,
                 .yoursShow, .layoutChoose, .layoutUse, .layoutReset, .tabBarBack, .layoutClone, .layoutAdd, .modsBring, .historyOpen, .focusToggle, .windowMinimize,
                 .windowFullscreen, .windowClose, .settingsOpen, .projectRemove, .projectEnv, .projectCommands, .sqlOpen, .tabPeek, .appHide, .yoursOpen, .layoutSet,
                 // K3+ review: a project's place changes where ⌃N goes, a scroll moves what the person reads.
                 .projectMove, .terminalScroll, .tabCloseOthers, .tabCloseAfter,
                 // K3++: Settings and the browser take the person's focus.
                 .appHelp, .appWhatsNew,
                 // Putting the open tab away opens its neighbor; snoozing it too.
                 .tabSettle, .tabSnooze,
                 // K3+++: the sheet and the find bar take the keys.
                 .appFeedback, .terminalSearch,
                 // The rating card opens at the window's top right.
                 .appRate,
                 // The overlay takes the pointer and the keys.
                 .screenshotTake: true
            case .tabPin, .tabMoveUp, .tabMoveDown, .tabFile, .serverStop, .serverStart, .groupNew, .groupToggle, .groupTint,
                 .groupUngroup, .groupBranch, .projectColor, .sidebarToggle, .sidebarMode, .sidebarAll, .inspectorToggle,
                 .moveUndo, .clipboardWrite, .recipeSave, .yoursMove, .yoursFloating, .layoutShow, .layoutHide, .layoutToggle,
                 .layoutSelect, .layoutResize, .tabMove, .agentsOrder, .windowZoom, .lookAppearance, .lookTheme,
                 // K3++: closing what floats moves nothing and opens nothing: a view may close itself on its own Esc.
                 .overlayClose,
                 // A tab back in the list stays where it was: nothing opens.
                 .tabUnsettle, .tabWake, .tabKeep,
                 // K3+++: the text's size moves nothing and opens nothing.
                 .appZoomIn, .appZoomOut, .appZoomReset: false
            }
        }

        /// The keys that run it on the Shortcuts page.
        var shortcuts: [ShortcutCommand] { ShortcutCommand.allCases.filter { $0.action == self } }

        /// Whether it can be run by name (`run`, the CLI, Parts). Only the window's own menus run the others.
        /// Stopping and starting processes stays with the person's own click: no Part or script signals or runs them.
        var byName: Bool {
            // A project's .env values are the person's: only their own click, key or menu opens them (EV4).
            ![.clipboardWrite, .tabKeep, .serverStop, .serverStart, .tabCloseOthers, .tabCloseAfter, .projectEnv, .sqlOpen, .screenshotTake,
              .appRate].contains(self)
                && (self != .recipeSave || Unfinished.shows(.recipe))
        }
    }

    enum ParseError: Error, Equatable {
        case unknown(String)
        /// An action only the window's own menus run.
        case notByName(String)
        /// The action and what it takes.
        case arguments(String, [String])
    }

    /// The action `name` with `arguments` as text, as the CLI and Parts give it.
    init(name: String, arguments: [String] = []) throws {
        guard let known = Name(rawValue: name) else { throw ParseError.unknown(name) }
        guard known.byName else { throw ParseError.notByName(name) }
        let bad = ParseError.arguments(name, known.arguments)
        let needed = known.arguments.filter { !$0.hasSuffix("?") }.count
        guard arguments.count >= needed, arguments.count <= known.arguments.count,
              !arguments.prefix(needed).contains(where: \.isEmpty) else { throw bad }
        let first = arguments.first ?? ""
        switch known {
        case .tabFocus: self = .tabFocus(first)
        case .tabNext: self = .tabNext
        case .tabPrevious: self = .tabPrevious
        case .tabBack: self = .tabBack
        case .tabForward: self = .tabForward
        case .tabNew:
            // `tab.new project terminal`; an empty project is the open one.
            guard !arguments.isEmpty else {
                self = .tabNew
                return
            }
            let kind = arguments.dropFirst().first
            guard kind == nil || kind == "terminal" else { throw bad }
            self = .tabNewIn(project: first.isEmpty ? nil : first, terminal: kind == "terminal")
        case .tabClose: self = .tabClose(first)
        case .tabRename:
            if let name = arguments.dropFirst().first {
                guard let name = Self.name(name) else { throw bad }
                self = .tabRenameTo(first, name: name)
            } else {
                self = .tabRename(first)
            }
        case .tabMove:
            guard let index = Int(arguments[1]), index >= 0 else { throw bad }
            // Past the end is the end: a place is never larger than any list.
            self = .tabMove(first, index: min(index, 10_000))
        case .tabPin: self = .tabPin(first)
        case .tabSettle: self = .tabSettle(arguments.first)
        case .tabUnsettle: self = .tabUnsettle(first)
        case .tabSnooze:
            var until: Date?
            if let word = arguments.dropFirst().first, !word.isEmpty {
                if word == "indefinitely" {
                    until = .distantFuture
                } else {
                    guard let date = SnoozeText.isoDate(word) else { throw bad }
                    until = date
                }
            }
            self = .tabSnooze(first.isEmpty ? nil : first, until: until)
        case .tabWake: self = .tabWake(first)
        // Not by name (`byName`): refused above.
        case .tabKeep: throw ParseError.notByName(name)
        case .tabMoveUp: self = .tabMoveUp(arguments.first)
        case .tabMoveDown: self = .tabMoveDown(arguments.first)
        // Not by name (`byName`): refused above.
        case .tabCloseOthers, .tabCloseAfter: throw ParseError.notByName(name)
        case .tabFile: self = .tabFile(first, group: arguments.dropFirst().first, announce: .canvas)
        case .tabHandOff: self = .tabHandOff(first)
        case .tabReopen: self = .tabReopen(arguments.first)
        case .serverStop: self = .serverStop(first)
        case .serverStart: self = .serverStart(first)
        case .serverOpen: self = .serverOpen(first)
        case .serverPreview: self = .serverPreview(first)
        case .splitNew: self = .splitNew(arguments.first)
        case .splitWith: self = .splitWith(first, arguments[1])
        case .splitSwap: self = .splitSwap(first)
        case .splitSeparate: self = .splitSeparate(first)
        case .splitZoom: self = .splitZoom(arguments.first)
        case .splitFocusLeft: self = .splitFocusLeft
        case .splitFocusRight: self = .splitFocusRight
        case .groupNew: self = .groupNew(tab: first, announce: .canvas)
        case .groupRename: self = .groupRename(first)
        case .groupToggle: self = .groupToggle(first)
        case .groupTint:
            guard let tint = GroupTint(rawValue: arguments[1]) else { throw bad }
            self = .groupTint(first, tint)
        case .groupUngroup: self = .groupUngroup(first, announce: .canvas)
        case .groupClose: self = .groupClose(first)
        case .groupBranch: self = .groupBranch(tab: first, name: arguments.dropFirst().first, announce: .canvas)
        case .projectRename:
            if let name = arguments.dropFirst().first {
                guard let name = Self.name(name) else { throw bad }
                self = .projectRenameTo(first, name: name)
            } else {
                self = .projectRename(first, inList: false)
            }
        case .projectColor:
            guard let color = ProjectColor(rawValue: arguments[1]) else { throw bad }
            self = .projectColor(first, color)
        case .projectSwitch: self = .projectSwitch(first)
        case .projectJump:
            guard let place = Int(first), place >= 1 else { throw bad }
            self = .projectJump(place)
        case .projectAll: self = .projectAll
        case .projectAdd:
            // Only a whole path: a folder named some other way is never looked for.
            if let folder = arguments.first {
                guard folder.hasPrefix("/"), folder.utf8.count <= 1024, !folder.contains("\0") else { throw bad }
                self = .projectAddFolder(folder)
            } else {
                self = .projectAdd
            }
        case .projectMove:
            guard let index = Int(arguments[1]), index >= 0 else { throw bad }
            self = .projectMove(first, index: min(index, 10_000))
        case .projectRemove: self = .projectRemove(first)
        case .projectEnv: self = .projectEnv(arguments.first)
        case .projectCommands: self = .projectCommands(arguments.first)
        case .sqlOpen: self = .sqlOpen
        case .tabPeek: self = .tabPeek(first)
        case .terminalScroll:
            // `terminal.scroll top`, `terminal.scroll bottom`, or `terminal.scroll "" -2` for two pages up.
            let to = arguments.first ?? ""
            let pages = arguments.dropFirst().first
            switch (to, pages) {
            case ("top", nil): self = .terminalScroll(.top)
            case ("bottom", nil): self = .terminalScroll(.bottom)
            case ("", let pages?):
                guard let n = Int(pages), n != 0, abs(n) <= 100 else { throw bad }
                self = .terminalScroll(.pages(n))
            default: throw bad
            }
        case .appHide: self = .appHide
        case .appHelp: self = .settingsOpen(.keyboardShortcuts)
        case .appWhatsNew: self = .appWhatsNew
        case .appZoomIn: self = .appZoomIn
        case .appZoomOut: self = .appZoomOut
        case .appZoomReset: self = .appZoomReset
        case .appFeedback: self = .appFeedback
        // Not by name (`byName`): refused above.
        case .appRate: throw ParseError.notByName(name)
        case .terminalSearch:
            // What the bar holds: one line, at most 200 bytes, nothing hidden in it.
            if let text = arguments.first {
                guard let text = Self.searchText(text) else { throw bad }
                self = .terminalSearch(text)
            } else {
                self = .terminalSearch(nil)
            }
        case .overlayClose:
            // The peek by herdr's id, or nothing named; no other overlay is anyone's to close by name.
            guard arguments.isEmpty || first == Self.overlayPeek else { throw bad }
            self = .overlayClose(arguments.isEmpty ? nil : first)
        case .yoursOpen:
            guard arguments.count > 1, let slot = Self.yoursOpenSlots[arguments[1]] else { throw bad }
            self = .yoursOpen(first, as: slot)
        case .layoutSet:
            // A whole layout file as text, as large as a file may be; it is read and checked where it lands.
            guard first.utf8.count <= PartFiles.layoutBytes else { throw bad }
            self = .layoutSet(first)
        case .agentNew: self = .agentNew
        case .agentFace: self = .agentFace
        case .agentFocus: self = .agentFocus(first)
        case .agentNext: self = .agentNext
        case .agentPrevious: self = .agentPrevious
        case .agentsOrder:
            // Tab ids, comma-separated by name; at most 200 of up to 128 characters, none empty. None: the list's own
            // order again.
            guard !first.isEmpty else {
                self = .agentsOrder([])
                return
            }
            let tabs = first.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard tabs.count <= 200, !tabs.contains(where: { $0.isEmpty || $0.utf8.count > 128 }), Set(tabs).count == tabs.count else { throw bad }
            self = .agentsOrder(tabs)
        case .windowMinimize: self = .windowMinimize
        case .windowZoom: self = .windowZoom
        case .windowFullscreen: self = .windowFullscreen
        case .windowClose: self = .windowClose
        case .settingsOpen:
            guard let section = arguments.first else {
                self = .settingsOpen(nil)
                return
            }
            // A page of the window itself: not one that opens elsewhere.
            guard let page = SettingsPage(rawValue: section), !page.opensElsewhere else { throw bad }
            self = .settingsOpen(page)
        case .lookAppearance:
            switch first {
            case "light": self = .lookAppearance(.light)
            case "dark": self = .lookAppearance(.dark)
            case "system": self = .lookAppearance(.matchMac)
            default: throw bad
            }
        case .lookTheme:
            // A name as a layout names a theme: letters, digits, "-" and "_".
            guard LayoutLook.isThemeName(first) else { throw bad }
            self = .lookTheme(first)
        case .terminalNew: self = .terminalNew
        case .terminalHome: self = .terminalHome
        case .overview: self = .overview
        case .searchOpen: self = .searchOpen
        case .searchFind: self = .searchFind
        case .commandRun: self = .commandRun
        case .sidebarToggle: self = .sidebarToggle
        case .sidebarMode:
            guard let mode = SidebarMode(rawValue: first) else { throw bad }
            self = .sidebarMode(mode)
        case .sidebarAll:
            guard let sort = AllSort(rawValue: first) else { throw bad }
            self = .sidebarAll(sort)
        case .inspectorToggle: self = .inspectorToggle
        case .imagesShow: self = .imagesShow
        case .screenshotTake: self = .screenshotTake
        case .focusToggle: self = .focusToggle
        case .moveUndo: self = .moveUndo
        case .clipboardWrite: self = .clipboardWrite(first)
        case .recipeSave: self = .recipeSave(first)
        case .yoursPick: self = .yoursPick
        case .yoursAsk: self = .yoursAsk
        case .yoursShow: self = .yoursShow(first)
        case .yoursMove:
            guard arguments.count > 1,
                  arguments[1] == Self.yoursOut || LayoutSlot.forViews.contains(where: { $0.rawValue == arguments[1] }) else { throw bad }
            self = .yoursMove(first, slot: arguments[1])
        case .yoursFloating: self = .yoursFloating
        case .layoutShow, .layoutHide, .layoutToggle:
            guard PartFiles.isID(first) else { throw bad }
            self = .layoutNode(first, hidden: known == .layoutToggle ? nil : known == .layoutHide)
        case .layoutSelect:
            guard arguments.count > 1, PartFiles.isID(first), PartFiles.isID(arguments[1]) else { throw bad }
            self = .layoutSelect(stack: first, child: arguments[1])
        case .layoutResize:
            // herdr's `{ id, px }` or `{ id, weight }`, as words: `layout.resize side px 300`.
            guard arguments.count > 2, PartFiles.isID(first), let amount = Double(arguments[2]), amount.isFinite else { throw bad }
            switch arguments[1] {
            case "px": self = .layoutResize(first, .px(amount))
            case "weight": self = .layoutResize(first, .weight(amount))
            default: throw bad
            }
        case .layoutReset: self = .layoutReset
        case .tabBarBack: self = .tabBarBack
        case .layoutChoose: self = .layoutChoose
        case .layoutUse:
            guard PartFiles.isID(first) else { throw bad }
            self = .layoutUse(first)
        case .layoutClone: self = .layoutClone
        case .layoutAdd: self = .layoutAdd
        case .modsBring:
            // Only put in the sheet's field, never fetched: one line, bounded, no control characters.
            if let link = arguments.first {
                let trimmed = link.trimmingCharacters(in: .whitespaces)
                guard trimmed.utf8.count <= 2048, !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                else { throw bad }
                self = .herdrBring(trimmed.isEmpty ? nil : trimmed)
            } else {
                self = .herdrBring(nil)
            }
        case .historyOpen: self = .historyOpen
        }
    }

    /// A name given by name (`tab.rename`, `project.rename`): one line, trimmed, 1 to 80 characters, no control
    /// characters; nil otherwise.
    static func name(_ given: String) -> String? {
        let name = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return name
    }

    /// What `terminal.search` may put in the find bar: one line of at most 200 bytes, with no control, bidi or
    /// other hidden characters, so the bar shows exactly what it looks for. Empty is the bar with nothing in it.
    static func searchText(_ given: String) -> String? {
        let text = given.precomposedStringWithCanonicalMapping
        let hidden: Set<Unicode.GeneralCategory> = [.format, .lineSeparator, .paragraphSeparator, .control]
        guard text.utf8.count <= 200,
              !text.unicodeScalars.contains(where: { hidden.contains($0.properties.generalCategory) || $0.properties.isDefaultIgnorableCodePoint })
        else { return nil }
        return text
    }
}

extension ShortcutCommand {
    /// The action its key runs.
    var action: CoralAction.Name {
        switch self {
        case .newAgent: .agentNew
        case .switchFace: .agentFace
        case .newTab: .tabNew
        case .newTerminalInHome: .terminalHome
        case .closeTab: .tabClose
        case .putAwayTab: .tabSettle
        case .snoozeTab: .tabSnooze
        case .renameTab: .tabRename
        case .moveTabUp: .tabMoveUp
        case .moveTabDown: .tabMoveDown
        case .tabBack: .tabBack
        case .tabForward: .tabForward
        case .splitBeside: .splitNew
        case .showOneSide: .splitZoom
        case .leftSide: .splitFocusLeft
        case .rightSide: .splitFocusRight
        case .overview: .overview
        case .jumpInProject: .searchOpen
        case .searchSessions: .searchFind
        case .runCommand: .commandRun
        case .addProject: .projectAdd
        case .toggleSidebar: .sidebarToggle
        case .toggleInspector: .inspectorToggle
        case .showImages: .imagesShow
        case .focus: .focusToggle
        case .textBigger: .appZoomIn
        case .textSmaller: .appZoomOut
        case .textActualSize: .appZoomReset
        case .findInTerminal: .terminalSearch
        case .pickToChange: .yoursPick
        case .floatingPanels: .yoursFloating
        case .chooseLayout: .layoutChoose
        case .screenshot: .screenshotTake
        }
    }
}

/// The window's side of the actions that need more than the workspace: its chrome, panels and starter.
@MainActor
protocol CoralActionWindow: AnyObject {
    /// Runs `action`; false when it can't run now (a sheet is up, no agent tab is open). Called only for the actions
    /// `CoralActions` doesn't run on the workspace alone.
    func run(_ action: CoralAction) -> Bool
}

/// The one dispatcher. It owns the window's `WorkspaceModel`: every change to it goes through here, either as a
/// named action (`perform`), what a person can ask for, or through the plain methods below: the steps inside a
/// command (a drag's drop, a start's launch record, a toast) and what the engine reports (asks, agent states). Those
/// are never named and never reach Parts or the CLI.
@MainActor
final class CoralActions {
    private let model: WorkspaceModel
    /// The workspace, read only.
    var workspace: any WorkspaceReading { model }
    /// Called after a tab is picked, however (`WorkspaceModel.tabChosen`): the window brings the open tab's block on
    /// screen when its layout shows none (P8.11).
    var tabChosen: ((String) -> Void)? {
        get { model.tabChosen }
        set { model.tabChosen = newValue }
    }
    /// The window, for the actions it runs. Without one (tests, no window yet) those do nothing, but closing a
    /// tab, which closes it at once.
    weak var window: (any CoralActionWindow)?
    /// Told of every action that ran, after it runs; not of one refused.
    var performed: ((CoralAction) -> Void)?

    init(model: WorkspaceModel) {
        self.model = model
    }

    convenience init(source: some WorkspaceSource) {
        self.init(model: WorkspaceModel(source: source))
    }

    /// Runs `name` with `arguments`, as the CLI and Parts call it.
    func run(_ name: String, _ arguments: [String] = []) throws {
        perform(try CoralAction(name: name, arguments: arguments))
    }

    /// Runs `action`; false when it didn't run: what it names is gone, or the window refused it. A close that asks
    /// first (a tab in its own worktree) counts as run.
    @discardableResult
    func perform(_ action: CoralAction) -> Bool {
        let ran = apply(action)
        if ran { performed?(action) }
        return ran
    }

    private func apply(_ action: CoralAction) -> Bool {
        func tab(_ id: String) -> Bool { model.tabs.contains { $0.id == id } }
        func group(_ id: String) -> Bool { model.group(id) != nil }
        func project(_ id: String) -> Bool { model.projects.contains { $0.id == id } }
        switch action {
        case .tabFocus(let id):
            guard tab(id) else { return false }
            model.selectTab(id)
        case .tabNext: model.selectAdjacentTab(1)
        case .tabPrevious: model.selectAdjacentTab(-1)
        case .tabBack: return model.goBack()
        case .tabForward: return model.goForward()
        case .tabClose(let id):
            guard tab(id) else { return false }
            if let window { return window.run(action) }
            model.closeTab(id)
        case .tabRename(let id):
            guard tab(id) else { return false }
            model.beginRename(id)
        case .tabRenameTo(let id, let name):
            guard tab(id) else { return false }
            model.renameTab(id, to: name)
        case .tabMove(let id, let index):
            guard let moving = model.tabs.first(where: { $0.id == id }) else { return false }
            let members = model.tabs.count { $0.projectID == moving.projectID && $0.groupID == moving.groupID && $0.id != id }
            return model.moveTab(id, toGroup: moving.groupID, at: min(index, members))
        case .tabPin(let id):
            guard tab(id) else { return false }
            model.togglePin(id)
        case .tabSettle(let id):
            guard let id = id ?? model.selectedTabID else { return false }
            return model.putAway(id, announce: .canvas)
        case .tabUnsettle(let id):
            guard let id else { return model.bringAllBack() }
            return model.bringBack(id)
        case .tabSnooze(let id, let until):
            guard let id = id ?? model.selectedTabID,
                  let until = until ?? SnoozePreset.tomorrow.date(now: model.clock()) else { return false }
            return model.snooze(id, until: until, announce: .canvas)
        case .tabWake(let id):
            guard let id else { return model.wakeAll() }
            return model.wake(id)
        case .tabKeep(let id):
            guard tab(id) else { return false }
            model.toggleKeepInList(id)
        case .tabFile(let id, let group, let announce): return model.moveTab(id, toGroup: group, announce: announce)
        case .splitWith(let id, let other): return model.pair(id, with: other)
        case .splitSwap(let id): return model.swapSides(id)
        case .splitSeparate(let id): return model.separate(id)
        case .splitZoom(let id):
            guard let id = id ?? model.selectedTabID, model.split(of: id) != nil else { return false }
            // The side that shows alone is the one asked for.
            if model.selectedTabID != id { model.selectTab(id) }
            return model.toggleZoom(id)
        case .splitFocusLeft: return model.focusSide(left: true)
        case .splitFocusRight: return model.focusSide(left: false)
        case .groupNew(let tab, let announce): return model.newGroup(with: tab, announce: announce) != nil
        case .groupRename(let id):
            guard group(id) else { return false }
            model.beginGroupRename(id)
        case .groupToggle(let id):
            guard group(id) else { return false }
            model.toggleGroup(id)
        case .groupTint(let id, let tint):
            guard group(id) else { return false }
            model.setTint(tint, ofGroup: id)
        case .groupUngroup(let id, let announce): return model.ungroup(id, announce: announce)
        case .groupBranch(let tab, let name, let announce):
            let ids = model.looseTabs(sharingBranchWith: tab)
            guard let branch = model.tabs.first(where: { $0.id == tab })?.branch, !ids.isEmpty else { return false }
            // No name, or a blank one, gets the branch's.
            let given = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return model.groupTabs(ids, name: given.isEmpty ? GroupSuggestion.name(for: branch) : given,
                                   announce: announce) != nil
        case .groupClose(let id):
            guard group(id) else { return false }
            return window?.run(action) ?? false
        case .projectRename(let id, let inList):
            guard project(id) else { return false }
            model.beginProjectRename(id, inList: inList)
        case .projectRenameTo(let id, let name):
            guard project(id) else { return false }
            model.renameProject(id, to: name)
        case .projectColor(let id, let color):
            guard project(id) else { return false }
            model.setColor(color, ofProject: id)
        case .projectSwitch(let id):
            guard model.projects.contains(where: { $0.id == id }) else { return false }
            model.selectProject(id)
        case .projectJump(let place):
            guard model.listedProjects.indices.contains(place - 1) else { return false }
            model.selectProject(at: place - 1)
        case .projectAll:
            // All lists its tabs in the sidebar: with tabs on top there is nowhere to show it.
            guard model.allAvailable else {
                model.showToast(Toast(text: "All shows with tabs on the side"))
                return false
            }
            model.showAll()
        case .sidebarMode(let mode): model.setSidebarMode(mode)
        case .sidebarAll(let sort): model.setAllSort(sort)
        case .moveUndo:
            // Only a move in the project on screen, so an undo never moves tabs out of sight.
            guard model.canUndoMove(in: model.selectedProjectID) else { return false }
            return model.undoMove()
        case .clipboardWrite(let text):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            model.showToast(Toast(text: "Copied \(text)"))
        case .recipeSave: model.showToast(Toast(text: "Not in this build yet", plain: true))
        case .projectMove(let id, let index):
            guard project(id) else { return false }
            // The window says where it went, with Undo; with none (tests) the move alone.
            if let window { return window.run(action) }
            return model.moveProject(id, toPlace: index)
        case .tabNew, .tabNewIn, .projectAddFolder, .agentsOrder, .projectRemove, .projectEnv, .projectCommands, .sqlOpen, .tabPeek, .terminalScroll, .appHide, .appWhatsNew, .appZoomIn, .appZoomOut, .appZoomReset, .appFeedback, .appRate, .terminalSearch, .overlayClose, .yoursOpen, .layoutSet, .windowMinimize, .windowZoom, .windowFullscreen, .windowClose,
             .settingsOpen, .lookAppearance, .lookTheme, .tabMoveUp, .tabMoveDown, .tabCloseOthers, .tabCloseAfter, .tabHandOff, .tabReopen, .serverStop, .serverStart, .serverOpen, .serverPreview, .splitNew, .projectAdd, .agentNew, .agentFace,
             .agentFocus, .agentNext, .agentPrevious, .terminalNew, .terminalHome, .tabSnoozeCustom,
             .overview, .searchOpen, .searchFind, .commandRun, .sidebarToggle, .inspectorToggle, .imagesShow, .screenshotTake, .focusToggle, .yoursPick, .yoursAsk,
             .yoursShow, .yoursMove, .yoursFloating, .layoutNode, .layoutSelect, .layoutResize, .layoutReset, .tabBarBack, .layoutChoose,
             .layoutUse, .layoutClone, .layoutAdd, .herdrBring, .historyOpen:
            return window?.run(action) ?? false
        }
        return true
    }

    // MARK: Changes that aren't named actions

    // The sidebar and the start card.

    func setCollapsed(_ group: String, _ collapsed: Bool) { model.setCollapsed(group, collapsed) }

    /// Folds or opens a project's section of All by project.
    func toggleSection(_ project: String) { model.toggleSection(project) }
    /// Opens or closes a list's "Put away" fold (PA3).
    func togglePutAwayFold(_ fold: String) { model.togglePutAwayFold(fold) }
    /// AS9: a snoozed tab comes back before its time, and says why.
    func wakeEarly(_ id: String, because reason: SnoozeWake) { model.wakeEarly(id, because: reason) }
    /// AS9: the snoozes whose time came while the Mac slept.
    func wakeDueSnoozes() { model.wakeDueSnoozes() }

    #if DEBUG
    /// `-SampleSnooze 1` (screenshots only): in core-api, Latency badge snoozed until tomorrow 9:00 (a countdown, its
    /// ring quiet while it works), Bump SDK versions until woken, bench put away for 7 idle days, Fix flaky auth test
    /// woke early for an ask, and the folds open. Changelog for 2.0 is opened, for the limit card with `-SampleUsage out`.
    func sampleSnooze() {
        let now = model.clock()
        model.selectProject("core-api")
        model.selectTab("claude-2")
        if let tomorrow = SnoozePreset.tomorrow.date(now: now) { model.snooze("codex-1", until: tomorrow) }
        model.snooze("codex-4", until: .distantFuture)
        model.sampleSetActive("bench", at: now.addingTimeInterval(-7 * 86_400 - 60))
        model.autoPutAway(rules: AutoAwayRules(idleDays: 7, whenPRMerges: false, keepOpenPR: true))
        model.snooze("codex-2", until: .distantFuture)
        model.setStatus(.needsYou, of: "codex-2")
        for fold in ["core-api", PutAwayFold.all, PutAwayFold.snoozed] where !model.isPutAwayFoldOpen(fold) {
            model.togglePutAwayFold(fold)
        }
    }
    #endif
    /// AP1, AP2: the automatic rules, at launch, every hour and when a PR mark turns merged.
    @discardableResult
    func autoPutAway(rules: AutoAwayRules, pr: (String) -> PRMark?, idle: Bool = true) -> [String] {
        model.autoPutAway(rules: rules, pr: pr, idle: idle)
    }

    /// Home's id, making it the first time (`WorkspaceModel.homeProject`).
    @discardableResult
    func homeProject() -> String { model.homeProject() }

    /// Whether the window's layout has the sidebar's list, where All shows (`WorkspaceModel.setAllAvailable`).
    func setAllAvailable(_ available: Bool) { model.setAllAvailable(available) }

    @discardableResult
    func moveTab(_ id: String, toGroup group: String?, at index: Int? = nil, announce: ToastPlace? = nil) -> Bool {
        model.moveTab(id, toGroup: group, at: index, announce: announce)
    }

    /// Whether a drag in All by project may take this tab to `project` (`WorkspaceModel.canMoveTab`).
    func canMoveTab(_ id: String, toProject project: String) -> Bool { model.canMoveTab(id, toProject: project) }

    /// The project a Home agent's folder sits in, for its row's "→ project" chip (`WorkspaceModel.suggestedProject`).
    func suggestedProject(for id: String) -> Project? { model.suggestedProject(for: id) }

    /// Whether an agent dropped on `project` hands off there (Figma AG4): it can't move (its folder is elsewhere), it
    /// can hand off now, and isn't in a worktree, which stays with its repo. Never into Home: no agent starts in ~.
    func canHandOff(_ id: String, into project: String) -> Bool {
        guard let handoffs, let tab = model.tabs.first(where: { $0.id == id }) else { return false }
        return handoffs.canHandOff(tab, into: project)
    }

    /// The drop: the agent's tab opens and asks for its note; Start opens the new session in `project` (AG5).
    @discardableResult
    func handOff(_ id: String, into project: String) -> Bool {
        guard canHandOff(id, into: project), let handoffs, let tab = model.tabs.first(where: { $0.id == id }) else {
            return false
        }
        // The card shows in the old tab's Chat.
        model.selectTab(id)
        handoffs.request(tab, into: project)
        return true
    }

    /// The window's hand offs, for a drop that hands off (`handOff(_:into:)`). Set by the window.
    weak var handoffs: TerminalHandoffs?

    /// A Terminal, or an agent already in its folder, to another project (`WorkspaceModel.moveTab(_:toProject:group:at:announce:)`).
    @discardableResult
    func moveTab(_ id: String, toProject project: String, group: String?, at index: Int?,
                 announce: ToastPlace? = nil) -> Bool {
        model.moveTab(id, toProject: project, group: group, at: index, announce: announce)
    }

    @discardableResult
    func moveGroup(_ id: String, to index: Int) -> Bool { model.moveGroup(id, to: index) }

    /// A drag in All's one list (`WorkspaceModel.moveInList`).
    @discardableResult
    func moveInList(_ id: String, to index: Int) -> Bool { model.moveInList(id, to: index) }

    @discardableResult
    func moveSelectedTab(by step: Int, announce: ToastPlace? = nil) -> Bool {
        model.moveSelectedTab(by: step, announce: announce)
    }

    /// Any tab one place up or down (the tab menu's Move up and Move down, T2.12).
    @discardableResult
    func moveTab(_ id: String, by step: Int, announce: ToastPlace? = nil) -> Bool {
        model.moveTab(id, by: step, announce: announce)
    }

    @discardableResult
    func newGroup(with tab: String, name: String = TabNames.newGroup, announce: ToastPlace? = nil) -> String? {
        model.newGroup(with: tab, name: name, announce: announce)
    }

    /// AS1: where a tab an agent starts goes, making the lead's group when it has none (`WorkspaceModel.prepareStartedPlacement`).
    func prepareStartedPlacement(leadID: String, keepLoose: Bool) -> (groupID: String?, after: String?, madeGroup: Bool) {
        model.prepareStartedPlacement(leadID: leadID, keepLoose: keepLoose)
    }

    /// A failed start's group goes and its lead goes back (`WorkspaceModel.rollBackStartedPlacement`).
    @discardableResult
    func rollBackStartedPlacement(_ groupID: String) -> Bool { model.rollBackStartedPlacement(groupID) }

    /// Loose tabs of one project into a new group, one step for ⌘Z (`WorkspaceModel.groupTabs`).
    @discardableResult
    func groupTabs(_ ids: [String], name: String, announce: ToastPlace) -> String? {
        model.groupTabs(ids, name: name, announce: announce)
    }

    /// The group's tabs go loose, one step for ⌘Z (`WorkspaceModel.ungroup`).
    @discardableResult
    func ungroup(_ id: String, announce: ToastPlace) -> Bool { model.ungroup(id, announce: announce) }

    func cancelRename() { model.cancelRename() }
    func renameTab(_ id: String, to title: String) { model.renameTab(id, to: title) }
    /// Coral's own retitle of a tab it named (MS3.3), never touching a rename the person has open.
    func retitleTab(_ id: String, to title: String) { model.retitleTab(id, to: title) }
    func cancelGroupRename() { model.cancelGroupRename() }
    func renameGroup(_ id: String, to name: String) { model.renameGroup(id, to: name) }
    func cancelProjectRename() { model.cancelProjectRename() }
    func setProjectDraft(_ text: String) { model.setProjectDraft(text) }
    func removeGroupIfEmpty(_ id: String) { model.removeGroupIfEmpty(id) }
    func dismissSuggestion(_ suggestion: GroupSuggestion) { model.dismissSuggestion(suggestion) }
    /// The repo card under a plain Terminal (T2.11), raised by `RepoWatch`, taken away by its buttons.
    func setRepoOffer(_ offer: RepoOffer?) { model.setRepoOffer(offer) }
    /// The repo a Home agent writes in (`AgentRepoWatch`), so it may move to the project holding it.
    func setAgentRepo(_ repo: String?, for tab: String) { model.setAgentRepo(repo, for: tab) }
    func renameProject(_ id: String, to name: String) { model.renameProject(id, to: name) }
    func closeTab(_ id: String) { model.closeTab(id) }
    /// All's menu: projects A→Z or in your own order (`WorkspaceModel.setProjectsAZ`).
    func setProjectsAZ(_ on: Bool) { model.setProjectsAZ(on) }

    /// A project's ⌃ place, for the window to say with Undo (`project.move`).
    @discardableResult
    func moveProject(_ id: String, toPlace place: Int) -> Bool { model.moveProject(id, toPlace: place) }
    /// A project out of Coral once its tabs are closed (`project.remove`, after asking): what Undo puts back.
    func removeProject(_ id: String) -> WorkspaceModel.RemovedProject? { model.removeProject(id) }
    @discardableResult
    func restoreProject(_ removed: WorkspaceModel.RemovedProject) -> Bool { model.restoreProject(removed) }
    /// A removed project's Undo is gone: the database lets it go.
    func forgetRemoved(_ id: String) { model.forgetRemoved(id) }
    /// The gap between a pair's sides, dragged (T1.2).
    func setSplitShare(_ share: Double, of tab: String) { model.setShare(share, of: tab) }

    // Toasts.

    func showToast(_ toast: Toast) { model.showToast(toast) }
    func dismissToast() { model.dismissToast() }
    func holdToast(_ id: UUID, _ held: Bool) { model.holdToast(id, held) }

    // Opening tabs and projects.

    @discardableResult
    func startAgent(task: String, kind: AgentKind, model name: String?, newWorktree: Bool, group: String?,
                    newGroup: Bool = false) -> String? {
        model.startAgent(task: task, kind: kind, model: name, newWorktree: newWorktree, group: group,
                         newGroup: newGroup)
    }

    func openLaunchedTab(task: String, kind: AgentKind, modelName: String?, branch: String,
                         in projectID: String) -> String? {
        model.openLaunchedTab(task: task, kind: kind, modelName: modelName, branch: branch, in: projectID)
    }

    func openLaunchedTab(title: String, kind: AgentKind, modelName: String?, branch: String,
                         in projectID: String, group: String?, after: String?, newGroup: Bool = false) -> String? {
        model.openLaunchedTab(title: title, kind: kind, modelName: modelName, branch: branch, in: projectID,
                              group: group, after: after, newGroup: newGroup)
    }

    @discardableResult
    func reopenTab(id: String, projectID: String, groupID: String?, position: Int, title: String, kind: AgentKind,
                   agentName: String?, modelName: String?, branch: String, why: String? = nil,
                   startedBy: String? = nil, startedTask: String? = nil) -> Bool {
        model.reopenTab(id: id, projectID: projectID, groupID: groupID, position: position, title: title, kind: kind,
                        agentName: agentName, modelName: modelName, branch: branch, why: why, startedBy: startedBy,
                        startedTask: startedTask)
    }

    @discardableResult
    func openSampleTab(kind: AgentKind, modelName: String?, in projectID: String, group: String?,
                       after: String?) -> String? {
        model.openSampleTab(kind: kind, modelName: modelName, in: projectID, group: group, after: after)
    }

    @discardableResult
    func addProject(folder: String, toast: Bool = true) -> (id: String, added: Bool) {
        model.addProject(folder: folder, toast: toast)
    }

    func reload(from source: some WorkspaceSource) { model.reload(from: source) }

    // What the starter and hand off keep on a tab.

    func setLaunch(_ launch: TabLaunch?, for tab: String) { model.setLaunch(launch, for: tab) }
    func setServers(_ servers: [ServerItem], for tab: String) { model.setServers(servers, for: tab) }
    func setOutsideServers(_ servers: [String: [ServerItem]]) { model.setOutsideServers(servers) }
    func updateTab(_ id: String, _ change: (inout TabItem) -> Void) { model.updateTab(id, change) }

    // Asks and agent states, from the card and the session host.

    func putAsk(_ request: AskRequest, on tab: String) { model.putAsk(request, on: tab) }
    func clearAsk(for tab: String) { model.clearAsk(for: tab) }
    func answerAsk(for tab: String) { model.answerAsk(for: tab) }
    func answerAsk(for tab: String, with answer: AskAnswer) { model.answerAsk(for: tab, with: answer) }
    func putHeldAsk(id: UUID, payload: [UInt8], on tab: String) { model.putHeldAsk(id: id, payload: payload, on: tab) }
    func resolveHeldAsk(id: UUID, state: HeldAskState, onScreen: (String) -> Bool = { _ in false }) {
        model.resolveHeldAsk(id: id, state: state, onScreen: onScreen)
    }
    func heldAnswerResult(answerID: UUID, outcome: AnswerOutcome) {
        model.heldAnswerResult(answerID: answerID, outcome: outcome)
    }
    func releaseHeldAsks(on tab: String) -> [UUID] { model.releaseHeldAsks(on: tab) }
    func setHostState(_ state: AgentHookState, of tab: String, since: Date? = nil) {
        model.setHostState(state, of: tab, since: since)
    }
    func setStatus(_ status: AgentStatus, of tab: String) { model.setStatus(status, of: tab) }
    func setBackground(_ work: BackgroundWork?, of tab: String) { model.setBackground(work, of: tab) }

    /// Sends a held ask's reply through the host (`WorkspaceModel.sendHeldAnswer`).
    func onSendHeldAnswer(_ send: @escaping (_ askID: UUID, _ reply: Data) -> UUID?) { model.sendHeldAnswer = send }
    /// Hands a held ask back to the agent (`WorkspaceModel.releaseHeldAsk`).
    func onReleaseHeldAsk(_ release: @escaping (_ askID: UUID) -> Void) { model.releaseHeldAsk = release }
    /// Wraps each change to a tab's launch (`WorkspaceModel.launchChange`).
    func onLaunchChange(_ change: @escaping (_ tab: String, _ apply: () -> Void) -> Void) { model.launchChange = change }
    /// Told after a tab closes (`WorkspaceModel.tabClosed`).
    func onTabClosed(_ closed: @escaping (String) -> Void) { model.tabClosed = closed }
    /// Told after a Terminal moved to another project (`WorkspaceModel.tabChangedProject`).
    func onTabChangedProject(_ changed: @escaping (String) -> Void) { model.tabChangedProject = changed }

    // The Sample menu (debug).

    func cycleAllStates() { model.cycleAllStates() }
    func simulateNewAgent() { model.simulateNewAgent() }
}
