import XCTest
@testable import CoralTerminal

private struct OneProject: WorkspaceSource {
    var tabs: [TabItem]
    func snapshot() -> WorkspaceSnapshot {
        WorkspaceSnapshot(projects: [Project(id: "p", name: "p", path: "/p", color: RGB(hex: 0xFF6F61))], groups: [],
                          tabs: tabs, asks: [:], inspectors: [:])
    }
}

/// Plan F.1: the data interface reads the workspace as plain, versioned data and reports every change in order.
@MainActor
final class CoralDataTests: XCTestCase {
    private func sample() -> WorkspaceModel { WorkspaceModel(source: SampleWorkspace()) }

    func testSnapshotMirrorsTheWorkspace() {
        let model = sample()
        let data = CoralData(reader: model)
        let snap = data.snapshot()
        XCTAssertEqual(snap.version, CoralDataVersion.current)
        XCTAssertEqual(snap.projects.map(\.id), model.projects.map(\.id))
        XCTAssertEqual(snap.projects.filter(\.current).map(\.id), [model.selectedProjectID])
        XCTAssertEqual(Set(snap.tabs.map(\.id)), Set(model.tabs.map(\.id)))
        XCTAssertEqual(snap.agents.count, model.tabs.filter(\.isAgent).count)
        XCTAssertEqual(Set(snap.asks.map(\.tab)), Set(model.asks.keys))
    }

    func testAsksCarryNoContent() throws {
        let data = CoralData(reader: sample())
        let json = try JSONEncoder().encode(data.snapshot().asks)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        for ask in object { XCTAssertEqual(Set(ask.keys), ["tab", "kind"]) }
    }

    func testEncodesAsJSON() throws {
        let data = CoralData(reader: sample())
        let snap = data.snapshot()
        let back = try JSONDecoder().decode(CoralDataSnapshot.self, from: JSONEncoder().encode(snap))
        XCTAssertEqual(back, snap)
    }

    func testChangesComeInOrderWithRisingSequence() throws {
        let model = sample()
        let data = CoralData(reader: model)
        var changes: [CoralDataChange] = []
        let token = data.subscribe([.agents]) { changes.append($0) }
        let agent = try XCTUnwrap(model.tabs.first { $0.isAgent && $0.status != .done })

        model.setStatus(.done, of: agent.id)
        data.refresh()
        model.setStatus(.working, of: agent.id)
        data.refresh()

        XCTAssertEqual(changes.map(\.resource), [.agents, .agents])
        XCTAssertEqual(changes.map(\.seq), changes.map(\.seq).sorted())
        XCTAssertEqual(Set(changes.map(\.seq)).count, 2)
        XCTAssertEqual(changes.last?.snapshot.agents.first { $0.tab == agent.id }?.state, "run")
        token.cancel()
    }

    func testObservationDeliversWithoutPolling() async throws {
        let model = sample()
        let data = CoralData(reader: model)
        let delivered = expectation(description: "a change arrives on its own")
        let agent = try XCTUnwrap(model.tabs.first { $0.isAgent && $0.status != .done })
        let token = data.subscribe([.agents]) { change in
            if change.snapshot.agents.first(where: { $0.tab == agent.id })?.state == "done" { delivered.fulfill() }
        }
        model.setStatus(.done, of: agent.id)
        await fulfillment(of: [delivered], timeout: 2)
        token.cancel()
    }

    func testUnsubscribedResourcesStayQuiet() throws {
        let model = sample()
        let data = CoralData(reader: model)
        var got: [CoralResource] = []
        let token = data.subscribe([.projects]) { got.append($0.resource) }
        let agent = try XCTUnwrap(model.tabs.first { $0.isAgent && $0.status != .done })
        model.setStatus(.done, of: agent.id)
        data.refresh()
        XCTAssertTrue(got.isEmpty)
        token.cancel()
    }

    func testFaceNamesAreTheAgentFacesOwn() {
        XCTAssertEqual(CoralData.faceState(.needsYou).rawValue, "ask")
        XCTAssertEqual(CoralData.faceState(.working).rawValue, "run")
        XCTAssertEqual(CoralData.faceAgent(.claudeCode).rawValue, "cc")
        XCTAssertEqual(CoralData.faceAgent(.codex).rawValue, "cx")
    }

    func testMoreAccessIsNetOnlyWhenItAsksForTheNetwork() {
        let write = AskContent.moreAccess(MoreAccessAsk(rows: [.init(label: "Write", value: "/w")], reason: "r"))
        let net = AskContent.moreAccess(MoreAccessAsk(rows: [.init(label: "Network", value: "x.dev")], reason: "r"))
        XCTAssertEqual(CoralData.askKind(write).rawValue, "perm")
        XCTAssertEqual(CoralData.askKind(net).rawValue, "net")
    }

    func testSwitchingProjectsChangesNoServer() throws {
        let model = sample()
        let data = CoralData(reader: model)
        var servers = 0
        let token = data.subscribe([.servers]) { _ in servers += 1 }
        let other = try XCTUnwrap(model.projects.first { $0.id != model.selectedProjectID })
        model.selectProject(other.id)
        data.refresh()
        XCTAssertEqual(servers, 0)
        token.cancel()
    }

    func testMovingATabChangesTabsNotAgents() throws {
        let model = sample()
        let data = CoralData(reader: model)
        var got: [CoralResource] = []
        let token = data.subscribe([.tabs, .agents]) { got.append($0.resource) }
        let tab = try XCTUnwrap(model.tabs.first { $0.isAgent && $0.groupID != nil && $0.projectID == model.selectedProjectID })
        let other = try XCTUnwrap(model.groups.first { $0.projectID == tab.projectID && $0.id != tab.groupID })
        _ = model.moveTab(tab.id, toGroup: other.id)
        data.refresh()
        XCTAssertTrue(got.contains(.tabs))
        XCTAssertFalse(got.contains(.agents))
        token.cancel()
    }

    func testATabInAMissingGroupStillCounts() {
        let tab = TabItem(id: "t", projectID: "p", groupID: "gone", title: "t", kind: .claudeCode, agentName: "Claude 1",
                          model: nil, branch: "", status: .working, detail: "", last: "", lastSeen: "")
        let data = CoralData(reader: WorkspaceModel(source: OneProject(tabs: [tab])))
        let snap = data.snapshot()
        XCTAssertEqual(snap.tabs.map(\.id), ["t"])
        XCTAssertNil(snap.tabs.first?.group)
        XCTAssertEqual(snap.agents.map(\.tab), ["t"])
    }

    func testAReleasedSubscriptionIsNotCalledAgain() throws {
        let model = sample()
        let data = CoralData(reader: model)
        var calls = 0
        var token: CoralDataSubscription? = data.subscribe([.agents]) { _ in calls += 1 }
        XCTAssertNotNil(token)
        token = nil
        let agent = try XCTUnwrap(model.tabs.first { $0.isAgent && $0.status != .done })
        model.setStatus(.done, of: agent.id)
        data.refresh()
        XCTAssertEqual(calls, 0)
    }
}
