import AppKit
import CoralParts
import os
import SwiftUI
import TerminalKit
import UniformTypeIdentifiers

/// A window whose surfaces can't close it. A surface calls `close()` on its window when its shell ends or
/// Ghostty asks; here that only ends the tab's shell. The red button, ⌘W with no tabs, and quitting still
/// close it for real.
final class WorkspaceWindow: NSWindow {
    /// Set while the app quits, so every close is real.
    nonisolated(unsafe) static var terminating = false

    /// Called instead of closing when a surface asked.
    var onSurfaceClose: (() -> Void)?

    private var userClosing = false

    override func performClose(_ sender: Any?) {
        userClosing = true
        super.performClose(sender)
        // performClose can be refused (windowShouldClose); the next surface close must not slip through.
        userClosing = false
    }

    override func close() {
        if userClosing || Self.terminating {
            super.close()
        } else {
            onSurfaceClose?()
        }
    }
}

/// Opens and runs one workspace window: the SwiftUI root, its surfaces, and the keys and right-clicks it
/// handles before the terminal sees them.
@MainActor
final class WorkspaceWindowController: NSObject, NSWindowDelegate {
    /// Tabs whose list of what a turn left was said since their last state (BG-D).
    private var listSaid: Set<String> = []
    /// Chat's file fallback for agent states (T0.12), so a live check can see what it decided.
    private static let chatLog = Logger(subsystem: "app.usecoral.Terminal", category: "chat-turns")
    private static let sendLog = Logger(subsystem: "app.usecoral.Terminal", category: "agent-sends")
    /// Checks the files of agent tabs no hook reached (`watchUnhookedTurns`).
    private var turnTimer: Timer?
    /// AS9: the auto put away rules, at launch and every hour.
    private var autoAwayTask: Task<Void, Never>?
    /// AS9: the launch delay is over, so a mark turning merged may put its tab away.
    private var autoAwayReady = false
    /// T0.15: when each started agent tab was first seen with no hook from its agent.
    private var unhookedSince: [String: Date] = [:]
    /// An agent with no hook by this long after its start has none: Copilot sends `sessionStart` at once.
    static let noHooksAfter: TimeInterval = 10

    /// Open windows, kept alive here until they close.
    private static var controllers: Set<WorkspaceWindowController> = []
    private static var quitObserver: NSObjectProtocol?
    /// Whether the list of layouts follows the settings yet (`YoursLayout.bind`): once, before the first window.
    private static var layoutBound = false
    /// What `layout.json` switched while Coral was closed: the layout in use before (nil inside for Coral's own).
    /// The first window decides what it says and takes the theme before it draws (`WorkspaceUI.takeSwitchWhileClosed`).
    private static var switchWhileClosed: String??

    /// Every change to the workspace goes through here (F.2).
    let actions: CoralActions
    /// The workspace, read only.
    var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let store = SurfaceStore()
    /// T2.11: watches plain Terminals' folders for a repo to offer as a project.
    let repoWatch = RepoWatch()
    /// Reads Home agents' files at each turn's end for the repo they write in, to offer it as a project.
    let agentRepoWatch = AgentRepoWatch()
    /// T2.11 (K5): clones running in a Terminal, by tab: where they go and how many prompts the tab reported since.
    struct PendingClone {
        /// Where it should land: the folder its shell is in, then the name.
        var target: String
        let parent: String
        let name: String
        var reports = 0
        /// The shell it was typed into: a new one started under the tab ends the wait.
        var session: UUID?
    }
    var clones: [String: PendingClone] = [:]
    /// Told as the window closes, before its shells end (the saved workspace stops saving).
    var closed: (() -> Void)?
    /// Told when a tab's agent reports its session id (the saved workspace saves it, T4.3).
    var agentSessionChanged: (() -> Void)?
    /// Starts agents from the start card in real projects and closes their tabs (T2.4).
    let starter: TabStarter
    /// Tabs whose ⌘W waits on their host to say what runs in them, so a second ⌘W doesn't ask twice.
    var closeLookups: Set<String> = []
    /// Stops Restore agents?'s queue when the window closes (T4.2).
    var closedRestore: (() -> Void)?
    /// Agents typed in Terminal tabs make them agent tabs while they run (T0.15).
    let typedAgents: TypedAgents
    let menus: TabMenus
    /// Running servers (T6.4): each real tab's ports, Stop and Start.
    let servers: ServerWatch
    let window: WorkspaceWindow
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var responderObservation: NSKeyValueObservation?
    /// The glass behind the chrome on macOS 26 (nil before 26). Hidden with Reduce Transparency.
    private var glass: NSVisualEffectView?
    /// Each tab's changes window (C), while it is open.
    private var changesWindows: [String: ChangesWindowController] = [:]
    /// The messages on their way into agents (T5.1, T5.7): one at a time per tab, in the order they were sent.
    let sends = SendLine()

    /// The controller of the key workspace window, else the frontmost one (the Sample menu acts on it).
    static var current: WorkspaceWindowController? {
        controllers.first { $0.window.isKeyWindow }
            ?? controllers.min { $0.window.orderedIndex < $1.window.orderedIndex }
    }

    static var all: [WorkspaceWindowController] { Array(controllers) }

    /// A trust card went up in this window while another of Coral's windows (Settings) has the keys: this one comes
    /// in front so the card isn't hidden behind it. Never pulls Coral in front of another app.
    func bringForwardForCard() {
        guard NSApp.isActive, !window.isKeyWindow else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Coral's "Show terminal" (`FocusLink`): selects the tab whose terminal is host session `session`, in its
    /// project, brings that window forward and gives the tab the keys. False when no window holds it.
    @discardableResult
    static func reveal(session: UUID) -> Bool {
        guard let (controller, tab) = all.lazy.compactMap({ c in c.store.tab(forSession: session).map { (c, $0) } }).first
        else { return false }
        controller.actions.perform(.tabFocus(tab))
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { MainActor.assumeIsolated { controller.ui.focusTerminal() } }
        return true
    }

    /// The window that holds a mod copy's surface (docs/39 section 1.3), by the copy's name (`PartPlace.name`): never
    /// just the one in front. Nil when no window says it holds it.
    static func holding(copy name: String) -> WorkspaceWindowController? {
        guard let window = PartsManager.shared.window(ofCopy: name) else { return nil }
        return all.first { AnyHashable(ObjectIdentifier($0.ui)) == window }
    }

    /// The window on the saved workspace (T0.5), or on the sample in a Debug run that asks for it
    /// (`WorkspaceStore.openWindow`).
    @discardableResult
    static func open() -> WorkspaceWindowController {
        WorkspaceStore.openWindow()
    }

    @discardableResult
    static func open(source: some WorkspaceSource) -> WorkspaceWindowController {
        open(actions: CoralActions(source: source))
    }

    /// A window on `actions`' workspace. `surfaces` runs on the window's surface store before any view is made: the
    /// window's first layout makes the open tab's terminal, so a session to reattach (`SurfaceStore.restore`) given
    /// any later would lose to a new shell, and the agent in it would run on unseen in the host (MS0.2b).
    @discardableResult
    static func open(actions: CoralActions,
                     surfaces: (SurfaceStore) -> Void = { _ in }) -> WorkspaceWindowController {
        if quitObserver == nil {
            quitObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                WorkspaceWindow.terminating = true
                MainActor.assumeIsolated {
                    PartBroker.shared.endAllNow()
                    // What a view's data ran on its schedule and wasn't yet written, counted before Coral goes (P2.8).
                    PartBroker.shared.flushScheduled()
                }
            }
        }
        // Which layout is in use is the settings' to keep (`layout.json`): the list follows them, in every build.
        if !layoutBound {
            layoutBound = true
            YoursLayout.shared.bind(TerminalSettings.shared)
        }
        // A right-click on a terminal is answered by the window it is in (L11): Coral's own menu, or its layout's.
        SurfaceView.rightClicked = { surface, event, link in
            if let controller = WorkspaceWindowController.all.first(where: { $0.window === surface.window }) {
                controller.rightClicked(surface, event: event, link: link)
            } else if let link {
                // A surface in no window of Coral's (moving between two): a link keeps its menu.
                NSMenu.popUpContextMenu(surface.linkMenu(link), with: event, for: surface)
            }
        }
        #if DEBUG
        // Not with `-CheckpointBuild 1`, which shows the window as Release does.
        if !Unfinished.hidden { SampleMenu.install() }
        #endif
        // Make it yours (V1.6): mods, History, the broker and the card in every build that carries the flag.
        #if MAKE_IT_YOURS
        // History (V1.1, docs/36 §14): every change to the folder kept, where Parts run. First, so what changed while
        // Coral was closed is kept before Coral's own writes of this start: `start` waits for that commit at most
        // 300 ms, then launch goes on and the commit finishes on its own.
        if PartsManager.shared.isAvailable {
            PartHistory.shared.onKept = { kept in WorkspaceWindowController.current?.ui.historyKept(kept) }
            PartHistory.shared.onStartedOver = { WorkspaceWindowController.current?.ui.historyStartedOver() }
            PartHistory.shared.start()
        }
        // Parts (P2.6): the folder is watched in builds that carry the runner.
        PartsManager.shared.start()
        // Claude's working words (SW, docs/36 §6.2): the app's manager only, never a test's.
        if PartsManager.shared.isAvailable { ModSpinner.registerShared() }
        // Updates to what came from the gallery (P8.4): a minute after launch, then once a day.
        GalleryUpdates.shared.start()
        // A view's button may show, hide and turn pieces of the layout (L3): in the window in front, which a press
        // was in. A header's button may run the commands of the tab it sits on (L8), in the window its copy is of.
        PartsManager.shared.runsAction = { action, view, copy in
            // A press in a layout's menu closes it, whatever it ran (L11).
            defer { WorkspaceWindowController.menuPressed(copy: copy) }
            // Coral's own Running servers (P4.6): its file's presses run as Coral's own clicks, from the bundled copy
            // only. Any other view's server.* goes on and is refused (docs/39 section 3.2).
            if ServersPiece.run(action, view: view, copy: copy, perform: ServersPiece.performInWindow) { return true }
            // Coral's own tab strip (P4.6): its buttons' presses, from the bundled copy only, as the native clicks.
            if TabStripPiece.run(action, view: view, copy: copy, perform: TabStripPiece.performInWindow) { return true }
            // A notices' copy runs its own two and nothing else (L11's security review).
            if WorkspaceWindowController.all.contains(where: { $0.ui.layout.noticeView.map($0.ui.noticePlace(of:))?.name == copy }) {
                _ = WorkspaceWindowController.runNoticeAction(action, view: view, copy: copy)
                return true
            }
            // A menu's copy changes the layout of its own window, only from the menu open on screen, and never sizes.
            let menu = WorkspaceWindowController.all.first { $0.ui.layout.menuView.map($0.ui.menuPlace(of:))?.name == copy }
            if let change = LayoutClicks.Change(action) {
                if let menu {
                    if case .resize = change { return true }
                    guard menu.openMenuTab(copy: copy) != nil else { return true }
                }
                guard let controller = menu ?? WorkspaceWindowController.current else { return false }
                // Not while an agent's question is on screen: its card sits in the tab, and a view's button that
                // moves or sizes the tab could bring Allow under a pointer that was pressing the button (L4's
                // security review). The person answers first; a key and the command line still run it.
                guard !controller.askIsUp else {
                    controller.ui.showToast(Toast(text: "Not changed: answer the agent's question first."))
                    return true
                }
                controller.ui.changeLayout(change)
                return true
            }
            // A layout's menu runs the commands of the terminal it opened on, and its notices their own (L11). Coral's
            // other named actions a view may run (docs/39 section 3, Lane B) come after the powers, in `PartsManager`,
            // with the press's activation (`ModWindowActions.run`).
            return WorkspaceWindowController.runHeaderAction(action, view: view, copy: copy)
                || WorkspaceWindowController.runMenuAction(action, view: view, copy: copy)
                || WorkspaceWindowController.runNoticeAction(action, view: view, copy: copy)
        }
        // The broker (P2.4): a view's commands and files, in the open project of the window in front. Grants are made
        // only by the consent card (P2.5): the first time a mod with powers shows in a project, the trust layer asks.
        let broker = PartBroker.shared
        PartsManager.shared.broker = broker
        let consent = ModConsent.shared
        PartsManager.shared.consent = consent
        consent.currentManifest = { PartsManager.shared.manifest(of: $0) }
        consent.frontWindow = { WorkspaceWindowController.current.map { ObjectIdentifier($0.ui) } }
        consent.places = { WorkspaceWindowController.current?.ui.herdrPlaces() ?? [] }
        consent.isKeyWindow = { id in WorkspaceWindowController.all.first { ObjectIdentifier($0.ui) == id }?.window.isKeyWindow ?? false }
        consent.announce = { words in WorkspaceWindowController.current?.ui.announce(words) }
        consent.bringForward = { id in WorkspaceWindowController.all.first { ObjectIdentifier($0.ui) == id }?.bringForwardForCard() }
        // A view's action that asks first (docs/39 section 3.3): it arms only in the key window, and is said there.
        ModActionAsks.shared.isKeyWindow = { id in WorkspaceWindowController.all.first { AnyHashable(ObjectIdentifier($0.ui)) == id }?.window.isKeyWindow ?? false }
        ModActionAsks.shared.announce = { words, id in WorkspaceWindowController.all.first { AnyHashable(ObjectIdentifier($0.ui)) == id }?.ui.announce(words) }
        // A project by its id in whichever window holds it: a copy in a window behind is asked about its own project.
        PartsManager.shared.projectFolder = { id in
            let windows = [WorkspaceWindowController.current].compactMap { $0 } + WorkspaceWindowController.all
            return windows.lazy.compactMap { $0.actions.workspace.projects.first { $0.id == id }?.folder }.first
        }
        broker.isHerdr = { PartsManager.shared.isHerdrMod($0) }
        broker.projectFolders = { WorkspaceWindowController.current?.actions.workspace.projects.compactMap(\.folder) ?? [] }
        // K2 and per-tab runs (docs/39 section 2, Lanes A and A2): what views read of the windows, and each tab's folder.
        PartsManager.shared.workspace?.useLiveWindows(manager: PartsManager.shared, broker: broker)
        broker.opensTab = { command in
            guard let controller = WorkspaceWindowController.current,
                  let project = controller.actions.workspace.projects.first(where: { $0.folder.flatMap(RealPath.of) == command.project })
            else { return false }
            let placement = TabStarter.Placement(projectID: project.id, groupID: nil, afterTab: nil, folder: command.project)
            return controller.starter.openTerminal(at: placement, title: command.title, command: command.command) != nil
        }
        ModJobs.current = { PartBroker.shared.jobs }
        // The layouts of the folder (P4.1, L9): read before the first window shows the one in use.
        YoursLayout.shared.start()
        // Coral's skill in an agent's own folder (P3.3), where the person added it: kept naming this build's command.
        SkillOfferFlow.shared.refreshOnStart()
        #endif
        // `layout.json` named another layout while Coral was closed: the first window says it (`show`).
        if let before = TerminalSettings.shared.takeSwitchWhileClosed() { switchWhileClosed = before }
        let controller = WorkspaceWindowController(actions: actions, surfaces: surfaces)
        controllers.insert(controller)
        controller.show()
        return controller
    }

