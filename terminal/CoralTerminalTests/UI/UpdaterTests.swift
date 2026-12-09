@testable import CoralTerminal
import XCTest

/// T8.2: Sparkle runs only in a build that updates itself; Settings says when it last looked.
@MainActor
final class UpdaterTests: XCTestCase {
    func testDebugAndTestBuildsNeverUpdate() {
        XCTAssertFalse(Updater.updates)
        Updater.shared.start()
        XCTAssertFalse(Updater.shared.isAvailable)
        XCTAssertFalse(Updater.shared.canCheck)
    }

    func testTheVersionLineSaysWhenItLastChecked() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: 15)))
        XCTAssertNil(Updater.checkedLine(nil, now: now, calendar: calendar))
        XCTAssertEqual(Updater.checkedLine(now.addingTimeInterval(-3600), now: now, calendar: calendar), "Checked today")
        XCTAssertEqual(Updater.checkedLine(now.addingTimeInterval(-86_400), now: now, calendar: calendar),
                       "Checked yesterday")
        let older = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 12)))
        XCTAssertTrue(try XCTUnwrap(Updater.checkedLine(older, now: now, calendar: calendar)).hasPrefix("Checked "))
        XCTAssertNotEqual(Updater.checkedLine(older, now: now, calendar: calendar), "Checked yesterday")
    }

    /// An update's quit keeps every session, whatever When you quit says (S.1).
    func testAnUpdatesQuitKeepsSessions() {
        let settings = TerminalSettings.shared
        let before = settings.whenYouQuit
        defer {
            settings.whenYouQuit = before
            QuitPlan.forUpdate = false
        }
        settings.whenYouQuit = .endThem
        XCTAssertTrue(QuitPlan.endsSessions)
        QuitPlan.forUpdate = true
        XCTAssertFalse(QuitPlan.endsSessions)
    }
}
