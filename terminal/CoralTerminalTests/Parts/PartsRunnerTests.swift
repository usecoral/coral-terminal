import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal
import TerminalKit

/// P2.2 (docs/36 §8): the real `coral-parts` service, sandboxed, reached the way the app reaches it.
/// Each test loads its own Parts under its own ids, so the tests share one service without sharing anything in it.
final class PartsRunnerTests: XCTestCase {
    private let client = PartsRunnerClient()

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    // MARK: The Parts

    /// docs/36 §8.2, as written.
    private static let board = """
    import { stack, row, text, button } from "coral/primitives";
    import { List } from "coral/list";
    import { PRCard } from "you/pr-card";

    export const data = {
      prs: { run: "gh pr list", parse: "json" },          // a declared power, results pushed
      agents: { subscribe: "agents", where: { project: "$project" } }
    };

    export function view({ prs, agents, theme, me }) {
      return stack({ gap: 10 },
        row({ gap: 8 }, text("PR board", { style: "title" })),
        List(prs.map(p => PRCard({ number: p.number, title: p.title,
                                   checks: p.checks, author: p.author,
                                   onMerge: { action: "url.open", args: { url: p.url } } })))
      );
    }
    """

    /// A block of the user's own: plain code that draws with primitives.
    private static let card = """
    import { row, text, button } from "coral/primitives";
    export function PRCard({ number, title, checks, author, onMerge }) {
      return row({ key: "pr-" + number, gap: 6 },
        text("#" + number), text(title), text(author, { style: "initials" }),
        checks.includes("fail") && text("failing", { color: "error" }),
        button("Merge", { action: onMerge }));
    }
    """

    /// Keeps a count in its state; misbehaves when its data says so.
    private static let counter = """
    import { stack, text, button } from "coral/primitives";
    export const state = { count: 0 };
    export function onEvent(name, payload, state) {
      if (name === "add") return { ...state, count: state.count + (payload?.by ?? 1) };
      if (name === "key") return { ...state, key: payload.key };
      if (name === "pointer") return { ...state, x: payload.x };
      if (name === "hang") for (;;) {}
      if (name === "log") console.log("count is", state.count);
    }
    export function view({ state, loop, grow, huge, fail }) {
      if (loop) for (;;) {}
      if (grow) { const all = []; for (;;) all.push(new Array(1000).fill("x")); }
      if (fail) throw new Error("no " + fail);
      if (huge) return stack({}, Array.from({ length: huge }, (_, i) => text("row " + i)));
      return stack({ gap: 4 },
        text("count " + state.count + (state.key ? " key " + state.key : "") + (state.x ? " x " + state.x : "")),
        button("Add", { onPress: "add" }),
        stack({ key: "pad", pointer: true }),
        stack({ key: "plain" }));
    }
    """

    private func load(_ id: String, _ source: String, blocks: [String: String] = [:], file: StaticString = #filePath,
                      line: UInt = #line) async -> RunnerReply {
        let reply = await client.load(part: id, entry: "\(id)/view.js", files: ["\(id)/view.js": source].merging(blocks) { $1 })
        return reply
    }

    private func tree(_ id: String, _ data: String = "{}", file: StaticString = #filePath, line: UInt = #line) async throws -> PartNode {
        await client.setPacing(.zero)
        let drawn = await client.render(part: id, data: data)
        guard case .tree(let tree, _, _) = drawn else {
            XCTFail("\(id) did not draw: \(drawn)", file: file, line: line)
            throw CancellationError()
        }
        return tree
    }

    private func failure(_ id: String, _ data: String) async -> RunnerReply? {
        await client.setPacing(.zero)
        if case .failed(let reply, _) = await client.render(part: id, data: data) { return reply }
        return nil
    }

    private func label(_ tree: PartNode) -> String? { tree.children.first?["text"]?.string }

    // MARK: Done when: a test Part renders a tree