    private init(actions: CoralActions, surfaces: (SurfaceStore) -> Void = { _ in }) {
        self.actions = actions
        let model = actions.workspace
        window = WorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 812),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        // A Debug sample layout (`-SampleLayout`) is no layout of the list: it shows as it is.
        let launch = CoralLayout.launch(TerminalSettings.shared.tabsPlacement)
        let ui = WorkspaceUI(layout: launch.name == YoursLayout.shared.own.name ? YoursLayout.shared.shown : launch)
        // Before the first frame, so the window opens in its layout's look. (Not in the model's own init: a test
        // that makes one never reads the app's folder.)
        ui.refreshLook()
        // What was clicked and dragged over the layout another day is put back with it, and kept from here on (L4).
        ui.keepsLayoutClicks = true
        ui.restoreLayoutClicks()
        self.ui = ui
        menus = TabMenus(actions: actions, ui: ui)
        starter = TabStarter(actions: actions, surfaces: store,
                             seams: .live(home: FileManager.default.homeDirectoryForCurrentUser))
        typedAgents = TypedAgents(actions: actions)
        servers = ServerWatch(actions: actions)
        super.init()
        // First, before the content view below makes the open tab's terminal.
        surfaces(store)
        actions.window = self
        ui.allowAsks.window = self
        // A tab picked while the layout shows no block of the open tab (P8.11): the block comes back.
        // On the next turn: never inside the model's own change.
        actions.tabChosen = { [weak ui] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { ui?.revealCanvas() } }
        }
        ui.tellAgent = { [weak self] line, tab in
            Task { @MainActor in
                guard let self, let problem = await self.sendAgentLine(line, tab: tab) else { return }
                self.ui.showToast(Toast(text: problem))
            }
        }
        ui.previewLogOut = { [weak self] tab, make, send in self?.previewLogOut(make, send: send, tab: tab) }
        ui.sendPreviewMarks = { [weak self] tab, marks, url in
            guard let self else { return "Couldn't send" }
            // The ask shows why it didn't go.
            return self.sendPreviewMarks(marks, url: url, tab: tab)
        }
        ui.sendPreviewClip = { [weak self] tab, clip, text, done in
            guard let self else { return "Couldn't send" }
            return self.sendPreviewClip(clip, text: text, tab: tab, done: done)
        }
        servers.session = { [weak store] in store?.session(of: $0) }
        servers.run = { [weak starter] command, folder, tab, project, now in
            starter?.runServer(command, in: folder, beside: tab, project: project, now: now) != nil
        }
        ui.serversOpened = { [weak servers] in Task { await servers?.refresh(outside: true) } }
        // A tab that left a layout's block while the keyboard was in it (L12): the keyboard goes back to the canvas,
        // so what is typed next never lands in another agent (a mod's `agent.next` switched what the block shows).
        ui.blockTabsChanged = { [weak self] gone in
            guard let self, let keys = self.keysTab(self.window.firstResponder), gone.contains(keys) else { return }
            self.window.makeFirstResponder(nil)
            self.ui.focusTerminal()
        }

        window.title = "Coral Terminal"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.minSize = LayoutRoom.smallest
        window.backgroundColor = Theme.chromeNS
        window.tabbingMode = .disallowed
        window.delegate = self
        window.onSurfaceClose = { [weak self] in self?.store.reapEnded() }
        menus.window = window
        ui.toastSink = { [weak actions] toast in actions?.showToast(toast) }
        ui.changesWindow = { [weak self] tab, open in self?.changesWindow(for: tab, open: open) }
        // Updates (Figma UP3): Run in Terminal opens in the newest window still open.
        TerminalAgentUpdates.app.addOpener(self) { [weak self] command, title, run in
            self?.runInHome(command, title: title, run: run) ?? false
        }
        TerminalAgentUpdates.app.start()
        // A tab the start card started has Chat only while its agent can be followed live (T5.1), or is starting.
        ui.isTerminalOnly = { [weak self, weak model] tab in
            guard let launch = model?.launches[tab] else { return false }
            return !ChatLive.shows(launch, linked: self?.chatLinked(tab) ?? false)
        }
        // R.3: a tab started from Coral Terminal reads its changes in its own folder; a sample tab keeps its samples.
        ui.changesFolder = { [weak model] tab in
            guard let launch = model?.launches[tab.id], !launch.isSample else { return nil }
            return launch.workingFolder
        }
        ui.allTabs = { [weak model] in model?.tabs ?? [] }
        ui.chats.liveTab = { [weak self, weak model] tab in
            guard let launch = model?.launches[tab], ChatLive.shows(launch, linked: self?.chatLinked(tab) ?? false)
            else { return nil }
            // Claude Code and pi start with the id Coral picked (`StartCommand`), so Chat follows it from the start.
            return (launch.kind, [.claudeCode, .pi].contains(launch.kind) ? launch.sessionID : nil, launch.workingFolder,
                    launch.resumeKey)
        }
        ui.chats.modelRead = { [weak actions] tab, found in
            // Its agent may have quit while the file was read: a Terminal names no model.
            actions?.updateTab(tab) {
                guard $0.isAgent else { return }
                $0.model = found.name
                $0.effort = found.effort
            }
        }
        // T5.16: a just-started tab's Chat shows its task and says the agent is starting until it draws.
        ui.chats.startTask = { [weak model] tab in model?.launches[tab]?.task }
        ui.chats.launching = { [weak model] tab in model?.launches[tab]?.state == .starting }
        ui.chats.agentShowing = { [weak self] tab in
            guard let self, let launch = self.model.launches[tab] else { return true }
            let hooked = self.model.hasHostState(of: tab)
            guard let screen = self.store.surface(for: tab)?.viewportText() else { return hooked }
            return ChatLive.agentShowing(launch.kind, screen: screen, hooked: hooked)
        }
        // R.2: Claude Code's own context line, wherever the person scrolled to (the program's screen, not the view).
        ui.contextOnScreen = { [weak self] tab in
            self?.store.surface(for: tab)?.activeText().map(ContextUse.claudeScreen)
        }
        ui.terminalAskOnScreen = { [weak self] tab in
            guard let self, let launch = self.model.launches[tab], launch.state == .started, self.model.ask(for: tab) == nil,
                  let screen = self.store.existing(tab)?.viewportText() else { return nil }
            return ChatLive.terminalAsk(launch.kind, screen: screen,
                                        needsYou: self.model.tabs.first { $0.id == tab }?.status == .needsYou,
                                        hooked: self.model.hasHostState(of: tab))
        }
        ui.suggestionOnScreen = { [weak self] tab in
            // A tab at work has none, so its screen isn't read.
            guard let self, let launch = self.model.launches[tab], launch.kind == .claudeCode, launch.state == .started,
                  self.model.tabs.first(where: { $0.id == tab })?.status != .working,
                  let surface = self.store.existing(tab), let cursor = surface.cursorCell,
                  let screen = surface.activeText() else { return nil }
            return ChatLive.suggestion(launch.kind, screen: screen, cursor: cursor)
        }
        ui.liveChat = AgentLink.typing
        // No hook ever reached the host for this agent (hooks not installed, or an older coral-hook that doesn't know
        // every host's socket): its own file says when a turn ends or starts, so the tab doesn't stay "working".
        ui.chats.turnChanged = { [weak self, weak model, weak actions] tab, ended in
            guard let model, let actions, let status = model.tabs.first(where: { $0.id == tab })?.status else { return }
            let hooked = model.hasHostState(of: tab)
            Self.chatLog.info("The agent's file says its turn \(ended ? "ended" : "started", privacy: .public); tab \(status.rawValue, privacy: .public), hooks \(hooked ? "seen" : "none", privacy: .public)")
            guard !hooked else { return }
            // Only a turn ending while the tab works, or one starting while it rests: an idle tab whose old turn
            // ended long ago isn't "done" now, and Needs you stays until its card goes.
            if ended, status == .working {
                actions.setStatus(.done, of: tab)
                // The person's held message, then a mod's send held for this agent, go at its stop (I3).
                self?.promptsHeard(.done, after: .working, tab: tab)
                self?.ui.chats.sends.agentState(.done, of: tab)
            }
            if !ended, status == .done || status == .idle {
                actions.setStatus(.working, of: tab)
                self?.ui.chats.sends.agentState(.working, of: tab)
            }
            self?.imagesHeard(ended ? .done : .working, after: status, tab: tab)
            self?.changesHeard(ended ? .done : .working, after: status, tab: tab)
        }
        watchUnhookedTurns()
        // A launch that starts, fails or starts again can move its tab between Chat and Terminal on its own.
        actions.onLaunchChange { [weak self, weak model, weak ui] tab, apply in
            guard let model, let ui else { return apply() }
            let wasStarting = model.launches[tab]?.state == .starting
            ui.changingFaces(of: model.tabs, selected: model.selectedTabID, apply)
            ui.chats.launchChanged(tab)
            if wasStarting { self?.startEnded(tab) }
        }
        typedAgents.agentSession = { [weak ui] id, tab in ui?.chats.setAgentSession(id, for: tab) }
        // T2.11 (Figma K2, Home A3): a plain Terminal that clones a repo, or sits in one, is offered it as a project.
        repoWatch.watches = { [weak model] tab in model?.tabs.first { $0.id == tab }?.kind == .shell }
        repoWatch.offerable = { [weak model] folder in
            guard let model else { return false }
            return RepoOffer.plausible(folder, home: model.homeFolder) && !model.isProjectFolder(orInside: folder)
                && !TerminalSettings.shared.repoOffersOff.contains(folder)
        }
        repoWatch.home = model.homeFolder
        repoWatch.current = { [weak model] in model?.repoOffer }
        repoWatch.show = { [weak actions] offer in actions?.setRepoOffer(offer) }
        // A Home agent that writes in a repo is offered it too, and moves into it (it may never cd there).
        agentRepoWatch.home = model.homeFolder
        agentRepoWatch.lookup = { [weak self] tab in
            guard let self, let item = self.model.tabs.first(where: { $0.id == tab }), item.kind == .claudeCode,
                  self.model.isHome(item.projectID), let launch = self.model.launches[tab], launch.worktree == nil,
                  launch.state == .started, !launch.isSample else { return nil }
            let live = (kind: AgentKind.claudeCode, sessionID: launch.sessionID, folder: Optional(launch.workingFolder),
                        key: launch.resumeKey)
            guard let id = self.ui.chats.sessionID(for: tab, live), AgentSessionEvent.isValidID(id) else { return nil }
            return LiveLookup(files: self.ui.chats.files, kind: .claudeCode, id: id, folder: launch.workingFolder)
        }
        agentRepoWatch.found = { [weak self] tab, repo in
            guard let self else { return }
            self.actions.setAgentRepo(repo, for: tab)
            let up = self.model.repoOffer
            guard RepoOffer.plausible(repo, home: self.model.homeFolder),
                  !self.model.isProjectFolder(orInside: repo), !TerminalSettings.shared.repoOffersOff.contains(repo) else {
                if up?.tabID == tab, up?.agent == true { self.actions.setRepoOffer(nil) }
                return
            }
            // Another tab's card stays: this one comes up at a later turn's end.
            guard up == nil || up?.tabID == tab else { return }
            self.actions.setRepoOffer(RepoOffer(tabID: tab, folder: repo, cloned: false, agent: true))
        }
        store.tabFolder = { [weak self] tab in
            guard let self, let item = self.model.tabs.first(where: { $0.id == tab }),
                  let project = self.model.projects.first(where: { $0.id == item.projectID }), project.folder != nil
            else { return nil }
            if let working = self.model.launches[tab]?.workingFolder { return working }
            return self.model.isHome(project.id) ? self.starter.homeStartFolder : project.folder
        }
        store.shellFolder = { [weak self] tab, folder in
            self?.cloneHeard(tab: tab, folder: folder)
            self?.repoWatch.reported(tab: tab, folder: folder)
        }
        // A tab's own text size (K3+++) on its surface when one is made, and again over a new Settings size.
        store.textPoints = { [weak model] tab in
            guard let step = model?.tabs.first(where: { $0.id == tab })?.textStep, step != 0 else { return nil }
            return TextSize.points(base: TerminalSettings.shared.terminalFontSize, step: step)
        }
        // The find bar hears every surface of its tab, a remade one too; a find that was open looks again in it.
        store.surfaceMade = { [weak self] tab, surface in
            guard let self else { return }
            FindBarSteps.listen(tab, surface: surface, ui: self.ui)
            if let find = self.ui.finds[tab], !find.text.isEmpty { surface.search(find.text) }
        }
        observers.append(NotificationCenter.default.addObserver(forName: SettingsEffects.textBaseChanged, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTextSizes() }
        })
        // A Terminal dragged to another project in All goes to its folder when its shell is idle (an agent stays put:
        // `follow` types only into a Terminal).
        actions.onTabChangedProject { [weak self, weak starter] tab in
            starter?.follow(tab) { TerminalSuggestions.shared.atEmptyPrompt($0) }
            // A Home agent's repo counts only while it is in Home: filed in a project, it starts over.
            self?.agentRepoWatch.forget(tab)
            self?.actions.setAgentRepo(nil, for: tab)
        }
        actions.onTabClosed { [weak self, weak ui, weak starter, weak typedAgents, weak repoWatch] tab in
            repoWatch?.forget(tab)
            self?.agentRepoWatch.forget(tab)
            self?.actions.setAgentRepo(nil, for: tab)
            ui?.finds[tab] = nil
            self?.clones[tab] = nil
            typedAgents?.forget(tab)
            ui?.chats.forget(tab)
            MCPCards.shared.close(tab)
            ui?.stories.forget(tab)
            ui?.forgetFile(tab)
            ui?.forgetPart(tab)
            ui?.forgetEnv(tab)
            ui?.forgetCommands(tab)
            ui?.forgetPreview(tab)
            SavedCommandsStore.shared.tabClosed(tab)
            if ui?.commandOffer?.tab == tab { ui?.commandOffer = nil }
            ui?.forgetSQL(tab)
            ui?.forgetChanges(tab)
            starter?.handoffs?.tabClosed(tab)
            ui?.chats.sends.tabClosed(tab)
            ui?.chats.prompts.clear(tab)
            ui?.chats.mentions.tabClosed(tab)
            #if CORAL_MEMORY
            if let agySession = AntigravityPromptWatch.shared.takeSession(forTab: tab) {
                let fallbackFolder = self?.model.launches[tab]?.workingFolder
                    ?? self?.model.tabs.first(where: { $0.id == tab }).flatMap { t in
                        self?.model.projects.first(where: { $0.id == t.projectID })?.folder
                    }
                MemoryExtension.flushAntigravitySessionEnd(
                    conversationID: agySession.id,
                    cwd: agySession.folder ?? fallbackFolder,
                    tab: tab
                )
            }
            #else
            AntigravityPromptWatch.shared.forget(tab: tab)
            #endif
        }
        ui.sendMessage = { [weak self] tab in self?.sendMessage(tab) }
        ui.changeModel = { [weak self] tab, change, done in self?.changeModel(tab, change, done: done) }
        // T5.24: agents mentioned from a message box.
        ui.mentionCandidates = { [weak self, weak model] tab in
            guard let model else { return [] }
            return MentionMenu.candidates(for: tab, tabs: model.tabs, projects: model.projects, hidden: [])
                .filter { self?.ui.chats.mentions.current($0.id) != nil }
        }
        ui.mentionTab = { [weak model] id in model?.tabs.first { $0.id == id } }
        ui.mentionAlias = { [weak self] id in
            guard let self else { return nil }
            #if DEBUG
            // A sample tab has no session: its place stands in.
            if self.model.launches[id] == nil, LaunchArgument.integer("SampleMentionsOn") == 1 {
                return self.model.tabs.firstIndex { $0.id == id }.map { "c\($0 + 1)" }
            }
            #endif
            return MentionAliases.shared.alias(self.store.session(of: id))
        }
        ui.chats.mentions.run = { [weak model] id in
            guard let model, model.tabs.contains(where: { $0.id == id }) else { return nil }
            #if DEBUG
            if model.launches[id] == nil, LaunchArgument.integer("SampleMentionsOn") != nil { return "sample" }
            #endif
            // It quit and nothing took its place yet.
            if AgentActs.shared.hasEnded(id) { return nil }
            // An agent the person opened, back after a relaunch, may have no key: it still runs.
            return model.launches[id].map { $0.resumeKey ?? "running" }
        }
        ui.chats.mentions.session = { [weak self] in self?.sendIdentity($0).session }
        ui.chats.mentions.isOn = { MentionMenu.isOn }
        ui.cancelMention = { [weak self] in self?.cancelMention($0) }
        store.mentionPasted = { [weak self] tab, mention in self?.mentionPasted(mention, in: tab) }
        ui.sendQueuedNow = { [weak self] tab, item in
            guard let self else { return }
            // Never into an open ask: the words would answer it.
            if self.model.tabs.first(where: { $0.id == tab.id })?.status == .needsYou {
                self.actions.showToast(Toast(text: "\(tab.shortName) is asking you something. Answer it first."))
                return
            }
            guard self.ui.chats.prompts.take(item.id, tab: tab.id) != nil else { return }
            self.sendMessage(tab, queued: item)
        }
        ui.queueEdited = { [weak self] tab in
            // The queue waited for the edit: an agent that stopped meanwhile gets the next one now.
            guard let self, let status = self.model.tabs.first(where: { $0.id == tab })?.status,
                  status == .idle || status == .done, !self.ui.chats.sends.personBusy(tab) else { return }
            self.sendNextQueued(tab)
        }
        ui.claudeSession = { [weak self] tab in self?.claudeSession(of: tab) }
        ui.sqlActions = { [weak self] tab in self?.sqlActions(for: tab) }
        ui.draftAgent = { [weak self] text, tab in self?.draftForAgent(text, tab: tab) }
        ui.typeInTerminal = { [weak self] command, tabID in
            guard let self, let tab = self.model.tabs.first(where: { $0.id == tabID }) else { return }
            self.starter.runInShell(command, beside: tab)
        }
        ui.openEnv = { [weak self] tab in _ = self?.openEnv(project: tab.projectID) }
        ui.commandsActions = { [weak self] tab in self?.commandsActions(for: tab) ?? .inert }
        ui.runPick = { [weak self] row, here in self?.pickRunRow(row, here: here) }
        ui.openCommands = { [weak self] project, line in
            _ = self?.openCommands(project: project, draft: line.map { .init(name: SavedCommands.suggestedName(for: $0),
                                                                             command: $0) })
        }
        ui.chats.imagesInMessages = { [weak ui] tab, found in ui?.imagesInMessages(found, tab: tab) }
        // Make it yours (P3.3): the request box and the pane's Fix reach the window's tabs and agents through these.
        ui.actions = actions
        // The History panel (V1.2) notes where the keyboard was, and puts it back there when it closes.
        ui.holdFocus = { [weak window = self.window, weak ui] in
            let was = window?.firstResponder
            return { [weak window, weak was, weak ui] in
                if let was, window?.makeFirstResponder(was) == true { return }
                ui?.focusTerminal()
            }
        }
        // History (V1.1): a mod's change from outside gets a toast with Undo; ⇧⌘Z redoes. Only where Parts run.
        if PartsManager.shared.isAvailable { ui.history = PartHistory.shared }
        ui.sendToAgent = { [weak self] text, tab in await self?.sendRequest(text, to: tab) ?? .failed }
        // `agents.send` (I3): a mod's text, once the person said yes, goes in the same way at the agent's next stop.
        // Typed only into the agent and conversation the person said yes for, into an empty prompt row; an agent Coral
        // can't type into gets a paste on the person's press, and nothing here moves the keyboard or the window.
        ui.chats.sends.seams = .init(
            status: { [weak model] tab in model?.tabs.first { $0.id == tab }?.status },
            route: { [weak model] id in
                guard let tab = model?.tabs.first(where: { $0.id == id }), tab.isAgent else { return nil }
                return PartAsks.route(for: tab.kind)
            },
            identity: { [weak self] tab in self?.sendIdentity(tab) ?? .init() },
            type: { [weak self] text, id, expect, stillOK in
                guard let self, let tab = self.model.tabs.first(where: { $0.id == id }) else { return .failed }
                return await self.typeModSend(text, tab: tab, expect: expect, stillOK: stillOK)
            },
            paste: { [weak self] text, id, expect in
                guard let self, let tab = self.model.tabs.first(where: { $0.id == id }) else { return .failed }
                return self.pasteModSend(text, tab: tab, expect: expect)
            },
            personSeen: { [weak self] tab, since in await self?.personSeen(tab, since: since) ?? .unreadable },
            agentName: { [weak model] tab in model?.tabs.first { $0.id == tab }?.agentName ?? "the agent" })
        // A mod's offer becomes Coral's ask in the tab (I3.2); the person's yes hands it to this window's queue.
        ModSends.shared.attach(ui.chats.sends)
        ui.requestWentOut = { SkillOfferFlow.shared.requestSent() }
        ui.turnOnAgentHooks = { [weak self] in self?.turnOnAgentHooks() }
        refreshHooklessKinds()
        // Settings turning Coral's agent hooks on or off (T3.5).
        observers.append(NotificationCenter.default.addObserver(forName: AgentHooks.changed, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshHooklessKinds() }
        })
        // A tab the start card opened lands as a sample start's does (`landStartedTab`).
        starter.onOpened = { [weak ui, weak model] tab in
            guard let ui, let model else { return }
            ui.landStartedTab(tab, model: model)
        }
        ui.releaseKeyboard = { [weak window = self.window] in window?.makeFirstResponder(nil) }
        // ⌘T and a group's "+ ⌄": no card to fly from. The row slides in and glows, the home steps aside, and
        // the new tab's terminal takes the keyboard once it is in.
        starter.onQuickAdded = { [weak ui] tab in
            guard let ui else { return }
            ui.releaseListKeys()
            ui.sidebarDrag.glow(tab)
            ui.hideHome()
            DispatchQueue.main.async { MainActor.assumeIsolated { ui.focusTerminal() } }
        }
        starter.isHomeShown = { [weak ui] in ui?.homeShown ?? false }
        // An agent asked for in Home, or before any project: its folder first.
        let pickProject: () -> Void = { [weak self] in
            self?.showAddProject(message: "Agents start in a project. Pick its folder.")
        }
        starter.pickProjectForAgent = pickProject
        starter.showActionToast = { [weak ui] toast, action in ui?.showToast(toast, action: action) }
        ui.pickProjectForAgent = pickProject
        // Hand off (T5.14): the note request goes in as Chat's messages do; Start opens the new tab through the starter.
        let handoffs = TerminalHandoffs(actions: actions, seams: .init(
            send: { [weak self] text, tab in await self?.typeIntoAgent(text, tab: tab) ?? false },
            transcript: { [weak ui, weak model] id in
                // Made on demand, so a tab whose Chat never showed finds its file too.
                guard let ui, let model, let tab = model.tabs.first(where: { $0.id == id }) else { return nil }
                return ui.chats.session(for: tab, in: model.tabs).file
            },
            canType: { [weak self, weak model] tab in
                guard let self, let launch = model?.launches[tab.id] else { return false }
                return ChatLive.allows(launch, linked: chatLinked(tab.id))
            },
            folder: TerminalHandoffs.folder,
            sessionPath: { [weak self] tab in await self?.ui.stories.sessionPath(tab) }))
        handoffs.open = { [weak starter] kind, old, prompt, readDirs, project in
            await starter?.startHandoff(kind: kind, from: old, prompt: prompt, readDirs: readDirs, into: project)
        }
        starter.handoffs = handoffs
        actions.handoffs = handoffs
        // Agents start agents (Figma AS7): the started strip's Stop all asks here.
        StopTree.askers[ui.serial] = { [weak self] lead in _ = self?.askToStopTree(lead, closing: false) }
        menus.handoffs = handoffs
        menus.starter = starter
        menus.resumeSession = { [weak self] tab in self?.agentSession(tab) }
        // About and Last (T4.4): each agent tab's story is read from the same session Copy resume command names.
        ui.stories.locate = { [weak self] id in
            guard let self, let tab = self.model.tabs.first(where: { $0.id == id }), tab.isAgent,
                  let session = self.agentSession(tab) else { return nil }
            return TabStories.Target(kind: tab.kind, id: session.id, folder: session.folder, working: tab.status == .working)
        }
        // Settings › Open new agents in (T1.6): agent tabs without a face of their own follow it.
        ui.newAgentFace = { TerminalSettings.shared.newAgentFace }
        watchFaceDefault()
        watchLayout()
        // The layout in use didn't load before the window opened: said once a run, as a refusal while it runs is.
        // One that isn't there at all is said as one that left the folder is.
        if !Self.saidLayoutAtStart, ui.yoursLayout.chosenDidNotLoad {
            Self.saidLayoutAtStart = true
            if let name = ui.yoursLayout.chosen, ui.yoursLayout.problems[name] == nil { ui.layoutLeft() } else { ui.layoutRefused() }
        }
        applyLook(animated: false)
        watchLook()
        watchLayoutWindow()
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyFloor() }
        })
        // Peek (K3+) hides a tab while a secret ask is up and a moment after, as a screen read does.
        SecretAsks.shared.watch(model)
        // Real asks and agent states for this window's tabs (T3.1, T3.4).
        actions.onSendHeldAnswer { askID, reply in
            AgentLink.forAsk(askID)?.answer(askID: askID, reply: reply)
        }
        actions.onReleaseHeldAsk { askID in AgentLink.forAsk(askID)?.release(askID: askID) }
        AgentLink.add(self)
        // Terminal is the terminal: a tab that flips to it hands back the asks only the card shows (Codex's), so the
        // agent's own prompt can ask. Claude Code's own dialog already shows; its card waits in Chat.
        ui.faceChanged = { [weak self] tab, face in
            guard let self, face == .terminal else { return }
            for id in self.actions.releaseHeldAsks(on: tab) { AgentLink.forAsk(id)?.release(askID: id) }
        }

        let root = WorkspaceView(actions: actions, ui: ui, store: store, menus: menus, starter: starter)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1320, height: 812))
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        if #available(macOS 26, *) {
            // B3: the chrome is glass, the desktop blurred behind the window; SwiftUI tints it toward the solid
            // chrome color. Canvas and inspector stay solid cards on top.
            let glass = NSVisualEffectView(frame: content.bounds)
            glass.autoresizingMask = [.width, .height]
            glass.blendingMode = .behindWindow
            glass.material = .sidebar
            glass.state = .followsWindowActiveState
            content.addSubview(glass)
            self.glass = glass
        }
        content.addSubview(host)
        window.contentView = content
        window.setContentSize(NSSize(width: 1320, height: 812))
        window.center()
        // A window opens filling its screen (menu bar and Dock still showing), not full screen. Zoomed from the
        // centered size, so the system keeps that one: a double-click on the top bar (or the green button) goes back
        // to it, and again to fill.
        window.zoom(nil)
        applyChrome()
        // A look may give the window a color in one appearance and not the other: glass or solid is decided again
        // when the window turns light or dark.
        appearanceWatch = window.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyChrome() }
            }
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) {
            [weak self] _ in
            // On the next turn: by then the tokens have the setting too (`SettingsEffects.followContrast`). A look's
            // colors and the appearance it asked for go with Increase Contrast, and come back with it.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyLook(animated: false) }
            }
        })
        // AS9: a snooze whose time came while the Mac slept comes back as it wakes.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.actions.wakeDueSnoozes()
                self?.runAutoAway()
            }
        })
        startAutoAway()
        // A file linked in one of this window's terminals (T5.4): it shows on the right of its tab.
        observers.append(NotificationCenter.default.addObserver(
            forName: .surfaceOpensFile, object: nil, queue: .main) { [weak self] note in
            let session = note.userInfo?["session"] as? UUID
            let path = note.userInfo?["path"] as? String
            MainActor.assumeIsolated {
                guard let self, let session, let path, let tabID = self.store.tab(forSession: session),
                      let tab = self.model.tabs.first(where: { $0.id == tabID }) else { return }
                if self.ui.fileShown[tab.id]?.path != path { self.ui.toggleFile(path, for: tab) }
            }
        })
        // A web link's Open in preview (T5.21): the page beside the link's tab.
        observers.append(NotificationCenter.default.addObserver(
            forName: .surfaceOpensPreview, object: nil, queue: .main) { [weak self] note in
            let session = note.userInfo?["session"] as? UUID
            let url = note.userInfo?["url"] as? URL
            MainActor.assumeIsolated {
                guard let self, let session, let url, PreviewPolicy.allowed(url), let tabID = self.store.tab(forSession: session),
                      let tab = self.model.tabs.first(where: { $0.id == tabID }) else { return }
                if self.model.selectedTabID != tab.id { self.actions.perform(.tabFocus(tab.id)) }
                self.ui.showPreview(url, project: tab.projectID, for: tab)
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .surfaceShowsToast, object: nil, queue: .main) { [weak self] note in
            let surface = note.object as? SurfaceView
            let text = note.userInfo?["text"] as? String
            MainActor.assumeIsolated {
                guard let self, let surface, let text, surface.window === self.window else { return }
                self.actions.showToast(Toast(text: text))
            }
        })
        // The title bar laid out again moves the buttons back to the system's spot: with its own frame changed, or
        // (a layout's spot that doesn't grow it, P8.11) only the buttons'. They are placed on the next turn, once the
        // system's pass is over: placed inside it, the pass moved them back with no word. Placing them where they
        // already are moves nothing, so this never repeats itself.
        if let close = window.standardWindowButton(.closeButton), let titlebar = close.superview {
            for view in [titlebar, close] {
                view.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.placeTrafficLights()
                        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.placeTrafficLights() } }
                    }
                })
            }
        }
        placeTrafficLights()
    }

    // MARK: Chrome

    /// Glass on macOS 26 unless Reduce Transparency is on; the solid chrome color otherwise. The window is
    /// only see-through while it is glass.
    private var appearanceWatch: NSKeyValueObservation?

    private func applyChrome() {
        // A look that gives the window its own color makes it solid (L7): its words were held to that color, not
        // to whatever the desktop shows through glass.
        let look = Theme.contrasted(window.effectiveAppearance) ? nil : ui.shownLook
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let painted = look?.colors(dark: dark)?.slots[.chrome] != nil
        let isGlass = glass != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency && !painted
        glass?.isHidden = !isGlass
        window.isOpaque = !isGlass
        window.backgroundColor = isGlass ? .clear : look?.color(.chrome, own: Theme.chromeNS) ?? Theme.chromeNS
        if ui.glassChrome != isGlass {
            withAnimation(.easeOut(duration: 0.2)) { ui.glassChrome = isGlass }
        }
    }

    /// The traffic lights sit on the title row (the top bar's center line), the close button 16pt from the left
    /// edge. Kept there on resize, on leaving full screen and on key changes; the bar keeps a slot for them
    /// (`TopBar.lightsWidth`) with its sidebar toggle right after.
    private static let lightsCenterY = TitleRow.centerY
    private static let lightsLeft = TitleRow.lightsLeft

    private func placeTrafficLights() {
        guard !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let titlebar = close.superview else { return }
        let size = close.frame.size
        // A layout that says where its buttons sit (P8.11, herdr's `traffic_lights`, or herdr's own spot for a layout
        // that draws its own top or a system strip): the close button's top-left corner there.
        let said = ui.layout.root.titlebar?.closeOrigin
        let centerY = said.map { $0.y + size.height / 2 } ?? Self.lightsCenterY
        let left = said?.x ?? Self.lightsLeft
        // The titlebar is shorter than the row's center plus half a button: grow its container so the buttons
        // stay inside it (and clickable). Content under it keeps getting its clicks (full-size content view).
        let needed = (centerY + size.height / 2 + 4).rounded(.up)
        if let container = titlebar.superview, container.frame.height < needed {
            var frame = container.frame
            frame.origin.y = frame.maxY - needed
            frame.size.height = needed
            container.frame = frame
        }
        let step = max(mini.frame.minX - close.frame.minX, size.width + 6)
        let y = (titlebar.bounds.height - centerY - size.height / 2).rounded()
        for (i, button) in [close, mini, zoom].enumerated() {
            let origin = NSPoint(x: left + CGFloat(i) * step, y: titlebar.isFlipped
                                 ? centerY - size.height / 2 : y)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    private func show() {
        installMonitors()
        watchFirstResponder()
        // A switch `layout.json` made while Coral was closed, decided once: its theme is taken now, before the window
        // draws, and only when the switch will be said. Not in a safe start, which shows no layout of the folder.
        let safeStart = SafeStart.saysSo()
        let closed = safeStart ? nil : Self.switchWhileClosed.flatMap { ui.takeSwitchWhileClosed(from: $0) }
        Self.switchWhileClosed = nil
        // A theme of one side turns the window before it shows, not a moment after.
        if closed != nil { applyLook(animated: false) }
        #if DEBUG
        // `-CoralTerminalBackground 1` or `-CoralTerminalQuiet 1` (an agent looking at a build, `QuietRun`): the window
        // opened at launch goes under every other window; one the person opens later comes forward as always. Opened on top, it covered the person's own work while their app still had
        // the keyboard, and the next click meant for that work landed here and brought this app forward.
        if QuietRun.opensBehind {
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        #else
        window.makeKeyAndOrderFront(nil)
        #endif
        if safeStart { ui.showToast(Toast(text: SafeStart.words, seconds: 10)) }
        // The first run (`OnboardingFlow`) covers a window with no project yet.
        startOnboardingIfNeeded()
        #if DEBUG
        showSampleAgentSend()
        showSampleGitHub()
        #endif
        // `layout.json` named another layout while Coral was closed: a switch made elsewhere, said once. One word at a
        // time: safe start's first, then the switch, else an edit to one of Coral's own layout files kept as a layout
        // meanwhile (which stays unsaid for the next window when another word was said).
        if let closed { ui.say(closed) } else if !safeStart, let name = ui.yoursLayout.unsaidKeptEdit() { ui.layoutEditKept(name) }
        // The surface joins the window during the first layout pass; focus it after that.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.ui.focusTerminal() } }
    }

    /// T0.14: Chat reads a tab's file only while it shows, so a started agent no hook reached, never opened in Chat or
    /// Terminal-only, would stay "working". Every 2 s each such tab's file is checked (and read only when it changed),
    /// which reports its turns (`ChatStore.turnChanged`). Tabs whose hooks reach the host aren't touched.
    private func watchUnhookedTurns() {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkUnhookedTurns()
                self?.checkModels()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        turnTimer = timer
    }

    /// The model each header names, from the agent's own file: the open tab's and its pair's as they change, and any
    /// other tab's until it has one.
    private func checkModels() {
        let open = model.selectedTabID
        let pair = model.split(of: open)
        let held = ui.layout.isLists ? [] : ui.blockHolding.heldTabs
        for tab in model.tabs where tab.isAgent {
            guard tab.id == open || pair?.contains(tab.id) == true || held.contains(tab.id) || tab.model == nil else { continue }
            ui.chats.checkModel(tab.id)
        }
    }

    private func checkUnhookedTurns() {
        let now = Date()
        var unhooked: Set<String> = []
        for tab in model.tabs where tab.isAgent {
            guard let launch = model.launches[tab.id], !model.hasHostState(of: tab.id) else {
                ui.chats.stopTurnWatch(tab.id)
                continue
            }
            ui.chats.checkTurn(tab.id, kind: launch.kind, sessionID: launch.kind == .claudeCode ? launch.sessionID : nil,
                               folder: launch.workingFolder)
            guard launch.state == .started else { continue }
            unhooked.insert(tab.id)
            let since = unhookedSince[tab.id] ?? now
            unhookedSince[tab.id] = since
            noHooksCheck(tab, kind: launch.kind, since: since, now: now)
        }
        unhookedSince = unhookedSince.filter { unhooked.contains($0.key) }
    }

    /// T0.15: a Copilot, OpenCode or Antigravity tab no hook reached shows no state instead of a made-up "working"
    /// (Claude Code and Codex get theirs from their files, above). While Coral's hooks are off the header offers them (T3.5).
    private func noHooksCheck(_ tab: TabItem, kind: AgentKind, since: Date, now: Date) {
        guard !tab.noHooks, kind == .copilot || kind == .openCode || kind == .antigravity,
              now.timeIntervalSince(since) >= Self.noHooksAfter else { return }
        refreshHooklessKinds()
        actions.updateTab(tab.id) {
            $0.noHooks = true
            if $0.status == .working { $0.status = .idle }
        }
    }

    /// The agents a tab's header offers Coral's hooks for (`WorkspaceUI.hooklessKinds`), looked at again.
    private func refreshHooklessKinds() {
        let hooks = AgentHooks.default
        let kinds = hooks.isOn || !hooks.isAvailable ? [] : Set(AgentHooks.kinds.filter { !AgentHooks.coralIslandHooks($0) })
        if kinds != ui.hooklessKinds { withAnimation(Motion.standard) { ui.hooklessKinds = kinds } }
    }

    /// The agent hooks sheet's Turn on (T3.5): writes the files and the switch, then the launchers' files, and says
    /// how it went. Agents already running keep running without them.
    private func turnOnAgentHooks() {
        ui.closeHooksSheet()
        defer { refreshHooklessKinds() }
        do {
            try AgentHooks.default.setOn(true)
        } catch {
            actions.showToast(Toast(text: "Coral couldn't turn hooks on."))
            return
        }
        NotificationCenter.default.post(name: AgentHooks.changed, object: nil)
        Task { await AgentHooks.refreshForThisMac() }
        actions.showToast(Toast(text: "Hooks on for agents you start from now on."))
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        autoAwayTask?.cancel()
        autoAwayTask = nil
        StopTree.askers[ui.serial] = nil
        turnTimer?.invalidate()
        turnTimer = nil
        changesWindows.values.forEach { $0.close() }
        // History's panel (V1.2) stops following History and drawing versions with the window.
        ui.closeHistory(refocus: false)
        // A share goes with its window: the agent that asked hears "declined" now, not in 10 minutes.
        if let ask = ui.shareAsk { ui.closeShare(ask, refocus: false) }
        ui.galleryAsk?.cancel()
        ui.herdrAsk?.windowClosing()
        ui.herdrAsk = nil
        // What its layout's look held goes with the window, whether or not its views are told they left.
        LookFonts.shared.release(ObjectIdentifier(ui))
        LookThemes.shared.say(nil, by: ObjectIdentifier(ui), in: ui.yoursLayout.folder)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        responderObservation = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        closed?()
        closed = nil
        // A quit that keeps them (S.1) leaves every agent and shell as a crash would: they reattach next launch.
        if !WorkspaceWindow.terminating || QuitPlan.endsSessions {
            starter.endAll()
            store.endAll()
        }
        AgentLink.remove(self)
        Self.controllers.remove(self)
        // A consent card that was up here moves to the window in front.
        ModConsent.shared.windowClosed(ObjectIdentifier(ui))
        // A view's action that asked here is cancelled: what it asked about went with the window.
        ModActionAsks.shared.windowClosed(AnyHashable(ObjectIdentifier(ui)))
        // An agent's start that asked here (AS4) hears that the card was closed.
        AgentStartAsks.shared.windowClosed(AnyHashable(ObjectIdentifier(ui)))
        AgentAlerts.shared.refreshBadge()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        ui.shareAsk?.inKeyWindow = true
        ui.galleryAsk?.inKeyWindow = true
        ui.herdrAsk?.inKeyWindow = true
        ui.layoutArm.inKeyWindow = true
        ui.worktreeArm.inKeyWindow = true
        ModConsent.shared.windowBecameKey(ObjectIdentifier(ui))
        ModActionAsks.shared.windowBecameKey(AnyHashable(ObjectIdentifier(ui)))
        AgentStartAsks.shared.windowBecameKey(AnyHashable(ObjectIdentifier(ui)))
        // A window can open already in full screen, without the enter callbacks.
        ui.setFullScreen(window.styleMask.contains(.fullScreen))
        placeTrafficLights()
        ui.focusTerminal()
    }

    func windowDidResize(_ notification: Notification) {
        placeTrafficLights()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        ui.setFullScreen(true)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        ui.setFullScreen(false)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        ui.setFullScreen(false)
        placeTrafficLights()
    }

    /// The floor (P8.11) is measured against a screen: moved to another, or screens changed, it is applied again.
    func windowDidChangeScreen(_ notification: Notification) {
        applyFloor()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        applyFloor()
        placeTrafficLights()
    }

    func windowDidResignKey(_ notification: Notification) {
        ui.shareAsk?.inKeyWindow = false
        ui.galleryAsk?.inKeyWindow = false
        ui.herdrAsk?.inKeyWindow = false
        ui.layoutArm.inKeyWindow = false
        ui.worktreeArm.inKeyWindow = false
        ModConsent.shared.windowResignedKey(ObjectIdentifier(ui))
        ModActionAsks.shared.windowResignedKey(AnyHashable(ObjectIdentifier(ui)))
        AgentStartAsks.shared.windowResignedKey(AnyHashable(ObjectIdentifier(ui)))
        placeTrafficLights()
        ui.hideCard()
        ui.closeTopMenu()
        ui.closeSearch(refocus: false)
        // A sidebar drag doesn't outlive the window's focus: it goes back, and the rest of the gesture is ignored.
        ui.sidebarDrag.cancel(actions: actions)
    }

    func windowDidBecomeMain(_ notification: Notification) {
        placeTrafficLights()
    }

    func windowDidResignMain(_ notification: Notification) {
        placeTrafficLights()
    }

    // MARK: Settings (T1.6)

    /// Agents open in this window's real projects: started or starting from the card with their shell still
    /// alive, or reported working or waiting on you. Sample projects run nothing, so they never count.
    var runningAgents: Int {
        let real = Set(model.projects.filter { $0.folder != nil }.map(\.id))
        return model.tabs.count { tab in
            guard tab.isAgent, real.contains(tab.projectID) else { return false }
            if tab.status == .working || tab.status == .needsYou { return true }
            guard let launch = model.launches[tab.id], !store.endedTabs.contains(tab.id) else { return false }
            return launch.state == .started || launch.state == .starting
        }
    }

    /// Just before Settings' "Open new agents in" changes, pins this window's agent tabs to the old choice, so
    /// only tabs opened after it follow the new one.
    private func watchFaceDefault() {
        let settings = TerminalSettings.shared
        withObservationTracking { _ = settings.newAgentFace } onChange: { [weak self] in
            // Called on the main thread, before the new value lands.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ui.keepFaces(of: self.model.tabs.filter(\.isAgent).map(\.id), as: settings.newAgentFace)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.watchFaceDefault() } }
            }
        }
    }

    /// The window shows the layout in use and follows it (L9): another one chosen (the list, Settings, `layout.json`),
    /// Coral's own of the two swapped (Settings › Appearance › Tabs, T2.8), or the file of the one in use saved.
    /// The window follows its layout's look (L7, docs/36 §10.9). A look with one theme makes the window light or
    /// dark with it, whatever Settings say; any other leaves the app's own appearance. With Increase Contrast on a
    /// look's colors are off, and so is this. The change cross-fades, as a theme picked in Settings does.
    private func watchLook() {
        withObservationTracking {
            _ = ui.shownLook
        } onChange: { [weak self] in
            // Called before the new value lands: read it on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.applyLook(animated: true)
                    self.watchLook()
                }
            }
        }
    }

    /// The window follows the layout shown (P8.11): its buttons where its `titlebar` puts them (Coral's own spot for
    /// one that says none), and its smallest size the layout's floor.
    private func watchLayoutWindow() {
        applyFloor()
        withObservationTracking {
            _ = ui.layout
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.placeTrafficLights()
                    self.watchLayoutWindow()
                }
            }
        }
    }

    /// The window can't be made smaller than the layout shown is drawn whole at (decided 2026-11-24: a layout sets the
    /// floor; `LayoutRoom.floor`). Coral's own smallest window for a layout that fits it. A window smaller than a new
    /// floor grows to it from its top-left corner, kept on its screen.
    private func applyFloor() {
        // Finding one solves the tree a few hundred times: the last one found is kept (`LayoutRoom.floor`).
        // The file's, under any clicks over it: they are held to it (`LayoutClicks.problem`). One shown behind the list
        // of layouts is drawn at its own. Never more than the window's own screen has room for: on a smaller screen
        // than the one the floor was found for, the window keeps to its screen.
        let shown = ui.layoutPreview != nil ? ui.layout : ui.layoutAsFiled
        let floor = LayoutRoom.held(LayoutRoom.floor(shown) ?? LayoutRoom.smallest, to: window.screen?.visibleFrame.size)
        guard window.minSize != floor || window.frame.width < floor.width || window.frame.height < floor.height else { return }
        window.minSize = floor
        guard !window.styleMask.contains(.fullScreen) else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        guard content.width < floor.width || content.height < floor.height else { return }
        let grown = LayoutRoom.kept(window.frameRect(forContentRect: LayoutRoom.grown(content, to: floor)), on: window.screen?.visibleFrame)
        window.setFrame(grown, display: true, animate: window.isVisible && !Motion.reduce)
    }

    private func applyLook(animated: Bool) {
        let forced: Bool? = Theme.contrasted(NSApp.effectiveAppearance) ? nil : ui.shownLook?.forcesDark
        let appearance = forced.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
        if window.appearance?.name != appearance?.name {
            if animated, window.isVisible, !Motion.reduce,
               let layer = window.contentView?.superview?.layer {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.2
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(fade, forKey: "look")
            }
            window.appearance = appearance
        }
        applyChrome()
    }

    /// Coral's own sheets (Send Feedback, Add project, consent, a layout's ask, the worktree and hooks sheets).
    var sheetIsUp: Bool { ui.onboarding != nil || trustSheetIsUp }

    /// The sheets and cards of the trust layer, which show over the first run and keep their keys there.
    var trustSheetIsUp: Bool {
        window.attachedSheet != nil || starter.closing != nil || starter.worktreeAsk != nil || ui.hooksAsk != nil || ui.layoutAsk != nil
            || ui.restoreAgents != nil || ui.cloneAsk != nil || ui.feedbackAsk != nil || ui.crashAsk != nil || ui.shareAsk != nil || ui.galleryAsk != nil
            || ui.herdrAsk != nil || ModConsent.shared.asking(in: ObjectIdentifier(ui)) != nil
    }

    /// Whether an agent's question shows in the open tab, or in the side beside it.
    var askIsUp: Bool {
        var shown: [String] = []
        if let tab = model.selectedTab {
            shown.append(tab.id)
            if let pair = model.split(of: tab.id) { shown += [pair.left, pair.right] }
        }
        // A layout's blocks show their tabs' cards too (L12).
        if !ui.layout.isLists { shown += ui.blockHolding.heldTabs }
        return shown.contains { model.ask(for: $0) != nil }
    }

    /// Whether a window said the layout in use didn't load as it opened: once a run.
    private static var saidLayoutAtStart = false

    private func watchLayout() {
        let yours = ui.yoursLayout
        let refused = yours.problems
        let chose = yours.chosen
        let own = yours.own
        withObservationTracking {
            _ = yours.own
            _ = yours.chosen
            _ = yours.layouts
            _ = yours.problems
            _ = yours.keptEdits
        } onChange: { [weak self] in
            // Called before the new value lands: read it on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let was = self.ui.layoutAsFiled
                    let new = yours.shown
                    // A Debug sample layout (`-SampleLayout`) is no layout of the list: it stays until another is
                    // chosen.
                    let sample = !YoursLayout.isOwn(was.name) && yours.layouts[was.name] == nil && yours.chosen != was.name
                    if was != new, !sample || yours.chosen != chose || yours.own != own {
                        // What History itself wrote (an undo, a redo, a restore) is followed the usual way, with
                        // History's toast in place of the window's own; any other bytes get the window's (V1.1).
                        let history = PartHistory.shared
                        if was.name != new.name {
                            // Another layout. The window that chose it has shown it already and said so; one chosen
                            // elsewhere (`layout.json`, Settings with no window in front) is said as it is followed.
                            // The one in use gone from the folder is said too: Coral's own stands in. Coral's own
                            // of the two swapped in Settings › Appearance › Tabs is followed without a word.
                            if yours.chosen == was.name, !YoursLayout.isOwn(was.name) {
                                self.ui.setLayout(new)
                                self.ui.layoutLeft(quiet: history.wrote(layout: was.name))
                            } else if yours.chosen != chose, !yours.choseItself, !yours.chosenDidNotLoad {
                                self.ui.followChoice(new, title: yours.chosenEntry.named, quiet: history.wroteChoice())
                            } else {
                                self.ui.setLayout(new)
                            }
                        } else if yours.wroteItself(new.name) || YoursLayout.isOwn(new.name) {
                            // One of Coral's own writes was said by the window that made it: the others follow
                            // without a word.
                            self.ui.setLayout(new)
                        } else {
                            // A file Coral didn't write (an agent's save, an edit by hand): the window says what
                            // changed, with Undo, as it follows (P3.7).
                            self.ui.followFile(new, quiet: history.wrote(layout: new.name))
                        }
                    }
                    // A save of the layout this window shows was refused: the window looks the same, so it says so.
                    // And a layout named in use that was refused before it was named (G2: a misnamed file, then
                    // `layout.json` naming it): the window shows Coral's own and nothing else says why.
                    if let name = yours.chosen, let problem = yours.problems[name], problem != refused[name] || name != chose {
                        self.ui.layoutRefused()
                    }
                    // An edit to one of Coral's own files is a layout of its own now: said, so it isn't lost.
                    if self === Self.current, let name = yours.unsaidKeptEdit() { self.ui.layoutEditKept(name) }
                    self.watchLayout()
                }
            }
        }
    }

    // MARK: Add project

    /// Add project… (⇧⌘O, the project menu; T2.11, Figma K4): a Git link to clone, or Open a folder…. The field is
    /// left empty: the clipboard is never read without a paste. A start that needs a folder (`message`) goes straight
    /// to the folder panel.
    func showAddProject(message: String? = nil) {
        guard window.attachedSheet == nil, ui.cloneAsk == nil else { return }
        guard message == nil else { return showFolderPanel(message: message) }
        ui.closeOverlays(refocus: false)
        let ask = CloneAsk(text: "", parent: starter.homeStartFolder)
        ask.cancel = { [weak self] in self?.closeCloneAsk(refocus: true) }
        ask.openFolder = { [weak self] in
            self?.closeCloneAsk(refocus: false)
            self?.showFolderPanel()
        }
        ask.changeParent = { [weak self, weak ask] in
            guard let self, let ask else { return }
            self.pickCloneParent(for: ask)
        }
        ask.clone = { [weak self] ask in self?.clone(ask) }
        ui.cloneAsk = ask
        ui.announce("\(CloneSheet.title). Paste a Git link to clone it, or press Command O to open a folder.")
    }

    private func closeCloneAsk(refocus: Bool) {
        ui.cloneAsk = nil
        if refocus { ui.focusTerminal() }
    }

    /// Change…: where this clone goes, picked in a folder panel. Home's start folder stays as it is.
    private func pickCloneParent(for ask: CloneAsk) {
        guard window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.message = "Clone into this folder."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Use"
        panel.directoryURL = URL(fileURLWithPath: ask.parent)
        TrustSheets.run(panel, on: window) { [weak panel, weak ask] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel?.url, let ask else { return }
                ask.parent = Worktrees.canonical(url.path)
                ask.problem = nil
            }
        }
    }

    /// Clone (K5): `git clone` runs in a new Terminal in Home, in the folder it clones into, so a login, a 2FA ask
    /// or an error is right there to answer. Once it ends with the repo on disk, the repo opens as a project with a
    /// Terminal of its own (K3); if it doesn't, nothing was added and the Terminal shows why. A repo already there
    /// opens at once; another folder of that name stops it with a line under the field.
    private func clone(_ ask: CloneAsk) {
        guard let link = ask.link else { return }
        let parent = Worktrees.canonical(ask.parent)
        guard HomeStart.isFolder(parent) else {
            ask.problem = "\(Project.shownPath(parent)) isn't there anymore. Pick another with Change…."
            return
        }
        let target = (parent as NSString).appendingPathComponent(link.name)
        if FileManager.default.fileExists(atPath: target) {
            guard RepoProbe.isRepo(target) else {
                ask.problem = "\(Project.shownPath(parent)) already has a folder named \(link.name)."
                return
            }
            closeCloneAsk(refocus: false)
            openAsProject(target)
            return
        }
        closeCloneAsk(refocus: false)
        if model.allAvailable { actions.perform(.projectAll) }
        var placement = starter.placementInHome()
        placement.folder = parent
        guard let tab = starter.openTerminal(at: placement, title: "git clone") else { return }
        actions.updateTab(tab) { $0.detail = "cloning \(link.name)" }
        store.prepare(tab, folder: parent, line: link.command)
        clones[tab] = PendingClone(target: target, parent: parent, name: link.name)
    }

    /// A Home Terminal in the home folder with `command` (an agent's update, Figma UP3): run as it starts, or (`run`
    /// false) waiting at the prompt for the person's Return, as a `sudo` one does, so its password is typed by them.
    private func runInHome(_ command: String, title: String, run: Bool) -> Bool {
        if model.allAvailable { actions.perform(.projectAll) }
        var placement = starter.placementInHome()
        placement.folder = NSHomeDirectory()
        guard let tab = starter.openTerminal(at: placement, paste: run ? nil : command, title: title) else { return false }
        if run { store.prepare(tab, folder: NSHomeDirectory(), line: command) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// A repo on disk becomes a project (or opens, when it is one) with a new Terminal inside it. False when it
    /// couldn't (a sheet is up, the folder went).
    @discardableResult
    func openAsProject(_ folder: String) -> Bool {
        let path = Worktrees.canonical(folder)
        guard actions.perform(.projectAddFolder(path)),
              let id = model.projects.first(where: { $0.folder == path })?.id else { return false }
        actions.perform(.tabNewIn(project: id, terminal: true))
        return true
    }

    /// A clone's Terminal reported its folder (before a prompt). The first report is the prompt the clone was typed at;
    /// the next one comes once `git clone` ended, one way or the other.
    private func cloneHeard(tab: String, folder: String) {
        guard var clone = clones[tab] else { return }
        let session = store.session(of: tab)
        if clone.session == nil {
            clone.session = session
        } else if clone.session != session {
            // "Start a new shell" under it: the clone went with the old one.
            clones[tab] = nil
            actions.updateTab(tab) { $0.detail = "" }
            return
        }
        clone.reports += 1
        guard clone.reports >= 2 else {
            // The prompt it was typed at: it clones where the shell really is (a .zshrc may cd elsewhere).
            let here = Worktrees.canonical(folder)
            if here != clone.parent { clone.target = (here as NSString).appendingPathComponent(clone.name) }
            clones[tab] = clone
            return
        }
        clones[tab] = nil
        if RepoProbe.isRepo(clone.target) {
            actions.updateTab(tab) { $0.detail = "" }
            // Still on its tab: it opens. Moved on (or a sheet is up): the card under the tab offers it, so a clone
            // that ends minutes later never takes the keyboard.
            if model.selectedTabID == tab, canOpenTerminal, openAsProject(clone.target) { return }
            actions.setRepoOffer(RepoOffer(tabID: tab, folder: clone.target, cloned: true))
        } else {
            actions.updateTab(tab) { $0.detail = "clone failed" }
            actions.showToast(Toast(text: "Couldn't clone \(clone.name). Its Terminal says why."))
        }
    }

    /// The folder panel of Add project: a folder on this Mac opens as a project, its home showing with the task box
    /// focused.
    private func showFolderPanel(message: String? = nil) {
        guard window.attachedSheet == nil else { return }
        ui.closeOverlays(refocus: false)
        let panel = NSOpenPanel()
        if let message { panel.message = message }
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Add"
        TrustSheets.run(panel, on: window) { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel?.url else {
                    self?.ui.focusTerminal()
                    return
                }
                self.actions.addProject(folder: url.path)
                self.ui.showHome(focus: true)
            }
        }
    }

    // MARK: Changes windows (C)

    /// Opens the tab's changes window, or brings it forward; or closes it.
    private func changesWindow(for tabID: String, open: Bool) {
        if !open {
            changesWindows[tabID]?.close()
            return
        }
        if let existing = changesWindows[tabID] {
            existing.show()
            return
        }
        guard let tab = model.tabs.first(where: { $0.id == tabID }), let state = ui.changes(for: tab) else { return }
        let controller = ChangesWindowController(tab: tab, state: state, actions: actions, ui: ui)
        controller.onClose = { [weak self] in
            guard let self else { return }
            self.changesWindows[tabID] = nil
            self.ui.changesWindowClosed(tabID)
        }
        changesWindows[tabID] = controller
        controller.show()
    }

    // MARK: Keys and right-clicks

    private func installMonitors() {
        // Local monitors run on the main thread; the events never leave it.
        // A click or a scroll puts the tip away (a key does in `handleKey`). It never takes the event.
        if let tips = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel],
                                                       handler: { [weak self] event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ui.tips.dismissForInput()
                // A consent card's Allow counts a click only when its press came after the card armed (P2.5).
                if event.type == .leftMouseDown, event.window === self.window {
                    ModConsent.shared.mouseDown(in: ObjectIdentifier(self.ui))
                    ModActionAsks.shared.mouseDown(in: AnyHashable(ObjectIdentifier(self.ui)))
                    AgentStartAsks.shared.mouseDown(in: AnyHashable(ObjectIdentifier(self.ui)))
                }
            }
            return event
        }) { monitors.append(tips) }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated {
                guard let self, event.window === self.window, self.window.isKeyWindow else { return false }
                // A key typed into a terminal: the "Updated to" card goes a while after the typing starts.
                if self.window.firstResponder is SurfaceView { self.ratingNoticesTyping() }
                // A key typed into an agent's terminal: a mod's send isn't typed over it (I3).
                if let surface = self.window.firstResponder as? SurfaceView,
                   let tab = self.store.tab(forSession: surface.session) {
                    self.ui.chats.sends.keyPressed(in: tab)
                }
                return self.handleKey(event)
            }
            return used ? nil : event
        }) { monitors.append(keys) }
        if let clicks = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown], handler: {
            [weak self] event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated {
                guard let self, event.window === self.window else { return false }
                return self.handleClick(event)
            }
            return used ? nil : event
        }) { monitors.append(clicks) }
        // Last, so a press another monitor took never moves the window.
        if let drags = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], handler: {
            [weak self] event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated {
                guard let self, event.window === self.window else { return false }
                return self.windowDrag(event)
            }
            return used ? nil : event
        }) { monitors.append(drags) }
    }

    // MARK: Moving the window by a layout's block

    /// A press held back in a place that moves the window (P8.11, herdr's `window_drag`), until it is a drag or a
    /// click, with what the window showed when it was pressed.
    private var heldPress: (event: NSEvent, hold: LayoutDragHold)?

    /// What is over the layout now: nothing of Coral's, or a press is not the layout's.
    private var layoutCover: LayoutDragHold.Cover {
        .init(fullScreen: window.styleMask.contains(.fullScreen), sheet: sheetIsUp,
              modAsk: ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) != nil
                  || AgentStartAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) != nil,
              overlay: ui.overlaysOpen, picking: ui.pickMode || ui.partAsk != nil, toast: model.toast.map { AnyHashable($0.id) }, agentAsk: askIsUp)
    }

    /// A press in a layout's `window_drag` block or its system strip: held until the pointer moves `dragStart` points,
    /// then the window moves with it and the block never saw the press; let go before that, the same press goes on to
    /// the block, then the release, so what it draws there still clicks. A double-click does what the system's title
    /// bar does. Every event here is the person's own, passed on or not: nothing is made up.
    ///
    /// Never over the window's own buttons, Coral's pieces, a floating mod or anything of Coral's drawn over the
    /// layout (a card, a sheet, an ask, a menu, search): only a press that the layout's own drag place would get. And
    /// a release lands only on what was there at the press: a sheet that came up or a layout that changed while it
    /// was held drops the press (the security review: a card that armed during a hold never takes it).
    private func windowDrag(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            heldPress = nil
            let cover = layoutCover
            guard cover.leavesTheLayout, let frames = ui.shownFrames, let content = window.contentView, let frame = content.superview else { return false }
            // What the window itself would send the press to: the buttons and the title bar aren't the layout's.
            guard let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil)), hit.isDescendant(of: content) else { return false }
            let at = content.convert(event.locationInWindow, from: nil)
            let point = CGPoint(x: at.x, y: content.isFlipped ? at.y : content.bounds.height - at.y)
            guard frames.dragsWindow(at: point) else { return false }
            // The cards that count a press before they armed see this one as the other monitors do.
            ModConsent.shared.mouseDown(in: ObjectIdentifier(ui))
            ModActionAsks.shared.mouseDown(in: AnyHashable(ObjectIdentifier(ui)))
            AgentStartAsks.shared.mouseDown(in: AnyHashable(ObjectIdentifier(ui)))
            if event.clickCount == 2 {
                titleBarDoubleClick()
                return true
            }
            guard event.clickCount == 1 else { return false }
            heldPress = (event, LayoutDragHold(at: event.locationInWindow, frames: frames, cover: cover))
            return true
        case .leftMouseDragged:
            guard let held = heldPress else { return false }
            if held.hold.moves(to: event.locationInWindow) {
                heldPress = nil
                window.performDrag(with: held.event)
            }
            return true
        case .leftMouseUp:
            guard let held = heldPress else { return false }
            heldPress = nil
            // Something came up or moved while it was held: the press and its release go nowhere.
            guard held.hold.lands(frames: ui.shownFrames, cover: layoutCover) else { return true }
            // A click after all: the release goes back first in the queue, then the press is sent, so a control that
            // follows the mouse after a press finds its release waiting.
            NSApp.postEvent(event, atStart: true)
            window.sendEvent(held.event)
            return true
        default:
            return false
        }
    }

    /// What a double-click on a title bar does, as System Settings › Desktop & Dock says: zoom (fill), minimize or
    /// nothing.
    private func titleBarDoubleClick() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        default: window.performZoom(nil)
        }
    }

    /// A right-click (or ⌃-click) on a row opens the tab menu. A click in the changes pane takes the keyboard
    /// for its keys (`ChangesClicks`). Everything else goes on as usual.
    private func handleClick(_ event: NSEvent) -> Bool {
        let secondary = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard let view = window.contentView else { return false }
        let local = view.convert(event.locationInWindow, from: nil)
        let point = view.isFlipped ? local : CGPoint(x: local.x, y: view.bounds.height - local.y)
        if !secondary {
            // A click outside the sidebar ends its lists' keys. Inside it, a row's tap (on mouse-up) takes them
            // or moves them, so the ring doesn't blink off and on.
            let sidebar = LayoutColumns.band(ui.sidebarFrame, windowWidth: view.bounds.width, gap: WorkspaceView.gap)
            // Under the bar, or from the sidebar's own top where a tree starts it higher (Figma T2).
            let inSidebar = ui.layout.columns.contains(.sidebar) && ui.sidebarShown && sidebar.contains(point.x)
                && point.y > min(TopBar.height, ui.sidebarFrame.minY)
            if !inSidebar, !ui.stripFrame.contains(point) {
                ui.releaseListKeys()
            }
            ratingClick(at: point)
            if changesOnCanvas() != nil, ui.changesPaneFrame.contains(point) { ChangesClicks.release(window, for: event) }
            return false
        }
        let tab = ui.row(at: point)
        // A group header or a Projects row has its own menu (T2.5, R.8).
        let group = tab == nil ? ui.groupHeader(at: point) : nil
        let project = tab == nil && group == nil ? ui.projectRow(at: point) : nil
        switch Self.secondaryClick(onRow: tab != nil || group != nil || project != nil,
                                   sheetOpen: ui.onboarding != nil || starter.closing != nil || ui.hooksAsk != nil || ui.layoutAsk != nil || ui.shareAsk != nil || ui.galleryAsk != nil
                                       || ui.herdrAsk != nil || ModConsent.shared.asking(in: ObjectIdentifier(ui)) != nil
                                       || ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) != nil
                                       || AgentStartAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) != nil) {
        case .passOn:
            return false
        case .swallow:
            return true
        case .rowMenu:
            ui.closeOverlays()
            if let tab {
                menus.popContextMenu(for: tab, with: event)
            } else if let group {
                menus.popContextMenu(forGroup: group, with: event)
            } else if let project {
                menus.popContextMenu(forProject: project, with: event)
            }
            return true
        }
    }

    /// What a right-click (or ⌃-click) does.
    enum SecondaryClick: Equatable {
        /// The row's tab menu opens.
        case rowMenu
        /// Taken and dropped: the close worktree sheet (S6) holds the window, as it holds the keys.
        case swallow
        /// The usual handling.
        case passOn
    }

    /// Pure, so it is tested: a row's menu opens unless the S6 sheet shows; clicks off the rows go on.
    static func secondaryClick(onRow: Bool, sheetOpen: Bool) -> SecondaryClick {
        guard onRow else { return .passOn }
        return sheetOpen ? .swallow : .rowMenu
    }

    /// The window's shortcuts (screen 1). Returns true when the key was used; every other key reaches the
    /// terminal. Written against the default keys: a shortcut changed in Settings is read as its default first.
    private func handleKey(_ event: NSEvent) -> Bool {
        // The way home (⌃⌥⇧Esc, docs/36 §10.4) comes before everything: before the person's own shortcuts are read,
        // and before a sheet, a drag or a view of theirs that holds the keys. Held down, it runs once.
        if ResetKey.matches(keyCode: event.keyCode, modifiers: event.modifierFlags), PartsRunnerClient.isBuiltIn {
            if !event.isARepeat { ui.resetToDefault(settings: TerminalSettings.shared) }
            return true
        }
        // The first run holds every key while it shows, but the app's own (⌘Q, ⌘H, ⌘M, ⌘,). A trust card over it
        // keeps its own keys, below.
        if let flow = ui.onboarding, !trustSheetIsUp {
            return flow.handleKey(keyCode: event.keyCode, modifiers: event.modifierFlags, key: event.shortcutKey,
                                  isRepeat: event.isARepeat)
        }
        var mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // By the keyboard layout's own name for the key, as the menu bar reads it: ⌘K is the key marked K on a
        // Hebrew layout too (`KeyLayout`).
        var key = event.shortcutKey
        var keyCode = event.keyCode
        // ⌘. as pressed: the cards' own Dismiss (the Login Items card, a start banner), whatever keys Put away has.
        let dismissKey = mods == .command && key == "."
        var dotFreed = false
        if let pressed = KeyCombo(event: event) {
            switch ShortcutKeys.resolve(pressed, overrides: TerminalSettings.shared.shortcuts) {
            case .untouched:
                break
            case .freed:
                // ⌘. moved off Put away still dismisses a card below, then stops there.
                if dismissKey {
                    dotFreed = true
                    break
                }
                // Taken and dropped: passed on, the menu's own item for those keys (Close on ⌘W) would fire.
                return true
            case .command(let command):
                let keys = command.defaultCombo
                mods = ShortcutKeys.modifiers(keys)
                key = ShortcutKeys.character(keys)
                keyCode = ShortcutKeys.keyCode(keys.key) ?? keyCode
            }
        }
        // A page in the preview (T5.21) takes its own keys too.
        let typing = window.firstResponder is NSText || PreviewFocus.holds(window.firstResponder)
        let selected = model.selectedTabID
        ui.tips.dismissForInput()

        // The "Rate Coral Terminal" card, once clicked into, has the keys until a click elsewhere (Figma RV1 to RV4).
        // Never under a trust card, which holds them first.
        if !trustSheetIsUp, ratingTakes(event, mods: mods) { return true }

        // The message box's effort line or model list, while open.
        if !trustSheetIsUp, starter.closing == nil, ui.dialKeys?(event) == true { return true }

        // Esc while a tab or group is dragged in the sidebar puts it back (U.5), before anything else sees it.
        if keyCode == 53, ui.sidebarDrag.isActive || ui.sidebarDrag.frozen {
            if ui.sidebarDrag.frozen {
                ui.sidebarDrag.stopDemo(actions: actions, reset: false)
            } else {
                ui.sidebarDrag.cancel(actions: actions)
            }
            return true
        }

        // The close worktree sheet (S6) holds the keys while it shows: Esc cancels, ↵ (or Space) presses the
        // button with the ring, Tab and ⇧Tab move the ring. Other keys wait; ⌘ shortcuts (⌘Q) go on as usual.
        if starter.closing != nil {
            switch keyCode {
            case 53: starter.cancelClose()
            case 36, 76, 49:
                switch ui.closeSheetFocus {
                case .cancel: starter.cancelClose()
                case .remove: starter.closeRemovingWorktree()
                case .keep: starter.closeKeepingWorktree()
                }
            case 48: ui.moveCloseSheetFocus(mods.contains(.shift) ? -1 : 1)
            case 123: ui.moveCloseSheetFocus(-1)
            case 124: ui.moveCloseSheetFocus(1)
            default:
                if mods.contains(.command), key != "w" { return false }
            }
            return true
        }

        // A new worktree's ask (docs/42 item 1) holds them the same way: Esc is no. A setup's yes runs a command, so
        // it answers only once the card is armed (`CardArm`); a press before that starts the wait over.
        if let ask = starter.worktreeAsk {
            switch keyCode {
            case 53: starter.answerWorktreeAsk(ask.id, yes: false)
            // Space never runs a setup: a person typing elsewhere could press it before reading the command.
            case 49 where ask.isSetup: ui.worktreeArm.rearm()
            case 36, 76, 49:
                if ui.envSheetFocus == .copy, ask.isSetup, !ui.worktreeArm.canPress {
                    ui.worktreeArm.rearm()
                } else {
                    starter.answerWorktreeAsk(ask.id, yes: ui.envSheetFocus == .copy)
                }
            case 48, 123, 124:
                ui.moveEnvSheetFocus(keyCode == 123 || (keyCode == 48 && mods.contains(.shift)) ? -1 : 1)
                if ask.isSetup { ui.worktreeArm.rearm() }
            default:
                if mods.contains(.command), key != "w" { return false }
                // Any other key starts the wait over, as on the consent card.
                if ask.isSetup { ui.worktreeArm.rearm() }
            }
            return true
        }

        // The agent hooks sheet (T3.5) holds the keys the same way: Esc is Not now, ↵ presses the ringed button.
        if ui.hooksAsk != nil {
            switch keyCode {
            case 53: ui.closeHooksSheet()
            case 36, 76, 49:
                if ui.hooksSheetFocus == .turnOn { turnOnAgentHooks() } else { ui.closeHooksSheet() }
            case 48: ui.moveHooksSheetFocus(mods.contains(.shift) ? -1 : 1)
            case 123: ui.moveHooksSheetFocus(-1)
            case 124: ui.moveHooksSheetFocus(1)
            default:
                if mods.contains(.command), key != "w" { return false }
            }
            return true
        }

        // A crash report's ask (T8.3) holds the keys the same way: Esc is Don't send, ↵ or Space presses the ringed
        // control ("Show what's sent", Don't send or Send).
        if let crash = ui.crashAsk {
            switch keyCode {
            case 53: crash.dontSend()
            case 36, 76, 49: crash.press()
            case 48: crash.moveFocus(mods.contains(.shift) ? -1 : 1)
            case 123: crash.moveFocus(-1)
            case 124: crash.moveFocus(1)
            default:
                if mods.contains(.command), key != "w" { return false }
            }
            return true
        }

        // Restore agents? (T4.2) holds the keys the same way: ↵ restores what is checked, Esc is Not now, ↑ ↓ move,
        // ← → and Tab switch between the projects and their tabs, Space checks.
        if let restore = ui.restoreAgents {
            switch keyCode {
            case 53: restore.notNow()
            case 36, 76: restore.restore()
            case 49: restore.toggleFocused()
            case 48: restore.switchFocus()
            case 123: restore.focus(.projects)
            case 124: restore.focus(.tabs)
            case 125: restore.move(1)
            case 126: restore.move(-1)
            default:
                if mods.contains(.command), key != "w" { return false }
            }
            return true
        }

        // A mod's consent card (P2.5, Figma B2) holds the keys the same way: Esc is Don't allow and ↵ presses the
        // ringed button, but Allow is never answered by typing: a held ↵ answers nothing, Space never answers, and any
        // other key restarts the wait before Allow takes a press (`ModConsent.typed`). Tab and the arrows move the
        // ring. A layout ask that is up comes first: the trust layer draws one card at a time.
        if ui.layoutAsk == nil, let ask = ModConsent.shared.asking(in: ObjectIdentifier(ui)) {
            let consent = ModConsent.shared
            switch keyCode {
            case 53: consent.answer(allow: false, by: .key)
            case 36, 76:
                if event.isARepeat { consent.typed() } else { consent.press(by: .key) }
            // SW2: ← → on the chooser pick All projects or Some, as a radio group does; elsewhere they move the ring.
            case 48: consent.moveFocus(mods.contains(.shift) ? -1 : 1)
            // A `case a, b where` holds its condition for b alone: one test, inside, for both keys.
            case 123, 124:
                if ask.focus == .where { consent.chooseSome(keyCode == 124) } else { consent.moveFocus(keyCode == 124 ? 1 : -1) }
            default:
                consent.typed()
                if mods.contains(.command), key != "w" { return false }
            }
            return true
        }

        // An agent's first start in a project (AS4) holds the keys as a view's action ask does, never answered by Return
        // or Space: Esc is Don't allow, ⌘↩ (not held) Allow once the card has armed; any other key restarts the wait.
        if ui.layoutAsk == nil, ModConsent.shared.asking(in: ObjectIdentifier(ui)) == nil, ui.cloneAsk == nil, ui.feedbackAsk == nil,
           ui.shareAsk == nil, ui.galleryAsk == nil, ui.herdrAsk == nil, ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) == nil,
           AgentStartAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) != nil {
            let asks = AgentStartAsks.shared, here = AnyHashable(ObjectIdentifier(ui))
            switch keyCode {
            case 53: asks.answer(.deny, by: .key, in: here)
            case 36, 76:
                if mods == .command, !event.isARepeat { asks.answer(.allow, by: .key, in: here) } else { asks.typed(in: here) }
            default:
                asks.typed(in: here)
                if mods.contains(.command), key != "w" { return false }
            }
            return true
        }

        // A view's action that asks first (docs/39 section 3.3, Figma K3.1) holds the keys too, and is never answered by
        // Return or Space: Esc is Cancel, ⌘↩ (not held) the verb once the card has armed; any other key restarts the
        // wait (`ModActionAsks.typed`). The consent card, a layout ask and Add project come first: one card at a time.
        if ui.layoutAsk == nil, ModConsent.shared.asking(in: ObjectIdentifier(ui)) == nil, ui.cloneAsk == nil, ui.feedbackAsk == nil, ui.shareAsk == nil && ui.galleryAsk == nil, ui.herdrAsk == nil,
           ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) != nil {
            let asks = ModActionAsks.shared, here = AnyHashable(ObjectIdentifier(ui))
            switch keyCode {
            case 53: asks.answer(confirm: false, by: .key, in: here)
            case 36, 76:
                // Return alone, or held, never answers: only ⌘↩, once.
                if mods == .command, !event.isARepeat { asks.answer(confirm: true, by: .key, in: here) } else { asks.typed(in: here) }
            default:
                asks.typed(in: here)
                if mods.contains(.command), key != "w" { return false }
            }
            return true
        }

        // Install from the gallery (P8.4) holds the keys as an outside share does: Esc is Not now, Cancel or Close; ⌘↵
        // (not held) presses Install only once the card has armed, never ↵ alone, since any web page can open the card.
        // Any other key restarts that wait; only ⌘Q passes.
        if ui.layoutAsk == nil, ModConsent.shared.asking(in: ObjectIdentifier(ui)) == nil, let ask = ui.galleryAsk {
            switch keyCode {
            case 53: ask.cancel()
            case 36, 76:
                guard !event.isARepeat else { return true }
                if ask.installable { mods == .command && ask.canInstall ? ask.install() : ask.rearm() }
            default:
                ask.rearm()
                if mods == .command, key == "q" { return false }
            }
            return true
        }

        // Share… (P8.2) holds the keys: Esc is Not now or Close; ↵ (not held) presses the coral button, Share only once
        // the card has armed and `gh` said where it goes. Any other key is held and restarts that wait, as on the
        // consent card; only ⌘Q passes, so no other sheet opens under it. A share an agent outside Coral asked for
        // takes ⌘↵, never ↵ alone: it came up unasked, and a ↵ meant for the terminal must not push it (Figma D16.5).
        if ui.layoutAsk == nil, ModConsent.shared.asking(in: ObjectIdentifier(ui)) == nil, let ask = ui.shareAsk {
            switch keyCode {
            case 53: ask.cancel()
            case 36, 76:
                guard !event.isARepeat else { return true }
                switch ask.phase {
                case .checked(let summary) where summary.ready && ask.asker != nil && mods != .command: ask.rearm()
                case .checked(let summary): summary.ready ? ask.share() : ask.askToFix()
                case .shared, .failed: ask.cancel()
                case .checking, .pushing: break
                }
            default:
                ask.rearm()
                if mods == .command, key == "q" { return false }
            }
            return true
        }

        // Bring in from herdr (P8.8, Figma D17) holds the keys: Esc is Cancel or Not now. On the field, typing, ↵ (Next)
        // and the editing keys go to the field, and ⌘O chooses a file or folder. On the list, ↑ ↓ and Tab move the ring
        // and ↵ chooses. Build it and Add answer ↵ (not held) only once the card has armed; any other key restarts that
        // wait. Only ⌘Q passes on the cards.
        if ui.layoutAsk == nil, ModConsent.shared.asking(in: ObjectIdentifier(ui)) == nil, let ask = ui.herdrAsk {
            if keyCode == 53 {
                ask.cancel()
                return true
            }
            switch ask.phase {
            case .entry:
                if mods == .command, key == "o" {
                    ask.chooseFile()
                    return true
                }
                // Only the sheet's own field takes the rest (typing, ↵, ⌘V): while Next reads, or with the field not
                // holding the keys, nothing typed reaches the terminal behind.
                let inField = (window.firstResponder as? NSTextView)?.isFieldEditor == true && !ask.fetching
                if mods == .command, key == "q" { return false }
                return !inField || (mods.contains(.command) && key == "w")
            case .pick:
                switch keyCode {
                case 125: ask.moveFocus(1)
                case 126: ask.moveFocus(-1)
                case 48: ask.moveFocus(mods.contains(.shift) ? -1 : 1)
                case 36, 76: if !event.isARepeat { ask.chooseFocused() }
                default: if mods == .command, key == "q" { return false }
                }
            case .recipe, .adding, .run, .cantRun:
                switch keyCode {
                case 36, 76:
                    guard !event.isARepeat else { return true }
                    ask.pressStop()
                // The chooser (D18.1): ← All, → Some, while the ring is on it; Space ticks a ringed project, and
                // never presses the yes.
                case 123 where ask.stop == "where": ask.chooseSome(false)
                case 124 where ask.stop == "where": ask.chooseSome(true)
                case 49 where ask.stop?.hasPrefix("place:") == true: if !event.isARepeat { ask.pressStop() }
                case 48:
                    // Tab walks the card's stops (Read all, the agent, Not now, the yes): every control by keyboard.
                    ask.moveStop(mods.contains(.shift) ? -1 : 1)
                default:
                    ask.rearm()
                    if mods == .command, key == "l", case .recipe = ask.phase {
                        withAnimation(Motion.standard) { ask.showAll = true }
                        return true
                    }
                    if mods == .command, key == "q" { return false }
                }
            case .refused:
                if keyCode == 36 || keyCode == 76, !event.isARepeat { ask.cancel() }
                if mods == .command, key == "q" { return false }
            case .unfixed:
                if keyCode == 36 || keyCode == 76, !event.isARepeat { ask.copyFindings() }
                if mods == .command, key == "q" { return false }
            case .noAgent, .checking, .reading:
                if mods == .command, key == "q" { return false }
            }
            return true
        }

        // A layout from someone else, asked about before it is used (L9, Figma Z3), holds the keys the same way:
        // Esc is Not now, ↵ or Space presses the ringed button.
        if ui.layoutAsk != nil {
            // `layoutAskKey`: Use it only once armed, never on a repeat, Space presses nothing (P8.8 review).
            if !ui.layoutAskKey(keyCode, isRepeat: event.isARepeat, shift: mods.contains(.shift)),
               mods.contains(.command), key != "w" { return false }
            return true
        }

        // Add project (T2.11, Figma K4), drawn under a layout ask and a consent card, so after them: Esc cancels and
        // ⌘O opens a folder instead. Typing, ↵ (Clone), ⌘V and the other editing keys go to its field. ⌘W is held, as
        // the other sheets hold it, so the window never closes under the sheet.
        // Send Feedback (K3+++): Esc is Cancel, ⌘↩ is Send; the rest is typing.
        if let ask = ui.feedbackAsk {
            if keyCode == 53 {
                ask.cancel()
                return true
            }
            if mods == .command, keyCode == 36 || keyCode == 76 {
                if ask.canSend { ask.send() }
                return true
            }
            return mods.contains(.command) && key == "w"
        }
        if let ask = ui.cloneAsk {
            if keyCode == 53 {
                ask.cancel()
                return true
            }
            if mods == .command, key == "o" {
                ask.openFolder()
                return true
            }
            return mods.contains(.command) && key == "w"
        }

        // A floating panel a mod opened (`yours.open`, herdr's dialog) holds the keys until the tab has them back: Esc
        // closes it, as its × does. Never while the tab, or a field anywhere, has the keys: Esc is theirs then.
        // Only while nothing took the keys since it opened (the window itself holds them); any other key, or the
        // keys anywhere else, ends that, and the tab gets them back.
        if let id = ui.floatingKeys {
            let held = window.firstResponder === window
            ui.releaseFloatingKeys()
            if held, keyCode == 53, mods.isEmpty, ui.yoursDrag == nil, ui.peek == nil, ui.historyPanel == nil,
               ui.layoutList == nil, ui.topMenu == nil, ui.floatingIsShown(id) {
                ui.closeFloating(id)
                ui.focusTerminal()
                return true
            }
            if held { ui.focusTerminal() }
        }
        // A view of the person's own is being carried (D16): Esc puts it back.
        if keyCode == 53, ui.yoursDrag != nil {
            ui.cancelYoursDrag()
            return true
        }
        // Peek (K3+): ⌘↩ opens its tab; any other key (Esc, Return alone, a letter) closes it and goes nowhere, so
        // nothing typed while it shows lands in the tab under it.
        if let peek = ui.peek {
            ui.closePeek()
            if keyCode == 36 || keyCode == 76, mods == [.command] { actions.perform(.tabFocus(peek.tab)) }
            return true
        }
        // History (V1.2, Figma H2) holds the keys while it shows: ↑ ↓ pick a change, ↵ runs its button, Space reads
        // its Before and After, Esc closes. ⌘Z and ⇧⌘Z go on to the window as always; any other ⌘ key closes it and
        // runs. Nothing typed reaches the tab under it.
        if let panel = ui.historyPanel {
            switch keyCode {
            case 53: return panel.key(.escape)
            case 36, 76: return panel.key(.enter)
            case 125: return panel.key(.down)
            case 126: return panel.key(.up)
            case 49 where mods.isEmpty: return panel.key(.space)
            default:
                guard mods.contains(.command) else { return true }
                if key != "z" { ui.closeHistory(refocus: false) }
            }
        }
        // The list of layouts (⌃⇧L, L9, Figma Z2) holds the keys while it shows: ↑ ↓ show a layout in the window
        // behind, ↵ keeps it, Esc goes back. Its own keys close it. A ⌘ shortcut closes it and runs.
        if ui.layoutList != nil {
            var taken = true
            switch keyCode {
            case 53: ui.closeLayoutList()
            case 36, 76: ui.keepLayoutList()
            case 125: ui.moveLayoutList(1)
            case 126: ui.moveLayoutList(-1)
            case 48: ui.moveLayoutList(mods.contains(.shift) ? -1 : 1)
            default:
                if mods == [.control, .shift], key == "l" {
                    ui.closeLayoutList()
                } else if mods.contains(.command) {
                    ui.closeLayoutList(refocus: false)
                    taken = false
                }
            }
            if taken { return true }
        } else if mods == [.control, .shift], key == "l", PartsManager.shared.isAvailable {
            actions.perform(.layoutChoose)
            return true
        }
        // Make it yours (P3.3): the request box's field and pick mode come next.
        if askTakes(keyCode: keyCode, mods: mods) { return true }
        if mods == [.command, .shift], key == "e", PartsManager.shared.isAvailable {
            actions.perform(.yoursPick)
            return true
        }
        if ui.pickMode, pickTakes(keyCode: keyCode, mods: mods) { return true }
        // ⌥⌘F: every floating panel of the person's own goes, or comes back (P4.1).
        if mods == [.command, .option], key == "f", PartsManager.shared.isAvailable {
            actions.perform(.yoursFloating)
            return true
        }

        // The floating composer (B1) holds the keys while it shows, before the ask card and the lists, so a
        // digit typed in its task box never answers the open tab's card: Esc and ⌘N close it, ⌘1 closes it and
        // shows Overview, ⌘W and ⌘T close it first (the next press acts), Tab walks its chips. ⌘K, ⇧⌘F and
        // ⇧⌘O close it and go on; the ⌘0 keys go on with it open. Every other key types in its box. While its
        // card's copy flies (a start in flight) every key without ⌘ is taken and dropped, so none reaches the
        // hidden box or the open tab's card; ⌘ shortcuts work as usual, but for a second ⌘N.
        if ui.composerShown {
            if composerTakes(event, mods: mods, key: key) { return true }
            if !ui.composerLifted {
                guard let closes = Self.composerKeyGoesOn(keyCode: keyCode, mods: mods, key: key) else {
                    return false
                }
                if closes { ui.hideComposer(refocus: false) }
            }
        }

        // ⌘↵ in the SQL editor is Run (SQ2), before an ask card's own ⌘↵: it goes where the keys are. A key held down
        // runs it once.
        if mods == .command, keyCode == 36 || keyCode == 76, let editor = window.firstResponder as? SettingsTextView,
           let run = editor.onRun {
            if !event.isARepeat { run() }
            return true
        }

        // Hand off (T5.14) on the open tab, when nothing text-like or the terminal holds the keys: ⇧H asks for the note;
        // while it is written Esc cancels; on the card ↵ starts, E edits the note, Esc puts it away.
        if handoffTakes(keyCode: keyCode, mods: mods, key: key, typing: typing) { return true }
        if limitCardTakes(keyCode: keyCode, mods: mods, typing: typing) { return true }

        // ⌘T: right after the open tab, from anywhere (the home too), unless a sheet is up. A plain Terminal unless
        // Settings' "+ and ⌘T open" asks for an agent.
        if mods == .command, key == "t" {
            actions.perform(.tabNew)
            return true
        }
        // ⌥⌘T: a Terminal in Home's start folder from any project (T2.11), All showing it.
        if mods == [.command, .option], key == "t" {
            actions.perform(.terminalHome)
            return true
        }
        // ⇧⌘T: the last closed tab back (T4.3), again and again down the list. Nothing closed: nothing happens.
        if mods == [.command, .shift], key == "t" {
            actions.perform(.tabReopen(nil))
            return true
        }

        // ⌘D: a new Terminal beside the open tab, as one pair (T1.2), even while typing, like ⌘T. Goes on when no tab
        // is on screen.
        if mods == .command, key == "d", actions.perform(.splitNew(nil)) { return true }

        // ⇧⌘O: Add project…, from anywhere.
        if mods == [.command, .shift], key == "o" {
            actions.perform(.projectAdd)
            return true
        }

        // Run a saved command (⇧⌘R, T2.14): from anywhere; the same key closes it. While it shows its keys come first.
        if mods == [.command, .shift], key == "r" {
            if ui.runShown { ui.closeRun() } else { actions.perform(.commandRun) }
            return true
        }
        if ui.runShown, runTakes(event, mods: mods, key: key) { return true }

        // The box opens from anywhere, the composer too: ⌘K with actions, ⇧⌘F for search only. The same key closes
        // it; the other one switches it.
        if (mods == .command && key == "k") || (mods == [.command, .shift] && key == "f") {
            let commands = key == "k"
            if !ui.searchShown {
                actions.perform(commands ? .searchOpen : .searchFind)
            } else if ui.searchCommands == commands && ui.searchStep == nil {
                ui.closeSearch()
            } else {
                ui.setSearchCommands(commands)
            }
            return true
        }
        // While it is open its keys come first: Esc closes it, ↑ ↓ move the highlight, ↵ opens the highlighted
        // result, ⌘↵ resumes a session. Every other key types in its field or goes on as usual.
        if ui.searchShown, searchTakes(event, mods: mods) { return true }

        // All code (⇧⌘C, T5.4) over an agent tab's chat; the same key closes it. While it shows its keys come
        // first: Esc closes, ↑ ↓ pick, ↵ copies, ⌘O opens, ⌘↵ runs in shell, ⌥↵ shows in chat.
        if mods == [.command, .shift], key == "c", !ui.homeShown, !ui.connectionsShown, let tab = model.selectedTab,
           tab.isAgent, !ui.isTerminalOnly(tab.id) {
            ui.toggleAllCode(for: tab)
            return true
        }
        if ui.allCodeShown {
            // Only while it shows: over the home, or after a switch to Terminal, it closes and the key goes on.
            if ui.homeShown || ui.connectionsShown || ui.face(for: model.selectedTab) != .chat {
                ui.closeAllCode(refocus: false)
            } else if allCodeTakes(event, mods: mods, key: key) {
                return true
            }
        }

        // Esc while Mark is on stops it, wherever the keys are: a page that keeps Esc to itself can't hold Mark on.
        if keyCode == 53, mods.isEmpty, !ui.homeShown, let tab = model.selectedTab, let preview = ui.previewShown[tab.id], preview.marking {
            preview.stopMarking()
            return true
        }
        // ⇧⌘M: Mark, while a preview shows on the right (T5.21).
        if mods == [.command, .shift], key == "m", !ui.homeShown, let tab = model.selectedTab, let preview = ui.previewShown[tab.id] {
            preview.toggleMarking()
            return true
        }
        // ⌥⌘I: the preview's Network and Console drawer (T5.21 phase 3), as a browser's inspector key.
        if mods == [.command, .option], key == "i", !ui.homeShown, let tab = model.selectedTab, ui.previewShown[tab.id] != nil {
            ui.togglePreviewDrawer(for: tab)
            return true
        }
        // ⇧⌘M: Copy as Markdown, while a Markdown file shows on the right.
        if mods == [.command, .shift], key == "m", !ui.homeShown, let tab = model.selectedTab,
           let doc = ui.fileShown[tab.id], doc.isMarkdown, doc.state == .loaded {
            if let note = doc.copy() { ui.showToast(Toast(text: note)) }
            return true
        }
        // Esc closes the Markdown file on the right when nothing text-like holds the keys and no dropdown is open.
        if keyCode == 53, mods.isEmpty, !typing, ui.topMenu == nil, !ui.homeShown, let tab = model.selectedTab,
           ui.fileShown[tab.id] != nil, !(window.firstResponder is SurfaceView) {
            ui.closeFile(for: tab)
            return true
        }
        // The same for a project's environment variables.
        if keyCode == 53, mods.isEmpty, !typing, ui.topMenu == nil, !ui.homeShown, let tab = model.selectedTab,
           let env = ui.envShown[tab.id], env.add == nil, !(window.firstResponder is SurfaceView) {
            ui.closeEnv(for: tab)
            return true
        }
        // The same for saved commands, outside the Save form.
        if keyCode == 53, mods.isEmpty, !typing, ui.topMenu == nil, !ui.homeShown, let tab = model.selectedTab,
           let commands = ui.commandsShown[tab.id], commands.draft == nil, !(window.firstResponder is SurfaceView) {
            ui.closeCommands(for: tab)
            return true
        }
        // The same for the preview (T5.21): Esc leaves Focus first, then closes it. A page holding the keys keeps its Esc.
        if keyCode == 53, mods.isEmpty, !typing, ui.topMenu == nil, !ui.homeShown, let tab = model.selectedTab,
           ui.previewShown[tab.id] != nil, !(window.firstResponder is SurfaceView) {
            if ui.previewShown[tab.id]?.marking == true {
                ui.previewShown[tab.id]?.stopMarking()
            } else if ui.previewFocused.contains(tab.id) {
                ui.togglePreviewFocus(for: tab)
            } else {
                ui.closePreview(for: tab)
            }
            return true
        }
        // The same for the SQL editor.
        if keyCode == 53, mods.isEmpty, !typing, ui.topMenu == nil, !ui.homeShown, let tab = model.selectedTab,
           ui.sqlShown[tab.id] != nil, !(window.firstResponder is SurfaceView) {
            ui.closeSQL(for: tab)
            return true
        }
        // The same for a Part on the right, unless the Part's own area has the keys (Esc there is the window's).
        if keyCode == 53, mods.isEmpty, !typing, ui.topMenu == nil, !ui.homeShown, let tab = model.selectedTab,
           ui.partShown[tab.id] != nil, ui.changesShown[tab.id] != .pane, ui.changesShown[tab.id] != .full,
           !(window.firstResponder is SurfaceView) {
            ui.closePart(for: tab)
            return true
        }

        // An open top bar dropdown comes next: Esc closes it, ↑ ↓ move its highlight, ↵ opens the highlighted
        // row. Any other key closes it and goes on as usual.
        // A view of the person's own under its chip (P4.1): Esc closes it; every other key without ⌘ is the view's,
        // as it would be in any slot that has the keyboard, and never reaches the tab under it or its ask card.
        if case .yours = ui.topMenu {
            if keyCode == 53 {
                ui.closeTopMenu()
                ui.focusTerminal()
                return true
            }
            // The keyboard is not in the view (it never loaded, or something else took it since): the terminal or
            // the message box would get the key with the view still open over it. It closes first, as Coral's own
            // dropdowns do, and the key is dropped: nothing typed for the view lands in a prompt.
            if window.firstResponder is SurfaceView || window.firstResponder is ComposerTextView {
                ui.closeTopMenu()
                return true
            }
            if !mods.contains(.command) { return false }
            ui.closeTopMenu()
            // ↵ and ⌫ with ⌘ answer the ask card under it: never in the keypress that closed the view.
            if [36, 76, 51].contains(keyCode) { return true }
        }
        if let menu = ui.topMenu {
            let rows = TopBar.rows(for: menu, model: model, ui: ui)
            switch keyCode {
            case 53:
                ui.closeTopMenu()
                return true
            case 125 where mods.isEmpty, 126 where mods.isEmpty:
                let step = keyCode == 125 ? 1 : -1
                ui.keyboardNavigatedAt = Date()
                let next = min(max(ui.topMenuSelection + step, 0), max(rows.count - 1, 0))
                if next != ui.topMenuSelection { withAnimation(Motion.hover) { ui.topMenuSelection = next } }
                return true
            case 36 where mods.isEmpty, 76 where mods.isEmpty:
                // The Usage card's first-time ask: ↵ is its Show usage, as the key on the button says.
                if menu == .usage, !TerminalUsage.app.consented {
                    TerminalUsage.app.consent()
                } else if menu == .updates, TerminalAgentUpdates.app.offersUpdateAll {
                    // The Updates card: ↵ is its Update all, as the key on the button says.
                    TerminalAgentUpdates.app.updateAll()
                } else if rows.isEmpty {
                    ui.closeTopMenu()
                } else {
                    TopBar.open(rows[min(max(ui.topMenuSelection, 0), rows.count - 1)], in: menu, actions: actions, ui: ui)
                }
                return true
            default:
                ui.closeTopMenu()
            }
        }

        // A sheet on a secret's page (C2e, C2f) first, even while its field has the keys: Esc cancels it, ↵ does
        // what it asks. Other keys go on as usual.
        if ui.connectionsShown, ui.connectionsDetail != nil, let sheet = ui.connectionsSheet, !ui.searchShown {
            if keyCode == 53 {
                sheet.cancel()
                return true
            }
            if mods.isEmpty, keyCode == 36 || keyCode == 76 {
                sheet.confirm()
                return true
            }
        }

        // The Connections page (C1, C2, C4), before the hidden tab's ask card: Esc and ⌘[ leave a permissions page
        // for the list, Esc closes the list, ↵ says yes to the first-time ask. ⌘W closes the page, never the tab
        // under it. Other keys go on as usual. Not while a rename's field or a sidebar list has the keys: their ↵
        // must never say yes to reading this Mac.
        if ui.connectionsShown, !ui.searchShown, !typing, ui.listKeys == nil {
            let store = ui.connections
            switch keyCode {
            case 53 where ui.connectionsDetail != nil:
                // On a permissions page (C2), Esc goes back to the list first.
                ui.hideConnectionDetail()
                return true
            case 53:
                ui.hideConnections()
                ui.focusTerminal()
                return true
            case _ where mods == .command && key == "[" && ui.connectionsDetail != nil:
                ui.hideConnectionDetail()
                return true
            case 36 where mods.isEmpty && !store.mayCheck, 76 where mods.isEmpty && !store.mayCheck:
                withAnimation(Motion.standard) { store.consent() }
                if let path = model.selectedProject?.path { store.check(path) }
                return true
            default:
                if mods == .command, key == "w" {
                    ui.hideConnections()
                    ui.focusTerminal()
                    return true
                }
            }
        }

        // A sidebar list clicked last has the keys (Mail, Finder), before the open tab's card (5k): ↑ ↓ move in
        // it, on past a tab that needs you; ↵ goes in (to the card or the agent's screen on such a tab); Esc
        // leaves. Any other key ends it and goes on as usual, so a letter typed reaches the open tab and a digit
        // its card. Not while an input method is composing.
        if ui.listKeys != nil, (window.firstResponder as? NSTextView)?.hasMarkedText() != true {
            // BG-A: → shows what a tab left running after its turn ended, ← hides it.
            if ui.listKeys == .tabs, mods.isEmpty, keyCode == 123 || keyCode == 124,
               let tab = model.selectedTab, tab.inBackground ?? tab.leftOpen != nil {
                if keyCode == 124 { ui.showCardFromKeys(tab.id) } else { ui.hideCard() }
                return true
            }
            if ui.hoverCardTabID != nil { ui.hideCard() }
            switch WorkspaceUI.listAction(keyCode: keyCode, mods: mods) {
            case .move(let step):
                ui.moveInList(step, actions: actions)
                return true
            case .enter:
                ui.enterList(actions: actions)
                return true
            case .leave:
                ui.releaseListKeys()
                return true
            case .release:
                ui.releaseListKeys()
            }
        }

        // The Login Items card (T0.13), before everything else, from anywhere: ⌘⏎ keeps the agents running while it
        // counts down, ⌘. dismisses it once it is done. A ⌘⏎ meant for an ask card's Allow then keeps the agents
        // instead, which is harmless; the other way round would approve something the user didn't look at.
        if mods == .command, keyCode == 36 || keyCode == 76, case .warn? = HostStop.shared.phase {
            HostStop.shared.keep()
            return true
        }
        if dismissKey, HostStop.shared.isDone {
            HostStop.shared.dismiss()
            ui.focusTerminal()
            return true
        }
        // The message box's / menu and blanks (T5.12) keep ↑ ↓ ↵ ⌘↵ Tab Esc while they show, before the card.
        if let box = window.firstResponder as? ComposerTextView, box.takesKey(event) { return true }
        // The open tab's ask card, before every other key (U.4): which keys it may have is `AskKeyRoute`'s.
        if askCardTakes(event) { return true }
        // Esc the card didn't use gives the keys back to the tab's row in the sidebar (5k). It never answers.
        if keyCode == 53, mods.isEmpty, cardEscapeGoesToList() {
            ui.takeListKeys(.tabs)
            return true
        }

        // The open tab's changes (U.6), after the card, which keeps ⌥D for its own diff: ⌥D shows or hides
        // them, ⌥⇧D opens their window. Not while the search box or a rename has the keyboard.
        if key == "d", mods == .option || mods == [.option, .shift], !ui.homeShown, !ui.connectionsShown,
           let tab = model.selectedTab, ui.changes(for: tab) != nil, !typing || window.firstResponder is ComposerTextView {
            ui.hideCard()
            if mods == .option { ui.toggleChanges(for: tab) } else { ui.popOutChanges(for: tab) }
            if changesOnCanvas() != nil { window.makeFirstResponder(nil) }
            return true
        }
        // With the pane or B showing and nothing text-like holding the keyboard, its keys come first.
        if let (tab, state) = changesOnCanvas(), !typing, !(window.firstResponder is SurfaceView),
           ChangesKeys.handle(event, state: state, escape: { changesEscape(tab) }, send: {
               actions.showToast(Toast(text: Toast.sampleSendText, changesTab: tab.id))
           }) {
            return true
        }

        // ⌃1 to ⌃9: projects. ⌃0: All.
        if mods == .control, let digit = Int(key), (0...9).contains(digit) {
            actions.perform(digit == 0 ? .projectAll : .projectJump(digit))
            if !typing { ui.focusTerminal() }
            return true
        }
        // ⌃Tab, ⌃⇧Tab: next and previous tab.
        if keyCode == 48, mods == .control || mods == [.control, .shift] {
            ui.hideHome()
            actions.perform(mods.contains(.shift) ? .tabPrevious : .tabNext)
            return true
        }
        // ⌃⌘← ⌃⌘→: back and forward through the tabs opened, even while typing.
        if keyCode == 123 || keyCode == 124, mods == [.control, .command] {
            ui.hideHome()
            actions.perform(keyCode == 123 ? .tabBack : .tabForward)
            return true
        }
        // ⌘0 Actual Size (K3+++, as in every Mac terminal), ⌥⌘0 inspector, ⌃⌘0 focus (both). ⌃⌘S sidebar.
        if keyCode == 29 {
            switch mods {
            case .command: return actions.perform(.appZoomReset)
            case [.command, .option]: actions.perform(.inspectorToggle)
            case [.command, .control]: actions.perform(.focusToggle)
            default: return false
            }
            return true
        }
        if mods == [.command, .control], key == "s" {
            actions.perform(.sidebarToggle)
            return true
        }
        // ⌘+ and ⌘−: the open tab's text (K3+++). ⌘+ is the = key, with or without ⇧, or a layout's own + key.
        if mods == .command || mods == [.command, .shift], key == "=" || key == "+" {
            return actions.perform(.appZoomIn)
        }
        if mods == .command, key == "-" {
            return actions.perform(.appZoomOut)
        }
        // ⌘F: the open tab's find bar (K3+++, Figma FD1); ⌘G and ⇧⌘G step while it shows. Not from a field of
        // Coral's own (the find bar's field takes ⌘G itself) nor on the Chat face (later).
        if mods == .command, key == "f", !typing || window.firstResponder is ComposerTextView {
            return actions.perform(.terminalSearch(nil))
        }
        if key == "g", mods == .command || mods == [.command, .shift], let selected, ui.finds[selected] != nil {
            FindBarSteps.step(selected, back: mods.contains(.shift), ui: ui, store: store)
            return true
        }
        // ⌘N: New agent (the floating composer over the open tab). ⌘1: Overview.
        if mods == .command, key == "n" {
            actions.perform(.agentNew)
            return true
        }
        if mods == .command, key == "1" {
            actions.perform(.overview)
            if !typing { ui.focusTerminal() }
            return true
        }
        // ⇧⌘I: the open tab's pasted images in the inspector (T5.7). Goes on when it has none.
        if mods == [.command, .shift], key == "i", actions.perform(.imagesShow) { return true }
        // ⌃⇧⌘S: Screenshot anywhere (T5.21 phase 4). `ScreenshotKey` hears it first in every app; this is for when
        // another app holds the combination.
        if mods == [.command, .shift, .control], key == "s", actions.perform(.screenshotTake) { return true }
        // ⌘E: the agent tab's other face. Works from the terminal and while typing in the message box.
        if mods == .command, key == "e", !ui.homeShown, !ui.connectionsShown, let tab = model.selectedTab, tab.isAgent {
            ui.hideCard()
            actions.perform(.agentFace)
            return true
        }
        // The open pair (T1.2), after the card so its keys win: ⇧⌘↩ shows one side or both, ⌘[ and ⌘] open the left
        // or right side. Work from the terminal and while typing in the message box. Outside a pair they go on.
        if !ui.homeShown, !ui.connectionsShown, !typing || window.firstResponder is ComposerTextView {
            if mods == [.command, .shift], keyCode == 36 || keyCode == 76, actions.perform(.splitZoom(nil)) { return true }
            if mods == .command, key == "[" || key == "]",
               actions.perform(key == "[" ? .splitFocusLeft : .splitFocusRight) {
                ui.hideCard()
                ui.focusTerminal()
                return true
            }
        }
        // ⌘W closes the open tab, even while typing. It never closes the window, which holds every project's
        // shells: with no tab open it shows the project's home. The red button and File > Close still close it.
        if mods == .command, key == "w" {
            ui.hideCard()
            // While typing on the Connections pages (the terminal settings' Text view, a sheet's field), ⌘W closes
            // the page, never the tab under it.
            if ui.connectionsShown {
                ui.hideConnections()
                ui.focusTerminal()
                return true
            }
            // On the home the open tab isn't on screen: ⌘W leaves it alone. A tab in its own worktree asks first.
            if !ui.homeShown {
                if let selected { actions.perform(.tabClose(selected)) } else { ui.showHome() }
            }
            return true
        }
        // ⌘R: Try again on the open tab's start banner (S5), before ⌘R's rename.
        if mods == .command, key == "r", !ui.homeShown, !ui.connectionsShown, let selected,
           model.launches[selected]?.failure != nil {
            ui.focusTerminal()
            Task { await starter.tryAgain(selected) }
            return true
        }
        // ⌘.: Dismiss on that banner. Esc stays the shell's: the banner never takes the keyboard on its own.
        if dismissKey, !ui.homeShown, !ui.connectionsShown, let selected,
           model.launches[selected]?.failure != nil {
            starter.dismissFailure(selected)
            ui.focusTerminal()
            return true
        }
        // ⌘. puts the open tab away (PA1), after the Login Items card's and the banner's Dismiss above. A tab that needs
        // you is never put away (`putAway` refuses and says why), so ⌘. meant as an ask's Cancel hides nothing. Not while typing in a field (a sheet's
        // ⌘. is its Cancel); the terminal and the message box pass it here.
        if dotFreed { return true }
        if mods == .command, key == ".", !ui.homeShown, !ui.connectionsShown, let selected,
           !typing || window.firstResponder is ComposerTextView {
            ui.hideCard()
            actions.perform(.tabSettle(selected))
            if let next = model.selectedTabID { ui.focusOpened(next, model: model) }
            return true
        }
        // ⌥⌘. snoozes the open tab until tomorrow at 9:00 (AS9), with Put away's rules.
        if mods == [.command, .option], key == ".", !ui.homeShown, !ui.connectionsShown, let selected,
           !typing || window.firstResponder is ComposerTextView {
            ui.hideCard()
            actions.perform(.tabSnooze(selected, until: nil))
            if let next = model.selectedTabID { ui.focusOpened(next, model: model) }
            return true
        }
        // ⌘Z undoes the last move of a tab or group (U.5) or the last change to the window (P3.7), whichever is newer,
        // unless a text field has its own typing to undo. Only a move made in the project on screen, so ⌘Z never
        // moves tabs out of sight. A change to the window is taken back right after it, while its toast shows, or
        // when the keyboard is in neither a terminal nor a text field (docs/36 §14.2): ⌘Z pressed there long after
        // never rewrites the layout. Held down, it takes back one.
        if mods == .command, key == "z", !ui.sidebarDrag.isActive,
           (window.firstResponder as? NSText)?.undoManager?.canUndo != true {
            let move = model.canUndoMove(in: model.selectedProjectID) ? model.lastMoveAt : nil
            let elsewhere = !(window.firstResponder is SurfaceView) && !typing
            let change = ui.changeToastShows || elsewhere ? ui.lastChangeAt : nil
            switch WorkspaceUI.newest(move: move, change: change) {
            case .move:
                actions.perform(.moveUndo)
                return true
            case .change:
                if !event.isARepeat { ui.undoLastChange() }
                return true
            case nil:
                break
            }
        }
        // ⇧⌘Z puts back what History's last undo took back (V1.1, docs/36 §14.2), where ⌘Z takes a change back: when
        // the keyboard is in neither a terminal nor a text field, which keep their own redo. Held down, it puts back one.
        if mods == [.command, .shift], key == "z", ui.canRedoHistory, !(window.firstResponder is SurfaceView), !typing,
           (window.firstResponder as? NSText)?.undoManager?.canRedo != true {
            if !event.isARepeat { ui.redoHistory() }
            return true
        }
        // A key a mod's command is bound to (docs/39 section 5, Lane D): after Coral's own shortcuts above, before the
        // key reaches the terminal or the field that is typed in.
        if ModKeyCommands.handle(event, in: self, typing: typing) { return true }
        if typing { return false }

        // ⌥⌘↑ / ⌥⌘↓: the open tab one place up or down in the Groups view (U.5).
        if keyCode == 126 || keyCode == 125, mods == [.command, .option], !ui.homeShown,
           !ui.connectionsShown {
            actions.perform(keyCode == 126 ? .tabMoveUp(nil) : .tabMoveDown(nil))
            return true
        }
        if mods == .command, key == "r", let selected {
            ui.hideCard()
            actions.perform(.tabRename(selected))
            return true
        }
        if mods == .command, key == "m", let toast = model.toast, toast.action != nil, !toast.opensTab, let tab = toast.tabID {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.menus.popMoveMenu(for: tab) } }
            return true
        }
        return false
    }

    /// The composer's own keys (see `handleKey`). True when used.
    private func composerTakes(_ event: NSEvent, mods: NSEvent.ModifierFlags, key: String) -> Bool {
        if ui.composerLifted { return Self.liftedComposerTakes(mods: mods, key: key) }
        let composing = (window.firstResponder as? NSTextView)?.hasMarkedText() == true
        switch event.keyCode {
        case 53 where !composing:
            ui.hideComposer()
            return true
        case 48 where !composing && (mods.isEmpty || mods == .shift) && window.firstResponder is NSTextView:
            // The task box would type a tab: the keyboard moves to the next chip instead (native key view loop).
            if mods == .shift { window.selectPreviousKeyView(nil) } else { window.selectNextKeyView(nil) }
            return true
        default:
            break
        }
        guard mods == .command else { return false }
        switch key {
        case "n", "w", "t":
            ui.hideComposer()
            return true
        case "1":
            ui.hideComposer(refocus: false)
            actions.perform(.overview)
            ui.focusTerminal()
            return true
        default:
            return false
        }
    }

    /// While the composer's copy flies: true (taken, nothing done) for every key without ⌘, and for a second ⌘N;
    /// other ⌘ shortcuts go on to the window. Pure, so it is tested.
    static func liftedComposerTakes(mods: NSEvent.ModifierFlags, key: String) -> Bool {
        !mods.contains(.command) || (mods == .command && key == "n")
    }

    /// What a key the composer didn't use does: nil types in its box; true closes it and goes on to the window's
    /// usual handling (⌘K, ⇧⌘F, ⇧⌘O); false goes on with it open (the ⌘0 keys and ⌃⌘S, the sidebar). Pure, so it is tested.
    static func composerKeyGoesOn(keyCode: UInt16, mods: NSEvent.ModifierFlags, key: String) -> Bool? {
        if (mods == .command && key == "k") || (mods == [.command, .shift] && (key == "f" || key == "o")) { return true }
        if keyCode == 29, mods.contains(.command) { return false }
        if mods == [.command, .control], key == "s" { return false }
        return nil
    }

    /// The open Run box's keys (Figma SC1): Esc closes, ↑ ↓ move, ↵ runs in a new tab, ⌥↵ in this tab, ⌘E edits, ⌘N
    /// starts a new command. Typing goes to its field.
    private func runTakes(_ event: NSEvent, mods: NSEvent.ModifierFlags, key: String) -> Bool {
        if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let project = runProject()
        let rows = RunPanel.sections(project: project?.folder, query: ui.runQuery).all
        switch event.keyCode {
        case 53:
            ui.closeRun()
        case 125 where mods.isEmpty, 126 where mods.isEmpty:
            guard !rows.isEmpty else { return true }
            ui.runSelection = min(max(ui.runSelection + (event.keyCode == 125 ? 1 : -1), 0), rows.count - 1)
        case 36 where mods.isEmpty, 76 where mods.isEmpty, 36 where mods == .option, 76 where mods == .option:
            guard rows.indices.contains(ui.runSelection) else { return true }
            pickRunRow(rows[ui.runSelection], here: mods == .option)
        case _ where mods == .command && key == "e":
            guard rows.indices.contains(ui.runSelection) else { return true }
            ui.closeRun(refocus: false)
            switch rows[ui.runSelection] {
            case .saved(let c):
                var draft = CommandsModel.Draft(editing: c.id, name: c.name, alias: c.alias ?? "", command: c.command,
                                                everywhere: c.project == nil, runsHere: c.runsHere)
                draft.problem = nil
                openCommands(project: project?.id, draft: draft)
            case .found(let f):
                openCommands(project: project?.id, draft: .init(name: f.name, command: f.command))
            }
        case _ where mods == .command && key == "n":
            ui.closeRun(refocus: false)
            openCommands(project: project?.id, draft: .init(everywhere: project?.folder == nil))
        default:
            return false
        }
        return true
    }

    /// The open project when it has a folder (not Home); Run and Commands show Everywhere only otherwise.
    private func runProject() -> Project? {
        guard let project = model.selectedProject, !model.isHome(project.id), project.folder != nil else { return nil }
        return project
    }

    private func pickRunRow(_ row: RunPanel.Row, here: Bool) {
        ui.closeRun(refocus: false)
        switch row {
        case .saved(let c):
            runSaved(c, here: here)
        case .found(let f):
            // Found commands never run unsaved: ↵ opens Save, filled in.
            openCommands(project: runProject()?.id, draft: .init(name: f.name, command: f.command))
        }
    }

    /// Opens the Commands pane beside the project's tab (`project` nil: the open one); `draft` opens Save filled in.
    @discardableResult
    func openCommands(project id: String?, draft: CommandsModel.Draft? = nil) -> Bool {
        let project = id.flatMap { pid in model.projects.first { $0.id == pid } } ?? model.selectedProject
        guard let project else { return false }
        if model.selectedProject?.id != project.id { _ = actions.perform(.projectSwitch(project.id)) }
        if model.selectedTab?.projectID != project.id { _ = actions.perform(.tabNewIn(project: project.id, terminal: true)) }
        guard let tab = model.selectedTab, tab.projectID == project.id else { return false }
        let real = !model.isHome(project.id) && project.folder != nil
        var draft = draft
        if draft != nil, !real { draft?.everywhere = true }
        ui.showCommands(project: real ? project.folder : nil, name: real ? project.name : "Home", draft: draft, for: tab)
        SavedCommandsStore.shared.loadIfNeeded()
        return true
    }

    /// Runs a saved command (T2.14): in the open tab when asked and it is a Terminal at a prompt, else in a new tab
    /// in the command's project folder (Everywhere: the open tab's folder). A command already running shows its tab.
    /// Risky ones (`AskedCommands.danger`) ask first, every time.
    func runSaved(_ command: SavedCommandRecord, here: Bool) {
        guard let danger = AskedCommands.danger(command.command) else { return runNow(command, here: here) }
        let alert = NSAlert()
        alert.messageText = "Run \(command.name)?"
        alert.informativeText = "\(command.command)\n\n\(danger) No undo."
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        Task { @MainActor [weak self] in
            guard let self else { return }
            let response = await TrustSheets.present(alert, on: self.window, escapeButton: 1)
            if response == .alertFirstButtonReturn { self.runNow(command, here: here) }
        }
    }

    private func runNow(_ command: SavedCommandRecord, here: Bool) {
        let store = SavedCommandsStore.shared
        let projectTabs = model.tabs.filter { $0.kind == .shell }.map(\.id)
        if !here, let tab = store.runningTab(of: command, among: projectTabs) {
            _ = actions.perform(.tabFocus(tab))
            ui.showToast(Toast(text: "\(command.name) is already running"))
            return
        }
        store.used(command.id)
        let open = model.selectedTab
        let useHere = (here || command.runsHere) && open.map { $0.kind == .shell && store.running[$0.id] == nil } == true
        if useHere, let open {
            self.store.type(open.id, line: command.command)
            ui.focusTerminal()
            return
        }
        // Its project's folder; Everywhere: where the open tab's shell is, else the open project's folder.
        let owner = command.project.flatMap { folder in model.projects.first { $0.folder == folder } }
        let projectID = owner?.id ?? open?.projectID ?? model.selectedProjectID
        let openFolder = open.flatMap { store.running[$0.id]?.folder ?? store.lastFolder[$0.id] }
            ?? model.projects.first { $0.id == projectID }?.folder ?? model.homeFolder
        let folder = command.project ?? openFolder
        let beside = open?.projectID == projectID ? open : nil
        if starter.runCommand(command.command, title: command.name, in: folder, beside: beside, project: projectID) == nil {
            ui.showToast(Toast(text: "Couldn't open a tab for \(command.name)"))
        }
    }

    /// A Terminal tab's shell started or finished a command: what runs (Running, Stop), and the offer to save a line
    /// run 3 times in the project (Figma SC4).
    private func savedCommandsHeard(_ e: ShellEvent, tab: String, project: String?) {
        let store = SavedCommandsStore.shared
        switch e.kind {
        case .command(let folder, let text):
            store.tab(tab, runs: .init(text: text, folder: folder))
        case .finished(let exit):
            let ran = store.running[tab]
            store.tab(tab, runs: nil)
            guard exit == 0, let ran, let project, ui.commandOffer == nil else { return }
            Task { @MainActor [weak self] in
                guard let count = await store.shouldOffer(ran, project: project), let self, self.ui.commandOffer == nil,
                      self.model.tabs.contains(where: { $0.id == tab }) else { return }
                store.offerShown()
                withAnimation(Motion.standard) {
                    self.ui.commandOffer = .init(tab: tab, text: ran.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 project: project, count: count)
                }
            }
        default:
            break
        }
    }

    /// Stop on a running command: Ctrl-C to its tab's terminal, as the person would.
    func interruptTab(_ tab: String) {
        store.existing(tab)?.interrupt()
    }

    /// AS5/AS7: Ctrl-C into each tab, through the same key as the person's interrupt (never a signal, so Grok gets its
    /// key too). For Stop all and `coral-terminal stop`.
    func stopTabs(_ ids: [String]) {
        for id in ids { interruptTab(id) }
    }

    /// What a tab's Commands pane can do.
    private func commandsActions(for tab: TabItem) -> CommandsPaneActions {
        CommandsPaneActions(
            run: { [weak self] command, here in self?.runSaved(command, here: here) },
            stop: { [weak self] tab in self?.interruptTab(tab) },
            show: { [weak self] tab in _ = self?.actions.perform(.tabFocus(tab)) },
            close: { [weak self] in self?.ui.closeCommands(for: tab) },
            toast: { [weak self] text in self?.ui.showToast(Toast(text: text)) },
            tabs: { [weak self] in self?.model.tabs.filter { $0.kind == .shell }.map(\.id) ?? [] },
            recent: { [weak self] in
                guard let self, let folder = self.model.projects.first(where: { $0.id == tab.projectID })?.folder else { return [] }
                return SavedCommandsStore.shared.recentLines(inProject: folder)
            })
    }

    /// The open search box's keys. A key an input method is still composing stays with the field.
    private func searchTakes(_ event: NSEvent, mods: NSEvent.ModifierFlags) -> Bool {
        if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        switch event.keyCode {
        case 53:
            // One key, one meaning: Esc closes, typed text or not.
            ui.closeSearch()
        case 125 where mods.isEmpty, 126 where mods.isEmpty:
            SearchPanel.move(event.keyCode == 125 ? 1 : -1, model: model, ui: ui)
        case 36 where mods.isEmpty, 76 where mods.isEmpty:
            SearchPanel.openSelected(actions: actions, ui: ui, menus: menus)
        case 36 where mods == .command, 76 where mods == .command:
            SearchPanel.resumeSelected(model: model, ui: ui, menus: menus)
        case 51 where mods.isEmpty:
            // ⌫ on an empty field in a second step goes back; otherwise it deletes as usual.
            return SearchPanel.stepBack(ui: ui)
        default:
            return false
        }
        return true
    }

    private func allCodeTakes(_ event: NSEvent, mods: NSEvent.ModifierFlags, key: String) -> Bool {
        if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        switch event.keyCode {
        case 53:
            ui.closeAllCode()
        case 125 where mods.isEmpty, 126 where mods.isEmpty:
            ui.moveAllCodeSelection(event.keyCode == 125 ? 1 : -1)
        case 36 where mods.isEmpty, 76 where mods.isEmpty:
            ui.sendAllCode(.copy)
        case 36 where mods == .command, 76 where mods == .command:
            ui.sendAllCode(.runInShell)
        case 36 where mods == .option, 76 where mods == .option:
            ui.sendAllCode(.showInChat)
        case _ where mods == .command && key == "o":
            ui.sendAllCode(.open)
        default:
            return false
        }
        return true
    }

    /// Moves the open tab with ⌥⌘↑ / ⌥⌘↓; the toast says so where it can be seen. A move into another group
    /// glows on the row, like a drop.
    @discardableResult
    /// ⌥⌘↑ / ⌥⌘↓ for the open tab (`id` nil), the tab menu's Move up and Move down for any (T2.12).
    private func moveTab(_ id: String?, by step: Int) -> Bool {
        guard model.sidebarMode == .groups else {
            actions.showToast(Toast(text: "Tabs move in the group view"))
            return false
        }
        guard let tab = id.map({ id in model.tabs.first { $0.id == id } }) ?? model.selectedTab else { return false }
        ui.hideCard()
        let from = tab.groupID
        guard actions.moveTab(tab.id, by: step, announce: ui.sidebarHidden ? .canvas : .sidebar) else { return false }
        if model.tabs.first(where: { $0.id == tab.id })?.groupID != from { ui.sidebarDrag.glow(tab.id) }
        return true
    }

    /// The open tab and its changes, when they show on the canvas (A or B).
    private func changesOnCanvas() -> (TabItem, ChangesState)? {
        guard !ui.homeShown, !ui.connectionsShown, let tab = model.selectedTab, let state = ui.changes(for: tab),
              let shown = ui.changesShown[tab.id], shown == .pane || shown == .full else { return nil }
        return (tab, state)
    }

    /// Esc in the changes: B goes back beside the chat; from the pane the face takes the keyboard again.
    private func changesEscape(_ tab: TabItem) -> Bool {
        if ui.changesShown[tab.id] == .full {
            ui.setChanges(.pane, for: tab)
        } else if ui.face(for: tab) == .chat {
            ui.focusComposer()
        } else {
            ui.focusTerminal()
        }
        return true
    }

    /// What holds the keyboard, as the card's rules see it.
    private static func focus(of responder: NSResponder?) -> AskKeyRoute.Focus {
        if responder is ComposerTextView { return .composer }
        // A page in the preview (T5.21) types like a field: its keys are the page's, never an ask card's.
        if PreviewFocus.holds(responder) { return .otherText }
        return (responder as? NSText)?.isEditable == true ? .otherText : .other
    }

    /// Keeps `ui.otherTextFocused` in step with the first responder, so the card's keys ring knows when a
    /// search box or a rename is typing.
    private func watchFirstResponder() {
        responderObservation = window.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                self?.ui.setOtherTextFocused(Self.focus(of: window.firstResponder) == .otherText)
                self?.openSplitSide(of: window.firstResponder)
            }
        }
    }

    /// A split's other side took the keyboard (a click into its message box, T1.2): that side becomes the open tab, so
    /// its edge, its shortcuts and its card follow what is typed. A click into its terminal does the same through
    /// `SurfaceView.onClick`. Later than the responder change, outside AppKit's and SwiftUI's own updates.
    private func openSplitSide(of responder: NSResponder?) {
        guard let id = (responder as? ComposerTextView)?.tabID, id != model.selectedTabID,
              let open = model.selectedTabID, model.split(of: open)?.contains(id) == true else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.selectedTabID != id else { return }
                self.actions.perform(.tabFocus(id))
            }
        }
    }

    /// The tab whose terminal or message box has the keyboard; nil for anything else.
    func keysTab(_ responder: NSResponder?) -> String? {
        if let surface = responder as? SurfaceView { return store.tab(forSession: surface.session) }
        return (responder as? ComposerTextView)?.tabID
    }

    /// The tab a layout's block holds that has the keyboard (L12); nil when the keys are anywhere else.
    private func keysInBlock() -> TabItem? {
        guard !ui.layout.isLists, let id = keysTab(window.firstResponder), ui.blockHolding.heldTabs.contains(id) else { return nil }
        return model.tabs.first { $0.id == id }
    }

    /// Esc that the open tab's card didn't use: back to the sidebar's tab list when the card is in the Chat face,
    /// the sidebar shows the tab's row (not folded away), the changes aren't open on the canvas (their Esc comes
    /// first) and no text is being typed.
    private func cardEscapeGoesToList() -> Bool {
        // The keyboard in a layout's block (L12) is that tab's: its Esc is never the open tab's.
        guard keysInBlock() == nil, !ui.homeShown, !ui.connectionsShown, !ui.searchShown, changesOnCanvas() == nil,
              let tab = model.selectedTab, ui.rowFrames[tab.id] != nil,
              ui.askCard(for: tab, in: actions) != nil else { return false }
        return AskKeyRoute.escapeGoesToList(face: ui.face(for: tab), sidebarShown: ui.sidebarShown,
                                            composerEmpty: composerEmpty(tab), focus: Self.focus(of: window.firstResponder))
    }

    /// Whether the tab's message box is empty: the focused box itself (an input method still composing counts
    /// as text), else the tab's saved draft.
    private func composerEmpty(_ tab: TabItem) -> Bool {
        if let composer = window.firstResponder as? ComposerTextView {
            return composer.string.isEmpty && !composer.hasMarkedText()
        }
        return ui.chats.drafts[tab.id]?.isEmpty ?? true
    }

    /// Hands the key to the open tab's ask card when the rules let it (`AskKeyRoute`). True when the card
    /// used it; a key it ignores goes on to the composer, the agent's screen or the window.
    private func askCardTakes(_ event: NSEvent) -> Bool {
        // The keyboard in a layout's block (L12): that tab's card, never the open tab's, so a key typed for one agent
        // never answers another's question. Otherwise the open tab's, as before.
        let held = keysInBlock()
        // A block too small to draw the card answers nothing; the open tab Show here lent to a block is the block's,
        // its keys only from in there: a card is answered only where it is drawn.
        if let held, ui.cardlessHeld.contains(held.id) { return false }
        let open = ui.homeShown || ui.connectionsShown ? nil : model.selectedTab
        let canvas = open.flatMap { ui.layout.isLists || ui.blockHolding.lent != $0.id ? $0 : nil }
        guard let tab = held ?? canvas,
              let card = ui.askCard(for: tab, in: actions),
              let key = AskKey(event: event) else { return false }
        let face = ui.face(for: tab)
        // The Terminal face has no card: the agent's own prompt answers there.
        if face == .terminal { return false }
        let responder = window.firstResponder
        // In a split (T1.2) the keyboard can sit in the other side's terminal (just clicked, before that side opens):
        // what is typed there is that tab's, never an answer to this one's card.
        if let surface = responder as? SurfaceView, surface.session != store.session(of: tab.id) { return false }
        guard AskKeyRoute.route(key: key, face: face, composerEmpty: composerEmpty(tab), focus: Self.focus(of: responder))
                == .card
        else { return false }
        guard card.handle(event: event, reduceMotion: Motion.reduce)
        else { return false }
        ui.hideCard()
        return true
    }
}

