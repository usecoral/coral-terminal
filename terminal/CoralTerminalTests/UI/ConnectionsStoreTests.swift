import XCTest
@testable import CoralTerminal

/// The Connections store: the yes to reading this Mac, when a check starts, and what a new source drops.
@MainActor
final class ConnectionsStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        super.setUp()
        suite = "ConnectionsStoreTests-\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        super.tearDown()
    }

    /// A source that needs the yes and counts its checks.
    private final class FakeSource: ConnectionsSource, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var needsConsent: Bool { true }
        var checks: Int { lock.withLock { count } }

        func check(projectPath: String) async -> [ConnectionItem] {
            lock.withLock { count += 1 }
            return [ConnectionItem(id: "tool:x", kind: .tool, name: "x", source: "", can: "", short: "", flag: nil,
                                   agents: [.codex], foundIn: [])]
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    func testWithoutConsentNothingStarts() {
        let source = FakeSource()
        let store = ConnectionsStore(source: source, defaults: defaults)
        XCTAssertFalse(store.mayCheck)
        store.check("/p")
        XCTAssertEqual(source.checks, 0)
        XCTAssertEqual(store.phase(for: "/p"), .idle)
    }

    func testConsentIsKeptAndTheCheckRunsThenFinishes() async throws {
        let source = FakeSource()
        let store = ConnectionsStore(source: source, defaults: defaults)
        store.consent()
        XCTAssertTrue(defaults.bool(forKey: ConnectionsStore.consentKey))
        XCTAssertTrue(store.mayCheck)
        store.check("/p")
        XCTAssertEqual(store.phase(for: "/p"), .checking)
        try await waitUntil { store.report(for: "/p") != nil }
        XCTAssertEqual(store.report(for: "/p")?.items.count, 1)
        XCTAssertEqual(store.phase(for: "/p"), .idle)
    }

    func testASecondCheckNeedsForce() async throws {
        let source = FakeSource()
        let store = ConnectionsStore(source: source, defaults: defaults)
        store.consent()
        store.check("/p")
        try await waitUntil { store.report(for: "/p") != nil }
        store.check("/p")
        XCTAssertEqual(source.checks, 1)
        store.check("/p", force: true)
        try await waitUntil { source.checks == 2 && store.phase(for: "/p") == .idle }
        XCTAssertEqual(source.checks, 2)
    }

    func testSampleSourceNeedsNoConsent() {
        let store = ConnectionsStore(source: SampleConnections(), defaults: defaults)
        XCTAssertTrue(store.mayCheck)
    }

    func testSetSourceDropsReports() async throws {
        let store = ConnectionsStore(source: FakeSource(), defaults: defaults)
        store.consent()
        store.check("/p")
        try await waitUntil { store.report(for: "/p") != nil }
        XCTAssertNotNil(store.report(for: "/p"))
        store.setSource(FakeSource())
        XCTAssertNil(store.report(for: "/p"))
        XCTAssertEqual(store.phase(for: "/p"), .idle)
    }

    func testExpandTurnsTildeIntoTheHomeFolder() {
        XCTAssertEqual(ConnectionsStore.expand("~/x"), NSHomeDirectory() + "/x")
        XCTAssertEqual(ConnectionsStore.expand("~"), NSHomeDirectory())
        XCTAssertEqual(ConnectionsStore.expand("/abs"), "/abs")
    }
}
