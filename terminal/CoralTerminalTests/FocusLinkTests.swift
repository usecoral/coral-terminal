import XCTest
@testable import CoralTerminal

final class FocusLinkTests: XCTestCase {
    private let id = UUID(uuidString: "6F1C2A3B-4D5E-4F60-8A7B-9C0D1E2F3A4B")!

    func testReadsTheTabsSession() {
        XCTAssertEqual(FocusLink.session(in: URL(string: "coral-terminal://focus?tab=\(id.uuidString)")!), id)
        XCTAssertEqual(FocusLink.session(in: URL(string: "CORAL-TERMINAL://FOCUS?tab=\(id.uuidString.lowercased())")!), id)
    }

    func testIgnoresAnythingElse() {
        for link in ["coral-terminal://focus", "coral-terminal://focus?tab=nope", "coral-terminal://run?tab=\(id.uuidString)",
                     "https://focus?tab=\(id.uuidString)", "coral-terminal://focus?session=\(id.uuidString)"] {
            XCTAssertNil(FocusLink.session(in: URL(string: link)!), link)
        }
    }
}
