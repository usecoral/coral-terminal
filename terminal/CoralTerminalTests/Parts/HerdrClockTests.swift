import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P8.9 S4 (docs/36 §17.8): herdr's `cx.timer`, `cx.sleep`, `cx.spawn` and `nextCommand()` in the real runner, the
/// app's clock that wakes a copy only while it shows, and `herdr.start` running `init` in an event before the first draw.
final class HerdrClockRunnerTests: XCTestCase {
    private let client = PartsRunnerClient()

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        await client.setPacing(.zero)
    }

    override func tearDown() async throws {
        // The runner is shared by the whole run: what a test loaded must not take later suites' places.
        for id in ["herdr-clock", "herdr-busy", "herdr-starts"] { await client.unload(part: id) }
    }

    private func load(_ id: String, _ main: String) async -> RunnerReply {
        await client.load(part: id, entry: "\(id)/view.js", files: ["\(id)/view.js": HerdrMod.entry, "\(id)/main.js": main])
    }

    private func words(_ id: String, data: String = "{}") async throws -> String {
        let drawn = await client.render(part: id, data: data)
        guard case .tree(let tree, _, _) = drawn else {
            XCTFail("\(id) did not draw: \(drawn)")
            throw CancellationError()
        }
        func all(_ node: PartNode) -> [String] { (node.type == "text" ? [node["text"]?.string ?? ""] : []) + node.children.flatMap(all) }
        return all(tree).joined(separator: " ")
    }

    private func event(_ id: String, _ name: String, _ payload: String = "null", data: String = "{}") async -> RunnerReply {
        let reply = await client.event(part: id, .named(name), payload: payload, data: data)
        XCTAssertEqual(reply.status, .ok, "\(name): \(reply.error ?? "")")
        XCTAssertNotEqual(reply.restarted, true, name)
        return reply
    }

    func testTimersSleepsAndTasksRunWhenCoralWakesTheCopy() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { nextCommand } from "herdr";
        export default class Clocked extends View {
          init(props, cx) {
            this.ticks = 0; this.slept = "no"; this.once = 0;
            cx.timer.every(100, () => { this.ticks += 1; });
            cx.timer.after(0, () => { throw new Error("boom"); });
            cx.spawn(async (cx) => { await cx.sleep(30); this.slept = "yes"; });
            const gone = cx.timer.after(10, () => { this.once += 1; });
            gone.cancel();
            this.done = gone.is_done();
            cx.spawn(async () => { this.command = await nextCommand(); });
          }
          render() { return div().child(`${this.ticks} ${this.slept} ${this.once} ${this.done} ${this.command ?? "-"}`); }
        }
        """#
        let loaded = await load("herdr-clock", main)
        XCTAssertEqual(loaded.status, .ok, loaded.error ?? "")
        // Coral's start: init runs in an event, and says its first timer is due now.
        let started = await event("herdr-clock", HerdrClock.startEvent)
        XCTAssertEqual(started.wake, 0)
        let first = try await words("herdr-clock")
        XCTAssertEqual(first, "0 no 0 true -")
        let drawnWake = await client.takeWake("herdr-clock")
        XCTAssertEqual(drawnWake, 0, "a draw says it too")
        try await Task.sleep(for: .milliseconds(120))  // lint: allow sleep-then-assert: the mod's own 100 ms timer is due by then
        let woke = await event("herdr-clock", HerdrClock.wakeEvent)
        XCTAssertTrue(woke.log?.contains("cx.timer: boom") == true, "a timer's throw is said, as herdr reports it: \(woke.log ?? "")")
        let next = try XCTUnwrap(woke.wake)
        XCTAssertGreaterThan(next, 50, "the every timer, from the end of its last run")
        XCTAssertLessThanOrEqual(next, 100)
        let second = try await words("herdr-clock")
        XCTAssertEqual(second, "1 yes 0 true -")
        // An early wake runs nothing that isn't due.
        _ = await event("herdr-clock", HerdrClock.wakeEvent)
        let same = try await words("herdr-clock")
        XCTAssertEqual(same, "1 yes 0 true -")
        // One of the mod's keys ends nextCommand().
        _ = await event("herdr-clock", "command", #"{"name":"go"}"#)
        let commanded = try await words("herdr-clock")
        XCTAssertEqual(commanded, "1 yes 0 true go")
    }

    func testATaskStartedWhileDrawingStartsAtTheNextWakeAndTheCapsAreSaid() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        export default class Busy extends View {
          render(cx) {
            if (!this.went) {
              this.went = true; this.ran = 0;
              for (let i = 0; i < 20; i++) cx.spawn(async (cx) => { this.ran += 1; await cx.sleep(1e12); });
              for (let i = 0; i < 40; i++) cx.timer.after(1e12, () => {});
            }
            return div().child(String(this.ran));
          }
        }
        """#
        let loaded = await load("herdr-busy", main)
        XCTAssertEqual(loaded.status, .ok, loaded.error ?? "")
        // No start (the runner started over, say): made by the draw, whose tasks wait for the next wake.
        guard case .tree(_, _, let log) = await client.render(part: "herdr-busy", data: "{}") else { return XCTFail("it didn't draw") }
        XCTAssertTrue(log?.contains("cx.spawn: 16 tasks at once is Coral's most") == true, log ?? "")
        XCTAssertTrue(log?.contains("cx.timer: 32 timers at once is Coral's most") == true, log ?? "")
        let drawnWake = await client.takeWake("herdr-busy")
        XCTAssertEqual(drawnWake, 0)
        let drawn = try await words("herdr-busy")
        XCTAssertEqual(drawn, "0")
        let woke = await event("herdr-busy", HerdrClock.wakeEvent)
        XCTAssertGreaterThan(woke.wake ?? 0, 1e6, "what waits is due in a day at most, and asked again then")
        let after = try await words("herdr-busy")
        XCTAssertEqual(after, "16")
    }

    func testInitsCommandsAndWritesAreAnEventsAndTheAgentsOrderGoesWithAPress() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { exec, setAgentOrder } from "herdr";
        export default class Starts extends View {
          init(props, cx) {
            localStorage.setItem("seen", "1");
            cx.spawn(async () => { try { await exec("git", ["status"]); } catch (e) { this.error = e.message; } });
          }
          render() { setAgentOrder(["t2", "t1"]); return div().id("a").on_click(() => {}).child(this.error ?? "waiting"); }
        }
        """#
        let loaded = await load("herdr-starts", main)
        XCTAssertEqual(loaded.status, .ok, loaded.error ?? "")
        let started = await event("herdr-starts", HerdrClock.startEvent)
        let effects = try ModEffect.read(started.effects).get()
        XCTAssertEqual(effects.map(\.kind), ["store.set", "herdr.exec"], "a real write, and the command asked for")
        XCTAssertEqual(effects.last?.args["argv"], .array([.string("git"), .string("status")]))
        // A second start makes nothing again.
        let again = await event("herdr-starts", HerdrClock.startEvent)
        XCTAssertEqual(try ModEffect.read(again.effects).get().count, 0)
        guard case .tree(let tree, _, _) = await client.render(part: "herdr-starts", data: "{}") else { return XCTFail("it didn't draw") }
        let press = try XCTUnwrap(tree["onPress"]?.string)
        var runs = try ModEffect.read(await event("herdr-starts", press).effects).get().filter { $0.kind == "run" }
        XCTAssertEqual(runs.map { $0.args["name"]?.string }, ["agents.order"])
        XCTAssertEqual(runs.first?.args["args"]?["tabs"], .array([.string("t2"), .string("t1")]))
        _ = try await words("herdr-starts")
        runs = try ModEffect.read(await event("herdr-starts", press).effects).get().filter { $0.kind == "run" }
        XCTAssertEqual(runs.count, 0, "the same order isn't sent twice")
    }

    /// herdr's own mods with timers (`TEST_RUNNER_HERDR_BUILTINS=<herdr-app's mods>`): init runs in Coral's start and
    /// asks for its git reads, the timers say when they are due, and what a wake costs (the runner's event and the
    /// draw after it), for docs/36 §21's 50 ms.
    func testHerdrsOwnTimersWake() async throws {
        guard let root = ProcessInfo.processInfo.environment["HERDR_BUILTINS"] else { throw XCTSkip("no HERDR_BUILTINS folder") }
        let fm = FileManager.default
        for name in ["spaces", "changes", "agents"] {
            let id = "herdr-wake-" + name, dir = URL(fileURLWithPath: root).appendingPathComponent(name)
            var files = ["\(id)/view.js": HerdrMod.entry]
            for url in (fm.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? [] where ["js", "mjs"].contains(url.pathExtension) {
                files["\(id)/\(url.path.dropFirst(dir.path.count + 1))"] = try String(contentsOf: url, encoding: .utf8)
            }
            let loaded = await client.load(part: id, entry: "\(id)/view.js", files: files)
            XCTAssertEqual(loaded.status, .ok, "\(name): \(loaded.error ?? "")")
            let live = HerdrRunnerTests.liveData
            let started = await event(id, HerdrClock.startEvent, data: live)
            let asked = try ModEffect.read(started.effects).get().filter { $0.kind == "herdr.exec" }.map { $0.args["argv"]?.array?.compactMap(\.string).joined(separator: " ") ?? "" }
            print("HERDR-WAKE \(name) start: wake \(started.wake.map { String($0) } ?? "none"), asks \(asked)")
            // `changes` doesn't draw yet (Scrollbar.vertical is S2's): its start is what is checked here.
            let draws = await client.render(part: id, data: live)
            guard case .tree = draws else {
                print("HERDR-WAKE \(name) doesn't draw yet: \(draws)")
                if name == "changes" { XCTAssertTrue(asked.contains("git rev-parse --show-toplevel"), "\(asked)") }
                await client.unload(part: id)
                continue
            }
            var costs: [Double] = []
            var next = started.wake
            for _ in 0..<20 {
                if let drawn = await client.takeWake(id) { next = drawn }
                guard let ms = next, ms < 1000 else { break }
                try await Task.sleep(for: .milliseconds(max(ms, 50)))  // lint: allow sleep-then-assert: the mod's own timer is due by then
                let t0 = ContinuousClock.now
                let woke = await event(id, HerdrClock.wakeEvent, data: live)
                _ = try await words(id, data: live)
                costs.append(Double((ContinuousClock.now - t0).components.attoseconds) / 1e15)
                next = woke.wake
            }
            costs.sort()
            if !costs.isEmpty { print("HERDR-WAKE \(name) wake+draw ms: p50 \(costs[costs.count / 2]) p95 \(costs[min(costs.count - 1, costs.count * 95 / 100)]) n \(costs.count)") }
            if name == "changes" { XCTAssertTrue(asked.contains("git rev-parse --show-toplevel"), "\(asked)") }
            if name == "spaces" { XCTAssertFalse(costs.isEmpty, "its 250 ms timer wakes it") }
            await client.unload(part: id)
        }
    }
}

/// The app's side: a copy is woken when its entry says, no sooner than the floor, only while it may run.
@MainActor
final class HerdrClockTests: XCTestCase {
    private var clock: HerdrClock!
    private var fired: [String] = []
    private var firedAt: [ContinuousClock.Instant] = []
    private var shown = true
    private var waiting = false

    override func setUp() async throws {
        clock = HerdrClock()
        fired = []
        shown = true
        waiting = false
        clock.mayRun = { [unowned self] _ in shown }
        clock.busy = { [unowned self] _ in waiting }
        clock.fire = { [unowned self] in
            fired.append($0)
            firedAt.append(.now)
            // As the wake's reply does: nothing more due.
            clock.said($0, wake: nil)
        }
    }

    private func settle(_ ms: Int = 120) async throws {
        try await Task.sleep(for: .milliseconds(ms))  // lint: allow sleep-then-assert: the clock's own wait is in real time
    }

    func testItWakesWhenDueAndNoSoonerThanTheFloor() async throws {
        clock.said("a", wake: 0)
        try await settle(30)
        XCTAssertEqual(fired, ["a"])
        clock.said("a", wake: 0)
        clock.said("a", wake: 0)
        while fired.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThanOrEqual(firedAt[1] - firedAt[0], .milliseconds(49), "the floor")
        clock.said("a", wake: nil)
        try await settle()
        XCTAssertEqual(fired.count, 2, "nothing due, no clock")
        XCTAssertFalse(clock.ticking("a"))
    }

    func testHiddenItWaitsAndShownAgainItWakesOnce() async throws {
        shown = false
        clock.said("a", wake: 10)
        try await settle()
        XCTAssertEqual(fired, [])
        XCTAssertTrue(clock.isDue("a"))
        XCTAssertFalse(clock.ticking("a"), "no clock while hidden: no wakeups")
        shown = true
        clock.sync()
        try await settle()
        XCTAssertEqual(fired, ["a"])
    }

    func testBusyItTriesAgainAndForgottenItNeverWakes() async throws {
        waiting = true
        clock.said("a", wake: 0)
        try await settle()
        XCTAssertEqual(fired, [])
        XCTAssertTrue(clock.ticking("a"), "tried again a floor later")
        waiting = false
        try await settle()
        XCTAssertEqual(fired, ["a"])
        // A wake whose reply never comes is sent again a gap later.
        clock.fire = { [unowned self] in fired.append($0) }
        clock.said("d", wake: 0)
        try await settle(130)
        XCTAssertGreaterThanOrEqual(fired.filter { $0 == "d" }.count, 2)
        clock.forget("d")
        fired = ["a"]
        clock.said("b", wake: 20)
        clock.forget("b")
        try await settle()
        XCTAssertEqual(fired, ["a"])
        XCTAssertTrue(clock.needsStart("c"))
        XCTAssertFalse(clock.needsStart("c"))
        clock.forget("c")
        XCTAssertTrue(clock.needsStart("c"), "started over: init again")
    }

    func testAReservedNameIsNoViewsEvent() {
        XCTAssertFalse(PartsManager.isEventName(HerdrClock.wakeEvent))
        XCTAssertFalse(PartsManager.isEventName(HerdrClock.startEvent))
        XCTAssertFalse(PartsManager.isEventName("herdr.anything"))
        XCTAssertTrue(PartsManager.isEventName("herdrish"))
    }
}
