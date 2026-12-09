import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P3.9 (docs/36 §8.1, §8.2): a mod written as `view.tsx`, `view.ts` or `view.jsx`, turned into
/// JavaScript by Sucrase inside the sandboxed runner, through the real service. Each test loads its own ids.
@MainActor
final class PartsTypeScriptTests: XCTestCase {
    private let client = PartsRunnerClient()
    private var root: URL!
    private var folder: ConfigFolder!

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        await client.setPacing(.zero)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PartsTS-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: The Parts

    /// docs/36 §8.2, as written.
    static let board = """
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

    /// The same, as the `view.tsx` doc §8.2 shows first.
    static let boardTSX = """
    import { Stack, Row, Text } from "coral/jsx";
    import { List } from "coral/list";
    import { PRCard } from "you/pr-card";

    type PR = { number: number; title: string; checks: string[]; author: string; url: string };

    export const data = {
      prs: { run: "gh pr list", parse: "json" },          // a declared power, results pushed
      agents: { subscribe: "agents", where: { project: "$project" } }
    };

    export function view({ prs }: { prs: PR[] }) {
      return (
        <Stack gap={10}>
          <Row gap={8}><Text style="title">PR board</Text></Row>
          <List>
            {prs.map((p) => (
              <PRCard number={p.number} title={p.title} checks={p.checks} author={p.author}
                      onMerge={{ action: "url.open", args: { url: p.url } }} />
            ))}
          </List>
        </Stack>
      );
    }
    """

    static let card = """
    import { row, text, button } from "coral/primitives";
    export function PRCard({ number, title, checks, author, onMerge }) {
      return row({ key: "pr-" + number, gap: 6 },
        text("#" + number), text(title), text(author, { style: "initials" }),
        checks.includes("fail") && text("failing", { color: "error" }),
        button("Merge", { action: onMerge }));
    }
    """

    /// The person's own block, in TSX too.
    static let cardTSX = """
    import { Row, Text, Button } from "coral/jsx";
    import type { Action } from "coral/primitives";

    type Card = { number: number; title: string; checks: string[]; author: string; onMerge: Action };