// MARK: Real asks and agent states (T3.1, T3.4)

extension WorkspaceWindowController: AgentLinkListener {
    /// Each window takes what concerns its own tabs: an ask or a state by the session behind a tab's terminal; an
    /// ask's end and an answer's result by the ask the model holds. False for an ask none of its tabs has.
    func agentLink(_ event: AgentLink.Event) -> Bool {
        switch event {
        case .askOpen(let e):
            guard let tab = store.tab(forSession: e.session) else { return false }
            // A tab on its Terminal face answers in the agent's own prompt. Codex draws it only once the hook returns,
            // so its ask goes back; Claude Code's dialog shows anyway, so its card waits in Chat and either answer wins.
            // The tab still needs you, from the state.
            if ui.face(for: model.tabs.first { $0.id == tab }) == .terminal, !HeldAskCard.agentAsksToo(payload: e.payload) {
                AgentLink.forAsk(e.id)?.release(askID: e.id)
                return true
            }
            actions.putHeldAsk(id: e.id, payload: e.payload, on: tab)
            AgentAlerts.shared.refreshBadge()
        case .askResolved(let r):
            // Answered in the agent's own prompt on a tab showing Terminal: no "Answered elsewhere".
            actions.resolveHeldAsk(id: r.askID, state: r.state) { tab in
                self.ui.face(for: self.model.tabs.first { $0.id == tab }) == .terminal
            }
        case .askResult(let r):
            actions.heldAnswerResult(answerID: r.answerID, outcome: r.outcome)
        case .agentState(let e, let since):
            guard let tab = store.tab(forSession: e.session) else { return false }
            let item = model.tabs.first { $0.id == tab }
            // Working again only for what a finished turn left running (BG-A, its list came just before): no new turn
            // starts, so This turn, pasted images and the rest stay with the turn that ended.
            let before = e.state == .working && item?.background != nil ? .working : item?.status
            // Done with a server or an artifact left open keeps its list, said just before (BG-D). After a sync the list
            // comes again if it still holds. An ask keeps it: a background subagent's ask, once answered, goes back to it.
            let keeps = e.state == .done && listSaid.contains(tab) && item?.background?.running.isEmpty == true
            listSaid.remove(tab)
            if e.state != .working, e.state != .needsYou, !keeps { actions.setBackground(nil, of: tab) }
            actions.setHostState(e.state, of: tab, since: since)
            AgentActs.shared.heard(e.state, of: tab)
            if e.state == .gone {
                #if CORAL_MEMORY
                if let agySession = AntigravityPromptWatch.shared.takeSession(forTab: tab) {
                    let projectFolder = agySession.folder
                        ?? model.launches[tab]?.workingFolder
                        ?? item.flatMap { t in model.projects.first { $0.id == t.projectID }?.folder }
                    MemoryExtension.flushAntigravitySessionEnd(conversationID: agySession.id, cwd: projectFolder, tab: tab)
                }
                #else
                AntigravityPromptWatch.shared.forget(tab: tab)
                #endif
                starter.handoffs?.agentGone(tab)
                ui.chats.sends.agentGone(tab)
                ui.chats.mentions.agentGone(tab)
            } else {
                starter.handoffs?.agentState(AgentStatus(e.state), of: tab)
                ui.chats.mentions.heard(tab)
                // The person's held message goes first: its send marks the person busy before a mod's pump looks.
                promptsHeard(AgentStatus(e.state), after: before, tab: tab)
                ui.chats.sends.agentState(AgentStatus(e.state), of: tab)
            }
            if e.state == .gone { promptsHeard(nil, after: before, tab: tab) }
            // A turn that starts sends the images pasted before it (T5.7).
            imagesHeard(AgentStatus(e.state), after: before, tab: tab)
            // A turn that starts saves where This turn starts; any other state reads the changes again (R.3).
            changesHeard(AgentStatus(e.state), after: before, tab: tab)
            // A turn started or ended: Chat reads the file now, not at its next 2 s check.
            ui.chats.poke(tab)
            AgentAlerts.shared.journal(e, tab: tab)
            AgentAlerts.shared.agentState(e, tab: tab, model: model)
            AgentAlerts.shared.refreshBadge()
        case .synced:
            break
        case .shareAsk, .shareWithdrawn, .faceAct:
            // The link hands these to `OutsideShares` and `FaceActs`, never to a tab.
            return false
        case .linked(let typing):
            // The states come again, then the lists that still hold (BG-D).
            listSaid = []
            // Any link's change may move some tab's Chat, even when "any link types" stays the same.
            ui.changingFaces(of: model.tabs, selected: model.selectedTabID) {
                ui.liveChat = typing
                ui.liveChatRevision += 1
            }
            // A tab whose Chat was read before its link came up follows its agent now.
            ui.chats.linksChanged()
        case .agentForeground(let e):
            guard let tab = store.tab(forSession: e.session) else { return false }
            typedAgents.foreground(e, tab: tab)
        case .agentBackground(let e):
            guard let tab = store.tab(forSession: e.session) else { return false }
            let work = BackgroundWork(e)
            if work == nil { listSaid.remove(tab) } else { listSaid.insert(tab) }
            actions.setBackground(work, of: tab)
            nameArtifacts(of: tab)
        case .shellEvent(let e):
            guard let tab = store.tab(forSession: e.session) else { return false }
            let project = model.tabs.first { $0.id == tab }
                .flatMap { item in model.projects.first { $0.id == item.projectID }?.folder }
            TerminalSuggestions.shared.handle(e, surface: store.existing(tab), project: project)
            savedCommandsHeard(e, tab: tab, project: project)
        case .agentSession(let e):
            guard let tab = store.tab(forSession: e.session) else { return false }
            typedAgents.agentSessionReported(e, tab: tab)
            // agy's own permission prompt reaches no hook: its log says when this tab's conversation asks.
            if e.agent == .antigravity {
                let agyFolder = model.launches[tab]?.workingFolder
                    ?? model.tabs.first(where: { $0.id == tab }).flatMap { t in
                        model.projects.first(where: { $0.id == t.projectID })?.folder
                    }
                AntigravityPromptWatch.shared.register(conversation: e.id, tab: tab, folder: agyFolder) { [weak self] tab, change in
                    self?.antigravityPrompt(change, tab: tab)
                }
            } else {
                AntigravityPromptWatch.shared.forget(tab: tab)
            }
            // Saved with the tab, so Reopen and restore resume this session (T4.3).
            defer { agentSessionChanged?() }
            // Only the agent the tab was started with: a Codex run inside a Claude Code tab isn't its session.
            guard let launch = model.launches[tab], ChatLive.allows(launch, linked: chatLinked(tab)),
                  e.agent == ChatLive.hookAgent(launch.kind) else { break }
            ui.chats.setAgentSession(e.id, for: tab)
        }
        return true
    }
}

