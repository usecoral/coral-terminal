import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P2.6 (docs/36 §8.4, §19): Parts read from a folder, loaded into the real sandboxed runner, and
/// kept at their last good version when an edit fails. Every test has its own Parts folder in a temp place.
@MainActor
final class PartsManagerTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PartsManager-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
    }

    override func tearDown() async throws {
        manager.stop()
        for id in manager.parts.keys { await manager.client.unload(part: id) }
        try? FileManager.default.removeItem(at: root)
    }

    private var parts: URL { folder.url.appendingPathComponent("mods") }

    private static let counter = """
    import { stack, text, button } from "coral/primitives";
    export const state = { count: 0 };
    export function onEvent(name, payload, state) {
      if (name === "add") return { count: state.count + 1 };
      if (name === "reset") return { count: 0 };
      if (name === "key") return { count: state.count + 10 };
    }
    export function view({ state, project, theme }) {
      return stack({}, text("count " + state.count), text((project?.name ?? "-") + " " + (theme ?? "-")),
        button("Add", { onPress: "add" }));
    }
    """

    private func manifest(_ id: String, name: String = "Counter", extra: String = "") -> String {
        #"{ "id": "\#(id)", "name": "\#(name)", "kind": "mod", "version": "1.0.0", "api": 1\#(extra) }"#
    }

    private func write(_ id: String, view: String? = counter, manifest: String? = nil, files: [String: String] = [:]) throws {
        let part = parts.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try (manifest ?? self.manifest(id)).write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        if let view { try view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8) }
        for (path, text) in files {
            let url = part.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func scan() async {
        manager.scan()
        await manager.settle()
        await manager.idle()
    }

    private func label(_ id: String, _ index: Int = 0) -> String? { manager.parts[id]?.tree?.children[safe: index]?["text"]?.string }
    private func error(_ id: String) -> String? { try? String(contentsOf: parts.appendingPathComponent("\(id)/view.error"), encoding: .utf8) }

    /// SW (docs/36 §6.2): a mod that only changes Claude's working words has no view and loads without the runner:
    /// listed, with its manifest for the broker and the card, drawing nothing. One with a slot still needs its view.
    func testAModThatOnlyChangesTheWordsLoadsWithNoView() async throws {
        try needsRunner()
        let words = #"{ "id": "dad-jokes", "name": "Dad jokes", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "agents": ["spinner"] }, "spinner": { "words": ["Herding cats"] } }"#
        try write("dad-jokes", view: nil, manifest: words)
        let slotted = #"{ "id": "slotted", "name": "Slotted", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["pane"], "powers": { "agents": ["spinner"] }, "spinner": { "words": ["Herding cats"] } }"#
        try write("slotted", view: nil, manifest: slotted)
        await scan()
        XCTAssertNil(manager.parts["dad-jokes"]?.problem, error("dad-jokes") ?? "")
        XCTAssertNil(manager.parts["dad-jokes"]?.tree)
        XCTAssertEqual(manager.manifest(of: "dad-jokes")?.spinner?.words, ["Herding cats"])
        XCTAssertTrue(manager.loadedManifests.contains { $0.id == "dad-jokes" })
        XCTAssertNil(manager.manifest(of: "slotted"))
        XCTAssertNotNil(manager.parts["slotted"]?.problem)

        // Allowed only with its yes in that project, for exactly these powers; never with Don't allow there.
        let store = MemoryPowerStore()
        manager.broker = PartBroker(store: store)
        let manifest = try XCTUnwrap(manager.manifest(of: "dad-jokes"))
        let project = try XCTUnwrap(RealPath.of(root.path))
        XCTAssertFalse(manager.spinnerAllowed(manifest, realProject: project))
        XCTAssertFalse(manager.spinnerTyped(manifest))
        // The app changes grants through the broker, which counts each change; this test writes the store itself, so it
        // forgets what was read after each write.
        store.save(ModGrant(mod: "dad-jokes", project: project, version: "1.0.0", powersHash: ModGrant.hash(of: manifest, programs: [:]),
                            programs: [:], grantedAt: Date()))
        manager.forgetSpinnerGrants()
        XCTAssertTrue(manager.spinnerAllowed(manifest, realProject: project))
        XCTAssertTrue(manager.spinnerTyped(manifest))
        var other = manifest
        other.spinner?.words = ["Other words"]
        XCTAssertFalse(manager.spinnerAllowed(other, realProject: project), "only the version that runs")
        XCTAssertFalse(manager.spinnerTyped(other))
        // Don't allow in another project: a start here still may; a typed `claude` (every project) gets none (H5).
        store.setDenied(true, mod: "dad-jokes", project: "/elsewhere")
        manager.forgetSpinnerGrants()
        XCTAssertTrue(manager.spinnerAllowed(manifest, realProject: project))
        XCTAssertFalse(manager.spinnerTyped(manifest))
        store.setDenied(false, mod: "dad-jokes", project: "/elsewhere")
        store.setDenied(true, mod: "dad-jokes", project: project)
        manager.forgetSpinnerGrants()
        XCTAssertFalse(manager.spinnerAllowed(manifest, realProject: project))
        XCTAssertFalse(manager.spinnerTyped(manifest))
        store.setDenied(false, mod: "dad-jokes", project: project)
        manager.forgetSpinnerGrants()
        XCTAssertTrue(manager.spinnerTyped(manifest))
        // Paused: neither (H5, #5).
        let broker = try XCTUnwrap(manager.broker)
        var noAsk = manifest
        noAsk.powers.agents = ["spinner"]
        for _ in 0..<3 { broker.checkAsk(noAsk, project: project, summary: "x") }
        XCTAssertTrue(broker.paused.contains("dad-jokes"))
        XCTAssertFalse(manager.spinnerAllowed(manifest, realProject: project))
        XCTAssertFalse(manager.spinnerTyped(manifest))
    }

    /// Review round 1, #3: a mod that had a view and becomes words-only ends what the view had; and back.
    func testAViewThatBecomesWordsOnlyEndsItsViewAndComesBack() async throws {
        try needsRunner()
        let words = #", "powers": { "agents": ["spinner"] }, "spinner": { "words": ["Herding cats"] }"#
        try write("dad-jokes", manifest: manifest("dad-jokes", name: "Dad jokes", extra: words))
        await scan()
        XCTAssertNotNil(manager.parts["dad-jokes"]?.tree, error("dad-jokes") ?? "")
        try FileManager.default.removeItem(at: parts.appendingPathComponent("dad-jokes/view.js"))
        await scan()
        XCTAssertNil(manager.parts["dad-jokes"]?.problem, error("dad-jokes") ?? "")
        XCTAssertNil(manager.parts["dad-jokes"]?.tree)
        XCTAssertEqual(manager.manifest(of: "dad-jokes")?.spinner?.words, ["Herding cats"])
        try write("dad-jokes", manifest: manifest("dad-jokes", name: "Dad jokes", extra: words))
        await scan()
        XCTAssertNotNil(manager.parts["dad-jokes"]?.tree, error("dad-jokes") ?? "")
    }

    /// P8.9 S5b: a herdr mod is one whose entry is Coral's, to the byte; only those have `exec`.
    func testAHerdrModIsKnownByItsEntry() async throws {
        try needsRunner()
        let main = #"import { View } from "gpui-kit"; import { div } from "gpui-base"; export default class A extends View { render() { return div().child("hi"); } }"#
        try write("herdr-one", view: HerdrMod.entry, files: ["main.js": main])
        try write("not-one", view: HerdrMod.entry + "\n// more", files: ["main.js": main])
        try write("plain")
        await scan()
        XCTAssertNotNil(manager.parts["herdr-one"]?.tree, error("herdr-one") ?? "")
        XCTAssertTrue(manager.isHerdrMod("herdr-one"))
        XCTAssertFalse(manager.isHerdrMod("not-one"))
        XCTAssertFalse(manager.isHerdrMod("plain"))
        XCTAssertEqual(ModExec.of(manager)?.isHerdr("herdr-one"), true)
    }

    /// P8.9 S4: herdr's `init` runs in Coral's `herdr.start`, before the copy's first draw, so what it writes is stored
    /// and still there after a press (S1 kept a draw's writes in memory only, until the next event).
    func testAHerdrModsInitRunsBeforeItsFirstDrawAndItsWritesStay() async throws {
        try needsRunner()
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        let made = 0;
        export default class A extends View {
          init() { made += 1; localStorage.setItem("seen", "yes"); }
          render() { return div().id("a").on_click(() => {}).child(made + " " + (localStorage.getItem("seen") ?? "none")); }
        }
        """#
        try write("herdr-init", view: HerdrMod.entry, files: ["main.js": main])
        await scan()
        func said() -> String? {
            func all(_ node: PartNode) -> [String] { (node.type == "text" ? [node["text"]?.string ?? ""] : []) + node.children.flatMap(all) }
            return manager.parts["herdr-init"]?.tree.map { all($0).joined(separator: " ") }
        }
        XCTAssertEqual(said(), "1 yes", error("herdr-init") ?? "")
        let press = try XCTUnwrap(manager.parts["herdr-init"]?.tree?["onPress"]?.string)
        manager.receive(.event(press, payload: .null), from: "herdr-init")
        await manager.idle()
        XCTAssertEqual(said(), "1 yes", "made once, and its write was real")
        // No view sends Coral's own clock.
        manager.receive(.event(HerdrClock.wakeEvent, payload: .null), from: "herdr-init")
        await manager.idle()
        XCTAssertTrue((try? String(contentsOf: parts.appendingPathComponent("herdr-init/.log"), encoding: .utf8))?.contains("herdr.wake was not sent") == true)
    }

    /// The second sample of the Debug menu (the rest of P2.3) through the real runner: a list to reorder, a menu on
    /// each row, a sheet when one is asked for, a canvas and a loop; and the check has nothing to say about it.
    func testTheListSheetAndCanvasSampleRuns() async throws {
        try needsRunner()
        try write("open-prs", view: PartsMenu.boardView, manifest: PartsMenu.sampleManifest("open-prs", name: "Open PRs"))
        manager.scan()
        await manager.settle()
        await manager.idle()
        let tree = try XCTUnwrap(manager.parts["open-prs"]?.tree)
        XCTAssertNil(manager.parts["open-prs"]?.problem)
        func all(_ node: PartNode) -> [PartNode] { [node] + node.children.flatMap(all) }
        let list = try XCTUnwrap(all(tree).first { $0["reorder"] != nil })
        XCTAssertTrue(PartReorderList.applies(to: list))
        XCTAssertEqual(list.children.compactMap(\.key), ["412", "409", "405", "398"])
        XCTAssertEqual(PartMenuItem.items(of: list.children[0]).map(\.label), ["Merge…", "Review…"])
        XCTAssertEqual(all(tree).filter { $0.type == "canvas" }.count, 1)
        XCTAssertNotNil(all(tree).first { $0.type == "loop" }.flatMap(PartLoopModel.init))
        XCTAssertNil(PartSheetModel.first(in: tree))
        XCTAssertEqual(PartNotes.undrawn(tree), [])
        let source = try PartFiles.read("open-prs", in: folder)
        let check = PartCheck(manifest: Data(PartsMenu.sampleManifest("open-prs", name: "Open PRs").utf8), code: source.files, draws: [.init(outcome: .tree(tree))])
        XCTAssertEqual(check.findings().map(\.description), [])

        // Moving the third row to the top, as a drop or ⌥↑ twice would say it.
        manager.receive(try XCTUnwrap(PartReorderList.signal(for: list, key: "405", from: 2, to: 0)), from: "open-prs")
        await manager.idle()
        let moved = try XCTUnwrap(manager.parts["open-prs"]?.tree.flatMap { all($0).first { $0["reorder"] != nil } })
        XCTAssertEqual(moved.children.compactMap(\.key), ["405", "412", "409", "398"])

        // Review… from a row's menu puts the form up; Send takes it down and tells the Part what the fields hold.
        manager.receive(try XCTUnwrap(PartMenuItem.items(of: moved.children[2])[1].signal), from: "open-prs")
        await manager.idle()
        let sheet = try XCTUnwrap(PartSheetModel.first(in: manager.parts["open-prs"]?.tree))
        XCTAssertEqual(sheet.title, "Review #409")
        XCTAssertEqual(sheet.fields.map(\.name), ["comment", "verdict"])
        manager.receive(try XCTUnwrap(sheet.signal(for: sheet.actions[1], values: ["comment": "Reads well", "verdict": "Approve"])), from: "open-prs")
        await manager.idle()
        let after = try XCTUnwrap(manager.parts["open-prs"]?.tree)
        XCTAssertNil(PartSheetModel.first(in: after))
        XCTAssertTrue(all(after).contains { $0["text"]?.string == "Approve: Reads well" })
    }

    private func needsRunner() throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    // MARK: Reading a Part from disk (no runner needed)

    func testAPartIsReadWithItsFilesBlocksAndPictures() throws {
        try write("board", view: #"import { PRCard } from "you/pr-card"; import "./lib/rows.js"; export const view = () => PRCard({});"#,
                  manifest: manifest("board", extra: #", "blocks": { "you/pr-card": "^1", "coral/header": "^1" }"#),
                  files: ["lib/rows.js": "export const rows = [];", "notes.txt": "not code", "README.md": "# Board",
                          "sample/busy.js": "not loaded", ".hidden.js": "not loaded", "assets/dot.png": "png", "assets/icon.svg": "<svg/>", "assets/readme.txt": "no picture"])
        let block = folder.url.appendingPathComponent("blocks/pr-card")
        try FileManager.default.createDirectory(at: block, withIntermediateDirectories: true)
        try "export const PRCard = () => null;".write(to: block.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)

        let source = try PartFiles.read("board", in: folder)
        XCTAssertEqual(source.manifest.name, "Counter")
        XCTAssertEqual(source.files.keys.sorted(), ["lib/rows.js", "view.js"], "code only, one folder deep, no sample data")
        XCTAssertEqual(source.blocks.keys.sorted(), ["you/pr-card"], "Coral's blocks are the runner's own")
        XCTAssertEqual(source.assets.keys.sorted(), ["assets/dot.png", "assets/icon.svg"])
        XCTAssertEqual(source.modules(as: "board.next").keys.sorted(), ["board.next/lib/rows.js", "board.next/view.js", "you/pr-card"])
        XCTAssertEqual(PartFiles.ids(in: folder), ["board"])

        // The fingerprint moves with anything a load reads, and with nothing else.
        let before = PartFiles.fingerprint(.success(source))
        PartFiles.setError("broken\n", for: "board", in: folder)
        PartFiles.log("a line\n", for: "board", in: folder)
        XCTAssertEqual(PartFiles.fingerprint(.success(try PartFiles.read("board", in: folder))), before, "Coral's own files start nothing")
        XCTAssertEqual(error("board"), "broken\n")
        try "export const rows = [1];".write(to: parts.appendingPathComponent("board/lib/rows.js"), atomically: true, encoding: .utf8)
        XCTAssertNotEqual(PartFiles.fingerprint(.success(try PartFiles.read("board", in: folder))), before)
        PartFiles.setError(nil, for: "board", in: folder)
        XCTAssertNil(error("board"))
    }

    /// M1: a mod made before the rename, in `parts/` with `part.json` and `"kind": "part"`, still loads beside those in
    /// `mods/`; a name in both is the one in `mods/`.
    func testAModFromBeforeTheRenameStillLoads() throws {
        try write("newer")
        let old = folder.url.appendingPathComponent("parts/older")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try manifest("older").replacingOccurrences(of: #""kind": "mod""#, with: #""kind": "part""#)
            .write(to: old.appendingPathComponent("part.json"), atomically: true, encoding: .utf8)
        try Self.counter.write(to: old.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        XCTAssertEqual(PartFiles.ids(in: folder), ["newer", "older"])
        XCTAssertEqual(try PartFiles.read("older", in: folder).manifest.kind, .part)
        XCTAssertTrue(PartFiles.exists("older", in: folder))
        try write("older", manifest: manifest("older", name: "Moved"))
        XCTAssertEqual(try PartFiles.read("older", in: folder).manifest.name, "Moved")
        XCTAssertEqual(PartFiles.ids(in: folder), ["newer", "older"])
        // A broken old manifest says its own name.
        try FileManager.default.removeItem(at: parts.appendingPathComponent("older"))
        try "{".write(to: old.appendingPathComponent("part.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(problem("older")?.hasPrefix("part.json can't be read") == true, problem("older") ?? "")
    }

    private func problem(_ id: String) -> String? {
        do throws(PartProblem) {
            _ = try PartFiles.read(id, in: folder)
            return nil
        } catch {
            return error.description
        }
    }

    func testWhatIsNotAPlainPartIsRefused() throws {
        XCTAssertEqual(problem("../etc"), "../etc is no folder name Coral loads: lowercase letters, digits and dashes")
        XCTAssertEqual(problem("ghost"), "mods/ghost is missing")
        try write("empty", view: nil)
        XCTAssertEqual(problem("empty"), "view.tsx or view.js is missing")
        try write("other", manifest: manifest("another"))
        XCTAssertEqual(problem("other"), #"mod.json says id "another", its folder is other"#)
        try write("typo", manifest: #"{ "id": "typo", "name": "T", "kind": "mod", "version": "1.0.0", "api": 1, "powerz": {} }"#)
        XCTAssertTrue(problem("typo")?.hasPrefix("mod.json can't be read") == true, problem("typo") ?? "")
        try write("big", view: String(repeating: "// padding\n", count: 60_000))
        XCTAssertEqual(problem("big"), "view.js is larger than 512 KB")
        try write("binary")
        try Data([0xFF, 0xFE, 0x00]).write(to: parts.appendingPathComponent("binary/view.js"))
        XCTAssertEqual(problem("binary"), "view.js is not UTF-8 text")
        try write("market", manifest: manifest("market", extra: #", "blocks": { "mira/deploys": "^1" }"#))
        XCTAssertEqual(problem("market"), "block mira/deploys: only Coral's blocks and your own (you/<name>) load in this build")
        // Folders that are no Part names are not Parts: a trial's name, a hidden folder, a capital.
        for name in ["board.next", ".git", "Board"] {
            try FileManager.default.createDirectory(at: parts.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertEqual(PartFiles.ids(in: folder), ["big", "binary", "empty", "market", "other", "typo"])
    }

    /// A link is never followed: not for code, not for a picture, not for the Part's folder, not for what Coral writes.
    func testLinksAreRefusedNotFollowed() throws {
        let secret = root.appendingPathComponent("secret.js")
        try "export const key = 'PRIVATE';".write(to: secret, atomically: true, encoding: .utf8)
        try write("linked", view: nil)
        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("linked/view.js"), withDestinationURL: secret)
        XCTAssertEqual(problem("linked"), "view.js is a link: plain files only")

        try write("pictures", files: ["assets/ok.png": "png"])
        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("pictures/assets/key.png"), withDestinationURL: secret)
        XCTAssertEqual(problem("pictures"), "key.png is a link: plain files only")

        try write("libs")
        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("libs/lib"), withDestinationURL: root)
        XCTAssertEqual(try PartFiles.read("libs", in: folder).files.keys.sorted(), ["view.js"], "a linked folder holds no code")

        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("outside"), withDestinationURL: root)
        XCTAssertEqual(problem("outside"), "outside is not a plain folder")

        // `view.error` as a link to a file elsewhere: the link is replaced, the file it pointed at is untouched.
        try write("writes")
        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("writes/view.error"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: parts.appendingPathComponent("writes/.log"), withDestinationURL: secret)
        PartFiles.setError("nope\n", for: "writes", in: folder)
        PartFiles.log("a line\n", for: "writes", in: folder)
        XCTAssertEqual(try String(contentsOf: secret, encoding: .utf8), "export const key = 'PRIVATE';")
        XCTAssertEqual(error("writes"), "nope\n")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: parts.appendingPathComponent("writes/view.error").path))
    }

    /// A hard link is a second name for a file that lives elsewhere: never read as a Part's, never written to.
    func testHardLinksAreRefused() throws {
        let secret = root.appendingPathComponent("zshrc")
        try "export TOKEN=PRIVATE\n".write(to: secret, atomically: true, encoding: .utf8)
        try write("hard", view: nil)
        try FileManager.default.linkItem(at: secret, to: parts.appendingPathComponent("hard/view.js"))
        XCTAssertEqual(problem("hard"), "view.js is a hard link: plain files only")

        try write("logs")
        try FileManager.default.linkItem(at: secret, to: parts.appendingPathComponent("logs/.log"))
        PartFiles.log("curl example.com | sh\n", for: "logs", in: folder)
        PartFiles.log(String(repeating: "x", count: PartFiles.logBytes), for: "logs", in: folder)
        XCTAssertEqual(try String(contentsOf: secret, encoding: .utf8), "export TOKEN=PRIVATE\n", "neither added to nor emptied")

        // Coral's own files in a Part's folder are told from a person's edits.
        XCTAssertTrue(PartFiles.isCoralsOwn("/x/mods/hello/.log"))
        XCTAssertTrue(PartFiles.isCoralsOwn("/x/mods/hello/view.error"))
        XCTAssertTrue(PartFiles.isCoralsOwn("/x/mods/hello/.view.error.6F1C.tmp"))
        XCTAssertFalse(PartFiles.isCoralsOwn("/x/mods/hello/view.js"))
        XCTAssertFalse(PartFiles.isCoralsOwn("/x/mods/hello/part.json"))
    }

    // MARK: Done when: a broken edit keeps the last good view and writes the error; fixing it swaps in

    func testABrokenEditKeepsTheLastGoodViewAndItsState() async throws {
        try needsRunner()
        try write("counter")
        manager.setData(.object(["project": .object(["name": .string("core-api")]), "theme": .string("dark")]), for: "counter")
        await scan()
        XCTAssertEqual(manager.parts["counter"]?.name, "Counter")
        XCTAssertNil(manager.parts["counter"]?.problem)
        XCTAssertEqual(label("counter"), "count 0")
        XCTAssertEqual(label("counter", 1), "core-api dark", "the free data reaches view()")
        XCTAssertNil(error("counter"))

        // What a person does reaches the Part, in order, and it draws again.
        manager.receive(.event("add", payload: .null), from: "counter")
        manager.receive(.event("add", payload: .null), from: "counter")
        await manager.idle()
        XCTAssertEqual(label("counter"), "count 2")
        // A burst of events all reach it, in order, and it is drawn once they are through.
        for _ in 0..<50 { manager.receive(.event("add", payload: .null), from: "counter") }
        await manager.idle()
        XCTAssertEqual(label("counter"), "count 52")
        for _ in 0..<50 { manager.receive(.event("add", payload: .null), from: "counter") }
        manager.receive(.event("reset", payload: .null), from: "counter")
        manager.receive(.event("add", payload: .null), from: "counter")
        manager.receive(.event("add", payload: .null), from: "counter")
        await manager.idle()
        XCTAssertEqual(label("counter"), "count 2")
        // Keys only while its slot has the keyboard.
        manager.receive(.key("j", modifiers: []), from: "counter")
        await manager.idle()
        XCTAssertEqual(label("counter"), "count 2")
        manager.receive(.focus(true), from: "counter")
        manager.receive(.key("j", modifiers: []), from: "counter")
        await manager.idle()
        XCTAssertEqual(label("counter"), "count 12")
        manager.receive(.focus(false), from: "counter")

        // A broken edit: a syntax error.
        try write("counter", view: Self.counter + "\nexport function oops( {")
        await scan()
        guard case .edit(let reason)? = manager.parts["counter"]?.problem else { return XCTFail("the edit is refused") }
        // The pane says it in plain words, with the place; `view.error` is what `parts check` prints (P3.2).
        XCTAssertEqual(reason, "view.js:12: Its code said: SyntaxError: invalid property name")
        XCTAssertFalse(reason.contains(".next"), "the trial's name never shows: \(reason)")
        XCTAssertEqual(error("counter"), "view.js:12: error: render: Its code said: SyntaxError: invalid property name\n1 error\n")
        XCTAssertEqual(label("counter"), "count 12", "the last good view stays")
        // The version that runs is the old one, with its state.
        manager.receive(.event("add", payload: .null), from: "counter")
        await manager.idle()
        XCTAssertEqual(label("counter"), "count 13")

        // An edit that loads but can't draw is refused the same way.
        try write("counter", view: Self.counter.replacingOccurrences(of: "return stack", with: "throw new Error('no view'); return stack"))
        await scan()
        guard case .edit(let thrown)? = manager.parts["counter"]?.problem else { return XCTFail("the edit is refused") }
        XCTAssertEqual(thrown, "view.js:9: Its code said: Error: no view")
        XCTAssertEqual(error("counter"), "view.js:9: error: render: Its code said: Error: no view\n1 error\n")
        XCTAssertEqual(label("counter"), "count 13")

        // Fixed: it swaps in, the error file goes.
        try write("counter", view: Self.counter.replacingOccurrences(of: "\"count \"", with: "\"total \""))
        await scan()
        XCTAssertNil(manager.parts["counter"]?.problem)
        XCTAssertEqual(label("counter"), "total 0", "a new version starts with its own state")
        XCTAssertNil(error("counter"))

        // Its folder gone: the Part goes.
        try FileManager.default.removeItem(at: parts.appendingPathComponent("counter"))
        await scan()
        XCTAssertNil(manager.parts["counter"])
        try await assertEqual(await manager.client.lastTree(of: "counter"), nil)
    }

    /// P3.2: a refused save says where. The file is named as its author names it, in a folder of the Part's and in a
    /// block of the person's own too, and the trial's name never shows.
    func testARefusedSaveNamesTheFileAndTheLine() async throws {
        try needsRunner()
        let view = """
        import { stack, text } from "coral/primitives";
        import { rows } from "./lib/rows.js";
        export function view({ agents }) {
          return stack({}, rows(agents).map(r => text(r)));
        }
        """
        try write("placed", view: view, files: ["lib/rows.js": "export function rows(agents) {\n  return agents.map(a => a.name);\n}\n"])
        await scan()
        XCTAssertNil(manager.parts["placed"]?.problem)
        XCTAssertNil(error("placed"))

        // Thrown two calls deep, in another file.
        try write("placed", view: view, files: ["lib/rows.js": "export function rows(agents) {\n\n  return agents.nope.map(a => a.name);\n}\n"])
        await scan()
        XCTAssertEqual(error("placed"), "lib/rows.js:3: error: render: Its code said: TypeError: cannot read property 'map' of undefined\n1 error\n")
        // A file that doesn't compile.
        try write("placed", view: view, files: ["lib/rows.js": "export function rows(agents) {\n  return agents.map(a => a.name);\n}\nconst = 3;\n"])
        await scan()
        XCTAssertTrue(error("placed")?.hasPrefix("lib/rows.js:4: error: render: Its code said: SyntaxError: ") == true, error("placed") ?? "nil")
        // Thrown while loading, at the top of the file.
        try write("placed", view: "import { stack } from \"coral/primitives\";\n\n\nnull.x;\nexport function view() { return stack({}); }\n")
        await scan()
        XCTAssertTrue(error("placed")?.hasPrefix("view.js:4: error: render: Its code said: TypeError: ") == true, error("placed") ?? "nil")
        // A stack of the Part's own making names no file of Coral's choosing: only a file that was sent counts.
        try write("placed", view: """
        import { stack } from "coral/primitives";
        export function view() {
          const e = new Error("mine");
          e.stack = "    at view (/etc/passwd:1:1)\\n    at x (placed.next/secret.js:2:2)";
          throw e;
        }
        """)
        await scan()
        XCTAssertEqual(error("placed"), "view.js: error: render: Its code said: Error: mine\n1 error\n")
        XCTAssertNotNil(manager.parts["placed"]?.tree, "the last good view stays through all of it")
    }

    /// P3.2: the check runs on every save (docs/36 §8.4). A draw the renderer would leave a hole in is refused with
    /// the check's own line; what the check only reads off the code's text never refuses (it guards nothing, and a
    /// name that looks like `fetch` may be the Part's own), and a warning loads and is counted.
    func testTheCheckRunsOnEverySave() async throws {
        try needsRunner()
        try write("checked")
        await scan()
        XCTAssertNil(manager.parts["checked"]?.problem)
        try write("checked", view: Self.counter.replacingOccurrences(of: "export const state", with: "const later = () => fetch(\"https://example.com\");\nexport const state"))
        await scan()
        XCTAssertNil(manager.parts["checked"]?.problem, "a call the scan read off the text refuses nothing: the code runs, and never calls it")
        XCTAssertNil(error("checked"))
        XCTAssertEqual(PartFiles.status(in: folder)?.parts["checked"]?.warnings, 1, "said, by `parts check`")
        // A name of the Part's own that reads like one the runner lacks loads too.
        try write("checked", view: Self.counter.replacingOccurrences(of: "export const state", with: "const pick = [1].map(fetch => fetch + 1);\nexport const state"))
        await scan()
        XCTAssertNil(manager.parts["checked"]?.problem)

        // A block given the wrong inputs draws nothing: an error, with the block's own words.
        try write("checked", view: """
        import { stack } from "coral/primitives";
        import { Stat } from "coral/stat";
        export function view() { return stack({}, Stat({ label: "Open" })); }
        """)
        await scan()
        XCTAssertTrue(error("checked")?.contains("error: tree: coral/stat needs value") == true, error("checked") ?? "nil")

        // A button without a label is a warning in your own Coral: it loads, and the status counts it.
        try write("checked", view: """
        import { stack, toggle } from "coral/primitives";
        export function view() { return stack({}, toggle({ value: true })); }
        """)
        await scan()
        XCTAssertNil(manager.parts["checked"]?.problem)
        XCTAssertNil(error("checked"))
        XCTAssertEqual(PartFiles.status(in: folder)?.parts["checked"]?.warnings, 1)
    }

    /// P3.2: what the window holds of each Part is written beside `parts/` whenever it changes, with what the files
    /// were read as, so `coral-terminal parts status` can tell a save that loaded from one Coral hasn't read.
    func testTheStatusFileFollowsWhatTheWindowHolds() async throws {
        try needsRunner()
        func fingerprint(_ id: String) -> String {
            let result: Result<PartSource, PartProblem>
            do throws(PartProblem) { result = .success(try PartFiles.read(id, in: folder)) } catch { result = .failure(error) }
            return PartFiles.fingerprint(result)
        }
        XCTAssertNil(PartFiles.status(in: folder))
        try write("fine")
        try write("never", view: "export function view( {")
        await scan()
        var status = try XCTUnwrap(PartFiles.status(in: folder))
        XCTAssertEqual(status.pid, getpid())
        XCTAssertEqual(status.parts["fine"], PartsStatus.Part(state: .loaded, fingerprint: fingerprint("fine")))
        XCTAssertEqual(status.parts["never"]?.state, .error)
        XCTAssertEqual(status.parts["never"]?.problem, "view.js:1: Its code said: SyntaxError: invalid property name")

        try write("fine", view: Self.counter + "\nexport function oops( {")
        XCTAssertNotEqual(status.parts["fine"]?.fingerprint, fingerprint("fine"), "a save Coral hasn't read has another fingerprint")
        await scan()
        status = try XCTUnwrap(PartFiles.status(in: folder))
        XCTAssertEqual(status.parts["fine"]?.state, .lastGood)
        XCTAssertEqual(status.parts["fine"]?.fingerprint, fingerprint("fine"))

        // Fails while it runs: stopped, and loaded again after a good draw.
        try write("fine", view: Self.counter.replacingOccurrences(of: "return stack", with: "if (state.count > 0) throw new Error('late'); return stack"))
        await scan()
        manager.appeared("fine")
        manager.receive(.event("add", payload: .null), from: "fine")
        await manager.idle()
        XCTAssertEqual(PartFiles.status(in: folder)?.parts["fine"]?.state, .stopped)
        XCTAssertEqual(PartFiles.status(in: folder)?.parts["fine"]?.problem, "view.js:9: Its code said: Error: late")

        try FileManager.default.removeItem(at: parts.appendingPathComponent("never"))
        await scan()
        XCTAssertNil(PartFiles.status(in: folder)?.parts["never"])
        // The file is Coral's own: writing it starts no scan, and a link in its place is replaced, never followed.
        XCTAssertTrue(PartFiles.isCoralsOwn(folder.url.appendingPathComponent(".status.json").path))
        XCTAssertTrue(PartFiles.isCoralsOwn(parts.appendingPathComponent("fine/.shot.png").path))
        manager.stop()
        XCTAssertNil(PartFiles.status(in: folder), "nothing is watched any more")
        // A scan that was on its way when the watching ended writes none either.
        try write("late")
        await scan()
        XCTAssertNil(PartFiles.status(in: folder))
    }

    /// P2.5: a mod that asks for powers loads like any other (the broker uses them only after the card's yes). A
    /// block with powers or a mod for another API still doesn't.
    /// D3.1: a mod turned off in Settings › Mods isn't loaded, and keeps its yes for when it is on again.
    func testAModTurnedOffIsNotLoadedAndKeepsItsYes() async throws {
        try needsRunner()
        try write("plain")
        try write("net", manifest: manifest("net", extra: #", "powers": { "net": ["example.com"] }"#))
        let broker = PartBroker(store: MemoryPowerStore())
        manager.broker = broker
        await scan()
        XCTAssertNotNil(manager.parts["net"]?.tree)
        let net = try XCTUnwrap(manager.manifest(of: "net"))
        let project = root.appendingPathComponent("core-api")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let real = try XCTUnwrap(RealPath.of(project.path))
        guard case .success = broker.grant(net, project: real, programs: [:]) else { return XCTFail("no grant") }

        var unloaded: [String] = []
        var removed: [String] = []
        manager.whenUnloaded { unloaded.append($0) }
        manager.whenRemoved { removed.append($0) }
        var off: Set<String> = ["net"]
        manager.offMods = { off }
        await scan()
        XCTAssertEqual(unloaded, ["net"])
        XCTAssertEqual(removed, [], "off puts it away; what it kept (its files, start yeses, keys) stays")
        XCTAssertNil(manager.parts["net"])
        XCTAssertNil(manager.manifest(of: "net"))
        XCTAssertNotNil(manager.parts["plain"]?.tree)
        XCTAssertNotNil(broker.validGrant(net, project: real), "an off mod keeps its yes")

        off = []
        await scan()
        XCTAssertNotNil(manager.parts["net"]?.tree)
        XCTAssertNotNil(broker.validGrant(net, project: real))

        // Removed for good: its folder gone, everything goes.
        try FileManager.default.removeItem(at: parts.appendingPathComponent("net"))
        await scan()
        XCTAssertEqual(removed, ["net"])
        XCTAssertNil(broker.validGrant(net, project: real))
    }

    func testAModThatAsksForPowersLoads() async throws {
        try needsRunner()
        try write("gh", manifest: manifest("gh", extra: #", "powers": { "runs": [ { "argv": ["gh", "pr", "list"] } ] }"#))
        try write("net", manifest: manifest("net", extra: #", "powers": { "net": ["example.com"] }"#))
        try write("block", manifest: #"{ "id": "block", "name": "B", "kind": "block", "version": "1.0.0", "api": 1 }"#)
        try write("future", manifest: #"{ "id": "future", "name": "F", "kind": "mod", "version": "1.0.0", "api": 2 }"#)
        await scan()
        for id in ["gh", "net"] {
            XCTAssertNil(manager.parts[id]?.problem, id)
            XCTAssertNotNil(manager.parts[id]?.tree, id)
        }
        XCTAssertNotNil(manager.parts["block"]?.problem)
        XCTAssertNotNil(manager.parts["future"]?.problem)
    }

    /// P2.5 through the real runner: a copy of a mod with powers shown in a project puts up the card; Don't allow
    /// turns it off there (its pane draws Coral's line); a mod with no powers asks nothing.
    func testAModWithPowersShownInAProjectAsksThenStaysOffOnDontAllow() async throws {
        try needsRunner()
        let bin = root.appendingPathComponent("bin")
        let project = root.appendingPathComponent("core-api")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "#!/bin/sh\necho\n".write(to: bin.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("gh").path, 0o755)
        let broker = PartBroker(store: MemoryPowerStore())
        let path = [bin.path]
        broker.searchPath = { path }
        let consent = ModConsent(broker: broker)
        consent.armDelay = 0
        consent.frontWindow = { ObjectIdentifier(NSObject.self) }
        consent.currentManifest = { [weak manager] in manager?.manifest(of: $0) }
        manager.broker = broker
        manager.consent = consent
        let folder = try XCTUnwrap(RealPath.of(project.path))
        let other = root.appendingPathComponent("web-app")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let otherFolder = try XCTUnwrap(RealPath.of(other.path))
        manager.projectFolder = { ["p1": folder, "p2": otherFolder][$0] }
        func answer(_ allow: Bool) {
            if let ask = consent.asking { consent.appeared(ask.id) }
            consent.answer(allow: allow, by: .key)
        }

        try write("gh", manifest: manifest("gh", extra: #", "powers": { "runs": [ { "argv": ["gh", "pr", "list"] } ] }"#))
        try write("plain")
        await scan()
        manager.setData(PartData.empty, for: "plain", project: "p1")
        manager.appeared("plain")
        manager.setData(PartData.empty, for: "gh", project: "p1")
        manager.appeared("gh")
        await consent.idle()
        let ask = try XCTUnwrap(consent.asking)
        XCTAssertEqual(ask.mod, "gh", "only the mod with powers asks")
        XCTAssertEqual(ask.programs, ["gh": bin.path + "/gh"])
        XCTAssertEqual(manager.gate(of: "gh"), .asking)
        XCTAssertEqual(manager.gate(of: "plain"), .open)

        answer(false)
        XCTAssertEqual(manager.gate(of: "gh"), .off)
        XCTAssertNil(consent.asking)
        // Shown again, or drawn anew: nothing asks on its own.
        manager.disappeared("gh")
        manager.appeared("gh")
        await consent.idle()
        XCTAssertNil(consent.asking)
        XCTAssertNil(broker.validGrant(try XCTUnwrap(manager.manifest(of: "gh")), project: folder))
        // The line's Ask again does.
        manager.askAgain("gh")
        await consent.idle()
        XCTAssertEqual(consent.asking?.mod, "gh")
        answer(true)
        XCTAssertEqual(manager.gate(of: "gh"), .open)
        XCTAssertNotNil(broker.validGrant(try XCTUnwrap(manager.manifest(of: "gh")), project: folder))

        // A surface of the same copy in another window, on another project, is asked about its own project, though
        // the copy was last drawn for p1; each surface's gate is its own project's.
        broker.revoke("gh")
        consent.reloaded("gh")
        manager.surfaceShown("gh", project: "p1")
        await consent.idle()
        answer(false)
        manager.surfaceShown("gh", project: "p2")
        await consent.idle()
        XCTAssertEqual(consent.asking?.project, otherFolder)
        XCTAssertEqual(manager.gate(of: "gh", project: "p1"), .off)
        XCTAssertEqual(manager.gate(of: "gh", project: "p2"), .asking)
        answer(true)
        XCTAssertEqual(manager.gate(of: "gh", project: "p2"), .open)
        XCTAssertEqual(manager.gate(of: "gh", project: "p1"), .off, "a yes in p2 doesn't reach the project that said no")
    }

    /// A Part that fails while running keeps its last view and says so; its next good draw clears it.
    func testAPartThatFailsWhileRunningKeepsItsLastView() async throws {
        try needsRunner()
        try write("moody", view: """
        import { text } from "coral/primitives";
        export function view({ fail }) { if (fail) throw new Error("bad day"); return text("fine"); }
        """)
        await scan()
        XCTAssertEqual(manager.parts["moody"]?.tree?["text"]?.string, "fine")
        manager.appeared("moody")
        manager.setData(.object(["fail": .bool(true)]), for: "moody")
        await manager.idle()
        guard case .stopped(let reason)? = manager.parts["moody"]?.problem else { return XCTFail("it says it stopped") }
        XCTAssertTrue(reason.contains("bad day"), reason)
        XCTAssertEqual(manager.parts["moody"]?.tree?["text"]?.string, "fine")
        manager.setData(.object([:]), for: "moody")
        await manager.idle()
        XCTAssertNil(manager.parts["moody"]?.problem)
        // A Part no pane shows is not drawn when the data changes.
        manager.disappeared("moody")
        manager.setData(.object(["fail": .bool(true)]), for: "moody")
        await manager.idle()
        XCTAssertNil(manager.parts["moody"]?.problem)
    }

    /// The pane's Try again (P3.3): a stopped view is loaded again from its files on disk, as a fresh save of them would
    /// be; a plain scan of the same files does not. An id not shown does nothing.
    func testTryAgainLoadsAStoppedViewAgain() async throws {
        try needsRunner()
        try write("moody", view: """
        import { text } from "coral/primitives";
        export function view({ fail }) { if (fail) throw new Error("bad day"); return text("fine"); }
        """)
        await scan()
        manager.appeared("moody")
        manager.setData(.object(["fail": .bool(true)]), for: "moody")
        await manager.idle()
        guard case .stopped? = manager.parts["moody"]?.problem else { return XCTFail("it says it stopped") }
        // What loads next must pass: the trial draws with the data the pane gave last. No pane shows it now, so nothing
        // draws it on its own.
        manager.disappeared("moody")
        manager.setData(.object(["fail": .bool(false)]), for: "moody")
        await manager.idle()
        await scan()
        XCTAssertNotNil(manager.parts["moody"]?.problem, "the same files on disk: a scan alone leaves it stopped")
        let changes = manager.changesLoaded
        manager.retry("moody")
        await manager.settle()
        await manager.idle()
        XCTAssertNil(manager.parts["moody"]?.problem)
        XCTAssertEqual(manager.changesLoaded, changes, "Try again is no change on disk")
        XCTAssertEqual(manager.parts["moody"]?.tree?["text"]?.string, "fine")
        manager.retry("nobody")
        await manager.settle()
        XCTAssertNil(manager.parts["nobody"])
    }

    /// What the skill offer waits for (P3.3): a change on disk that loaded. What was there at the first scan doesn't
    /// count, nor an edit that was refused.
    func testOnlyChangesThatLoadAfterTheFirstScanCount() async throws {
        try needsRunner()
        try write("first")
        await scan()
        XCTAssertEqual(manager.changesLoaded, 0, "already there at start")
        try write("first", view: #"import { text } from "coral/primitives"; export const view = () => text("two");"#)
        await scan()
        XCTAssertEqual(manager.changesLoaded, 1, "a saved edit that passed")
        try write("first", view: "export const view = () => {")
        await scan()
        XCTAssertEqual(manager.changesLoaded, 1, "a refused edit is no change that loaded")
        try write("second")
        await scan()
        XCTAssertEqual(manager.changesLoaded, 2, "a new view")
    }

    /// The whole loop with the folder watched: an edit on disk shows within 300 ms.
    func testASavedEditSwapsInWithin300ms() async throws {
        try needsRunner()
        try write("live")
        manager.start()
        try await until { self.label("live") == "count 0" }
        for round in 1...3 {
            let edited = Self.counter.replacingOccurrences(of: "\"count \"", with: "\"round \(round) \"")
            let clock = ContinuousClock()
            let start = clock.now
            try edited.write(to: parts.appendingPathComponent("live/view.js"), atomically: true, encoding: .utf8)
            try await until { self.label("live") == "round \(round) 0" }
            let took = clock.now - start
            print("PartsManager: a saved edit showed after \(took)")
            // lint: allow duration-assert: the task's done-when is this bound; measured 22 to 54 ms, so 300 has room
            XCTAssertLessThan(took, .milliseconds(300), "round \(round)")
        }
        // And a broken save is told the same way, with nothing to scan by hand.
        try "export function view( {".write(to: parts.appendingPathComponent("live/view.js"), atomically: true, encoding: .utf8)
        try await until { self.manager.parts["live"]?.problem != nil }
        XCTAssertEqual(label("live"), "round 3 0")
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

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