    export function PRCard({ number, title, checks, author, onMerge }: Card) {
      return (
        <Row key={"pr-" + number} gap={6}>
          <Text>#{number}</Text>
          <Text>{title}</Text>
          <Text style="initials">{author}</Text>
          {checks.includes("fail") && <Text color="error">failing</Text>}
          <Button action={onMerge}>Merge</Button>
        </Row>
      );
    }
    """

    private static let prs = #"{"prs":[{"number":12,"title":"Fix the bell","checks":["pass"],"author":"LP","url":"https://example.com/12"},"#
        + #"{"number":13,"title":"Add Parts","checks":["pass","fail"],"author":"YA","url":"https://example.com/13"}],"agents":[]}"#

    private func load(_ id: String, _ files: [String: String], entry: String) async -> RunnerReply {
        var named: [String: String] = [:]
        for (path, text) in files { named[path.hasPrefix("you/") ? path : "\(id)/\(path)"] = text }
        return await client.load(part: id, entry: "\(id)/\(entry)", files: named)
    }

    private func tree(_ id: String, _ data: String = "{}", file: StaticString = #filePath, line: UInt = #line) async throws -> PartNode {
        let drawn = await client.render(part: id, data: data)
        guard case .tree(let tree, _, _) = drawn else {
            XCTFail("\(id) did not draw: \(drawn)", file: file, line: line)
            throw CancellationError()
        }
        return tree
    }

    // MARK: Done when: the doc's example as view.tsx draws the same tree as view.js

    func testTheDocsExampleAsTSXDrawsTheSameTreeAsJS() async throws {
        var reply = await load("ts-board-js", ["view.js": Self.board, "you/pr-card": Self.card], entry: "view.js")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let js = try await tree("ts-board-js", Self.prs)

        reply = await load("ts-board-tsx", ["view.tsx": Self.boardTSX, "you/pr-card": Self.card], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        // What it asks to read comes back the same: the types went, the data didn't.
        let asked = try XCTUnwrap(RunnerCoding.decode(JSONValue.self, from: Data(try XCTUnwrap(reply.data).utf8)))
        XCTAssertEqual(asked["prs"]?["run"]?.string, "gh pr list")
        let tsx = try await tree("ts-board-tsx", Self.prs)
        XCTAssertEqual(tsx, js)
        XCTAssertEqual(tsx.children.map(\.type), ["row", "coral/list"])
        XCTAssertEqual(tsx.children[1].children.map(\.key), ["pr-12", "pr-13"])

        // The person's own block in TSX, sent as `you/pr-card.tsx` and imported as `you/pr-card`.
        reply = await load("ts-board-both", ["view.tsx": Self.boardTSX, "you/pr-card.tsx": Self.cardTSX], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        try await assertEqual(try await tree("ts-board-both", Self.prs), js)
        for id in ["ts-board-js", "ts-board-tsx", "ts-board-both"] { await client.unload(part: id) }
    }

    /// Every element builds the node its primitive builds; what a JSX author writes between tags lands where the
    /// JavaScript form puts it.
    func testElementsBuildThePrimitivesNodes() async throws {
        let js = """
        import { stack, row, text, button, image, spacer, toggle, chip } from "coral/primitives";
        import { Header } from "coral/header";
        export function view({ n }) {
          return stack({ gap: 8, padding: 4 },
            text("Hi"),
            text("count " + n, { style: "caption" }),
            row({ key: "r" }, button("Add", { onPress: "add" }), spacer(), toggle({ label: "On", value: true, onChange: "flip" })),
            image("assets/fish.gif", { alt: "A fish" }),
            chip("2 waiting", { tone: "needsYou" }),
            text("words"),
            Header({ title: "Agents", count: 2 }),
            [1, 2].map(i => text("row " + i, { key: "k" + i })),
            text("a"), text("b"));
        }
        """
        let tsx = """
        import { Stack, Row, Text, Button, Image, Spacer, Toggle, Chip } from "coral/jsx";
        import { Header } from "coral/header";
        const Pair = ({ first, second }: { first: string; second: string }) => <><Text>{first}</Text><Text>{second}</Text></>;
        export function view({ n }: { n: number }) {
          return (
            <Stack gap={8} padding={4}>
              <Text>Hi</Text>
              <Text style="caption">count {n}</Text>
              <Row key="r"><Button onPress="add">Add</Button><Spacer /><Toggle label="On" value onChange="flip" /></Row>
              <Image src="assets/fish.gif" alt="A fish" />
              <Chip tone="needsYou">{2} waiting</Chip>
              words
              <Header title="Agents" count={2} />
              {[1, 2].map((i) => <Text key={"k" + i}>row {i}</Text>)}
              {false}{null}
              <Pair first="a" second="b" />
            </Stack>
          );
        }
        """
        var reply = await load("ts-el-js", ["view.js": js], entry: "view.js")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        reply = await load("ts-el-tsx", ["view.tsx": tsx], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let want = try await tree("ts-el-js", #"{"n":3}"#)
        try await assertEqual(try await tree("ts-el-tsx", #"{"n":3}"#), want)
        XCTAssertEqual(want.children.count, 11)

        // A leaf with children and a lowercase tag say what's wrong, at the line in the .tsx.
        reply = await load("ts-el-bad", ["view.tsx": """
        import { Stack, Spacer } from "coral/jsx";
        export function view({ which }: { which: string }) {
          if (which === "leaf") return <Spacer>no</Spacer>;
          return <stack />;
        }
        """], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        var failed = await client.render(part: "ts-el-bad", data: #"{"which":"leaf"}"#)
        guard case .failed(let leaf, _) = failed else { return XCTFail("\(failed)") }
        XCTAssertEqual(leaf.error, "TypeError: <Spacer> takes no children")
        XCTAssertEqual(leaf.file, "view.tsx")
        XCTAssertEqual(leaf.line, 3)
        failed = await client.render(part: "ts-el-bad", data: #"{"which":"tag"}"#)
        guard case .failed(let tag, _) = failed else { return XCTFail("\(failed)") }
        XCTAssertTrue(tag.error?.hasPrefix("TypeError: <stack> is not something Coral draws") == true, tag.error ?? "")
        XCTAssertEqual(tag.line, 4)
        for id in ["ts-el-js", "ts-el-tsx", "ts-el-bad"] { await client.unload(part: id) }
    }

    /// `.ts` (no JSX) and `.jsx` (no types) go through too, and `./lib/rows.js` finds `lib/rows.ts`, as TypeScript
    /// writes its imports, as one module however it is named.
    func testTSAndJSXAndImportsByTheJSName() async throws {
        let reply = await load("ts-imports", [
            "view.jsx": """
            import { Stack, Text } from "coral/jsx";
            import { rows, count } from "./lib/rows.js";
            import { count as again } from "./lib/rows.ts";
            export function view() { return <Stack>{rows().map((r) => <Text key={r}>{r}</Text>)}<Text>{count() + again()}</Text></Stack>; }
            """,
            "lib/rows.ts": """
            enum Kind { One = "one", Two = "two" }
            let seen: number = 0;
            export function rows(): string[] { return [Kind.One, Kind.Two]; }
            export function count(): number { return ++seen; }
            """,
        ], entry: "view.jsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let drawn = try await tree("ts-imports")
        XCTAssertEqual(drawn.children.compactMap { $0["text"]?.string }, ["one", "two", "3"], "one module: the second count sees the first")
        await client.unload(part: "ts-imports")
    }

    // MARK: Done when: a syntax error shows in view.error with its line

    func testASyntaxErrorNamesTheLineInThePersonsFile() async throws {
        var reply = await load("ts-syntax", ["view.tsx": """
        import { Stack, Text } from "coral/jsx";

