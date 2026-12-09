import AppKit
import CoralKit
import CoralParts
import Darwin
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P4.6's hypothesis, measured before the sidebar moves: the sidebar drawn through the runner stays
/// inside doc §21's budgets with 30 agents. A measurement only: the app's own sidebar stays native and nothing here
/// changes how it draws.
///
/// A test-only mod draws what the native sidebar draws in All by project (every project's header, its groups and
/// rows: the agent's mark and status ring, title, branch and time, the hover's press; New agent, Overview and the
/// Projects list) for 30 agents in 4 projects and 4 groups, from Coral's blocks. With `rich` the same 30 agents are
/// drawn from primitives only, about 500 nodes, for the diff budget.
///
/// Skipped unless `CORAL_SIDEBAR_BUDGET=1` (pass it to xcodebuild as `TEST_RUNNER_CORAL_SIDEBAR_BUDGET=1`), so it never
/// slows or flakes the suite. The idle test runs for `CORAL_SIDEBAR_IDLE_SECONDS` (600 when left out) twice: an empty
/// runner, then the runner with the sidebar. Numbers go to the test's output, a line each, starting "SidebarBudget:".
///
///     TEST_RUNNER_CORAL_SIDEBAR_BUDGET=1 scripts/dev-build.sh --tag p46budget --derived-data <dd> test \
///       -only-testing:CoralTerminalTests/SidebarBudgetEval
@MainActor
final class SidebarBudgetEval: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private static let id = "sidebar-budget"

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["CORAL_SIDEBAR_BUDGET"] == "1" else { throw XCTSkip("a measurement run by hand: CORAL_SIDEBAR_BUDGET=1") }
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SidebarBudget-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
    }

    override func tearDown() async throws {
        guard let manager else { return }
        manager.stop()
        for id in manager.parts.keys { await manager.client.unload(part: id) }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: The mod

    private static func view(mark: String = "All") -> String {
        """
        // A test-only sidebar for P4.6's measurement: what the native sidebar draws in All by project, for every agent.
        import { stack, row, text, shape, spacer, scroll, divider, layer } from "coral/primitives";
        import { MenuRow } from "coral/menu-row";
        import { AgentRow } from "coral/agent-row";
        import { ProjectTitle } from "coral/project-title";
        import { Header } from "coral/header";

        type Agent = { id: string; name: string; agent: string; status: string; title: string; branch: string; time: string; work: number };
        type Group = { id: string; name: string; color: string; agents: Agent[] };
        type Project = { id: string; name: string; color: string; loose: Agent[]; groups: Group[] };
        type Data = { projects?: Project[]; selected?: string; rich?: boolean };

        const MARK = "\(mark)";
        const ring: Record<string, string> = { needsYou: "needsYou", working: "working", done: "done", idle: "hairline" };
        const busy = (a: Agent) => a.status === "working" || a.status === "needsYou";
        const some = (...nodes: any[]) => nodes.filter(Boolean);

        function blockRow(a: Agent, selected: boolean) {
          return MenuRow({ key: a.id, label: a.title, selected, onPress: "open", payload: a.id },
            AgentRow({ key: "agent", agent: a.agent, status: a.status, name: a.title, line: a.branch }),
            text(a.time, { key: "time", style: "caption", color: "textMuted" }));
        }

        function richRow(a: Agent, selected: boolean) {
          return row({ key: a.id, gap: 8, padding: [6, 8], radius: 8, fill: selected ? "surface" : undefined, label: a.title },
            ...some(
              layer({ key: "mark", width: 22, height: 22 },
                shape({ kind: "circle", width: 22, height: 22, stroke: ring[a.status] }),
                text(a.name.slice(0, 1), { style: "caption", weight: "semibold" })),
              stack({ key: "lines", gap: 2, grow: true },
                row({ gap: 6 }, text(a.title, { lines: 1, weight: "medium" }), spacer(), text(a.time, { style: "caption", color: "textMuted" })),
                row({ gap: 4 }, ...some(text(a.branch, { style: "caption", font: "mono", color: "textMuted", lines: 1 }),
                  a.work ? text("· " + a.work, { style: "caption", color: "textFaint" }) : null))),
              a.status === "needsYou" ? shape({ key: "dot", kind: "circle", width: 6, height: 6, fill: "needsYou" }) : null,
              // ⋯ and ×, there and clear until the pointer is over the row, as the native row keeps them.
              row({ key: "hover", gap: 2, opacity: 0 }, text("⋯", { style: "caption" }), text("×", { style: "caption" }))));
        }

        function dots(agents: Agent[]) {
          return row({ key: "dots", gap: 3 }, ...agents.filter(busy).map((a) =>
            shape({ key: a.id, kind: "circle", width: 5, height: 5, fill: ring[a.status] })));
        }

        function groupHeader(g: Group) {
          return row({ key: "head", gap: 6, padding: [4, 8] },
            text("⌄", { style: "caption", color: "textFaint" }),
            shape({ kind: "circle", width: 7, height: 7, fill: g.color }),
            text(g.name, { weight: "semibold", lines: 1 }),
            text(String(g.agents.length), { style: "caption", color: "textMuted" }),
            spacer(), dots(g.agents));
        }

        export function view(data: Data) {
          const projects = data.projects ?? [];
          const draw = (a: Agent) => (data.rich ? richRow : blockRow)(a, a.id === data.selected);
          const all = projects.flatMap((p) => p.loose.concat(...p.groups.map((g) => g.agents)));
          const top = stack({ key: "top", gap: 2 },
            row({ key: "all", gap: 8, padding: [6, 8] }, text(MARK, { weight: "semibold" }), spacer(),
              text(all.length + " tabs · " + projects.length + " projects", { style: "caption", color: "textMuted" })),
            MenuRow({ key: "new", label: "New agent", onPress: "new" }, text("New agent"), spacer(), text("⌘T", { style: "caption", color: "textMuted" })),
            MenuRow({ key: "overview", label: "Overview", onPress: "overview" }, text("Overview"), spacer(), text("⌘0", { style: "caption", color: "textMuted" })));
          const sections = projects.map((p) => stack({ key: p.id, gap: 2 },
            row({ key: "head", gap: 6, padding: { x: 8, top: 8, bottom: 2 } }, ProjectTitle({ name: p.name, placeColor: p.color }), spacer(),
              text(String(p.loose.length + p.groups.reduce((n, g) => n + g.agents.length, 0)), { style: "caption", color: "textMuted" })),
            ...p.loose.map(draw),
            ...p.groups.map((g) => stack({ key: g.id, gap: 2 }, groupHeader(g), ...g.agents.map(draw)))));
          const list = projects.map((p) => {
            const mine = p.loose.concat(...p.groups.map((g) => g.agents));
            const needs = mine.filter((a) => a.status === "needsYou").length;
            return MenuRow({ key: p.id, label: p.name, onPress: "project", payload: p.id },
              ProjectTitle({ name: p.name, placeColor: p.color }), spacer(),
              needs ? text(needs + " needs you", { style: "caption", color: "needsYou" })
                : text(String(mine.filter(busy).length), { style: "caption", color: "textMuted" }));
          });
          return stack({ gap: 0 }, top, divider(), scroll({ key: "list", grow: true }, ...sections), divider(),
            stack({ key: "projects", gap: 2 }, Header({ title: "Projects", count: projects.length }), ...list));
        }
        """
    }

    private func writeMod(mark: String = "All", manifest: Bool = true) throws {
        let part = folder.url.appendingPathComponent("mods/\(Self.id)")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        if manifest { try #"{ "id": "\#(Self.id)", "name": "Sidebar budget", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["sidebar"] }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8) }
        try Self.view(mark: mark).write(to: part.appendingPathComponent("view.tsx"), atomically: true, encoding: .utf8)
    }

    // MARK: The data: 30 agents in 4 projects, 4 groups

    private struct Agent {
        var id: String, name: String, kind: String, status: String, title: String, branch: String, time: String, work: Int
    }

    private static let statuses = ["working", "needsYou", "done", "idle", "working", "done"]
    private static let kinds = ["claudeCode", "codex", "openCode", "claudeCode", "copilot", "shell"]

    private static func agents(_ project: String, _ from: Int, _ count: Int) -> [Agent] {
        (from..<(from + count)).map { i in
            Agent(id: "t\(i)", name: ["Claude", "Codex", "OpenCode", "Claude", "Copilot", "Terminal"][i % 6] + " \(i / 6 + 1)",
                  kind: kinds[i % 6], status: statuses[i % 6], title: "Fix the flaky \(project) test number \(i)",
                  branch: "maya/\(project)-change-\(i)", time: "\(i % 50 + 1)m", work: i % 4 == 0 ? 2 : 0)
        }
    }

    private struct Layout {
        var agents: [String: Agent] = [:]
        /// (project id, name, color, loose ids, [(group id, name, color, ids)])
        var projects: [(String, String, String, [String], [(String, String, String, [String])])] = []
    }

    private static func layout() -> Layout {
        var out = Layout()
        func ids(_ list: [Agent]) -> [String] {
            for a in list { out.agents[a.id] = a }
            return list.map(\.id)
        }
        out.projects = [
            ("core-api", "core-api", "#E8664A", ids(agents("core-api", 0, 3)),
             [("g-auth", "Auth", "#4A90E8", ids(agents("core-api", 3, 5))), ("g-billing", "Billing", "#8E5BD9", ids(agents("core-api", 8, 4)))]),
            ("web-app", "web-app", "#3DB37A", ids(agents("web-app", 12, 4)), [("g-checkout", "Checkout", "#E8B84A", ids(agents("web-app", 16, 5)))]),
            ("mobile", "mobile", "#4AC3E8", [], [("g-release", "Release", "#D95B8E", ids(agents("mobile", 21, 5)))]),
            ("docs", "docs", "#9AA0A6", ids(agents("docs", 26, 4)), []),
        ]
        return out
    }

    private static func json(_ layout: Layout, rich: Bool, selected: String = "t4") -> JSONValue {
        func agent(_ id: String) -> JSONValue {
            let a = layout.agents[id]!
            return .object(["id": .string(a.id), "name": .string(a.name), "agent": .string(a.kind), "status": .string(a.status),
                            "title": .string(a.title), "branch": .string(a.branch), "time": .string(a.time), "work": .number(Double(a.work))])
        }
        let projects: [JSONValue] = layout.projects.map { p in
            .object(["id": .string(p.0), "name": .string(p.1), "color": .string(p.2), "loose": .array(p.3.map(agent)),
                     "groups": .array(p.4.map { g in
                         .object(["id": .string(g.0), "name": .string(g.1), "color": .string(g.2), "agents": .array(g.3.map(agent))])
                     })])
        }
        return .object(["projects": .array(projects), "selected": .string(selected), "rich": .bool(rich)])
    }

    /// One agent's status changed (what a hook does many times a minute).
    private static func flip(_ layout: Layout, _ id: String, _ step: Int) -> Layout {
        var out = layout
        out.agents[id]!.status = statuses[step % 4]
        out.agents[id]!.time = "\(step % 59 + 1)m"
        return out
    }

    /// Every agent's status and time changed at once.
    private static func everyone(_ layout: Layout, _ step: Int) -> Layout {
        var out = layout
        for (id, agent) in layout.agents {
            out.agents[id]!.status = statuses[(statuses.firstIndex(of: agent.status)! + step + 1) % statuses.count]
            out.agents[id]!.time = "\((Int(agent.time.dropLast()) ?? 1) % 59 + step + 1)m"
        }
        return out
    }

    // MARK: Measuring

    private static func count(_ node: PartNode) -> Int { 1 + node.children.reduce(0) { $0 + count($1) } }

    private struct Usage { var footprint: UInt64, idleWakeups: UInt64, interruptWakeups: UInt64, cpu: UInt64 }

    private nonisolated static func usage(_ pid: pid_t) -> Usage? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let cpu = (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer) / UInt64(max(timebase.denom, 1))
        return Usage(footprint: info.ri_phys_footprint, idleWakeups: info.ri_pkg_idle_wkups, interruptWakeups: info.ri_interrupt_wkups, cpu: cpu)
    }

    private static func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

    private static func line(_ name: String, _ samples: [Duration]) -> String {
        let sorted = samples.map(ms).sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count) * q).rounded(.up)) - 1)] }
        return String(format: "%@: n %d, p50 %.3f ms, p95 %.3f ms, max %.3f ms", name, sorted.count, at(0.5), at(0.95), sorted.last ?? 0)
    }

    private static func say(_ text: String) { print("SidebarBudget: " + text) }

    private static func mb(_ bytes: UInt64) -> String { String(format: "%.2f MB", Double(bytes) / 1_048_576) }

    /// Draws the tree as the window does (`PartSurface`), in a window of this test's own far off every screen and
    /// behind the others. Nothing is typed or clicked.
    @Observable final class TreeBox { var tree: PartNode? }

    private struct Probe: View {
        let box: TreeBox
        @MainActor static var bodies = 0
        var body: some View {
            Self.bodies += 1
            return PartSurface(tree: box.tree, host: nil, name: "Sidebar").frame(width: 280, height: 900).background(Theme.canvas)
        }
    }

    private struct ManagerProbe: View {
        let manager: PartsManager
        var body: some View {
            Probe.bodies += 1
            return PartSurface(tree: manager.parts[SidebarBudgetEval.id]?.tree, host: nil, name: "Sidebar").frame(width: 280, height: 900)
                .background(Theme.canvas)
        }
    }

    private func window(_ view: some View) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(view))
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 280, height: 900), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        addTeardownBlock { @MainActor in window.close() }
        return hosting
    }

    /// Loads the mod in the real runner with `value` and returns its tree.
    private func load(_ value: JSONValue) async throws -> PartNode {
        try writeMod()
        manager.setData(value, for: Self.id)
        manager.appeared(Self.id)
        manager.scan()
        await manager.settle()
        await manager.idle()
        XCTAssertNil(manager.parts[Self.id]?.problem?.text)
        return try XCTUnwrap(manager.parts[Self.id]?.tree)
    }

    private func draw(_ value: JSONValue) async throws -> PartNode {
        manager.setData(value, for: Self.id)
        await manager.idle()
        return try XCTUnwrap(manager.parts[Self.id]?.tree)
    }

    // MARK: Tree diff + native update, data push, memory, hot reload

    func testSidebarWithThirtyAgents() async throws {
        let clock = ContinuousClock()
        let base = Self.layout()
        XCTAssertEqual(base.agents.count, 30)
        let firstStats = await manager.client.stats()
        let pid = try XCTUnwrap(firstStats?.pid)
        let empty = try XCTUnwrap(Self.usage(pid))
        Self.say("machine \(Self.sysctl("hw.model")), \(Self.sysctl("machdep.cpu.brand_string")), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        Self.say("runner pid \(pid), empty runner footprint \(Self.mb(empty.footprint))")

        // The trees, drawn by the runner.
        await manager.client.setPacing(.zero)
        let blocks = try await load(Self.json(base, rich: false))
        let afterLoad = try XCTUnwrap(Self.usage(pid))
        let blocksOne = try await draw(Self.json(Self.flip(base, "t7", 1), rich: false))
        let blocksAll = try await draw(Self.json(Self.everyone(base, 1), rich: false))
        let rich = try await draw(Self.json(base, rich: true))
        let richOne = try await draw(Self.json(Self.flip(base, "t7", 1), rich: true))
        let richAll = try await draw(Self.json(Self.everyone(base, 1), rich: true))
        XCTAssertNotEqual(blocks, blocksOne)
        XCTAssertNotEqual(rich, richAll)
        Self.say("nodes: blocks \(Self.count(blocks)), rich \(Self.count(rich)); one agent's change touches \(PartDiff.changes(from: blocks, to: blocksOne).count) patches (blocks), \(PartDiff.changes(from: rich, to: richOne).count) (rich)")
        Self.say("runner footprint with the sidebar loaded and drawn: \(Self.mb(afterLoad.footprint)) (+\(Self.mb(afterLoad.footprint &- empty.footprint)))")
        if let stats = await manager.client.stats() {
            Self.say("runner's own count: footprint \(Self.mb(stats.footprint)), base \(Self.mb(stats.baseFootprint)), sidebar heap \(Self.mb(UInt64(max(stats.parts[Self.id] ?? 0, 0))))")
        }

        // Memory: 1,000 status updates, each drawn, half of them as the rich tree. No window yet.
        let beforeUpdates = try XCTUnwrap(Self.usage(pid))
        let started = clock.now
        for i in 0..<1_000 {
            manager.setData(Self.json(Self.flip(base, "t\(i % 30)", i + 1), rich: i % 2 == 1), for: Self.id)
            await manager.idle()
        }
        let updatesTook = clock.now - started
        let lastStats = await manager.client.stats()
        let pidAfter = try XCTUnwrap(lastStats?.pid)
        let afterUpdates = try XCTUnwrap(Self.usage(pid))
        Self.say("memory: before 1,000 updates \(Self.mb(beforeUpdates.footprint)), after \(Self.mb(afterUpdates.footprint)); same runner: \(pidAfter == pid); 1,000 draws (runner only, no pacing) took \(updatesTook)")
        if let stats = lastStats {
            Self.say("runner's own count after: footprint \(Self.mb(stats.footprint)), base \(Self.mb(stats.baseFootprint)), sidebar heap \(Self.mb(UInt64(max(stats.parts[Self.id] ?? 0, 0))))")
        }

        // Data push latency: setData for one changed agent to the new tree in the manager, at the app's own pacing
        // (33 ms between one view's draws), pushes 50 ms apart so none waits on the pacing. No window observes it.
        await manager.client.setPacing(.milliseconds(33))
        func push(_ rich: Bool, then: (() -> Void)? = nil) async throws -> (push: [Duration], toView: [Duration]) {
            _ = try await draw(Self.json(base, rich: rich))
            then?()
            var push: [Duration] = [], toView: [Duration] = []
            for i in 0..<80 {
                try await Task.sleep(for: .milliseconds(50))
                let before = manager.parts[Self.id]?.tree
                let value = Self.json(Self.flip(base, "t\(i % 30)", i + 1), rich: rich)
                let start = clock.now
                manager.setData(value, for: Self.id)
                await manager.idle()
                let arrived = clock.now
                then?()
                let laid = clock.now
                XCTAssertNotEqual(manager.parts[Self.id]?.tree, before)
                if i >= 10 {
                    push.append(arrived - start)
                    toView.append(laid - start)
                }
            }
            return (push, toView)
        }
        for rich in [false, true] {
            Self.say(Self.line("data push, setData to tree in the manager, no window, \(rich ? "rich" : "blocks")", try await push(rich).push))
        }

        // Where a push's time goes: the data as JSON in the app, the runner's round trip (its own `view()` time
        // apart), and the tree read back, each on its own, pushes 50 ms apart as above.
        for rich in [false, true] {
            var encode: [Duration] = [], trip: [Duration] = [], inRunner: [Duration] = [], read: [Duration] = []
            for i in 0..<80 {
                try await Task.sleep(for: .milliseconds(50))
                let value = Self.json(Self.flip(base, "t\(i % 30)", i + 1), rich: rich)
                let start = clock.now
                let json = String(decoding: RunnerCoding.encode(value), as: UTF8.self)
                let encoded = clock.now
                let drawn = await manager.client.render(part: Self.id, data: json)
                let back = clock.now
                guard case .tree(let tree, let ms, _) = drawn else { return XCTFail("the runner didn't draw: \(drawn)") }
                let written = try PartTree.write(tree)
                let readTook = clock.measure { _ = try? PartTree.read(written) }
                if i >= 10 {
                    encode.append(encoded - start)
                    trip.append(back - encoded)
                    inRunner.append(.microseconds(Int(ms * 1000)))
                    read.append(readTook)
                }
            }
            let name = rich ? "rich" : "blocks"
            Self.say(Self.line("push part: data to JSON in the app, \(name)", encode))
            Self.say(Self.line("push part: runner round trip (client.render, tree read included), \(name)", trip))
            Self.say(Self.line("push part: the runner's own render time, \(name)", inRunner))
            Self.say(Self.line("push part: the tree read back alone (PartTree.read), \(name)", read))
        }
        // The same round trip with no pause between pushes: a runner kept busy.
        await manager.client.setPacing(.zero)
        for rich in [false, true] {
            var trip: [Duration] = []
            for i in 0..<80 {
                let json = String(decoding: RunnerCoding.encode(Self.json(Self.flip(base, "t\(i % 30)", i + 1), rich: rich)), as: UTF8.self)
                let start = clock.now
                _ = await manager.client.render(part: Self.id, data: json)
                if i >= 10 { trip.append(clock.now - start) }
            }
            Self.say(Self.line("push part: runner round trip, back to back, \(rich ? "rich" : "blocks")", trip))
        }
        await manager.client.setPacing(.milliseconds(33))

        // Tree diff + native update: a new tree to SwiftUI's update applied and laid out, on the main actor.
        let box = TreeBox()
        let hosting = window(Probe(box: box))
        for (name, a, b) in [("blocks, one agent", blocks, blocksOne), ("blocks, every agent", blocks, blocksAll),
                             ("rich, one agent", rich, richOne), ("rich, every agent", rich, richAll)] {
            box.tree = a
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            var update: [Duration] = [], drawn: [Duration] = [], diff: [Duration] = []
            for i in 0..<200 {
                let next = i % 2 == 0 ? b : a
                let bodies = Probe.bodies
                let start = clock.now
                box.tree = next
                hosting.layoutSubtreeIfNeeded()
                let laid = clock.now
                hosting.display()
                let shown = clock.now
                XCTAssertGreaterThan(Probe.bodies, bodies, "the update was not applied inside the measured span")
                if i >= 20 {
                    update.append(laid - start)
                    drawn.append(shown - start)
                }
                let previous = i % 2 == 0 ? a : b
                diff.append(clock.measure { _ = PartDiff.changes(from: previous, to: next) })
            }
            Self.say(Self.line("native update to laid out, \(name) (\(Self.count(b)) nodes)", update))
            Self.say(Self.line("native update to laid out and drawn, \(name)", drawn))
            Self.say(Self.line("CoralParts PartDiff.changes only (not on the app's path), \(name)", diff))
        }
        // The first draw of the whole tree: nothing to it.
        for (name, tree) in [("blocks", blocks), ("rich", rich)] {
            var first: [Duration] = []
            for i in 0..<60 {
                box.tree = nil
                hosting.layoutSubtreeIfNeeded()
                hosting.display()
                let start = clock.now
                box.tree = tree
                hosting.layoutSubtreeIfNeeded()
                if i >= 10 { first.append(clock.now - start) }
            }
            Self.say(Self.line("first appearance to laid out, \(name)", first))
        }
        hosting.window?.orderOut(nil)

        // Data push to the view: the same, with a window drawing the manager's tree as a pane does.
        let live = window(ManagerProbe(manager: manager))
        for rich in [false, true] {
            let (push, toView) = try await push(rich) { live.layoutSubtreeIfNeeded() }
            Self.say(Self.line("data push, setData to tree in the manager, window open, \(rich ? "rich" : "blocks")", push))
            Self.say(Self.line("data push, setData to SwiftUI laid out, \(rich ? "rich" : "blocks")", toView))
        }

        // Hot reload: the file written to the new tree applied and SwiftUI laid out (pixels need a window in front).
        _ = try await draw(Self.json(base, rich: false))
        live.layoutSubtreeIfNeeded()
        manager.start()
        func mark() -> String? { manager.parts[Self.id]?.tree?.children.first?.children.first?.children.first?["text"]?.string }
        try await until { mark() == "All" }
        var reload: [Duration] = [], reloadLaid: [Duration] = []
        for i in 0..<25 {
            try await Task.sleep(for: .milliseconds(150))
            let want = "All \(i)"
            let start = clock.now
            try writeMod(mark: want, manifest: false)
            try await until(every: .milliseconds(1)) { mark() == want }
            let arrived = clock.now
            live.layoutSubtreeIfNeeded()
            reload.append(arrived - start)
            reloadLaid.append(clock.now - start)
        }
        Self.say(Self.line("hot reload, file written to the new tree in the manager", reload))
        Self.say(Self.line("hot reload, file written to SwiftUI laid out", reloadLaid))
        manager.stop()
    }

    // MARK: Idle wakeups

    func testIdleWakeupsWithTheSidebar() async throws {
        let seconds = Int(ProcessInfo.processInfo.environment["CORAL_SIDEBAR_IDLE_SECONDS"] ?? "") ?? 600
        let firstStats = await manager.client.stats()
        let pid = try XCTUnwrap(firstStats?.pid)
        func idle(_ name: String) async throws -> Usage {
            try await Task.sleep(for: .seconds(3))
            let a = try XCTUnwrap(Self.usage(pid))
            try await Task.sleep(for: .seconds(seconds))
            let b = try XCTUnwrap(Self.usage(pid))
            let d = Usage(footprint: b.footprint, idleWakeups: b.idleWakeups - a.idleWakeups,
                          interruptWakeups: b.interruptWakeups - a.interruptWakeups, cpu: b.cpu - a.cpu)
            Self.say("idle \(name), \(seconds) s: package idle wakeups \(d.idleWakeups), interrupt wakeups \(d.interruptWakeups) (\(String(format: "%.4f", Double(d.interruptWakeups) / Double(seconds)))/s), cpu \(String(format: "%.2f", Double(d.cpu) / 1e6)) ms, footprint \(Self.mb(b.footprint))")
            return d
        }
        _ = try await idle("empty runner")
        let tree = try await load(Self.json(Self.layout(), rich: false))
        Self.say("loaded the sidebar, \(Self.count(tree)) nodes")
        _ = try await idle("runner with the sidebar")
        let lastStats = await manager.client.stats()
        let pidAfter = try XCTUnwrap(lastStats?.pid)
        XCTAssertEqual(pidAfter, pid, "the runner restarted during the measurement")
    }

    // MARK: Helpers

    private func until(every: Duration = .milliseconds(2), timeout: Duration = .seconds(30), _ holds: @MainActor () -> Bool,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: every)
        }
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "?" }
        return String(cString: bytes)
    }
}
