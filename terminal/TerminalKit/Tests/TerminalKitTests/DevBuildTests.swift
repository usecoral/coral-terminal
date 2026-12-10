import Foundation
import TerminalKit
import XCTest

/// T0.11: tagged dev builds.
final class DevBuildTests: XCTestCase {
    func testTagsAreShortLowercaseWordsWithDashes() {
        for good in ["a", "t011a", "agent-2", String(repeating: "x", count: 24)] {
            XCTAssertTrue(DevBuild.isValidTag(good), good)
        }
        for bad in ["", "-a", "A", "a.b", "a b", "a/b", "ä", "a_b", String(repeating: "x", count: 25)] {
            XCTAssertFalse(DevBuild.isValidTag(bad), bad)
        }
    }

    func testTheTagComesFromTheInfoPlistAndABadOneIsNone() {
        XCTAssertEqual(DevBuild.tag(info: ["CoralDevTag": "t1"]), "t1")
        XCTAssertNil(DevBuild.tag(info: ["CoralDevTag": ""]))
        XCTAssertNil(DevBuild.tag(info: ["CoralDevTag": "../x"]))
        XCTAssertNil(DevBuild.tag(info: ["CoralDevTag": 3]))
        XCTAssertNil(DevBuild.tag(info: nil))
    }

    func testATagGivesItsOwnIdAndFolder() {
        XCTAssertEqual(DevBuild.appID(tag: nil), "app.usecoral.Terminal")
        XCTAssertEqual(DevBuild.appID(tag: "t1"), "app.usecoral.Terminal.debug.t1")
        XCTAssertEqual(DevBuild.supportFolderName(tag: nil), "Coral Terminal")
        XCTAssertEqual(DevBuild.supportFolderName(tag: "t1"), "Coral Terminal Dev/t1")
    }

    func testAnUntaggedBuildRunsOnlyFromXcodeOrTheTests() {
        XCTAssertNotNil(DevBuild.launchRefusal(tag: nil, environment: [:]))
        XCTAssertNil(DevBuild.launchRefusal(tag: nil, environment: ["XCTestConfigurationFilePath": "/x"]))
        XCTAssertNil(DevBuild.launchRefusal(tag: nil, environment: ["__XCODE_BUILT_PRODUCTS_DIR_PATHS": "/x"]))
        XCTAssertNil(DevBuild.launchRefusal(tag: "t1", environment: [:]))
    }
}
