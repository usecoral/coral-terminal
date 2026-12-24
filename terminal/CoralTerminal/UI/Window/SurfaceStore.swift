import AppKit
import TerminalKit
import Observation

/// The terminal surfaces of one workspace window, one per tab. A surface is made the first time its tab
/// shows and kept while the tab exists, so switching tabs never restarts a shell.
@MainActor
@Observable
final class SurfaceStore {
    @ObservationIgnored private var surfaces: [String: SurfaceView] = [:]
    /// What a started tab's terminal needs (T2.4): where its shell starts, and a line to type once, after
    /// the surface is made.
    private struct Prepared {
        var folder: String
        var line: String?
        var onTyped: (@MainActor () -> Void)?
        /// A mod's command tab (P2.4): its first session runs this, with no shell.
        var command: OpenRequest.Create.Command?
    }
    @ObservationIgnored private var prepared: [String: Prepared] = [:]
    /// Text to paste, not run, into a tab's shell once it's at its prompt (Run in shell, T5.4).
    @ObservationIgnored private var pendingPaste: [String: String] = [:]
    /// How long a pending paste waits for the shell to report its prompt before it goes in anyway (still guarded).
    static let pasteWait: Duration = .seconds(4)
    /// How long after its surface is made a line is typed, so the shell is there to read it.
    static let typeDelay: Duration = .milliseconds(300)
    /// Tabs whose shell ended. The pane shows "This shell ended" for them until a new one starts.
    private(set) var endedTabs: Set<String> = []
    @ObservationIgnored private var quitObserver: NSObjectProtocol?
    /// Sessions a host still ran at launch (T0.5 reattach), by tab: the tab's first surface opens it instead of a
    /// new one.
    @ObservationIgnored private var restoredSessions: [String: UUID] = [:]
    /// Told when a tab's surface is made, with its host session (the workspace saves it for the next reattach).
    @ObservationIgnored var sessionMade: ((_ tab: String, _ session: UUID) -> Void)?
    /// Told the folder a tab's shell reports before each prompt (OSC 7), for `RepoWatch` (T2.11).
    @ObservationIgnored var shellFolder: ((_ tab: String, _ folder: String) -> Void)?
    /// The points a tab's text draws at when it isn't Settings' size (⌘+ ⌘−), for a surface made after a relaunch.
    @ObservationIgnored var textPoints: ((_ tab: String) -> Double?)?
    /// Told when a tab's surface is made, a first time or again after its shell ended (the find bar listens to it).
    @ObservationIgnored var surfaceMade: ((_ tab: String, _ surface: SurfaceView) -> Void)?
    /// Where a tab's shell starts when nothing was prepared for it: its own folder, else its project's. A new tab is
    /// selected before its start records a folder, so a surface made in between still opens there. Nil (a sample) is
    /// the home folder.
    @ObservationIgnored var tabFolder: ((_ tab: String) -> String?)?

