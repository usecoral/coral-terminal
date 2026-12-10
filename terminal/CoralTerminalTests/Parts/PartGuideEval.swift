import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P3.1's done-when, run by hand: does a fresh agent with only the skill, the guide and the types
/// write a Part that loads on its first try? Skipped unless `CORAL_PART_EVAL_DIR` names a folder (pass it to
/// xcodebuild as `TEST_RUNNER_CORAL_PART_EVAL_DIR`); `terminal/scripts/part-guide-eval.sh` drives the whole run.
///
/// `CORAL_PART_EVAL=prepare`: every folder in it gets a `Config` folder with this build's guide and types, and a
/// `SKILL.md` that names it, as `coral-terminal parts --folder <it> --skill` would. The agents then run, each in its own folder,
/// with no Coral watching: what they leave behind is their first try.
/// `CORAL_PART_EVAL=judge`: every Part an agent left is read and loaded as the app does, drawn once with three
/// sample agents, and checked; what came of it goes to `judge.json` beside it.
@MainActor
final class PartGuideEval: XCTestCase {
    private struct Verdict: Codable {
        var id: String
        /// It loaded and drew in the real runner.
        var loaded: Bool
        /// Why it didn't, as `view.error` would say.
        var problem: String?
        /// The check's findings (`coral-terminal parts check`, P3.2), a line each.
        var findings: [String]
        /// What it asked for that this build doesn't draw.
        var undrawn: [String]
        /// What it drew, as JSON.
        var tree: String?
    }

    func testPrepareOrJudgeAgentWrittenParts() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["CORAL_PART_EVAL_DIR"], path.hasPrefix("/") else {
            throw XCTSkip("an eval run by hand: scripts/part-guide-eval.sh")
        }
        let mode = environment["CORAL_PART_EVAL"]
        guard ["prepare", "judge", "prepare-layouts", "judge-layouts", "prepare-strip", "judge-strip"].contains(mode) else {
            return XCTFail("CORAL_PART_EVAL must be prepare, judge, prepare-layouts, judge-layouts, prepare-strip or judge-strip")
        }
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let runs = try FileManager.default.contentsOfDirectory(atPath: path).filter { !$0.hasPrefix(".") }.sorted()
            .map { URL(fileURLWithPath: path).appendingPathComponent($0, isDirectory: true) }.filter(\.hasDirectoryPath)
        XCTAssertFalse(runs.isEmpty, "no run folders in \(path)")
        for run in runs {
            let folder = ConfigFolder(url: run.appendingPathComponent("Config", isDirectory: true), mirrorsToDatabase: false)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if mode == "judge" {
                try encoder.encode(try await judge(folder)).write(to: run.appendingPathComponent("judge.json"))
            } else if mode == "judge-layouts" {
                try encoder.encode(judgeLayout(folder)).write(to: run.appendingPathComponent("judge.json"))
            } else if mode == "judge-strip" {
                try encoder.encode(try await judgeStrip(folder)).write(to: run.appendingPathComponent("judge.json"))
            } else {
                try folder.prepare()
                if mode == "prepare-layouts" || mode == "prepare-strip" {
                    // A folder as a person's is after a start: Coral's own two layouts to read, and Coral's own in use:
                    // tabs on top for the strip (P4.6 c), so the tab bar is the strip.
                    XCTAssertTrue(PartFiles.keepLayoutsOwn(CoralLayout.builtIn.map { ($0.name, $0.fileText) }, in: folder))
                    try LayoutFile.encode(.own(mode == "prepare-strip" ? .top : .side)).write(to: folder.url.appendingPathComponent(Self.chosenFile))
                }
                XCTAssertTrue(PartFiles.writeGuide(PartFiles.guideHost(for: folder), in: folder))
                let face = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/coral-terminal").path
                // The run's folder is not the build's own, so every command the skill prints names it.
                try PartGuide.skill(folder: folder.url.path, command: face, namesFolder: true).write(to: run.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            }
        }
    }