extension WorkspaceWindowController {
    /// agy's own prompt as the tab's state, through the same path as a host's (`AntigravityPromptWatch`): needs you
    /// while it waits, working once answered, idle after Esc.
    func antigravityPrompt(_ change: AntigravityPromptWatch.Change, tab: String) {
        guard let session = store.session(of: tab) else { return }
        let state: AgentHookState = switch change {
        case .asking: .needsYou
        case .answered: .working
        case .cancelled: .idle
        }
        _ = agentLink(.agentState(AgentStateEvent(seq: 0, session: session, state: state, agent: .antigravity), since: Date()))
    }
}

// MARK: Chat for live agents (T5.1, T5.8)

extension WorkspaceWindowController {
    /// Sends the tab's message box into its agent: the box empties at once, as a chat app's does, and the text comes
    /// back with a toast when it didn't go in. The session host types it only if the agent is the tab's foreground
    /// process. Claude Code first needs its prompt box drawn (`ChatLive.claudeReady`); Codex keeps what comes early.
    /// Images in the box (T5.7) go in first, as one paste of their paths, and the text once the agent shows them
    /// (`MessageSend`). A message sent while an earlier one is still going in waits behind it (`SendLine`).
    ///
    /// While the agent works, a message from the box with no images waits in Coral's queue (`PromptQueue`, docs/42
    /// item 3) and goes at its next stop. `queued`: one of those, going now; it never waits again.
    func sendMessage(_ tab: TabItem, queued: PromptQueue.Item? = nil) {
        let fromBox = queued == nil
        // Line comments and notes from the changes view go first, then the person's own words.
        let changes = ui.changes(for: tab)
        // Undo turn is writing the files: a new turn now would work on them as they change.
        if changes?.undoingTurn == true {
            actions.showToast(Toast(text: "Wait a moment: Coral is undoing the turn. Your message is still \(fromBox ? "here" : "queued")."))
            if let queued { ui.chats.prompts.putBack(queued, tab: tab.id) }
            return
        }
        let typed = queued?.text ?? ui.chats.drafts[tab.id] ?? ""
        let notes = fromBox ? changes?.messageNotes ?? "" : ""
        // The person's own version of an email or message the agent wrote rides along with their words (Figma CC6).
        // A message that waits in the queue takes them when it goes, so one taken out of the queue loses none.
        let edited = DraftEdits.carries(typed) ? DraftEdits.shared.forNextMessage(in: ui.chats.draftsKey(for: tab.id)) : []
        let words = notes.isEmpty ? typed : typed.isEmpty ? notes : notes + "\n\n" + typed
        // Files in the box go as their paths, under the words.
        let files = fromBox ? ui.chats.draftFiles.riding(with: words, tab: tab.id) : []
        let text = StartFiles.task(words, paths: files.map(\.file.path))
        let images = fromBox ? ui.chats.draftImages.images(for: tab.id, in: ui.images) : []
        // Only those the person picked or pasted, still in the words as they go (T5.24).
        let mentions = queued.map { AgentMention.used(in: typed, $0.mentions) } ?? ui.chats.mentions.used(in: typed, of: tab.id)
        guard MessageSend.Message(text: text, images: images).hasText || !images.isEmpty else { return }
        let status = model.tabs.first(where: { $0.id == tab.id })?.status
        // Chat shows before its agent runs: a message waits in the queue for the agent's first stop, or in the box.
        if let launch = model.launches[tab.id], launch.state == .starting,
           ChatLive.shows(launch, linked: chatLinked(tab.id)) {
            guard fromBox, images.isEmpty, status == .working || model.hasHostState(of: tab.id) else {
                if let queued { ui.chats.prompts.putBack(queued, tab: tab.id) }
                actions.showToast(Toast(text: "\(tab.shortName) is still starting. Your message is still \(fromBox ? "here" : "queued")."))
                return
            }
            ui.chats.prompts.add(text, agent: Self.queueAgent(launch), tab: tab.id, mentions: mentions)
            ui.clearComposer(tab.id)
            if !files.isEmpty { ui.chats.draftFiles.clear(tab.id) }
            changes?.clearMessageNotes()
            ui.announce("Queued. It goes when \(tab.shortName) is ready.")
            return
        }
        guard let launch = model.launches[tab.id], ChatLive.allows(launch, linked: chatLinked(tab.id)),
              let agent = ChatLive.hookAgent(launch.kind), let session = store.session(of: tab.id),
              let link = AgentLink.forSession(session) else {
            if let queued { ui.chats.prompts.putBack(queued, tab: tab.id) }
            actions.showToast(Toast(text: "Couldn't reach \(tab.shortName). Your message is still \(fromBox ? "here" : "queued")."))
            return
        }
        // /mcp is Coral's own card (Figma MC1 to MC5), at any moment: the agent isn't asked. Line comments and images in
        // the box stay there for the next message.
        if Self.opensMCPCard(typed, kind: launch.kind) {
            if openMCPCard(tab, launch: launch) {
                if fromBox { ui.clearComposer(tab.id) }
                // No turn comes of it, so no stop will send what waits behind it.
                if queued != nil, status == .idle || status == .done { sendNextQueued(tab.id) }
                return
            }
            // Claude Code's own menu then, which only Terminal draws.
            ui.setFace(.terminal, for: tab)
        }
        if fromBox, status == .working {
            // Held messages go in order: one with an image can't wait in the queue, so it can't jump it either.
            guard images.isEmpty else {
                if !ui.chats.prompts.items(for: tab.id).isEmpty {
                    actions.showToast(Toast(text: "An image can't wait in the queue. Send it when \(tab.shortName) stops."))
                    return
                }
                if !files.isEmpty { ui.chats.draftFiles.clear(tab.id) }
                return sendNow(tab, text: text, images: images, launch: launch, agent: agent, session: session, link: link,
                               changes: changes, fromBox: fromBox, edited: edited, mentions: mentions)
            }
            ui.chats.prompts.add(text, agent: Self.queueAgent(launch), tab: tab.id, mentions: mentions)
            ui.clearComposer(tab.id)
            if !files.isEmpty { ui.chats.draftFiles.clear(tab.id) }
            changes?.clearMessageNotes()
            ui.announce("Queued. It goes when \(tab.shortName) stops.")
            return
        }
        if !files.isEmpty { ui.chats.draftFiles.clear(tab.id) }
        sendNow(tab, text: text, images: images, launch: launch, agent: agent, session: session, link: link,
                changes: changes, fromBox: fromBox, edited: edited, mentions: mentions)
    }

