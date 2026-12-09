import XCTest
@testable import CoralTerminal

/// A secret's pages (I2, Figma C2d to C2g) and the Connections list's secrets: columns, tags, the legend, the
/// login map, the removed state, the sample source, and the "Terminal" wording.
@MainActor
final class SecretPagesTests: XCTestCase {
    private typealias Model = PermissionsPageModel

    private func tab(_ id: String, _ kind: AgentKind, name: String, title: String = "Task") -> TabItem {
        TabItem(id: id, projectID: "p", groupID: nil, title: title, kind: kind, agentName: name,
                model: nil, branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "")
    }

    /// Figma C2d's tabs.
    private var tabs: [TabItem] {
        [tab("c1", .claudeCode, name: "Claude 1", title: "Search p95"),
         tab("bench", .shell, name: "Terminal", title: "bench --watch"),
         tab("x4", .codex, name: "Codex 4", title: "Bump SDK")]
    }

    private func secret(_ name: String = "GEMINI_API_KEY", removed: Bool = false) -> ConnectionItem {
        ConnectionItem(id: "secret:\(name)", kind: .secret, name: name, source: "set in your terminal settings",
                       can: "", short: "", flag: removed ? nil : .secret,
                       agents: removed ? [] : ConnectionItem.everyAgent.union([.shell]), foundIn: ["~/.zshrc"],
                       removed: removed)
    }

    private func removedSecret(_ name: String, at date: Date) -> RemovedSecret {
        RemovedSecret(id: UUID().uuidString, name: name, display: "~/.zshrc", realPath: "/h/.zshrc", lineIndex: 3,
                      removedAt: date)
    }

    // MARK: Columns and tags

    func testASecretHasEveryAgentAndTerminalThenNewAgents() {
        let columns = Model.columns(item: secret(), tabs: tabs)
        XCTAssertEqual(columns.map(\.id), ["c1", "bench", "x4", Model.newAgentsID])
        XCTAssertEqual(columns.map(\.subtitle), ["Search p95", "Terminal", "Bump SDK", "the default"])
        XCTAssertFalse(Model.mainEnabled(columns[1]), "a terminal's switch is dimmed and takes no clicks")
        XCTAssertTrue(Model.mainEnabled(columns[0]))
        // A removed secret still shows who had it.
        XCTAssertEqual(Model.columns(item: secret(removed: true), tabs: tabs).map(\.id), columns.map(\.id))
    }

    func testTheSwitchIsTheSecretPartialForAgentsNoneForTerminals() {
        let item = secret()
        let columns = Model.columns(item: item, tabs: tabs)
        XCTAssertEqual(Model.mainTarget(item), .secret("GEMINI_API_KEY"))
        XCTAssertEqual(Model.strength(item, column: columns[0]), .partial)
        XCTAssertEqual(Model.strength(item, column: columns[1]), PermissionStrength.none)
        XCTAssertNil(Model.strength(item, column: columns[3]))
    }

    func testSwitchesWriteTheSecretAndTagNextStartWhenTurnedBackOn() {
        let store = PermissionsStore(fileURL: nil, guard: nil)
        store.adoptForSample(id: "c1", kind: .claudeCode, project: "/p", servers: [])
        let target = PermissionTarget.secret("GEMINI_API_KEY")
        XCTAssertEqual(store.enforcement(target, agent: "c1", project: "/p"), .live(.partial))
        store.set(target, on: false, column: .agent("c1"), project: "/p", kind: .claudeCode)
        XCTAssertFalse(store.rules(.agent("c1"), project: "/p").isSecretOn("GEMINI_API_KEY"))
        XCTAssertEqual(store.enforcement(target, agent: "c1", project: "/p"), .live(.partial))
        // Started without it: it comes back only with the next start.
        store.adoptForSample(id: "c1", kind: .claudeCode, project: "/p", servers: [])
        store.set(target, on: true, column: .agent("c1"), project: "/p", kind: .claudeCode)
        XCTAssertEqual(store.enforcement(target, agent: "c1", project: "/p"), .nextStart)
        XCTAssertEqual(store.enforcement(target, agent: "bench", project: "/p", kind: .shell), PermissionsStore.Enforcement.none)
    }