    /// Three agents in a project named as the prompts name it: one waits for the person, one works, one is done.
    private static let data: JSONValue = {
        func tab(_ id: String, _ kind: CoralTerminal.AgentKind, _ name: String, _ status: CoralTerminal.AgentStatus, _ title: String) -> TabItem {
            TabItem(id: id, projectID: "p", groupID: nil, title: title, kind: kind, agentName: name, model: nil, branch: "main",
                    status: status, detail: "", last: "", lastSeen: "")
        }
        return .object(["project": .object(["name": .string("bread")]), "theme": .string("light"), "agents": .array([
            PartData.agent(tab("t1", .claudeCode, "Claude 1", .needsYou, "Add the orders migration")),
            PartData.agent(tab("t2", .codex, "Codex 1", .working, "Fix the flaky auth test")),
            PartData.agent(tab("t3", .openCode, "OpenCode 1", .done, "Bump the README badge")),
        ])])
    }()

    private func judge(_ folder: ConfigFolder) async throws -> [Verdict] {
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        let ids = PartFiles.ids(in: folder)
        for id in ids {
            manager.setData(Self.data, for: id)
            manager.appeared(id)
        }
        manager.scan()
        await manager.settle()
        await manager.idle()
        var verdicts: [Verdict] = []
        for id in ids {
            let shown = manager.parts[id]
            // What `coral-terminal parts check` prints for it (P3.2), with the same three agents.
            var findings: [String] = []
            if let source = try? PartFiles.read(id, in: folder) {
                let data = String(decoding: RunnerCoding.encode(Self.data), as: UTF8.self)
                findings = await PartTrial.run(source, id: id, as: id + ".check", data: data, client: manager.client).findings.map(\.description)
            }
            verdicts.append(Verdict(id: id, loaded: shown?.problem == nil && shown?.tree != nil, problem: shown?.problem?.text, findings: findings,
                                    undrawn: shown?.tree.map(PartNotes.undrawn) ?? [],
                                    tree: try shown?.tree.map { String(decoding: try PartTree.write($0), as: UTF8.self) }))
            await manager.client.unload(part: id)
        }
        manager.stop()
        return verdicts
    }

    // MARK: Layout by asking (P4.6a)

    /// The file beside `mods/` that names the layout in use.
    private static let chosenFile = "layout.json"

    /// What an agent's rearranged window came to: the layout `layout.json` names, whether it loads as the window
    /// would load it, and where the sidebar and the tabs ended up when the window solves it.
    private struct LayoutVerdict: Codable {
        /// What `layout.json` says, or nil when it can't be read.
        var chosen: String?
        var loaded: Bool
        var problem: String?
        /// A layout with an author asks with its card before it is used (L9, Z3).
        var asksFirst: Bool
        /// "left", "right" or "none".
        var sidebar: String
        /// A strip of tabs over the canvas, as tabs on top has.
        var tabsOnTop: Bool
    }

    private func judgeLayout(_ folder: ConfigFolder) -> LayoutVerdict {
        var verdict = LayoutVerdict(chosen: nil, loaded: false, problem: nil, asksFirst: false, sidebar: "none", tabsOnTop: false)
        guard let data = try? Data(contentsOf: folder.url.appendingPathComponent(Self.chosenFile)),
              let choice = LayoutFile.decode(data) else {
            verdict.problem = "layout.json is missing or can't be read"
            return verdict
        }
        let layout: CoralLayout
        switch choice {
        case .own(let placement):
            verdict.chosen = LayoutFile.name(placement)
            layout = CoralLayout.for(placement)
        case .named(let name):
            verdict.chosen = name
            do {
                let text = try Data(contentsOf: folder.url.appendingPathComponent("\(PartFiles.layoutsName)/\(name).json"))
                layout = try CoralLayout.load(text)
                try layout.check()
            } catch {
                verdict.problem = "\(error)"
                return verdict
            }
            verdict.asksFirst = layout.author != nil
        }
        verdict.loaded = true
        let frames = LayoutThumb.frames(of: layout).frames
        if let sidebar = frames[.sidebar], let canvas = frames[.canvas] {
            verdict.sidebar = sidebar.midX > canvas.midX ? "right" : "left"
        }
        verdict.tabsOnTop = frames[.tabBar].map { $0.height > 0 } ?? false
        return verdict
    }

