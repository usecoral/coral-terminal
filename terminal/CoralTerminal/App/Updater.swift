import AppKit
import Observation
import OSLog
import Sparkle

/// Sparkle 2 updates (T8.2): a check every 4 hours against `SUFeedURL` (Info.plist) while Settings › General › Check
/// for updates on its own is on, and Check for Updates… in the app menu and in Settings. Only signed Release builds
/// run it: Debug, tagged dev builds, the engine gate and the unit tests never check.
///
/// A check on its own never opens Sparkle's window over the terminal (gentle reminders): the update waits as a row in
/// the bell's card, and the bell gets a dot. The row opens Sparkle's window with the notes and Install.
///
/// An update's quit keeps every agent and shell running in the PTY host, whatever When you quit says (S.1): the new
/// build's host takes them over in place (`Host.upgradeInPlace`) and the relaunched app reattaches.
@MainActor @Observable
final class Updater: NSObject {
    static let shared = Updater()

    @ObservationIgnored private let log = Logger(subsystem: "app.usecoral.Terminal", category: "updates")
    /// Nil until `start()` runs in a build that updates.
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    /// Whether Check now can run (false where nothing updates, and while a check is showing).
    private(set) var canCheck = false
    /// When Sparkle last checked, by hand or on its own; nil before the first check.
    private(set) var lastChecked: Date?
    /// The version a check found and nobody has acted on yet: the bell's row. Nil once its window was answered.
    private(set) var ready: String?

    /// Whether this build updates at all: Settings shows the Updates section only then.
    var isAvailable: Bool { controller != nil }

    override private init() {
        super.init()
        #if DEBUG
        // Sample data (`-CoralTerminalSampleAppUpdate 0.2.0`): the bell's row without a feed.
        ready = LaunchArgument.string("CoralTerminalSampleAppUpdate")
        #endif
    }

    /// Whether this process is a build that updates itself. A tagged dev build can, for testing an update end to end,
    /// with `-CoralTerminalTestUpdates 1` and its feed as `-SUFeedURL <url>` (README-release.md).
    nonisolated static var updates: Bool {
        #if CORAL_GATE
        return false
        #else
        #if DEBUG
        guard LaunchArgument.integer("CoralTerminalTestUpdates") == 1, AgentGuard.devTag != nil else { return false }
        #endif
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && NSClassFromString("XCTestCase") == nil
        #endif
    }

    /// Once, at launch: Sparkle starts, and follows the setting from then on.
    func start(settings: TerminalSettings = .shared) {
        guard controller == nil, Self.updates else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                      userDriverDelegate: self)
        let updater = controller.updater
        updater.automaticallyChecksForUpdates = settings.checkForUpdates
        do {
            try updater.start()
        } catch {
            log.error("Updates didn't start: \(error.localizedDescription, privacy: .public)")
            return
        }
        self.controller = controller
        refresh()
        // Sparkle changes both on the main thread; read them there either way.
        observations = [
            updater.observe(\.canCheckForUpdates) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
            },
            updater.observe(\.lastUpdateCheckDate) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
            },
        ]
        SettingsEffects.watch { settings.checkForUpdates } then: { [weak self] in
            self?.controller?.updater.automaticallyChecksForUpdates = settings.checkForUpdates
        }
    }

    private func refresh() {
        guard let updater = controller?.updater else { return }
        canCheck = updater.canCheckForUpdates
        lastChecked = updater.lastUpdateCheckDate
    }

    /// Check now, and Coral Terminal › Check for Updates…: Sparkle's own window shows what it finds.
    @objc func checkForUpdates(_ sender: Any?) {
        guard let controller else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(sender)
    }

    /// The bell's row: Sparkle's window for the update it already found, with the notes and Install. In a build that
    /// doesn't update (the sample row), the row only goes.
    func showReady() {
        guard controller != nil else {
            ready = nil
            return
        }
        checkForUpdates(nil)
    }

    /// The Version row's second line: when Sparkle last looked.
    nonisolated static func checkedLine(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let date else { return nil }
        if calendar.isDate(date, inSameDayAs: now) { return "Checked today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Checked yesterday"
        }
        return "Checked " + date.formatted(.dateTime.month(.abbreviated).day())
    }
}

extension Updater: SPUUpdaterDelegate {
    /// Sparkle quits the app to install (Install and Relaunch): this quit keeps every session (S.1). Sparkle calls this
    /// before it terminates the app.
    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated {
            log.notice("Quitting for an update; sessions keep running")
            QuitPlan.forUpdate = true
        }
    }

    /// A cycle that ended in an error never quit the app: the next quit follows When you quit again.
    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
                             error: (any Error)?) {
        guard error != nil else { return }
        MainActor.assumeIsolated { QuitPlan.forUpdate = false }
    }
}

extension Updater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A check on its own: never Sparkle's window. The bell shows it instead.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                         andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        // A check the person started shows Sparkle's own window: no second signal in the bell.
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        MainActor.assumeIsolated {
            log.notice("Update \(version, privacy: .public) found; the bell shows it")
            ready = version
        }
    }

    /// The person opened Sparkle's window from the row: the dot and the row go.
    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { ready = nil }
    }

    /// Install, Skip or Later in Sparkle's window: the row stays gone. Later finds it again on the next check.
    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { ready = nil }
    }
}

extension Updater: NSMenuItemValidation {
    nonisolated func validateMenuItem(_ item: NSMenuItem) -> Bool {
        MainActor.assumeIsolated { canCheck }
    }
}
