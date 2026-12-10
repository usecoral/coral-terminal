import AppKit
import SwiftUI

/// ST8 Privacy: no account, no analytics, sessions stay on this Mac. Shows what is kept and where, and clears
/// Recently closed.
struct PrivacyPage: View {
    @Bindable var settings: TerminalSettings

    /// The app folder's size, nil while counting.
    @State private var folderSize: String?
    /// Tabs in Recently closed, nil until read or when the database can't be read.
    @State private var closedCount: Int?
    @State private var clearError: String?
    @State private var backupResult: PrivacyActions.BackupResult?
    @State private var backupNoteTask: Task<Void, Never>?
    /// The newest snapshot's date, nil when there is none.
    @State private var lastSnapshot: Date?
    @State private var agentsWorking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias K = TerminalSettings.Key

    init(settings: TerminalSettings) {
        self.settings = settings
    }

    var body: some View {
        SettingsPageView(page: .privacy) {
            SettingsSection("Crash reports") {
                SettingsMenuRow(id: K.crashReports,
                                selection: settingsAnimated($settings.crashReports, reduceMotion: reduceMotion)) {
                    Text("Ask each time").tag(TerminalSettings.CrashReports.ask)
                    Text("Never send").tag(TerminalSettings.CrashReports.never)
                }
            }
            SettingsSection("On this Mac") {
                SettingsRow(id: "privacy.data", label: "Projects, tabs and history",
                            detail: "In Coral Terminal's folder · \(folderSize ?? "…")") {
                    CTButton("Show in Finder") { PrivacyActions.showInFinder() }
                }
                SettingsDivider()
                SettingsRow(id: "privacy.backup", label: "Back up", detail: backupLine) {
                    CTButton("Back up…") { backUp() }
                }
                .detailColor(backupResult == .failed ? Theme.failure : nil)
                SettingsDivider()
                SettingsRow(id: "privacy.restore", label: "Restore from a backup",
                            detail: agentsWorking ? "Stop your agents first."
                                : "Pick a backup. Coral Terminal restarts with it.") {
                    CTButton("Restore…") { Task { await PrivacyActions.restore(settings) } }
                        .disabled(agentsWorking)
                        .opacity(agentsWorking ? 0.5 : 1)
                }
                SettingsDivider()
                SettingsRow(id: "privacy.recentlyClosed", label: "Recently closed tabs", detail: closedLine) {
                    CTButton("Clear…") { confirmClear() }
                        .disabled((closedCount ?? 0) == 0)
                        .opacity((closedCount ?? 0) == 0 ? 0.5 : 1)
                        .accessibilityLabel("Clear recently closed tabs")
                }
                SettingsDivider()
                // Cleared where it is made (Figma AC4b): this line opens that row.
                SettingsRow(id: "privacy.commandHistory", label: "Command history",
                            detail: "Kept for suggestions. Clear it in General.") {
                    CTButton("Show") {
                        SettingsWindowController.shared.state.reveal(GeneralPage.commandHistoryRow, on: .general)
                    }
                    .accessibilityLabel("Show command history in General")
                }
                SettingsDivider()
                SettingsRow("privacy.secrets") { TrailingWord("Never saved") }
                SettingsDivider()
                UsageReadingRow()
            }
            SettingsBox {
                SettingsRow("privacy.policy") {
                    CTButton("Read ↗") {
                        if let url = URL(string: "https://usecoral.app/privacy") { NSWorkspace.shared.open(url) }
                    }
                    .accessibilityLabel("Read the privacy page, opens usecoral.app")
                }
            }
            SettingsBox {
                SettingsRow(id: "privacy.erase", label: "Erase all Coral Terminal data",
                            detail: agentsWorking ? "Stop your agents first."
                                : "Projects, tabs, history, settings and shell file copies. Worktrees stay.") {
                    CTButton("Erase…", style: .destructive) { Task { await PrivacyActions.erase(settings) } }
                        .disabled(agentsWorking)
                        .opacity(agentsWorking ? 0.5 : 1)
                        .accessibilityLabel("Erase all Coral Terminal data")
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: agentsWorking)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: backupResult)
        .task { await refresh() }
        .task { await watchAgents() }
        .onDisappear { backupNoteTask?.cancel() }
    }

    /// "3 tabs. Kept for 30 days.", or why it can't say.
    private var closedLine: String {
        if let clearError { return clearError }
        guard let closedCount else { return "… \(PrivacyActions.keptFor)" }
        return "\(Self.tabs(closedCount)). \(PrivacyActions.keptFor)"
    }

    static func tabs(_ n: Int) -> String { n == 1 ? "1 tab" : "\(n) tabs" }

    private func refresh() async {
        closedCount = settings.closedTabCount()
        lastSnapshot = settings.newestSnapshot()
        let folder = AgentGuard.appSupportFolder
        let bytes = await Task.detached(priority: .utility) { Self.size(of: folder) }.value
        folderSize = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Every regular file's allocated size under `folder`, links not followed. Zero when it is missing.
    nonisolated static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// A sheet on the Settings window; Return and Esc are Cancel, Clear is marked destructive.
    private func confirmClear() {
        guard let n = closedCount, n > 0 else { return }
        Task { @MainActor in
            let message = n == 1 ? "Clear 1 recently closed tab?" : "Clear \(n) recently closed tabs?"
            guard await PrivacyActions.confirm(message, "They can't be opened again.", action: "Clear") else { return }
            do {
                try PrivacyActions.clearRecentlyClosed(settings)
                clearError = nil
            } catch {
                clearError = "Couldn't clear them: \(error.localizedDescription)"
            }
            closedCount = settings.closedTabCount()
        }
    }

    // MARK: Back up, Restore, Erase

    /// The Back up row's second line: the last result for 3 s, else what Coral keeps.
    private var backupLine: String {
        switch backupResult {
        case .saved: "Saved."
        case .failed: "Couldn't save the backup."
        case nil:
            "One file you keep anywhere. Coral also saves one each day; last "
                + PrivacyActions.lastSnapshotWords(lastSnapshot) + "."
        }
    }

    private func backUp() {
        Task { @MainActor in
            guard let result = await PrivacyActions.backUp(settings) else { return }
            backupResult = result
            lastSnapshot = settings.newestSnapshot()
            guard result == .saved else { return }
            backupNoteTask?.cancel()
            backupNoteTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                backupResult = nil
            }
        }
    }

    /// Reads whether agents work, every second while the page shows: Restore and Erase wait for them.
    private func watchAgents() async {
        while !Task.isCancelled {
            let now = PrivacyActions.agentsWorking
            if now != agentsWorking { agentsWorking = now }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