    // MARK: The tab bar by asking (P4.6 c)

    /// What an agent's edited tab strip came to: `mods/coral-tab-strip-edited/` loaded as the window loads it, drawn
    /// in a window of the sample workspace with tabs on top, held to the strip's own gate, and what it says after each
    /// tab's title.
    private struct StripVerdict: Codable {
        var loaded: Bool
        var problem: String?
        /// The check's findings that didn't keep it out.
        var warnings: Int
        /// Its `mod.json` keeps `reads: ["workspace"]`, without which the window gives it no tabs.
        var readsWorkspace = false
        /// `TabStripPiece.complete`: what the window would draw from it instead of Coral's own.
        var complete: Bool
        /// Each sample agent with a branch (the prompt asks for agents': a plain Terminal may show one or not), and what
        /// the strip says after its title.
        var tabs: [StripTab]
        /// Every one of them shows its branch.
        var branches: Bool
        var tree: String?

        struct StripTab: Codable {
            var id: String
            var branch: String
            var shown: String?
        }
    }

    private func judgeStrip(_ folder: ConfigFolder) async throws -> StripVerdict {
        let id = TabStripPiece.editedID
        var verdict = StripVerdict(loaded: false, problem: nil, warnings: 0, readsWorkspace: false, complete: false, tabs: [], branches: false, tree: nil)
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        defer { manager.stop() }
        manager.scan()
        await manager.settle()
        await manager.idle()
        guard let shown = manager.parts[id] else {
            verdict.problem = "mods/\(id) is missing or not a mod"
            return verdict
        }
        verdict.warnings = PartFiles.status(in: folder)?.parts[id]?.warnings ?? 0
        guard shown.problem == nil else {
            verdict.problem = shown.problem?.text
            return verdict
        }
        verdict.loaded = true
        // A window of the sample workspace with tabs on top, its strip's copy drawn from the file.
        let model = WorkspaceModel(source: SampleWorkspace())
        let suite = "PartGuideEval-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ui = WorkspaceUI(defaults: defaults, layout: .tabsOnTop)
        let place = TabStripPiece.edited.place(for: ui)
        // As the window gives it: the tabs only to a copy that declares it reads the workspace.
        verdict.readsWorkspace = TabStripPiece.edited.readsWorkspace(manager)
        TabStripPiece.show(place, of: TabStripPiece.edited, window: AnyHashable("eval"),
                           data: TabStripPiece.data(for: TabStripPiece.edited, model: model, manager: manager),
                           project: model.selectedProjectID, manager: manager)
        defer { TabStripPiece.hide(place, of: TabStripPiece.edited, window: AnyHashable("eval"), manager: manager) }
        let deadline = ContinuousClock.now + .seconds(10)
        while manager.tree(at: place) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            await manager.idle()
        }
        guard let tree = manager.tree(at: place) else {
            verdict.problem = "the strip's copy drew nothing"
            return verdict
        }
        verdict.tree = String(decoding: try PartTree.write(tree), as: UTF8.self)
        verdict.complete = TabStripPiece.complete(tree)
        let extra = TabStripPiece.extras(tree)
        verdict.tabs = model.shown(model.tabs.filter { $0.projectID == model.selectedProjectID }).filter { $0.isAgent && !$0.branch.isEmpty }
            .map { StripVerdict.StripTab(id: $0.id, branch: $0.branch, shown: extra[$0.id]) }
        // The branch, or as much of it as the strip's room holds, in what it says.
        verdict.branches = !verdict.tabs.isEmpty && verdict.tabs.allSatisfy { tab in
            guard let shown = tab.shown else { return false }
            return shown.contains(tab.branch) || shown.contains(String(tab.branch.prefix(max(StripExtra.limit - 8, 8))))
        }
        return verdict
    }
}
