import CoralCrash
import TerminalKit
import XCTest
@testable import CoralTerminal

/// T8.3: the crash ask's clock, its copy, its keys, and the Settings row being back.
@MainActor
final class CrashAskTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("crash-ask-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func report(process: String? = nil, summary: String = "A memory error in Session.read.") -> CrashReport {
        CrashReport(id: UUID(), appVersion: "0.1.0 (1)", osVersion: "macOS 26.5.2 (25F84)", model: "Mac16,10",
                    summary: summary, text: "Coral Terminal crash report\n", process: process)
    }

    func testClockRoundTripsInAnOwnerOnlyFile() throws {
        let clock = CrashClock(asking: true, file: folder.appendingPathComponent("last-seen"))
        XCTAssertNil(clock.lastSeen)
        clock.lastSeen = Date(timeIntervalSince1970: 1_794_297_035.7)
        XCTAssertEqual(clock.lastSeen, Date(timeIntervalSince1970: 1_794_297_035.7))
        let mode = try FileManager.default.attributesOfItem(atPath: clock.file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        clock.lastSeen = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: clock.file.path))
    }

    func testClockIgnoresAGarbledFile() throws {
        let file = folder.appendingPathComponent("last-seen")
        try "yesterday".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(CrashClock(asking: true, file: file).lastSeen)
    }

    func testTitleAndLineSayWhichPartCrashed() {
        XCTAssertEqual(CrashReportSheet.title(report()), "Coral Terminal quit unexpectedly")
        XCTAssertEqual(CrashReportSheet.line(report()), "A memory error in Session.read. Send the report so it gets fixed.")
        let host = report(process: "coral-pty-host", summary: "A memory error.")
        XCTAssertEqual(CrashReportSheet.title(host), "A part of Coral Terminal quit unexpectedly")
        XCTAssertEqual(CrashReportSheet.line(host),
                       "The helper that keeps your tabs running crashed. A memory error. Send the report so it gets fixed.")
        XCTAssertTrue(CrashReportSheet.line(report(process: "coral-hook")).hasPrefix("The helper that tells"))
        XCTAssertTrue(CrashReportSheet.line(report(process: "coral-terminal")).hasPrefix("The coral-terminal command"))
    }

    func testCopyHasNoLongDashes() {
        let all = [CrashReportSheet.appTitle, CrashReportSheet.partTitle, CrashReportSheet.after, CrashReportSheet.notSetUp]
            + CrashReportSheet.facts.flatMap { [$0.label, $0.value] }
        for text in all { XCTAssertFalse(text.contains("\u{2014}"), text) }
    }

    func testKeysWalkTheThreeControls() {
        let model = CrashAskModel(report: report(), sender: nil)
        model.shownAt = Date(timeIntervalSinceNow: -5)
        XCTAssertEqual(model.focus, .send)
        model.moveFocus(1)
        XCTAssertEqual(model.focus, .details)
        model.press()
        XCTAssertTrue(model.expanded)
        model.moveFocus(-1)
        XCTAssertEqual(model.focus, .send)
        // No relay: Send does nothing, Don't send closes.
        var finished = false
        model.onFinish = { finished = true }
        model.press()
        XCTAssertEqual(model.phase, .asking)
        XCTAssertFalse(finished)
        model.dontSend()
        XCTAssertTrue(finished)
    }

    func testAKeyRightAfterTheSheetShowsDoesNothing() {
        let model = CrashAskModel(report: report(), sender: nil)
        model.focus = .details
        model.shownAt = Date()
        model.press(now: model.shownAt.addingTimeInterval(0.2))
        XCTAssertFalse(model.expanded, "a ↵ meant for a tab can't answer the sheet")
        model.press(now: model.shownAt.addingTimeInterval(1))
        XCTAssertTrue(model.expanded)
    }

    func testAskingInTheWindowAndClosing() {
        let ui = WorkspaceUI(defaults: UserDefaults(suiteName: "crash-ask-\(UUID().uuidString)")!)
        let model = CrashAskModel(report: report(), sender: nil)
        ui.askAboutCrash(model)
        XCTAssertTrue(ui.crashAsk === model)
        model.dontSend()
        XCTAssertNil(ui.crashAsk)
    }

    func testTheAppAndItsHelpers() {
        let app = CrashAsk.app
        XCTAssertEqual(app.name, "Coral Terminal")
        XCTAssertEqual(app.reportTitle, "Coral Terminal crash report")
        XCTAssertEqual(Set(app.helpers), ["coral-pty-host", "coral-hook", "coral-terminal"])
        XCTAssertEqual(CrashAsk.shared.inbox.appVersion?.version,
                       Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
    }

    func testCrashReportsRowIsBack() {
        XCTAssertFalse(SettingsIndex.hiddenNow(shows: { _ in false }).contains(TerminalSettings.Key.crashReports))
    }

    func testFoldersFollowTheTag() {
        XCTAssertEqual(DevBuild.crashFolder(home: "/Users/j", tag: nil), "/Users/j/Library/Application Support/Coral Terminal/Crash")
        XCTAssertEqual(DevBuild.crashFolder(home: "/Users/j", tag: "x"),
                       "/Users/j/Library/Application Support/Coral Terminal Dev/x/Crash")
    }
}
