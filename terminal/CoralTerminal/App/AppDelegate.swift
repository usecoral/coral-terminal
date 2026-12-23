import AppKit
import UserNotifications
import GhosttyKit
import os
import TerminalKit

/// Pure AppKit entry point. Sessions will outlive windows, so closing the last window never quits.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let log = Logger(subsystem: "app.usecoral.Terminal", category: "app")
    private var windows: [NSWindow] = []
    private var runtime: GhosttyRuntime?
    /// Smoke tests and the engine gate (T0.3) drive the plain window; everyone else gets the workspace (U.1).
    private var plainWindows = false
    /// Surfaces a gate run took off screen (`-CoralTerminalGateHide 1`), kept so their shells run on.
    private var hiddenSurfaces: [(NSWindow, SurfaceView)] = []

    static func main() {
        #if MAKE_IT_YOURS
        // P3.2: `coral-terminal parts check | status | logs | shot` start this executable to answer and end here,
        // before any window, store or shell exists. Before the refusal below: they touch the Parts folder alone,
        // and the guide an untagged build wrote names them.
        PartsTool.runIfAsked()
        #endif
        #if DEBUG
        // T0.11: an untagged Debug build reads and writes the person's real data, so only Xcode and the tests run it.
        if let why = DevBuild.launchRefusal(tag: AgentGuard.devTag, environment: ProcessInfo.processInfo.environment) {
            FileHandle.standardError.write(Data((why + "\n").utf8))
            Logger(subsystem: "app.usecoral.Terminal", category: "app").error("\(why, privacy: .public)")
            exit(78)
        }
        #endif
        // Before any thread starts (unsetenv isn't thread-safe) and before Ghostty runs its first `bash -c`.
        Shell.scrubStartupVariables()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before anything asks whether views run: ⌥ is read while it is still held (safe start, docs/36 §10.4).
        SafeStart.begin()
        // A run started by Settings › Erase all: the preferences the last run wrote while quitting go too.
        EraseAll.clearAfterErase()
        NSApp.mainMenu = Self.makeMainMenu()
        // Screenshot anywhere's key, heard in every app (T5.21 phase 4).
        ScreenshotKey.start()
        // The unit tests run inside this app; they shouldn't start shells.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #if MAKE_IT_YOURS
        // P8.8: build rooms an earlier run left (no tab of this run is in one yet; one another Coral holds is kept).
        Task.detached(priority: .utility) { BuildRoom.clearAll() }
        #endif
        if HostSocket.isTranslocated(bundlePath: Bundle.main.bundlePath) {
            log.notice("Running from an App Translocation path; sessions here aren't shared with this app elsewhere")
        }
        // Only the smoke and gate arguments: the UI's own defaults (-CoralTerminalSidebarHidden) start with "CoralTerminal" too.
        let argumentKeys = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain).keys
        plainWindows = argumentKeys.contains { $0.hasPrefix("CoralTerminalSmoke") || $0.hasPrefix("CoralTerminalGate") }
        // T8.3: the crash handler first, so a crash while starting is noted too; the ask comes once a window is up.
        CrashAsk.shared.start(asks: !plainWindows)
        PTYHostClient.prepareAgent()
        // Settings (T1.6): the terminal's font and cursor before the engine starts, then Theme and Open at login.
        // Smoke and gate runs keep the engine's own look and never touch the settings.
        if !plainWindows { SettingsEffects.prepareEngine() }
        runtime = GhosttyRuntime.start()
        if !plainWindows {
            SettingsEffects.start()
            Updater.shared.start()
            // Talk to your agents (docs/46 §16): Right ⌥ held while Coral Terminal is in front (the speech model is
            // fetched now only while the key is on, else on the first talk).
            VoiceTalk.shared.startKeys()
        }
        openWindow(nil)
        // After an update: What's new, then maybe the stars (Figma RV1, RV2), once the window settled.
        if !plainWindows { RatingFlow.start() }
        // From here a window opens because the person asked (`QuietRun.opensBehind`).
        QuietRun.launching = false
        // Real asks and agent states (T3.1, T3.4), on the socket host only.
        if !plainWindows {
            // AS1: the face's acts, and the setting every host hears, before the first link greets.
            AgentActs.register()
            AgentLink.startIfNeeded()
            UNUserNotificationCenter.current().delegate = AgentAlerts.shared
            AgentAlerts.shared.startBadgeObservation()
            // T3.5: the hook files follow this build, and Codex's trust its build.
            Task { await AgentHooks.refreshForThisMac() }
        }
        #if DEBUG || CORAL_GATE
        startSmokeTest()
        AskAutoAnswer.startIfAsked()
        #endif
        #if DEBUG
        // `-CoralTerminalSettingsPage about` opens Settings there, for looking at a page without clicking. The app
        // stays in the background, so a run like this never takes the person's keyboard.
        if let name = LaunchArgument.string("CoralTerminalSettingsPage"), let page = SettingsPage(rawValue: name) {
            SettingsWindowController.shared.show(page: page, activate: false)
            // `-CoralTerminalThemeTry random | more`: Random's note or More themes, open for a capture (TG2, TG3).
            switch LaunchArgument.string("CoralTerminalThemeTry") {
            case "random": ThemeTrial.shared.rollAgain(dark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            case "more": ThemeTrial.shared.moreShown = true
            default: break
            }
            return
        }
        // `-CoralTerminalBackground 1` or `-CoralTerminalQuiet 1` (`QuietRun`): the window opens without taking the
        // person's keyboard (looking at a sheet).
        if QuietRun.isOn { return }
        #endif
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Settings › Ask before quitting while agents work (T1.6).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Nothing stops when they keep running, so there is nothing to ask (S.1).
        guard QuitPlan.endsSessions else { return .terminateNow }
        let running = WorkspaceWindowController.all.reduce(0) { $0 + $1.runningAgents }
        if SettingsEffects.confirmQuit(running: running) { return .terminateNow }
        QuitPlan.flipped = false
        return .terminateCancel
    }

    /// Coral Terminal › Quit and End (or Keep) Agents, ⌥⌘Q: the other way from Settings, this once (S.1).
    @objc func quitTheOtherWay(_ sender: Any?) {
        QuitPlan.flipped = true
        NSApp.terminate(sender)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(quitTheOtherWay(_:)) { item.title = QuitPlan.flippedTitle }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            log.info("Opened URL: \(url.absoluteString, privacy: .public)")
            if let session = FocusLink.session(in: url) { WorkspaceWindowController.reveal(session: session) }
            // Install from the gallery (P8.4): only the link's repo, id and commit are read; Coral asks GitHub the rest.
            if let link = GalleryLink(url) { WorkspaceUI.openGallery(link) }
            // A theme from the site (TG4): only read, then asked about in Settings; never applied by itself.
            if url.scheme?.lowercased() == ThemeLink.scheme, url.host?.lowercased() == ThemeLink.host {
                if let link = ThemeLink(url, known: { BundledThemes.theme($0) != nil }) {
                    if !ThemeTrial.shared.receive(link) { log.notice("Ignored a theme link: an ask is already open") }
                } else {
                    log.notice("Refused a theme link: not one Coral reads")
                }
            }
        }
    }

    /// File > New Window and reopening from the Dock.
    @objc func openWindow(_ sender: Any?) {
        if plainWindows { newWindow(sender) } else { WorkspaceWindowController.open() }
    }

    /// Coral Terminal > Settings… (⌘,): the one Settings window (T1.6).
    @objc func openSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    /// Help › Coral Terminal Help: the docs on the site.
    @objc func openHelp(_ sender: Any?) {
        if let url = URL(string: CoralAction.helpPage) { NSWorkspace.shared.open(url) }
    }

    /// Help › Follow Coral on X: Coral's X account in the browser.
    @objc func openX(_ sender: Any?) {
        if let url = URL(string: CoralAction.xPage) { NSWorkspace.shared.open(url) }
    }

    /// The X logo for Help › Follow Coral on X: Simple Icons' "x" path (CC0, simpleicons.org), in its 24 pt box,
    /// drawn as a template so the menu tints it like its text, white when highlighted.
    enum XLogo {
        static let menuImage: NSImage = {
            let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
                let path = NSBezierPath()
                func shape(_ points: [(CGFloat, CGFloat)]) {
                    path.move(to: NSPoint(x: points[0].0, y: points[0].1))
                    points.dropFirst().forEach { path.line(to: NSPoint(x: $0.0, y: $0.1)) }
                    path.close()
                }
                shape([(18.901, 1.153), (22.581, 1.153), (14.541, 10.343), (24, 22.846), (16.594, 22.846),
                       (10.794, 15.262), (4.156, 22.846), (0.474, 22.846), (9.074, 13.016), (0, 1.154),
                       (7.594, 1.154), (12.837, 8.086)])
                shape([(17.61, 20.644), (19.649, 20.644), (6.486, 3.24), (4.298, 3.24)])
                path.windingRule = .evenOdd
                // 13 pt glyph centered in the 16 pt menu image slot.
                let side: CGFloat = 13, scale = side / 24
                var transform = AffineTransform(translationByX: (rect.width - side) / 2, byY: (rect.height - side) / 2)
                transform.scale(scale)
                path.transform(using: transform)
                NSColor.black.setFill()
                path.fill()
                return true
            }
            image.isTemplate = true
            image.accessibilityDescription = "X"
            return image
        }()
    }

    /// Coral Terminal > About: Settings on its About page.
    @objc func openAbout(_ sender: Any?) {
        SettingsWindowController.shared.show(page: .about)
    }

    @objc func newWindow(_ sender: Any?) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Coral Terminal"
        window.minSize = NSSize(width: 600, height: 400)
        window.isReleasedWhenClosed = false
        guard let runtime, let surface = SurfaceView(runtime: runtime, frame: window.contentLayoutRect,
                                                     session: UUID(), cwd: NSHomeDirectory()) else {
            log.error("No terminal engine; not opening a window")
            return
        }
        window.contentView = surface
        window.makeFirstResponder(surface)
        window.center()
        // Cascade from the newest window so ⌘N doesn't stack windows exactly on top of each other.
        if let last = windows.last {
            let lastTopLeft = NSPoint(x: last.frame.minX, y: last.frame.maxY)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: lastTopLeft))
        }
        window.delegate = self
        windows.append(window)
        #if DEBUG
        // Under every other window, as the workspace's (`WorkspaceWindowController.show`).
        if QuietRun.opensBehind {
            window.orderBack(nil)
            return
        }
        #endif
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if let surface = closed.contentView as? SurfaceView {
            // Freeing the surface only hangs up its feed; the host must end the shell itself.
            if !surface.attachExited { PTYHostClient.close([surface.session]) }
            surface.teardown()
        }
        windows.removeAll { $0 === closed }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !plainWindows { RatingFlow.quitting() }
        if QuitPlan.endsSessions {
            let surfaces = windows.compactMap { $0.contentView as? SurfaceView }
            PTYHostClient.closeAllNow(surfaces.filter { !$0.attachExited }.map(\.session), timeout: 1)
            // AppKit doesn't close windows on quit, so their agents' switches and start files go here.
            WorkspaceWindowController.all.forEach { $0.starter.endAll() }
            // Their sessions were just asked to end: the build rooms go now, as no later moment comes (P8.8).
            WorkspaceWindowController.all.forEach { $0.starter.discardRoomsNow() }
        } else {
            // Tabs closed just before ⌘Q: their closes still go out, or those shells would run on with no tab. A build
            // room's tab (P8.8) never runs on: its session ends whatever the plan, then its room goes.
            let rooms = WorkspaceWindowController.all.flatMap { $0.starter.roomSessions() }
            PTYHostClient.closeAllNow(rooms, timeout: 1)
            WorkspaceWindowController.all.forEach { $0.starter.discardRoomsNow() }
        }
        if !plainWindows { SettingsEffects.checkpointOnQuit() }
    }

    /// The menu bar. A window command on it runs a named action (`performCoralAction`), never its own code.
    static func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "",
                  _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        func action(_ title: String, _ name: CoralAction.Name) -> NSMenuItem {
            let i = item(title, #selector(WorkspaceWindowController.performCoralAction(_:)))
            i.representedObject = name.rawValue
            return i
        }
        // Shown in place of Quit while ⌥ is held; its title follows the setting (`validateMenuItem`).
        let quitOtherWay = item(QuitPlan.flippedTitle, #selector(AppDelegate.quitTheOtherWay(_:)), "q", [.command, .option])
        quitOtherWay.isAlternate = true
        let hideOthers = item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        // Only in a build that updates itself (T8.2).
        let checkForUpdates = item("Check for Updates…", #selector(Updater.checkForUpdates(_:)))
        checkForUpdates.target = Updater.shared
        add("Coral Terminal", [
            item("About Coral Terminal", #selector(AppDelegate.openAbout(_:))),
        ] + (Updater.updates ? [checkForUpdates] : []) + [
            .separator(),
            item("Settings…", #selector(AppDelegate.openSettings(_:)), ","),
            .separator(),
            item("Hide Coral Terminal", #selector(NSApplication.hide(_:)), "h"),
            hideOthers,
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Coral Terminal", #selector(NSApplication.terminate(_:)), "q"),
            quitOtherWay,
        ])
        // File › Reopen Closed Tab (T4.3), the words of Chrome and Safari; the list of closed tabs is History's. ⇧⌘T is
        // fixed (the window takes it first; the item is dimmed under a sheet).
        let reopen = action("Reopen Closed Tab", .tabReopen)
        reopen.keyEquivalent = "t"
        reopen.keyEquivalentModifierMask = [.command, .shift]
        add("File", [
            action("New Terminal", .terminalNew),
            action("New Terminal in Home", .terminalHome),
            item("New Window", #selector(AppDelegate.openWindow(_:)), "n"),
            .separator(),
            reopen,
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        // Edit › Find… (K3+++, Figma FD2): the open tab's find bar. ⌘G and ⇧⌘G step in it (the window's keys).
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            action("Find…", .terminalSearch),
        ])
        // View › Layout (L9, Figma Z2): the layouts, where no layout can hide them. The list itself opens over the
        // window; each row here is a named action, as every window command on the menu bar is.
        let layoutMenu = item("Layout", nil)
        layoutMenu.submenu = NSMenu(title: "Layout")
        [action("Choose a Layout…", .layoutChoose), action("Duplicate This Layout", .layoutClone),
         action("Build Your Own…", .yoursAsk), action("Add from a File…", .layoutAdd),
         action("Import from GitHub or herdr…", .modsBring), .separator(),
         action("Back to Coral's Own", .layoutReset)].forEach { layoutMenu.submenu?.addItem($0) }
        // Titles and keys follow the window and the person's shortcuts (`WorkspaceWindowController.validateMenuItem`).
        add("View", [
            action("Hide Sidebar", .sidebarToggle),
            action("Hide Inspector", .inspectorToggle),
            action("Enter Focus", .focusToggle),
            // The open tab's text (K3+++, Figma TS1): every Mac terminal's three, on its keys.
            .separator(),
            action("Bigger", .appZoomIn),
            action("Smaller", .appZoomOut),
            action("Actual Size", .appZoomReset),
            // The open tab's pasted images in the inspector (T5.7); dimmed while it has none.
            .separator(),
            action("Show Images", .imagesShow),
            // Screenshot anywhere (T5.21 phase 4): its key works in every app; this is the plain way in.
            action("Take a Screenshot…", .screenshotTake),
            // The open project's .env keys on the right (Figma EV4): the plain way in, as no Settings page holds projects.
            item("Environment Variables", #selector(WorkspaceWindowController.openEnvFromMenu(_:))),
            // Saved commands (T2.14): Run is ⇧⌘R, keyed by the window; this is the plain way in.
            action("Commands", .projectCommands),
            action("Run a Saved Command…", .commandRun),
        // Pick what to change (P3.3): only in a build that runs Parts.
        ] + (PartsRunnerClient.isAvailable ? [.separator(), action("Pick What to Change", .yoursPick),
                                               action("Hide Floating Panels", .yoursFloating),
                                               layoutMenu] : []))
        // History (Chrome's, Figma GF1): Back and Forward through the tabs opened, keyed as the person's shortcuts, then
        // Recently Closed and Recently Visited, filled as it opens (`HistoryMenu`), and every session's search.
        add("History", [action("Back", .tabBack), action("Forward", .tabForward), .separator(),
                        action(Unfinished.shows(.sessionSearch) ? "Search Every Session…" : "Search Tabs and Projects…", .searchFind)])
        main.items.last?.submenu?.delegate = HistoryMenu.shared
        add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = main.items.last?.submenu
        // Help (K3+++, Figma FB1), last as on every Mac; macOS puts its search field on top.
        add("Help", [
            item("Coral Terminal Help", #selector(AppDelegate.openHelp(_:))),
            action("Keyboard Shortcuts", .appHelp),
            action("What's New", .appWhatsNew),
            .separator(),
            action("Send Feedback…", .appFeedback),
            action("Rate Coral Terminal…", .appRate),
            {
                let follow = item("Follow Coral on X", #selector(AppDelegate.openX(_:)))
                follow.image = XLogo.menuImage
                return follow
            }(),
        ])
        NSApp.helpMenu = main.items.last?.submenu
        return main
    }
}

#if DEBUG || CORAL_GATE
/// Debug and gate switches come from this launch's arguments only (`-Key value`), never from saved defaults:
/// a value written once with `defaults write` must not keep changing every later launch.
enum LaunchArgument {
    static func string(_ key: String) -> String? {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        switch arguments[key] {
        case let value as String: return value
        case let value as NSNumber: return value.stringValue
        default: return nil
        }
    }

    static func integer(_ key: String) -> Int? {
        string(key).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Seconds and the like: a number that is one (no `nan`, no `inf`).
    static func double(_ key: String) -> Double? {
        string(key).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.isFinite ? $0 : nil }
    }
}

extension AppDelegate {
    /// Launch arguments for smoke tests and the engine gate (T0.3); compiled into Debug and `CORAL_GATE` builds
    /// only. `-CoralTerminalSmokeWindows N` opens N windows, `-CoralTerminalGateGrid 120x36` sizes each to that
    /// grid, `-CoralTerminalSmokeInput` types into the first one, `-CoralTerminalSmokeInputLast` into the last
    /// one a moment later and `-CoralTerminalSmokeInputAll` into every one, with `{i}` replaced by the window's
    /// index. A newline, real or written as backslash-n, presses Return.
    fileprivate func startSmokeTest() {
        // T1.5 gate switches. `-CoralTerminalGateBefore 1`: no pacing and no cooling, as before T1.5.
        // `-CoralTerminalGateNoPace 1`: no pacing alone. `-CoralTerminalGateDraw 1`: every surface draws as if on screen. `-CoralTerminalGateHide 1`: 7 s in, after
        // the input, every window's surface leaves its window as a hidden tab's does, and is kept.
        if LaunchArgument.integer("CoralTerminalGateBefore") == 1 {
            SurfaceView.pacing = false
            HiddenSurfaces.shared.off = true
        }
        if LaunchArgument.integer("CoralTerminalGateNoPace") == 1 { SurfaceView.pacing = false }
        for _ in 1..<max(LaunchArgument.integer("CoralTerminalSmokeWindows") ?? 1, 1) { newWindow(nil) }
        if let grid = LaunchArgument.string("CoralTerminalGateGrid")?.split(separator: "x").compactMap({ Int($0) }),
           grid.count == 2 {
            // The cell size is known once the surface has laid out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    for window in self.windows { Self.fit(window, cols: grid[0], rows: grid[1]) }
                }
            }
        }
        let decode = { (key: String) in LaunchArgument.string(key)?.replacingOccurrences(of: "\\n", with: "\n") }
        // The delays give zsh time to start its line editor. A cold start also spawns coral-pty-host and a
        // second login, and keys typed while zsh still reads its config can come out garbled.
        if let input = decode("CoralTerminalSmokeInput") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { (self.windows.first?.contentView as? SurfaceView)?.sendSmokeInput(input) }
            }
        }
        if let input = decode("CoralTerminalSmokeInputLast") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                MainActor.assumeIsolated { (self.windows.last?.contentView as? SurfaceView)?.sendSmokeInput(input) }
            }
        }
        // `-CoralTerminalSmokePaste PATH`: the file's text goes to the first window through Ghostty's paste path (what
        // ⌘V ends in, after any sheet), 6 s in, after the smoke input had time to start a reader such as `cat`.
        if let path = LaunchArgument.string("CoralTerminalSmokePaste"), let text = try? String(contentsOfFile: path, encoding: .utf8) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                MainActor.assumeIsolated { (self.windows.first?.contentView as? SurfaceView)?.sendSmokePaste(text) }
            }
        }
        if let input = decode("CoralTerminalSmokeInputAll") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    for (i, window) in self.windows.enumerated() {
                        let text = input.replacingOccurrences(of: "{i}", with: String(i))
                        (window.contentView as? SurfaceView)?.sendSmokeInput(text)
                    }
                }
            }
        }
        if LaunchArgument.integer("CoralTerminalGateDraw") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    for window in self.windows { (window.contentView as? SurfaceView)?.drawAlways() }
                }
            }
        }
        if LaunchArgument.integer("CoralTerminalGateHide") == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                MainActor.assumeIsolated {
                    for window in self.windows {
                        guard let surface = window.contentView as? SurfaceView else { continue }
                        self.hiddenSurfaces.append((window, surface))
                        window.contentView = NSView()
                    }
                    // `-CoralTerminalGateShowAgain S`: S seconds after that, every hidden surface goes back in its window.
                    guard let again = LaunchArgument.integer("CoralTerminalGateShowAgain") else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(again)) {
                        MainActor.assumeIsolated {
                            for (window, surface) in self.hiddenSurfaces { window.contentView = surface }
                            self.hiddenSurfaces = []
                        }
                    }
                }
            }
        }
    }

    /// Resizes the window so its surface shows exactly `cols` x `rows` cells.
    private static func fit(_ window: NSWindow, cols: Int, rows: Int) {
        guard let surface = (window.contentView as? SurfaceView)?.surface else { return }
        let scale = window.backingScaleFactor
        for _ in 0..<4 {
            let size = ghostty_surface_size(surface)
            guard size.cell_width_px > 0, size.cell_height_px > 0 else { return }
            if Int(size.columns) == cols && Int(size.rows) == rows { return }
            var content = window.contentLayoutRect.size
            content.width += CGFloat(cols - Int(size.columns)) * CGFloat(size.cell_width_px) / scale
            content.height += CGFloat(rows - Int(size.rows)) * CGFloat(size.cell_height_px) / scale
            window.setContentSize(content)
            (window.contentView as? SurfaceView)?.flushSize()
        }
    }
}
#endif
