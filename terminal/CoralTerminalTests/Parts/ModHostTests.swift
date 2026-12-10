import CoralKit
import CoralParts
import GRDB
import XCTest
@testable import CoralTerminal

/// Lane 0 · Seams (docs/39 sections 1 and 10.2): `coral/host` and `localStorage` in the real sandboxed runner, the acts
/// they queue coming back with an event's reply, and the manager's dispatcher that hands each act to its lane's
/// handler. No lane is in yet, so every act is refused and logged; a test handler stands in for a lane where a rule
/// needs one. Every test has its own temp folder; nothing reads the person's own.
@MainActor
final class ModHostTests: XCTestCase {
    private var root: URL!
    private var folder: ConfigFolder!
    private var manager: PartsManager!
    private let client = PartsRunnerClient()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ModHost-\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try folder.prepare()
        manager = PartsManager(folder: folder, client: PartsRunnerClient())
        await manager.client.setPacing(.zero)
        await client.setPacing(.zero)
    }

    override func tearDown() async throws {
        manager.stop()
        for id in manager.parts.keys { await manager.client.unload(part: id) }
        try? FileManager.default.removeItem(at: root)
    }

    private func needsRunner() throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    // MARK: In the runner

    private func load(_ id: String, _ source: String) async throws {
        let reply = await client.load(part: id, entry: "\(id)/view.js", files: ["\(id)/view.js": source])
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
    }

    private func drawn(_ id: String, _ data: String = "{}") async -> String? {
        if case .tree(let tree, _, _) = await client.render(part: id, data: data) { return tree["text"]?.string }
        return nil
    }

    private static let acts = """
    import { text } from "coral/primitives";
    import * as host from "coral/host";
    export const state = { seen: null };
    export function onEvent(name, payload, state, data) {
      if (name === "all") {
        host.run("tab.focus", { tab: "t1" }, { onResult: "focused" });
        localStorage.setItem("a", 1);
        const kept = localStorage.getItem("a");
        localStorage.removeItem("old");
        host.setShared("sel", { n: 2 });
        host.publish("pr.selected", 412);
        host.readFile("README.md", { onResult: "read" });
        host.writeFile("notes.md", "hi", { expected: null });
        const id = host.watchFolder("src/", { onChange: "changed" });
        host.unwatch(id);
        host.pickFolder({ onResult: "picked" });
        host.copy("words");
        const note = host.notify({ title: "CI failed", body: 2, level: "error", timeout: 4000, action: { name: "tab.focus" } });
        host.playSound("done");
        host.setBadge(3);
        host.setWindowTitle(null);
        host.fetch("https://api.example.com/x", { headers: { Accept: "application/json", N: 2 }, onResult: "got" });
        host.listSessions({ onResult: "listed" });
        host.readSession("6f1c0a52-3b7e-4d55-9c3e-0d6b1e2a7f10", { limit: 20, onResult: "read" });
        host.searchSessions("flaky test", { limit: "x", onResult: "found" });
        host.ask("Name it", { system: 3, onResult: "named" });
        if (note !== "n1") throw new Error("notify's id");
        return { seen: [kept, localStorage.getItem("old"), localStorage.keys().join(","), id, host.shared("k"), data.project?.name ?? null] };
      }
      if (name === "throw") { localStorage.setItem("a", "1"); throw new Error("no"); }
      if (name === "many") { for (let i = 0; i < 65; i++) localStorage.setItem("k" + i, "v"); }
      if (name === "odd") { return { seen: [typeof globalThis.__coral_effect, typeof globalThis.__coral_read] }; }
    }
    export function view({ state, draw, stored }) {
      if (draw === "set") localStorage.setItem("x", "1");
      if (draw === "run") host.run("tab.focus");
      return text(JSON.stringify([state.seen, localStorage.getItem("x"), stored ?? null]));
    }
    """

    /// Every act `coral/host` and `localStorage` have comes back in order with the event's reply, as `{ kind, args }`;
    /// a kept value reads back in the same call; `onEvent` gets the copy's data as its fourth argument.
    func testAnEventsActsComeBackInOrder() async throws {
        try needsRunner()
        try await load("acts", Self.acts)
        let data = #"{"project":{"name":"core-api"},"stored":{"old":"gone","b":"2"},"shared":{"k":"v"}}"#
        let reply = await client.event(part: "acts", .named("all"), data: data)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let effects = try ModEffect.read(reply.effects).get()
        XCTAssertEqual(effects.map(\.kind), ["run", "store.set", "store.remove", "shared.set", "channel.publish", "file.read", "file.write",
                                             "file.watch", "file.unwatch", "folder.pick", "copy", "notify", "sound", "badge", "title", "net.fetch",
                                             "sessions.list", "sessions.messages", "sessions.search", "ai.ask"])
        // K8: a limit that isn't a number goes as null; every value is what the app's shapes read.
        XCTAssertEqual(effects[17].args, ["session": .string("6f1c0a52-3b7e-4d55-9c3e-0d6b1e2a7f10"), "before": .null, "limit": .number(20),
                                          "onResult": .string("read")])
        XCTAssertEqual(effects[18].args, ["text": .string("flaky test"), "limit": .null, "onResult": .string("found")])
        // K14: the system text goes as text, parse as "text" when left out.
        XCTAssertEqual(effects[19].args, ["prompt": .string("Name it"), "system": .string("3"), "parse": .string("text"), "onResult": .string("named")])
        for effect in effects.suffix(4) { XCTAssertNil(ModEffectShape.problem(effect), effect.kind) }
        XCTAssertEqual(effects[15].args, ["url": .string("https://api.example.com/x"), "method": .string("GET"),
                                            "headers": .object(["Accept": .string("application/json"), "N": .string("2")]), "body": .null,
                                            "parse": .string("text"), "onResult": .string("got")], "K11: headers as text, GET and text when left out")
        // A herdr mod's exec is queued by herdr's module, not coral/host's (HerdrExecTests).
        XCTAssertEqual(Set(effects.map(\.kind)), Set(HostActs.kinds.keys).subtracting(["herdr.exec"]), "the runner's module and the app's list are one list")
        XCTAssertEqual(effects[0].args, ["name": .string("tab.focus"), "args": .object(["tab": .string("t1")]), "onResult": .string("focused")])
        XCTAssertEqual(effects[1].args, ["key": .string("a"), "value": .string("1")], "a value is a string, as the browser's")
        XCTAssertEqual(effects[2].args, ["key": .string("old")])
        XCTAssertEqual(effects[7].args["id"], .string("w1"))
        XCTAssertEqual(effects[8].args["id"], .string("w1"))
        XCTAssertEqual(effects[11].args, ["id": .string("n1"), "title": .string("CI failed"), "body": .string("2"), "level": .string("error"),
                                          "timeout": .number(4000), "onClick": .null,
                                          "action": .object(["name": .string("tab.focus"), "args": .object([:])])])
        XCTAssertNil(ModEffectShape.problem(effects[11]), "what the runner writes is what the app reads")
        XCTAssertEqual(effects[12].args, ["name": .string("done")])
        XCTAssertEqual(effects[13].args, ["text": .string("3")])
        XCTAssertEqual(effects[14].args, ["text": .null])
        // What it read back: its own write, the removed key gone, the keys after both, the watch's id, shared, data.
        let seen = await drawn("acts")
        XCTAssertEqual(seen, #"[["1",null,"b,a","w1","v","core-api"],null,null]"#)
    }

    /// view() only draws: an act there throws "view only draws", and so does one at a module's top level.
    func testViewOnlyDraws() async throws {
        try needsRunner()
        try await load("draws", Self.acts)
        for draw in ["set", "run"] {
            let failed = await client.render(part: "draws", data: #"{"draw":"\#(draw)"}"#)
            guard case .failed(let reply, _) = failed else { return XCTFail("\(draw) drew") }
            XCTAssertTrue(reply.error?.contains("view only draws") == true, reply.error ?? "")
        }
        // Reading is drawing: `stored` is what Coral handed it.
        let read = await drawn("draws", #"{"stored":{"x":"kept"}}"#)
        XCTAssertEqual(read, #"[null,"kept",{"x":"kept"}]"#)
        let top = await client.load(part: "top", entry: "top/view.js", files: ["top/view.js": """
        import { text } from "coral/primitives";
        localStorage.setItem("x", "1");
        export const view = () => text("x");
        """])
        XCTAssertEqual(top.status, .exception)
        XCTAssertTrue(top.error?.contains("only inside onEvent") == true, top.error ?? "")
    }

    /// onEvent's fourth argument is what view() last drew with, kept by the runner; `coral/host`'s natives are a
    /// module of the engine's own; a promise job a failed call left behind never acts in the next call.
    func testAnEventGetsTheLastDrawsData() async throws {
        try needsRunner()
        try await load("last", """
        import { text } from "coral/primitives";
        import { effect } from "coral/host-native";
        export const state = { x: null };
        export function onEvent(name, payload, state, data) {
          if (name === "pend") { Promise.resolve().then(() => localStorage.setItem("leak", "1")); throw new Error("no"); }
          if (name === "direct") { effect("copy", { text: "y" }); return state; }
          return { x: data.x ?? null };
        }
        export function view({ state }) { return text(JSON.stringify(state.x)); }
        """)
        _ = await drawn("last", #"{"x":7}"#)
        let reply = await client.event(part: "last", .named("read"))
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let seen = await drawn("last", #"{"x":8}"#)
        XCTAssertEqual(seen, "7", "the data the last draw was made with, not this one's")
        let direct = await client.event(part: "last", .named("direct"))
        XCTAssertEqual(try ModEffect.read(direct.effects).get().map(\.kind), ["copy"])
        let pend = await client.event(part: "last", .named("pend"))
        XCTAssertEqual(pend.status, .exception)
        let after = await client.event(part: "last", .named("read"))
        XCTAssertEqual(after.status, .ok)
        XCTAssertNil(after.effects, "the job it left never wrote in this call")
    }

    /// An event that threw did nothing: its acts are dropped with it. More than 64 in one event throw. The natives
    /// coral/host is made of are gone from the global object once the mod loaded.
    func testAFailedEventQueuesNothing() async throws {
        try needsRunner()
        try await load("fails", Self.acts)
        let thrown = await client.event(part: "fails", .named("throw"))
        XCTAssertEqual(thrown.status, .exception)
        XCTAssertNil(thrown.effects)
        let many = await client.event(part: "fails", .named("many"))
        XCTAssertNotEqual(many.status, .ok)
        XCTAssertNil(many.effects)
        XCTAssertTrue(many.error?.contains("at most 64") == true, many.error ?? "")
        let odd = await client.event(part: "fails", .named("odd"))
        XCTAssertEqual(odd.status, .ok)
        XCTAssertNil(odd.effects)
        let seen = await drawn("fails")
        XCTAssertEqual(seen, #"[["undefined","undefined"],null,null]"#)
        // No data sent: `{}`, so a mod that reads it never meets null.
        let plain = await client.event(part: "fails", .named("all"))
        XCTAssertEqual(plain.status, .ok, plain.error ?? "")
    }

    // MARK: The dispatcher

    private func manifest(_ id: String = "seams") throws -> PartManifest {
        try PartManifest.read(Data(#"{ "id": "\#(id)", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
    }

    private func context(_ activation: ModActivationGrant?, stale: Bool = false, event: String = "go") throws -> ModEffectContext {
        ModEffectContext(mod: "seams", copy: "seams", event: event, activation: activation, project: "p1", window: nil,
                         manifest: try manifest(), stale: stale, answer: { _, _ in false })
    }

    private func context(_ kind: ModActivation?, stale: Bool = false, event: String = "go") throws -> ModEffectContext {
        try context(kind.map(ModActivationGrant.init), stale: stale, event: event)
    }

    private func log(_ id: String = "seams") -> String { PartFiles.logText(for: id, in: folder) ?? "" }

    private func makeFolder(_ id: String = "seams") throws {
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("mods/\(id)"), withIntermediateDirectories: true)
    }

    /// One act of each kind, with the values the runner's module writes.
    private static let samples: [ModEffect] = [
        ModEffect(kind: "run", args: ["name": .string("tab.focus"), "args": .object([:]), "onResult": .null]),
        ModEffect(kind: "copy", args: ["text": .string("x")]),
        ModEffect(kind: "folder.pick", args: ["prompt": .null, "onResult": .string("picked")]),
        ModEffect(kind: "store.set", args: ["key": .string("a"), "value": .string("1")]),
        ModEffect(kind: "store.remove", args: ["key": .string("a")]),
        ModEffect(kind: "shared.set", args: ["key": .string("a"), "value": .number(1)]),
        ModEffect(kind: "channel.publish", args: ["channel": .string("pr.selected"), "value": .null]),
        ModEffect(kind: "file.read", args: ["path": .string("a.md"), "in": .string("project"), "parse": .string("text"), "onResult": .string("r")]),
        ModEffect(kind: "file.write", args: ["path": .string("a.md"), "text": .string("x"), "in": .string("project"), "expected": .null, "onResult": .null]),
        ModEffect(kind: "file.watch", args: ["id": .string("w1"), "path": .string("src/"), "in": .string("project"), "onChange": .string("c")]),
        ModEffect(kind: "file.unwatch", args: ["id": .string("w1")]),
        ModEffect(kind: "notify", args: ["id": .string("n1"), "title": .string("t"), "body": .null, "level": .null, "timeout": .null,
                                         "onClick": .null, "action": .null]),
        ModEffect(kind: "sound", args: ["name": .string("done")]),
        ModEffect(kind: "badge", args: ["text": .string("3")]),
        ModEffect(kind: "title", args: ["text": .null]),
        ModEffect(kind: "net.fetch", args: ["url": .string("https://api.example.com/"), "method": .string("GET"), "headers": .object([:]),
                                            "body": .null, "parse": .string("text"), "onResult": .null]),
        ModEffect(kind: "sessions.list", args: ["limit": .null, "onResult": .null]),
        ModEffect(kind: "sessions.messages", args: ["session": .string("s"), "before": .null, "limit": .null, "onResult": .null]),
        ModEffect(kind: "sessions.search", args: ["text": .string("x"), "limit": .null, "onResult": .null]),
        ModEffect(kind: "ai.ask", args: ["prompt": .string("x"), "system": .null, "parse": .string("text"), "onResult": .null]),
        ModEffect(kind: "herdr.exec", args: ["argv": .array([.string("git")]), "options": .object([:]), "onResult": .string("r1:1")]),
    ]

    /// K9's kinds, tested in ModNoticesTests.
    private static let notices: Set<String> = ["notify", "sound", "badge", "title"]

    /// The kinds of the lanes that landed.
    private static let landed: Set<String> = ["store.set", "store.remove", "shared.set", "channel.publish",
                                              "file.read", "file.write", "file.watch", "file.unwatch", "folder.pick", "net.fetch",
                                              "sessions.list", "sessions.messages", "sessions.search", "ai.ask", "herdr.exec"]

    /// Until its lane lands, every act is refused and said in the mod's `.log`; one Coral doesn't have is refused too.
    /// Lane B's (`run`, `copy`) are served: a copy in no window does neither.
    func testEveryActIsRefusedUntilItsLaneLands() throws {
        try makeFolder()
        XCTAssertEqual(Set(Self.samples.map(\.kind)), Set(HostActs.kinds.keys))
        // The kinds whose lane is in have their own tests: Lane C · K4 (ModStateTests), Lane B · K3 (ModWindowActionsTests),
        // where a copy in no window runs and copies nothing.
        let waiting = Self.samples.filter { !Self.landed.contains($0.kind) && !Self.notices.contains($0.kind) && $0.kind != "run" && $0.kind != "copy" }
        let effects = waiting + [ModEffect(kind: "net.connect", args: [:])]
        let outcomes = manager.dispatch(effects, try context(.press))
        XCTAssertEqual(outcomes, waiting.map { _ in .refused("not in this build yet") } + [.refused("not something coral/host does")])
        for effect in waiting { XCTAssertTrue(log().contains("\(effect.kind) was not done: not in this build yet"), effect.kind) }
        XCTAssertEqual(manager.dispatch([Self.samples[0]], try context(.press)), [.refused("the view is in no window now")])
        XCTAssertTrue(log().contains("net.connect was not done: not something coral/host does"))
    }

    /// Which activations may do what (docs/39 section 1.2): one table. What opens, switches or moves focus needs a press,
    /// a menu item, a command or a pointer down; a key, a field's Return and a pointer's up may do the rest; nothing is
    /// done from no activation; a project's file write needs one, the mod's own data folder doesn't.
    func testWhichActivationsMayDoWhat() throws {
        try makeFolder()
        for kind in HostActs.kinds.keys { manager.handle(kind) { _, _ in .done } }
        func run(_ name: String) -> ModEffect { ModEffect(kind: "run", args: ["name": .string(name), "args": .object([:])]) }
        let write = { (place: String) in ModEffect(kind: "file.write", args: ["path": .string("a"), "text": .string("x"), "in": .string(place)]) }
        let table: [(ModEffect, Set<ModActivation>?)] = [
            (run("tab.focus"), [.press, .menu, .command, .pointerDown]),
            (run("project.switch"), [.press, .menu, .command, .pointerDown]),
            (run("agent.new"), [.press, .menu, .command, .pointerDown]),
            (run("split.new"), [.press, .menu, .command, .pointerDown]),
            (run("url.open"), [.press, .menu, .command, .pointerDown]),
            (run("not.an.action"), [.press, .menu, .command, .pointerDown]),
            (run("layout.show"), Set(ModActivation.allCases)),
            (run("tab.pin"), Set(ModActivation.allCases)),
            (ModEffect(kind: "folder.pick", args: [:]), [.press, .menu, .command, .pointerDown]),
            // A notice's click (K9) reaches neither the clipboard nor a project's files.
            (ModEffect(kind: "copy", args: ["text": .string("x")]), Set(ModActivation.allCases).subtracting([.notice])),
            (write("project"), Set(ModActivation.allCases).subtracting([.notice])),
            (write("data"), nil),
            (ModEffect(kind: "store.set", args: ["key": .string("a"), "value": .string("1")]), nil),
            // K14: an ask is a read, on any event; its counts and caps hold it.
            (ModEffect(kind: "ai.ask", args: ["prompt": .string("x"), "parse": .string("text")]), nil),
        ]
        for (effect, allowed) in table {
            XCTAssertEqual(ModActivationRules.allowed(effect), allowed, "\(effect)")
            for kind in ModActivation.allCases {
                let done = manager.dispatch([effect], try context(kind)) == [.done]
                XCTAssertEqual(done, allowed?.contains(kind) ?? true, "\(effect.kind) \(effect.args["name"]?.string ?? "") from \(kind)")
            }
            XCTAssertEqual(manager.dispatch([effect], try context(nil as ModActivation?)) == [.done], allowed == nil, "\(effect.kind) from nothing")
        }
        // Every action is in the table: an exhaustive switch.
        for name in CoralAction.Name.allCases { _ = name.opensOrMoves }
        XCTAssertTrue(log().contains("only a press, a menu item, a command or a pointer down may do it, not a key"))
        XCTAssertTrue(log().contains("only a press, a menu item, a key or a command may do it, and go is none"))
    }

    /// One activation does at most 8 runs, 1 copy, 1 url.open and 1 folder pick, whatever the events; a pointer down
    /// and its up are one gesture. A tree drawn for another project counts for nothing. A refusal stops the rest of
    /// its kind in the event.
    func testAnActivationIsSpentOnce() throws {
        try makeFolder()
        for kind in HostActs.kinds.keys { manager.handle(kind) { _, _ in .done } }
        let focus = ModEffect(kind: "run", args: ["name": .string("tab.focus"), "args": .object([:])])
        let press = ModActivationGrant(.press)
        XCTAssertEqual(manager.dispatch(Array(repeating: focus, count: 6), try context(press)), Array(repeating: .done, count: 6))
        // The same press, a second event: two more, then none.
        XCTAssertEqual(manager.dispatch(Array(repeating: focus, count: 3), try context(press)),
                       [.done, .done, .refused("one press does at most 8 run")])
        let copy = ModEffect(kind: "copy", args: ["text": .string("x")])
        XCTAssertEqual(manager.dispatch([copy, copy], try context(.press)), [.done, .refused("one press does at most 1 copy")])
        let link = ModEffect(kind: "run", args: ["name": .string("url.open"), "args": .object(["url": .string("https://a.example")])])
        XCTAssertEqual(manager.dispatch([link, link], try context(.press)), [.done, .refused("one press does at most 1 url.open")])
        // A pointer down and its up share one budget.
        let down = ModActivationGrant(.pointerDown)
        XCTAssertEqual(manager.dispatch([copy], try context(down)), [.done])
        XCTAssertEqual(manager.dispatch([copy], try context(ModActivationGrant(.pointerUp, sharing: down))), [.refused("one press does at most 1 copy")])
        XCTAssertEqual(manager.dispatch([copy], try context(.press, stale: true)),
                       [.refused("what was pressed was drawn for another project or window; it draws again for this one")])
        manager.handle("run") { effect, _ in effect.args["name"] == .string("tab.pin") ? .refused("no") : .done }
        let runs = ["tab.next", "tab.pin", "tab.next"].map { ModEffect(kind: "run", args: ["name": .string($0), "args": .object([:])]) }
        XCTAssertEqual(manager.dispatch(runs, try context(.press)), [.done, .refused("no"), .refused("an earlier one in the same event was refused")])
    }

    /// Each act's values are its kind's, of their types, and nothing else; refusals are written once per copy, kind
    /// and reason every 10 s, so a mod refused on every tick never fills its log.
    func testActsAreCheckedAndRefusalsWrittenOnce() throws {
        try makeFolder()
        manager.handle("store.set") { _, _ in .done }
        for bad: [String: JSONValue] in [[:], ["key": .number(1), "value": .string("x")], ["key": .string("a"), "value": .string("x"), "more": .null]] {
            XCTAssertNotEqual(manager.dispatch([ModEffect(kind: "store.set", args: bad)], try context(.press)), [.done], "\(bad)")
        }
        XCTAssertNotNil(ModEffectShape.problem(ModEffect(kind: "run", args: ["name": .string(String(repeating: "a", count: 65)), "args": .object([:])])))
        XCTAssertNotNil(ModEffectShape.problem(ModEffect(kind: "file.watch", args: ["id": .string(""), "path": .string("a"), "in": .string("project")])))
        // A watch is known by its copy and its id.
        let watch = ModEffect(kind: "file.watch", args: ["id": .string("w1"), "path": .string("a"), "in": .string("project")])
        XCTAssertEqual(ModEffectShape.watchKey(watch, in: try context(.press)), "seams\u{0}w1")
        let before = log().components(separatedBy: "\n").count
        for _ in 0..<50 { manager.dispatch([ModEffect(kind: "copy", args: ["text": .string("x")])], try context(nil as ModActivation?, event: "tick")) }
        XCTAssertEqual(log().components(separatedBy: "\n").count, before + 1, "one line for fifty")
    }

    /// The runner's reply is read strictly: not a list, more than 64, or an act that isn't `{ kind, args }` is dropped
    /// whole.
    func testARepliesActsAreReadStrictly() {
        XCTAssertEqual(try ModEffect.read(nil).get(), [])
        XCTAssertEqual(try ModEffect.read(#"[{"kind":"copy","args":{"text":"x"}}]"#).get(), [ModEffect(kind: "copy", args: ["text": .string("x")])])
        for bad in [#"{"kind":"copy"}"#, #"[{"kind":"copy","args":"x"}]"#, #"[{"args":{}}]"#, "not json",
                    "[" + Array(repeating: #"{"kind":"copy","args":{}}"#, count: 65).joined(separator: ",") + "]"] {
            if case .success = ModEffect.read(bad) { XCTFail(bad) }
        }
    }

    // MARK: Through the manager and the runner

    private func write(_ id: String, view: String, manifest extra: String = "") throws {
        let part = folder.url.appendingPathComponent("mods/\(id)")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "\#(id)", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1\#(extra) }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try view.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
    }

    private func scan() async {
        manager.scan()
        await manager.settle()
        await manager.idle()
    }

    private func until(timeout: Duration = .seconds(5), _ holds: @MainActor () -> Bool, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + timeout
        while !holds() {
            guard ContinuousClock.now < deadline else {
                XCTFail("did not hold within \(timeout)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
            await manager.idle()
        }
    }

    private static let presser = """
    import { stack, text, button, input } from "coral/primitives";
    import { run } from "coral/host";
    export const every = "1s";
    export function onEvent(name, payload, state, data) {
      run(name === "key" ? "layout.show" : "tab.focus", { tab: name }, { onResult: "focused" });
      return { project: data.project?.name ?? null, extra: data.workspace ?? null, here: data.here ?? null };
    }
    export function view({ state, workspace }) {
      return stack({}, text(JSON.stringify(state ?? null)), text(JSON.stringify(workspace ?? null)),
        stack({ key: "pad", pointer: true }));
    }
    """

    /// Which events are a person's (docs/39 section 1.2), end to end: what the view declared (a press, a key) and a
    /// pointer down are; an event no view declared (a keystroke's onChange, a wheel step, a sheet's answer), a pointer
    /// move and Coral's own tick are not. A pointer's up may not move focus. A press on a surface of another window
    /// than the copy's counts for nothing. onEvent gets what view() last drew with.
    func testOnlyAPersonsEventsMayRunWindowActions() async throws {
        try needsRunner()
        try write("presser", view: Self.presser)
        var seen: [(event: String, kind: ModActivation?)] = []
        manager.handle("run") { _, context in
            seen.append((context.event, context.activation?.kind))
            return .done
        }
        await scan()
        manager.setData(.object(["project": .object(["name": .string("core-api")])]), for: "presser", project: "p1")
        manager.appeared("presser", window: AnyHashable("w1"))
        await manager.idle()
        XCTAssertEqual(manager.window(ofCopy: "presser"), AnyHashable("w1"))
        seen = []
        manager.receive(.event("press", payload: .null), from: "presser", window: AnyHashable("w1"), activation: .press)
        manager.receive(.event("typing", payload: .null), from: "presser")
        manager.receive(.event("elsewhere", payload: .null), from: "presser", window: AnyHashable("w2"), activation: .press)
        manager.receive(.event("project", payload: .null), from: "presser", surface: "p2", activation: .press)
        manager.receive(.pointer(node: "pad", kind: .move, x: 0.1, y: 0.1), from: "presser")
        manager.receive(.pointer(node: "pad", kind: .down, x: 0.1, y: 0.1), from: "presser")
        manager.receive(.pointer(node: "pad", kind: .up, x: 0.1, y: 0.1), from: "presser")
        await manager.idle()
        manager.receive(.focus(true), from: "presser")
        manager.receive(.key("j", modifiers: []), from: "presser", activation: .key)
        await manager.idle()
        XCTAssertEqual(seen.map(\.event), ["press", "pointer", "key"], "typing, another window, another project, the move and the up were refused")
        XCTAssertEqual(seen.map(\.kind), [.press, .pointerDown, .key])
        let text = PartFiles.logText(for: "presser", in: folder) ?? ""
        XCTAssertTrue(text.contains("and typing is none"))
        XCTAssertTrue(text.contains("drawn for another project or window"))
        XCTAssertTrue(text.contains("not a pointerUp"))
        // The tick runs while it shows, and is never a person's.
        try await until { (PartFiles.logText(for: "presser", in: self.folder) ?? "").contains("and tick is none") }
        XCTAssertFalse(seen.contains { $0.event == "tick" })
        // onEvent's fourth argument is what view() last drew with.
        XCTAssertTrue(manager.parts["presser"]?.tree?.children.first?["text"]?.string?.contains(#""project":"core-api""#) == true)
        // A mod command (K5) reaches the copies on screen as a person's.
        seen = []
        manager.sendCommand("immersive", of: "presser")
        await manager.idle()
        XCTAssertEqual(seen.map(\.event), ["command"])
        XCTAssertEqual(seen.map(\.kind), [.command])
        // A window the copy no longer shows in hands it to none.
        manager.disappeared("presser", window: AnyHashable("w1"))
        XCTAssertNil(manager.window(ofCopy: "presser"))
    }

    /// A provider fills only Coral's provided keys (Lane C's own fills `stored`, `{}` here) and the copy's own subscribe entries, never what the surface hands a
    /// view; a change it reports draws the copies whose data changed.
    func testAProviderFillsOnlyItsKeys() async throws {
        try needsRunner()
        try write("shown", view: """
        import { stack, text } from "coral/primitives";
        export const data = { ws: { subscribe: "workspace" } };
        export function view({ project, workspace, ws, size, stored }) {
          return text(JSON.stringify([project?.name ?? null, workspace ?? null, ws ?? null, size ?? null, stored ?? null]));
        }
        """, manifest: #", "powers": { "reads": ["workspace"] }"#)
        var version = 1
        manager.provide(ModDataProvider(version: { _ in version }, values: { _ in
            ["project": .string("forged"), "workspace": .number(Double(version)), "ws": .string("mine"), "size": .object(["width": .number(300)]),
             "props": .string("forged"), "elsewhere": .bool(true)]
        }))
        await scan()
        manager.setData(.object(["project": .object(["name": .string("core-api")])]), for: "shown", project: "p1")
        manager.appeared("shown")
        await manager.idle()
        func shown() -> String? { manager.parts["shown"]?.tree?["text"]?.string }
        XCTAssertEqual(shown(), #"["core-api",1,"mine",{"width":300},{}]"#)
        XCTAssertNil(manager.parts["shown"]?.problem)
        version = 2
        manager.providedDataChanged()
        await manager.idle()
        XCTAssertEqual(shown(), #"["core-api",2,"mine",{"width":300},{}]"#)
        // Projects and tabs only for a copy that subscribed and declared them; focus and app only when subscribed.
        let manifest = try PartManifest.read(Data(#"{ "id": "m", "name": "M", "kind": "mod", "version": "1.0.0", "api": 1 }"#.utf8))
        func copy(_ read: ModData.Read, reads: [String] = []) -> ModCopy {
            var manifest = manifest
            manifest.powers.reads = reads
            return ModCopy(name: "m", mod: "m", block: nil, project: nil, window: nil, read: read, manifest: manifest)
        }
        XCTAssertEqual(PartsManager.providable(copy(ModData.Read())), ["size", "here", "stored", "shared", "channels"])
        XCTAssertEqual(PartsManager.providable(copy(ModData.Read(subscribes: ["ws": "workspace"]))), ["size", "here", "stored", "shared", "channels"])
        XCTAssertTrue(PartsManager.providable(copy(ModData.Read(subscribes: ["ws": "workspace"]), reads: ["workspace"])).isSuperset(of: ["ws", "workspace"]))
        XCTAssertTrue(PartsManager.providable(copy(ModData.Read(subscribes: ["f": "focus"]))).isSuperset(of: ["f", "focus"]))
        XCTAssertFalse(PartsManager.providable(copy(ModData.Read(subscribes: ["agents": "agents"]))).contains("agents"))
    }

    /// The window that holds each copy (docs/39 section 1.3): a block's is the window whose layout holds it; when that
    /// window lets it go, another that still holds it takes it.
    func testEachCopyKnowsItsWindow() {
        let place = PartPlace(id: "board", block: "side")
        manager.holdBlocks([place: nil], for: AnyHashable("w1"))
        XCTAssertEqual(manager.window(ofCopy: place.name), AnyHashable("w1"))
        manager.holdBlocks([place: nil], for: AnyHashable("w2"))
        XCTAssertEqual(manager.window(ofCopy: place.name), AnyHashable("w2"), "the window that said so last")
        manager.holdBlocks([:], for: AnyHashable("w2"))
        XCTAssertEqual(manager.window(ofCopy: place.name), AnyHashable("w1"))
        manager.holdBlocks([:], for: AnyHashable("w1"))
        XCTAssertNil(manager.window(ofCopy: place.name))
    }

    // MARK: The card (docs/39 sections 2.3, 3.4, 6.3, 7.2; the user's answers of 2026-11-14)

    private func rows(_ powers: String) throws -> [ModConsentRow] {
        let mod = try PartManifest.read(Data(#"{ "id": "seams", "name": "Seams", "kind": "mod", "version": "1.0.0", "api": 1, "powers": \#(powers) }"#.utf8))
        return ModConsentText.rows(mod, programs: ["gh": "/opt/homebrew/bin/gh"])
    }

    func testTheCardsNewRows() throws {
        let gh = #"{ "argv": ["gh", "pr", "list"] }"#
        // Projects and tabs: a quiet line, even with a way out.
        let workspace = try rows(#"{ "runs": [\#(gh)], "reads": ["workspace"] }"#).last
        XCTAssertEqual(workspace?.text, "Sees your projects and tabs")
        XCTAssertNil(workspace?.warning)
        // A project's terminals: amber in its own words, with or without a way out.
        for powers in [#"{ "reads": ["screens"] }"#, #"{ "runs": [\#(gh)], "reads": ["screens"] }"#] {
            let screens = try rows(powers).last
            XCTAssertEqual(screens?.text, "Read this project's terminals")
            XCTAssertEqual(screens?.warning, "Can see anything shown there, including secrets, keep it and send it out")
        }
        // Links: a power of its own, amber when the mod also reads what a link could carry.
        XCTAssertEqual(try rows(#"{ "opens": ["links"] }"#).map(\.text), ["Open links in your browser"])
        XCTAssertNil(try rows(#"{ "opens": ["links"], "reads": ["workspace"] }"#).last?.warning)
        for read in ["screens", "transcripts", "files", "files:docs/**", "git", "servers"] {
            XCTAssertEqual(try rows(#"{ "opens": ["links"], "reads": ["\#(read)"] }"#).last?.warning, ModConsentText.sendsOut, read)
        }
        // A link reaches any site: the card never says it can't use the internet.
        let links = try PartManifest.read(Data(#"{ "id": "l", "name": "L", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "opens": ["links"] } }"#.utf8))
        XCTAssertFalse(ModConsentText.cannot(links.powers).contains("Use the internet"))
        // Files: the glob as written; a read is amber with a way out (a link is one), a write always.
        let files = try rows(#"{ "opens": ["links"], "reads": ["files:docs/**"], "writes": ["files:notes/**"] }"#)
        XCTAssertEqual(files.map(\.text), ["Read this project's files: docs/**", "Change this project's files: notes/**", "Open links in your browser"])
        XCTAssertEqual(files.map(\.warning), [ModConsentText.sendsOut, ModConsentText.changesWhatRuns, ModConsentText.sendsOut])
        XCTAssertNil(try rows(#"{ "reads": ["files"] }"#).first?.warning)
        // Each row is one consent key.
        let all = try PartManifest.read(Data(#"{ "id": "a", "name": "A", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "opens": ["links", "files"], "reads": ["workspace", "files:docs/**", "screens"], "writes": ["files:x/*"] } }"#.utf8))
        XCTAssertEqual(Set(ModConsentText.rows(all, programs: [:]).map(\.id)), ModGrant.powerKeys(of: all.powers, programs: [:]))
    }

    /// `cwd: "tab"` runs since Lane A2 (docs/39 section 2.4), only for a run that ends in the background; where it
    /// runs is `PartBrokerTests`' (a tab of the project, its folder or a worktree of the same repo).
    func testATabsFolderIsOnlyForARunThatEnds() throws {
        let mod = try PartManifest.read(Data(#"{ "id": "t", "name": "T", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "runs": [{ "argv": ["gh", "pr", "view"], "every": "60s", "cwd": "tab" }, { "argv": ["gh", "pr", "list"] }] } }"#.utf8))
        XCTAssertNil(PartBroker.cwdRefusal(mod.powers.runs[0]))
        XCTAssertNil(PartBroker.cwdRefusal(mod.powers.runs[1]))
        XCTAssertTrue(ModConsentText.detail(mod.powers.runs[0])?.contains("in each tab's folder or worktree") == true, "the card says where it runs")
        XCTAssertFalse(ModConsentText.detail(mod.powers.runs[1])?.contains("worktree") == true)
        var job = mod.powers.runs[0]
        job.mode = .job
        XCTAssertEqual(PartBroker.cwdRefusal(job), "a command in each tab's folder runs only once, in the background")
        job.cwd = "/tmp"
        XCTAssertEqual(PartBroker.cwdRefusal(job), "a command runs in the project's folder only")
    }

    /// What a mod kept and the folders picked for it go when the mod goes, and only then.
    func testARemovedModsKeptValuesGo() throws {
        let db = try TerminalDatabase.inMemory()
        try db.writer.write { db in
            for mod in ["gone", "kept"] {
                try db.execute(sql: "INSERT INTO mod_store (mod, copy, key, value, updated) VALUES (?, '_', 'a', '1', 0)", arguments: [mod])
                try db.execute(sql: "INSERT INTO mod_picked (mod, id, path, picked_at) VALUES (?, 'p1', '/tmp/x', 0)", arguments: [mod])
            }
        }
        db.revoke(mod: "gone", project: nil)
        XCTAssertEqual(try db.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM mod_store") }, 2, "taking a yes back keeps them")
        let broker = PartBroker(store: db)
        broker.forget("gone")
        XCTAssertEqual(try db.writer.read { try String.fetchAll($0, sql: "SELECT mod FROM mod_store") }, ["kept"])
        XCTAssertEqual(try db.writer.read { try String.fetchAll($0, sql: "SELECT mod FROM mod_picked") }, ["kept"])
    }

    /// Every action has a tier for views (an exhaustive switch); the way home and the person's own clicks are never a
    /// view's.
    func testEveryActionHasATierForViews() throws {
        for name in CoralAction.Name.allCases { _ = name.fromViews }
        for never: CoralAction.Name in [.clipboardWrite, .serverStop, .serverStart, .layoutReset, .recipeSave, .tabHandOff] {
            XCTAssertEqual(never.fromViews, .never, never.rawValue)
        }
        for confirm: CoralAction.Name in [.tabClose, .groupClose, .projectAdd] { XCTAssertEqual(confirm.fromViews, .confirm, confirm.rawValue) }
        for free: CoralAction.Name in [.tabFocus, .projectSwitch, .layoutShow, .agentNext, .yoursShow] { XCTAssertEqual(free.fromViews, .free, free.rawValue) }
        // Lane B runs a press's other actions here, in the copy's window: a copy in none runs nothing, and says so.
        try makeFolder()
        XCTAssertTrue(ModWindowActions.run(PartAction("tab.focus", args: ["tab": .string("t1")]), context: try context(.press)))
        XCTAssertTrue(log().contains("action tab.focus was not run: the view is in no window now"))
    }
}