    func testSampleNewAgentsCantSeeGemini() {
        let store = PermissionsStore(fileURL: nil, guard: nil)
        SamplePermissions.seed(store, project: "/p", tabs: tabs)
        XCTAssertFalse(store.rules(.newAgents, project: "/p").isSecretOn("GEMINI_API_KEY"))
        XCTAssertTrue(store.rules(.agent("c1"), project: "/p").isSecretOn("GEMINI_API_KEY"))
        XCTAssertTrue(store.rules(.agent("x4"), project: "/p").isSecretOn("GEMINI_API_KEY"))
    }

    // MARK: Legend

    func testLegendSaysWhatPartialAndNoneMeanForASecret() {
        let item = secret()
        let lines = Model.legend(item, columns: Model.columns(item: item, tabs: tabs), waiting: [])
        XCTAssertEqual(lines, [
            LegendLine(tag: .strength(.partial),
                       text: "Claude 1 and Codex 4: Coral starts them without it, but their own terminal can load it again."),
            LegendLine(tag: .strength(PermissionStrength.none), text: "bench: a plain terminal loads it itself."),
        ])
        let one = Model.legend(item, columns: Model.columns(item: item, tabs: [tabs[0]]), waiting: [])
        XCTAssertEqual(one.first?.text, "Claude 1: Coral starts this agent without it, but its own terminal can load it again.")
    }

    func testLegendAddsNextStartForASecret() {
        let item = secret()
        let lines = Model.legend(item, columns: Model.columns(item: item, tabs: tabs), waiting: ["x4"])
        XCTAssertEqual(lines.last, LegendLine(tag: .nextStart, text: "Codex 4: it started with this off, so turning it back on applies when Coral starts it again."))
    }

    // MARK: Words

    func testLoginMap() {
        XCTAssertEqual(ConnectionWords.secretLogins("GEMINI_API_KEY"), ["OpenCode"])
        XCTAssertEqual(ConnectionWords.secretLogins("GOOGLE_GENERATIVE_AI_API_KEY"), ["OpenCode"])
        XCTAssertEqual(ConnectionWords.secretLogins("OPENAI_API_KEY"), ["Codex", "OpenCode"])
        XCTAssertEqual(ConnectionWords.secretLogins("ANTHROPIC_API_KEY"), ["Claude Code", "OpenCode"])
        XCTAssertEqual(ConnectionWords.secretLogins("GH_TOKEN"), ["gh", "Copilot"])
        XCTAssertEqual(ConnectionWords.secretLogins("GITHUB_TOKEN"), ["gh", "Copilot"])
        XCTAssertEqual(ConnectionWords.secretLogins("STRIPE_SECRET_KEY"), [])
    }

    func testSubtitleNamesWhoLogsInWithItOrThatItWasRemoved() {
        XCTAssertEqual(Model.subtitle(secret(), rowCount: nil),
                       "Secret in your terminal settings · OpenCode can log in with it")
        XCTAssertEqual(Model.secretSubtitle(secret("OPENAI_API_KEY")),
                       "Secret in your terminal settings · Codex and OpenCode can log in with it")
        XCTAssertEqual(Model.secretSubtitle(secret("STRIPE_SECRET_KEY")), "Secret in your terminal settings")
        XCTAssertEqual(Model.secretSubtitle(secret(removed: true)), "Secret in your terminal settings · removed")
    }

    func testRemoveLineSaysWhoStopsWorking() {
        XCTAssertEqual(Model.removeLine("GEMINI_API_KEY"),
                       "OpenCode logs in with it and stops working until you log it in another way. Coral keeps a copy for 7 days, so you can put it back.")
        XCTAssertEqual(Model.removeLine("GH_TOKEN"),
                       "gh and Copilot log in with it and stop working until you log it in another way. Coral keeps a copy for 7 days, so you can put it back.")
        XCTAssertEqual(Model.removeLine("STRIPE_SECRET_KEY"), "Coral keeps a copy for 7 days, so you can put it back.")
        XCTAssertEqual(Model.replaceLine, "Coral writes the new value into your terminal settings and keeps a copy of the old file for 7 days. Agents and terminals get it when they start again.")
        XCTAssertEqual(Model.removedBanner, "Removed from your terminal settings. New agents and terminals start without it.")
    }