    /// Which agent run a queued message is for: the launch's start (a start again makes a new one). Empty in the
    /// moment before a tab's first start has its script: that message goes to the run that follows.
    static func queueAgent(_ launch: TabLaunch) -> String { launch.scriptID ?? launch.sessionID ?? "" }

    func sendNow(_ tab: TabItem, text: String, images: [PastedImage], launch: TabLaunch, agent: HookAgent,
                         session: UUID, link: AgentLink, changes: ChangesState?, fromBox: Bool,
                 edited: [DraftEdits.Waiting] = [], mentions: [AgentMention] = []) {
        // Off, a mention is only words: the agent isn't told it may do what the host would refuse.
        let meant = mentions
        let mentions = meant.filter { ui.chats.mentions.canGrant($0, from: tab.id) }
        if let lost = meant.first(where: { !mentions.contains($0) }) {
            ui.showToast(Toast(text: MentionMenu.isOn ? "\(lost.title) quit or started over. Mention it again."
                                   : "\(tab.shortName) can't message \(lost.title): Agents can start agents is off"))
        }
        // File chips (T5.13) in the form this agent takes them.
        let folder = launch.workingFolder ?? model.projects.first { $0.id == tab.projectID }?.folder
        let message = MessageSend.Message(text: ComposerFileChips.forAgent(text, kind: launch.kind, folder: folder)
                                              + AgentMention.note(mentions),
                                          images: images, edited: edited, mentions: mentions)
        DraftEdits.shared.ride(edited)
        if fromBox {
            ui.clearComposer(tab.id)
            changes?.clearMessageNotes()
            _ = ui.chats.draftImages.take(tab.id, store: ui.images)
        }
        // It shows in Chat now, not once the agent has read it and written it down.
        let shown = ui.chats.sending(tab.id, text: message.typed)
        // The person's own message goes before anything a mod holds for this agent (I3).
        ui.chats.sends.personSending(tab.id)
        sends.add(message, tab: tab.id) { [weak self] message in
            guard let self, self.hasTab(tab.id) else { return .stopped }
            // It may have waited behind another message: the agent must still be the one it was sent to.
            guard let now = self.model.launches[tab.id], now.kind == launch.kind,
                  ChatLive.allows(now, linked: self.chatLinked(tab.id)) else { return .failed(.unreachable, imagesIn: false) }
            let started = Date()
            defer { self.ui.chats.sends.personSendEnded(tab.id, sent: false, at: started) }
            let seams = self.sendSeams(tab, kind: launch.kind, agent: agent) {
                await link.type(session: session, agent: agent, text: $0)
            }
            // Images pasted into its terminal earlier go out with this message too (T5.7).
            let riding = self.imagesRidingAlong(in: tab.id)
            // The person's message is the permission, so it starts as that goes in and never was if it doesn't.
            let allowed = self.ui.chats.mentions.grant(message.mentions, from: tab.id)
            let outcome = await MessageSend.deliver(message, kind: launch.kind, seams: seams)
            if outcome != .sent, outcome != .unconfirmed { self.ui.chats.mentions.takeBack(allowed) }
            if outcome == .sent { self.ui.chats.sends.personSendEnded(tab.id, sent: true, at: started) }
            // The tab closed meanwhile: nothing to show, and nothing to put back.
            guard self.hasTab(tab.id) else { return .stopped }
            if outcome == .sent {
                self.ui.images.markSent(riding)
                self.ui.chats.sendArrived(tab.id, shown)
                try? await Task.sleep(for: .milliseconds(500))
                self.ui.chats.poke(tab.id)
            }
            return outcome
        } finish: { [weak self] message, outcome, behind in
            // One that never went out holds nothing back.
            if outcome != .sent {
                self?.ui.chats.sends.personSendEnded(tab.id, sent: false, at: Date())
                self?.ui.chats.sendFailed(tab.id, shown, behind: outcome != .nothing)
            }
            self?.sendEnded(tab, message, outcome, behind: behind)
        }
    }

