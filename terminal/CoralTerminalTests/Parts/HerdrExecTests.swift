import CoralKit
import CoralParts
import XCTest
@testable import CoralTerminal

/// P8.9 S5b (docs/36 §17.8): a herdr mod's `exec` runs only as one of the commands the person said yes to, from a press,
/// and its promise settles with the answer. Programs are scripts in a temp folder; nothing reads the person's own.
@MainActor
final class HerdrExecTests: XCTestCase {
    private var root: String!
    private var project: String!
    private var other: String!
    private var manager: PartsManager!
    private var store: MemoryPowerStore!
    private var broker: PartBroker!
    private var heard: [(event: String, payload: JSONValue)] = []

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("HerdrExec-\(UUID().uuidString)").path
        for folder in ["project/sub", "other", "bin", "home", "config"] { try FileManager.default.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true) }
        root = try XCTUnwrap(RealPath.of(base))
        project = root + "/project"
        other = root + "/other"
        // A `gh` that says where it is, what it was given, and an address with a login in it.
        let gh = root + "/bin/gh"
        try "#!/bin/sh\npwd\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done\necho \"env=$SECRET\"\necho origin https://me:tok3n@github.com/a/b\n".write(toFile: gh, atomically: true, encoding: .utf8)
        chmod(gh, 0o755)
        let folder = ConfigFolder(url: URL(fileURLWithPath: root + "/config"), mirrorsToDatabase: false)
        try folder.prepare()
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        store = MemoryPowerStore()
        broker = PartBroker(store: store)
        let path = [root + "/bin", "/usr/bin", "/bin"], folders = [project!, other!], here = project!
        broker.searchPath = { path }
        broker.projectFolders = { folders }
        broker.home = root + "/home"
        manager.broker = broker
        manager.projectFolder = { $0 == "p1" ? here : nil }
        heard = []
        try XCTUnwrap(ModExec.of(manager)).isHerdr = { $0 == "spaces" }
    }

    override func tearDown() async throws {
        manager.stop()
        try? FileManager.default.removeItem(atPath: root)
    }

    private func manifest(scope: String = "here") throws -> PartManifest {
        try PartManifest.read(Data(#"""
        { "id": "spaces", "name": "Spaces", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
          { "argv": ["gh", "pr", "view", "{n:int 1..99}", "--json", "a"], "scope": "\#(scope)" },
          { "argv": ["gh", "pr", "view", "{n:int 1..99}", "--json", "b"], "scope": "\#(scope)" }] } }
        """#.utf8))
    }

    private func grant(_ manifest: PartManifest, in folder: String) async throws {
        let programs = try await broker.pinPrograms(for: manifest).get()
        _ = try broker.grant(manifest, project: folder, programs: programs).get()
    }

    private func context(_ manifest: PartManifest, _ activation: ModActivationGrant?, event: String = "h:/row", stale: Bool = false) -> ModEffectContext {
        ModEffectContext(mod: manifest.id, copy: manifest.id, event: event, activation: activation, project: "p1", window: AnyHashable("w"),
                         manifest: manifest, stale: stale, answer: { [weak self] event, payload in
                             self?.heard.append((event, payload))
                             return true
                         })
    }

    private func exec(_ argv: [String], _ options: [String: JSONValue] = [:], as name: String = "r1:1") -> ModEffect {
        ModEffect(kind: "herdr.exec", args: ["argv": .array(argv.map(JSONValue.string)), "options": .object(options), "onResult": .string(name)])
    }

    /// The next answer, its event and payload.
    private func answer(file: StaticString = #filePath, line: UInt = #line) async throws -> [String: JSONValue] {
        for _ in 0..<500 {
            if !heard.isEmpty, case .object(let fields) = heard.removeFirst().payload { return fields }
            try await Task.sleep(for: .milliseconds(10))  // lint: allow sleep-then-assert: polls until the answer came, 5 s at most
        }
        XCTFail("no answer within 5 s", file: file, line: line)
        throw CancellationError()
    }

    private let b = ["gh", "pr", "view", "7", "--json", "b"]

    func testACommandSaidYesToRunsAsItsOwnEntryWithNoLoginInItsOutput() async throws {
        let mod = try manifest()
        try await grant(mod, in: project)
        XCTAssertEqual(manager.dispatch([exec(b)], context(mod, ModActivationGrant(.press))), [.done])
        let got = try await answer()
        XCTAssertEqual(got["code"], .number(0))
        XCTAssertEqual(got["stdout"]?.string, "\(project!)\npr\nview\n7\n--json\nb\nenv=\norigin https://github.com/a/b\n", "the second entry, in the project")
    }

    func testEverythingElseIsRefusedAndAnswered() async throws {
        let mod = try manifest()
        XCTAssertEqual(manager.dispatch([exec(b)], context(mod, ModActivationGrant(.press))), [.done])
        var got = try await answer()
        XCTAssertEqual(got["error"], .string("the mod has no yes for this project yet"))
        try await grant(mod, in: project)
        let cases: [(ModEffect, String)] = [
            (exec(["sh", "-c", "ls"]), "not in what you allowed"), (exec(["gh", "pr", "view", "7", "--json", "c"]), "not in what you allowed"),
            (exec(b + ["--web"]), "not in what you allowed"), (exec(["gh", "pr", "view", "-7", "--json", "b"]), "not in what you allowed"),
            (exec(["GH", "pr", "view", "7", "--json", "b"]), "not in what you allowed"), (exec([]), "it is not a command's words"),
            (exec(b, ["env": .object(["SECRET": .string("x")])]), "env is not an option Coral runs a command with"),
            (exec(b, ["input": .string("x")]), "input is not an option Coral runs a command with"),
            (exec(b, ["on": .string("box")]), "No other machines yet: on \"box\" isn't this Mac; leave it out or null"),
            (exec(b, ["timeout": .number(600_000)]), "a command runs 30 seconds at most"),
            (exec(b, ["cwd": .string(project + "/sub")]), "it runs only in a project's own folder"), (exec(b, ["cwd": .string("/")]), "it runs only in a project's own folder"),
            (exec(b, ["cwd": .string(root + "/home")]), "it runs only in a project's own folder"), (exec(b, ["cwd": .number(1)]), "cwd is a folder"),
            (exec(b, ["cwd": .string(other)]), "the mod has no yes for this project yet"),
        ]
        for (effect, why) in cases {
            XCTAssertEqual(manager.dispatch([effect], context(mod, ModActivationGrant(.press))), [.done])
            got = try await answer()
            XCTAssertEqual(got["error"], .string(why))
            XCTAssertNil(got["stdout"])
        }
        _ = manager.dispatch([exec(["sh", "-c", "ls"])], context(mod, ModActivationGrant(.press)))
        _ = try await answer()
        XCTAssertEqual(manager.refusedSaid["spaces"], "Tried to run sh: not in what you allowed")
        _ = manager.dispatch([exec(["Coral-says-hi"])], context(mod, ModActivationGrant(.press)))
        _ = try await answer()
        XCTAssertEqual(manager.refusedSaid["spaces"], "Tried to run a command: not in what you allowed", "only names Coral knows")
        // A yes in another project covers it only when the command's entry says so.
        try await grant(mod, in: other)
        _ = manager.dispatch([exec(b, ["cwd": .string(other)])], context(mod, ModActivationGrant(.press)))
        got = try await answer()
        XCTAssertEqual(got["error"], .string("it runs in every project you allow only when mod.json says \"scope\": \"granted\" for it"))
        let everywhere = try manifest(scope: "granted")
        try await grant(everywhere, in: project)
        try await grant(everywhere, in: other)
        _ = manager.dispatch([exec(b, ["cwd": .string(other)])], context(everywhere, ModActivationGrant(.press)))
        got = try await answer()
        XCTAssertTrue(got["stdout"]?.string?.hasPrefix(other + "\n") == true, "\(got)")
        XCTAssertFalse(broker.paused.contains("spaces"), "what a herdr mod's card said is off never pauses it")
    }

    func testOnlyAPressRunsOneAndWhatWaitedForItSpendsTheSamePress() async throws {
        let mod = try manifest()
        try await grant(mod, in: project)
        for activation in [nil, ModActivationGrant(.key), ModActivationGrant(.submit), ModActivationGrant(.notice), ModActivationGrant(.pointerUp)] {
            _ = manager.dispatch([exec(b)], context(mod, activation))
            let got = try await answer()
            XCTAssertEqual(got["error"], .string("a command runs from a press"))
        }
        _ = manager.dispatch([exec(b)], context(mod, ModActivationGrant(.press), stale: true))
        var got = try await answer()
        XCTAssertEqual(got["error"], .string("a command runs from a press"))
        // One press: its command, and seven more asked for by what waited for each.
        _ = manager.dispatch([exec(b, as: "r1:0")], context(mod, ModActivationGrant(.press)))
        for n in 1...8 {
            got = try await answer()
            XCTAssertEqual(got["code"], .number(0), "\(n)")
            _ = manager.dispatch([exec(b, as: "r1:\(n)")], context(mod, nil, event: "r1:\(n - 1)"))
        }
        got = try await answer()
        XCTAssertEqual(got["error"], .string("one press runs at most 8 commands"))
        // The press is over a minute later.
        _ = manager.dispatch([exec(b, as: "r2:0")], context(mod, ModActivationGrant(.press)))
        _ = try await answer()
        try XCTUnwrap(ModExec.of(manager)).now = { Date().addingTimeInterval(ModExec.chainSeconds + 1) }
        _ = manager.dispatch([exec(b, as: "r2:1")], context(mod, nil, event: "r2:0"))
        got = try await answer()
        XCTAssertEqual(got["error"], .string("a command runs from a press"))
    }

    func testMoreThanTwoWaitTheirTurn() async throws {
        let mod = try manifest()
        try await grant(mod, in: project)
        _ = manager.dispatch((1...6).map { exec(b, as: "r1:\($0)") }, context(mod, ModActivationGrant(.press)))
        for _ in 1...6 {
            let got = try await answer()
            XCTAssertEqual(got["code"], .number(0), "\(got)")
        }
    }

    func testALoginIsMaskedCutOrNotAndQuickly() {
        XCTAssertEqual(ModExec.masked("a ssh://u:p@h/x\nhttps://me:to", cut: true), "a ssh://h/x\nhttps://")
        XCTAssertEqual(ModExec.masked(#"{"u":"https:\/\/me:tok@h\/x"} https://h/a@v1 me@x.com"#, cut: false), #"{"u":"https:\/\/h\/x"} https://h/a@v1 me@x.com"#)
        let long = "https://x " + String(repeating: "n", count: 400_000) + String(repeating: "://a", count: 50_000)
        let start = Date()
        XCTAssertEqual(ModExec.masked(long, cut: false), long)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "one pass")
    }

    /// Only a herdr mod; a refusal answered is asked again, so past a count none is; a chain is for one answer, of the
    /// same version; a key command is held as every act of one; a job whose copy went is never started.
    func testItsLimitsHold() async throws {
        let mod = try manifest()
        try await grant(mod, in: project)
        let runner = try XCTUnwrap(ModExec.of(manager))
        runner.isHerdr = { _ in false }
        XCTAssertEqual(manager.dispatch([exec(b)], context(mod, ModActivationGrant(.press))), [.refused("only a herdr mod has exec")])
        runner.isHerdr = { _ in true }
        // A chain is over once its answer's acts were decided on.
        _ = manager.dispatch([exec(b, as: "x")], context(mod, ModActivationGrant(.press)))
        _ = try await answer()
        XCTAssertEqual(manager.dispatch([exec(b, as: "y"), exec(b, as: "z")], context(mod, nil, event: "x")), [.done, .done], "both of one answer's")
        for _ in 0..<2 { let got = try await answer(); XCTAssertEqual(got["code"], .number(0)) }
        _ = manager.dispatch([exec(b, as: "w")], context(mod, nil, event: "x"))
        var got = try await answer()
        XCTAssertEqual(got["error"], .string("a command runs from a press"))
        // An answer that asked for nothing leaves no press behind it.
        _ = manager.dispatch([exec(b, as: "late")], context(mod, ModActivationGrant(.press)))
        _ = try await answer()
        runner.now = { Date().addingTimeInterval(ModExec.answerSeconds + 1) }
        _ = manager.dispatch([exec(b)], context(mod, nil, event: "late"))
        got = try await answer()
        XCTAssertEqual(got["error"], .string("a command runs from a press"))
        runner.now = { Date() }
        // Another version, or another project, holds none of it.
        var gone = context(mod, ModActivationGrant(.press))
        gone.holds = { false }
        _ = manager.dispatch([exec(b, as: "v")], gone)
        got = try await answer()
        XCTAssertEqual(got["error"], .string("it waited too long, or the view changed"))
        manager.commandHeld = { _ in "a card is up" }
        _ = manager.dispatch([exec(b)], context(mod, ModActivationGrant(.command)))
        got = try await answer()
        XCTAssertEqual(got["error"], .string("a command runs from a press"))
        for _ in 0..<100 { _ = manager.dispatch([exec(["sh"])], context(mod, nil)) }
        XCTAssertLessThanOrEqual(heard.count, ModExec.refusalsPerMinute)
        XCTAssertFalse(broker.paused.contains("spaces"))
    }

    /// S4: with no press (a timer, a task, init) only a command whose entry repeats runs: while the mod shows, at most
    /// once in its `every` in a project; asked sooner or while hidden it waits, and past its end it fails.
    func testWithNoPressOnlyARepeatingCommandRunsAtItsPaceWhileItShows() async throws {
        let mod = try PartManifest.read(Data(#"""
        { "id": "spaces", "name": "Spaces", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [
          { "argv": ["gh", "pr", "view", "{n:int 1..99}", "--json", "b"] },
          { "argv": ["gh", "pr", "view", "{n:int 1..99}", "--json", "d"], "every": "10s", "scope": "granted" }] } }
        """#.utf8))
        try await grant(mod, in: project)
        let runner = try XCTUnwrap(ModExec.of(manager))
        var shows = false
        runner.runsOnItsOwn = { _ in shows }
        let d = ["gh", "pr", "view", "7", "--json", "d"]
        func quiet() async throws {
            try await Task.sleep(for: .milliseconds(300))  // lint: allow sleep-then-assert: nothing may come meanwhile
            XCTAssertTrue(heard.isEmpty, "\(heard)")
        }
        _ = manager.dispatch([exec(b)], context(mod, nil, event: HerdrClock.wakeEvent))
        var got = try await answer()
        XCTAssertEqual(got["error"], .string("a command runs from a press"), "no every, no press")
        // A press Coral didn't take is never a timer's.
        _ = manager.dispatch([exec(d, as: "k1")], context(mod, ModActivationGrant(.key)))
        got = try await answer()
        XCTAssertEqual(got["error"], .string("a command runs from a press"), "a key isn't a press, and isn't a timer")
        // Hidden: it waits for the mod to show.
        _ = manager.dispatch([exec(d, as: "t1")], context(mod, nil, event: HerdrClock.wakeEvent))
        try await quiet()
        shows = true
        runner.pumpAll()
        got = try await answer()
        XCTAssertEqual(got["code"], .number(0), "\(got)")
        // Again at once: its turn is 10 s on.
        _ = manager.dispatch([exec(d, as: "t2")], context(mod, nil, event: "t1"))
        try await quiet()
        runner.now = { Date().addingTimeInterval(11) }
        runner.pumpAll()
        got = try await answer()
        XCTAssertEqual(got["code"], .number(0), "\(got)")
        // Hidden past its end: it fails, and never ran.
        shows = false
        _ = manager.dispatch([exec(d, as: "t3")], context(mod, nil, event: "t2"))
        try await quiet()
        runner.now = { Date().addingTimeInterval(11 + 10 + ModExec.chainSeconds + 1) }
        runner.pumpAll()
        got = try await answer()
        XCTAssertEqual(got["error"], .string("it waited too long, or the view changed"))
        XCTAssertFalse(broker.paused.contains("spaces"))
    }

    /// In the real runner: a press asks for the command, its answer goes on with what waited, and a failed one is caught.
    func testAPromiseSettlesInTheRunner() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let client = PartsRunnerClient()
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { exec } from "herdr";
        export default class Probe extends View {
          init() { this.said = "start"; }
          async go() {
            try {
              const one = await exec("git", ["status"], { cwd: "/p", on: null });
              this.said = one.stdout;
              await exec("sh", ["-c", "x"]);
            } catch (e) { this.said += " " + e.message; }
          }
          render() { return div().id("go").on_click(() => this.go()).child(this.said); }
        }
        """#
        let reply = await client.load(part: "herdr-exec", entry: "herdr-exec/view.js", files: ["herdr-exec/view.js": HerdrMod.entry, "herdr-exec/main.js": main])
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        await client.setPacing(.zero)
        func draw() async throws -> PartNode {
            guard case .tree(let tree, _, _) = await client.render(part: "herdr-exec", data: "{}") else { throw CancellationError() }
            return tree
        }
        let before = try await draw()
        let press = try XCTUnwrap(before["onPress"]?.string)
        func ask(_ event: String, _ payload: String = "null") async throws -> ModEffect? {
            let reply = await client.event(part: "herdr-exec", .named(event), payload: payload, data: "{}")
            XCTAssertEqual(reply.status, .ok, reply.error ?? "")
            return try ModEffect.read(reply.effects).get().first
        }
        let asked = try await ask(press)
        let first = try XCTUnwrap(asked)
        XCTAssertNil(ModEffectShape.problem(first), "what the runner writes is what the app reads")
        XCTAssertEqual(first.args["argv"], .array([.string("git"), .string("status")]))
        XCTAssertEqual(first.args["options"], .object(["cwd": .string("/p"), "on": .null]))
        let name = try XCTUnwrap(first.args["onResult"]?.string)
        let none = try await ask(String(name.dropLast()) + "zz", #"{"code":0,"stdout":"forged"}"#)
        XCTAssertNil(none, "an answer to nothing settles nothing")
        let next = try await ask(name, #"{"ok":true,"code":0,"stdout":"clean","stderr":"","truncated":false}"#)
        let second = try XCTUnwrap(next)
        XCTAssertEqual(second.args["argv"], .array([.string("sh"), .string("-c"), .string("x")]))
        _ = try await ask(XCTUnwrap(second.args["onResult"]?.string), #"{"ok":false,"error":"not in what you allowed"}"#)
        let drawn = try await draw()
        XCTAssertEqual(drawn.children.first?["text"]?.string, "clean sh: not in what you allowed")
        // The runner is shared by the whole run: a suite that fills every place fails on one left behind.
        await client.unload(part: "herdr-exec")
    }
}
