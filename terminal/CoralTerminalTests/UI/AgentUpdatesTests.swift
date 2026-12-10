@testable import CoralTerminal
import CoralKit
import XCTest

/// Agent updates (Figma UP1–UP4): what counts as behind, skipping, how a failed command is read, the button's words
/// and where the button sits in Coral's bar.
@MainActor
final class AgentUpdatesTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AgentUpdatesTests"

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// Codex as an npm global (an update Coral can run) and Claude Code from a folder Coral can't update.
    private func model(latest: [String: String]) -> TerminalAgentUpdates {
        let installed = [
            InstalledAgent(kind: .codex, executable: URL(fileURLWithPath: "/nowhere/lib/node_modules/@openai/codex/bin/codex.js"),
                           version: "0.169.0"),
            InstalledAgent(kind: .claudeCode, executable: URL(fileURLWithPath: "/nowhere/bin/claude"), version: "2.1.326"),
        ]
        let catalog = AgentCatalog(readers: AgentCatalog.Readers(find: { installed }, models: { _ in [:] }))
        let body = latest
        return TerminalAgentUpdates(catalog: catalog, defaults: defaults, fetch: { url in
            let package = url.path.replacingOccurrences(of: "/latest", with: "").dropFirst()
            return body[String(package)].map { Data(#"{"version":"\#($0)"}"#.utf8) }
        })
    }

    private func checked(_ updates: TerminalAgentUpdates) async {
        updates.check(force: true)
        for _ in 0..<200 where updates.items.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func testAnAgentBehindWithAnUpdateCoralCanRunIsListed() async throws {
        try XCTSkipUnless(TerminalSettings.shared.agentUpdates, "Show agent updates is off in this run")
        let updates = model(latest: ["@openai/codex": "0.170.0", "@anthropic-ai/claude-code": "2.1.327"])
        await checked(updates)
        XCTAssertEqual(updates.items.map(\.kind), [.codex], "Claude Code here has no update Coral can run")
        let codex = try XCTUnwrap(updates.items.first)
        XCTAssertEqual(codex.installed, "0.169.0")
        XCTAssertEqual(codex.latest, "0.170.0")
        XCTAssertEqual(codex.command, "npm install -g @openai/codex@latest")
        XCTAssertTrue(updates.showsButton)
    }

    func testSkippingHidesThatVersionOnlyAndIsKept() async throws {
        try XCTSkipUnless(TerminalSettings.shared.agentUpdates, "Show agent updates is off in this run")
        let updates = model(latest: ["@openai/codex": "0.170.0"])
        await checked(updates)
        updates.skip(.codex)
        XCTAssertTrue(updates.items.isEmpty)
        XCTAssertFalse(updates.showsButton)
        XCTAssertEqual(defaults.dictionary(forKey: TerminalAgentUpdates.skippedKey) as? [String: String], ["@openai/codex": "0.170.0"])

        // The next version shows again.
        let later = model(latest: ["@openai/codex": "0.171.0"])
        await checked(later)
        XCTAssertEqual(later.items.map(\.latest), ["0.171.0"])
    }

    func testAnAgentUpToDateIsNotListed() async throws {
        let updates = model(latest: ["@openai/codex": "0.169.0"])
        updates.check(force: true)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(updates.items.isEmpty)
        XCTAssertFalse(updates.showsButton)
    }

    func testRunInTerminalPutsSudoAtThePromptOnlyForAGlobalNpmWithoutRights() {
        let npm = TerminalAgentUpdates.Item(kind: .codex, installed: "0.169.0", latest: "0.170.0",
                                            command: "npm install -g @openai/codex@latest", phase: .failed(.password))
        XCTAssertEqual(TerminalAgentUpdates.terminalCommand(npm).command, "sudo npm install -g @openai/codex@latest")
        XCTAssertFalse(TerminalAgentUpdates.terminalCommand(npm).run, "sudo waits for the person's Return")
        var other = npm
        other.phase = .failed(.other)
        XCTAssertEqual(TerminalAgentUpdates.terminalCommand(other).command, "npm install -g @openai/codex@latest")
        XCTAssertTrue(TerminalAgentUpdates.terminalCommand(other).run)
    }

    func testOfflineLooksDontPushTheNextAskADayAway() async {
        let updates = model(latest: [:])
        updates.check(force: true)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(defaults.object(forKey: TerminalAgentUpdates.latestAtKey))
    }

    func testAFailedCommandSaysPasswordOnlyForPermissionWords() {
        XCTAssertEqual(TerminalAgentUpdates.failure(nil), .other, "a run that timed out")
        XCTAssertEqual(TerminalAgentUpdates.failure(CLIResult(out: "", err: "npm error code EACCES", status: 243)), .password)
        XCTAssertEqual(TerminalAgentUpdates.failure(CLIResult(out: "", err: "sudo: a terminal is required to read the password", status: 1)),
                       .password)
        XCTAssertEqual(TerminalAgentUpdates.failure(CLIResult(out: "", err: "npm error network ETIMEDOUT", status: 1)), .other)
    }

    func testTheButtonSaysWhatItHolds() {
        XCTAssertEqual(UpdatesBarButton.tip(3, failed: false, running: false), "3 agent updates")
        XCTAssertEqual(UpdatesBarButton.tip(1, failed: false, running: false), "1 agent update")
        XCTAssertEqual(UpdatesBarButton.tip(1, failed: true, running: false), "1 agent update didn't finish")
        XCTAssertEqual(UpdatesBarButton.tip(2, failed: false, running: true), "Updating agents")
    }

    func testTheButtonSitsJustBeforeUsageInCoralsBar() {
        XCTAssertEqual(LayoutElement.updates.name, "coral/updates")
        XCTAssertEqual(LayoutElement.updates.slots, [.topbar])
        for layout in CoralLayout.builtIn {
            let trailing = layout.topbar.trailing
            XCTAssertEqual(trailing.firstIndex(of: .updates).map { $0 + 1 }, trailing.firstIndex(of: .usage))
        }
    }

    func testTheSampleRunsUpdateAllOneAtATime() async {
        let updates = SampleUpdates.three.make()
        XCTAssertEqual(updates.pending.count, 3)
        XCTAssertTrue(updates.offersUpdateAll)
        updates.updateAll()
        XCTAssertFalse(updates.offersUpdateAll, "nothing to offer while a run lasts")
        XCTAssertEqual(updates.progress?.total, 3)
        XCTAssertTrue(updates.running)
        XCTAssertEqual(updates.items.filter { $0.phase == .waiting || $0.phase == .updating }.count, 3)
    }
}

@MainActor
final class AgentUpdatesAfterARunTests: XCTestCase {
    /// One row left failed: ↵ and Update all don't rerun it; Run in Terminal is its way.
    func testOneFailedRowLeftOffersNoUpdateAll() {
        let updates = SampleUpdates.failed.make()
        XCTAssertEqual(updates.pending.map(\.kind), [.openCode])
        XCTAssertFalse(updates.offersUpdateAll)
    }
}
