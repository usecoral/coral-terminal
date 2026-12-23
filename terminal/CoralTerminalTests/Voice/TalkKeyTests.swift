import AppKit
import XCTest
@testable import CoralTerminal

/// Terminal's copy of Coral HQ's talk key detector: Right ⌥ alone, held 300 ms, starts; letting go ends; any key
/// while holding cancels. Clicks aren't fed in here, so they never cancel.
final class TalkKeyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_760_000_000)
    let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40)
    let left = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x20)
    let none = NSEvent.ModifierFlags()
    var d = TalkKeyDetector()

    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func activate() {
        XCTAssertEqual(d.flagsChanged(right, at: t0), .arm)
        XCTAssertEqual(d.timerFired(at: at(0.31)), .begin)
        XCTAssertEqual(d.state, .active)
    }

    func testHoldBeginsAndReleaseEnds() {
        activate()
        XCTAssertEqual(d.flagsChanged(none, at: at(1)), .end)
        XCTAssertEqual(d.state, .idle)
    }

    func testQuickTapDoesNothing() {
        XCTAssertEqual(d.flagsChanged(right, at: t0), .arm)
        XCTAssertEqual(d.flagsChanged(none, at: at(0.1)), .none)
        XCTAssertEqual(d.timerFired(at: at(0.3)), .none)
        XCTAssertEqual(d.state, .idle)
    }

    func testLeftOptionIgnored() {
        XCTAssertEqual(d.flagsChanged(left, at: t0), .none)
        XCTAssertEqual(d.state, .idle)
    }

    func testBothOptionsNotArmed() {
        let both = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40 | 0x20)
        XCTAssertEqual(d.flagsChanged(both, at: t0), .none)
    }

    func testKeyDownBeforeTimerSpoils() {
        XCTAssertEqual(d.flagsChanged(right, at: t0), .arm)
        XCTAssertEqual(d.keyDown(), .none)
        XCTAssertEqual(d.state, .spoiled)
        XCTAssertEqual(d.timerFired(at: at(0.3)), .none)
        XCTAssertEqual(d.flagsChanged(none, at: at(0.5)), .none)
        XCTAssertEqual(d.state, .idle)
        XCTAssertEqual(d.flagsChanged(right, at: at(1)), .arm)
    }

    func testCommandBeforeTimerSpoils() {
        XCTAssertEqual(d.flagsChanged(right, at: t0), .arm)
        XCTAssertEqual(d.flagsChanged(right.union(.command), at: at(0.1)), .none)
        XCTAssertEqual(d.state, .spoiled)
        XCTAssertEqual(d.timerFired(at: at(0.3)), .none)
    }

    /// Esc or any other key while talking: cancel, and the release that follows does nothing.
    func testKeyDownWhileActiveCancels() {
        activate()
        XCTAssertEqual(d.keyDown(), .cancel)
        XCTAssertEqual(d.flagsChanged(none, at: at(1)), .none)
        XCTAssertEqual(d.state, .idle)
    }

    func testShiftWhileActiveKeepsTalking() {
        activate()
        XCTAssertEqual(d.flagsChanged(right.union(.shift), at: at(0.5)), .none)
        XCTAssertEqual(d.state, .active)
        XCTAssertEqual(d.flagsChanged(none, at: at(1)), .end)
    }

    func testResetWhileActiveWaitsForRelease() {
        activate()
        d.reset()
        XCTAssertEqual(d.state, .spoiled)
        XCTAssertEqual(d.flagsChanged(none, at: at(1)), .none)
        XCTAssertEqual(d.state, .idle)
    }

    func testTimerTolerance() {
        XCTAssertEqual(d.flagsChanged(right, at: t0), .arm)
        XCTAssertEqual(d.timerFired(at: at(0.2)), .none)
        XCTAssertEqual(d.timerFired(at: at(0.29)), .begin)
    }
}
