import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// What the G2 proof run of 2026-11-15 found, on the two mods the agents
/// made there, kept as they wrote them in `Fixtures/mods` (World of Codecraft's TypeScript sources, before its agent
/// bundled them to JavaScript; The Crew Board as it shipped), through the real runner.
@MainActor
final class PartsGalleryG2Tests: XCTestCase {
    private let client = PartsRunnerClient()

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/mods")

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        await client.setPacing(.zero)
    }

    override func tearDown() async throws {
        if PartsRunnerClient.isAvailable { _ = await client.sendRaw(.transformDelay(ms: 0)) }
    }

    /// A fixture mod's code files by their path in its folder (`lib/wall.tsx`), without `mod.json`.
    static func files(_ id: String) throws -> [String: String] {
        let root = fixtures.appendingPathComponent(id).resolvingSymlinksInPath()
        var out: [String: String] = [:]
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in walker where ["js", "ts", "tsx", "jsx"].contains(url.pathExtension) {
            let path = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1))
            out[path] = try String(contentsOf: url, encoding: .utf8)
        }
        return out
    }

    static func manifest(_ id: String) throws -> PartManifest {
        try PartManifest.read(Data(contentsOf: fixtures.appendingPathComponent("\(id)/mod.json")))
    }

    private func load(_ id: String, as name: String? = nil, files: [String: String]? = nil, entry: String = "view.tsx") async throws -> RunnerReply {
        let name = name ?? id
        var named: [String: String] = [:]
        for (path, text) in try files ?? Self.files(id) { named["\(name)/\(path)"] = text }
        return await client.load(part: name, entry: "\(name)/\(entry)", files: named)
    }

    private func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    // MARK: 1 · A large TSX view loads within its budget, and its own code keeps every cap

    /// World of Codecraft as TSX: about 95 KB in 10 files that import one another. Refused 20 times in the run with
    /// "stopped: it ran past its time limit" while the same code bundled to JavaScript loaded.
    func testCodecraftLoadsAsTSXWithinTheBudget() async throws {
        let clock = ContinuousClock()
        // A fresh runner: the first TSX load also compiles Sucrase.
        _ = await client.sendRaw(.quit)
        var times: [Double] = []
        for round in 0..<3 {
            let start = clock.now
            let reply = try await load("world-of-codecraft", as: "g2-codecraft-\(round)")
            times.append(ms(clock.now - start))
            XCTAssertEqual(reply.status, .ok, "round \(round): \(reply.error ?? "")")
            let drawn = await client.render(part: "g2-codecraft-\(round)", data: #"{"props":{"role":"tableau"},"slot":"pane","theme":"dark"}"#)
            guard case .tree = drawn else { return XCTFail("round \(round) did not draw: \(drawn)") }
            await client.unload(part: "g2-codecraft-\(round)")
        }
        print("PartsGalleryG2: World of Codecraft as TSX, load " + times.map { String(format: "%.0f ms", $0) }.joined(separator: ", "))
    }

    /// A graph of `count` small `.tsx` files no runner has read yet (a fresh word in each, so nothing is cached).
    private func freshGraph(_ count: Int) -> [String: String] {
        let word = UUID().uuidString
        var files: [String: String] = [:]
        var imports = "import { Stack } from \"coral/jsx\";\n"
        var sum = "0"
        for n in 1..<count {
            files["part\(n).tsx"] = "// \(word) \(n)\nexport const size\(n): number = \(n);\n"
            imports += "import { size\(n) } from \"./part\(n)\";\n"
            sum += " + size\(n)"
        }
        files["view.tsx"] = "// \(word)\n" + imports + "export function view() { return <Stack gap={\(sum)} />; }\n"
        return files
    }

    /// Reading TypeScript is Coral's time, not the Part's (G2 fixes): with each transform made 300 ms slower, as on a
    /// slow Mac, three files need about 900 ms of it, more than a load's 500 ms, and the mod loads; past the transform's
    /// own 2 s for all of them together, the load stops with its own words. The same files again come from the cache.
    func testReadingTypeScriptHasItsOwnClockAndIsKept() async throws {
        _ = await client.sendRaw(.transformDelay(ms: 300))
        let clock = ContinuousClock()
        let graph = freshGraph(3)
        var start = clock.now
        var reply = try await load("g2-slow", files: graph)
        let first = ms(clock.now - start)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        XCTAssertGreaterThan(first, RunnerLimits.loadBudgetMs, "the slowed transform alone is longer than a load may be")
        // Kept: another copy and a reload of the same files never wait for Sucrase again.
        start = clock.now
        reply = try await load("g2-slow", as: "g2-slow-copy", files: graph)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        XCTAssertLessThan(ms(clock.now - start), 300, "every file came from the cache")

        _ = await client.sendRaw(.transformDelay(ms: 900))
        reply = try await load("g2-too-slow", files: freshGraph(3))
        XCTAssertEqual(reply.status, .timeout)
        XCTAssertEqual(reply.error, "stopped: it took too long to read all its TypeScript; make it smaller or write it as .js")
        XCTAssertNotEqual(reply.runnerEnded, true)
        for id in ["g2-slow", "g2-slow-copy", "g2-too-slow"] { await client.unload(part: id) }
    }

    /// While a mod's TypeScript is read, the mods on screen go on drawing: the transform has a queue of its own.
    func testOtherModsDrawWhileTypeScriptIsRead() async throws {
        var reply = try await load("g2-js", files: ["view.js": "import { text } from \"coral/primitives\";\nexport function view() { return text(\"hi\"); }\n"],
                                   entry: "view.js")
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        _ = await client.sendRaw(.transformDelay(ms: 1_500))
        let clock = ContinuousClock()
        let start = clock.now
        let graph = freshGraph(1)
        let loading = Task { try await self.load("g2-reading", files: graph) }
        try await Task.sleep(for: .milliseconds(200))
        let drawn = await client.render(part: "g2-js", data: "{}")
        let drewAt = ms(clock.now - start)
        guard case .tree = drawn else { return XCTFail("the JS mod did not draw: \(drawn)") }
        reply = try await loading.value
        let loadedAt = ms(clock.now - start)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        XCTAssertLessThan(drewAt, loadedAt, "the draw didn't wait for the other mod's TypeScript")
        XCTAssertLessThan(drewAt, 1_200)
        for id in ["g2-js", "g2-reading"] { await client.unload(part: id) }
    }

    /// The transform's own clock is not the Part's: an endless loop in a TSX module's top-level code, in a function a
    /// view calls, and in a module the view imports, each still stops at the Part's own limits.
    func testAnEndlessLoopInTSXIsStillStopped() async throws {
        let top = """
        import { Stack } from "coral/jsx";
        let n: number = 0;
        while (true) { n++; }
        export function view() { return <Stack />; }
        """
        var reply = try await load("g2-loop-top", files: ["view.tsx": top])
        XCTAssertEqual(reply.status, .timeout, reply.error ?? "")
        XCTAssertNotEqual(reply.runnerEnded, true, "stopped by the engine's clock, not by the watchdog")

        let inView = """
        import { Stack, Text } from "coral/jsx";
        export function view({ n }: { n: number }) { let i: number = 0; while (true) { i += n; } return <Stack><Text>{i}</Text></Stack>; }
        """
        reply = try await load("g2-loop-view", files: ["view.tsx": inView])
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let drawn = await client.render(part: "g2-loop-view", data: #"{"n":1}"#)
        guard case .failed(let failed, _) = drawn else { return XCTFail("an endless view drew: \(drawn)") }
        XCTAssertEqual(failed.status, .timeout, failed.error ?? "")
        XCTAssertNotEqual(failed.runnerEnded, true)

        let imported = """
        export const big: number = (() => { let k = 0; for (;;) { k++; } })();
        """
        let importer = """
        import { Stack } from "coral/jsx";
        import { big } from "./spin";
        export function view() { return <Stack gap={big} />; }
        """
        reply = try await load("g2-loop-import", files: ["view.tsx": importer, "spin.ts": imported])
        XCTAssertEqual(reply.status, .timeout, reply.error ?? "")
        XCTAssertNotEqual(reply.runnerEnded, true)

        // The runner goes on.
        reply = try await load("g2-after", files: ["view.tsx": "import { Stack } from \"coral/jsx\";\nexport function view() { return <Stack />; }\n"])
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        for id in ["g2-loop-top", "g2-loop-view", "g2-loop-import", "g2-after"] { await client.unload(part: id) }
    }

    /// Each of Codecraft's roles drawn with the sample's four projects, as TSX and as the JavaScript its agent bundled
    /// (the evidence's `made/`): what one `view()` call costs against the 50 ms a call has.
    func testMeasureCodecraftDrawsAsTSXAndAsJS() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CORAL_MEASURE"] == "1", "a measure: CORAL_MEASURE=1 runs it")
        let made = Self.fixtures.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/evidence/parts-p4/gallery-g2/codecraft/run-2026-11-15/made/mods/world-of-codecraft")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: made.path), "the evidence's made/ is only in Coral's monorepo")
        var js: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: made.path) where name.hasSuffix(".js") {
            js[name] = try String(contentsOf: made.appendingPathComponent(name), encoding: .utf8)
        }
        for (kind, files, entry) in [("tsx", try Self.files("world-of-codecraft"), "view.tsx"), ("js", js, "view.js")] {
            let name = "g2-measure-\(kind)"
            let clock = ContinuousClock()
            var loads: [Double] = []
            var reply = RunnerReply(.unavailable)
            for _ in 0..<5 {
                let start = clock.now
                reply = try await load("world-of-codecraft", as: name, files: files, entry: entry)
                loads.append(ms(clock.now - start))
            }
            XCTAssertEqual(reply.status, .ok, "\(kind): \(reply.error ?? "")")
            var line: [String] = [String(format: "load %.0f ms", loads.sorted()[2])]
            for role in ["fronton", "horloge", "tableau", "place", "rail", "commande"] {
                let (_, data) = try sampleData(for: "world-of-codecraft", reply: reply, role: role)
                var times: [Double] = []
                for _ in 0..<5 {
                    let drawn = await client.render(part: name, data: data)
                    switch drawn {
                    case .tree(_, let ms, _): times.append(ms)
                    case .failed(let failed, _): line.append("\(role) FAILED \(failed.status) \(failed.error ?? "")"); times.append(-1)
                    case .superseded: break
                    }
                }
                line.append(String(format: "%@ %.1f ms", role, times.sorted()[times.count / 2]))
            }
            print("PartsGalleryG2: Codecraft draws as \(kind): " + line.joined(separator: ", "))
            await client.unload(part: name)
        }
    }

    // MARK: 2 · Only one project showed

    /// The sample workspace's four projects, as a copy of each mod reads them through its own `data` entries.
    private func sampleData(for id: String, reply: RunnerReply, role: String = "tableau") throws -> (ws: JSONValue, data: String) {
        let manifest = try Self.manifest(id)
        // `reads: ["workspace"]` alone asks no card: the copy's data is never held back for a yes.
        XCTAssertEqual(manifest.powers.reads, ["workspace"])
        XCTAssertFalse(manifest.asksConsent, "\(id): workspace alone needs no card")
        let read = ModData.read(reply.data)
        XCTAssertEqual(read.subscribes["ws"], "workspace", "\(id)'s own data entry")
        let model = WorkspaceModel(source: SampleWorkspace(busy: false, many: false), homeFolder: "/tmp/nohome")
        let feed = ModWorkspaceData()
        feed.windows = { [.init(id: "w", model: model, width: 1200, height: 740)] }
        let copy = ModCopy(name: id, mod: id, block: nil, project: model.selectedProjectID, window: AnyHashable("w"), read: read,
                           manifest: manifest)
        XCTAssertEqual(PartsManager.providable(copy).intersection(["ws", "workspace"]), ["ws", "workspace"])
        let values = feed.values(copy)
        let ws = try XCTUnwrap(values["ws"])
        var object: [String: JSONValue] = ["slot": .string("pane"), "theme": .string("dark"), "props": .object(["role": .string(role)]),
                                           "project": .object(["name": .string("core-api")]), "agents": .array([])]
        for (key, value) in values { object[key] = value }
        object["size"] = .object(["width": .number(900), "height": .number(640)])
        return (ws, String(decoding: RunnerCoding.encode(JSONValue.object(object)), as: UTF8.self))
    }

    /// Fact: both mods get all four projects, with no card, and both draw all four. Codecraft's districts are in a
    /// `Scroll` that its own column shares with a growing row of buttons, so a window shows the first card and part
    /// of it (the run's `window-light.png`); The Crew Board's one job came from `mods shot`, which drew it with no
    /// `workspace` at all, so the board fell back to the pane's three agents.
    func testEveryProjectOfTheSampleReachesBothMods() async throws {
        let names = ["core-api", "web-app", "data-pipeline", "support-tools"]
        for id in ["world-of-codecraft", "crew-board"] {
            let reply = try await load(id, as: "g2-ws-\(id)")
            XCTAssertEqual(reply.status, .ok, "\(id): \(reply.error ?? "")")
            let (ws, data) = try sampleData(for: id, reply: reply)
            guard case .array(let projects)? = ws["projects"] else { return XCTFail("\(id): no projects") }
            XCTAssertEqual(projects.compactMap { $0["name"]?.string }, names, id)
            XCTAssertEqual(ws["truncated"], .bool(false))
            let drawn = await client.render(part: "g2-ws-\(id)", data: data)
            guard case .tree(let tree, _, _) = drawn else { return XCTFail("\(id) did not draw: \(drawn)") }
            let text = String(decoding: try JSONEncoder().encode(tree), as: UTF8.self)
            // The Crew Board is a board of crews: support-tools, with one Terminal and no agent, has no job sheet.
            for name in id == "crew-board" ? names.dropLast() : names[...] { XCTAssertTrue(text.contains(name), "\(id) draws \(name)") }
            await client.unload(part: "g2-ws-\(id)")
        }
    }

    /// `mods check` and `mods shot` draw a mod that reads `workspace` with the sample's four projects, as a dev build
    /// started with `-SampleWorkspace YES` does; before, they gave it no `workspace`, and The Crew Board's shot showed
    /// one job. `where` keeps one, and a mod that doesn't declare `reads: ["workspace"]` gets none.
    func testModsCheckDrawsEveryProjectOfTheSample() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PartsG2-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
        let names = ["core-api", "web-app"]
        for id in ["crew-board"] {
            let into = folder.url.appendingPathComponent("mods/\(id)")
            try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.fixtures.appendingPathComponent("\(id)/mod.json"), to: into.appendingPathComponent("mod.json"))
            for (path, text) in try Self.files(id) {
                let file = into.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
            let checked = await PartsTool.check(id, in: folder, dark: true)
            let tree = try XCTUnwrap(checked.trial?.tree, "\(id): \(checked.reply.out)\(checked.reply.err)")
            let text = String(decoding: try JSONEncoder().encode(tree), as: UTF8.self)
            // A second project on the wall: before, the check gave no `workspace` and the board drew core-api alone.
            for name in names.prefix(2) { XCTAssertTrue(text.contains(name), "\(id)'s check draws \(name)") }
            XCTAssertTrue(checked.reply.out.contains(PartsTool.sampleLine), "the check says the projects are a sample")
        }
        let all = PartsTool.sampleProvided(try Self.manifest("world-of-codecraft"), dark: true)(ModData.Read(subscribes: ["ws": "workspace"]))
        guard case .array(let every)? = all["ws"]?["projects"] else { return XCTFail("no projects") }
        XCTAssertEqual(every.compactMap { $0["name"]?.string }, ["core-api", "web-app", "data-pipeline", "support-tools"])
        let manifest = try Self.manifest("crew-board")
        var one = ModData.Read(subscribes: ["ws": "workspace", "focus": "focus"])
        one.projectFilter = ["ws": "web-app"]
        let given = PartsTool.sampleProvided(manifest, dark: false)(one)
        guard case .array(let kept)? = given["ws"]?["projects"] else { return XCTFail("no projects") }
        XCTAssertEqual(kept.compactMap { $0["id"]?.string }, ["web-app"])
        XCTAssertNotNil(given["focus"])
        var undeclared = manifest
        undeclared.powers.reads = []
        XCTAssertNil(PartsTool.sampleProvided(undeclared, dark: false)(one)["ws"])
        // A view that asks for none of them gets nothing, and the check says nothing about a sample.
        let said = PartsTool.SampleSaid()
        XCTAssertEqual(PartsTool.sampleProvided(manifest, dark: false, said: said)(ModData.Read()), [:])
        XCTAssertFalse(said.used)
    }
}
