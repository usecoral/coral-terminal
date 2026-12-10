import AppKit
import XCTest
@testable import CoralTerminal

@MainActor
final class OnboardingFlowTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "OnboardingFlowTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func catalog(_ kinds: [AgentKind]) async -> AgentCatalog {
        let installed = AgentCatalog.sampleAgents.filter { kinds.contains($0.kind) }
        let catalog = AgentCatalog(readers: AgentCatalog.Readers(find: { installed }, models: { _ in [:] }))
        await catalog.refreshNow()
        return catalog
    }

    private func flow(agents: [AgentKind] = [.claudeCode, .codex, .openCode], asksHooks: Bool = true,
                      sample: Bool = false) async throws -> (OnboardingFlow, TerminalSettings) {
        let settings = TerminalSettings(database: try .inMemory())
        let flow = OnboardingFlow(catalog: await catalog(agents), settings: settings, sample: sample, intro: false,
                                  name: "Lior", asksHooks: asksHooks, folders: OnboardingFlow.sampleFolders,
                                  defaults: defaults, lastStarts: LastStarts(defaults: defaults))
        return (flow, settings)
    }

    private func key(_ flow: OnboardingFlow, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], _ key: String = "") -> Bool {
        flow.handleKey(keyCode: code, modifiers: mods, key: key)
    }

    // MARK: Name

    func testFirstNameIsTheFirstWordOfTheFullName() {
        XCTAssertEqual(OnboardingFlow.firstName(full: "Maya Cohen", login: "mayacohen"), "Maya")
        XCTAssertEqual(OnboardingFlow.firstName(full: "  Dana  ", login: "dana.k"), "Dana")
    }

    func testFirstNameIsLeftOutWhenItIsOnlyTheLogin() {
        XCTAssertNil(OnboardingFlow.firstName(full: "", login: "mayacohen"))
        XCTAssertNil(OnboardingFlow.firstName(full: "mayacohen", login: "mayacohen"))
        XCTAssertNil(OnboardingFlow.firstName(full: "MayaCohen", login: "mayacohen"))
    }

    // MARK: When it shows

    func testItStartsOnlyOnAWindowWithNoProjectAndOnlyOnce() {
        XCTAssertTrue(OnboardingFlow.shouldStart(hasProjects: false, defaults: defaults))
        XCTAssertFalse(OnboardingFlow.shouldStart(hasProjects: true, defaults: defaults))
        defaults.set(true, forKey: OnboardingFlow.doneKey)
        XCTAssertFalse(OnboardingFlow.shouldStart(hasProjects: false, defaults: defaults))
    }

    func testStepsLeaveOutWhatHasNothingToAsk() async throws {
        let (all, _) = try await flow()
        XCTAssertEqual(all.steps, [.welcome, .agent, .projects, .face, .status, .ready])
        let (one, _) = try await flow(agents: [.codex], asksHooks: false)
        XCTAssertEqual(one.steps, [.welcome, .projects, .face, .ready])
    }

    // MARK: Choices

    func testUsingAnAgentMakesItTheDefault() async throws {
        let (flow, settings) = try await flow()
        flow.primary()
        XCTAssertEqual(flow.step, .agent)
        XCTAssertEqual(flow.agent, .claudeCode)
        XCTAssertTrue(key(flow, 125))
        XCTAssertEqual(flow.agent, .codex)
        flow.primary()
        XCTAssertEqual(settings.defaultAgent, .codex)
        XCTAssertEqual(flow.step, .projects)
    }

    func testTheModelPickedIsWhereTheAgentStarts() async throws {
        let (flow, _) = try await flow()
        let lastStarts = LastStarts(defaults: defaults)
        lastStarts.record(kind: .codex, model: "gpt-6", projectFolder: nil)
        let picking = OnboardingFlow(catalog: flow.catalog, settings: flow.settings, intro: false, name: nil,
                                     asksHooks: false, folders: [], defaults: defaults, lastStarts: lastStarts)
        picking.primary()
        XCTAssertEqual(picking.model(for: .codex), "gpt-6")
        XCTAssertNil(picking.model(for: .claudeCode))
        picking.pickModel("sonnet", for: .claudeCode)
        picking.pickModel("haiku", for: .codex)
        picking.primary()
        XCTAssertEqual(lastStarts.pick(kind: .claudeCode, projectFolder: nil)?.model, "sonnet")
        // Only the agent used is saved.
        XCTAssertEqual(lastStarts.pick(kind: .codex, projectFolder: nil)?.model, "gpt-6")
    }

    func testAnAgentNotOnThisMacCantBePicked() async throws {
        let (flow, _) = try await flow()
        flow.pick(.copilot)
        XCTAssertEqual(flow.agent, .claudeCode)
    }

    func testSkipLeavesTheSettingAlone() async throws {
        let (flow, settings) = try await flow()
        flow.primary()
        flow.pick(.openCode)
        XCTAssertTrue(key(flow, 53))
        XCTAssertNil(settings.defaultAgent)
        XCTAssertEqual(flow.step, .projects)
        flow.primary()
        flow.pick(.chat)
        flow.skip()
        XCTAssertEqual(settings.newAgentFace, .terminal)
    }

    func testTheFacePickedIsWhereNewAgentsOpen() async throws {
        let (flow, settings) = try await flow()
        flow.jump(to: .face)
        XCTAssertTrue(key(flow, 126))
        XCTAssertEqual(flow.face, .chat)
        XCTAssertTrue(key(flow, 14, [], "e"))
        XCTAssertEqual(flow.face, .terminal)
        flow.pick(.chat)
        flow.primary()
        XCTAssertEqual(settings.newAgentFace, .chat)
        XCTAssertEqual(flow.step, .status)
    }

    func testTurnOnAsksForTheHooksAndNotNowDoesnt() async throws {
        var asked = 0
        let (on, _) = try await flow()
        on.effects.turnOnHooks = { asked += 1; return true }
        on.jump(to: .status)
        on.primary()
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(on.hooksOn)
        let (off, _) = try await flow()
        off.effects.turnOnHooks = { asked += 1; return true }
        off.jump(to: .status)
        off.skip()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(off.step, .ready)
    }

    func testBackGoesToTheStepBefore() async throws {
        let (flow, _) = try await flow()
        flow.jump(to: .face)
        XCTAssertTrue(key(flow, 123))
        XCTAssertEqual(flow.step, .projects)
        flow.jump(to: .welcome)
        flow.back()
        XCTAssertEqual(flow.step, .welcome)
    }

    // MARK: Projects

    func testTheNewestThreeStartTickedAndSpaceTicks() async throws {
        let (flow, _) = try await flow()
        let paths = OnboardingFlow.sampleFolders.map(\.path)
        XCTAssertEqual(flow.pickedFolders, Array(paths.prefix(3)))
        flow.jump(to: .projects)
        XCTAssertTrue(key(flow, 49))
        XCTAssertEqual(flow.pickedFolders, Array(paths[1...2]))
        XCTAssertTrue(key(flow, 125))
        XCTAssertTrue(key(flow, 125))
        XCTAssertTrue(key(flow, 125))
        XCTAssertTrue(key(flow, 49))
        XCTAssertEqual(flow.pickedFolders, [paths[1], paths[2], paths[3]])
    }

    func testAFolderPickedJoinsTheTopTicked() async throws {
        let (flow, _) = try await flow()
        flow.effects.chooseFolder = { picked in picked("/tmp/new-thing") }
        flow.chooseFolder()
        XCTAssertEqual(flow.folders?.first?.path, "/tmp/new-thing")
        XCTAssertEqual(flow.pickedFolders.first, "/tmp/new-thing")
    }

    func testTheLastStepAddsTheTickedProjectsInOrderAndEndsForGood() async throws {
        var added: [String] = []
        let (flow, _) = try await flow()
        flow.effects.addProjects = { added = $0 }
        flow.jump(to: .ready)
        flow.primary()
        XCTAssertEqual(added, Array(OnboardingFlow.sampleFolders.map(\.path).prefix(3)))
        XCTAssertTrue(flow.leaving)
        XCTAssertTrue(defaults.bool(forKey: OnboardingFlow.doneKey))
        // A second Return while it fades does nothing more.
        added = []
        flow.primary()
        XCTAssertEqual(added, [])
    }

    func testTheSampleAddsNoProjects() async throws {
        var added: [String]?
        let (flow, _) = try await flow(sample: true)
        flow.effects.addProjects = { added = $0 }
        flow.jump(to: .ready)
        flow.primary()
        XCTAssertNil(added)
        XCTAssertTrue(flow.leaving)
    }

    // MARK: Keys

    func testItHoldsEveryKeyButTheAppsOwn() async throws {
        let (flow, _) = try await flow()
        XCTAssertFalse(key(flow, 12, .command, "q"))
        XCTAssertFalse(key(flow, 43, .command, ","))
        XCTAssertTrue(key(flow, 45, .command, "n"))
        XCTAssertTrue(key(flow, 0, [], "a"))
        XCTAssertEqual(flow.step, .welcome)
        XCTAssertTrue(key(flow, 36))
        XCTAssertEqual(flow.step, .agent)
    }

    func testAHeldReturnNeverRunsThroughTheSteps() async throws {
        var asked = 0
        let (flow, _) = try await flow()
        flow.effects.turnOnHooks = { asked += 1; return true }
        flow.jump(to: .face)
        XCTAssertTrue(key(flow, 36))
        XCTAssertEqual(flow.step, .status)
        for _ in 0..<20 { XCTAssertTrue(flow.handleKey(keyCode: 36, modifiers: [], key: "", isRepeat: true)) }
        XCTAssertEqual(flow.step, .status)
        XCTAssertEqual(asked, 0)
        // Arrows still move while held.
        flow.jump(to: .projects)
        XCTAssertTrue(flow.handleKey(keyCode: 125, modifiers: [], key: "", isRepeat: true))
        XCTAssertEqual(flow.folderHighlight, OnboardingFlow.sampleFolders[1].path)
    }

    func testAnyKeyEndsTheIntro() async throws {
        let settings = TerminalSettings(database: try .inMemory())
        let flow = OnboardingFlow(catalog: await catalog([.claudeCode]), settings: settings, intro: true, name: nil,
                                  asksHooks: false, folders: [], defaults: defaults)
        XCTAssertTrue(flow.introPlaying)
        XCTAssertTrue(key(flow, 0, [], "a"))
        XCTAssertFalse(flow.introPlaying)
        XCTAssertTrue(flow.cameFromIntro)
        XCTAssertEqual(flow.step, .welcome)
    }

    func testAStepThatDropsOutWhileOpenNeverSticks() async throws {
        let installed = AgentCatalog.sampleAgents.filter { $0.kind == .claudeCode }
        let catalog = AgentCatalog(readers: AgentCatalog.Readers(find: { installed }, models: { _ in [:] }))
        let settings = TerminalSettings(database: try .inMemory())
        let flow = OnboardingFlow(catalog: catalog, settings: settings, intro: false, name: nil, asksHooks: false,
                                  folders: [], defaults: defaults)
        flow.primary()
        XCTAssertEqual(flow.step, .agent)
        // The agents are read now: only one, so Your agent stops showing while it's open.
        await catalog.refreshNow()
        XCTAssertFalse(flow.steps.contains(.agent))
        XCTAssertEqual(flow.stepIndex, 0)
        flow.primary()
        XCTAssertEqual(flow.step, .projects)
        flow.back()
        XCTAssertEqual(flow.step, .welcome)
    }

    func testSkippingProjectsAddsNone() async throws {
        var added: [String]?
        let (flow, _) = try await flow()
        flow.effects.addProjects = { added = $0 }
        flow.jump(to: .projects)
        flow.skip()
        XCTAssertEqual(flow.pickedFolders, [])
        flow.jump(to: .ready)
        flow.primary()
        XCTAssertEqual(added, [])
    }

    func testOpenedAgainNothingStartsTickedAndProjectsAreLeftOut() async throws {
        let settings = TerminalSettings(database: try .inMemory())
        let paths = OnboardingFlow.sampleFolders.map(\.path)
        let flow = OnboardingFlow(catalog: await catalog([.claudeCode, .codex]), settings: settings, intro: false,
                                  name: nil, asksHooks: false, folders: OnboardingFlow.sampleFolders,
                                  defaults: defaults, replay: true, existing: [paths[0]])
        XCTAssertEqual(flow.folders?.map(\.path), Array(paths.dropFirst()))
        XCTAssertEqual(flow.pickedFolders, [])
    }

    func testShiftCommandOOpensAnotherFolderOnProjects() async throws {
        var asked = 0
        let (flow, _) = try await flow()
        flow.effects.chooseFolder = { _ in asked += 1 }
        flow.jump(to: .projects)
        XCTAssertTrue(key(flow, 31, [.command, .shift], "O"))
        XCTAssertEqual(asked, 1)
    }

    func testAFolderPickedBeforeTheHistoryCameStaysOnTop() async throws {
        let settings = TerminalSettings(database: try .inMemory())
        let flow = OnboardingFlow(catalog: await catalog([.claudeCode]), settings: settings, sample: true, intro: false,
                                  name: nil, asksHooks: false, defaults: defaults)
        flow.effects.chooseFolder = { picked in picked("/tmp/mine") }
        flow.chooseFolder()
        await flow.loadFolders()
        XCTAssertEqual(flow.folders?.first?.path, "/tmp/mine")
        XCTAssertEqual(flow.folders?.count, OnboardingFlow.sampleFolders.count + 1)
        XCTAssertEqual(flow.pickedFolders.count, 4)
    }

    func testKeycapsSplitModifiersFromTheKey() {
        XCTAssertEqual(BigKeycap.caps("⌘N"), ["⌘", "N"])
        XCTAssertEqual(BigKeycap.caps("⇧⌘K"), ["⇧", "⌘", "K"])
        XCTAssertEqual(BigKeycap.caps("F5"), ["F5"])
    }
}
