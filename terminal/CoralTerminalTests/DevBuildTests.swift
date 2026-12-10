@testable import CoralTerminal
import Foundation
import XCTest

/// T0.11: the places that spell a tagged dev build's rules out on their own stay in step with `DevBuild`.
final class DevBuildConsistencyTests: XCTestCase {
    private static let terminal = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private static let pattern = "^[a-z0-9][a-z0-9-]{0,\(DevBuild.maxTagLength - 1)}$"

    func testTheHostsDefaultAppIDIsTheReleaseOne() {
        XCTAssertEqual(PeerPolicy(appPath: "/a").appID, HostIdentity.appID)
    }

    /// project.yml's "Check dev tag" and "Embed LaunchAgent plist", and dev-build.sh, check tags with a regex.
    func testTheScriptsCheckTagsWithTheSameRule() throws {
        let project = try String(contentsOf: Self.terminal.appendingPathComponent("project.yml"), encoding: .utf8)
        let script = try String(contentsOf: Self.terminal.appendingPathComponent("scripts/dev-build.sh"), encoding: .utf8)
        XCTAssertTrue(project.contains(Self.pattern), "Check dev tag")
        XCTAssertTrue(project.contains(#"(\.debug(\.[a-z0-9][a-z0-9-]{0,"# + "\(DevBuild.maxTagLength - 1)" + "})?)?$"),
                      "Embed LaunchAgent plist")
        XCTAssertTrue(script.contains(Self.pattern), "dev-build.sh")
        let regex = try NSRegularExpression(pattern: Self.pattern)
        for tag in ["a", "t011a", "a-b", "-a", "A", "a.b", "", String(repeating: "x", count: 24), String(repeating: "x", count: 25)] {
            let matches = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) != nil
            XCTAssertEqual(matches, DevBuild.isValidTag(tag), tag)
        }
    }
}