    init() {
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endAllNow() }
        }
    }

    /// False in unit tests and when the engine failed to start: the pane says so instead.
    var hasEngine: Bool { GhosttyRuntime.shared != nil }

    /// The tab a surface shows, while it is this window's.
    func tab(of surface: SurfaceView) -> String? { surfaces.first { $0.value === surface }?.key }

    /// The tab's surface, made on first use. nil once its shell ended, or with no engine.
    /// The person pasted a mention of an agent into this tab's terminal (T5.24).
    var mentionPasted: ((String, AgentMention) -> Void)?

    func surface(for tab: String) -> SurfaceView? {
        if let surface = surfaces[tab] {
            if isAlive(surface) { return surface }
            // Called while the pane updates; reaping changes observed state, so it waits a turn.
            DispatchQueue.main.async { MainActor.assumeIsolated { self.reap(tab) } }
            return nil
        }
        guard !endedTabs.contains(tab), let runtime = GhosttyRuntime.shared else { return nil }
        // A started tab's shell starts in its folder. Sample paths don't exist, so their shells start at home.
        let folder = startFolder(tab)
        let restored = restoredSessions.removeValue(forKey: tab)
        // A command runs only in a fresh session, never in one a host still runs.
        let command = restored == nil ? prepared[tab]?.command : nil
        prepared[tab]?.command = nil
        guard let surface = SurfaceView(runtime: runtime, frame: .zero, session: restored ?? UUID(), cwd: folder,
                                        restored: restored != nil, command: command)
        else { return nil }
        surfaces[tab] = surface
        surface.mentionPasted = { [weak self] mention in self?.mentionPasted?(tab, mention) }
        surface.folderReported = { [weak self] folder in self?.shellFolder?(tab, folder) }
        if let points = textPoints?(tab) { surface.setTextSize(points) }
        surfaceMade?(tab, surface)
        sessionMade?(tab, surface.session)
        if prepared[tab]?.line != nil { scheduleTyping(tab) }
        if pendingPaste[tab] != nil { schedulePaste(tab) }
        return surface
    }

    // MARK: Reattach (T0.5)

    /// The tab's first surface opens `session`, which a host still runs, in `folder`'s place; a new shell, should
    /// it be gone by then, starts in `folder`.
    func restore(_ tab: String, session: UUID, folder: String) {
        // Too late: the tab has a new shell, and the session would run on unseen in the host.
        if let made = surfaces[tab], made.session != session {
            // Kept off the tab: its next terminal must not open a session it never showed.
            GhosttyRuntime.log.error("A tab's terminal was made before the session it reattaches was given")
            return
        }
        restoredSessions[tab] = session
        prepare(tab, folder: folder, line: nil)
    }

    // MARK: Started tabs (T2.4)

    /// Records where the tab's shell starts and, when `line` is given, a line to type into it once: right
    /// after its surface is made (0.3 s later), or now (0.3 s later) when it already is. `onTyped` runs once the
    /// line went in. Works with no engine too, where nothing is typed (`typePending`).
    func prepare(_ tab: String, folder: String, line: String?, onTyped: (@MainActor () -> Void)? = nil,
                 command: OpenRequest.Create.Command? = nil) {
        prepared[tab] = Prepared(folder: folder, line: line, onTyped: line == nil ? nil : onTyped, command: command)
        if line != nil, surfaces[tab] != nil { scheduleTyping(tab) }
    }

    /// Types `line` into the tab's live terminal now (Try again), then runs `onTyped`. A tab whose terminal
    /// ended, or isn't made yet, gets a new one with the line pending.
    func type(_ tab: String, line: String, onTyped: (@MainActor () -> Void)? = nil) {
        if let surface = surfaces[tab] {
            if isAlive(surface) {
                prepared[tab]?.line = nil
                prepared[tab]?.onTyped = nil
                surface.typeLine(line)
                onTyped?()
                return
            }
            reap(tab)
        }
        prepare(tab, folder: startFolder(tab), line: line, onTyped: onTyped)
        restart(tab)
    }

    /// The folder the tab's shell starts in, when the tab was started from the card.
    func folder(for tab: String) -> String? { prepared[tab]?.folder }

    /// The folder the tab's next shell starts in: the prepared one, else the tab's own (`tabFolder`), else home.
    private func startFolder(_ tab: String) -> String {
        if let folder = prepared[tab]?.folder { return folder }
        guard let folder = tabFolder?(tab) else { return NSHomeDirectory() }
        // A surface made before its tab's start prepared it: kept in the log so the order can be found and fixed.
        GhosttyRuntime.log.error("A tab's terminal was made before its folder was prepared")
        return folder
    }

    /// The line still waiting to be typed into the tab.
    func pendingLine(for tab: String) -> String? { prepared[tab]?.line }

    /// Whether the store still holds the tab's surface.
    func holdsSurface(_ tab: String) -> Bool { surfaces[tab] != nil }

    /// The host session behind the tab's terminal, while it has one (closing waits for it to end before
    /// removing a worktree). A reattached tab not shown yet has its session too: the host runs it already.
    /// The tab's terminal when it has one that is alive, and never a new one: for what must not start a shell
    /// (a message on its way into an agent whose tab may have closed meanwhile).
    func existing(_ tab: String) -> SurfaceView? {
        surfaces[tab].flatMap { isAlive($0) ? $0 : nil }
    }

    /// Whether the tab's session still runs in a host and no terminal shows it yet: reattached after a relaunch, and
    /// only Chat was open since.
    func awaitsTerminal(_ tab: String) -> Bool { surfaces[tab] == nil && restoredSessions[tab] != nil }

    /// Makes the terminal of a reattached tab not shown yet, on the session it already has. Never a new shell for any
    /// other tab. True when it made one.
    func openReattached(_ tab: String) -> Bool {
        guard awaitsTerminal(tab) else { return false }
        return surface(for: tab) != nil
    }

    func session(of tab: String) -> UUID? { surfaces[tab]?.session ?? restoredSessions[tab] }

    /// The tab whose terminal is the host session `session`, when this window holds it (real asks and agent states
    /// name a session, T3.4), including a reattached tab not shown yet, whose asks and states would otherwise go
    /// unclaimed.
    func tab(forSession session: UUID) -> String? {
        surfaces.first { $0.value.session == session }?.key ?? restoredSessions.first { $0.value == session }?.key
    }

    /// Waits until the host no longer lists `session` (it ended), at least `minimum` and at most `limit`. A host
    /// reached through the agent isn't listed on the socket, so then only the minimum applies.
    nonisolated static func waitForEnd(_ session: UUID, minimum: Duration = .milliseconds(500),
                                       limit: Duration = .seconds(3)) async {
        let clock = ContinuousClock()
        let start = clock.now
        try? await Task.sleep(for: minimum)
        while clock.now - start < limit {
            let listed = await Task.detached(priority: .utility) { PTYHostClient.socketHostLists(session) }.value
            guard listed else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Types the pending line, once, into the tab's live surface (skipped with none, as in tests), then runs
    /// its `onTyped`.
    func typePending(_ tab: String) {
        guard let pending = prepared[tab], let line = pending.line else { return }
        prepared[tab]?.line = nil
        prepared[tab]?.onTyped = nil
        if let surface = surfaces[tab], isAlive(surface) { surface.typeLine(line) }
        pending.onTyped?()
    }

    /// Pastes `text` into the tab's shell once it shows its prompt (Run in shell): never with Return, and through
    /// the guarded paste, so nothing runs until the user presses ↵. The surface may not exist yet; it's pasted
    /// once it does.
    func pasteWhenReady(_ tab: String, text: String) {
        pendingPaste[tab] = text
        if surfaces[tab] != nil { schedulePaste(tab) }
    }

    /// Whether a paste still waits for the tab's shell.
    func pendingPasteText(for tab: String) -> String? { pendingPaste[tab] }

    private func schedulePaste(_ tab: String) {
        Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            while let self, let surface = self.surfaces[tab], !surface.shellReported,
                  clock.now - start < Self.pasteWait {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // The prompt draws right after the folder report; give the line editor a moment to take input.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, let text = self.pendingPaste.removeValue(forKey: tab),
                  let surface = self.surfaces[tab], self.isAlive(surface) else { return }
            surface.pasteGuarded(text)
        }
    }

    private func scheduleTyping(_ tab: String) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.typeDelay)
            self?.typePending(tab)
        }
    }

    func hasEnded(_ tab: String) -> Bool {
        if endedTabs.contains(tab) { return true }
        if let surface = surfaces[tab], !isAlive(surface) { return true }
        return false
    }

    /// "Start a new shell" on the ended placeholder.
    func restart(_ tab: String) {
        endedTabs.remove(tab)
    }

    /// Drops surfaces whose shell ended. A surface asks its window to close when that happens; this
    /// window stays and calls here instead.
    func reapEnded() {
        for (tab, surface) in surfaces where !isAlive(surface) { reap(tab) }
    }

    /// Ends the shells of tabs that no longer exist (closed, or gone after Reset sample).
    func keepOnly(_ tabs: Set<String>) {
        for tab in surfaces.keys where !tabs.contains(tab) { end(tab) }
        endedTabs.formIntersection(tabs)
        prepared = prepared.filter { tabs.contains($0.key) }
        pendingPaste = pendingPaste.filter { tabs.contains($0.key) }
        // A tab closed before it ever showed still has its shell running in the host.
        let unshown = restoredSessions.filter { !tabs.contains($0.key) }
        if !unshown.isEmpty { PTYHostClient.close(Array(unshown.values)) }
        restoredSessions = restoredSessions.filter { tabs.contains($0.key) }
    }

    /// The window closed: end every shell it holds.
    func endAll() {
        for tab in Array(surfaces.keys) { end(tab) }
        if !restoredSessions.isEmpty { PTYHostClient.close(Array(restoredSessions.values)) }
        restoredSessions = [:]
        endedTabs = []
        prepared = [:]
        pendingPaste = [:]
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
        quitObserver = nil
    }

    private func end(_ tab: String) {
        guard let surface = surfaces.removeValue(forKey: tab) else { return }
        // Freeing the surface only hangs up its feed; the host must end the shell itself.
        if !surface.attachExited { PTYHostClient.close([surface.session]) }
        surface.removeFromSuperview()
        surface.teardown()
    }

    private func reap(_ tab: String) {
        guard let surface = surfaces.removeValue(forKey: tab) else { return }
        surface.removeFromSuperview()
        surface.teardown()
        endedTabs.insert(tab)
    }

    private func isAlive(_ surface: SurfaceView) -> Bool { !surface.attachExited && surface.surface != nil }

    /// Quitting: AppDelegate only ends the shells of its own windows, so this window ends its own, when the quit ends
    /// them (`QuitPlan`); otherwise they go on in the host and reattach next launch.
    private func endAllNow() {
        guard QuitPlan.endsSessions else { return }
        let live = surfaces.values.filter { !$0.attachExited }.map(\.session) + restoredSessions.values
        // Through each session's own host: one in the agent's host would otherwise live on and reattach next launch.
        PTYHostClient.closeAllNow(live, timeout: 1)
    }
}