    func testTerminalWording() {
        XCTAssertEqual(AgentKind.shell.displayName, "Terminal")
        XCTAssertEqual(ConnectionItem.Kind.secret.sectionTitle, "Secrets in your terminal")
        XCTAssertEqual(ConnectionWords.whoCanUse(secret(), tabs: []), "Every agent and terminal")
        XCTAssertEqual(ConnectionsReader.secrets([("GEMINI_API_KEY", "~/.zshrc")]).first?.source,
                       "set in your terminal settings")
        XCTAssertEqual(ConnectionsReader.secrets([("GEMINI_API_KEY", "~/.zshrc")]).first?.foundIn, ["~/.zshrc"])
        let shells = WorkspaceModel(source: SampleWorkspace(busy: true)).tabs.filter { $0.kind == .shell }
        XCTAssertFalse(shells.isEmpty)
        XCTAssertTrue(shells.allSatisfy { $0.agentName == "Terminal" })
        // Main copy never names the shell; the path shows only in small print.
        for item in SampleConnections.items where item.kind == .secret {
            XCTAssertFalse(item.source.contains("zsh"), item.name)
            XCTAssertFalse(item.can.lowercased().contains("shell"), item.name)
        }
    }

    // MARK: Removed (C1, C2g)

    func testARemovedSecretShowsInTheListWithoutItsPill() {
        let checked = Date(timeIntervalSince1970: 1000)
        let stripe = secret("STRIPE_SECRET_KEY")
        let items = ConnectionWords.withRemoved([stripe], removed: [removedSecret("GEMINI_API_KEY", at: checked)],
                                                readAt: checked.addingTimeInterval(60))
        XCTAssertEqual(items.map(\.id), ["secret:GEMINI_API_KEY", "secret:STRIPE_SECRET_KEY"])
        let gemini = items[0]
        XCTAssertTrue(gemini.removed)
        XCTAssertNil(gemini.flag)
        XCTAssertEqual(gemini.source, "removed from your terminal settings")
        XCTAssertEqual(gemini.foundIn, ["~/.zshrc"])
        XCTAssertEqual(ConnectionWords.whoCanUse(gemini, tabs: tabs), "No new agent or terminal")
    }

    func testARemovalAfterTheCheckWinsAndOneSetAgainAfterItStaysSet() {
        let checked = Date(timeIntervalSince1970: 1000)
        let found = [secret()]
        let after = ConnectionWords.withRemoved(found, removed: [removedSecret("GEMINI_API_KEY", at: checked.addingTimeInterval(5))],
                                                readAt: checked)
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(after[0].removed)
        let before = ConnectionWords.withRemoved(found, removed: [removedSecret("GEMINI_API_KEY", at: checked.addingTimeInterval(-5))],
                                                 readAt: checked)
        XCTAssertEqual(before, found)
        // Removed twice: one row.
        let twice = ConnectionWords.withRemoved([], removed: [removedSecret("A_KEY", at: checked), removedSecret("A_KEY", at: checked.addingTimeInterval(1))],
                                                readAt: checked)
        XCTAssertEqual(twice.count, 1)
    }

    // MARK: Sample source

    func testSampleSourceReplacesRemovesAndPutsBackInMemory() throws {
        let source = SampleShellSecrets()
        guard case .editable(let line) = source.locate("GEMINI_API_KEY") else { return XCTFail("editable") }
        XCTAssertEqual(line.display, "~/.zshrc")
        XCTAssertEqual(source.locate("DATABASE_URL"),
                       .notEditable(reason: "It's set on more than one line. Change it in ~/.zshrc yourself."))
        XCTAssertEqual(source.locate("NOT_THERE_KEY"), .missing)

        XCTAssertThrowsError(try source.replace(line, with: "")) { XCTAssertEqual($0 as? ShellSecretsError, .invalidValue) }
        XCTAssertThrowsError(try source.replace(line, with: "a\nb")) { XCTAssertEqual($0 as? ShellSecretsError, .invalidValue) }
        try source.replace(line, with: "new-value")
        // The line found before the change no longer matches, as a changed file wouldn't.
        XCTAssertThrowsError(try source.remove(line)) { XCTAssertEqual($0 as? ShellSecretsError, .changedSinceRead) }

        guard case .editable(let fresh) = source.locate("GEMINI_API_KEY") else { return XCTFail("editable") }
        let removed = try source.remove(fresh)
        XCTAssertEqual(source.locate("GEMINI_API_KEY"), .missing)
        XCTAssertEqual(source.removed().map(\.name), ["GEMINI_API_KEY"])
        XCTAssertEqual(removed.display, "~/.zshrc")
        try source.putBack(removed)
        XCTAssertEqual(source.removed(), [])
        guard case .editable = source.locate("GEMINI_API_KEY") else { return XCTFail("back") }
        XCTAssertThrowsError(try source.putBack(removed)) { XCTAssertEqual($0 as? ShellSecretsError, .changedSinceRead) }
    }

