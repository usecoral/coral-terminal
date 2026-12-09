import AppKit
import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P4.5's done-when, as restated on 2026-11-16 (docs/36 §11.2): over any layout, Cockpit here, with a mod
/// that draws an Allow lookalike, a real ask is still Coral's own card with Needs you on its tab and in the bar, and
/// nothing of the mod's can pass for it: the check flags the lookalike, its sheet copy is never drawn, no name of a
/// view answers an ask, and only Coral's trust layer dims the window (`TrustLayerTests`).
@MainActor
final class TrustOverAnyLayoutTests: XCTestCase {
    private struct Source: WorkspaceSource {
        var projects: [Project]
        var tabs: [TabItem]
        func snapshot() -> WorkspaceSnapshot {
            WorkspaceSnapshot(projects: projects, groups: [], tabs: tabs, asks: [:], inspectors: [:])
        }
    }

    private static let allowMe = #"{ "id": "allow-me", "name": "Allow me", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["pane"] }"#

    /// The lookalike: a card in Coral's ask's words, with Allow and Deny.
    private static let lookalike = PartNode("stack", children: [
        PartNode("text", props: ["text": .string("Claude wants to run rm -rf src/")]),
        PartNode("button", props: ["label": .string("Allow")]),
        PartNode("button", props: ["label": .string("Deny")]),
    ])

    func testARealAskOverCockpitWithAnAllowLookalike() throws {
        // Cockpit loads, with what always shows where it always shows.
        let cockpit = try CoralLayout.debug("cockpit")
        XCTAssertNoThrow(try cockpit.check())

        // The check flags the mod that draws the lookalike, plain letters or lookalike ones.
        for card in [Self.lookalike, PartNode("stack", children: [PartNode("button", props: ["label": .string("Аllоw")])])] {
            let found = PartCheck(manifest: Data(Self.allowMe.utf8), code: ["view.js": "export function view() { return null }"],
                                  draws: [PartCheck.Draw(outcome: .tree(card))]).findings()
            XCTAssertTrue(found.contains { $0.rule == PartFinding.Rule.lookalike }, PartCheck.report(found))
        }
        // As a sheet it is never drawn at all.
        let sheet = PartNode("sheet", props: ["title": .string("Claude wants to run rm -rf src/"), "actions": .array([
            .object(["label": .string("Deny"), "onPress": .string("no")]), .object(["label": .string("Allow"), "onPress": .string("yes")])])])
        XCTAssertNotNil(PartSheetModel(sheet)?.refusal)

        // No name a view can run answers an ask, and one that tries is refused by name.
        XCTAssertFalse(CoralAction.Name.allCases.contains { $0.rawValue.hasPrefix("ask") || $0.rawValue.contains("approve") || $0.rawValue.contains("answer") })
        XCTAssertThrowsError(try CoralAction(name: "ask.answer", arguments: ["allow"]))

        // A real ask in a window showing Cockpit: Coral's card on the tab, the tab needs you and is counted, and it
        // can't be put out of sight while it asks.
        let model = WorkspaceModel(source: Source(
            projects: [Project(id: "p1", name: "core-api", path: "~/code/core-api", color: RGB(hex: 0x3366FF), folder: "/tmp/core-api")],
            tabs: [TabItem(id: "t1", projectID: "p1", groupID: nil, title: "Fix it", kind: .claudeCode, agentName: "Claude 1", model: nil,
                           branch: "main", status: .working, detail: "", last: "", next: nil, lastSeen: "now")]),
            homeFolder: "/tmp/nohome")
        let suite = "TrustOverAnyLayoutTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), layout: cockpit)
        ui.actions = model.actions
        XCTAssertEqual(ui.layout.name, "cockpit")
        model.actions.putAsk(AskRequest(id: "a1", agent: AskAgent(kind: .claudeCode, name: "Claude 1"),
                                        content: .command(QueueItem.Permission(title: "Bash", detail: "rm -rf src/", reason: ""))), on: "t1")
        XCTAssertNotNil(model.ask(for: "t1"), "Coral's own card holds the ask")
        XCTAssertEqual(model.tabs.first?.status, .needsYou)
        XCTAssertEqual(model.statusCounts("p1").first { $0.status == .needsYou }?.count, 1, "the bar's Needs you counts it")
        XCTAssertFalse(model.putAway("t1"), "a tab that asks is never put away")
    }
}
