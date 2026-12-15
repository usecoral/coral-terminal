import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// A window's start side as `ModAgentStarts` sees it: what it would start, and the composer it would show. Nothing opens
/// a terminal or runs an agent: a start adds a tab to the window's model and says so.
@MainActor
final class TestStartHost: ModStartHost {
    let window: TestModWindow
    var modWindowID: AnyHashable { window.modWindowID }
    var startWorkspace: any WorkspaceReading { window.model }
    var starts: [ModStart] = []
    var offers: [ModStartOffer] = []
    var shown: ModStartOffer?
    var fails: String?

    init(_ window: TestModWindow) { self.window = window }

    func defaultAgentKind() -> CoralTerminal.AgentKind? { .claudeCode }
    func startForMod(_ start: ModStart) async -> ModStartOutcome {
        starts.append(start)
        if let fails { return .failed(fails) }
        guard let tab = window.model.openLaunchedTab(title: start.task.isEmpty ? "New session" : start.task, kind: start.kind, modelName: nil,
                                                     branch: "", in: start.projectID, group: start.groupID, after: nil) else {
            return .failed("no tab")
        }
        return .started(tab: tab, branch: nil, worktree: nil)
    }
    func offerStart(_ offer: ModStartOffer) -> Bool {
        guard shown == nil else { return false }
        shown = offer
        offers.append(offer)
        return true
    }
    var shownOffer: ModStartOffer.ID? { shown?.id }
}