    /// The person's queue (docs/42 item 3): a turn that ended sends the next message held for the tab, one a turn,
    /// before anything a mod holds. The agent gone (`status` nil): what it held goes. Never at an ask: an answer
    /// typed there would be the wrong one.
    func promptsHeard(_ status: AgentStatus?, after before: AgentStatus?, tab: String) {
        guard let status else {
            returnQueued(tab, why: "quit")
            return
        }
        // A stop after a turn, or after an ask it ended on.
        guard status == .idle || status == .done, before == .working || before == .needsYou else { return }
        // Its hooks can say so before Coral reads that it started: `startEnded` sends it then.
        guard model.launches[tab]?.state != .starting else { return }
        sendNextQueued(tab)
    }

    /// The artifacts `tab`'s agent left open get their titles, from its session's file.
    private func nameArtifacts(of tab: String) {
        guard let work = model.tabs.first(where: { $0.id == tab })?.background, work.tasks.contains(where: { $0.link != nil }) else { return }
        Task { [weak self] in
            guard let path = await self?.ui.stories.sessionPath(tab) else { return }
            let links = Array(work.tasks.compactMap(\.link).prefix(4))
            let titles = await Task.detached(priority: .utility) {
                Dictionary(links.compactMap { link in ArtifactTitle.find(link, inSession: path).map { (link, $0) } }, uniquingKeysWith: { a, _ in a })
            }.value
            guard let self, !titles.isEmpty, var now = self.model.tabs.first(where: { $0.id == tab })?.background else { return }
            for i in now.tasks.indices { if let title = now.tasks[i].link.flatMap({ titles[$0] }) { now.tasks[i].label = title } }
            self.actions.setBackground(now, of: tab)
        }
    }

    /// A start is over. Started, and the agent already said it waits: what the person sent meanwhile goes now, as no
    /// other stop will come for it. Failed: it goes back into the box, there after Try again.
    private func startEnded(_ tab: String) {
        guard !ui.chats.prompts.items(for: tab).isEmpty, let launch = model.launches[tab] else { return }
        if launch.failure != nil { return returnQueued(tab, why: "didn't start") }
        let status = model.tabs.first { $0.id == tab }?.status
        guard launch.state == .started, model.hasHostState(of: tab), status == .idle || status == .done else { return }
        sendNextQueued(tab)
    }

    /// The next held message, if the tab's agent is the one it was queued for; otherwise every held message goes
    /// back to the box.
    func sendNextQueued(_ tab: String) {
        guard let item = model.tabs.first(where: { $0.id == tab }), let launch = model.launches[tab],
              let next = ui.chats.prompts.popFirst(tab) else { return }
        guard next.agent.isEmpty || next.agent == Self.queueAgent(launch) else {
            ui.chats.prompts.putBack(next, tab: tab)
            returnQueued(tab, why: "started again")
            return
        }
        ui.announce("Sending your queued message")
        sendMessage(item, queued: next)
    }

    /// What the tab held goes back into its message box, before anything typed there since, and a toast says why.
    private func returnQueued(_ tab: String, why: String) {
        let held = ui.chats.prompts.takeAll(tab)
        guard !held.isEmpty, let item = model.tabs.first(where: { $0.id == tab }) else { return }
        ui.chats.mentions.put(held.flatMap(\.mentions), in: tab)
        ui.restoreComposer(tab, text: held.map(\.text).joined(separator: "\n\n"))
        actions.showToast(Toast(text: "\(item.shortName) \(why). Your queued messages are back in the box."))
    }

    /// Hand off's keys on the open tab (T5.14). Never while typing or in the terminal, where ⇧H is a capital H.
    private func handoffTakes(keyCode: UInt16, mods: NSEvent.ModifierFlags, key: String, typing: Bool) -> Bool {
        // Anything else that answers these keys comes first: a menu, the tab list, the file on the right, an ask card.
        guard !typing, !(window.firstResponder is SurfaceView), window.attachedSheet == nil, !ui.homeShown,
              !ui.connectionsShown, !ui.searchShown, !ui.allCodeShown, ui.topMenu == nil, ui.listKeys == nil,
              let handoffs = starter.handoffs, let tab = model.selectedTab, ui.fileShown[tab.id] == nil, ui.envShown[tab.id] == nil,
              ui.sqlShown[tab.id] == nil, ui.commandsShown[tab.id] == nil, ui.previewShown[tab.id] == nil, !ui.runShown,
              ui.askCard(for: tab, in: actions) == nil
        else { return false }
        guard let entry = handoffs.entry(for: tab.id) else {
            guard mods == .shift, key == "h", tab.isAgent, model.launches[tab.id] != nil else { return false }
            handoffs.request(tab)
            return true
        }
        guard mods.isEmpty, !entry.editing else { return false }
        switch (entry.stage, keyCode) {
        case (.writing, 53), (.ready, 53):
            handoffs.cancel(tab.id)
        case (.ready, 36), (.ready, 76):
            guard ui.face(for: tab) == .chat else { return false }
            Task { await handoffs.start(tab.id) }
        case (.ready, _) where key == "e":
            guard ui.face(for: tab) == .chat else { return false }
            handoffs.beginEdit(tab.id)
        default:
            return false
        }
        return true
    }

    /// The agent session a tab runs, and the folder it runs in (S.3, T4.4): the id Chat follows, else the newest one this
    /// launch's hooks reported, else the one Claude Code was started with (only once it started: a failed start wrote no
    /// conversation). nil for a shell, a sample tab, or an agent whose id isn't known yet.
    func agentSession(_ tab: TabItem) -> (id: String, folder: String)? {
        guard let launch = model.launches[tab.id], !launch.isSample, launch.kind == tab.kind else { return nil }
        // Not while it starts, though Chat shows already: there is no conversation yet.
        let followed = launch.state == .started
            ? ui.chats.liveTab(tab.id).flatMap { ui.chats.sessionID(for: tab.id, $0) } : nil
        // Claude Code's own pick, or the session any agent resumed (T4.3).
        let started = launch.state == .started && ([.claudeCode, .pi].contains(launch.kind) || launch.resumes != nil)
            ? launch.sessionID : nil
        // An agent reattached after a relaunch: the id saved with its tab, until its next hook says (MS0.2b: a Codex
        // child read "No reply yet" after a host hand-over took the reported ids with it).
        let reattached = launch.state == .started && launch.typed ? launch.sessionID : nil
        guard let id = followed ?? typedAgents.sessionID(of: tab, launch: launch) ?? started ?? reattached else { return nil }
        return (id, launch.workingFolder)
    }

    /// The agent's own session id the window follows for `tab` (Copy resume command's), for saving (T4.3).
    func savedSession(_ tab: TabItem) -> String? { agentSession(tab)?.id }

    /// Reopen (T4.3): the closed tab `id`, or with none the newest (in the open project; in All, anywhere), back where
    /// it was. A session that another tab already runs isn't started twice: that tab opens instead. False when
    /// nothing is closed, the tab's project is gone, or a sheet is up.
    private func reopenClosed(_ id: String?) -> Bool {
        guard canOpenTerminal else { return false }
        let list = ui.recentlyClosed
        let item = if let id { list.items.first { $0.id == id } } else { list.next(in: model) }
        // Everything the reopen needs is checked before the row is taken, so a refused reopen never loses it.
        guard let item, !model.tabs.contains(where: { $0.id == item.id }),
              model.projects.contains(where: { $0.id == item.projectID && $0.folder != nil }),
              let record = list.take(item.id) else { return false }
        ui.hideCard()
        ui.closeOverlays(refocus: false)
        // The row is used up here too, so the next ⇧⌘T goes on down the list.
        if let session = record.sessionID, record.agent != nil,
           let open = model.tabs.first(where: { $0.isAgent && agentSession($0)?.id == session }) {
            ui.hideHome()
            actions.perform(.tabFocus(open.id))
            return true
        }
        return starter.reopen(record)
    }

    /// Whether `tab` may show live Chat: the link of its session's host takes messages for agents (T0.12: the
    /// socket host's and the agent's links come and go apart). Reads `liveChatRevision`, so a face drawn from this is
    /// drawn again when a link changes.
    func chatLinked(_ tab: String) -> Bool {
        _ = ui.liveChatRevision
        guard ui.liveChat else { return false }
        // No surface yet, so no session to ask about: any link will do, as before T0.12.
        guard let session = store.session(of: tab) else { return true }
        return AgentLink.typing(forSession: session)
    }

    /// The request box's own keys while its field has the keyboard: ↵ sends, ⇧↵ adds a line, Esc closes it and gives
    /// the keyboard back. True when used.
    private func askTakes(keyCode: UInt16, mods: NSEvent.ModifierFlags) -> Bool {
        guard ui.partAsk != nil, ui.askFieldFocused else { return false }
        // Not while an input method is composing: its ↵ confirms the composition and its Esc cancels it.
        if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        switch keyCode {
        case 53 where mods.isEmpty:
            ui.closeAsk()
        case 36 where mods == .shift, 76 where mods == .shift:
            (window.firstResponder as? NSTextView)?.insertNewlineIgnoringFieldEditor(nil)
        case 36 where mods.isEmpty, 76 where mods.isEmpty:
            Task { await ui.sendAsk() }
        default:
            return false
        }
        return true
    }

    /// Pick mode's keys: Esc leaves, ← ↑ ⇧⇥ and → ↓ ⇥ move round the targets, ↵ picks. Every other key without ⌘ is
    /// taken and dropped, so nothing is typed into the terminal behind; ⌘ shortcuts go on (⌘K ends the mode).
    private func pickTakes(keyCode: UInt16, mods: NSEvent.ModifierFlags) -> Bool {
        switch PickKeys.action(keyCode: keyCode, mods: mods) {
        case .leave: ui.endPick()
        case .move(let step): ui.movePick(step)
        case .pick: ui.pick(ui.pickFocus)
        case .swallow: break
        case .passOn: return false
        }
        return true
    }

    /// How a request reaches a tab's agent: Claude Code and Codex are typed into the way Chat sends (they are checked to
    /// be ready first); any other agent gets a paste with no Return, and its tab opens so the person sends it there.
    /// Never a Terminal tab.
    private func sendRequest(_ text: String, to tab: TabItem) async -> PartAskSent {
        guard tab.isAgent else { return .failed }
        switch PartAsks.route(for: tab.kind) {
        case .type:
            return await typeRequest(text, tab: tab)
        case .paste:
            guard let surface = store.surface(for: tab.id) else { return .failed }
            surface.pasteGuarded(text)
            ui.hideHome()
            if model.selectedTabID != tab.id { actions.perform(.tabFocus(tab.id)) }
            ui.focusTerminal()
            return .pasted
        }
    }

    /// Text typed into the tab's agent the way Chat sends, without touching its message box: the one typing path that
    /// Make it yours' requests, Hand off's note request and a mod's sends (I3) share. Only a live Claude Code or Codex
    /// tab whose agent is ready (`agentReady`); the host types it only while the agent is the session's foreground
    /// process, sanitized, as one bracketed paste and a Return. Keeps apart the one case a yes or no can't say: written
    /// but never answered, which may have gone in and is never sent again.
    private func typeRequest(_ text: String, tab: TabItem) async -> PartAskSent {
        guard let launch = model.launches[tab.id], ChatLive.allows(launch, linked: chatLinked(tab.id)),
              let agent = ChatLive.hookAgent(launch.kind), let session = store.session(of: tab.id),
              let link = AgentLink.forSession(session), await agentReady(tab.id, kind: launch.kind) else { return .failed }
        switch await link.type(session: session, agent: agent, text: text) {
        case .answered(.typed):
            ui.chats.showEnd(tab.id, sent: text)
            return .sent
        case .unconfirmed:
            return .unconfirmed
        case .answered, .notSent:
            return .failed
        }
    }

