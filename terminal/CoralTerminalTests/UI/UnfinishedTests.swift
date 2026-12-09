@testable import CoralTerminal
import XCTest

/// S.2: a Release build leaves out what isn't built yet; Debug keeps it.
@MainActor
final class UnfinishedTests: XCTestCase {
    func testDebugShowsEverythingWithoutTheSwitch() {
        XCTAssertFalse(Unfinished.hidden)
        for surface in Unfinished.allCases { XCTAssertTrue(Unfinished.shows(surface), "\(surface)") }
    }

    func testSearchPlaceholderLeavesOutSessions() throws {
        let suite = "UnfinishedTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        ui.openSearch(commands: false)
        XCTAssertEqual(SearchPanel.placeholder(ui, sessions: true), "Search tabs, projects and sessions")
        XCTAssertEqual(SearchPanel.placeholder(ui, sessions: false), "Search tabs and projects")
    }

    func testSettingsSearchSkipsRowsThatAreNotWiredYet() {
        typealias K = TerminalSettings.Key
        let keys = [K.onLaunch, K.askNameAndGroup]
        let shown = SettingsIndex.hiddenNow(shows: { _ in true })
        let checkpoint = SettingsIndex.hiddenNow(shows: { _ in false })
        for key in keys {
            XCTAssertFalse(shown.contains(key), key)
            XCTAssertTrue(checkpoint.contains(key), key)
        }
        // T8.2: updates are real now, so the checkpoint build shows them.
        XCTAssertFalse(checkpoint.contains(K.checkForUpdates))
        XCTAssertTrue(SettingsIndex.matches("auto update", hidden: checkpoint).contains { $0.id == K.checkForUpdates })
        // T8.3: crash reports are real now too.
        XCTAssertFalse(checkpoint.contains(K.crashReports))
        XCTAssertTrue(SettingsIndex.matches("crash", hidden: checkpoint).contains { $0.id == K.crashReports })
        XCTAssertNil(SettingsIndex.rows.first { $0.id == "general.version" }?.detail, "no fixed Up to date")
    }
}
