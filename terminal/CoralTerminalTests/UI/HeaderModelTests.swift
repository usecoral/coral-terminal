import XCTest
@testable import CoralTerminal

/// What the header's logo and name say on hover.
@MainActor
final class HeaderModelTests: XCTestCase {
    func testTheTipNamesAgentModelAndEffort() {
        var tab = TabItem(id: "t", projectID: "p", groupID: nil, title: "Search", kind: .claudeCode, agentName: "Claude 7",
                          model: "Opus 5.6", branch: "main", status: .idle, detail: "", last: "", lastSeen: "")
        tab.effort = "medium"
        XCTAssertEqual(HeaderBranchLine.tip(tab), "Search\nClaude 7 · Opus 5.6 · medium effort")
        tab.model = nil
        tab.effort = nil
        XCTAssertEqual(HeaderBranchLine.tip(tab), "Search\nClaude 7")
    }
}
