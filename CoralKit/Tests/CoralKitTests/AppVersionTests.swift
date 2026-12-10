@testable import CoralKit
import XCTest

final class AppVersionTests: XCTestCase {
    func testParsing() {
        XCTAssertEqual(AppVersion("0.1.2")?.parts, [0, 1, 2])
        XCTAssertEqual(AppVersion(" 1.0 ")?.description, "1.0")
        for bad in ["", "1..2", "1.2-beta", "v1.2", "1.2.3.4.5", "-1.0", "١.٢"] { XCTAssertNil(AppVersion(bad), bad) }
    }

    func testOrdering() throws {
        let v = { (s: String) in AppVersion(s)! }
        XCTAssertLessThan(v("0.1.9"), v("0.1.10"))
        XCTAssertLessThan(v("0.1"), v("0.1.1"))
        XCTAssertEqual(v("0.2"), v("0.2.0"))
        XCTAssertEqual(Set([v("0.2"), v("0.2.0")]).count, 1)
        XCTAssertGreaterThan(v("1.0"), v("0.99.99"))
    }

    func testLaunchVersion() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "AppVersionTests-\(UUID())"))
        let v = { (s: String) in AppVersion(s)! }
        XCTAssertEqual(LaunchVersion.record(v("0.1.1"), in: d), .firstRun)
        XCTAssertEqual(LaunchVersion.record(v("0.1.1"), in: d), .same)
        XCTAssertEqual(LaunchVersion.record(v("0.1.2"), in: d), .updated(from: v("0.1.1"), to: v("0.1.2")))
        XCTAssertEqual(LaunchVersion.record(v("0.1.0"), in: d), .older)
        XCTAssertEqual(d.string(forKey: "lastLaunchedVersion"), "0.1.0")
    }

    func testSnapshotVersions() throws {
        let old = try Wire.decoder().decode(Snapshot.self, from: Data(#"{"macName":"Studio"}"#.utf8))
        XCTAssertNil(old.macVersion)
        XCTAssertNil(old.minPhoneVersion)
        let s = Snapshot(macName: "Studio", macVersion: "0.1.2", minPhoneVersion: "0.1.1")
        let back = try Wire.decoder().decode(Snapshot.self, from: Wire.encoder().encode(s))
        XCTAssertEqual(back, s)
    }
}
