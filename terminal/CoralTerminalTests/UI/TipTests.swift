import XCTest
@testable import CoralTerminal

/// Coral's tooltips: where the card sits, and when the center shows, switches and hides it.
@MainActor
final class TipTests: XCTestCase {
    private let bounds = CGSize(width: 1000, height: 700)
    private let size = CGSize(width: 100, height: 24)
    private let anchor = CGRect(x: 10, y: 10, width: 40, height: 28)

    private func makeCenter() -> TipCenter {
        let center = TipCenter()
        center.appActive = { true }
        return center
    }

    private func hover(_ center: TipCenter, _ id: UUID, text: String = "Words", inOverlay: Bool = false) {
        center.hover(id, text: text, keys: nil, anchor: anchor, inOverlay: inOverlay)
    }

    private func rest() async throws {
        try await Task.sleep(for: .milliseconds(700))
    }

    // MARK: Placement

    func testPlacementCentersBelowTheControl() {
        let origin = TipPlacement.origin(anchor: CGRect(x: 450, y: 10, width: 40, height: 28), size: size, in: bounds)
        XCTAssertEqual(origin.x, 420)
        XCTAssertEqual(origin.y, 44)
    }

    func testPlacementFlipsAboveNearTheBottom() {
        let origin = TipPlacement.origin(anchor: CGRect(x: 450, y: 660, width: 40, height: 28), size: size, in: bounds)
        XCTAssertEqual(origin.y, 660 - 6 - 24)
    }

    func testPlacementStaysInsideTheRightEdge() {
        let origin = TipPlacement.origin(anchor: CGRect(x: 970, y: 10, width: 28, height: 28), size: size, in: bounds)
        XCTAssertEqual(origin.x, 1000 - 100 - 8)
    }

    func testPlacementStaysInsideTheLeftEdge() {
        let origin = TipPlacement.origin(anchor: CGRect(x: 0, y: 10, width: 20, height: 20), size: size, in: bounds)
        XCTAssertEqual(origin.x, 8)
    }

    // MARK: Center

    func testFirstTipWaitsForTheRest() async throws {
        let center = makeCenter()
        let a = UUID()
        hover(center, a)
        XCTAssertNil(center.shown)
        try await rest()
        XCTAssertEqual(center.shown?.id, a)
    }

    func testNeighborSwitchesAtOnceAndStaysWarmAfterLeaving() async throws {
        let center = makeCenter()
        let a = UUID(), b = UUID(), c = UUID()
        hover(center, a)
        try await rest()
        hover(center, b)
        XCTAssertEqual(center.shown?.id, b)
        center.leave(b)
        XCTAssertNil(center.shown)
        hover(center, c)
        XCTAssertEqual(center.shown?.id, c)
    }

    func testInputDismissesUntilThePointerLeaves() async throws {
        let center = makeCenter()
        let c = UUID()
        hover(center, c)
        try await rest()
        XCTAssertEqual(center.shown?.id, c)
        center.dismissForInput()
        XCTAssertNil(center.shown)
        hover(center, c)
        try await rest()
        XCTAssertNil(center.shown)
        center.leave(c)
        hover(center, c)
        try await rest()
        XCTAssertEqual(center.shown?.id, c)
    }

    func testBlockedHidesTipsButNotThoseInTheOverlay() async throws {
        let center = makeCenter()
        let a = UUID(), b = UUID()
        hover(center, a)
        try await rest()
        XCTAssertEqual(center.shown?.id, a)
        center.blocked = true
        XCTAssertNil(center.shown)
        hover(center, b, inOverlay: true)
        if center.shown == nil { try await rest() }
        XCTAssertEqual(center.shown?.id, b)
    }

    func testEmptyWordsNeverShow() async throws {
        let center = makeCenter()
        hover(center, UUID(), text: "")
        try await rest()
        XCTAssertNil(center.shown)
    }
}
