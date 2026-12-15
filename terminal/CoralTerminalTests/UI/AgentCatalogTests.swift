import XCTest
@testable import CoralTerminal

/// The catalog with fake readers: what a refresh fills in, when it is skipped, and what a failed read keeps.
@MainActor
final class AgentCatalogTests: XCTestCase {
    /// What the fake readers answer, changed between refreshes. Counts each call.
    private final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var _agents: [InstalledAgent] = []
        private var _lists: [AgentKind: ModelList] = [:]
        private var _finds = 0
        /// Seconds each find waits, in call order; later calls don't wait.
        private var _delays: [Double] = []

        var agents: [InstalledAgent] {
            get { lock.withLock { _agents } }
            set { lock.withLock { _agents = newValue } }
        }
        var lists: [AgentKind: ModelList] {
            get { lock.withLock { _lists } }
            set { lock.withLock { _lists = newValue } }
        }
        var delays: [Double] {
            get { lock.withLock { _delays } }
            set { lock.withLock { _delays = newValue } }
        }
        var finds: Int { lock.withLock { _finds } }

        func find() -> (agents: [InstalledAgent], delay: Double) {
            lock.withLock {
                let delay = _finds < _delays.count ? _delays[_finds] : 0
                _finds += 1
                return (_agents, delay)
            }
        }

        var readers: AgentCatalog.Readers {
            AgentCatalog.Readers(
                find: { [self] in
                    let (agents, delay) = find()
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    return agents
                },
                models: { [self] installed in
                    let kinds = Set(installed.map(\.kind))
                    return lists.filter { kinds.contains($0.key) }
                })
        }
    }

    private func agent(_ kind: AgentKind, _ version: String? = "1.0") -> InstalledAgent {
        InstalledAgent(kind: kind, executable: URL(fileURLWithPath: "/fake/\(InstalledAgents.executableName(kind))"),
                       version: version)
    }

    private func list(_ kind: AgentKind, _ ids: [String]) -> ModelList {
        ModelList(kind: kind, defaultName: nil, options: ids.map { ModelOption(id: $0, name: $0) })
    }

    private func waitUntil(_ condition: () -> Bool, timeout: Double = 2) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testRefreshFillsInstalledInMenuOrderAndModels() async {
        let fake = Fake()
        fake.agents = [agent(.copilot), agent(.claudeCode, "2.1.311"), agent(.shell), agent(.codex)]
        fake.lists = [.claudeCode: list(.claudeCode, ["opus"]), .openCode: list(.openCode, ["a/b"])]
        let catalog = AgentCatalog(readers: fake.readers)
        XCTAssertFalse(catalog.hasLoaded)
        XCTAssertEqual(catalog.missing, InstalledAgents.kinds)
        await catalog.refreshNow()
        XCTAssertTrue(catalog.hasLoaded)
        XCTAssertEqual(catalog.installed.map(\.kind), [.claudeCode, .codex, .copilot])
        XCTAssertEqual(catalog.installed(.claudeCode)?.version, "2.1.311")
        XCTAssertNil(catalog.installed(.openCode))
        XCTAssertEqual(catalog.missing, [.openCode, .antigravity, .pi])
        XCTAssertEqual(catalog.models, [.claudeCode: list(.claudeCode, ["opus"])])
    }

    func testRefreshWithinTenMinutesIsSkippedUnlessForced() async {
        let fake = Fake()
        fake.agents = [agent(.claudeCode)]
        let catalog = AgentCatalog(readers: fake.readers)
        catalog.refresh()
        await waitUntil { catalog.hasLoaded }
        XCTAssertEqual(fake.finds, 1)
        fake.agents = [agent(.claudeCode), agent(.codex)]
        catalog.refresh()
        // lint: allow sleep-then-assert: proves no second find ran, which only waiting can show
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fake.finds, 1)
        XCTAssertEqual(catalog.installed.map(\.kind), [.claudeCode])
        catalog.refresh(force: true)
        await waitUntil { catalog.installed.count == 2 }
        XCTAssertEqual(fake.finds, 2)
        XCTAssertEqual(catalog.missing, [.openCode, .copilot, .antigravity, .pi])
        await catalog.refreshNow()
        XCTAssertEqual(fake.finds, 3)
    }

    func testFailedModelReadKeepsThePreviousList() async {
        let fake = Fake()
        fake.agents = [agent(.claudeCode), agent(.codex)]
        fake.lists = [.claudeCode: list(.claudeCode, ["opus"]), .codex: list(.codex, ["gpt-6"])]
        let catalog = AgentCatalog(readers: fake.readers)
        await catalog.refreshNow()
        // Claude's probe fails this time; Codex's list changes.
        fake.lists = [.codex: list(.codex, ["gpt-6-mini"])]
        await catalog.refreshNow()
        XCTAssertEqual(catalog.models[.claudeCode], list(.claudeCode, ["opus"]))
        XCTAssertEqual(catalog.models[.codex], list(.codex, ["gpt-6-mini"]))
        // An agent that is gone takes its list with it.
        fake.agents = [agent(.codex)]
        await catalog.refreshNow()
        XCTAssertNil(catalog.models[.claudeCode])
        XCTAssertEqual(catalog.missing, [.claudeCode, .openCode, .copilot, .antigravity, .pi])
    }

    func testNewerRefreshWins() async {
        let fake = Fake()
        fake.delays = [0.4, 0]
        fake.agents = [agent(.claudeCode)]
        let catalog = AgentCatalog(readers: fake.readers)
        catalog.refresh(force: true)
        await waitUntil { fake.finds == 1 }
        fake.agents = [agent(.codex)]
        await catalog.refreshNow()
        XCTAssertEqual(catalog.installed.map(\.kind), [.codex])
        // The slow first refresh ends later and is dropped.
        // lint: allow sleep-then-assert: proves the slow first refresh is dropped, which only waiting can show
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(catalog.installed.map(\.kind), [.codex])
    }

    func testSample() async {
        let catalog = AgentCatalog(readers: .sample)
        await catalog.refreshNow()
        XCTAssertEqual(catalog.installed.map(\.kind), [.claudeCode, .codex, .openCode])
        XCTAssertEqual(catalog.installed.map(\.version), ["2.1.311", "0.162.0", "1.2.4"])
        XCTAssertEqual(catalog.installed(.claudeCode)?.executable.path, "/Users/x/.local/bin/claude")
        XCTAssertEqual(catalog.missing, [.copilot, .antigravity, .pi])
        XCTAssertEqual(catalog.models[.claudeCode]?.defaultName, "Opus")
        XCTAssertEqual(catalog.models[.claudeCode]?.options.map(\.id), ["opus", "sonnet", "haiku"])
        XCTAssertEqual(catalog.models[.codex]?.options.count, 2)
        XCTAssertEqual(catalog.models[.openCode]?.options.count, 2)
        XCTAssertNil(catalog.models[.copilot])
    }
}