    func testTheDocsPartDrawsATree() async throws {
        let loaded = await load("board", Self.board, blocks: ["you/pr-card": Self.card])
        XCTAssertEqual(loaded.status, .ok, loaded.error ?? "")
        XCTAssertEqual(loaded.handlesEvents, false)
        // What it asks to read comes back as data, for the broker to decide on (P2.4).
        let asked = try XCTUnwrap(RunnerCoding.decode(JSONValue.self, from: Data(try XCTUnwrap(loaded.data).utf8)))
        XCTAssertEqual(asked["prs"]?["run"]?.string, "gh pr list")
        XCTAssertEqual(asked["agents"]?["subscribe"]?.string, "agents")

        let prs = #"{"prs":[{"number":12,"title":"Fix the bell","checks":["pass"],"author":"LP","url":"https://example.com/12"},"#
            + #"{"number":13,"title":"Add Parts","checks":["pass","fail"],"author":"YA","url":"https://example.com/13"}],"agents":[]}"#
        let tree = try await tree("board", prs)
        XCTAssertEqual(tree.type, "stack")
        XCTAssertEqual(tree["gap"], .number(10))
        XCTAssertEqual(tree.children.map(\.type), ["row", "coral/list"])
        XCTAssertEqual(tree.children[0].children.first, PartNode("text", props: ["text": .string("PR board"), "style": .string("title")]))
        let cards = tree.children[1].children
        XCTAssertEqual(cards.map(\.key), ["pr-12", "pr-13"], "the user's block drew with primitives, keyed")
        XCTAssertEqual(cards[0].children.map(\.type), ["text", "text", "text", "button"])
        XCTAssertEqual(cards[1].children.map(\.type), ["text", "text", "text", "text", "button"], "a false child is dropped, a real one kept")
        // A handler is an action by name, never code.
        XCTAssertEqual(PartAction(cards[0].children.last?["action"]), PartAction("url.open", args: ["url": .string("https://example.com/12")]))
        try await assertEqual(await client.lastTree(of: "board"), tree)
    }

