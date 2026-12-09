import XCTest
@testable import CoralTerminal

extension WorkspaceModel {
    /// This model's dispatcher, with no window, as the window's views and starters take one. One per model for the
    /// length of a test, as the window keeps its own; dropped when the test ends, so neither outlives it.
    var actions: CoralActions {
        TestActions.start()
        let key = ObjectIdentifier(self)
        if let kept = TestActions.kept[key] { return kept }
        let made = CoralActions(model: self)
        TestActions.kept[key] = made
        return made
    }
}

@MainActor
private final class TestActions: NSObject, XCTestObservation {
    static var kept: [ObjectIdentifier: CoralActions] = [:]
    private static var observer: TestActions?

    static func start() {
        guard observer == nil else { return }
        let made = TestActions()
        observer = made
        XCTestObservationCenter.shared.addTestObserver(made)
    }

    nonisolated func testCaseDidFinish(_ testCase: XCTestCase) {
        MainActor.assumeIsolated { Self.kept = [:] }
    }
}
