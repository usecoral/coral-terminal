import AppKit
import OSLog
import ServiceManagement

private let log = Logger(subsystem: "app.usecoral.Terminal", category: "settings")

/// The settings that act on the whole app (T1.6): Theme on every window, the Increase Contrast token set, Open at
/// login, and the question before quitting while agents work. The app calls `start()` once at launch; the unit tests never do.
@MainActor
enum SettingsEffects {
    /// A render switch from this launch's arguments only (`-Key value`), never from saved defaults.
    private static func sampleArgument(_ key: String) -> Int? {
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key]
            .map { ($0 as? Int) ?? Int(String(describing: $0)) ?? 0 }
    }

    /// `-SampleAppearance 0|1|2` or `light|dark` (Match Mac, Light, Dark) for renders, in Debug builds only: wins over
    /// Settings until the Sample menu's Appearance is used, and is never saved. Applied before the engine's colors are
    /// written and before the first window, so a capture's terminals start in it as a real run's do.
    private static var themeOverride: TerminalSettings.ThemeChoice? = {
        #if DEBUG
        sampleTheme(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["SampleAppearance"])
        #else
        nil
        #endif
    }()

    /// What `-SampleAppearance` says, by number or by name (a capture harness passes `dark`).
    nonisolated static func sampleTheme(_ said: Any?) -> TerminalSettings.ThemeChoice? {
        guard let said else { return nil }
        return switch String(describing: said).lowercased() {
        case "1", "light": .light
        case "2", "dark": .dark
        default: .matchMac
        }
    }

    /// `-SampleContrast 1|0` for renders: the Increase Contrast set on or off whatever macOS says. Never saved.
    private static let contrastOverride: Bool? = sampleArgument("SampleContrast").map { $0 == 1 }

    static func start() {
        let settings = TerminalSettings.shared
        followContrast()
        apply(themeOverride ?? settings.theme, animated: false)
        watch { settings.theme } then: { apply(themeOverride ?? settings.theme, animated: true) }
        syncOpenAtLogin(settings)
        watch { settings.openAtLogin } then: { setOpenAtLogin(settings.openAtLogin, settings) }
        MenuBarItem.shared.set(shown: settings.menuBarIcon)
        watch { settings.menuBarIcon } then: { MenuBarItem.shared.set(shown: settings.menuBarIcon) }
        watch { settings.crashReports } then: { CrashAsk.shared.setAsking(settings.crashReports == .ask) }
        // T1.9: Coral's shell scripts read these at each prompt.
        syncSuggestionFiles(settings)
        watch { settings.suggestGreyFrom } then: {
            syncSuggestionFiles(settings)
            TerminalSuggestions.shared.refresh()
        }
        watch { settings.suggestAsYouType } then: { TerminalSuggestions.shared.refresh() }
        watch { settings.suggestChoicesOnTab } then: { syncSuggestionFiles(settings) }
        // T5.18 FE5: the shells set EDITOR to Coral's editor while `edit-on` is there.
        EditRequests.shared.set(on: settings.editorInPane)
        watch { settings.editorInPane } then: { EditRequests.shared.set(on: settings.editorInPane) }
        SettingsWindowController.shared.openElsewhere = { page in openInMainWindow(page) }
        // Erase and Restore wait while agents are open: their guard files live in the same folder.
        SettingsWindowController.shared.agentsWorking = {
            WorkspaceWindowController.all.contains { $0.runningAgents > 0 }
        }
        startUpkeep()
    }

    /// T1.9: `suggest-coral` in the guard folder while Coral's grey text replaces the shell's own (the scripts pause
    /// zsh-autosuggestions or fish's while it is there), and `choices-off` while Tab is zsh's own (AC3: the zsh script
    /// gives Tab back at its next prompt).
    private static func syncSuggestionFiles(_ settings: TerminalSettings) {
        syncFlag("suggest-coral", on: settings.suggestGreyFrom == .coral)
        syncFlag("choices-off", on: !settings.suggestChoicesOnTab)
    }

    /// An empty file `name` in the guard folder exactly while `on`.
    private static func syncFlag(_ name: String, on want: Bool) {
        let url = AgentGuard.default.folder.appending(path: name, directoryHint: .notDirectory)
        do {
            try SecureFiles.checkFolderIfPresent(AgentGuard.default.folder)
            guard try SecureFiles.checkFile(url) != want else { return }
            if want {
                try SecureFiles.ensureFolder(AgentGuard.default.folder, createParents: true)
                try SecureFiles.writeAtomically(Data(), to: url)
            } else {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            log.error("Couldn't set \(name, privacy: .public) for the shells: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Upkeep (database backups 1 and 2, retention)

    /// The app's database file, when that is what Settings opened (never the in-memory stand-in, whose empty
    /// copy would push real snapshots out).
    private static var fileDatabase: TerminalDatabase? {
        guard let database = TerminalSettings.shared.database,
              database.writer.path == TerminalDatabase.appFileURL.path else { return nil }
        return database
    }

    /// Now, then every hour: delete shell-file copies past 7 days (they can hold secrets) and journal events past
    /// 30, fold the log into the file (so a Time Machine copy is whole) and make the day's snapshot once the date
    /// changes. Off the main thread; a failure is logged and tried again next hour, and a failed prune never stops
    /// the backups. Notification receipts are kept: a host can replay a session's events from the start, and only
    /// the receipt stops an old alert showing again. They hold a session id and a number, nothing said.
    private static func startUpkeep() {
        let database = fileDatabase
        let fileURL = TerminalDatabase.appFileURL
        let backups = DotfileWriter.Backups(folder: DotfileWriter.backupsFolder)
        let run: @Sendable () -> Void = {
            backups.sweep()
            guard let database else { return }
            do {
                _ = try database.pruneEvents(before: Date().addingTimeInterval(-TerminalDatabase.journalMaxAge))
            } catch {
                log.error("Journal prune: \(error.localizedDescription, privacy: .public)")
            }
            do {
                try database.checkpoint()
                try database.snapshotIfDue(fileURL: fileURL)
            } catch {
                log.error("Database upkeep: \(error.localizedDescription, privacy: .public)")
            }
        }
        DispatchQueue.global(qos: .utility).async(execute: run)
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { _ in DispatchQueue.global(qos: .utility).async(execute: run) }
        timer.tolerance = 5 * 60
        RunLoop.main.add(timer, forMode: .common)
    }

    /// On quit: the log goes into the file, so the folder is whole for the next backup.
    static func checkpointOnQuit() {
        try? fileDatabase?.checkpoint()
    }

    /// The Settings window's ↗ rows: Connections and Terminal settings are pages of the main window.
    private static func openInMainWindow(_ page: SettingsPage) {
        let controller = WorkspaceWindowController.current ?? WorkspaceWindowController.open()
        controller.window.makeKeyAndOrderFront(nil)
        switch page {
        case .connections: controller.ui.showConnections()
        case .terminalSettings: controller.ui.showConnectionDetail(TerminalSettingsPageModel.pageID, clearAgent: true)
        default: break
        }
    }

    /// The Sample menu's Appearance was used: Settings decides again, at once (the stored theme may not have
    /// changed, so no change would be seen).
    static func dropThemeOverride() {
        guard themeOverride != nil else { return }
        themeOverride = nil
        apply(TerminalSettings.shared.theme, animated: true)
    }

    // MARK: Terminal font and cursor

    /// Where the terminal's font, size and cursor go for the engine: a file Coral Terminal owns, read after
    /// engine.conf.
    static var engineFile: URL { AgentGuard.appSupportFolder.appendingPathComponent("engine-settings.conf") }

    /// Before the engine starts: writes the file and points the engine at it, then follows every change live,
    /// the theme too (Match Mac follows the Mac's own switch).
    static func prepareEngine() {
        // Hack, the font when the person picks none, before the engine looks for it.
        BundledFonts.register()
        let settings = TerminalSettings.shared
        // Theme first: the colors written for the engine are the ones the first window's terminals live with, never
        // the Mac's for a moment before Settings say otherwise.
        apply(themeOverride ?? settings.theme, animated: false)
        writeEngineFile(settings)
        GhosttyRuntime.settingsFile = engineFile
        watch { (settings.terminalFont, settings.terminalFontSize, settings.cursorShape, settings.cursorBlink) } then: {
            writeEngineFile(settings)
            GhosttyRuntime.shared?.reloadConfig()
            // A tab with its own size (⌘+ ⌘−) keeps its step over the new size: the engine keeps the old points.
            NotificationCenter.default.post(name: textBaseChanged, object: nil)
        }
        appearanceWatch = NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let colors = TerminalColors.current(NSApp.effectiveAppearance)
                    guard colors != writtenColors else { return }
                    writeEngineFile(settings)
                    GhosttyRuntime.shared?.reloadConfig()
                }
            }
        }
    }

    /// Posted after Settings' terminal font or size changed and the engine reloaded.
    static let textBaseChanged = Notification.Name("CoralTerminal.textBaseChanged")

    private static var appearanceWatch: NSKeyValueObservation?
    /// The colors last written, so an appearance change that keeps them reloads nothing.
    private static var writtenColors: TerminalColors?

    /// The engine lines for these settings. The font name is reduced to plain characters and quoted, so a name
    /// can never add a line of its own. `standard`: the font when none is picked (Coral's bundled Hack), when it is
    /// there to draw with; nil leaves the engine's own.
    nonisolated static func engineLines(font: String?, size: Double, cursor: TerminalSettings.CursorShape,
                                        blink: Bool, colors: TerminalColors = .dark, standard: String? = nil) -> String {
        var lines = ["# Written by Coral Terminal from Settings › Appearance. Edits here are replaced."]
        let name = String((font ?? standard ?? "").unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0 != "\"" && $0 != "\\"
        }.map(Character.init)).trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { lines.append("font-family = \"\(name)\"") }
        let clamped: Double = TerminalSettings.clampedSize(size)
        let shown: String = clamped == clamped.rounded() ? String(Int(clamped)) : String(clamped)
        lines.append("font-size = " + shown)
        lines.append("cursor-style = \(cursor.rawValue)")
        lines.append("cursor-style-blink = \(blink)")
        // Words an app draws in a color its own (say a light theme's black on Coral's Dark) that all but vanishes
        // on the background turn white or black. Under 2 to 1 only, so a hint drawn dim on purpose stays dim.
        lines.append("minimum-contrast = 2")
        lines += colors.engineLines
        return lines.joined(separator: "\n") + "\n"
    }

    private static func writeEngineFile(_ settings: TerminalSettings) {
        let colors = TerminalColors.current(NSApp.effectiveAppearance)
        writtenColors = colors
        let text = engineLines(font: settings.terminalFont, size: settings.terminalFontSize,
                               cursor: settings.cursorShape, blink: settings.cursorBlink, colors: colors,
                               standard: BundledFonts.hasTerminal ? BundledFonts.terminal : nil)
        do {
            let folder = engineFile.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(text.utf8).write(to: engineFile, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: engineFile.path)
        } catch {
            log.error("Engine settings: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Theme

    /// One theme for every window. Changes cross-fade in 0.2 s, at once with Reduce Motion.
    private static func apply(_ theme: TerminalSettings.ThemeChoice, animated: Bool) {
        let appearance: NSAppearance? = switch theme {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .matchMac: nil
        }
        guard NSApp.appearance != appearance else { return }
        if animated, !Motion.reduce {
            for window in NSApp.windows where window.isVisible {
                // The frame view holds the titlebar too, so the whole window fades as one.
                guard let layer = window.contentView?.superview?.layer else { continue }
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.2
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(fade, forKey: "theme")
            }
        }
        NSApp.appearance = appearance
    }

    // MARK: Increase Contrast

    /// The token set follows macOS's Increase Contrast (System Settings › Accessibility › Display), set before the
    /// first window draws. AppKit redraws every window when the setting changes, and tokens also read it from the
    /// appearance they draw in (`Theme.contrasted`), so a change needs no redraw of its own.
    private static func followContrast() {
        Theme.increaseContrast = contrastOverride ?? NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        Theme.contrastForced = contrastOverride != nil
        guard contrastOverride == nil else { return }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Theme.increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            }
        }
    }

    // MARK: Open at login

    /// The switch shows what macOS has, since the person can remove the login item in System Settings.
    /// On: the login item is enabled, or waits for the person's OK in System Settings.
    private static var loginItemOn: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }

    private static func syncOpenAtLogin(_ settings: TerminalSettings) {
        let on = loginItemOn
        if settings.openAtLogin != on { settings.openAtLogin = on }
    }

    private static func setOpenAtLogin(_ on: Bool, _ settings: TerminalSettings) {
        let service = SMAppService.mainApp
        guard on != loginItemOn else { return }
        do {
            if on { try service.register() } else { try service.unregister() }
            // macOS may want the person's OK first: show them where.
            if on, service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            log.error("Open at login: \(error.localizedDescription, privacy: .public)")
            // Back to what macOS has; macOS may also ask the person to allow it in System Settings.
            syncOpenAtLogin(settings)
        }
    }

    // MARK: Quit

    /// Asks before quitting while agents run, when Settings says so. True: quit.
    static func confirmQuit(running: Int) -> Bool {
        guard running > 0, TerminalSettings.shared.askBeforeQuit else { return true }
        let alert = NSAlert()
        alert.messageText = running == 1 ? "Quit with an agent open?" : "Quit with \(running) agents open?"
        alert.informativeText = "Quitting stops them now. Each can be picked up again from its own history."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        let quit = TrustSheets.runAlone(alert) == .alertFirstButtonReturn
        if quit, alert.suppressionButton?.state == .on { TerminalSettings.shared.askBeforeQuit = false }
        return quit
    }

    // MARK: Watching

    /// Calls `then` after each change of what `value` reads, for the life of the app.
    /// Runs `then` after every change to what `value` reads (Observation), on the main actor.
    static func watch<T>(_ value: @escaping @MainActor () -> T, then: @escaping @MainActor () -> Void) {
        withObservationTracking { _ = value() } onChange: {
            // onChange runs before the new value lands; act and watch again on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    then()
                    watch(value, then: then)
                }
            }
        }
    }
}
