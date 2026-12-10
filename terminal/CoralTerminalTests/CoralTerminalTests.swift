@testable import CoralTerminal
import XCTest

final class CoralTerminalTests: XCTestCase {
    func testProtocolVersion() {
        XCTAssertEqual(TerminalKit.protocolVersion, 16)
    }

    func testAppBundleIdentifier() {
        // A tagged dev build (T0.11) carries its own.
        XCTAssertEqual(Bundle.main.bundleIdentifier, DevBuild.appID(tag: AgentGuard.devTag))
    }
}
