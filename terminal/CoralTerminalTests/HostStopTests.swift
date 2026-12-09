import XCTest
@testable import CoralTerminal

/// T0.13: the Login Items card's states, from the samples (no host behind them).
@MainActor
final class HostStopTests: XCTestCase {
    override func tearDown() {
        MainActor.assumeIsolated { HostStop.shared.dismiss() }
    }

    func testStopNowEndsTheWarning() {
        let stop = HostStop.shared
        stop.showSample("warn")
        guard case .warn(3, _, 20)? = stop.phase else { return XCTFail("\(String(describing: stop.phase))") }
        stop.stopNow()
        XCTAssertEqual(stop.phase, .stopped(count: 3))
        // Stop now has nothing more to do once the card left the warning.
        stop.stopNow()
        XCTAssertEqual(stop.phase, .stopped(count: 3))
        stop.dismiss()
        XCTAssertNil(stop.phase)
    }

    func testTheHostsReportDecidesTheEnd() {
        let stop = HostStop.shared
        stop.showSample("handing")
        stop.finished(.init(kept: [UUID(), UUID()], ended: [UUID()]))
        XCTAssertEqual(stop.phase, .handedOver(count: 2))
        stop.showSample("handing")
        stop.finished(.init(kept: [], ended: [UUID(), UUID(), UUID()]))
        XCTAssertEqual(stop.phase, .stopped(count: 3))
        // No card, no report shown.
        stop.dismiss()
        stop.finished(.init(kept: [UUID()], ended: []))
        XCTAssertNil(stop.phase)
    }

    func testLosingTheHostMidWayMeansStopped() {
        let stop = HostStop.shared
        stop.showSample("handing")
        stop.hostGone()
        XCTAssertEqual(stop.phase, .stopped(count: 3))
        stop.showSample("handed")
        stop.hostGone()
        XCTAssertEqual(stop.phase, .handedOver(count: 3), "after the move the host is meant to be gone")
    }
}
