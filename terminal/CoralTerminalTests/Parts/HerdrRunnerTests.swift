import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P8.9 S1 (docs/36 §17.8): a herdr mod's own code runs in the real `coral-parts` service through the entry Coral
/// writes (`HerdrMod.entry`) and herdr's modules as Coral gives them. It draws as `box` nodes, keeps its class instance
/// between draws, and a press runs the author's own closure. What needs a power throws, said, until S5.
final class HerdrRunnerTests: XCTestCase {
    private let client = PartsRunnerClient()

    override func setUp() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
    }

    /// herdr's own shape: a class with `init` and `render`, chains from `gpui-base`, the theme from `herdr`.
    private static let counter = #"""
    import { View } from "gpui-kit";
    import { h_flex, v_flex } from "gpui-base";
    import { theme } from "herdr";
    import { label } from "./words.js";

    export default class Counter extends View {
      init(props, cx) { this.count = props.start ?? 0; }
      render(cx) {
        const t = theme();
        return v_flex().size_full().px(24).gap(4).items_center().justify_center()
          .child(h_flex().id("add").h(32).px(10).rounded(8).text_color(t.muted)
            .hover((s) => s.bg(t.hover).text_color(t.foreground))
            .on_click(() => { this.count += 1; })
            .child(label(this.count)))
          .when(this.count > 1, (el) => el.child("more than one"));
      }
    }
    """#

    /// What a test loaded through `load`: unloaded after it, since the runner is shared by the whole run and a suite
    /// that fills every place (`ServersPieceTests`) fails on one left behind.
    private var loadedIDs: [String] = []

    override func tearDown() async throws {
        for id in loadedIDs { await client.unload(part: id) }
        loadedIDs = []
    }

    private func load(_ id: String, _ main: String, more: [String: String] = [:]) async -> RunnerReply {
        loadedIDs.append(id)
        var files = ["\(id)/view.js": HerdrMod.entry, "\(id)/main.js": main]
        for (name, source) in more { files["\(id)/\(name)"] = source }
        return await client.load(part: id, entry: "\(id)/view.js", files: files)
    }

    private func tree(_ id: String, _ data: String) async throws -> PartNode {
        await client.setPacing(.zero)
        let drawn = await client.render(part: id, data: data)
        guard case .tree(let tree, _, _) = drawn else {
            XCTFail("\(id) did not draw: \(drawn)")
            throw CancellationError()
        }
        return tree
    }

    private func words(_ node: PartNode) -> [String] {
        (node.type == "text" ? [node["text"]?.string ?? ""] : []) + node.children.flatMap(words)
    }

    func testAHerdrModDrawsAsBoxesAndAPressRunsItsOwnClosure() async throws {
        let reply = await load("herdr-counter", Self.counter, more: ["words.js": #"export const label = (n) => "count " + n;"#])
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let data = #"{"theme":"dark","props":{"start":0}}"#
        var drawn = try await tree("herdr-counter", data)
        XCTAssertEqual(drawn.type, "box")
        XCTAssertEqual(drawn["style"]?["dir"], .string("column"))
        XCTAssertEqual(drawn["style"]?["items"], .string("center"))
        XCTAssertEqual(drawn["style"]?["justify"], .string("center"))
        XCTAssertEqual(drawn["style"]?["w"], .string("full"))
        XCTAssertEqual(drawn["style"]?["padding"], .array([.number(0), .number(24), .number(0), .number(24)]))
        let button = try XCTUnwrap(drawn.children.first)
        XCTAssertEqual(button.key, "add")
        XCTAssertEqual(button["style"]?["dir"], .string("row"))
        XCTAssertEqual(button["style"]?["radius"], .number(8))
        XCTAssertEqual(button["hover"]?["bg"], .string("#ffffff0d"), "the dark theme's hover, as herdr's theme() names it")
        XCTAssertEqual(button.children.first?["color"], .string("#8c8c94"), "the row's text color is its words'")
        let press = try XCTUnwrap(button["onPress"]?.string)
        XCTAssertEqual(words(drawn), ["count 0"])

        // The press runs the author's closure; the class instance keeps its count between draws.
        for _ in 0..<2 {
            let pressed = await client.event(part: "herdr-counter", .named(press), data: data)
            XCTAssertEqual(pressed.status, .ok, pressed.error ?? "")
            drawn = try await tree("herdr-counter", data)
        }
        XCTAssertEqual(words(drawn), ["count 2", "more than one"])
    }

    /// herdr's own sidebar footer reads `updates()` on every draw: Coral answers "nothing waiting" so it draws, instead
    /// of the whole view not loading.
    func testReadingUpdatesSaysNothingIsWaiting() async throws {
        let main = #"""
        import { View, div } from "gpui-kit";
        import { updates } from "herdr";
        export default class Footer extends View {
          render() { const u = updates(); return div().child(u.app.ready ? "ready" : "settings " + u.checking); }
        }
        """#
        let reply = await load("herdr-updates", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let drawn = try await tree("herdr-updates", #"{"theme":"dark"}"#)
        XCTAssertEqual(words(drawn), ["settings false"])
    }

    /// The code review's cases: herdr's last call wins, every style name the tree is read from can be called, absolute
    /// sides, the standard modules load, and a press names the draw it came from.
    func testHerdrsRulesAsTheReviewFoundThem() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div, h_flex } from "gpui-base";
        import { fileURLToPath } from "url";
        import { join, basename } from "node:path";
        import { platform } from "os";
        import { Buffer } from "buffer";
        export default class Rules extends View {
          init() { this.n = 0; this.flip = false; }
          render() {
            if (this.boom) { this.boom = false; throw new Error("boom"); }
            const every = div().text_xs().text_sm().text_base().text_lg().text_xl().text_2xl().text_3xl().font_thin().font_light()
              .font_normal().font_medium().font_semibold().font_bold().font_extrabold().font_black().rounded_none().rounded_xs()
              .rounded_sm().rounded_md().rounded_lg().rounded_xl().rounded_2xl().rounded_full().flex_row().justify_around()
              .overflow_x_hidden().overflow_y_hidden().text_ellipsis().font_weight(600).border_w(1).items_stretch();
            const rows = [h_flex().id("a").on_click(() => { this.n += 1; }).child("a"), h_flex().id("b").on_click(() => { this.boom = true; }).child("b")];
            const flip = div().id("flip").on_click(() => { this.flip = !this.flip; });
            return div().id("root").child(h_flex().id("start").items_start().pl(4).px(10).child(every))
              .child(div().id("badge").absolute().top_0().right_0())
              .child(join("/a", "b", "../c") + " " + basename("/x/y.js") + " " + platform() + " " + fileURLToPath("file:///t") + " "
                + Buffer.from("hi").toString("base64") + " " + this.n)
              .child(flip)
              .children(this.flip ? rows.reverse() : rows);
          }
        }
        """#
        let reply = await load("herdr-rules", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        var drawn = try await tree("herdr-rules", "{}")
        let start = try XCTUnwrap(drawn.children.first { $0.key == "start" })
        XCTAssertEqual(start["style"]?["items"], .string("start"), "the last call wins")
        XCTAssertEqual(start["style"]?["padding"], .array([.number(0), .number(10), .number(0), .number(10)]), ".pl(4).px(10) is 10")
        let badge = try XCTUnwrap(drawn.children.first { $0.key == "badge" })
        XCTAssertEqual(badge["style"]?["absolute"]?["top"], .number(0))
        XCTAssertEqual(badge["style"]?["absolute"]?["right"], .number(0))
        XCTAssertEqual(badge["style"]?["absolute"]?["left"], .null)
        XCTAssertEqual(words(drawn).first, "/a/c y.js darwin /t aGk= 0")

        // A press is named by its element's herdr id: after another draw, and after the rows swap places, a press on "a"
        // still runs a's own closure.
        let a = try XCTUnwrap(drawn.children.first { $0.key == "a" }?["onPress"]?.string)
        XCTAssertEqual(a, "h:/a")
        _ = try await tree("herdr-rules", "{}")
        _ = await client.event(part: "herdr-rules", .named(a), data: "{}")
        drawn = try await tree("herdr-rules", "{}")
        XCTAssertEqual(words(drawn).first?.hasSuffix(" 1"), true, "a press after a redraw runs the element pressed")
        let flip = try XCTUnwrap(drawn.children.first { $0.key == "flip" }?["onPress"]?.string)
        _ = await client.event(part: "herdr-rules", .named(flip), data: "{}")
        drawn = try await tree("herdr-rules", "{}")
        XCTAssertEqual(drawn.children.last?.key, "a", "the rows swapped")
        _ = await client.event(part: "herdr-rules", .named(a), data: "{}")
        drawn = try await tree("herdr-rules", "{}")
        XCTAssertEqual(words(drawn).first?.hasSuffix(" 2"), true, "and after the swap, still a's own")

        // A draw that throws: the runner starts the mod over (docs/36 §8.1), so the copy draws fresh, and a press that
        // comes before that draw runs nothing of the author's.
        let boom = try XCTUnwrap(drawn.children.first { $0.key == "b" }?["onPress"]?.string)
        _ = await client.event(part: "herdr-rules", .named(boom), data: "{}")
        await client.setPacing(.zero)
        if case .tree = await client.render(part: "herdr-rules", data: "{}") { XCTFail("it should throw once") }
        drawn = try await tree("herdr-rules", "{}")
        XCTAssertEqual(words(drawn).first?.hasSuffix(" 0"), true, "started over")
        _ = await client.event(part: "herdr-rules", .named(a), data: "{}")
        drawn = try await tree("herdr-rules", "{}")
        XCTAssertEqual(words(drawn).first?.hasSuffix(" 1"), true, "and its presses work again")
    }

    /// An event that comes before any draw runs none of the author's code: their `init` would take the event's press and
    /// act in it.
    func testAnEventBeforeADrawRunsNothingOfTheAuthors() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { run } from "herdr";
        let made = 0;
        export default class Early extends View {
          init() { made += 1; try { run("tab.new"); this.said = "ran"; } catch (e) { this.said = "refused"; } }
          render() { return div().id("a").on_click(() => {}).child(made + " " + this.said); }
        }
        """#
        let reply = await load("herdr-early", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let early = await client.event(part: "herdr-early", .named("h:/"), data: "{}")
        XCTAssertEqual(early.status, .ok, early.error ?? "")
        await client.setPacing(.zero)
        guard case .tree(let drawn, _, let log) = await client.render(part: "herdr-early", data: "{}") else { return XCTFail("it didn't draw") }
        // S3: herdr's run() never throws; while drawing it runs nothing and says so in the log.
        XCTAssertEqual(words(drawn), ["1 ran"], "made once, by the draw")
        XCTAssertTrue((log ?? "").contains(#"run("tab.new"): only from a press in Coral, not while drawing"#), log ?? "")
    }

    func testWhatNeedsAPowerIsRefusedAndSaid() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { exec } from "herdr";
        export default class Probe extends View {
          render() { exec("sh", ["-c", "ls"]); return div(); }
        }
        """#
        let reply = await load("herdr-probe", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        // While drawing nothing is asked for: the promise fails, and the mod draws.
        _ = try await tree("herdr-probe", "{}")
        let files = await load("herdr-files", main.replacingOccurrences(of: #"exec("sh", ["-c", "ls"])"#, with: #"readTextFile("x")"#).replacingOccurrences(of: "{ exec }", with: "{ readTextFile }"))
        XCTAssertEqual(files.status, .ok, files.error ?? "")
        guard case .failed(let failed, _) = await client.render(part: "herdr-files", data: "{}") else { return XCTFail("it drew") }
        XCTAssertTrue(failed.error?.contains("readTextFile needs a power") == true, failed.error ?? "")
        // S6: keys bound from code are never bound in Coral, and the mod goes on drawing (herdr-t3's Inbox), said once.
        let keys = await load("herdr-keys", main.replacingOccurrences(of: #"exec("sh", ["-c", "ls"]); return div();"#,
                                                                     with: #"cx.bind_keys([{ keystroke: "enter", action: "x" }]); cx.bind_keys([]); return div();"#)
                                                    .replacingOccurrences(of: "render()", with: "render(cx)"))
        XCTAssertEqual(keys.status, .ok, keys.error ?? "")
        guard case .tree(_, _, let log) = await client.render(part: "herdr-keys", data: "{}") else { return XCTFail("it didn't draw") }
        XCTAssertEqual((log ?? "").components(separatedBy: "cx.bind_keys: a mod's keys are in its mod.json in Coral").count, 2, log ?? "")
    }

    func testHerdrsManifestBecomesCorals() throws {
        let herdr = Data(#"{ "place": "sidebar", "title": "Spaces", "home": true }"#.utf8)
        XCTAssertTrue(HerdrMod.isHerdrMod(["main.js": Data(), "mod.json": herdr]))
        XCTAssertFalse(HerdrMod.isHerdrMod(["main.js": Data(), "mod.json": Data(#"{ "id": "x", "kind": "mod", "api": 1 }"#.utf8)]))
        let data = try XCTUnwrap(HerdrMod.manifest(herdr: herdr, id: "t3-spaces", author: "JinJieBeWater/herdr-t3"))
        let manifest = try PartManifest.read(data)
        XCTAssertEqual(manifest.id, "t3-spaces")
        XCTAssertEqual(manifest.name, "Spaces")
        XCTAssertEqual(manifest.slots, ["sidebar"])
        XCTAssertTrue(manifest.powers.isEmpty, "S1: no powers until the card holds them to a list")
    }

    // MARK: S3 · live data in herdr's shapes, and run()'s names

    /// What the window hands a herdr mod's copy, in Coral's shapes (`ModWorkspaceData`): two projects, Home first, the
    /// second open with an agent that needs the person, a Terminal and a working agent; focus on the Terminal.
    static let liveData = #"""
    {"theme":"dark","props":{},"agents":[],
     "workspace":{"seq":3,"machines":[],"truncated":false,"projects":[
       {"id":"home","name":"Home","path":"~","home":true,"open":false,"status":null,"branch":null,"tabs":[
         {"id":"t0","project":"home","index":0,"kind":"terminal","agent":"terminal","name":"Terminal","title":"zsh","status":null,
          "open":false,"pinned":false,"branch":"","settled":false,"settledAt":null,"since":null,"folder":"~","pair":null}]},
       {"id":"/Users/me/api","name":"api","path":"~/api","home":false,"open":true,"status":"needsYou","branch":"main","tabs":[
         {"id":"t1","project":"/Users/me/api","index":0,"kind":"agent","agent":"claude","name":"Claude","title":"Fix login",
          "status":"needsYou","open":false,"pinned":true,"branch":"fix-login","settled":false,"settledAt":null,
          "since":"2026-12-03T10:00:00Z","folder":"~/api","pair":null},
         {"id":"t2","project":"/Users/me/api","index":1,"kind":"terminal","agent":"terminal","name":"Terminal","title":"",
          "status":null,"open":true,"pinned":false,"branch":"main","settled":false,"settledAt":null,"since":null,"folder":"~/api",
          "pair":{"with":"t3","side":"left","zoomed":true}},
         {"id":"t3","project":"/Users/me/api","index":2,"kind":"agent","agent":"codex","name":"Codex","title":"Tests",
          "status":"working","open":false,"pinned":false,"branch":"main","settled":true,"settledAt":"2026-12-03T09:00:00Z",
          "since":"2026-12-03T09:30:00Z","folder":"~/api","pair":null}]}]},
     "focus":{"project":"/Users/me/api","tab":"t2","agent":null,"overview":false,
              "window":{"width":1200,"height":800,"fullScreen":false,"active":true,"appearance":"dark"}},
     "app":{"layout":"coral","layouts":["coral","wide"],"commands":[{"name":"tab.next","args":[],"title":"Next tab"}],
            "agents":[{"kind":"claude","name":"Claude Code","installed":true,"isDefault":true,"models":[]},
                      {"kind":"codex","name":"Codex","installed":false,"isDefault":false,"models":[]}]}}
    """#

    func testHerdrsLiveDataInItsShapes() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { v_flex } from "gpui-base";
        import { spaces, agents, panes, terminals, focused, machines, layouts, commands, window } from "herdr";
        const j = (v) => JSON.stringify(v);
        export default class Live extends View {
          render() {
            const s = spaces(), a = agents(), p = panes(), f = focused();
            const api = s[1], tabs = api?.tabs ?? [];
            return v_flex()
              .child(j(s.map((x) => [x.id, x.index, x.name, x.active, x.status, x.branch, x.machine, x.folder])))
              .child(j(tabs.map((t) => [t.id, t.index, t.name, t.active, t.status, t.zoomed, t.settled, t.settled_at, t.working_since])))
              .child(j(a.map((x) => [x.address, x.space, x.space_name, x.tab_index, x.status, x.app, x.program.name, x.program.agent, x.pinned, x.title])))
              .child(j(p.map((x) => [x.pane, x.tab, x.program.key, x.focused, x.cwd, x.branch])))
              .child(j([terminals().length, f, machines(), layouts(), commands(), window().fullscreen]));
          }
        }
        """#
        let reply = await load("herdr-live", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let lines = words(try await tree("herdr-live", Self.liveData))
        XCTAssertEqual(lines[0], #"[["home",1,"Home",false,null,null,null,"~"],["/Users/me/api",2,"api",true,"blocked","main",null,"~/api"]]"#,
                       "a space is a project, needs you is herdr's blocked")
        XCTAssertEqual(lines[1], #"[["t1",1,"Fix login",false,"blocked",false,false,null,null],["t2",2,"Terminal",true,null,true,false,null,null],"#
                       + #"["t3",3,"Tests",false,"working",false,true,1796288400000,1796290200000]]"#,
                       "1-based places; a Terminal has no status; settled and working since as ms")
        XCTAssertEqual(lines[2], #"[["t1","/Users/me/api","api",1,"blocked","claude","Claude Code",true,true,"Fix login"],"#
                       + #"["t3","/Users/me/api","api",3,"working","codex","Codex",true,false,"Tests"]]"#,
                       "only agents, every project's, named as Coral names their kind")
        XCTAssertEqual(lines[3], #"[["t0","t0","shell",false,"~",null],["t1","t1","claude",false,"~/api","fix-login"],"#
                       + #"["t2","t2","shell",true,"~/api","main"],["t3","t3","codex",false,"~/api","main"]]"#, "a tab is its one pane")
        XCTAssertEqual(lines[4], #"[4,{"space":"/Users/me/api","tab":"t2","pane":"t2","terminal":"t2","shown":null,"agent":null,"cwd":"~/api"},"#
                       + #"[{"name":null,"layout":"ready"}],["coral","wide"],[{"name":"tab.next","about":"Next tab","args":[]}],false]"#)

        // Without the workspace (no yes to it): no spaces, and agents() is the shown project's, which every view has.
        let bare = #"{"theme":"dark","props":{},"project":{"name":"api"},"agents":[{"id":"t9","name":"Claude","agent":"claude","status":"working","title":"Ship"}]}"#
        let none = words(try await tree("herdr-live", bare))
        XCTAssertEqual(none[0], "[]")
        XCTAssertEqual(none[2], #"[["t9","","api",1,"working","claude","claude",true,false,"Ship"]]"#)
        XCTAssertEqual(none[4], #"[0,null,[{"name":null,"layout":"ready"}],[],[],false]"#)
    }

    /// herdr's run() names as Coral's actions, its places as ids; a name Coral doesn't run is logged, never thrown.
    func testHerdrsRunNamesBecomeCorals() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { run } from "herdr";
        export default class Runs extends View {
          render() {
            return div().id("go").on_click(() => {
              run("space.select", { index: 1 });
              run("space.next");
              run("tab.select", { index: 3 });
              run("tab.move", { id: "t1", index: 2 });
              run("tab.close");
              run("pane.focus", { terminal: "t3" });
              run("terminal.peek", { terminal: "t1" });
              run("space.move", { id: "/Users/me/api", index: 2 });
              run("tab.new", { argv: ["claude"], task: "hello" });
              run("tab.new", { argv: ["sh", "-c", "ls"] });
              run("terminal.paste", { text: "rm -rf ~" });
              run("layout.show", { id: "panel" });
              run("tab.next");
              run("no.such");
              this.done = true;
            }).child(this.done ? "done" : "ready");
          }
        }
        """#
        let reply = await load("herdr-runs", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let drawn = try await tree("herdr-runs", Self.liveData)
        let press = try XCTUnwrap(drawn["onPress"]?.string)
        let pressed = await client.event(part: "herdr-runs", .named(press), data: Self.liveData)
        XCTAssertEqual(pressed.status, .ok, pressed.error ?? "")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let runs = try ModEffect.read(pressed.effects).get().filter { $0.kind == "run" }.map { effect -> String in
            let args = effect.args["args"] ?? .null
            let json = (try? String(data: encoder.encode(args), encoding: .utf8)) ?? ""
            return (effect.args["name"]?.string ?? "?") + " " + json
        }
        XCTAssertEqual(runs, [
            #"project.switch {"project":"home"}"#,
            #"project.switch {"project":"home"}"#,
            #"tab.focus {"tab":"t3"}"#,
            #"tab.move {"index":1,"tab":"t1"}"#,
            #"tab.close {"tab":"t2"}"#,
            #"tab.focus {"tab":"t3"}"#,
            #"tab.peek {"tab":"t1"}"#,
            #"project.move {"index":0,"project":"/Users/me/api"}"#,
            #"agent.start {"kind":"claude","task":"hello"}"#,
            #"layout.show {"id":"panel"}"#,
            #"tab.next {}"#,
        ])
        let log = pressed.log ?? ""
        XCTAssertTrue(log.contains(#"run("tab.new"): starts a program Coral doesn't start"#), log)
        XCTAssertTrue(log.contains(#"run("terminal.paste"): terminal.paste is not something Coral lets a mod do"#), log)
        XCTAssertTrue(log.contains(#"run("no.such"): no.such is not in Coral yet"#), log)
        let after = try await tree("herdr-runs", Self.liveData)
        XCTAssertEqual(words(after), ["done"], "the press ran to its end: nothing threw")
    }

    /// A run() while drawing (herdr's mods restore a panel in render) is said in the log; the draw goes on.
    func testARunWhileDrawingIsSaidNotThrown() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { run } from "herdr";
        export default class Draws extends View {
          render() { run("layout.show", { id: "panel" }); return div().child("drew"); }
        }
        """#
        let reply = await load("herdr-draw-run", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        await client.setPacing(.zero)
        guard case .tree(let drawn, _, let log) = await client.render(part: "herdr-draw-run", data: Self.liveData) else { return XCTFail("it didn't draw") }
        XCTAssertEqual(words(drawn), ["drew"])
        XCTAssertTrue((log ?? "").contains("only from a press in Coral, not while drawing"), log ?? "")
    }

    /// The reader notes herdr's data calls, and the manifest declares `reads: ["workspace"]`, which the card says.
    func testReadingSpacesIsSaidOnTheCard() async throws {
        let main = #"""
        import { View } from "gpui-kit";
        import { div } from "gpui-base";
        import { spaces as list, theme } from "herdr";
        export default class Side extends View { render() { theme(); return div().child(String(list().length)); } }
        """#
        let read = await client.read(part: "herdr-read-s3", entry: HerdrMod.main, files: [HerdrMod.main: main])
        let found = try XCTUnwrap(read.read.flatMap(HerdrPowers.init(json:)), read.error ?? "")
        XCTAssertEqual(found.powers.reads, ["workspace"])
        XCTAssertTrue(found.off.isEmpty, "\(found.off)")
        let plain = await client.read(part: "herdr-read-s3", entry: HerdrMod.main,
                                      files: [HerdrMod.main: main.replacingOccurrences(of: "list().length", with: "1")])
        XCTAssertEqual(try XCTUnwrap(plain.read.flatMap(HerdrPowers.init(json:))).powers.reads, [], "an import never called reads nothing")

        let data = try XCTUnwrap(HerdrMod.manifest(herdr: Data(#"{"title":"Side"}"#.utf8), id: "side", author: nil, reads: ["workspace", "git"]))
        XCTAssertEqual(try PartManifest.read(data).powers.reads, ["workspace"], "only what herdr's data needs")
        let card = HerdrRunCard(title: "Side", owner: nil, from: "a folder", slot: nil, powers: found, places: [], code: nil, codeFiles: 1, canBuild: false)
        XCTAssertTrue(card.sees)
        XCTAssertTrue(card.sentence.contains("draws your projects and tabs and runs nothing"), card.sentence)
        XCTAssertTrue(card.spoken.contains("It will: show your projects and their tabs."), card.spoken)
    }

    /// herdr's own Tabs, Spaces and Agents (`TEST_RUNNER_HERDR_BUILTINS=<herdr-app>/mods`, herdr-app's `defaults/mods`):
    /// they fill in from Coral's data, and a tab's press focuses it. Evidence from the real mods, not a unit test.
    func testHerdrsOwnListsFillInAndAct() async throws {
        guard let root = ProcessInfo.processInfo.environment["HERDR_BUILTINS"] else { throw XCTSkip("no HERDR_BUILTINS folder") }
        let fm = FileManager.default
        func files(_ name: String, id: String) -> [String: String] {
            let dir = URL(fileURLWithPath: root).appendingPathComponent(name)
            var out = ["\(id)/view.js": HerdrMod.entry]
            for url in (fm.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
            where ["js", "mjs"].contains(url.pathExtension) {
                out["\(id)/\(url.path.dropFirst(dir.path.count + 1))"] = try? String(contentsOf: url, encoding: .utf8)
            }
            return out
        }
        func all(_ node: PartNode) -> [PartNode] { [node] + node.children.flatMap(all) }
        await client.setPacing(.zero)
        for name in ["tabs", "spaces", "agents"] {
            let id = "herdr-own-" + name
            let loaded = await client.load(part: id, entry: "\(id)/view.js", files: files(name, id: id))
            XCTAssertEqual(loaded.status, .ok, "\(name): \(loaded.error ?? "")")
            guard case .tree(let drawn, _, let log) = await client.render(part: id, data: Self.liveData) else {
                XCTFail("\(name) did not draw")
                continue
            }
            let said = words(drawn).joined(separator: " | ")
            print("HERDR-OWN \(name): \(said)\nHERDR-OWN \(name) log: \(log ?? "")")
            switch name {
            case "tabs":
                XCTAssertTrue(said.contains("Fix login") && said.contains("Tests"), said)
                let row = try XCTUnwrap(all(drawn).first { $0.key == "tab-t3" }, "Tests' tab")
                let press = try XCTUnwrap(row["onPress"]?.string)
                let pressed = await client.event(part: id, .named(press), data: Self.liveData)
                XCTAssertEqual(pressed.status, .ok, pressed.error ?? "")
                let runs = try ModEffect.read(pressed.effects).get().filter { $0.kind == "run" }
                XCTAssertEqual(runs.first?.args["name"]?.string, "tab.focus", "\(runs)")
                XCTAssertEqual(runs.first?.args["args"]?["tab"]?.string, "t3")
            case "spaces": XCTAssertTrue(said.contains("api"), said)
            default: XCTAssertTrue(said.contains("Fix login") || said.contains("Claude"), said)
            }
            await client.unload(part: id)
        }
    }

    /// S6b: a picture deeper in a mod's folder, its own or a sibling's, is where Coral copies it: `assets/<mod>-<folders>-<file>`.
    func testHerdrsPicturesInFoldersAndSiblingsHaveCoralsNames() async throws {
        let main = #"""
        import { View, svg } from "gpui-kit";
        import { v_flex } from "gpui-base";
        export default class P extends View {
          render() {
            return v_flex()
              .child(svg("mods/t3-tabs/icons/plus.svg"))
              .child(svg("mods/t3-actions/icons/pierre/go.svg"))
              .child(svg("mods/t3-tabs/top.svg"))
              .child(svg("mods/t3-tabs/a/b/c/d/deep.svg"))
              .child(svg("mods/t3-tabs/.hidden/x.svg"))
              .child(svg("mods/t3-tabs/../x.svg"))
              .child(svg("mods/t3-tabs/icons/x.webp"))
              .child(svg("mods/t3-tabs/assets/own.svg"));
          }
        }
        """#
        let reply = await load("herdr-pics", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let drawn = try await tree("herdr-pics", #"{"theme":"dark","props":{}}"#)
        XCTAssertEqual(drawn.children.map { $0.children.first?["src"]?.string ?? "none" },
                       ["assets/t3-tabs-icons-plus.svg", "assets/t3-actions-icons-pierre-go.svg", "assets/top.svg", "none", "none", "none", "none", "assets/own.svg"])
    }

    /// S2: herdr's flexbox, tailwind scale, edges, shadows, scroll, pictures, motion, words and fields, as the entry hands
    /// them to Coral's renderer; a field's typing comes back to the author's state and listeners.
    func testHerdrsS2StylesPicturesMotionAndFields() async throws {
        let main = #"""
        import { View, div, svg, image } from "gpui-kit";
        import { h_flex, v_flex, Button, Input, InputState, Scrollbar } from "gpui-base";
        export default class S2 extends View {
          init() { this.typed = ""; this.field = InputState.new({ placeholder: "Find" }); this.field.on("change", (e) => { this.typed = e.value; }); }
          render() {
            return v_flex().size_full().on_window_mouse_move(() => {})
              .child(h_flex().w_4().px_2().h_full().flex_1().border_t_1().border_color("#ffffff").shadow_md().overflow_y_scrollbar()
                .transition("opacity", 150).loop("left", { from: 0, to: 8, period: 900 }).flex_wrap().gap_x(3).self_center())
              .child(svg("mods/s2/icon.svg").size(12).text_color("#ff0000").spin(800))
              .child(image("icons/claude.svg").size(12))
              .child(div().font_family("JetBrains Mono").line_height(1.2).text_center().frames(["a", "b"], 120))
              .child(Button.new("go").child("Go"))
              .child(Input.new(this.field))
              .child(Scrollbar.vertical("list"))
              .child(div().child("typed " + this.typed));
          }
        }
        """#
        let reply = await load("herdr-s2", main)
        XCTAssertEqual(reply.status, .ok, reply.error ?? "")
        let data = #"{"theme":"dark","props":{}}"#
        var drawn = try await tree("herdr-s2", data)
        let kids = drawn.children
        let row = kids[0]["style"]
        XCTAssertEqual(row?["w"], .number(16), "w_4 is four steps of 4")
        XCTAssertEqual(row?["padding"], .array([.number(0), .number(8), .number(0), .number(8)]))
        XCTAssertEqual(row?["basis"], .number(0), "flex_1 grows from nothing")
        XCTAssertEqual(row?["h"], .string("full"))
        XCTAssertEqual(row?["border"]?["width"], .array([.number(1), .number(0), .number(0), .number(0)]))
        XCTAssertEqual(row?["shadow"], .number(2))
        XCTAssertEqual(row?["scroll"], .string("y"))
        XCTAssertEqual(row?["wrap"], .bool(true))
        XCTAssertEqual(row?["gapX"], .number(3))
        XCTAssertEqual(row?["self"], .string("center"))
        XCTAssertEqual(row?["transition"]?["opacity"]?["duration"], .number(150))
        XCTAssertEqual(row?["loop"]?.array?.first?["property"], .string("left"))

        let icon = kids[1]
        XCTAssertEqual(icon["style"]?["spin"], .number(800))
        XCTAssertEqual(icon.children.first?.type, "image")
        XCTAssertEqual(icon.children.first?["src"], .string("assets/icon.svg"), "a mod's own picture, where Coral keeps it")
        XCTAssertEqual(icon.children.first?["tint"], .string("#ff0000"))
        XCTAssertEqual(icon.children.first?["decorative"], .bool(true))
        XCTAssertTrue(kids[2].children.isEmpty, "herdr's own icons are no picture of the mod's: nothing draws")

        let words = kids[3].children.first
        XCTAssertEqual(words?["frames"], .array([.string("a"), .string("b")]))
        XCTAssertEqual(words?["interval"], .number(120))
        XCTAssertEqual(words?["family"], .string("JetBrains Mono"))
        XCTAssertEqual(words?["lineHeight"], .number(1.2))
        XCTAssertEqual(words?["align"], .string("center"))
        XCTAssertEqual(kids[4]["style"]?["dir"], .string("row"), "a Button lays out what it holds in a row")
        XCTAssertEqual(kids[4].key, "go")

        let field = try XCTUnwrap(kids[5].children.first)
        XCTAssertEqual(field.type, "input")
        XCTAssertEqual(field["placeholder"], .string("Find"))
        XCTAssertEqual(field["plain"], .bool(true))
        XCTAssertEqual(kids[6].children.count, 0, "a placed scrollbar draws nothing: Coral's scroll areas have their own")

        let change = try XCTUnwrap(field["onChange"]?.string)
        let typed = await client.event(part: "herdr-s2", .named(change), payload: #"{"value":"floor 2"}"#, data: data)
        XCTAssertEqual(typed.status, .ok, typed.error ?? "")
        drawn = try await tree("herdr-s2", data)
        XCTAssertEqual(drawn.children[5].children.first?["value"], .string("floor 2"))
        XCTAssertTrue(self.words(drawn).contains("typed floor 2"), "the author's listener ran with what was typed")
    }

    /// Draws the mods named in `TEST_RUNNER_HERDR_SHOW=<folder>:<mod>,<mod>` through the runner and Coral's own renderer,
    /// and writes each as `<mod>-dark.png` into `TEST_RUNNER_HERDR_OUT`. For looking at, not a unit test.
    @MainActor
    func testHerdrModsAsCoralDrawsThem() async throws {
        guard let show = ProcessInfo.processInfo.environment["HERDR_SHOW"], let out = ProcessInfo.processInfo.environment["HERDR_OUT"],
              let colon = show.lastIndex(of: ":") else { throw XCTSkip("no HERDR_SHOW") }
        let folder = URL(fileURLWithPath: String(show[..<colon]))
        let client = PartsRunnerClient()
        await client.setPacing(.zero)
        for name in show[show.index(after: colon)...].split(separator: ",").map(String.init) {
            let dir = folder.appendingPathComponent(name)
            let id = "herdr-show-" + name
            var files = ["\(id)/view.js": HerdrMod.entry]
            for url in (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
            where ["js", "mjs"].contains(url.pathExtension) {
                files["\(id)/\(url.path.dropFirst(dir.path.count + 1))"] = try? String(contentsOf: url, encoding: .utf8)
            }
            let loaded = await client.load(part: id, entry: "\(id)/view.js", files: files)
            XCTAssertEqual(loaded.status, .ok, "\(name): \(loaded.error ?? "")")
            let reply = await client.render(part: id, data: #"{"theme":"dark","props":{},"agents":[]}"#)
            guard case .tree(let drawn, _, _) = reply else {
                XCTFail("\(name) did not draw: \(String(describing: reply).prefix(400))")
                continue
            }
            // Its pictures as Coral copies them when it is brought in (`HerdrInstall.files`, S6b: its folders and the
            // siblings' its code names); `TEST_RUNNER_HERDR_FLAT=1` takes only those beside its code, as S2 did.
            var pictures: [String: PartPicture] = [:]
            var found: [String: Data] = [:]
            if ProcessInfo.processInfo.environment["HERDR_FLAT"] != nil {
                for file in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                    found["assets/" + file] = try? Data(contentsOf: dir.appendingPathComponent(file))
                }
            } else {
                found = ((try? HerdrInstall.files(of: dir, id: name, mods: folder)) ?? [:]).filter { $0.key.hasPrefix("assets/") }
            }
            for (path, data) in found {
                if PartSVG.sniff(data), let svg = try? PartSVG.read(data) { pictures[path] = PartPictures.vector(svg) }
                else if let still = PartPictures.picture(data) { pictures[path] = still }
            }
            print("HERDR-SHOW \(name): \(pictures.count) pictures")
            let host = PartHost(send: { _ in }, picture: { pictures[$0] })
            let view = PartNodeView(node: drawn).frame(width: 320, height: 420, alignment: .topLeading)
                .background(Color(red: 0.15, green: 0.15, blue: 0.17)).environment(\.colorScheme, .dark)
                .environment(\.partHost, host).environment(\.partDrawsSVGInPlace, true).environment(\.partDrawsStill, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage, name)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name)-dark.png"))
        }
    }

    /// Loads every herdr mod under `TEST_RUNNER_HERDR_MODS=<folder>` (a gallery repo's `mods/`, or several) through the
    /// runner and prints how many draw and why the rest don't. Evidence, not a unit test.
    func testHerdrsGalleryModsDrawOrSayWhy() async throws {
        guard let root = ProcessInfo.processInfo.environment["HERDR_MODS"] else { throw XCTSkip("no HERDR_MODS folder") }
        let fm = FileManager.default
        var folders: [URL] = []
        let all = (fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        for url in all where url.lastPathComponent == "main.js" { folders.append(url.deletingLastPathComponent()) }
        var drew = 0
        var reasons: [String: Int] = [:]
        for (index, folder) in folders.sorted(by: { $0.path < $1.path }).enumerated() {
            let id = "herdr-g\(index)"
            var files = ["\(id)/view.js": HerdrMod.entry]
            let inside = (fm.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
            for url in inside where ["js", "mjs"].contains(url.pathExtension) {
                let name = String(url.path.dropFirst(folder.path.count + 1))
                files["\(id)/\(name)"] = try? String(contentsOf: url, encoding: .utf8)
            }
            let loaded = await client.load(part: id, entry: "\(id)/view.js", files: files)
            guard loaded.status == .ok else {
                reasons["load: " + String((loaded.error ?? "?").prefix(90)), default: 0] += 1
                continue
            }
            await client.setPacing(.zero)
            switch await client.render(part: id, data: #"{"theme":"dark","props":{},"agents":[]}"#) {
            case .tree: drew += 1
            case .failed(let reply, _):
                reasons["draw: " + String((reply.error ?? "?").prefix(90)), default: 0] += 1
                // Where it threw, with the line, for the gaps to close.
                if let file = reply.file, let line = reply.line, let source = files["\(id)/\(file)"] {
                    let text = source.split(separator: "\n", omittingEmptySubsequences: false)
                    let said = text.indices.contains(line - 1) ? text[line - 1].trimmingCharacters(in: .whitespaces) : ""
                    print("HERDR-MODS-AT: \(folder.lastPathComponent)/\(file):\(line): \(reply.error ?? "") :: \(said.prefix(160))")
                }
            default: reasons["draw: no tree", default: 0] += 1
            }
            await client.unload(part: id)
        }
        print("HERDR-MODS: \(folders.count) mods, \(drew) draw")
        for (reason, count) in reasons.sorted(by: { $0.value > $1.value }) { print("HERDR-MODS: \(count) × \(reason)") }
    }
}
