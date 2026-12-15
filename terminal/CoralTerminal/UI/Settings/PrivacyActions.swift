import AppKit
import UniformTypeIdentifiers

/// What the Privacy page's Back up, Restore and Erase do: panels and alerts as sheets on the Settings window,
/// the slow file work off the main actor, and the relaunch.
@MainActor
enum PrivacyActions {
    /// What the page shows after Back up.
    enum BackupResult { case saved, failed }

    static var appFile: URL { TerminalDatabase.appFileURL }

    // MARK: Sheets

    /// The Settings window, which holds the sheets while it is open (`TrustSheets` shows them alone otherwise).
    private static var settingsWindow: NSWindow? { SettingsWindowController.shared.settingsWindow }

    /// A one-button alert.
    static func tell(_ message: String, _ info: String = "") async {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: "OK")
        _ = await TrustSheets.present(alert, on: settingsWindow)
    }

    /// A destructive question: `action` (never on Return) and Cancel (Return and Esc). True: go ahead.
    static func confirm(_ message: String, _ info: String, action: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        return await TrustSheets.present(alert, on: settingsWindow, escapeButton: 1) == .alertFirstButtonReturn
    }

    static var agentsWorking: Bool { SettingsWindowController.shared.agentsWorking?() ?? false }

    // MARK: Show in Finder, Clear

    /// The data file in Finder, or the app's folder when there is no file yet.
    static func showInFinder() {
        if FileManager.default.fileExists(atPath: appFile.path) {
            NSWorkspace.shared.activateFileViewerSelecting([appFile])
        } else {
            NSWorkspace.shared.open(AgentGuard.appSupportFolder)
        }
    }

    /// Empties Recently closed. Nothing to do when there is no database; throws when it can't be written.
    /// "Kept for 30 days.", from the prune's own number, for the Privacy page's Recently closed row.
    nonisolated static let keptFor = "Kept for \(TerminalDatabase.closedTabDays) days."

    /// AS4: takes back a project's yes for agents starting agents; the next start there asks again.
    static func revokeAgentStarts(project: String, _ settings: TerminalSettings) {
        settings.database?.revoke(project: project, power: TerminalDatabase.agentStartsPower)
        // What its agents still hold for its tabs goes with the yes.
        AgentActs.shared.revoked(project: project)
    }

    /// LP13: the project's agents ask again before using the preview.
    static func revokePreview(project: String, _ settings: TerminalSettings) {
        settings.database?.revoke(project: project, power: AgentActs.previewPower)
    }

    static func clearRecentlyClosed(_ settings: TerminalSettings) throws {
        try settings.database?.clearRecentlyClosed()
        // The pasted images of the tabs that were in it go with them (T5.7).
        if let database = settings.database { PastedImageStore.sweepApp(by: database) }
    }

    // MARK: Back up

    /// Asks where, then writes the backup there. Nil when the person cancelled.
    static func backUp(_ settings: TerminalSettings) async -> BackupResult? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Coral Terminal backup \(stamp("yyyy-MM-dd")).sqlite"
        panel.allowedContentTypes = [UTType("org.sqlite.sqlite3") ?? UTType(filenameExtension: "sqlite") ?? .data]
        panel.canCreateDirectories = true
        guard await TrustSheets.run(panel, on: settingsWindow) == .OK, let url = panel.url else { return nil }
        guard let database = settings.database else { return .failed }
        do {
            try await Task.detached(priority: .userInitiated) { try database.backup(to: url) }.value
            return .saved
        } catch {
            return .failed
        }
    }

    // MARK: Restore

    /// Picks a backup, checks it, asks, keeps what is there now as a snapshot, puts the backup in place and
    /// restarts. Nothing changes until the person says Restore and the snapshot is written.
    static func restore(_ settings: TerminalSettings) async {
        guard !agentsWorking else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = TerminalDatabase.snapshotsFolder(for: appFile)
        guard await TrustSheets.run(panel, on: settingsWindow) == .OK, let url = panel.url else { return }

        let info: BackupInfo
        do {
            info = try await Task.detached(priority: .userInitiated) { try TerminalDatabase.checkBackup(at: url) }
                .value
        } catch {
            await tell(message(for: error as? BackupError ?? .damaged))
            return
        }
        let when = DateFormatter()
        when.dateFormat = "d MMM, HH:mm"
        guard await confirm("Restore the backup from \(when.string(from: info.made))?",
                            "Your projects, tabs and settings go back to that day. What you have now is saved as a "
                            + "backup first. Coral Terminal restarts.", action: "Restore") else { return }
        guard !agentsWorking else { return }

        let file = appFile
        do {
            guard let database = settings.database else { throw CocoaError(.fileReadUnknown) }
            let snapshot = try TerminalDatabase.eventSnapshotURL("before-restore", fileURL: file)
            try await Task.detached(priority: .userInitiated) { try database.backup(to: snapshot) }.value
        } catch {
            await tell("Couldn't restore. Nothing was changed.")
            return
        }
        settings.closeDatabase()
        do {
            try await Task.detached(priority: .userInitiated) { try TerminalDatabase.installBackup(url, at: file) }
                .value
            // The backup's copy of the shortcuts and the layout becomes the files when the app starts again (F.7). The
            // files there now are kept as `.previous`, like the database's before-restore snapshot.
            if let folder = settings.folder {
                for config in ConfigFolder.File.allCases { try? folder.setAside(config) }
            }
        } catch {
            // The file is as it was, but this app's database is closed now: restart so it opens again.
            await tell("Couldn't restore. Nothing was changed.")
        }
        EraseAll.relaunch()
    }

    static func message(for error: BackupError) -> String {
        switch error {
        case .notABackup: "This file isn't a Coral Terminal backup."
        case .newerVersion: "This backup is from a newer Coral Terminal. Update first."
        case .damaged: "This backup is damaged and can't be used."
        }
    }

    // MARK: Erase

    /// Asks, then deletes the app's folder contents, its start files and its UserDefaults, and restarts. When
    /// some files stay, says so and offers the folder instead of restarting.
    static func erase(_ settings: TerminalSettings) async {
        guard !agentsWorking else { return }
        guard await confirm("Erase all Coral Terminal data?",
                            "Projects, groups, tabs, notes, pasted images, Recently closed, the commands kept for suggestions, snapshots, "
                            + "settings, permission switches and the copies of your shell file are deleted from this Mac. Your worktrees stay. Coral Terminal "
                            + "then starts fresh. This can't be undone.",
                            action: "Erase") else { return }
        guard !agentsWorking else { return }
        settings.closeDatabase()
        // A minute's grace: a tab starting right now still needs its files, and deletes them itself once it runs.
        StartScript.sweep(home: FileManager.default.homeDirectoryForCurrentUser, olderThan: 60)
        let folder = AgentGuard.appSupportFolder
        let failed = EraseAll.erase(folder: folder, defaults: .standard,
                                    domain: Bundle.main.bundleIdentifier ?? "app.usecoral.Terminal")
        guard !failed.isEmpty else {
            EraseAll.relaunch(afterErase: true)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Some files couldn't be erased."
        alert.informativeText = "Coral Terminal restarts now. Delete what's left from the folder."
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Restart")
        if await TrustSheets.present(alert, on: settingsWindow) == .alertFirstButtonReturn {
            NSWorkspace.shared.open(folder)
        }
        // Restart either way: this run's stores still hold the old data and would write it back.
        EraseAll.relaunch(afterErase: true)
    }

    // MARK: Words

    /// "today 09:12", "yesterday 18:40", "25 Oct 18:40"; "none yet" when nil.
    static func lastSnapshotWords(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "none yet" }
        let time = DateFormatter()
        time.dateStyle = .none
        time.timeStyle = .short
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "today"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            day = "yesterday"
        } else {
            let short = DateFormatter()
            short.setLocalizedDateFormatFromTemplate("d MMM")
            day = short.string(from: date)
        }
        return "\(day) \(time.string(from: date))"
    }

    private static func stamp(_ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: Date())
    }
}
