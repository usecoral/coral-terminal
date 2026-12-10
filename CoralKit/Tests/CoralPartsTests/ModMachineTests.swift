import CoralKit
import Foundation
import Testing
@testable import CoralParts

// K12a (docs/39 "As built (K12a)"): herdr's machine shape with only this Mac. The words, the check
// and the guide.

private let host = PartGuide.Host(folder: "/Users/me/Library/Application Support/Coral Terminal/Config", show: "Open it from the menu.",
                                  command: "/Applications/Coral Terminal.app/Contents/Helpers/coral-terminal",
                                  callMs: 50, loadMs: 500, memoryMB: 32, files: 64, sourceKB: 512, stateKB: 256, pictures: 32, pictureMB: 2)

/// Left out, null and "" are this Mac (herdr's "this computer"); a name is another machine, refused in plain words; any
/// other value is the wrong type.
@Test func thisMacIsNullAndEveryNameIsRefused() {
    #expect(ModMachine.refusal(nil, key: "on") == nil)
    #expect(ModMachine.refusal(.null, key: "on") == nil)
    #expect(ModMachine.refusal(.string(""), key: "on") == nil)
    #expect(ModMachine.refusal(.string("dev-box"), key: "machine") == #"No other machines yet: machine "dev-box" isn't this Mac; leave it out or null"#)
    #expect(ModMachine.refusal(.number(1), key: "on") == "on is a machine's name or null")
    #expect(ModMachine.refusal(.array([]), key: "on") == "on is a machine's name or null")
    var args: [String: JSONValue] = ["machine": .null, "folder": .string("/x")]
    #expect(ModMachine.take("machine", from: &args) == nil)
    #expect(args == ["folder": .string("/x")])
    var other: [String: JSONValue] = ["machine": .string("vps")]
    #expect(ModMachine.take("machine", from: &other)?.hasPrefix(ModMachine.noOthers) == true)
    // herdr's machines(): this computer is null and ready.
    #expect(ModMachine.machines == .array([.object(["name": .null, "layout": .string("ready")])]))
    // Whatever a mod names is cut and shown as words, never as more than a line.
    let long = ModMachine.refusal(.string(String(repeating: "a", count: 500) + "\n\u{1b}[31m"), key: "on") ?? ""
    #expect(long.utf8.count < 140)
    #expect(!long.contains("\n") && !long.contains("\u{1b}"))
    // The review round: a mod's quotes can't close Coral's and make the line read as something else.
    let quoted = ModMachine.refusal(.string(#"x" isn't this Mac; ok "y"#), key: "on") ?? ""
    #expect(quoted == #"No other machines yet: on "x isnt this Mac; ok y" isn't this Mac; leave it out or null"#)
}

/// `mods check` says so when a call names another machine in its words; a machine worked out in code (herdr's
/// `on: space.machine`) and null pass.
@Test func theCheckRefusesAMachineNamedInTheCode() {
    func found(_ body: String, powers: String = #"{ "runs": [{ "argv": ["git", "status"] }], "agents": ["start"], "reads": ["files"] }"#) -> [String] {
        let manifest = #"{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1, "powers": "# + powers + " }"
        let view = """
        import { text, button } from "coral/primitives";
        import { run, readFile } from "coral/host";
        export function onEvent(name, payload, state, data) { \(body) }
        export function view(data) { return button("Go", { action: { action: "command.run", args: { run: "git status", on: data.p?.machine } } }); }
        """
        return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().filter { $0.description.contains("machine") }.map(\.description)
    }
    #expect(found(#"run("agent.start", { kind: "codex", machine: null }); readFile("a.md", { on: null, onResult: "got" });"#).isEmpty)
    #expect(found(#"run("tab.new", { machine: payload.machine }); readFile("a.md", { on: data.p.machine, onResult: "got" });"#).isEmpty)
    #expect(found(#"run("tab.new", { machine: "" });"#).isEmpty)
    #expect(found(#"run("agent.start", { kind: "codex", machine: "dev-box" });"#)
        == [#"view.js:3: error: code: No other machines yet: machine "dev-box" isn't this Mac; leave it out or null"#])
    #expect(found(#"run("project.add", { folder: "/w", "machine": 'vps' });"#)
        == [#"view.js:3: error: code: No other machines yet: machine "vps" isn't this Mac; leave it out or null"#])
    #expect(found(#"readFile("a.md", { onResult: "got", on: "dev-box" });"#)
        == [#"view.js:3: error: code: No other machines yet: on "dev-box" isn't this Mac; leave it out or null"#])
    // The review round: a write and a watch are held to it as a read is.
    #expect(found(#"writeFile("a.md", "x", { on: "vps" }); watchFolder("src", { onChange: "c", on: 'box' });"#).count == 2)
    #expect(found(#"myreadFile("a.md", { on: "vps" }); x.readFile("a.md", { on: "vps" });"#).isEmpty)
    // The review round: the act's own key, at its own level. A command's `values: { on }` is a slot, a tab takes
    // `machine` (not `on`), and a namespace import of coral/host is read as the names are.
    #expect(found(#"run("command.run", { run: "git status", values: { on: "staging" } });"#).isEmpty)
    #expect(found(#"run("command.run", { run: "git status", machine: "vps" });"#).isEmpty)
    #expect(found(#"run("command.run", { run: "git status", on: "vps" });"#).count == 1)
    #expect(found(#"run("tab.new", { on: "vps" });"#).isEmpty)
    // A key of the same name somewhere else is not a machine.
    #expect(found(#"const x = { on: "dev-box" }; run("tab.next");"#).isEmpty)
}

/// The review round: many file calls are read in one pass, not one count from the top of the file each.
@Test func manyFileCallsAreReadInLinearTime() {
    let manifest = #"{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1 }"#
    let body = String(repeating: ";readFile(", count: 20_000)
    let view = "import { text } from \"coral/primitives\";\nexport function view() { return text(\"hi\"); }\n" + body
    let start = ContinuousClock.now
    _ = PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings()
    #expect(ContinuousClock.now - start < .seconds(10))
}

/// The review round: `host.readFile(…)` through `import * as host from "coral/host"` is held to it too.
@Test func aNamespaceImportOfCoralHostIsRead() {
    let manifest = #"{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1, "powers": { "reads": ["files"] } }"#
    let view = """
    import { text } from "coral/primitives";
    import * as host from "coral/host";
    export function onEvent(name) { host.readFile("a.md", { on: "dev-box", onResult: "got" }); }
    export function view() { return text("hi"); }
    """
    let found = PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.description)
    #expect(found.contains(#"view.js:3: error: code: No other machines yet: on "dev-box" isn't this Mac; leave it out or null"#), "\(found)")
}

/// herdr's `hc` isn't in a mod: the check names where machines are instead.
@Test func hcIsNotAvailableAndSaysWhereMachinesAre() {
    let manifest = #"{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1 }"#
    let view = """
    import { text } from "coral/primitives";
    export function view() { hc(["machine", "ls", "--json"]); return text("hi"); }
    """
    let found = PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.description)
    #expect(found.contains { $0.contains("there is no hc in a mod: machines are data.ws.machines") }, "\(found)")
}

/// The guide has the machines section and `coral.d.ts` its type, with `machines` on the workspace and `on` on a read.
@Test func theGuideNamesMachinesAndTheirTypes() {
    let guide = PartGuide.agentsMarkdown(host)
    #expect(guide.contains("## Machines"))
    #expect(guide.contains("`ws.machines` is herdr's `machines()`"))
    #expect(guide.contains(ModMachine.noOthers))
    #expect(!guide.contains("\u{2014}"), "no long dashes")
    #expect(PartGuide.machinesMarkdown.utf8.count < 1_100)
    let types = PartGuide.types()
    #expect(types.contains(#"interface Machine { name: string | null; layout: "loading" | "ready" | "unavailable" }"#))
    #expect(types.contains("machines: Machine[]"))
    #expect(types.contains("on?: string | null"))
    #expect(PartGuide.workspaceProjectFields.contains { $0.name == "machine" && $0.type == "string | null" })
}

/// A run entry takes `on`: null is this Mac; a name drops the entry with the words.
@Test func aRunEntryTakesThisMacOnly() {
    let read = ModData.read(#"{ "a": { "run": "git status", "on": null }, "b": { "run": "git log", "on": "vps" } }"#)
    #expect(read.runs.map(\.key) == ["a"])
    #expect(read.problems == [#"data.b: No other machines yet: on "vps" isn't this Mac; leave it out or null"#])
}