        export function view() {
          const x: number = 1;
          return <Stack gap={8}><Text>Hi</Stack>;
        }
        """], entry: "view.tsx")
        XCTAssertEqual(reply.status, .exception)
        XCTAssertEqual(reply.file, "view.tsx")
        XCTAssertEqual(reply.line, 5)
        XCTAssertTrue(reply.error?.hasPrefix("SyntaxError: ") == true, reply.error ?? "")
        XCTAssertFalse(reply.error?.contains("SyntaxError: SyntaxError") == true)
        XCTAssertFalse(reply.error?.contains("(5:") == true, "the place is in the file and line, not in the words")

        // In a second file, a type annotation where JavaScript has none.
        reply = await load("ts-syntax2", [
            "view.ts": "import { stack } from \"coral/primitives\";\nimport { rows } from \"./lib/rows.js\";\nexport function view() { return stack({}, rows()); }\n",
            "lib/rows.ts": "export function rows(): string[] {\n  return [];\n}\nexport const broken: = 3;\n",
        ], entry: "view.ts")
        XCTAssertEqual(reply.status, .exception)
        XCTAssertEqual(reply.file, "lib/rows.ts")
        XCTAssertEqual(reply.line, 4)

        // Thrown while running: the line is the .tsx's own, past the types Sucrase took out.
        reply = await load("ts-throw", ["view.tsx": """
        import { Stack } from "coral/jsx";
        type Row = {
          name: string;
          size: number;
        };
        interface Unused { a: string }
        export function view({ rows }: { rows?: Row[] }) {
          const first: Row = rows![0];
          return <Stack>{first.name}</Stack>;
        }
        """], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let failed = await client.render(part: "ts-throw", data: "{}")
        guard case .failed(let thrown, _) = failed else { return XCTFail("\(failed)") }
        XCTAssertEqual(thrown.file, "view.tsx")
        XCTAssertEqual(thrown.line, 8)
        await client.unload(part: "ts-throw")
    }

    // MARK: The sandbox and the budgets

    /// What Sucrase gives is compiled into the same eval-less context as a view.js: TypeScript opens no way to
    /// turn text into code, and a load's transformer is its own, so one Part's input can't reach another's.
    func testTheTransformOpensNoWayOut() async throws {
        let reply = await load("ts-closed", ["view.tsx": """
        import { Stack, Text } from "coral/jsx";
        (Object.prototype as any).polluted = "yes";
        const tries: string[] = [];
        for (const attempt of [() => eval("1"), () => Function("return 1")(), () => (function () {}).constructor("return 1")(),
                               () => (globalThis as any).require("fs"), () => (globalThis as any).process.env]) {
          try { attempt(); tries.push("ran"); } catch (e) { tries.push("refused"); }
        }
        export function view() { return <Stack>{tries.map((t, i) => <Text key={String(i)}>{t}</Text>)}</Stack>; }
        """], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let drawn = try await tree("ts-closed")
        XCTAssertEqual(drawn.children.compactMap { $0["text"]?.string }, Array(repeating: "refused", count: 5))

        // The next load's transformer and Part start clean.
        let next = await load("ts-clean", ["view.tsx": """
        import { Text } from "coral/jsx";
        export function view() { return <Text>{String(({} as any).polluted)}</Text>; }
        """], entry: "view.tsx")
        XCTAssertEqual(next.status, .ok, next.error ?? "")
        try await assertEqual(try await tree("ts-clean")["text"]?.string, "undefined")
        for id in ["ts-closed", "ts-clean"] { await client.unload(part: id) }
    }

    /// The transform runs on the Part's clock and under the Part's cap: a file too big to read stops at the
    /// memory limit, and the runner goes on.
    func testATooLargeFileStopsAtTheCapAndTheRunnerGoesOn() async throws {
        var big = "import { Stack, Text } from \"coral/jsx\";\nexport function view() { return <Stack><Text>x</Text></Stack>; }\n"
        var i = 0
        while big.utf8.count < 480 * 1024 {
            big += "export function v\(i)({ n }: { n: number }) { return <Stack gap={n}><Text style=\"title\">row {n} of \(i)</Text></Stack>; }\n"
            i += 1
        }
        let reply = await load("ts-big", ["view.tsx": big], entry: "view.tsx")
        XCTAssertTrue([.memory, .timeout].contains(reply.status), "\(reply.status) \(reply.error ?? "")")
        XCTAssertNotEqual(reply.runnerEnded, true, "stopped by the engine's limits, not by the watchdog")
        let after = await load("ts-after", ["view.tsx": Self.boardTSX, "you/pr-card": Self.card], entry: "view.tsx")
        XCTAssertEqual(after.status, .ok, after.error ?? "")
        await client.unload(part: "ts-after")
    }

    /// doc §8.1's numbers for TypeScript: load time of the same view as JS and as TSX, cold and warm, and the
    /// runner's footprint with ten of each loaded. Printed for the doc; held only to the load budget.
    func testMeasureLoadTimeAndMemoryWithTheTransform() async throws {
        let clock = ContinuousClock()
        func ms(_ duration: Duration) -> Double { Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1000 }
        func time(_ id: String, _ files: [String: String], entry: String) async -> Double {
            let start = clock.now
            let reply = await load(id, files, entry: entry)
            XCTAssertEqual(reply.status, .ok, reply.error ?? "")
            return ms(clock.now - start)
        }
        func median(_ list: [Double]) -> Double { list.sorted()[list.count / 2] }
        func mb(_ bytes: UInt64) -> String { String(format: "%.2f MB", Double(bytes) / 1_048_576) }
        let js = ["view.js": Self.board, "you/pr-card": Self.card], tsx = ["view.tsx": Self.boardTSX, "you/pr-card.tsx": Self.cardTSX]
        // A fresh runner process: ten views in JavaScript, then the first in TSX (which compiles Sucrase), then ten more.
        _ = await client.sendRaw(.quit)
        var jsTimes: [Double] = [], tsxTimes: [Double] = []
        for n in 0..<10 { jsTimes.append(await time("ts-m-js-\(n)", js, entry: "view.js")) }
        let gotJS = await client.stats()
        let afterJS = try XCTUnwrap(gotJS)
        let firstTSX = await time("ts-m-tsx-0", tsx, entry: "view.tsx")
        for n in 1..<10 { tsxTimes.append(await time("ts-m-tsx-\(n)", tsx, entry: "view.tsx")) }
        let gotTSX = await client.stats()
        let afterTSX = try XCTUnwrap(gotTSX)
        for round in 0..<20 {
            jsTimes.append(await time("ts-m-js-\(round % 10)", js, entry: "view.js"))
            tsxTimes.append(await time("ts-m-tsx-\(round % 10)", tsx, entry: "view.tsx"))
        }
        // A bigger file: about 96 KB of TSX in one view.
        var big = "import { Stack, Text } from \"coral/jsx\";\nexport function view() { return <Stack><Text>x</Text></Stack>; }\n"
        var i = 0
        while big.utf8.count < 96 * 1024 {
            big += "export function v\(i)({ n }: { n: number }) { return <Stack gap={n}><Text style=\"title\">row {n} of \(i)</Text></Stack>; }\n"
            i += 1
        }
        let bigTSX = await time("ts-m-big", ["view.tsx": big], entry: "view.tsx")
        let heaps = afterTSX.parts
        let jsHeaps = (0..<10).compactMap { afterJS.parts["ts-m-js-\($0)"] }, tsxHeaps = (0..<10).compactMap { heaps["ts-m-tsx-\($0)"] }
        print(String(format: "PartsTypeScript: load, first TSX in a fresh runner %.1f ms; median JS %.2f ms, TSX %.2f ms; p95 JS %.2f, TSX %.2f; 96 KB of TSX %.1f ms",
                     firstTSX, median(jsTimes), median(tsxTimes), jsTimes.sorted()[jsTimes.count * 95 / 100], tsxTimes.sorted()[tsxTimes.count * 95 / 100], bigTSX))
        print("PartsTypeScript: heap per Part, JS \(mb(UInt64(jsHeaps.reduce(0, +) / max(jsHeaps.count, 1)))), TSX \(mb(UInt64(tsxHeaps.reduce(0, +) / max(tsxHeaps.count, 1)))); "
              + "runner footprint: base \(mb(afterJS.baseFootprint)), 10 JS views \(mb(afterJS.footprint)), and 10 TSX views \(mb(afterTSX.footprint))")
        XCTAssertLessThan(firstTSX, RunnerLimits.loadBudgetMs)
        XCTAssertLessThan(bigTSX, RunnerLimits.loadBudgetMs)
        for n in 0..<10 {
            await client.unload(part: "ts-m-js-\(n)")
            await client.unload(part: "ts-m-tsx-\(n)")
        }
        await client.unload(part: "ts-m-big")
    }

    // MARK: Hot reload and the check, through the manager

    func testAViewTSXHotReloadsAndARefusedSaveNamesItsLine() async throws {
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        let part = folder.url.appendingPathComponent("mods/tsx-live")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "tsx-live", "name": "Live", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        func view(_ words: String) -> String {
            "import { Stack, Text } from \"coral/jsx\";\n\nexport function view({ state }: { state: { n: number } }) {\n  return <Stack><Text>\(words)</Text></Stack>;\n}\n"
        }
        try view("first").write(to: part.appendingPathComponent("view.tsx"), atomically: true, encoding: .utf8)
        manager.start()
        defer { manager.stop() }
        func label() -> String? { manager.parts["tsx-live"]?.tree?.children.first?["text"]?.string }
        try await until { label() == "first" }
        XCTAssertNil(manager.parts["tsx-live"]?.problem)

        let clock = ContinuousClock()
        let start = clock.now
        try view("second").write(to: part.appendingPathComponent("view.tsx"), atomically: true, encoding: .utf8)
        try await until { label() == "second" }
        print("PartsTypeScript: a saved view.tsx showed after \(clock.now - start)")

        // A broken save keeps the last good one and says where, in the .tsx.
        try view("third</Stack>").write(to: part.appendingPathComponent("view.tsx"), atomically: true, encoding: .utf8)
        try await until { manager.parts["tsx-live"]?.problem != nil }
        XCTAssertEqual(label(), "second")
        let error = try String(contentsOf: part.appendingPathComponent("view.error"), encoding: .utf8)
        XCTAssertTrue(error.hasPrefix("view.tsx:4: error: render: Its code said: SyntaxError: "), error)

        // Two views at once is said plainly, never a guess.
        try view("js").write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        try await until { (try? String(contentsOf: part.appendingPathComponent("view.error"), encoding: .utf8))?.contains("are both here") == true }
        try FileManager.default.removeItem(at: part.appendingPathComponent("view.js"))
        try view("fixed").write(to: part.appendingPathComponent("view.tsx"), atomically: true, encoding: .utf8)
        try await until { label() == "fixed" }
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.appendingPathComponent("view.error").path))
        await manager.client.unload(part: "tsx-live")
    }

    /// The guide's own example, as its `view.tsx`, draws what its `view.js` draws and passes the check.
    func testTheGuidesTSXExampleDrawsWhatItsJSDoes() async throws {
        func draw(_ id: String, _ files: [String: String], entry: String) async throws -> PartNode {
            let reply = await load(id, files, entry: entry)
            XCTAssertEqual(reply.status, .ok, reply.error ?? "")
            let data = #"{"project":{"name":"core-api"},"agents":[{"id":"1","name":"Codex 1","agent":"codex","status":"working","title":"Fix","branch":"main"},"#
                + #"{"id":"2","name":"Claude 1","agent":"claude","status":"needsYou","title":"Ask","branch":"dev"}],"theme":"dark"}"#
            var drawn = try await tree(id, data)
            XCTAssertEqual(drawn.children.map(\.type), ["row", "coral/agent-row", "coral/agent-row"])
            _ = await client.event(part: id, .named("flip"), payload: #"{"value":true}"#)
            drawn = try await tree(id, data)
            return drawn
        }
        let js = try await draw("ts-guide-js", ["view.js": PartGuide.exampleView], entry: "view.js")
        let tsx = try await draw("ts-guide-tsx", ["view.tsx": PartGuide.exampleViewTSX], entry: "view.tsx")
        XCTAssertEqual(tsx, js)
        XCTAssertEqual(js.children.map(\.type), ["row", "coral/agent-row"])
        let check = PartCheck(manifest: Data(PartGuide.exampleManifest.utf8), code: ["view.tsx": PartGuide.exampleViewTSX],
                              draws: [.init(source: "view.tsx", outcome: .tree(tsx))], shared: true)
        XCTAssertEqual(check.findings().map(\.description), [])
        for id in ["ts-guide-js", "ts-guide-tsx"] { await client.unload(part: id) }
    }

    // MARK: From the reviews

    /// A key after a spread makes Sucrase fall back to `createElement`, imported from bare "coral".
    func testAKeyAfterASpreadStillBuildsTheNode() async throws {
        let reply = await load("ts-spread", ["view.tsx": """
        import { Stack, Text } from "coral/jsx";
        export function view() {
          const rows = [{ id: "a", style: "title" as const }, { id: "b", style: "caption" as const }];
          return <Stack>{rows.map((r) => <Text {...r} key={r.id}>row {r.id}</Text>)}</Stack>;
        }
        """], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let drawn = try await tree("ts-spread")
        XCTAssertEqual(drawn.children.map(\.key), ["a", "b"])
        XCTAssertEqual(drawn.children.map { $0["text"]?.string }, ["row a", "row b"])
        XCTAssertEqual(drawn.children.map { $0["style"]?.string }, ["title", "caption"])
        await client.unload(part: "ts-spread")
    }

    /// Only what the entry reaches is read: a broken draft beside the view doesn't stop it, and a TypeScript module
    /// reached only through a JavaScript one is still read.
    func testOnlyWhatTheViewReachesIsRead() async throws {
        let reply = await load("ts-reach", [
            "view.js": "import { stack, text } from \"coral/primitives\";\nimport { label } from \"./lib/via.js\";\nexport function view() { return stack({}, text(label())); }\n",
            "lib/via.js": "export { label } from \"./deep.js\";\n",
            "lib/deep.ts": "export function label(): string { return \"deep\"; }\n",
            "draft.tsx": "export function view( {\n  return <Stack>\n",
        ], entry: "view.js")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        try await assertEqual(try await tree("ts-reach").children.first?["text"]?.string, "deep")
        await client.unload(part: "ts-reach")
    }

    /// The place of a syntax error: Sucrase's line and column, both from 1, as they are.
    func testASyntaxErrorsColumnIsSucrasesOwn() async throws {
        let reply = await load("ts-column", ["view.tsx": "import { Stack } from \"coral/jsx\";\nexport function view() {\n  return <Stack gap={8}><Text>Hi</Stack>;\n}\n"], entry: "view.tsx")
        XCTAssertEqual(reply.status, .exception)
        XCTAssertEqual(reply.file, "view.tsx")
        XCTAssertEqual(reply.line, 3)
        // `  return <Stack gap={8}><Text>Hi</Stack>;`: Sucrase stops at the `;`, the 41st character.
        XCTAssertEqual(reply.column, 41)
    }

    /// Elements where words go are refused, as children of a leaf are.
    func testWordsElementsRefuseElements() async throws {
        let reply = await load("ts-words", ["view.tsx": """
        import { Text, Row } from "coral/jsx";
        export function view() {
          return <Text>hi <Row /></Text>;
        }
        """], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let failed = await client.render(part: "ts-words", data: "{}")
        guard case .failed(let words, _) = failed else { return XCTFail("\(failed)") }
        XCTAssertEqual(words.error, "TypeError: <Text> takes words, not elements")
        XCTAssertEqual(words.line, 3)
        await client.unload(part: "ts-words")
    }

    /// Running out of the transformer's stack is a limit, told as one: never a syntax error of the person's.
    func testTooDeepTypeScriptIsALimitNotASyntaxError() async throws {
        let deep = "export const x: number = " + String(repeating: "(", count: 20_000) + "1" + String(repeating: ")", count: 20_000) + ";\n"
            + "export function view() { return null; }\n"
        let reply = await load("ts-deep", ["view.ts": deep], entry: "view.ts")
        XCTAssertEqual(reply.status, .tooLarge, reply.error ?? "")
        XCTAssertFalse(reply.error?.contains("SyntaxError") == true, reply.error ?? "")
        XCTAssertTrue(reply.error?.contains("stack limit") == true, reply.error ?? "")
        XCTAssertNotEqual(reply.runnerEnded, true)
        let after = await load("ts-deep-after", ["view.tsx": Self.boardTSX, "you/pr-card": Self.card], entry: "view.tsx")
        XCTAssertEqual(after.status, .ok, after.error ?? "")
        await client.unload(part: "ts-deep-after")
    }

    /// JSX as deep as people write it is read (G2: Sucrase spends about 15 KB of stack a level, and a plain 638-line
    /// view with 256 KB of it was refused as nested too deeply).
    func testDeepJSXIsRead() async throws {
        let open = String(repeating: "<Row>{x ? <Text>{y.map((z) => z + 1)}</Text> : null}", count: 80)
        let tsx = "import { Row, Text } from \"coral/jsx\";\n"
            + "export function view() { const x = true; const y: number[] = [1]; return (\(open)<Text>hi</Text>\(String(repeating: "</Row>", count: 80))); }\n"
        let reply = await load("ts-deep-jsx", ["view.tsx": tsx], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        await client.unload(part: "ts-deep-jsx")
    }

    /// A thread the transformer couldn't start on says nothing about the file: the failure isn't kept, and the next
    /// load reads it (code review of 95210417: it ran on a smaller stack then, and its "nested too deeply" was kept).
    func testAThreadThatCouldntStartIsNotKept() async throws {
        let tsx = "import { Text } from \"coral/jsx\";\nexport function view() { const n: number = \(UUID().uuidString.count); return <Text>{n}</Text>; }\n"
        _ = await client.sendRaw(.threadFailures(count: 100))
        let failed = await load("ts-no-thread", ["view.tsx": tsx], entry: "view.tsx")
        _ = await client.sendRaw(.threadFailures(count: 0))
        XCTAssertEqual(failed.status, .exception, failed.error ?? "")
        XCTAssertTrue(failed.error?.contains("couldn't start a thread") == true, failed.error ?? "")
        XCTAssertNotEqual(failed.runnerEnded, true)
        let reply = await load("ts-no-thread", ["view.tsx": tsx], entry: "view.tsx")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        await client.unload(part: "ts-no-thread")
    }

    /// `you` names the person's own blocks: no mod may be called that, in the runner or on disk.
    func testTheIDYouIsKept() async throws {
        let reply = await client.load(part: "you", entry: "you/view.js", files: ["you/view.js": "export function view() { return null; }"])
        XCTAssertEqual(reply.status, .refused)
        let part = folder.url.appendingPathComponent("mods/you")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "you", "name": "You", "kind": "mod", "version": "1.0.0", "api": 1 }"#.write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try "export function view() { return null; }".write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try PartFiles.read("you", in: folder)) { error in
            XCTAssertTrue((error as? PartProblem)?.description.contains("keeps for your own blocks") == true, "\(error)")
        }
    }

    /// One module, one file: `rows.ts` beside `rows.tsx` is refused as two views are; the check names the view the
    /// folder has.
    func testTwoFilesForOneModuleAreRefusedAndFindingsNameTheView() async throws {
        let part = folder.url.appendingPathComponent("mods/tsx-files")
        try FileManager.default.createDirectory(at: part.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try #"{ "id": "tsx-files", "name": "Files", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try "import { Toggle } from \"coral/jsx\";\nexport function view() { return <Toggle value onChange=\"flip\" />; }\n"
            .write(to: part.appendingPathComponent("view.tsx"), atomically: true, encoding: .utf8)
        try "export const a = 1;".write(to: part.appendingPathComponent("lib/rows.ts"), atomically: true, encoding: .utf8)
        try "export const a = 2;".write(to: part.appendingPathComponent("lib/rows.tsx"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try PartFiles.read("tsx-files", in: folder)) { error in
            XCTAssertEqual((error as? PartProblem)?.description, "lib/rows.ts and lib/rows.tsx are both here: keep one")
        }
        try FileManager.default.removeItem(at: part.appendingPathComponent("lib/rows.tsx"))
        let source = try PartFiles.read("tsx-files", in: folder)
        let trial = await PartTrial.run(source, id: "tsx-files", as: "tsx-files.next", data: "{}", client: client)
        // A toggle with no label: a warning about the draw, said of the file it was drawn from.
        let draws = trial.findings.filter { $0.rule != .code && $0.rule != .powers && $0.file != PartFiles.manifestName }
        XCTAssertFalse(draws.isEmpty, trial.report)
        XCTAssertTrue(draws.allSatisfy { $0.file == "view.tsx" }, trial.report)
    }

    /// G2 (2026-11-15, Pull Requests): `mods check` and the window's load hold a `data` entry to one rule
    /// (`ModData.entry`), read from the same `data` the runner found. The mod as handed in names its commands; its
    /// first draft (`-H "X-Prs: mine"`, a word with a space) does too now; a run the code's text can't show is found
    /// at its line, with the commands mod.json declares.
    func testTheCheckDropsWhatTheLoadDropsFromTheRunnersData() async throws {
        // The G2 mod as handed in, kept with the
        // gallery's other fixtures.
        let made = PartsGalleryG2Tests.fixtures.appendingPathComponent("prs")
        let part = folder.url.appendingPathComponent("mods/prs")
        try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: made, to: part)
        func powers(_ trial: PartTrial) -> [PartFinding] { trial.findings.filter { $0.rule == .powers && $0.level == .error } }
        var trial = await PartTrial.run(try PartFiles.read("prs", in: folder), id: "prs", as: "prs.next", data: "{}", client: client)
        XCTAssertTrue(trial.answered, trial.report)
        XCTAssertEqual(powers(trial), [], trial.report)

        // The first draft: the header word with its space, in mod.json and in the view.
        let manifest = part.appendingPathComponent("mod.json"), view = part.appendingPathComponent("view.tsx")
        try String(contentsOf: manifest, encoding: .utf8).replacingOccurrences(of: "X-Prs:", with: "X-Prs: ")
            .write(to: manifest, atomically: true, encoding: .utf8)
        try String(contentsOf: view, encoding: .utf8).replacingOccurrences(of: "X-Prs:", with: "X-Prs: ")
            .write(to: view, atomically: true, encoding: .utf8)
        let draft = try PartFiles.read("prs", in: folder)
        trial = await PartTrial.run(draft, id: "prs", as: "prs.next", data: "{}", client: client)
        XCTAssertEqual(powers(trial), [], trial.report)

        // A run the text can't show: built from a constant. The check names it as the load drops it.
        let source = try String(contentsOf: view, encoding: .utf8)
            .replacingOccurrences(of: "export const data = {", with: "const MINE = \"gh api graphql -H X-Prs: \" + \"mine-ish\";\nexport const data = {")
            .replacingOccurrences(of: "mine: { run: \"gh api graphql -H X-Prs: mine\"", with: "mine: { run: MINE")
        try source.write(to: view, atomically: true, encoding: .utf8)
        trial = await PartTrial.run(try PartFiles.read("prs", in: folder), id: "prs", as: "prs.next", data: "{}", client: client)
        let found = powers(trial)
        XCTAssertEqual(found.count, 1, trial.report)
        XCTAssertEqual(found.first?.file, "view.tsx")
        XCTAssertTrue(found.first?.message.hasPrefix("data.mine: \"gh api graphql -H X-Prs: mine-ish\" is not a command under powers.runs; it declares \"gh api graphql -H X-Prs: mine -f query=") == true, trial.report)
        // Advisory, as every powers finding: the runner decides what runs, and the load drops the entry with a line.
        XCTAssertFalse(trial.refusals.contains { $0.rule == .powers }, trial.report)
    }

    /// Security review, 2026-11-15: two `$job` entries are said as the load drops them, and a finding of the text's
    /// for the same words keeps the runtime's back only when it says the same reason.
    func testEntryFindingsSayTheJobClashAndADifferentReason() throws {
        let manifest = #"""
        { "id": "jobs", "name": "Jobs", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
          { "argv": ["gh", "run", "view", "--log", "{id:int 1..999999999999}"], "every": "60s" },
          { "argv": ["gh", "pr", "list"], "every": "60s" } ] } }
        """#
        let data = Data(manifest.utf8)
        // A button that runs the same words comes first: the finding is about the entry, at its line.
        let view = "const again = { action: \"command.run\", args: { run: \"gh pr list\" } };\nexport const data = { a: { run: \"gh run view --log\", values: { id: \"$job\" }, each: \"agents\" },\n  b: { run: \"gh run view --log\", values: { id: \"$job\" }, each: \"tabs\" },\n  c: { run: \"gh pr list\", scope: \"granted\" } };\n"
        let source = PartSource(manifest: try PartManifest.read(data), manifestData: data, files: ["view.js": view])
        let reads = ModData.Read(runs: [
            ModData.Run(key: "a", run: "gh run view --log", values: ["id": .string("$job")], each: .agents),
            ModData.Run(key: "b", run: "gh run view --log", values: ["id": .string("$job")], each: .tabs),
            ModData.Run(key: "c", run: "gh pr list", scope: .granted)])
        // The text's own finding for "gh pr list" says another reason: the runtime's is still said, at its line.
        let text = PartFinding(.powers, .error, file: "view.js", line: 3, "\"gh pr list\": data runs only a command with every in mod.json")
        let found = PartTrial.entryFindings(reads, source: source, besides: [text])
        XCTAssertEqual(found.map(\.message), ["data: a and b both fill $job: keep one",
                                              "data.c: \"gh pr list\" runs in every project you allow only when its command says \"scope\": \"granted\" in mod.json"])
        XCTAssertEqual(found.last?.line, 4)
        // The same reason from the text: said once.
        let same = PartFinding(.powers, .error, file: "view.js", line: 3, "\"gh pr list\" runs in every project you allow only when its command says \"scope\": \"granted\" in mod.json")
        XCTAssertEqual(PartTrial.entryFindings(reads, source: source, besides: [same]).count, 1)
    }

    private func until(timeout: Duration = .seconds(30), _ holds: @MainActor () -> Bool, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func assertEqual<T: Equatable>(_ got: T, _ want: T, file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertEqual(got, want, file: file, line: line)
    }
}