    /// Hand off's note request (T5.14): `typeRequest`. True once it went in.
    func typeIntoAgent(_ text: String, tab: TabItem) async -> Bool {
        await typeRequest(text, tab: tab) == .sent
    }

    /// Which launch and conversation the tab runs now: a mod's send goes only into the one the person said yes for.
    func sendIdentity(_ id: String) -> AgentSendQueue.AgentIdentity {
        let tab = model.tabs.first { $0.id == id }
        return .init(launch: model.launches[id]?.resumeKey, session: tab.flatMap { agentSession($0)?.id })
    }

    /// A mod's send (I3), typed the way `typeRequest` types, with more checks, since nobody is watching: the tab still
    /// runs the agent and conversation it was meant for (checked before, after the wait for the prompt, and right
    /// before the write), the agent's prompt row is drawn and empty, so Return can't send the person's half typed
    /// words, and right before the write the queue's `stillOK` (a fresh stop, no key just pressed) holds again.
    /// `notReady`: nothing went, try again later. Its Chat goes to the end, but the text never joins the person's own
    /// queued messages.
    private func typeModSend(_ text: String, tab: TabItem, expect: AgentSendQueue.AgentIdentity,
                             stillOK: @MainActor () -> Bool) async -> AgentSendQueue.Delivery {
        // Which gate held a send, by name only (MS0.2: a Codex send was never typed and nothing said why).
        let held = { (gate: String) in Self.sendLog.info("send to \(tab.id, privacy: .public) held: \(gate, privacy: .public)") }
        guard let launch = model.launches[tab.id], ChatLive.allows(launch, linked: chatLinked(tab.id)),
              let agent = ChatLive.hookAgent(launch.kind), let session = store.session(of: tab.id),
              let link = AgentLink.forSession(session) else { held("no live link"); return .failed }
        guard sendIdentity(tab.id).same(as: expect) else { held("agent changed"); return .agentChanged }
        guard await agentReady(tab.id, kind: launch.kind) else { held("not ready"); return .notReady }
        guard hasTab(tab.id), sendIdentity(tab.id).same(as: expect) else { held("agent changed"); return .agentChanged }
        guard let screen = store.surface(for: tab.id)?.viewportText(), ChatLive.inputEmpty(launch.kind, screen: screen)
        else {
            held("prompt row not empty")
            #if DEBUG
            let bottom = store.surface(for: tab.id)?.viewportText().map { ChatLive.bottomLines($0, count: 6) } ?? "no screen"
            Self.sendLog.debug("screen bottom: \(bottom, privacy: .public)")
            #endif
            return .notReady
        }
        guard store.session(of: tab.id) == session, sendIdentity(tab.id).same(as: expect) else { held("agent changed"); return .agentChanged }
        guard stillOK() else { held("not at rest"); return .notReady }
        // Strict: the host takes hidden characters out too (an older host gets nothing).
        switch await link.type(session: session, agent: agent, text: text, strict: true) {
        case .answered(.typed):
            ui.chats.showEnd(tab.id)
            return .sent
        case .answered(.busy):
            // Input still waits, or the agent's bracketed paste is off (the host holds a mod's send to it): next stop.
            held("host busy")
            return .notReady
        case .unconfirmed:
            return .unconfirmed
        case .answered(let other):
            held("host said \(other)")
            return .failed
        case .notSent:
            held("host not reached")
            return .failed
        }
    }

    /// A mod's send to an agent Coral can't type into, on the person's Paste: into that tab's terminal only, with no
    /// Return, only while the agent is its foreground process. It never brings the tab forward or takes the keyboard.
    private func pasteModSend(_ text: String, tab: TabItem, expect: AgentSendQueue.AgentIdentity)
        -> AgentSendQueue.Delivery {
        guard sendIdentity(tab.id).same(as: expect) else { return .agentChanged }
        guard let surface = store.existing(tab.id) else { return .failed }
        let wanted: HookAgent? = switch tab.kind {
        case .openCode: .openCode
        case .copilot: .copilot
        case .antigravity: .antigravity
        case .pi: .pi
        case .claudeCode: .claudeCode
        case .codex: .codex
        case .shell: nil
        }
        guard let wanted, typedAgents.inFront[tab.id] == wanted else { return .notReady }
        surface.pasteGuarded(text)
        return .sent
    }

    // MARK: Agent commands (AC1 to AC4)

    /// The tab's agent's recent replies, oldest first: their "! command" lines (`AskedCommands`) are what vouches for
    /// a line on its screen. Empty for a tab whose transcript Coral doesn't read.
    func agentReplies(in tabID: String) -> [ChatItem] {
        guard let tab = model.tabs.first(where: { $0.id == tabID }), tab.kind == .claudeCode || tab.kind == .codex
        else { return [] }
        let session = ui.chats.session(for: tab, in: model.tabs)
        return session.items.suffix(60).filter { $0.entry.kind == .reply }
    }

    /// A line on screen that no reply vouches for yet: the reply may be in the file and not read.
    func refreshAgentReplies(_ tabID: String) {
        guard let tab = model.tabs.first(where: { $0.id == tabID }), tab.kind == .claudeCode || tab.kind == .codex
        else { return }
        let session = ui.chats.session(for: tab, in: model.tabs)
        Task { await session.refreshIfChanged() }
    }

    /// "Claude 1": the name the tab's agent goes by.
    func agentName(of tabID: String) -> String? {
        model.launches[tabID].map { PreviewPolicy.agentWord($0.agentName) }
    }

    /// Whether Run can type into the tab's agent now: the same gate as Chat's live sends, then the screen. The agent
    /// must show its prompt with nothing in it; the person's own words there make it `draft` (AC3), a turn under way
    /// or a dialog in the prompt's place `working`.
    func agentCommandState(_ tabID: String) -> AskedCommandRunState {
        guard let launch = model.launches[tabID], ChatLive.allows(launch, linked: chatLinked(tabID)),
              ChatLive.hookAgent(launch.kind) != nil, let session = store.session(of: tabID),
              AgentLink.forSession(session) != nil else { return .unavailable }
        // The live screen, not the part scrolled back to (the person may have scrolled up to the reply).
        guard let screen = store.surface(for: tabID)?.activeText() else { return .unavailable }
        let ready = ChatLive.ready(launch.kind, screen: screen, started: model.hasHostState(of: tabID))
        guard ready, !ChatLive.working(launch.kind, screen: screen) else { return .working }
        return ChatLive.inputEmpty(launch.kind, screen: screen) ? .ready : .draft
    }

    /// Run on a command's card (AC1): "! command" typed into the agent as one bracketed paste and a Return, through
    /// the session host (strict: what draws nothing goes, as for a mod's send). Only from the person's click, and only
    /// while `agentCommandState` is `ready` right before the write. Nil when it went in; else what to tell the person.
    func runAgentCommand(_ command: AskedCommand, tab tabID: String) async -> String? {
        let name = agentName(of: tabID) ?? "The agent"
        // The conversation still asked for it: after /clear or a resume, the card's command is the old one's.
        let asked = agentReplies(in: tabID).flatMap { AskedCommands.commands(inReply: $0.entry.text) }.map { AskedCommand($0).text }
        guard asked.contains(command.text) else { return "\(name) no longer asks for that command" }
        return await sendAgentLine(command.typed, tab: tabID)
    }

    // MARK: Rules the agent asks to allow (AL1 to AL5)

    /// The folder the tab's agent works in: its project settings live in `.claude` there.
    func allowFolder(of tabID: String) -> String? {
        guard let tab = model.tabs.first(where: { $0.id == tabID }) else { return nil }
        if let folder = model.launches[tabID]?.workingFolder ?? model.projects.first(where: { $0.id == tab.projectID })?.folder {
            return folder
        }
        #if DEBUG
        // A sample tab has no folder: `-SampleAllowFolder PATH` gives it one, for renders of AL1 to AL5.
        return LaunchArgument.string("SampleAllowFolder")
        #else
        return nil
        #endif
    }

    func agentKind(of tabID: String) -> AgentKind? {
        model.tabs.first(where: { $0.id == tabID })?.kind
    }

    /// The tab's recent conversation, oldest first: the person's messages too, so an ask the person answered by
    /// sending something else is over.
    func allowItems(in tabID: String) -> [ChatItem] {
        guard let tab = model.tabs.first(where: { $0.id == tabID }), tab.kind == .claudeCode else { return [] }
        return Array(ui.chats.session(for: tab, in: model.tabs).items.suffix(60))
    }

    /// "Open settings.json on the right": the file pane beside the tab, open (not closed when it already shows).
    func showAllowFile(_ path: String, tab tabID: String) {
        guard let tab = model.tabs.first(where: { $0.id == tabID }) else { return }
        if ui.fileShown[tabID]?.path != path { ui.toggleFile(path, for: tab) }
    }

    /// Where a file a reply names (FE1) is: inside the tab's folder only, after links, in a folder that exists.
    /// Nil, with what to tell the person, otherwise.
    func addPath(_ add: FileAdd, tab tabID: String) -> (path: String?, problem: String?) {
        guard let folder = allowFolder(of: tabID) else { return (nil, "\(add.file) isn't in this project") }
        let root = URL(filePath: folder).resolvingSymlinksInPath().standardizedFileURL.path
        let path = URL(filePath: folder).appending(path: add.file).standardizedFileURL
        let parent = path.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isFolder), isFolder.boolValue else {
            return (nil, "\(parent.lastPathComponent)/ isn't there yet")
        }
        let real = (FileManager.default.fileExists(atPath: path.path) ? path : parent).resolvingSymlinksInPath()
            .standardizedFileURL.path
        guard real == root || real.hasPrefix(root + "/") else { return (nil, "\(add.file) isn't in this project") }
        return (path.path, nil)
    }

    /// Add to <file> (FE1): the file on the right, in the editor, the lines at its end and not saved. A file that
    /// isn't one Add appends to just opens.
    func addToFile(_ add: FileAdd, tab tabID: String) {
        let found = addPath(add, tab: tabID)
        guard let path = found.path, let tab = model.tabs.first(where: { $0.id == tabID }) else {
            ui.showToast(Toast(text: found.problem ?? "\(add.file) isn't in this project"))
            return
        }
        if ui.fileShown[tabID]?.path != path { ui.toggleFile(path, for: tab) }
        guard add.appends, let doc = ui.fileShown[tabID] else { return }
        doc.root = allowFolder(of: tabID)
        Task { @MainActor in
            if let problem = await doc.startEditing(adding: add.lines) { self.ui.showToast(Toast(text: problem)) }
        }
    }

    func openAddFile(_ add: FileAdd, tab tabID: String) {
        let found = addPath(add, tab: tabID)
        guard let path = found.path, let tab = model.tabs.first(where: { $0.id == tabID }) else {
            ui.showToast(Toast(text: found.problem ?? "\(add.file) isn't in this project"))
            return
        }
        if ui.fileShown[tabID]?.path != path { ui.toggleFile(path, for: tab) }
    }

    /// Open in SQL editor (SQ1): beside the tab whose agent wrote it. Only SQL a recent reply holds, or the open Chat's
    /// own block; nothing runs.
    func openSQL(_ sql: String, tab tabID: String) {
        guard let tab = model.tabs.first(where: { $0.id == tabID }), SQLScan.isOffered(sql) else { return }
        ui.showSQL(sql, folder: allowFolder(of: tabID), for: tab)
    }

    /// What a block of SQL in the tab can do (SB1, SB4).
    func sqlActions(for tabID: String) -> SQLBlockActions {
        SQLBlockActions(
            model: { [weak self] sql in
                guard let self, let tab = self.model.tabs.first(where: { $0.id == tabID }), SQLScan.isOffered(sql) else { return nil }
                return self.ui.sqlModel(sql, folder: self.allowFolder(of: tabID), for: tab)
            },
            open: { [weak self] sql in self?.openSQL(sql, tab: tabID) },
            run: { [weak self] model, target in self?.runSQL(model, on: target, tab: tabID) },
            makeBranch: { [weak self] model in
                self?.openSQL(model.original, tab: tabID)
                if self?.ui.sqlShown[tabID] === model { model.askBranch() }
            },
            terminal: { [weak self] command in self?.ui.typeInTerminal?(command, tabID) })
    }

    /// The person picked a database in a block's Run on…: the editor shows first, then it runs there, past the same
    /// checks as its own Run. Never over edits: what runs is what the block shows.
    private func runSQL(_ model: SQLModel, on target: SQLTarget, tab tabID: String) {
        openSQL(model.original, tab: tabID)
        guard ui.sqlShown[tabID] === model else {
            ui.showToast(Toast(text: "Press Run in the SQL editor"))
            return
        }
        guard !model.running, !model.making else {
            ui.showToast(Toast(text: "It is still running"))
            return
        }
        model.clearSelection()
        model.pick(target)
        guard model.text == model.original else {
            ui.showToast(Toast(text: "This SQL has your edits. Press Run."))
            return
        }
        // Only a whole block of a finished reply: never one still being written.
        func lines(_ sql: String) -> [String] { sql.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        let whole = lines(model.original)
        guard ui.allowAsks.sql(in: tabID).contains(where: { lines($0) == whole }) else {
            ui.showToast(Toast(text: "Read it through, then press Run"))
            return
        }
        Task { @MainActor [weak self] in
            // The login's lists are read again first. It runs only if nothing changed meanwhile.
            await model.check()
            guard let self, self.ui.sqlShown[tabID] === model, model.text == model.original, !model.hasSelection,
                  model.isOn(target), model.canRun else { return }
            model.run()
        }
    }

    /// ⌘K › Open SQL from the last reply.
    func openLastSQL() -> Bool {
        guard let tab = model.selectedTab else { return false }
        guard let sql = ui.allowAsks.sql(in: tab.id).last else {
            ui.showToast(Toast(text: "No SQL in the recent replies"))
            return false
        }
        openSQL(sql, tab: tab.id)
        return true
    }

    /// The person pasted Copy mention's copy at an agent's own prompt in Terminal: the paste is the permission (T5.24).
    private func mentionPasted(_ mention: AgentMention, in tabID: String) {
        guard MentionMenu.isOn, let tab = model.tabs.first(where: { $0.id == tabID }), tab.isAgent,
              let other = ui.mentionCandidates(tab).first(where: { $0.id == mention.tab })?.tab else { return }
        Task { @MainActor in
            // The words name the tab by its short id: they must be that tab's now, or they would name another.
            await MentionAliases.shared.refresh()
            guard let now = ui.mention(of: other.id), now.alias == mention.alias, now.run == mention.run,
                  !ui.chats.mentions.grant([now], from: tabID).isEmpty else { return }
            ui.showToast(Toast(text: "\(tab.shortName) can send \(now.title) one message"))
        }
    }

    /// Cancel on a mention's receipt: its message leaves the other tab's queue too.
    func cancelMention(_ grant: MentionGrant) {
        guard let nonce = ui.chats.mentions.cancel(grant.id) else { return }
        if let held = ui.chats.sends.held[grant.to]?.first(where: { $0.send.nonce == nonce }) {
            ui.chats.sends.cancel(held.id, tab: grant.to)
            return
        }
        ui.chats.mentions.ended(nonce: nonce, .cancelled)
    }

    /// Text for the tab's agent, not sent: in front of the message box's own in Chat, else pasted at its prompt.
    func draftForAgent(_ text: String, tab tabID: String) {
        guard let tab = model.tabs.first(where: { $0.id == tabID }), tab.isAgent else { return }
        if ui.face(for: tab) == .chat {
            ui.restoreComposer(tabID, text: text)
            return
        }
        guard agentCommandState(tabID) == .ready, let surface = store.existing(tabID) else {
            Clipboard.copy(text)
            ui.showToast(Toast(text: "Copied. \(tab.shortName)'s prompt isn't free."))
            return
        }
        surface.pasteGuarded(text)
    }

    /// FE5: a file `coral-edit` asked for, in the pane beside the tab it ran in. Nil when the tab is gone.
    func openForEditor(_ path: String, tab tabID: String) -> FileDoc? {
        guard let tab = model.tabs.first(where: { $0.id == tabID }) else { return nil }
        if ui.fileShown[tabID]?.path != path { ui.toggleFile(path, for: tab) }
        return ui.fileShown[tabID]
    }

    /// One line typed into the tab's agent with a Return (Tell Claude 1 to go on), only on the person's click and
    /// only while its prompt is empty and it waits, as Run does. Nil when it went in; else what to tell the person.
    func sendAgentLine(_ text: String, tab tabID: String) async -> String? {
        let name = agentName(of: tabID) ?? "The agent"
        guard let launch = model.launches[tabID], let agent = ChatLive.hookAgent(launch.kind),
              let session = store.session(of: tabID), let link = AgentLink.forSession(session)
        else { return "Coral can't type into \(name)" }
        switch agentCommandState(tabID) {
        case .ready: break
        case .draft: return "Your draft is in the prompt"
        case .working: return "\(name) is busy. Try again when it stops."
        case .unavailable: return "Coral can't type into \(name)"
        }
        switch await link.type(session: session, agent: agent, text: text, strict: true) {
        case .answered(.typed): return nil
        case .answered(.busy): return "\(name) is busy. Try again when it stops."
        case .unconfirmed: return "Not sure it went in. Check \(name)'s prompt."
        case .answered, .notSent: return "Coral can't type into \(name)"
        }
    }

    /// Whether the person's message sent at `since` is in the tab's transcript yet (I3: a mod's send waits for it).
    private func personSeen(_ id: String, since: Date) async -> AgentSendQueue.PersonCheck {
        guard let tab = model.tabs.first(where: { $0.id == id }), ui.chats.liveTab(id) != nil else { return .unreadable }
        let session = ui.chats.session(for: tab, in: model.tabs)
        guard session.file != nil else { return .unreadable }
        await session.refreshIfChanged()
        let theirs = session.items.last {
            $0.fromMod == nil && $0.entry.kind == .prompt && ($0.entry.at.map { $0 >= since - 1 } ?? false)
        }
        return theirs?.entry.at.map { .seen($0) } ?? .notYet
    }

    /// Waits up to 3 s, looking every 100 ms, until the agent can take a message: Claude Code's prompt box is drawn,
    /// and neither agent shows a dialog that Return would answer (`ChatLive`).
    private func agentReady(_ tabID: String, kind: AgentKind) async -> Bool {
        for _ in 0..<30 {
            if let screen = store.surface(for: tabID)?.viewportText(),
               ChatLive.ready(kind, screen: screen, started: model.hasHostState(of: tabID)) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}

// MARK: Actions (F.2)

extension WorkspaceWindowController: CoralActionWindow {
    /// The actions that need the window. Keys, menus and buttons reach these through `actions.perform`.
    func run(_ action: CoralAction) -> Bool {
        switch action {
        case .tabNew:
            // ⌘T: right after the open tab, unless a sheet is up. A plain Terminal unless Settings' "+ and ⌘T open"
            // asks for an agent.
            guard window.attachedSheet == nil, !(ui.connectionsShown && ui.connectionsSheet != nil) else { return false }
            ui.hideCard()
            ui.closeOverlays(refocus: false)
            guard let placement = starter.placementForNewTab() else { return false }
            starter.openNewTab(at: placement)
        case .tabNewIn(let project, let terminal):
            // `tab.new` with what it takes (docs/39 section 3.2): in that project, made the open one first.
            guard canOpenTerminal, !ui.connectionsShown || ui.connectionsSheet == nil else { return false }
            if let project, project != model.selectedProjectID || model.allShown {
                guard model.projects.contains(where: { $0.id == project }) else { return false }
                actions.perform(.projectSwitch(project))
            }
            ui.hideComposer(refocus: false)
            ui.hideCard()
            ui.closeOverlays(refocus: false)
            guard let placement = starter.placementForNewTab() else { return false }
            if terminal { return starter.openTerminal(at: placement) != nil }
            starter.openNewTab(at: placement)
        case .tabClose(let id):
            // A tab at work asks first; a tab in its own worktree asks with its own sheet.
            closeTabAsking(id)
        case .projectAddFolder(let folder):
            // A folder on this Mac, as Add project… adds one; one already added opens.
            var isFolder: ObjCBool = false
            guard window.attachedSheet == nil, FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder),
                  isFolder.boolValue else { return false }
            actions.addProject(folder: folder)
        case .agentsOrder(let tabs):
            ui.agentOrder = tabs
        case .windowMinimize:
            window.miniaturize(nil)
        case .windowZoom:
            guard !window.styleMask.contains(.fullScreen) else { return false }
            window.zoom(nil)
        case .windowFullscreen:
            window.toggleFullScreen(nil)
        case .windowClose:
            window.performClose(nil)
        case .settingsOpen(let page):
            SettingsWindowController.shared.show(page: page)
        case .lookAppearance(let choice):
            TerminalSettings.shared.theme = choice
        case .lookTheme(let name):
            // One of Coral's own, one of the gallery's, or a theme file that loads (in a build that places views, where
            // theme files are listed): one that doesn't would show Coral's own and say nothing.
            guard CoralTheme(name: name) != nil || LookThemes.shared.theme(name, in: ui.yoursLayout.folder) != nil else { return false }
            TerminalSettings.shared.colorTheme = name == CoralTheme.coral.rawValue ? nil : .one(name)
        case .tabMoveUp(let id):
            return moveTab(id, by: -1)
        case .tabMoveDown(let id):
            return moveTab(id, by: 1)
        case .tabCloseOthers(let id):
            let tabs = TabMenus.otherTabs(than: id, in: model, strip: ui.layout.hasTabStrip)
            return closeTabsAsking(tabs, title: TabMenus.closeTitle(tabs.count, which: "other"))
        case .tabCloseAfter(let id):
            let tabs = TabMenus.tabsAfter(id, in: model, strip: ui.layout.hasTabStrip)
            return closeTabsAsking(tabs, title: TabMenus.closeTitle(tabs.count, which: ui.layout.tabbar.contains(.tabStrip) ? "to the right" : "below"))
        case .tabReopen(let id):
            return reopenClosed(id)
        case .serverStop(let id):
            return servers.stop(id)
        case .serverStart(let id):
            return canOpenTerminal && servers.start(id)
        case .serverOpen(let id):
            return servers.open(id)
        case .serverPreview(let id):
            return previewServer(id)
        case .tabHandOff(let id):
            guard let handoffs = starter.handoffs, model.launches[id] != nil,
                  let tab = model.tabs.first(where: { $0.id == id }) else {
                menus.notInBuild()
                return false
            }
            handoffs.request(tab)
        case .projectAdd:
            guard window.attachedSheet == nil else { return false }
            showAddProject()
        case .agentNew:
            ui.showComposer(model: model)
        case .agentFace:
            guard let tab = model.selectedTab, tab.isAgent else { return false }
            ui.toggleFace(tab)
        case .agentFocus(let id):
            // Only an agent of the list on screen, and only for a layout with an agent block: a name never reaches a
            // tab the person can't see, and a pick with nowhere to show is no success.
            guard ui.layout.root.shownBlocks.contains(.agent),
                  model.scopeTabs().contains(where: { $0.id == id && $0.isAgent }) else { return false }
            ui.pickAgent(id)
        case .agentNext, .agentPrevious:
            guard ui.layout.root.shownBlocks.contains(.agent) else { return false }
            return ui.pickAgent(step: action == .agentNext ? 1 : -1, in: model.scopeTabs())
        case .splitNew(let id):
            // ⌘D (T1.2): a Terminal in the tab's folder, shown beside it as one pair. Not from the home, which has no
            // tab on screen to split. A tab named from its menu opens first.
            guard canOpenTerminal, !ui.connectionsShown, let id = id ?? (ui.homeShown ? nil : model.selectedTabID),
                  model.tabs.contains(where: { $0.id == id }) else { return false }
            if model.selectedTabID != id || ui.homeShown {
                ui.hideHome()
                actions.perform(.tabFocus(id))
            }
            guard let tab = model.selectedTab, let placement = starter.placementForNewTab(beside: true) else {
                return false
            }
            ui.hideComposer(refocus: false)
            ui.hideCard()
            ui.closeOverlays(refocus: false)
            guard let new = starter.openTerminal(at: placement) else { return false }
            actions.perform(.splitWith(tab.id, new))
            // The new side slides in where you look: no "filed under" note, whose Move would part the pair.
            actions.dismissToast()
        case .terminalNew:
            guard canOpenTerminal, let placement = starter.placementForNewTab() else { return false }
            ui.hideComposer(refocus: false)
            ui.hideCard()
            ui.closeOverlays(refocus: false)
            starter.openTerminal(at: placement)
        case .terminalHome:
            // ⌥⌘T (T2.11, Figma K1): a Terminal in Home's start folder from wherever you are, with All showing it.
            // ⌘T keeps meaning a Terminal in this project.
            guard canOpenTerminal, !ui.connectionsShown || ui.connectionsSheet == nil else { return false }
            ui.hideComposer(refocus: false)
            ui.hideCard()
            ui.closeOverlays(refocus: false)
            let placement = starter.placementInHome()
            let fromProject = !model.allShown && model.selectedProject.map { !model.isHome($0.id) } == true
            if model.allAvailable { actions.perform(.projectAll) }
            guard starter.openTerminal(at: placement) != nil else { return false }
            // Said when it took you out of a project, so the jump isn't a surprise; the key is in the words. Coral's own
            // notice, not a plain one: it names a folder.
            if fromProject {
                let key = ShortcutMap.combo(.newTerminalInHome, overrides: TerminalSettings.shared.shortcuts).shown
                actions.showToast(Toast(text: "New Terminal in Home, in \(Project.shownPath(placement.folder ?? model.homeFolder)) · \(key)"))
            }
        case .overview:
            ui.showHome()
        case .searchOpen:
            if !ui.searchShown { ui.openSearch(commands: true) }
        case .searchFind:
            if !ui.searchShown { ui.openSearch(commands: false) }
        case .commandRun:
            SavedCommandsStore.shared.loadIfNeeded()
            if !ui.runShown { ui.openRun() }
        case .sidebarToggle:
            ui.toggleSidebar(projectRow: TopBar.projectRow(model),
                             switchRow: SwitchList.rows(model).firstIndex(of: .project(model.selectedProjectID)) ?? 0)
        case .inspectorToggle:
            ui.toggleInspector()
        case .imagesShow:
            return showImages()
        case .screenshotTake:
            ScreenshotFlow.start()
        case .focusToggle:
            ui.toggleFocus()
        case .groupClose(let id):
            guard window.attachedSheet == nil, starter.closing == nil else { return false }
            closeGroupAsking(id)
        case .yoursPick:
            guard PartsManager.shared.isAvailable, canOpenTerminal else { return false }
            ui.togglePick()
        case .yoursAsk:
            guard PartsManager.shared.isAvailable, canOpenTerminal else { return false }
            ui.openAsk(.new, anchor: nil)
        case .yoursShow(let id):
            guard PartsManager.shared.isAvailable, canOpenTerminal, !BundledMods.coralsOwn.contains(id),
                  let slot = ui.layout.slot(of: id) else { return false }
            ui.showYours(id, tab: model.selectedTab)
            // What opens under a chip takes the keyboard itself; anywhere else it goes back to the tab.
            if slot != .topbar { ui.focusTerminal() }
        case .yoursMove(let id, let slot):
            // Coral's own pieces drawn from files have places of their own (P4.6).
            guard PartsManager.shared.isAvailable, canOpenTerminal, !BundledMods.coralsOwn.contains(id) else { return false }
            if slot == CoralAction.yoursOut {
                guard ui.layout.slot(of: id) != nil else { return false }
                ui.removeYours(id)
                ui.focusTerminal()
            } else {
                // Only a view the folder holds, into a slot this layout has: the name alone never writes a file.
                guard PartsManager.shared.parts[id] != nil, let slot = LayoutSlot(rawValue: slot),
                      ui.layout.slotsForViews.contains(slot) else { return false }
                ui.moveYours(id, to: slot, tab: model.selectedTab)
                if slot != .topbar { ui.focusTerminal() }
            }
        case .projectMove(let id, let index): return moveProjectSaying(id, toPlace: index)
        case .projectRemove(let id): return removeProjectAsking(id)
        case .projectEnv(let id): return openEnv(project: id)
        case .projectCommands(let id): return openCommands(project: id)
        case .sqlOpen: return openLastSQL()
        case .tabPeek(let id): return peek(id, by: nil)
        case .terminalScroll(let how): return scrollOpenTerminal(how)
        case .appHide: NSApp.hide(nil)
        case .appWhatsNew: return openWhatsNew()
        case .appZoomIn: return changeTextSize(.bigger)
        case .appZoomOut: return changeTextSize(.smaller)
        case .appZoomReset: return changeTextSize(.actual)
        case .appFeedback: return openFeedback()
        case .appRate: return openRating(at: .stars)
        case .terminalSearch(let text):
            // The Terminal face's own (the Chat face's find is a later lane).
            // Never behind a sheet: the bar would take the keys from it (code review).
            guard canOpenTerminal, !ui.homeShown, !ui.connectionsShown, let tab = model.selectedTab, ui.face(for: tab) == .terminal
            else { return false }
            ui.hideCard()
            return FindBarSteps.open(tab.id, text: text, ui: ui, store: store)
        case .overlayClose(let id): return ui.closeOverlay(id, of: nil) == nil
        case .yoursOpen(let id, let slot, let props): return openYours(id, as: slot, props: props, by: nil) == nil
        case .layoutSet(let text): return setWholeLayout(text, by: nil) == nil
        case .yoursFloating:
            guard PartsManager.shared.isAvailable, !ui.layout.floating.isEmpty else { return false }
            ui.toggleFloating()
        case .layoutNode(let id, let hidden):
            guard PartsManager.shared.isAvailable else { return false }
            return ui.changeLayout(hidden == nil ? .toggle(id) : hidden == true ? .hide(id) : .show(id))
        case .layoutSelect(let stack, let child):
            guard PartsManager.shared.isAvailable else { return false }
            return ui.changeLayout(.select(stack: stack, child: child))
        case .layoutResize(let id, let size):
            guard PartsManager.shared.isAvailable else { return false }
            return ui.changeLayout(.resize(id, size))
        case .layoutReset:
            guard PartsManager.shared.isAvailable else { return false }
            return ui.resetLayout()
        case .tabBarBack:
            guard PartsManager.shared.isAvailable else { return false }
            return ui.backToCoralsTabBar(model: model)
        case .layoutChoose:
            guard PartsManager.shared.isAvailable, canOpenTerminal else { return false }
            ui.toggleLayoutList()
        case .layoutUse(let name):
            // Only a layout the list holds, by its file's name; either of Coral's own names is Coral's own.
            guard PartsManager.shared.isAvailable, canOpenTerminal else { return false }
            let entry = YoursLayout.isOwn(name) ? LayoutEntry.own : ui.yoursLayout.entries.first { $0.name == name }
            guard let entry else { return false }
            ui.takeLayout(entry, byName: true)
        case .layoutClone:
            guard PartsManager.shared.isAvailable, canOpenTerminal else { return false }
            return ui.duplicateLayout()
        case .layoutAdd:
            guard PartsManager.shared.isAvailable, canOpenTerminal else { return false }
            addLayoutFromFile()
        case .herdrBring(let link):
            guard PartsManager.shared.isAvailable, HerdrBringIn.isBuilt, canOpenTerminal else { return false }
            return ui.openHerdr(link: link)
        case .historyOpen:
            guard PartsManager.shared.isAvailable, ui.history?.isRunning == true, canOpenTerminal else { return false }
            ui.openHistory()
        case .tabSnoozeCustom(let id):
            guard window.attachedSheet == nil, let tab = model.tabs.first(where: { $0.id == id }) else { return false }
            Task { await askSnoozeTime(for: tab) }
        case .tabFocus, .tabNext, .tabPrevious, .tabBack, .tabForward, .tabRename, .tabPin, .tabSettle, .tabUnsettle, .tabSnooze, .tabWake, .tabKeep, .tabFile, .groupNew, .groupRename, .groupToggle,
             .groupTint, .groupUngroup, .groupBranch, .projectRename, .projectColor, .projectSwitch, .projectJump, .projectAll,
             .sidebarMode, .sidebarAll, .moveUndo, .clipboardWrite, .recipeSave, .tabRenameTo, .tabMove, .projectRenameTo,
             .splitWith, .splitSwap, .splitSeparate, .splitZoom, .splitFocusLeft, .splitFocusRight:
            // Run on the workspace by `CoralActions`.
            return false
        }
        return true
    }
}

extension WorkspaceWindowController {
    // MARK: Auto put away and limits (AS9)

    /// The rules as Settings › General › Tabs has them.
    private var autoAwayRules: AutoAwayRules {
        let settings = TerminalSettings.shared
        return .init(idleDays: settings.putAwayIdle.days, whenPRMerges: settings.putAwayMerged, keepOpenPR: settings.keepOpenPR)
    }

    /// Runs every rule a moment after the window opens (its tabs and marks are in by then), then every hour and when
    /// the Mac wakes. Between those only a PR mark turning merged puts a tab away.
    private func startAutoAway() {
        autoAwayTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.autoAwayReady = true
            while !Task.isCancelled {
                self?.runAutoAway()
                try? await Task.sleep(for: .seconds(3600), tolerance: .seconds(60))
            }
        }
        watchMarks()
    }

    /// AP1, AP2: what the rules put away now, with one toast and one ⌘Z. `idle` false: the merged rule only.
    func runAutoAway(idle: Bool = true) {
        let marks = TabMarks.shared
        // Nothing before the launch delay is over, not even the marks: what shows then may be stale, so what the first run
        // sees is a first sighting.
        guard autoAwayReady else { return }
        actions.autoPutAway(rules: autoAwayRules, pr: { tab in
            marks.mark(for: tab, mod: PRState.prMod).flatMap { placed in
                PRMark.of(mod: placed.mod, bundled: placed.bundled, state: placed.mark.state, label: placed.mark.label)
            }
        }, idle: idle)
    }

    /// Hears the marks: a PR that merged puts its tab away. Never the idle rule, which keeps its own times.
    private func watchMarks() {
        withObservationTracking {
            _ = TabMarks.shared.byTab
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.autoAwayTask != nil else { return }
                if TerminalSettings.shared.putAwayMerged { self.runAutoAway(idle: false) }
                self.watchMarks()
            }
        }
    }

    /// The limit card's keys (SZ4), when nothing text-like or the terminal holds them: ↵ snoozes, Esc puts it off.
    private func limitCardTakes(keyCode: UInt16, mods: NSEvent.ModifierFlags, typing: Bool) -> Bool {
        guard mods.isEmpty, keyCode == 36 || keyCode == 76 || keyCode == 53, !typing,
              !(window.firstResponder is SurfaceView), window.attachedSheet == nil, !ui.homeShown, !ui.connectionsShown,
              !ui.searchShown, ui.topMenu == nil, ui.listKeys == nil, let tab = model.selectedTab,
              ui.askCard(for: tab, in: actions) == nil, starter.handoffs?.entry(for: tab.id) == nil,
              let reset = LimitCardRule.shown(for: tab, asking: model.ask(for: tab.id) != nil, notNow: ui.limitNotNow)
        else { return false }
        if keyCode == 53 {
            withAnimation(.easeOut(duration: 0.18)) { ui.limitNotNow[tab.id] = reset }
        } else {
            actions.perform(.tabSnooze(tab.id, until: reset))
        }
        return true
    }

    /// Snooze's Custom… (AS9, Figma SZ1): a date and a time on the window's sheet, at least a minute from now. Return
    /// snoozes, Esc cancels.
    private func askSnoozeTime(for tab: TabItem) async {
        let now = Date()
        let alert = NSAlert()
        alert.messageText = "Snooze until…"
        alert.informativeText = "\(tab.title) comes back then, or sooner if it needs you."
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinute]
        picker.minDate = now.addingTimeInterval(60)
        picker.dateValue = SnoozePreset.tomorrow.date(now: now) ?? now.addingTimeInterval(3600)
        picker.sizeToFit()
        picker.setAccessibilityLabel("Snooze until")
        alert.accessoryView = picker
        alert.addButton(withTitle: "Snooze")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = picker
        guard await TrustSheets.present(alert, on: window, escapeButton: 1) == .alertFirstButtonReturn else { return }
        actions.perform(.tabSnooze(tab.id, until: max(picker.dateValue, Date().addingTimeInterval(60))))
    }

    /// A group's Close tabs… (T2.5): asks once for all of them, naming the agents still at work, then closes them.
    /// Worktrees stay on disk.
    private func closeGroupAsking(_ id: String) {
        guard let group = model.group(id) else { return }
        let tabs = model.tabs(inGroup: id)
        let alert = NSAlert()
        alert.messageText = Self.closeGroupTitle(group.name, count: tabs.count)
        alert.informativeText = Self.closeGroupDetail(tabs, worktrees: tabs.contains { model.launches[$0.id]?.worktree != nil })
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let response = await TrustSheets.present(alert, on: self.window, escapeButton: 1)
            guard response == .alertFirstButtonReturn else { return }
            // Only the tabs still in the group: one may have moved or closed while it asked.
            let ids = Set(tabs.map(\.id))
            self.starter.closeAsked(self.model.tabs(inGroup: id).map(\.id).filter(ids.contains))
            // Emptied, it goes; a tab that joined while it asked keeps it.
            self.actions.removeGroupIfEmpty(id)
        }
    }

    /// Close other tabs and Close tabs below (T2.12): one ask for them all, saying who is still at work, then the ones
    /// still open close. A tab opened while it asked stays.
    private func closeTabsAsking(_ ids: [String], title: String) -> Bool {
        guard window.attachedSheet == nil, starter.closing == nil else { return false }
        let tabs = model.tabs.filter { ids.contains($0.id) }
        guard !tabs.isEmpty else { return false }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = Self.closeGroupDetail(tabs, worktrees: tabs.contains { model.launches[$0.id]?.worktree != nil })
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let response = await TrustSheets.present(alert, on: self.window, escapeButton: 1)
            guard response == .alertFirstButtonReturn else { return }
            self.starter.closeAsked(tabs.map(\.id))
        }
        return true
    }

    /// ⌘W on one tab: asks first while it is at work (its agent working or waiting for you, a command running in a
    /// Terminal, a server it started), when Settings says so. An idle tab, or one in its own worktree (its sheet
    /// asks), goes on to close. While another sheet is up it waits: nothing at work closes unasked.
    private func closeTabAsking(_ id: String) {
        guard let tab = model.tabs.first(where: { $0.id == id }) else { return }
        // A lead whose started tabs still work (Figma AS7): close it alone, or stop them too.
        if askToStopTree(id, closing: true) { return }
        guard TerminalSettings.shared.askBeforeClose, model.launches[id]?.worktree == nil else {
            return starter.requestClose(id)
        }
        guard window.attachedSheet == nil, starter.closing == nil, !closeLookups.contains(id) else { return }
        // A title or process name can come from a program: one plain line.
        let name = PartFinding.plain(tab.isAgent ? tab.otherName : tab.title, limit: 40)
        let title = model.split(of: id) == nil ? "Close \(name)?" : "Close this side?"
        if let line = Self.closeAgentLine(tab) ?? Self.closeServersLine(model.serverItems(for: id).filter { !$0.stopped }.count) {
            return askToClose(id, title: title, line: line)
        }
        // An agent at rest comes back with ⇧⌘T. A Terminal: what runs in its foreground, from its session's host (a
        // few milliseconds).
        guard !tab.isAgent, let session = starter.surfaces.session(of: id) else { return starter.requestClose(id) }
        closeLookups.insert(id)
        Task { @MainActor [weak self] in
            let foreground = await Task.detached { PTYHostClient.foreground(of: session)?.name }.value
            guard let self else { return }
            self.closeLookups.remove(id)
            guard self.model.tabs.contains(where: { $0.id == id }) else { return }
            guard let command = Self.runningCommand(foreground) else { return self.starter.requestClose(id) }
            guard self.window.attachedSheet == nil, self.starter.closing == nil else { return }
            self.askToClose(id, title: title, line: "\(PartFinding.plain(command, limit: 40)) is still running. Closing stops it.")
        }
    }

    private func askToClose(_ id: String, title: String, line: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = line
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        Task { @MainActor [weak self] in
            guard let self else { return }
            let response = await TrustSheets.present(alert, on: self.window, escapeButton: 1)
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { TerminalSettings.shared.askBeforeClose = false }
            // It may have closed while it asked.
            guard self.model.tabs.contains(where: { $0.id == id }) else { return }
            self.starter.requestClose(id)
        }
    }

    /// What an agent tab's ask says, nil when it isn't at work. ⇧⌘T reopens it with its session.
    nonisolated static func closeAgentLine(_ tab: TabItem) -> String? {
        guard tab.isAgent else { return nil }
        switch tab.status {
        case .working: return "It's still working. ⇧⌘T brings it back."
        case .needsYou: return "It's waiting for you. ⇧⌘T brings it back."
        case .done, .idle: return nil
        }
    }

    /// The servers a tab started that still listen, nil with none.
    nonisolated static func closeServersLine(_ running: Int) -> String? {
        switch running {
        case 0: nil
        case 1: "A server is still running in it. Closing stops it."
        default: "\(running) servers are still running in it. Closing stops them."
        }
    }

    /// The command a Terminal runs in its foreground ("npm"), from its process name; nil when that is its shell at
    /// the prompt.
    nonisolated static func runningCommand(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let bare = name.hasPrefix("-") ? String(name.dropFirst()) : name
        return idleShells.contains(bare) ? nil : bare
    }

    private nonisolated static let idleShells: Set<String> = [
        "zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "xonsh", "elvish", "login",
    ]

    /// "Close 3 tabs in Release 2.0?"
    nonisolated static func closeGroupTitle(_ group: String, count: Int) -> String {
        count == 1 ? "Close the tab in \(group)?" : "Close \(count) tabs in \(group)?"
    }

    /// Who is still at work ("Search p95 is still working.", "Search p95 and Fix auth are still working."), and that
    /// worktrees stay; empty when neither applies.
    nonisolated static func closeGroupDetail(_ tabs: [TabItem], worktrees: Bool) -> String {
        let busy = tabs.filter { $0.isAgent && ($0.status == .working || $0.status == .needsYou) }.map(\.otherName)
        var lines: [String] = []
        switch busy.count {
        case 0: break
        case 1: lines.append("\(busy[0]) is still working.")
        default: lines.append("\(busy.dropLast().joined(separator: ", ")) and \(busy[busy.count - 1]) are still working.")
        }
        if worktrees { lines.append("Worktrees stay on disk.") }
        return lines.joined(separator: " ")
    }
}