    func testSampleForgetDropsTheCopy() throws {
        let source = SampleShellSecrets()
        guard case .editable(let line) = source.locate("STRIPE_SECRET_KEY") else { return XCTFail("editable") }
        let removed = try source.remove(line)
        source.forget(removed)
        XCTAssertEqual(source.removed(), [])
        XCTAssertThrowsError(try source.putBack(removed)) { XCTAssertEqual($0 as? ShellSecretsError, .changedSinceRead) }
    }

    func testCenterSeesChangesThroughTheSampleSource() async throws {
        let center = ShellSecretsCenter(source: SampleShellSecrets())
        XCTAssertNil(center.state("GEMINI_API_KEY"))
        await center.refresh("GEMINI_API_KEY")
        guard case .editable(let line) = center.state("GEMINI_API_KEY") else { return XCTFail("editable") }
        try await center.remove(line)
        XCTAssertEqual(center.state("GEMINI_API_KEY"), .missing)
        let record = try XCTUnwrap(center.removed("GEMINI_API_KEY"))
        try await center.putBack(record)
        XCTAssertNil(center.removed("GEMINI_API_KEY"))
        guard case .editable = center.state("GEMINI_API_KEY") else { return XCTFail("back") }
        XCTAssertTrue(ShellSecretsCenter.center(sample: true) === ShellSecretsCenter.sample)
        XCTAssertTrue(ShellSecretsCenter.sample.source is SampleShellSecrets)
    }

    /// Looks a secret up and lists the removed ones, saying whether that ran on the main thread.
    private final class Probe: ShellSecretsSource, @unchecked Sendable {
        private let lock = NSLock()
        private var threads: [Bool] = []
        var onMain: [Bool] { lock.withLock { threads } }

        private func note() { lock.withLock { threads.append(pthread_main_np() != 0) } }
        func locate(_ name: String) -> ShellSecretState { note(); return .missing }
        func replace(_ line: ShellSecretLine, with value: String) throws { note() }
        func remove(_ line: ShellSecretLine) throws -> RemovedSecret {
            note()
            return RemovedSecret(id: UUID().uuidString, name: line.name, display: line.display,
                                 realPath: line.realFile.path, lineIndex: line.index, removedAt: Date())
        }
        func removed() -> [RemovedSecret] { note(); return [] }
        func putBack(_ removed: RemovedSecret) throws { note() }
        func forget(_ removed: RemovedSecret) { note() }
    }

    func testTheCenterDoesItsFileWorkOffTheMainThread() async throws {
        let probe = Probe()
        let center = ShellSecretsCenter(source: probe)
        await center.refresh("GEMINI_API_KEY")
        let file = URL(fileURLWithPath: "/tmp/x")
        let line = ShellSecretLine(name: "GEMINI_API_KEY", file: file, realFile: file, display: "x", index: 0,
                                   syntax: .sh, fileHash: "")
        try await center.replace(line, with: "v")
        let removed = try await center.remove(line)
        try await center.putBack(removed)
        await center.forget(removed)
        XCTAssertGreaterThanOrEqual(probe.onMain.count, 10)
        XCTAssertFalse(probe.onMain.contains(true), "\(probe.onMain)")
        XCTAssertEqual(center.state("GEMINI_API_KEY"), .missing, "published on the main actor")
    }

    func testSampleConnectionsHaveGemini() {
        let gemini = SampleConnections.items.first { $0.id == "secret:GEMINI_API_KEY" }
        XCTAssertEqual(gemini?.flag, .secret)
        XCTAssertEqual(gemini?.source, "set in your terminal settings")
    }
}
