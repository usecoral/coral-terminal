import XCTest
@testable import CoralTerminal

/// The Projects row's green dot: every agent in a project finished while another project showed; opening it clears it.
@MainActor
final class FinishedProjectDotTests: XCTestCase {
    private func sample() -> WorkspaceModel {
        let m = WorkspaceModel(source: SampleWorkspace())
        m.selectProject("core-api")
        return m
    }

    private func finishAll(_ m: WorkspaceModel, in project: String) {
        for tab in m.tabs where tab.projectID == project && tab.status != .idle { m.setStatus(.done, of: tab.id) }
    }

    func testAFinishOutOfSightShowsTheDotUntilTheProjectOpens() {
        let m = sample()
        finishAll(m, in: "web-app")
        XCTAssertEqual(m.activity("web-app"), .done)
        XCTAssertTrue(m.finishedUnseen("web-app"))
        m.selectProject("web-app")
        XCTAssertFalse(m.finishedUnseen("web-app"), "opening it clears the dot")
        m.selectProject("core-api")
        XCTAssertFalse(m.finishedUnseen("web-app"), "seen stays seen")
    }

    func testAFinishOnScreenShowsNoDot() {
        let m = sample()
        finishAll(m, in: "core-api")
        XCTAssertFalse(m.finishedUnseen("core-api"))
    }

    func testNoDotWhileAnAgentStillWorks() {
        let m = sample()
        let tabs = m.tabs.filter { $0.projectID == "web-app" && $0.status != .idle }
        guard tabs.count > 1 else { return }
        finishAll(m, in: "web-app")
        m.setStatus(.working, of: tabs[0].id)
        XCTAssertFalse(m.finishedUnseen("web-app"))
        m.setStatus(.done, of: tabs[0].id)
        XCTAssertTrue(m.finishedUnseen("web-app"), "finished again while away")
    }

    func testAllDoesNotCountAsOpeningIt() {
        let m = sample()
        m.showAll()
        finishAll(m, in: "core-api")
        XCTAssertTrue(m.finishedUnseen("core-api"))
    }
}
