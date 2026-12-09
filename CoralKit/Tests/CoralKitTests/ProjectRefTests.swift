import Foundation
import XCTest
@testable import CoralKit

final class ProjectRefTests: XCTestCase {
    let hawkins = ProjectRef(id: "/Users/u/code/hawkins", name: "hawkins", path: "~/code/hawkins")

    func testTintIndexIsStableAndInRange() {
        XCTAssertEqual(hawkins.tintIndex, 2)
        XCTAssertEqual(hawkins.tintIndex, ProjectRef(id: hawkins.id, name: "other", path: "").tintIndex)
        XCTAssertTrue((0..<ProjectRef.tintCount).contains(hawkins.tintIndex))
        for id in ["/", "/a", "/Users/u", "label:dev-box · shop/web", ""] {
            XCTAssertTrue((0..<8).contains(ProjectRef(id: id, name: "", path: "").tintIndex))
        }
    }

    func testInitial() {
        XCTAssertEqual(hawkins.initial, "H")
        XCTAssertEqual(ProjectRef(id: "/Users/u", name: "~", path: "~").initial, "~")
        XCTAssertEqual(ProjectRef(id: "/x", name: "", path: "").initial, "?")
    }

    func testLabelOfFolder() {
        XCTAssertEqual(hawkins.label(of: "/Users/u/code/hawkins"), "hawkins")
        XCTAssertEqual(hawkins.label(of: "/Users/u/code/hawkins/web"), "/web")
        XCTAssertEqual(hawkins.label(of: "/Users/u/code/hawkins-old"), "hawkins-old")
        XCTAssertEqual(hawkins.label(of: "/opt/other/api"), "api")
    }

    func testFallback() {
        let ref = ProjectRef.fallback(label: "dev-box · shop/web")
        XCTAssertEqual(ref.id, "label:dev-box · shop/web")
        XCTAssertEqual(ref.name, "dev-box · shop/web")
        XCTAssertEqual(ref.path, "")
        XCTAssertEqual(ProjectRef.fallback(label: "").name, "Other")
    }

    func testAgentSummaryWithoutProjectDecodesNil() throws {
        let json = #"{"id":"a1","task":"t","folder":"shop/web"}"#
        let summary = try Wire.decoder().decode(AgentSummary.self, from: Data(json.utf8))
        XCTAssertNil(summary.project)
    }

    func testAgentSummaryProjectRoundTrips() throws {
        let summary = AgentSummary(id: "a1", folder: "hawkins/web", startedAt: t0, lastActivityAt: t0, project: hawkins)
        let back = try Wire.decoder().decode(AgentSummary.self, from: try Wire.encoder().encode(summary))
        XCTAssertEqual(back.project, hawkins)
        XCTAssertEqual(back, summary)
    }

    func testStartFolderWithoutProjectDecodesNil() throws {
        let json = #"{"path":"/Users/u/api","label":"api","pinned":false}"#
        XCTAssertNil(try Wire.decoder().decode(StartFolder.self, from: Data(json.utf8)).project)
    }

    func testStartFolderProjectRoundTrips() throws {
        let folder = StartFolder(path: "/Users/u/code/hawkins/web", label: "hawkins/web", pinned: true, project: hawkins)
        let back = try Wire.decoder().decode(StartFolder.self, from: try Wire.encoder().encode(folder))
        XCTAssertEqual(back.project, hawkins)
        XCTAssertEqual(back, folder)
    }
}