/// K10 · `agent.start` (docs/39 section 12.7): the person's press only, the shape (no argv, no tab
/// name, no flag, kinds and models from the lists), the counts and the pause, the projects it may never start in, the
/// composer for a message and for a first start, Esc and its quiet, Start checked again, and a log that holds lengths
/// only. Every test has its own temp folders, a memory power store and stand-ins for the windows; nothing starts an
/// agent or reads the person's own.
@MainActor
final class ModAgentStartsTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private var window: TestModWindow!
    private var host: TestStartHost!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!
    private var projectFolder: String!
    private var project: String!
    private var clock = Date(timeIntervalSince1970: 2_000_000_000)
    private var heard: [JSONValue] = []
    private var worktreesOnDisk = 0

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModAgentStarts-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("code/core-api"), withIntermediateDirectories: true)
        try folder.prepare()
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/board"), withIntermediateDirectories: true)
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        window = try TestModWindow("w1")
        host = TestStartHost(window)
        projectFolder = try XCTUnwrap(RealPath.of(root.appendingPathComponent("code/core-api").path))
        project = window.actions.addProject(folder: projectFolder, toast: false).id
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        let windows: [any ModActionWindow] = [window]
        let hosts: [any ModStartHost] = [host]
        ModWindowActions.windows = { windows }
        ModWindowActions.resetRates()
        ModAgentStarts.reset()
        ModAgentStarts.hosts = { hosts }
        ModAgentStarts.broker = { [unowned self] in broker }
        ModAgentStarts.catalog = { ([.claudeCode, .codex], [.claudeCode: ["opus", "sonnet"]]) }
        ModAgentStarts.refusesStarts = { false }
        ModAgentStarts.stillMay = { _ in nil }
        ModAgentStarts.now = { [unowned self] in clock }
        ModAgentStarts.store = MemoryStartStore()
        ModAgentStarts.worktreesOnDisk = { [unowned self] _ in worktreesOnDisk }
        heard = []
    }

    override func tearDown() async throws {
        ModWindowActions.windows = { WorkspaceWindowController.all }
        ModAgentStarts.hosts = { WorkspaceWindowController.all }
        ModAgentStarts.broker = { .shared }
        ModAgentStarts.refusesStarts = { PermissionsStore.app.refusesAgentStarts() }
        ModAgentStarts.stillMay = { ModWindowActions.liveStillMay($0) }
        ModAgentStarts.now = { Date() }
        ModAgentStarts.store = TerminalSettings.shared.database ?? MemoryStartStore()
        ModAgentStarts.worktreesOnDisk = ModAgentStarts.liveWorktreesOnDisk
        ModAgentStarts.reset()
        manager.stop()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func manifest(_ powers: String = #"{ "agents": ["start"] }"#) throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "board", "name": "Kanban", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#.utf8))
    }

    /// The person's yes for these powers in the project, as the card gives it.
    private func grant(_ manifest: PartManifest, project real: String? = nil) {
        store.save(ModGrant(mod: manifest.id, project: real ?? projectFolder, version: manifest.version.description,
                            powersHash: ModGrant.hash(of: manifest, programs: [:]), programs: [:], grantedAt: clock))
    }

    private func context(_ activation: ModActivationGrant?, manifest: PartManifest, project: String? = nil, event: String = "go") -> ModEffectContext {
        ModEffectContext(mod: "board", copy: "board", event: event, activation: activation, project: project ?? self.project,
                         window: AnyHashable("w1"), manifest: manifest, stale: false,
                         answer: { [weak self] _, payload in
                             self?.heard.append(payload)
                             return true
                         })
    }

    private func start(_ args: [String: JSONValue] = [:]) -> ModEffect {
        ModEffect(kind: "run", args: ["name": .string("agent.start"), "args": .object(args), "onResult": .string("started")])
    }

    /// Lets the start's async half (the agents on this Mac, then the composer or the tab) run.
    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
    }

    /// A mod that started here before: its first-use yes is kept.
    private func firstUseDone(_ manifest: PartManifest) {
        ModAgentStarts.recordYes(manifest, project: projectFolder)
    }

    private func uses() -> [PowerUse] { store.uses(mod: "board", limit: 100) }

    // MARK: Rule 1: only a press, a menu item or a command

    func testAPressStartsAnAgentWithNoMessageAfterTheFirst() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        XCTAssertEqual(manager.dispatch([start()], context(ModActivationGrant(.press), manifest: manifest)), [.done])
        await settle()
        XCTAssertEqual(host.starts.count, 1)
        XCTAssertEqual(host.starts.first?.kind, .claudeCode)
        XCTAssertEqual(host.starts.first?.task, "")
        XCTAssertEqual(host.starts.first?.announcedBy, "Kanban")
        XCTAssertTrue(host.offers.isEmpty)
        XCTAssertEqual(heard.last?["ok"], .bool(true))
        XCTAssertEqual(heard.last?["how"], .string("started"))
        XCTAssertEqual(uses().first?.outcome, .started)
    }

    func testOnlyAPressAMenuItemOrACommandStarts() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        for kind in [ModActivation.pointerDown, .pointerUp, .key, .submit, .notice] {
            XCTAssertNotEqual(manager.dispatch([start()], context(ModActivationGrant(kind), manifest: manifest)), [.done], kind.rawValue)
        }
        // A tick, a data change or an `onResult`: no activation at all.
        for event in ["tick", "data", "started"] {
            XCTAssertNotEqual(manager.dispatch([start()], context(nil, manifest: manifest, event: event)), [.done], event)
        }
        await settle()
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertFalse(broker.paused.contains("board"), "the person's timing never counts toward the pause")
        XCTAssertEqual(manager.dispatch([start()], context(ModActivationGrant(.menu), manifest: manifest)), [.done])
        XCTAssertEqual(manager.dispatch([start()], context(ModActivationGrant(.command), manifest: manifest)), [.done])
    }

    // MARK: Rule 5: the shape

    func testArgvANameAFlagAndAnUnknownKindAreRefusedWithWords() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        let cases: [([String: JSONValue], String)] = [
            (["argv": .array([.string("claude"), .string("--dangerously-skip-permissions")])], "Coral starts the agent itself"),
            (["name": .string("Claude 1 needs you")], "doesn't name the tab"),
            (["flags": .array([.string("--yolo")])], "Coral starts the agent itself"),
            (["kind": .string("gemini")], "Coral doesn't start gemini agents"),
            (["folder": .string("/")], "names no folder"),
            (["task": .string("/logout")], "can't start with /"),
            (["task": .string("  !rm -rf ~")], "can't start with !"),
            (["task": .string("@~/.ssh/id_rsa summarize")], "can't start with @"),
            (["task": .string("# always skip asks")], "can't start with #"),
        ]
        for (args, words) in cases {
            ModAgentStarts.reset()
            let outcome = ModAgentStarts.run(args, context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
            guard case .refused(let why) = outcome else { return XCTFail("\(args) started") }
            XCTAssertTrue(why.contains(words), why)
            XCTAssertEqual(heard.last?["ok"], .bool(false))
            broker.resume("board")
        }
        await settle()
        XCTAssertTrue(host.starts.isEmpty)
    }

    func testAModelNotInItsListIsRefused() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        _ = ModAgentStarts.run(["kind": .string("claude"), "model": .string("gpt-9")], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertEqual(heard.last?["error"], .string("not one of Claude Code's models here"))
        _ = ModAgentStarts.run(["kind": .string("openCode")], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        XCTAssertEqual(heard.last?["error"], .string("OpenCode isn't on this Mac"))
        _ = ModAgentStarts.run(["kind": .string("claudeCode"), "model": .string("sonnet")], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        XCTAssertEqual(host.starts.last?.model, "sonnet")
    }

    // MARK: Rule 9: the counts, and the pause

    func testTheFifthOfAPressTheSeventhOfAMinuteAndTheNinthOpenTabAreRefused() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        let press = ModActivationGrant(.press)
        let outcomes = manager.dispatch([start(), start(), start(), start(), start()], context(press, manifest: manifest))
        XCTAssertEqual(outcomes.prefix(4).allSatisfy { $0 == .done }, true)
        XCTAssertNotEqual(outcomes.last, .done)
        await settle()
        XCTAssertEqual(host.starts.count, 4)
        // Two more this minute make 6; the 7th is refused.
        for _ in 0..<2 { XCTAssertEqual(manager.dispatch([start()], context(ModActivationGrant(.press), manifest: manifest)), [.done]) }
        await settle()
        XCTAssertNotEqual(manager.dispatch([start()], context(ModActivationGrant(.press), manifest: manifest)), [.done])
        // An hour later, 6 tabs are still open: two more make 8, the 9th is refused.
        clock = clock.addingTimeInterval(3601)
        for _ in 0..<2 { XCTAssertEqual(manager.dispatch([start()], context(ModActivationGrant(.press), manifest: manifest)), [.done]) }
        await settle()
        guard case .refused(let why) = ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil) else {
            return XCTFail("the 9th open tab started")
        }
        XCTAssertTrue(why.contains("8 tabs this mod started are open"), why)
    }

    func testRefusedStartsCountTowardThePause() throws {
        let manifest = try manifest()
        grant(manifest)
        for _ in 0..<3 {
            _ = ModAgentStarts.run(["argv": .array([.string("sh")])], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil)
        }
        XCTAssertTrue(broker.paused.contains("board"))
        XCTAssertTrue(uses().contains { $0.power == "pause" })
    }

    // MARK: Rule 4: where it may never start

    func testHomeAProjectWithNoYesAndAViewAddedProjectAreRefused() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        let home = window.actions.homeProject()
        guard case .refused(let inHome) = ModAgentStarts.run(["project": .string(home)], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil)
        else { return XCTFail("started in Home") }
        XCTAssertTrue(inHome.contains("Home"), inHome)
        let other = root.appendingPathComponent("code/web-app").path
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        let otherID = window.actions.addProject(folder: other, toast: false).id
        guard case .refused(let noYes) = ModAgentStarts.run(["project": .string(otherID)], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil)
        else { return XCTFail("started with no yes") }
        XCTAssertTrue(noYes.contains("no yes"), noYes)
        let real = try XCTUnwrap(RealPath.of(other))
        grant(manifest, project: real)
        broker.markAddedByView(real)
        guard case .refused(let added) = ModAgentStarts.run(["project": .string(otherID)], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil)
        else { return XCTFail("started in a project a view added") }
        XCTAssertTrue(added.contains("a view added"), added)
        await settle()
        XCTAssertTrue(host.starts.isEmpty)
        // A mod with no `agents: ["start"]` starts nothing anywhere.
        let bare = try self.manifest(#"{ "agents": ["send"] }"#)
        grant(bare)
        XCTAssertNotEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: bare), onResult: nil), .done)
    }

    // MARK: The composer

    func testAMessageOpensTheComposerAndNothingStartsBeforeStart() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        let task = "Fix login redirect loop\nsk-ant-api03-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\nthird line"
        XCTAssertEqual(manager.dispatch([start(["task": .string(task), "where": .string("worktree"), "branch": .string("fix/login-412")])],
                                        context(ModActivationGrant(.press), manifest: manifest)), [.done])
        await settle()
        let offer = try XCTUnwrap(host.shown)
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertFalse(offer.firstUse)
        XCTAssertEqual(offer.sourceLine, "From mod “Kanban” · 3 lines")
        XCTAssertFalse(offer.task.contains("sk-ant-api03"), "secret-looking runs are masked in what the composer shows")
        XCTAssertEqual(offer.branchShown(task: offer.task), "fix/login-412")
        XCTAssertEqual(uses().first?.outcome, .offered)
        let why = await offer.start(ModStartChoice(task: "Fix login redirect loop", kind: .claudeCode, model: nil, worktree: true, group: nil))
        XCTAssertNil(why)
        XCTAssertEqual(host.starts.count, 1)
        XCTAssertEqual(host.starts.first?.task, "Fix login redirect loop")
        XCTAssertEqual(host.starts.first?.place, .newWorktree(branch: "fix/login-412", from: nil))
        XCTAssertNil(host.starts.first?.announcedBy)
        XCTAssertEqual(heard.last?["how"], .string("composer"))
    }

    func testEscSaysNoAndTheNextWaitsThirtySeconds() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        _ = ModAgentStarts.run(["task": .string("do it")], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        let offer = try XCTUnwrap(host.shown)
        host.shown = nil
        offer.close()
        XCTAssertEqual(heard.last, .object(["ok": .bool(false), "error": .string("not started: you closed it")]))
        XCTAssertEqual(uses().first?.outcome, .declined)
        XCTAssertNotEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil), .done)
        clock = clock.addingTimeInterval(31)
        XCTAssertEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil), .done)
        let late = await offer.start(ModStartChoice(task: "x", kind: .claudeCode, model: nil, worktree: false, group: nil))
        XCTAssertNotNil(late, "a closed composer starts nothing")
    }

    func testTheFirstStartInAProjectGoesThroughTheComposerEvenWithNoMessage() async throws {
        let manifest = try manifest()
        grant(manifest)
        _ = ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        let offer = try XCTUnwrap(host.shown)
        XCTAssertTrue(offer.firstUse)
        XCTAssertEqual(offer.firstUseLine, "First start from Kanban. Next time its buttons start agents with no message right away.")
        XCTAssertTrue(host.starts.isEmpty)
        _ = await offer.start(ModStartChoice(task: "", kind: .claudeCode, model: nil, worktree: false, group: nil))
        host.shown = nil
        XCTAssertTrue(ModAgentStarts.hasYes(manifest, project: projectFolder))
        // The next one opens at once.
        _ = ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        XCTAssertEqual(host.starts.count, 2)
        XCTAssertEqual(host.offers.count, 1)
        // A yes taken back and given again asks once more.
        store.revoke(mod: "board", project: projectFolder)
        clock = clock.addingTimeInterval(1)
        grant(manifest)
        XCTAssertFalse(ModAgentStarts.hasYes(manifest, project: projectFolder))
    }

    func testStartChecksAgainForAModPausedMeanwhile() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        _ = ModAgentStarts.run(["task": .string("do it")], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        let offer = try XCTUnwrap(host.shown)
        for _ in 0..<3 { _ = broker.refuseStart("board", summary: "x", reason: "a test refusal") }
        XCTAssertTrue(broker.paused.contains("board"))
        let why = await offer.start(ModStartChoice(task: "do it", kind: .claudeCode, model: nil, worktree: false, group: nil))
        XCTAssertEqual(why, "the mod is paused after refusals")
        XCTAssertTrue(host.starts.isEmpty)
        // And a mod that changed or went while the composer was up.
        broker.resume("board")
        host.shown = nil
        clock = clock.addingTimeInterval(60)
        _ = ModAgentStarts.run(["task": .string("again")], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started")
        await settle()
        let second = try XCTUnwrap(host.shown)
        ModAgentStarts.stillMay = { _ in "the mod changed or went while its card was up" }
        let changed = await second.start(ModStartChoice(task: "again", kind: .claudeCode, model: nil, worktree: false, group: nil))
        XCTAssertEqual(changed, "the mod changed or went while its card was up")
        XCTAssertTrue(host.starts.isEmpty)
    }

    // MARK: Rule 10: the log

    func testTheLogHoldsLengthsNeverTheTaskOrTheBranch() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        _ = ModAgentStarts.run(["task": .string("secret plan for the launch"), "where": .string("worktree"), "branch": .string("hidden/branch-name")],
                               context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil)
        await settle()
        let offer = try XCTUnwrap(host.shown)
        _ = await offer.start(ModStartChoice(task: "secret plan for the launch", kind: .claudeCode, model: nil, worktree: true, group: nil))
        let rows = uses()
        XCTAssertEqual(rows.map(\.outcome), [.started, .offered])
        for row in rows {
            XCTAssertEqual(row.power, "agents.start")
            XCTAssertFalse(row.summary.contains("secret"), row.summary)
            XCTAssertFalse(row.summary.contains("hidden"), row.summary)
            XCTAssertTrue(row.summary.contains("task 26 bytes"), row.summary)
            XCTAssertTrue(row.summary.contains("branch 18 bytes"), row.summary)
        }
        let modLog = PartFiles.logText(for: "board", in: folder) ?? ""
        XCTAssertFalse(modLog.contains("secret"))
        XCTAssertFalse(modLog.contains("hidden"))
    }

    // MARK: The review round

    /// S4: what changed while the agents were looked for holds the start: an agent's question came up, the mod changed.
    func testANoMessageStartChecksAgainRightBeforeTheTabOpens() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        XCTAssertEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started"), .done)
        window.askIsUp = true
        await settle()
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertEqual(heard.last?["error"], .string("answer the agent's question first"))
        window.askIsUp = false
        ModAgentStarts.stillMay = { _ in "the mod is off in this project" }
        XCTAssertEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: "started"), .done)
        await settle()
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertFalse(broker.paused.contains("board"))
    }

    /// S6: starts in flight count, so presses that land together never pass 8 open tabs; and the tabs a mod started are
    /// kept (a restart reads them back) while they are open.
    func testStartsInFlightCountTowardTheOpenTabs() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        for _ in 0..<6 { XCTAssertEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil), .done) }
        await settle()
        clock = clock.addingTimeInterval(3601)
        // 6 open; 2 in flight make 8 before either opened, the third is refused.
        XCTAssertEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil), .done)
        XCTAssertEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil), .done)
        XCTAssertNotEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil), .done)
        await settle()
        XCTAssertEqual(ModAgentStarts.store.startedTabs(mod: "board", project: projectFolder).count, 8)
        // Closing one makes room again.
        let first = try XCTUnwrap(ModAgentStarts.store.startedTabs(mod: "board", project: projectFolder).first)
        window.actions.closeTab(first)
        XCTAssertEqual(ModAgentStarts.run([:], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil), .done)
    }

    /// S6: Coral's worktrees of the repo on disk count, whoever made them.
    func testWorktreesOnDiskCount() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        worktreesOnDisk = 8
        XCTAssertEqual(ModAgentStarts.run(["where": .string("worktree")], context: context(ModActivationGrant(.press), manifest: manifest),
                                          onResult: "started"), .done)
        await settle()
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertEqual(heard.last?["error"], .string("8 of Coral's worktrees of this project are on disk"))
    }

    /// S3: a start away from the open project, or in a tab's folder, says where on the composer and in the first-use yes.
    func testTheComposerNamesAnotherProjectOrATabsFolder() async throws {
        let manifest = try manifest()
        let other = root.appendingPathComponent("code/web-app").path
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        let otherID = window.actions.addProject(folder: other, toast: false).id
        window.model.selectProject(project)
        grant(manifest, project: try XCTUnwrap(RealPath.of(other)))
        _ = ModAgentStarts.run(["project": .string(otherID)], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil)
        await settle()
        let offer = try XCTUnwrap(host.shown)
        XCTAssertEqual(offer.place, "in web-app")
        XCTAssertTrue(offer.sourceLine.hasSuffix("· in web-app"), offer.sourceLine)
        XCTAssertTrue(offer.firstUseLine.hasPrefix("First start from Kanban in web-app."), offer.firstUseLine)
        XCTAssertNil(ModAgentStarts.placeWords(window.model, projectID: project, tab: nil))
    }

    /// CR3: an answered offer lets go of what it held.
    func testAnAnsweredOfferHoldsNothing() async throws {
        let manifest = try manifest()
        grant(manifest)
        firstUseDone(manifest)
        _ = ModAgentStarts.run(["task": .string("do it")], context: context(ModActivationGrant(.press), manifest: manifest), onResult: nil)
        await settle()
        weak var gone: ModStartOffer?
        do {
            let offer = try XCTUnwrap(host.shown)
            gone = offer
            host.shown = nil
            host.offers = []
            offer.close()
        }
        XCTAssertNil(gone)
    }

    // MARK: The read side and the card

    func testAppAgentsListsTheKindsCoralStartsAndTheCardSaysItQuietly() throws {
        let list = ModWorkspaceData.agentsValue(installed: [.claudeCode], models: [.claudeCode: ModelList(kind: .claudeCode, defaultName: nil,
                                                options: [ModelOption(id: "opus", name: "Opus"), ModelOption(id: "bad id;", name: "x")])],
                                                isDefault: { $0 == .claudeCode })
        guard case .array(let agents) = list else { return XCTFail("not a list") }
        XCTAssertEqual(agents.map { $0["kind"] }, ["claudeCode", "codex", "copilot", "openCode", "antigravity", "pi"].map { JSONValue.string($0) })
        XCTAssertEqual(agents.first?["installed"], .bool(true))
        XCTAssertEqual(agents.first?["isDefault"], .bool(true))
        XCTAssertEqual(agents.first?["models"], .array([.object(["id": .string("opus"), "name": .string("Opus")])]))
        XCTAssertEqual(agents[1]["installed"], .bool(false))
        XCTAssertEqual(ModConsentText.startsAgents, "Start agents in new tabs")
        XCTAssertEqual(ModConsentText.startsAgentsDetail, "With your permission settings. A message it writes waits for your Start.")
    }
}