    func testStateLivesBetweenDrawsAndEventsChangeIt() async throws {
        let loaded = await load("counter", Self.counter)
        XCTAssertEqual(loaded.status, .ok, loaded.error ?? "")
        XCTAssertEqual(loaded.handlesEvents, true)
        try await assertEqual(label(try await tree("counter")), "count 0")
        var reply = await client.event(part: "counter", .named("add"))
        XCTAssertEqual(reply.status, .ok)
        reply = await client.event(part: "counter", .named("add"), payload: #"{"by":5}"#)
        XCTAssertEqual(reply.status, .ok)
        try await assertEqual(label(try await tree("counter")), "count 6")
        // A `state` in the data can't replace the Part's own.
        try await assertEqual(label(try await tree("counter", #"{"state":{"count":99}}"#)), "count 6")
        // console.log comes back with the call; nothing returned keeps the state.
        reply = await client.event(part: "counter", .named("log"))
        XCTAssertEqual(reply.log, "count is 6\n")
        try await assertEqual(label(try await tree("counter")), "count 6")
        // Values that are not JSON are the caller's mistake: refused, and the Part is not blamed.
        reply = await client.event(part: "counter", .named("add"), payload: "{by:")
        XCTAssertEqual(reply.status, .refused)
        XCTAssertNil(reply.restarted)
        try await assertEqual(label(try await tree("counter")), "count 6")
    }

    // MARK: Done when: an infinite loop is stopped within 50 ms of view() time and restarted

    func testAnEndlessLoopIsStoppedAndThePartStartsFresh() async throws {
        _ = await load("looper", Self.counter)
        _ = await load("bystander", Self.counter)
        _ = await client.event(part: "looper", .named("add"))
        _ = await client.event(part: "bystander", .named("add"))
        try await assertEqual(label(try await tree("looper")), "count 1")

        let stopped = try await unwrap(await failure("looper", #"{"loop":true}"#))
        XCTAssertEqual(stopped.status, .timeout)
        let ms = try XCTUnwrap(stopped.ms)
        XCTAssertGreaterThanOrEqual(ms, RunnerLimits.callBudgetMs)
        XCTAssertLessThan(ms, RunnerLimits.callBudgetMs + 15, "stopped \(ms) ms in")
        XCTAssertEqual(stopped.restarted, true)
        // The window keeps the last tree it drew.
        if case .failed(_, let last) = await client.render(part: "looper", data: #"{"loop":true}"#) {
            XCTAssertEqual(last.flatMap(label), "count 1")
        } else {
            XCTFail("the second loop must fail too")
        }
        // Started again alone: its state is back to its start, the other Part's is untouched.
        try await assertEqual(label(try await tree("looper")), "count 0")
        try await assertEqual(label(try await tree("bystander")), "count 1")
        // The same limit holds for an event handler.
        let hung = await client.event(part: "bystander", .named("hang"))
        XCTAssertEqual(hung.status, .timeout)
    }

    func testThreeFailuresInAMinuteTurnAPartOff() async throws {
        _ = await load("flaky", Self.counter)
        var reply = try await unwrap(await failure("flaky", #"{"fail":"one"}"#))
        XCTAssertEqual(reply.status, .exception)
        XCTAssertEqual(reply.error, "Error: no one")
        XCTAssertEqual(reply.restarted, true)
        reply = try await unwrap(await failure("flaky", #"{"fail":"two"}"#))
        XCTAssertEqual(reply.restarted, true)
        try await assertEqual(label(try await tree("flaky")), "count 0", "twice is not three")
        reply = try await unwrap(await failure("flaky", #"{"fail":"three"}"#))
        XCTAssertEqual(reply.status, .disabled)
        XCTAssertEqual(reply.error, "turned off: it failed 3 times in a minute. Last: Error: no three")
        reply = try await unwrap(await failure("flaky", "{}"))
        XCTAssertEqual(reply.status, .disabled, "off until it is loaded again")
        try await assertNotNil(await client.offReason(of: "flaky"))
        // Off stays off through a fresh runner: the app remembers, the runner's own count is gone with its process.
        await client.shedMemory()
        try await assertEqual(await failure("flaky", "{}")?.status, .disabled)
        try await assertEqual((await load("flaky", Self.counter)).status, .ok)
        try await assertEqual(label(try await tree("flaky")), "count 0")
    }

    func testAPartThatKeepsAllocatingIsStoppedAtItsCap() async throws {
        _ = await load("hog", Self.counter)
        _ = await load("neighbor", Self.counter)
        let before = try await unwrap(await client.stats())
        let stopped = try await unwrap(await failure("hog", #"{"grow":true}"#))
        XCTAssertEqual(stopped.status, .memory)
        XCTAssertEqual(stopped.restarted, true)
        try await assertEqual(label(try await tree("neighbor")), "count 0", "the others keep drawing")
        let after = try await unwrap(await client.stats())
        XCTAssertEqual(after.pid, before.pid, "one Part's cap is not the runner's end")
        XCTAssertLessThan(try XCTUnwrap(after.parts["hog"]), 2 * 1024 * 1024, "the fresh copy's heap is small again")
        XCTAssertLessThan(after.footprint, before.footprint + UInt64(RunnerLimits.memoryBytes) + 16 * 1024 * 1024)
    }

    func testATreeOverTheLimitIsCutNotRefused() async throws {
        _ = await load("long", Self.counter)
        let tree = try await tree("long", #"{"huge":5000}"#)
        XCTAssertEqual(tree.count, PartTreeLimits().nodes)
        XCTAssertEqual(tree.children.last?.type, PartTree.cutType)
    }

    /// The engine's own stop can be dodged: a promise's constructor swallows it, and some native calls never look
    /// at the clock. Then the runner's watchdog ends the whole process, says whose call it was, and the app loads
    /// the others again. Twice in a minute turns that Part off.
    func testAPartThatDodgesTheStopEndsTheRunnerAndIsTurnedOff() async throws {
        let source = """
        import { text } from "coral/primitives";
        export const state = { n: 0 };
        export function onEvent(name, payload, state) { return { n: state.n + 1 }; }
        export function view({ state, dodge, join }) {
          if (dodge) for (;;) { new Promise(() => { for (;;) {} }); }
          if (join) { const a = []; a.length = 4294967295; a.join(""); }
          return text("n " + state.n);
        }
        """
        try await assertEqual((await load("dodger", source)).status, .ok)
        try await assertEqual((await load("witness", Self.counter)).status, .ok)
        _ = await client.event(part: "witness", .named("add"))
        let old = try await unwrap(await client.stats()).pid

        let started = Date()
        let first = try await unwrap(await failure("dodger", #"{"dodge":true}"#))
        XCTAssertEqual(first.status, .timeout)
        XCTAssertEqual(first.runnerEnded, true)
        // The watchdog fired at the budget plus its grace; the rest of the wait is launchd starting the next process.
        print("dodging the stop: the reply came after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        // The others are loaded into the fresh process (their state starts over), and this Part still draws.
        try await assertEqual(label(try await tree("witness")), "count 0")
        try await assertNotEqual(try await unwrap(await client.stats()).pid, old)
        try await assertEqual(try await tree("dodger")["text"]?.string, "n 0")

        // A native loop that never looks at the clock: the second time in a minute, so the Part is turned off.
        let second = try await unwrap(await failure("dodger", #"{"join":true}"#))
        XCTAssertEqual(second.status, .disabled)
        XCTAssertEqual(second.error, "turned off: the runner had to restart 2 times in a minute while running it")
        try await assertEqual(await failure("dodger", "{}")?.status, .disabled)
        try await assertEqual(label(try await tree("witness")), "count 0", "the others draw on")
        try await assertNotNil(try await unwrap(await client.stats()).parts["witness"])
        // Loading it again turns it on.
        try await assertEqual((await load("dodger", source)).status, .ok)
        try await assertEqual(try await tree("dodger")["text"]?.string, "n 0")
    }

    func testATreeThatCostsTooMuchIsAFailureNotADraw() async throws {
        let source = """
        const o = {}, row = Array(1000).fill(o), all = Array(1985).fill(row);
        export const view = ({ small }) => ({ type: "stack", props: { a: small ? Array(120).fill(row) : all }, children: [] });
        """
        try await assertEqual((await load("bomb", source)).status, .ok)
        // 120,000 values hidden in one prop (few enough to encode in time on a slow machine): over the tree's limit, said so at once, and counted against the Part.
        var reply = try await unwrap(await failure("bomb", #"{"small":true}"#))
        XCTAssertEqual(reply.status, .tooLarge)
        XCTAssertEqual(reply.restarted, true)
        // Two million: the stringify alone is past the time limit. Stopped either by the engine, soon, or, when the
        // engine's stop comes too late (CI's slower Mac), by the watchdog, which ends the runner and says so, untimed.
        reply = try await unwrap(await failure("bomb", "{}"))
        XCTAssertTrue([.timeout, .tooLarge].contains(reply.status), "\(reply.status)")
        if reply.runnerEnded == true {
            XCTAssertEqual(reply.status, .timeout, "the watchdog's stop")
        } else {
            XCTAssertLessThan(try XCTUnwrap(reply.ms), 400)
        }
    }

    func testImportIsForLoadingOnly() async throws {
        let source = """
        import { text } from "coral/primitives";
        export async function view() {
          try { await import("late/more.js"); return text("imported"); } catch (e) { return text(e.name + ": " + e.message); }
        }
        """
        let reply = await client.load(part: "late", entry: "late/view.js", files: ["late/view.js": source, "late/more.js": "export const x = 1;"])
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        try await assertEqual(try await tree("late")["text"]?.string, "ReferenceError: import() is not available: 'late/more.js'")
    }

    // MARK: What a Part can't do

    func testAPartHasNoWayToTurnTextIntoCodeOrReachOut() async throws {
        let probes: [(String, String)] = [
            ("eval", #"eval("1+1")"#),
            ("function", #"new Function("return 1")()"#),
            ("constructor", #"(function(){}).constructor("return 1")()"#),
            ("fetch", #"fetch("https://example.com")"#),
            ("timeout", "setTimeout(() => {}, 1)"),
            ("xhr", "new XMLHttpRequest()"),
            ("require", #"require("fs")"#),
            ("process", "process.env"),
            ("std", "std.open('/etc/passwd')"),
            ("globalfs", "os.readdir('/')"),
        ]
        for (name, code) in probes {
            let source = """
            import { text } from "coral/primitives";
            export function view() { let got; try { got = String(\(code)); } catch (e) { got = "threw " + e.name; } return text(got); }
            """
            try await assertEqual((await load("probe-\(name)", source)).status, .ok)
            let got = try await tree("probe-\(name)")["text"]?.string ?? ""
            XCTAssertTrue(got.hasPrefix("threw "), "\(code) gave \(got)")
        }
    }

    func testImportsReachOnlyCoralAndWhatWasSent() async throws {
        // herdr's standard modules (P8.9) are Coral's stand-ins: they load, and every call that would reach the machine
        // refuses, so nothing outside Coral and what was sent is reached that way either.
        for standIn in ["fs", "node:fs"] {
            let reply = await load("importer", "import { readFileSync } from \"\(standIn)\";\nexport const view = () => { readFileSync(\"/etc/passwd\"); return null; };")
            XCTAssertEqual(reply.status, .ok, standIn)
            await client.setPacing(.zero)
            guard case .failed(let failed, _) = await client.render(part: "importer", data: "{}") else { XCTFail("\(standIn) read a file"); continue }
            XCTAssertTrue(failed.error?.contains("needs a power") == true, "\(standIn): \(failed.error ?? "")")
        }
        for bad in ["std", "../../secret.js", "/etc/passwd", "https://example.com/x.js", "other/view.js",
                    "coral/../../x", "./missing.js"] {
            let reply = await load("importer", "import x from \"\(bad)\";\nexport const view = () => null;")
            XCTAssertEqual(reply.status, .exception, bad)
            XCTAssertTrue(reply.error?.contains("import not allowed") == true, "\(bad): \(reply.error ?? "")")
        }
        // Its own files by relative name, and Coral's block modules.
        let reply = await client.load(part: "split", entry: "split/view.js", files: [
            "split/view.js": "import { title } from \"./words.js\";\nimport Stat, { Stat as Same } from \"coral/stat\";\n"
                + "export const view = () => Stat({ value: Same === Stat ? 1 : 0, label: title });",
            "split/words.js": "export const title = \"working\";",
        ])
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        try await assertEqual(try await tree("split"), PartNode("coral/stat", props: ["value": .number(1), "label": .string("working")]))
        // Nothing a Part sends can stand in for one of Coral's modules.
        let fake = await client.load(part: "fake", entry: "fake/view.js", files: [
            "fake/view.js": "export const view = () => null;", "coral/primitives": "export const text = () => 'mine';",
        ])
        XCTAssertEqual(fake.status, .refused)
        let wrongName = await client.load(part: "wrong", entry: "other/view.js", files: ["other/view.js": "export const view = () => null;"])
        XCTAssertEqual(wrongName.status, .refused)
    }

    func testALoadThatMisbehavesIsStoppedToo() async throws {
        var reply = await load("slow-start", "for (;;) {}\nexport const view = () => null;")
        XCTAssertEqual(reply.status, .timeout)
        reply = await load("no-view", "export const data = {};")
        XCTAssertEqual(reply.status, .exception)
        XCTAssertEqual(reply.error, "no-view/view.js must export a function named view")
        reply = await load("syntax", "export function view( {")
        XCTAssertEqual(reply.status, .exception)
        reply = await load("not-a-node", "export const view = () => ({ hello: 1 });")
        XCTAssertEqual(reply.status, .ok)
        try await assertEqual(await failure("not-a-node", "{}")?.error, "view() must return a node made with coral/primitives or a block")
        try await assertEqual(await failure("slow-start", "{}")?.status, .unknownPart, "a Part that didn't load is not held")
        try await assertEqual(await failure("never-loaded", "{}")?.status, .unknownPart)
    }

    func testAnAsyncHandlerAnswersWithWhatItResolvesTo() async throws {
        let source = """
        import { text } from "coral/primitives";
        export const state = { n: 1 };
        export async function onEvent(name, payload, state) {
          if (name === "wait") await new Promise(() => {});
          if (name === "reject") throw new Error("no");
          return { n: state.n + 1 };
        }
        export async function view({ state }) { return text("n " + (await state.n)); }
        """
        try await assertEqual((await load("later", source)).status, .ok)
        try await assertEqual((await client.event(part: "later", .named("add"))).status, .ok)
        try await assertEqual(try await tree("later")["text"]?.string, "n 2", "the state is what the promise resolved to, not {}")
        let rejected = await client.event(part: "later", .named("reject"))
        XCTAssertEqual(rejected.status, .exception)
        XCTAssertEqual(rejected.error, "Error: no")
        let waiting = await client.event(part: "later", .named("wait"))
        XCTAssertEqual(waiting.status, .exception)
        XCTAssertEqual(waiting.error, "it waits for something that never comes (a Part has no timers and no network)")
    }

    /// Nesting past the compiler's stack is a limit, told as one: never "SyntaxError: RangeError" (code review of
    /// 95210417).
    func testNestingPastTheCompilersStackIsALimit() async throws {
        let parens = "export const x = " + String(repeating: "(", count: 10_000) + "1" + String(repeating: ")", count: 10_000)
            + ";\nexport const view = () => null;"
        let reply = await load("deep-parens", parens)
        XCTAssertEqual(reply.status, .tooLarge, reply.error ?? "")
        XCTAssertTrue(reply.error?.contains("nested too deeply") == true, reply.error ?? "")
        XCTAssertFalse(reply.error?.contains("SyntaxError") == true, reply.error ?? "")
        XCTAssertNotEqual(reply.runnerEnded, true)
        // 3,400 nested classes: a 61 KB file the 4 MB compiler took and grew to 670 MB for.
        let classes = "export " + String(repeating: "class A { m() { ", count: 3_400) + String(repeating: "}}", count: 3_400)
            + "\nexport const view = () => null;"
        let start = Date()
        let deep = await load("deep-classes", classes)
        XCTAssertEqual(deep.status, .tooLarge, deep.error ?? "")
        XCTAssertTrue(deep.error?.contains("nested too deeply") == true, deep.error ?? "")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "refused at the compiler's stack, not after growing")
        // The overflow stays the error: the parser's "missing formal parameter" after it said the code was wrong.
        let functions = "export " + String(repeating: "function a() { ", count: 1_600) + String(repeating: "}", count: 1_600)
            + "\nexport const view = () => null;"
        let nested = await load("deep-functions", functions)
        XCTAssertEqual(nested.status, .tooLarge, nested.error ?? "")
        XCTAssertTrue(nested.error?.contains("nested too deeply") == true, nested.error ?? "")
    }

    /// Functions nested deeper than the Part's own stack reads back are a limit too, not a RangeError of the code's.
    func testFunctionsNestedTooDeepToLoadAreALimit() async throws {
        let arrows = "export const f = " + String(repeating: "() => ", count: 700) + "1;\nexport const view = () => null;"
        let reply = await load("deep-arrows", arrows)
        XCTAssertEqual(reply.status, .tooLarge, reply.error ?? "")
        XCTAssertTrue(reply.error?.contains("nested too deeply") == true, reply.error ?? "")
        XCTAssertFalse(reply.error?.contains("RangeError") == true, reply.error ?? "")
        let shallow = "export const f = " + String(repeating: "() => ", count: 300) + "1;\nexport const view = () => null;"
        try await assertEqual((await load("deep-arrows", shallow)).status, .ok)
    }

    /// A file built to make the compiler grow (each nested function is a few hundred bytes of bytecode) is stopped at
    /// the compiler's own limit, not at the service's memory: 500 KB of it grew the compile past 512 MB.
    func testACompileThatGrowsTooLargeIsStopped() async throws {
        var source = "export const view = () => null;\n"
        var index = 0
        while source.utf8.count < 500 * 1024 {
            source += "export const f\(index) = " + String(repeating: "(a) => ", count: 600) + "a;\n"
            index += 1
        }
        let before = try await unwrap(await client.stats())
        let reply = await load("grower", source)
        XCTAssertEqual(reply.status, .tooLarge, reply.error ?? "")
        XCTAssertTrue(reply.error?.contains("memory limit") == true, reply.error ?? "")
        let after = try await unwrap(await client.stats())
        XCTAssertEqual(after.pid, before.pid, "a stopped compile is not the runner's end")
        try await assertEqual((await load("grower", "export const view = () => null;")).status, .ok)
    }

    func testALongChainOfFilesIsRefusedBeforeTheEngineFollowsIt() async throws {
        var files = ["chain/view.js": "import \"./f0.js\";\nexport const view = () => null;"]
        for index in 0..<200 { files["chain/f\(index).js"] = index < 199 ? "import \"./f\(index + 1).js\";" : "export const end = 1;" }
        let reply = await client.load(part: "chain", entry: "chain/view.js", files: files)
        XCTAssertEqual(reply.status, .tooLarge)
        XCTAssertEqual(reply.error, "a mod is at most 64 files and 512 KB")
        // The longest chain allowed loads, and the runner is still the same process.
        let before = try await unwrap(await client.stats()).pid
        files = ["chain/view.js": "import \"./f0.js\";\nexport const view = () => null;"]
        for index in 0..<63 { files["chain/f\(index).js"] = index < 62 ? "import \"./f\(index + 1).js\";" : "export const end = 1;" }
        try await assertEqual((await client.load(part: "chain", entry: "chain/view.js", files: files)).status, .ok)
        try await assertEqual(try await unwrap(await client.stats()).pid, before)
    }

    func testTheRunnerIsRestartedOnlyWhenItHoldsMoreThanItsParts() {
        let mb = 1024 * 1024
        func stats(footprint: Int, parts: [Int]) -> RunnerStats {
            RunnerStats(pid: 1, footprint: UInt64(footprint * mb), baseFootprint: UInt64(3 * mb),
                        parts: Dictionary(uniqueKeysWithValues: parts.enumerated().map { ("p\($0)", $1 * mb) }))
        }
        // Ten Parts that each hold 5 MB are a healthy runner, not one to restart.
        XCTAssertFalse(PartsRunnerClient.holdsTooMuch(stats(footprint: 55, parts: Array(repeating: 5, count: 10))))
        // The same Parts and 35 MB nobody holds: a reset Part's pages, not handed back.
        XCTAssertTrue(PartsRunnerClient.holdsTooMuch(stats(footprint: 90, parts: Array(repeating: 5, count: 10))))
        XCTAssertFalse(PartsRunnerClient.holdsTooMuch(stats(footprint: 30, parts: [])))
        XCTAssertTrue(PartsRunnerClient.holdsTooMuch(stats(footprint: 40, parts: [1])))
    }

    func testARunnerThatEndedWhileIdleIsNoticedFromItsReply() async throws {
        _ = await load("idle-a", Self.counter)
        _ = await load("idle-b", Self.counter)
        _ = try await tree("idle-a")
        // Its process ends with nobody told (a crash between draws): the next request reaches an empty one.
        let reply = await client.sendRaw(.quit)
        XCTAssertEqual(reply.status, .ok)
        try await Task.sleep(for: .milliseconds(300))
        try await assertEqual(label(try await tree("idle-b")), "count 0", "loaded again, then drawn, in one call")
        try await assertNotNil(try await unwrap(await client.stats()).parts["idle-a"])
        // An unloaded Part stays unloaded through a restart.
        await client.unload(part: "idle-a")
        _ = await client.sendRaw(.quit)
        try await Task.sleep(for: .milliseconds(300))
        _ = try await tree("idle-b")
        let parts = try await unwrap(await client.stats()).parts
        XCTAssertNil(parts["idle-a"])
        XCTAssertNotNil(parts["idle-b"])
    }

    // MARK: Keys and the pointer (docs/36 §9.1, §9.6)

    func testKeysReachOnlyThePartWithFocus() async throws {
        _ = await load("focused", Self.counter)
        _ = await load("other", Self.counter)
        var reply = await client.event(part: "focused", .key, payload: #"{"key":"j"}"#)
        XCTAssertEqual(reply.status, .refused, "nothing has focus yet")
        await client.focus(part: "focused")
        reply = await client.event(part: "focused", .key, payload: #"{"key":"j"}"#)
        XCTAssertEqual(reply.status, .ok)
        try await assertEqual(label(try await tree("focused")), "count 0 key j")
        reply = await client.event(part: "other", .key, payload: #"{"key":"j"}"#)
        XCTAssertEqual(reply.status, .refused)
        XCTAssertEqual(reply.error, "this mod's slot does not have focus")
        try await assertEqual(label(try await tree("other")), "count 0")
        // A Part can't be handed a key under another event's name either.
        reply = await client.event(part: "other", .named("key"), payload: #"{"key":"j"}"#)
        XCTAssertEqual(reply.status, .refused)
        await client.focus(part: nil)
        reply = await client.event(part: "focused", .key, payload: #"{"key":"k"}"#)
        XCTAssertEqual(reply.status, .refused)
    }

    func testThePointerReachesOnlyANodeThatAsked() async throws {
        _ = await load("pointed", Self.counter)
        var reply = await client.event(part: "pointed", .pointer(node: "pad"), payload: #"{"kind":"move","x":0.5,"y":0.5}"#)
        XCTAssertEqual(reply.status, .refused, "nothing drawn yet, so no node has asked")
        _ = try await tree("pointed")
        reply = await client.event(part: "pointed", .pointer(node: "plain"), payload: #"{"kind":"move","x":0.5,"y":0.5}"#)
        XCTAssertEqual(reply.status, .refused)
        reply = await client.event(part: "pointed", .pointer(node: "pad"), payload: #"{"kind":"move","x":0.5,"y":0.5}"#)
        XCTAssertEqual(reply.status, .ok)
        try await assertEqual(label(try await tree("pointed")), "count 0 x 0.5")
    }

    // MARK: Done when: the service has no network (a fetch attempt fails at the OS level)

    func testTheServiceIsSandboxedWithNoNetworkAndNoHome() async throws {
        for service in PartsRunnerClient.Service.allCases {
            let probe = try await unwrap(await client.probe(of: service))
            // Refused by the system, from inside the service's own process.
            XCTAssertEqual(probe["connect"], "EPERM", "a TCP connection to a public address (\(service))")
            XCTAssertNotEqual(probe["resolve"], "ok", "a DNS lookup (\(service))")
            XCTAssertEqual(probe["readHome"], "EPERM", "reading a file in the home folder (\(service))")
            XCTAssertEqual(probe["listHome"], "EPERM")
            XCTAssertEqual(probe["writeHome"], "EPERM")
            XCTAssertEqual(probe["writeTmp"], "EPERM")
            print("\(service.bundle) sandbox probe: \(probe.sorted { $0.key < $1.key })")

            // And why: App Sandbox on, and not one other entitlement.
            let bundle = try XCTUnwrap(Bundle.main.builtInPlugInsURL?.deletingLastPathComponent()
                .appendingPathComponent("XPCServices/\(service.bundle)"))
            let codesign = Process()
            codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            codesign.arguments = ["-d", "--entitlements", "-", "--xml", bundle.path]
            let out = Pipe()
            codesign.standardOutput = out
            codesign.standardError = Pipe()
            try codesign.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            codesign.waitUntilExit()
            let entitlements = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            XCTAssertEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, true)
            XCTAssertEqual(Set(entitlements.keys), ["com.apple.security.app-sandbox"], "no entitlement but the sandbox (\(service))")
        }
    }

    /// V1.6 (security audit): Coral's own pieces run in a process of their own, so a mod that broke out of the engine
    /// holds no process that draws or answers for them. A copy of one (`<id>.b.<key>`) goes with its piece.
    func testCoralsOwnPiecesRunInAProcessNoModIsIn() async throws {
        XCTAssertEqual(PartsRunnerClient.service(for: "coral-servers"), .own)
        XCTAssertEqual(PartsRunnerClient.service(for: "coral-tab-strip.b.w1"), .own)
        XCTAssertEqual(PartsRunnerClient.service(for: "pr-board"), .mods)
        XCTAssertEqual(PartsRunnerClient.service(for: "coral-serversx"), .mods, "only Coral's own ids, not a lookalike")
        _ = await load("coral-servers", Self.counter)
        _ = await load("visitor", Self.counter)
        _ = try await tree("coral-servers")
        _ = try await tree("visitor")
        let own = try await unwrap(await client.stats(of: .own))
        let mods = try await unwrap(await client.stats(of: .mods))
        XCTAssertNotEqual(own.pid, mods.pid, "two processes")
        XCTAssertNotNil(own.parts["coral-servers"])
        XCTAssertNil(own.parts["visitor"], "no mod's code in Coral's own pieces' process")
        XCTAssertNotNil(mods.parts["visitor"])
        XCTAssertNil(mods.parts["coral-servers"])
        // A build our team signed talks only to runners our team signed as themselves; an ad-hoc one relies on launchd.
        XCTAssertEqual(PartsRunnerClient.requirement(.own, hasTeam: true),
                       CodeRequirement.team(PartsRunnerClient.serviceName(.own)))
        XCTAssertNil(PartsRunnerClient.requirement(.mods, hasTeam: false))
        XCTAssertNotNil(CodeRequirement.validated(CodeRequirement.team(PartsRunnerClient.serviceName(.mods))))

        // One process ending leaves the other's Parts where they are.
        await client.shedMemory([.mods])
        let ownAfter = try await unwrap(await client.stats(of: .own))
        XCTAssertEqual(ownAfter.pid, own.pid)
        XCTAssertNotNil(ownAfter.parts["coral-servers"])
        await client.unload(part: "coral-servers")
        await client.unload(part: "visitor")
    }

    // MARK: The runner's own end (docs/36 §8.1)

    func testAFreshRunnerGetsEveryPartAgainAndTheLastTreeStays() async throws {
        _ = await load("survivor", Self.counter)
        _ = await client.event(part: "survivor", .named("add"))
        let before = try await tree("survivor")
        XCTAssertEqual(label(before), "count 1")
        let old = try await unwrap(await client.stats()).pid

        // The runner's process ends (as it does to shed memory, or in a crash).
        await client.shedMemory()
        try await assertEqual(await client.lastTree(of: "survivor"), before, "the window keeps drawing this meanwhile")
        // The next draw starts a fresh process and loads the Part again; its state starts over.
        try await assertEqual(label(try await tree("survivor")), "count 0")
        let fresh = try await unwrap(await client.stats())
        XCTAssertNotEqual(fresh.pid, old)
        XCTAssertNotNil(fresh.parts["survivor"])
    }

    func testDrawsOfOnePartAreSpacedAndTheLatestWins() async throws {
        _ = await load("paced", Self.counter)
        _ = try await tree("paced")
        await client.setPacing(.milliseconds(200))
        let client = client
        async let first = client.render(part: "paced", data: "{}")
        try await Task.sleep(for: .milliseconds(20))
        async let second = client.render(part: "paced", data: "{}")
        let results = await [first, second]
        XCTAssertEqual(results[0], .superseded, "overtaken while it waited")
        if case .tree = results[1] {} else { XCTFail("the latest draw runs") }
    }
}

// XCTest's assertions take plain autoclosures, which can't await; these twins can.

private func assertEqual<T: Equatable>(_ a: @autoclosure () async throws -> T, _ b: @autoclosure () async throws -> T,
                                       _ message: @autoclosure () -> String = "", file: StaticString = #filePath,
                                       line: UInt = #line) async throws {
    let (left, right) = (try await a(), try await b())
    XCTAssertEqual(left, right, message(), file: file, line: line)
}

private func assertNotEqual<T: Equatable>(_ a: @autoclosure () async throws -> T, _ b: @autoclosure () async throws -> T,
                                          _ message: @autoclosure () -> String = "", file: StaticString = #filePath,
                                          line: UInt = #line) async throws {
    let (left, right) = (try await a(), try await b())
    XCTAssertNotEqual(left, right, message(), file: file, line: line)
}

private func assertTrue(_ a: @autoclosure () async throws -> Bool, _ message: @autoclosure () -> String = "",
                        file: StaticString = #filePath, line: UInt = #line) async throws {
    let value = try await a()
    XCTAssertTrue(value, message(), file: file, line: line)
}

private func assertNotNil<T>(_ a: @autoclosure () async throws -> T?, _ message: @autoclosure () -> String = "",
                             file: StaticString = #filePath, line: UInt = #line) async throws {
    let value = try await a()
    XCTAssertNotNil(value, message(), file: file, line: line)
}

private func unwrap<T>(_ a: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    let value = try await a()
    return try XCTUnwrap(value, file: file, line: line)
}

extension PartsRunnerClient {
    func setPacing(_ interval: Duration) { renderInterval = interval }
}
