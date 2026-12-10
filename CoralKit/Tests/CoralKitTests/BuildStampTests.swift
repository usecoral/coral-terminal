import XCTest
@testable import CoralKit

final class BuildStampTests: XCTestCase {
    func info(commit: String?) -> [String: Any] {
        var d: [String: Any] = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "179"]
        if let commit { d["CoralCommit"] = commit }
        return d
    }

    func testFullStamp() {
        XCTAssertEqual(BuildStamp.label(info: info(commit: "efb6932")), "Coral 0.1.0 (179 · efb6932)")
    }

    func testDirtyCommitShownAsIs() {
        XCTAssertEqual(BuildStamp.label(info: info(commit: "abc1234-dirty")), "Coral 0.1.0 (179 · abc1234-dirty)")
    }

    func testDevCommitIsLeftOut() {
        XCTAssertEqual(BuildStamp.label(info: info(commit: "dev")), "Coral 0.1.0 (179)")
    }

    func testUnexpandedCommitIsLeftOut() {
        XCTAssertEqual(BuildStamp.label(info: info(commit: "$(CORAL_COMMIT)")), "Coral 0.1.0 (179)")
    }

    func testEmptyCommitIsLeftOut() {
        XCTAssertEqual(BuildStamp.label(info: info(commit: "")), "Coral 0.1.0 (179)")
    }

    func testMissingInfo() {
        XCTAssertEqual(BuildStamp.label(info: nil), "Coral ? (?)")
    }
}