// MARK: The menu bar

extension WorkspaceWindowController {
    /// View › Layout › Add from a File… and ⌘K (`layout.add`): a layout file picked from anywhere, asked about with
    /// Coral's own card before anything is copied (Figma Z3).
    func addLayoutFromFile() {
        guard window.attachedSheet == nil else { return }
        ui.closeOverlays(refocus: false)
        let panel = NSOpenPanel()
        panel.message = "Choose a layout file. Coral asks before it uses it."
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        TrustSheets.run(panel, on: window) { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel?.url else {
                    self?.ui.focusTerminal()
                    return
                }
                self.ui.addLayout(from: url)
            }
        }
    }

    /// Bring in from herdr's "Choose a file or folder…" (P8.8): a share's folder or a layout file, picked from anywhere.
    /// Nothing is read until `picked` hands it to Next.
    func chooseHerdrSource(_ picked: @escaping @MainActor (URL) -> Void) {
        guard window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose a herdr share's folder or a layout file."
        panel.allowedContentTypes = [.json, .folder]
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        TrustSheets.run(panel, on: window) { [weak panel] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel?.url else { return }
                picked(url)
            }
        }
    }
}

extension WorkspaceWindowController: NSMenuItemValidation {
    /// A menu bar item's action, named by its `representedObject` (`CoralAction.Name`). Only actions without
    /// arguments are on the menu bar.
    /// A project's environment variables on the right (Figma EV4): beside its open tab, or a new Terminal there. Not
    /// for Home: the home folder isn't a project to scan.
    @discardableResult
    func openEnv(project id: String?) -> Bool {
        guard let project = id.flatMap({ pid in model.projects.first { $0.id == pid } }) ?? model.selectedProject else {
            return false
        }
        guard !model.isHome(project.id), let folder = project.folder else {
            ui.showToast(Toast(text: "Open a project to see its environment variables"))
            return false
        }
        if model.selectedProject?.id != project.id { _ = actions.perform(.projectSwitch(project.id)) }
        if model.selectedTab?.projectID != project.id { _ = actions.perform(.tabNewIn(project: project.id, terminal: true)) }
        guard let tab = model.selectedTab, tab.projectID == project.id else { return false }
        ui.showEnv(root: folder, project: project.name, for: tab)
        return true
    }

    /// View › Environment Variables: the person's own menu click (`project.env` isn't run by name).
    @objc func openEnvFromMenu(_ sender: NSMenuItem) {
        openEnv(project: nil)
    }

    @objc func performCoralAction(_ sender: NSMenuItem) {
        // The person's own menu click runs what no script may (View › Take a Screenshot…, Help › Rate Coral Terminal…,
        // not by name).
        if let name = sender.representedObject as? String, let known = CoralAction.Name(rawValue: name), Self.menuOnly.contains(known) {
            actions.perform(known == .appRate ? .appRate : .screenshotTake)
            return
        }
        do {
            // A row naming what it acts on (File › Recently Closed) carries the name and its arguments.
            if let words = sender.representedObject as? [String], let name = words.first {
                try actions.run(name, Array(words.dropFirst()))
            } else {
                try actions.run(sender.representedObject as? String ?? "")
            }
        } catch {
            assertionFailure("\(sender.title) names no action: \(error)")
        }
    }

    /// Menu items whose action can't run by name: only the person's own click runs them.
    static let menuOnly: Set<CoralAction.Name> = [.screenshotTake, .appRate]

    /// File › New Terminal: a plain Terminal where ⌘T puts one (Figma C6), on a click. It has no key equivalent:
    /// ⌘T is the window's (and can be remapped or set to open an agent), and a menu key would fire whenever the
    /// window passes ⌘T on, as it does under the close worktree sheet.
    /// View › Hide Sidebar, Hide Inspector and Enter Focus: titled by what they'd do now, keyed by the shortcuts in force.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(performCoralAction(_:)),
              let name = (item.representedObject as? String).flatMap(CoralAction.Name.init(rawValue:)) else { return true }
        // With no project it opens in the home folder, listed in All.
        if name == .terminalNew || name == .terminalHome { return canOpenTerminal }
        // File › Reopen Closed Tab: dimmed while nothing is closed where ⇧⌘T looks.
        if name == .tabReopen { return canOpenTerminal && ui.recentlyClosed.next(in: model) != nil }
        if name == .imagesShow { return validateShowImages(item) }
        // View › Take a Screenshot…, keyed as set; works with no tab open too.
        if name == .screenshotTake {
            let combo = ShortcutMap.combo(.screenshot, overrides: TerminalSettings.shared.shortcuts)
            item.keyEquivalent = ShortcutKeys.menuKey(combo)
            item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
            return !ScreenshotFlow.running
        }
        // History › Back, Forward and the search, keyed as set.
        if name == .tabBack || name == .tabForward || name == .searchFind {
            if let command = name.shortcuts.first {
                let combo = ShortcutMap.combo(command, overrides: TerminalSettings.shared.shortcuts)
                item.keyEquivalent = ShortcutKeys.menuKey(combo)
                item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
            }
            switch name {
            case .tabBack: return canOpenTerminal && model.canGoBack
            case .tabForward: return canOpenTerminal && model.canGoForward
            default: return canOpenTerminal
            }
        }
        // View › Pick What to Change: only where Parts run (the item isn't on the menu elsewhere), keyed as set.
        if name == .yoursFloating {
            let none = ui.layout.floating.isEmpty
            item.title = ui.floatingShown ? "Hide Floating Panels" : "Show Floating Panels"
            if let command = name.shortcuts.first {
                let combo = ShortcutMap.combo(command, overrides: TerminalSettings.shared.shortcuts)
                item.keyEquivalent = ShortcutKeys.menuKey(combo)
                item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
            }
            return PartsManager.shared.isAvailable && !none
        }
        if name == .yoursPick {
            item.state = ui.pickMode ? .on : .off
            if let command = name.shortcuts.first {
                let combo = ShortcutMap.combo(command, overrides: TerminalSettings.shared.shortcuts)
                item.keyEquivalent = ShortcutKeys.menuKey(combo)
                item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
            }
            return PartsManager.shared.isAvailable && canOpenTerminal
        }
        // K3+++: View › Bigger, Smaller, Actual Size and Edit › Find…, keyed as set (⌘+ shown for the = key);
        // Help › Send Feedback… never behind a sheet.
        if [.appZoomIn, .appZoomOut, .appZoomReset, .terminalSearch].contains(name) {
            if let command = name.shortcuts.first {
                let combo = ShortcutMap.combo(command, overrides: TerminalSettings.shared.shortcuts)
                item.keyEquivalent = combo == .cmd("=") ? "+" : ShortcutKeys.menuKey(combo)
                item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
            }
            guard canOpenTerminal, !ui.homeShown, !ui.connectionsShown, let tab = model.selectedTab else { return false }
            // Find… never takes ⌘F from a field of Coral's (a rename, the search box, the bar's own field).
            let typing = window.firstResponder is NSText && !(window.firstResponder is ComposerTextView)
            return name != .terminalSearch || (ui.face(for: tab) == .terminal && !typing)
        }
        if name == .appFeedback || name == .appRate { return canOpenTerminal }
        // View › Layout (L9): only where Parts run, never behind a sheet; "Choose a Layout…" keyed as set.
        if [.layoutChoose, .layoutClone, .layoutAdd, .modsBring, .layoutReset, .yoursAsk].contains(name) {
            if let command = name.shortcuts.first {
                let combo = ShortcutMap.combo(command, overrides: TerminalSettings.shared.shortcuts)
                item.keyEquivalent = ShortcutKeys.menuKey(combo)
                item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
            }
            return PartsManager.shared.isAvailable && canOpenTerminal && (name != .layoutReset || ui.layoutIsChanged)
                && (name != .modsBring || HerdrBringIn.isBuilt)
        }
        guard let title = Self.viewTitle(name, sidebarHidden: ui.sidebarHidden, inspectorShown: ui.inspectorShown,
                                         hasSidebar: ui.layout.columns.contains(.sidebar)) else { return true }
        item.title = title
        if let command = name.shortcuts.first {
            let combo = ShortcutMap.combo(command, overrides: TerminalSettings.shared.shortcuts)
            item.keyEquivalent = ShortcutKeys.menuKey(combo)
            item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
        }
        // Not behind a sheet, as for ⌘T: its keys would otherwise reach the menu and change the window under it.
        return canOpenTerminal
    }

    /// A View menu item's title, or nil for any other action. Focus is on while both sides are hidden. Without a
    /// sidebar column (tabs on top), ⌘0 opens the projects list. Pure.
    static func viewTitle(_ name: CoralAction.Name, sidebarHidden: Bool, inspectorShown: Bool,
                          hasSidebar: Bool = true) -> String? {
        switch name {
        case .sidebarToggle where !hasSidebar: "Show Projects"
        case .sidebarToggle: sidebarHidden ? "Show Sidebar" : "Hide Sidebar"
        case .inspectorToggle: inspectorShown ? "Hide Inspector" : "Show Inspector"
        case .focusToggle: sidebarHidden && !inspectorShown ? "Exit Focus" : "Enter Focus"
        default: nil
        }
    }

    /// Not while a sheet is up: the window's, the close worktree sheet, or one on Connections (as for ⌘T).
    var canOpenTerminal: Bool {
        window.attachedSheet == nil && starter.closing == nil && starter.worktreeAsk == nil && ui.hooksAsk == nil && ui.layoutAsk == nil
            && ui.restoreAgents == nil && ui.cloneAsk == nil && ui.feedbackAsk == nil && ui.shareAsk == nil && ui.galleryAsk == nil && ui.herdrAsk == nil
            && ModConsent.shared.asking(in: ObjectIdentifier(ui)) == nil
            && ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) == nil
            && AgentStartAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) == nil
            && !(ui.connectionsShown && ui.connectionsSheet != nil)
    }
}

extension WorkspaceWindowController {
    /// A new state of the tab's agent, for its changes (R.3). Working after anything but working or an ask is a new
    /// turn: the folder's tree now is its start. Answering an ask goes on with the same turn.
    func changesHeard(_ status: AgentStatus, after before: AgentStatus?, tab: String) {
        guard let item = model.tabs.first(where: { $0.id == tab }), item.isAgent else { return }
        // A turn's end: the files it wrote may say where a Home agent works.
        if before == .working, status != .working { agentRepoWatch.check(tab) }
        if status == .working, before != .working, before != .needsYou {
            ui.changesTurnStarted(item)
        } else if status != before {
            ui.refreshChanges(item)
        }
    }
}

#if DEBUG
// MARK: Sample sends (I3, renders only)

extension WorkspaceWindowController {
    /// `-SampleMention`: a mention between the sample's first two agents that take one. Nothing is typed.
    func showSampleMention(_ kind: String) {
        let agents = model.tabs.filter { $0.kind == .claudeCode || $0.kind == .codex }
        guard let from = agents.first(where: { $0.kind == .claudeCode && $0.status != .needsYou }),
              let to = agents.first(where: { $0.id != from.id && $0.projectID == from.projectID }),
              let mention = ui.mention(of: to.id, known: "c7") else { return }
        let words = "Tests pass. Rebase on main."
        let shown = kind == "incoming" ? to : from
        actions.perform(.tabFocus(shown.id))
        ui.setFace(.chat, for: shown)
        switch kind {
        case "chip":
            ui.chats.mentions.put([mention], in: from.id)
            ui.restoreComposer(from.id, text: "Fix the p95 test. When it passes, tell \(mention.token) to resume")
        case "waiting": ui.chats.mentions.grant([mention], from: from.id)
        case "sent":
            guard let id = ui.chats.mentions.grant([mention], from: from.id).first else { return }
            ui.chats.mentions.use(id, nonce: "sample", preview: words)
            ui.chats.mentions.ended(nonce: "sample", .sent)
        case "incoming":
            guard case .success(let send) = AgentSendText.make(sender: .agent(tab: from.id, name: from.agentName), tab: to.id,
                                                               body: .text(words), key: "sample", lead: .mention) else { return }
            ui.chats.sends.markSample(send, agentName: to.agentName, at: Date())
        default: break
        }
    }

    /// `-SampleAgentSend held` puts the waiting strip (I3.2c) over the open agent tab's message box; `sent` puts the
    /// "From GitHub" bubble (I3.3) at the end of its Chat. Sample data only: nothing is stored, typed or pasted, and the
    /// strip's Cancel only takes it away.
    private func showSampleAgentSend() {
        guard let kind = LaunchArgument.string("SampleAgentSend"), kind == "held" || kind == "sent" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { [weak self] in
                // A Claude Code tab with no ask card of its own, so the strip shows on its own over the box.
                guard let self, let tab = self.model.tabs.first(where: { $0.kind == .claudeCode && $0.status != .needsYou })
                else { return }
                self.actions.perform(.tabFocus(tab.id))
                self.ui.setFace(.chat, for: tab)
                // Through the typed CI fields, as the GitHub mod will send: Coral words and frames it.
                let ci = AgentSendBody.CIFailure(
                    pr: 42, check: "build-next / build", step: "Run tests", commit: "b0c7d60", job: "132327244236",
                    log: """
                    FAIL test/search/p95.test.ts › ranks cached hits first
                      Expected: "q-114"   Received: "q-208"
                      at rank (src/search/rank.ts:88:11)
                    """)
                guard case .success(let send) = AgentSendText.make(
                    sender: .github, tab: tab.id, body: .ciFailure(ci), key: "sample", label: "CI failure on PR #42")
                else { return }
                if kind == "held" {
                    self.ui.chats.sends.showSample(send)
                } else {
                    self.ui.chats.sends.markSample(send, agentName: tab.agentName, at: Date())
                }
            }
        }
    }
}
#endif

extension BackgroundWork {
    /// The host's list (v13), nil when nothing runs.
    init?(_ event: AgentBackgroundEvent) {
        guard !event.tasks.isEmpty else { return nil }
        let tasks = event.tasks.map {
            Task(id: $0.id, kind: Task.Kind($0.kind), label: $0.label, since: AgentBackgroundEvent.date($0.since),
                 port: $0.port.flatMap { (1...65_535).contains($0) ? $0 : nil },
                 link: $0.link.flatMap(AgentBackgroundEvent.artifactURL))
        }
        self.init(turnEnded: event.turnEnded.map(AgentBackgroundEvent.date) ?? tasks.map(\.since).min() ?? Date(),
                  tasks: tasks)
    }
}
