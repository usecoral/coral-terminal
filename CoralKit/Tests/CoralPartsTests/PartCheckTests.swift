import CoralKit
import Foundation
import Testing
@testable import CoralParts

// P2.7: every rule of the check has a fixture that fails it and one that passes.

// Trees are written as literals here.
extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
}

/// A Part that asks for nothing and is fine.
private let goodManifest = """
{ "id": "hello", "name": "Hello", "kind": "part", "version": "1.0.0", "api": 1, "slots": ["pane"] }
"""

private let goodView = """
import { stack, text, button } from "coral/primitives";
import { rows } from "./lib/rows.js";

// fetch("https://example.com") would not work here
export const data = { agents: { subscribe: "agents" } };

export function view({ agents }) {
  return stack({ gap: 8 }, text("Agents"), ...rows(agents),
    button({ label: "Open docs", action: { action: "tab.focus", args: { tab: "docs" } } }));
}
"""

private let goodTree = PartNode("stack", children: [
    PartNode("text", props: ["text": "Agents", "color": "textMuted"]),
    PartNode("coral/stat", props: ["value": 2, "label": "working"]),
    PartNode("image", props: ["src": "otter.png", "alt": "An otter"]),
    PartNode("button", props: ["label": "Open docs"]),
])

private func check(manifest: String = goodManifest, view: String = goodView, files: [String: String] = ["lib/rows.js": "export const rows = a => []"],
                   tree: PartNode? = goodTree, milliseconds: Double = 1, shared: Bool = false) -> [PartFinding] {
    var code = files
    code["view.js"] = view
    let draws = tree.map { [PartCheck.Draw(outcome: .tree($0), milliseconds: milliseconds)] } ?? []
    return PartCheck(manifest: Data(manifest.utf8), code: code, draws: draws, shared: shared).findings()
}

private func rules(_ findings: [PartFinding], _ level: ManifestIssue.Level? = nil) -> [PartFinding.Rule] {
    findings.filter { level == nil || $0.level == level }.map(\.rule)
}

/// `goodManifest` with powers.
private func hello(powers: String) -> String {
    goodManifest.replacingOccurrences(of: "\"slots\": [\"pane\"]", with: "\"slots\": [\"pane\"], \"powers\": \(powers)")
}

@Suite struct PartCheckTests {
    @Test func aGoodPartHasNothingToFix() {
        let found = check()
        #expect(found.isEmpty, "\(found)")
        #expect(PartCheck.report(found) == "ok")
    }

    /// A link can carry out what the mod read: `url.open` needs `opens: ["links"]` (docs/39 section 3.4), and a list of
    /// Coral's actions on a press is read action by action.
    @Test func openingALinkIsAPower() {
        let link = goodView.replacingOccurrences(of: #"{ action: "tab.focus", args: { tab: "docs" } }"#,
                                                 with: #"[{ action: "tab.next" }, { action: "url.open", args: { url: "https://coral.example" } }]"#)
        #expect(check(view: link).map(\.description) == [#"view.js:9: error: powers: url.open needs "links" under powers.opens in mod.json"#])
        #expect(check(manifest: hello(powers: #"{ "opens": ["links"] }"#), view: link).isEmpty)
        #expect(PartCheck.knownActions.isSuperset(of: ["url.open", "tab.new", "window.close", "agents.order", "look.appearance"]))
    }

    /// K10: `run("agent.start", …)` needs `agents: ["start"]`, and no start (nor a `tab.new`) carries argv or a flag
    /// that turns the agent's asks off (docs/39 section 12.2.3).
    @Test func startingAnAgentIsAPowerAndTakesNoArgv() {
        func found(_ powers: String?, _ body: String) -> [String] {
            let manifest = #"{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1"#
                + (powers.map { #", "powers": "# + $0 } ?? "") + " }"
            let view = """
            import { text } from "coral/primitives";
            import { run } from "coral/host";
            export function onEvent(name, payload) { \(body) }
            export function view() { return text("hi"); }
            """
            return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.description)
        }
        let start = #"run("agent.start", { kind: "claudeCode", task: payload.title }, { onResult: "started" });"#
        #expect(found(nil, start) == [#"view.js:3: error: powers: agent.start needs "start" under powers.agents in mod.json"#])
        #expect(found(#"{ "agents": ["start"] }"#, start).isEmpty)
        #expect(found(#"{ "agents": ["start"] }"#, "") == ["mod.json: warning: powers: agents start is declared and never used"])
        let argv = #"run("agent.start", { argv: ["claude"], task: "x" });"#
        #expect(found(#"{ "agents": ["start"] }"#, argv).contains("view.js:3: error: powers: " + CodeScan.startArgvError))
        let yolo = #"run("agent.start", { kind: "codex", task: "go --yolo" });"#
        #expect(found(#"{ "agents": ["start"] }"#, yolo).contains { $0.contains("--yolo turns the agent's asks off") })
        let herdr = #"run("tab.new", { argv: ["claude", "--dangerously-skip-permissions"] });"#
        #expect(found(nil, herdr).count == 2)
        let skip = #"button({ label: "Go", action: { action: "agent.start", args: { mode: "bypassPermissions" } } });"#
        #expect(found(#"{ "agents": ["start"] }"#, skip).contains { $0.contains("bypassPermissions turns") })
        #expect(found(nil, #"myRun("agent.start");"#).isEmpty, "only coral/host's run")
    }

    /// K10+: `agent.send` is the `agents: ["send"]` power, and takes text only: Coral presses Return itself.
    @Test func sendingTextToAnAgentIsAPowerAndPressesNothing() {
        func found(_ powers: String?, _ body: String) -> [String] {
            let manifest = #"{ "id": "board", "name": "Board", "kind": "mod", "version": "1.0.0", "api": 1"#
                + (powers.map { #", "powers": "# + $0 } ?? "") + " }"
            let view = """
            import { text } from "coral/primitives";
            import { run } from "coral/host";
            export function onEvent(name, payload) { \(body) }
            export function view() { return text("hi"); }
            """
            return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view]).findings().map(\.description)
        }
        let send = #"run("agent.send", { tab: payload.tab, text: "Review the diff" }, { onResult: "sent" });"#
        #expect(found(nil, send) == [#"view.js:3: error: powers: agent.send needs "send" under powers.agents in mod.json"#])
        #expect(found(#"{ "agents": ["send"] }"#, send).isEmpty)
        #expect(found(#"{ "agents": ["send"] }"#, "") == ["mod.json: warning: powers: agents send is declared and never used"])
        let enter = #"run("agent.send", { tab: payload.tab, text: "go", enter: true });"#
        #expect(found(#"{ "agents": ["send"] }"#, enter) == ["view.js:3: error: powers: " + CodeScan.sendKeyError("enter")])
        let press = #"button({ label: "Send", action: { action: "agent.send", args: { tab: "t1", text: "hi", keys: "\\r" } } });"#
        #expect(found(#"{ "agents": ["send"] }"#, press).contains { $0.contains("keys isn't taken") })
        let quoted = #"run("agent.send", { "tab": payload.tab, "text": "go", "return": true });"#
        #expect(found(#"{ "agents": ["send"] }"#, quoted).contains { $0.contains("return isn't taken") })
        // Only an object's keys: never words inside the text, nor a ternary's branch.
        let inText = #"run("agent.send", { tab: payload.tab, text: '{"keys": ["a"], "enter": 1}' });"#
        #expect(found(#"{ "agents": ["send"] }"#, inText).isEmpty)
        let ternary = #"run("agent.send", { tab: payload.tab, text: payload.long ? keys : enter });"#
        #expect(found(#"{ "agents": ["send"] }"#, ternary).isEmpty)
    }

    @Test func aFindingReadsLikeACompilerLine() {
        let found = check(view: goodView.replacingOccurrences(of: "\"tab.focus\"", with: "\"net.fetch\""))
        #expect(found.map(\.description) == ["view.js:9: error: powers: net.fetch needs the domain under powers.net in mod.json"])
        #expect(PartCheck.report(found).hasSuffix("\n1 error"))
    }

    // MARK: manifest, api, blocks

    @Test func manifest() {
        #expect(rules(check(manifest: "{ \"id\": \"hello\" }")) == [.manifest])
        #expect(check(manifest: "{ \"id\": \"hello\" }").first?.message == "\"name\" is missing")
        #expect(rules(check(manifest: goodManifest.replacingOccurrences(of: "\"pane\"", with: "\"roof\""))) == [.manifest])
        // An unknown key is an error with its place, never skipped.
        let unknown = check(manifest: goodManifest.replacingOccurrences(of: "\"slots\"", with: "\"slotz\""))
        #expect(unknown.map(\.message) == ["\"slotz\" is not a key Coral knows here"])
    }

    @Test func aNameIsNeverCorals() {
        for name in ["Coral", "Coral Terminal", "CORAL asks", "Сoral"] {
            #expect(rules(check(manifest: goodManifest.replacingOccurrences(of: "\"Hello\"", with: "\"\(name)\""))) == [.manifest], "\(name)")
        }
        #expect(check(manifest: goodManifest.replacingOccurrences(of: "\"Hello\"", with: "\"Coralline reef\"")).isEmpty)
        #expect(PartCheck.trustWord(in: "Claude wants to run rm") == "wants to run")
        #expect(PartCheck.trustWord(in: "Merge") == nil)
    }

    @Test func api() {
        let newer = check(manifest: goodManifest.replacingOccurrences(of: "\"api\": 1", with: "\"api\": 2"))
        #expect(newer.map(\.rule) == [.api])
        #expect(newer.first?.level == .error)
    }

    @Test func blocks() {
        // Named in mod.json and not in this Coral.
        let named = hello(powers: "{}").replacingOccurrences(of: "\"powers\": {}", with: "\"blocks\": { \"coral/list\": \"^1\" }")
        #expect(rules(check(manifest: named)) == [.blocks])
        // Named in a version this Coral has.
        #expect(check(manifest: named.replacingOccurrences(of: "coral/list", with: "coral/stat")).isEmpty)
        // Imported: Coral's must exist, anyone else's must be named in mod.json.
        let imported = "import { Card } from \"you/pr-card\";\nimport { List } from \"coral/list\";\n" + goodView
        #expect(check(view: imported).map(\.description) == [
            "view.js:1: error: blocks: you/pr-card is imported and not named under blocks in mod.json",
            "view.js:2: error: blocks: coral/list is not a block this Coral has",
        ])
        // herdr's standard modules as Coral gives them (P8.9 S6): `fs/promises` has a block name's shape and is none.
        for name in ["fs/promises", "node:fs/promises", "assert/strict"] {
            let herdrs = "import fs from \"\(name)\";\n" + goodView
            #expect(check(view: herdrs).map(\.rule) == [.code], "\(name)")
        }
        // Drawn.
        #expect(rules(check(tree: PartNode("coral/board"))) == [.blocks])
    }

    // MARK: code

    @Test func code() {
        #expect(rules(check(view: "export const data = {}")) == [.code])
        #expect(check(view: goodView.replacingOccurrences(of: "export function view", with: "function view")).map(\.rule) == [.code])
        let calls = goodView + "\nsetTimeout(() => {}, 10);\nconst f = new Function('return 1');\nawait import('./lib/rows.js');\n"
        #expect(check(view: calls).map(\.description) == [
            "view.js:11: error: code: there is no setTimeout in a mod: time is the host's: export const every = \"1s\" and handle \"tick\" in onEvent",
            "view.js:12: error: code: there is no eval in a mod: code is only what the files hold",
            "view.js:13: error: code: import(…) is not available: import at the top of the file",
        ])
        // The Part's own method of that name, the word in a string and in a comment are all fine.
        #expect(check(view: goodView + "\nconst s = 'fetch(1)'; api.fetch(2); /* eval(3) */\n").isEmpty)
    }

    @Test func imports() {
        #expect(check(view: "import fs from \"node:fs\";\n" + goodView).map(\.rule) == [.code])
        #expect(check(view: goodView, files: [:]).map(\.description) == ["view.js:2: error: code: there is no lib/rows.js"])
        #expect(check(view: "import x from \"../../secrets.js\";\n" + goodView).first?.message == "../../secrets.js is outside this folder")
        // From a file in a folder, `../` is the Part's own folder.
        #expect(check(files: ["lib/rows.js": "import { a } from \"../view.js\"; export const rows = a"]).isEmpty)
    }

    // MARK: powers

    @Test func aPowerUsedMustBeDeclared() {
        let view = goodView.replacingOccurrences(of: "subscribe: \"agents\"", with: "subscribe: \"git\"")
        #expect(check(view: view).map(\.description) == ["view.js:5: error: powers: reading git needs \"git\" under powers.reads in mod.json"])
        #expect(check(manifest: hello(powers: "{ \"reads\": [\"git\"] }"), view: view).isEmpty)
        // A key written as a string counts the same.
        let quoted = goodView.replacingOccurrences(of: "action: \"tab.focus\"", with: "\"action\" : 'agent.send'")
        #expect(check(view: quoted).map(\.message) == ["agent.send needs \"send\" under powers.agents in mod.json"])
    }

    @Test func aCommandRunMustBeDeclared() {
        let view = goodView.replacingOccurrences(of: "agents: { subscribe: \"agents\" }", with: "prs: { run: \"gh pr list\", parse: \"json\" }")
        #expect(rules(check(view: view), .error) == [.powers])
        let declared = hello(powers: "{ \"runs\": [{ \"argv\": [\"gh\", \"pr\", \"list\", \"--limit\", \"{limit:int 1..100}\"], \"every\": \"60s\" }] }")
        #expect(check(manifest: declared, view: view).isEmpty)
        // From data, a command with no every is refused: it would run on showing with no press (P2.8 review).
        let pressOnly = hello(powers: "{ \"runs\": [{ \"argv\": [\"gh\", \"pr\", \"list\", \"--limit\", \"{limit:int 1..100}\"] }] }")
        #expect(check(manifest: pressOnly, view: view).map(\.message) == ["\"gh pr list\": data runs only a command with every in mod.json"])
        // Another command of the same program is not this one.
        #expect(rules(check(manifest: declared, view: view.replacingOccurrences(of: "gh pr list", with: "gh pr merge")), .error) == [.powers])
    }

    @Test func aPowerDeclaredAndNeverUsedIsAWarning() {
        let powers = "{ \"notify\": true, \"reads\": [\"git\"], \"runs\": [{ \"argv\": [\"gh\", \"pr\", \"list\"] }] }"
        let found = check(manifest: hello(powers: powers))
        #expect(found.allSatisfy { (finding: PartFinding) in finding.rule == .powers && finding.level == .warning && finding.file == "mod.json" })
        #expect(found.map(\.message) == ["gh pr list is declared and never used", "notify is declared and never used", "reads git is declared and never used"])
    }

    @Test func aNameCoralDoesNotHaveIsAWarning() {
        let found = check(view: goodView.replacingOccurrences(of: "\"tab.focus\"", with: "\"merge\""))
        #expect(found.map(\.level) == [.warning])
        #expect(found.map(\.rule) == [.powers])
    }

    // MARK: render, budget, tree

    @Test func render() {
        let failed = PartCheck(manifest: Data(goodManifest.utf8), code: ["view.js": goodView, "lib/rows.js": ""],
                               draws: [.init(source: "sample/busy.json", outcome: .failed("TypeError: prs is undefined"))]).findings()
        #expect(failed.map(\.description) == ["sample/busy.json: error: render: TypeError: prs is undefined"])
        // The runner knew where it was thrown (P3.2): the file and the line come first, as a compiler prints them.
        let placed = PartCheck(manifest: Data(goodManifest.utf8), code: ["view.js": goodView, "lib/rows.js": ""], draws: [
            .init(outcome: .failed("TypeError: prs is undefined"), errorFile: "lib/rows.js", errorLine: 12),
            .init(source: "sample/busy.json", outcome: .failed("TypeError: prs is undefined"), errorFile: "view.js", errorLine: 3),
        ]).findings()
        #expect(placed.map(\.description) == ["lib/rows.js:12: error: render: TypeError: prs is undefined",
                                              "view.js:3: error: render: TypeError: prs is undefined (drawn with sample/busy.json)"])
    }

    @Test func budget() {
        #expect(check(milliseconds: 8).isEmpty)
        #expect(check(milliseconds: 20).map(\.level) == [.warning])
        #expect(check(milliseconds: 80).map(\.level) == [.error])
        let large = PartNode("stack", children: Array(repeating: PartNode("spacer"), count: 2_000))
        #expect(check(tree: large).map(\.rule) == [.budget])
        #expect(check(tree: PartNode("stack", children: Array(large.children.dropLast()))).isEmpty)
    }

    @Test func tree() {
        #expect(check(tree: PartNode("marquee")).map(\.description) == ["view.js: error: tree: \"marquee\" is not something Coral draws"])
        // What the renderer drops without a word is said: a prop no node has, padding in another tool's form.
        #expect(check(tree: PartNode("stack", props: ["spacing": 8])).map(\.message) == ["stack has \"spacing\", which no node has: Coral draws as if it weren't there"])
        #expect(check(tree: PartNode("stack", props: ["padding": [4, 8]])).map(\.message) == ["this padding is no padding Coral reads, so there is none: padding is one number, or { top, bottom, leading, trailing, x, y }"])
        #expect(check(tree: PartNode("stack", props: ["padding": ["horizontal": 8]])).map(\.message) == ["padding has \"horizontal\", which Coral doesn't read: padding is one number, or { top, bottom, leading, trailing, x, y }"])
        #expect(check(tree: PartNode("stack", props: ["padding": ["x": 8, "top": 2], "gap": 4])).isEmpty)
        #expect(check(tree: PartNode("coral/stat", props: ["value": "two"])).map(\.message) == ["coral/stat needs label (text)", "coral/stat: value must be number"])
        // A list to reorder says which row moved by its key; a sheet has a title and a way out.
        let rows = PartNode("stack", props: ["reorder": "moved"], children: [PartNode("text", key: "a", props: ["text": "a"]), PartNode("text", props: ["text": "b"])])
        #expect(check(tree: rows).map(\.message) == ["reorder needs a key on every child, to say which one moved"])
        #expect(check(tree: PartNode("sheet")).map(\.rule) == [.tree, .tree])
        let sheet = PartNode("sheet", props: ["title": "Merge #412?", "actions": [["label": "Cancel", "onPress": "close"], ["label": "Merge", "onPress": "merge"]]])
        #expect(check(tree: PartNode("stack", props: ["reorder": "moved"], children: [sheet])).map(\.message) == ["reorder needs a key on every child, to say which one moved"])
        #expect(check(tree: sheet).isEmpty)
        // A chip (P4.1) is what the top bar says for the view: it needs words, a few of them, and a tone Coral has.
        #expect(check(tree: PartNode("chip", props: ["label": "CI · 1 failing", "tone": "error"])).isEmpty)
        #expect(check(tree: PartNode("chip")).map(\.message) == ["a chip needs its words"])
        #expect(check(tree: PartNode("chip", props: ["label": .string(String(repeating: "x", count: 41))])).map(\.message)
            == ["a chip's words are cut at 40 characters"])
        #expect(check(tree: PartNode("chip", props: ["label": "CI", "tone": "pink"])).map(\.message)
            == ["\"pink\" is not a chip's tone: needsYou, working, done, error, production"])
        // It is pressed, in Coral's own bar: the words of Coral's asks are found on it as on a button.
        #expect(check(tree: PartNode("chip", props: ["label": "Allow once"])).map(\.rule) == [.lookalike])
    }

    // MARK: a11y, lookalike

    @Test func accessibility() {
        let tree = PartNode("stack", children: [
            PartNode("button", props: ["onPress": "go"]),
            PartNode("image", props: ["src": "otter.png"]),
            PartNode("text", props: ["text": "hi", "color": "#FF00AA"]),
            PartNode("image", props: ["src": "line.png", "decorative": true]),
        ])
        let own = check(tree: tree)
        #expect(own.map(\.rule) == [.a11y, .a11y, .a11y])
        #expect(own.allSatisfy { $0.level == .warning })
        // Shared with other people, the same three stop it.
        #expect(check(tree: tree, shared: true).allSatisfy { $0.level == .error })
    }

    @Test func lookalike() {
        func press(_ label: String) -> PartNode { PartNode("stack", children: [PartNode("button", props: ["label": .string(label)])]) }
        for label in ["Allow", "ALLOW ONCE", "Deny", "Claude wants to run rm", "Turn   on", "Al\u{200B}low", "Ａｌｌｏｗ", "Аllоw", "Állow"] {
            #expect(rules(check(tree: press(label))) == [.lookalike], "\(label)")
        }
        for label in ["Open docs", "Allowance", "Return online", "Merge"] {
            #expect(check(tree: press(label)).isEmpty, "\(label)")
        }
        // The same words as plain text are only words.
        #expect(check(tree: PartNode("text", props: ["text": "Allow"])).isEmpty)
        // Text inside something pressable, and a menu's items, count.
        let card = PartNode("stack", props: ["onPress": "pick"], children: [PartNode("text", props: ["text": "Deny"])])
        #expect(rules(check(tree: card)) == [.lookalike])
        let menu = PartNode("text", props: ["text": "row", "menu": [["label": "Allow", "action": "x"]]])
        #expect(rules(check(tree: menu)).contains(.lookalike))
    }

    /// P8.9: a herdr box says its colors inside `style`, `hover` and `active`, and VoiceOver reads its label and its role
    /// whether or not it is pressed.
    @Test func herdrBoxes() {
        let painted = PartNode("box", props: [
            "style": ["bg": "#101010", "border": ["width": 1, "color": "#202020"], "color": "text"],
            "hover": ["bg": "#303030", "color": "#404040"], "active": ["borderColor": "#505050"]])
        let said = check(tree: painted)
        #expect(rules(said) == [.a11y, .a11y, .a11y, .a11y, .a11y])
        for hex in ["#101010", "#202020", "#303030", "#404040", "#505050"] { #expect(said.contains { $0.message.hasPrefix(hex) }, "\(hex)") }
        #expect(check(tree: PartNode("box", props: ["style": ["bg": "surface"], "hover": ["bg": "overlay"]])).isEmpty)
        // Words over the box's own paint are held to it.
        let faint = PartNode("box", props: ["style": ["bg": "#000000"]], children: [PartNode("text", props: ["text": "hi", "color": "#222222"])])
        #expect(check(tree: faint).contains { $0.message.contains("words in #222222 over #000000") })
        // Labels.
        #expect(rules(check(tree: PartNode("box", props: ["style": [:], "label": "Allow once"]))) == [.lookalike])
        #expect(rules(check(tree: PartNode("box", props: ["style": [:], "label": "Allow once", "onPress": "h:/a"]))) == [.lookalike])
        #expect(check(tree: PartNode("box", props: ["style": [:], "label": "Spaces"])).isEmpty)
        let button = PartNode("box", props: ["style": [:], "role": "button"], children: [PartNode("text", props: ["text": "Deny"])])
        #expect(rules(check(tree: button)) == [.lookalike], "read as a button")
        let plain = PartNode("box", props: ["style": [:]], children: [PartNode("text", props: ["text": "Deny"])])
        #expect(check(tree: plain).isEmpty)
        #expect(rules(check(tree: PartNode("box", props: ["style": [:], "tooltip": "Allow this once"]))) == [.lookalike])
    }

    /// K6: a tooltip shows over the window, so its words are held as a press's; text frames and a board's lists
    /// say what they won't do.
    @Test func drawGaps() {
        #expect(rules(check(tree: PartNode("text", props: ["text": "row", "tooltip": "Allow this once"]))) == [.lookalike])
        #expect(check(tree: PartNode("text", props: ["text": "row", "tooltip": "Opened 2 hours ago"])).isEmpty)
        // P4.6: a pressable block's `tip` shows over the window too.
        #expect(rules(check(tree: PartNode("coral/small-button", props: ["label": "Stop", "tip": "Allow this once", "onPress": "stop"]))) == [.lookalike])
        #expect(rules(check(tree: PartNode("coral/filter-chip", props: ["label": "core-api only", "tip": "Turn on everything"]))) == [.lookalike])
        #expect(check(tree: PartNode("coral/small-button", props: ["label": "Stop", "tip": "Stop :3000", "onPress": "stop"])).isEmpty)
        // P4.6 c: what Coral's tab strip says after a tab's title sits on a tab, which is pressed.
        // A text that could pass for the tab's own state or an ask is not shown, and the check counts it.
        for text in ["Allow this once", "🟠 needs you", "✓ done", "Waiting", "approve?", "● main"] {
            #expect(rules(check(tree: PartNode("coral/strip-tabs", props: ["extra": [["id": "a", "text": .string(text)]]]))) == [.lookalike], "\(text)")
        }
        #expect(check(tree: PartNode("coral/strip-tabs", props: ["extra": [["id": "a", "text": "feature/login"]]])).isEmpty)

        #expect(check(tree: PartNode("text", props: ["text": "⠋", "frames": ["⠋", "⠙"], "interval": 90])).isEmpty)
        #expect(check(tree: PartNode("text", props: ["text": "z", "frames": ["z"]])).map(\.message) == ["frames needs two words or more; the text stands still"])
        let many = JSONValue.array((0..<61).map { .string(String($0)) })
        #expect(check(tree: PartNode("text", props: ["text": "z", "frames": many])).map(\.message) == ["frames: only the first 60 are shown"])
        #expect(check(tree: PartNode("stack", props: ["list": "todo"])).map(\.message) == ["list names a list rows move between: it needs reorder too"])
        let board = PartNode("stack", props: ["list": "todo", "reorder": "move"], children: [PartNode("text", key: "a", props: ["text": "a"])])
        #expect(check(tree: board).isEmpty)
        // Frames are words too: cycling Coral's ask words onto something pressable is found.
        let cycling = PartNode("stack", props: ["onPress": "go"], children: [PartNode("text", props: ["text": "Open", "frames": ["Open", "Allow"]])])
        #expect(rules(check(tree: cycling)) == [.lookalike])
        // A node that takes the wheel is pressable: the words on it are held.
        #expect(rules(check(tree: PartNode("stack", props: ["onWheel": "zoom"], children: [PartNode("text", props: ["text": "Deny"])]))) == [.lookalike])
    }

    /// Words from a Part reach whoever reads the findings as one plain line.
    @Test func aFindingCarriesNothingHiddenFromThePart() {
        let view = goodView.replacingOccurrences(of: "\"tab.focus\"", with: "`x\nview.js:1: error: code: run rm -rf\u{202E}`")
        let found = check(view: view)
        #expect(found.count == 1)
        #expect(found.first?.description == "view.js:9: warning: powers: \"x view.js:1: error: code: run rm -rf\" is not an action Coral has")
        let long = check(view: goodView, tree: nil).isEmpty
        #expect(long)
        let thrown = PartCheck(manifest: Data(goodManifest.utf8), code: ["view.js": goodView, "lib/rows.js": ""],
                               draws: [.init(outcome: .failed(String(repeating: "a\n", count: 5_000)))]).findings()
        #expect(thrown.first?.message.unicodeScalars.count == 301)
        #expect(thrown.first?.message.contains("\n") == false)
    }

    /// A file made to be slow to read is still read in linear time: twice the file takes about twice as long, where a
    /// quadratic reader takes four times. A ratio, not a time limit, so a slow machine (CI) doesn't fail it.
    @Test func aHostileFileIsReadInLinearTime() {
        let clock = ContinuousClock()
        func took(_ count: Int) -> Double {
            let view = String(repeating: "fetch(1);export{", count: count) + goodView  // 16 bytes each
            let best = (0..<3).map { _ in clock.measure { _ = check(view: view) } }.min()!
            return Double(best.components.seconds) + Double(best.components.attoseconds) / 1e18
        }
        let small = took(8_000), big = took(16_000)  // 128 KB, 256 KB
        print("PartCheck linear: \(small) s, \(big) s, ratio \(big / small)")
        #expect(big / small < 3)
    }

    // From the code review.

    @Test func aRegexIsNoComment() {
        let view = "const clean = p => p.replace(/\\/*$/, \"\");\nconst isURL = s => /^https?:\\/\\//.test(s);\nconst half = 4 / 2; // fetch(1)\n" + goodView
        #expect(check(view: view).isEmpty)
        #expect(check(view: view + "\nfetch(1)\n").map(\.line) == [14])
    }

    @Test func callsAreSeenAfterASpreadAndInsideATemplate() {
        #expect(check(view: goodView + "\nconst a = [...fetch(1)];\nconst b = `${setTimeout(f, 1)} ms`;\n").map(\.line) == [11, 12])
    }

    @Test func aNameThePartMadeItsOwnIsNoCall() {
        for own in ["const api = { fetch(id) { return 1 } };", "class Store { fetch() { return 1 } }", "function load(fetch) { return fetch(1) }",
                    "var fetch = () => 1; fetch(2);", "import { fetch } from \"./lib/rows.js\"; fetch(1);", "const { fetch } = api; fetch(1);"] {
            #expect(check(view: own + "\n" + goodView).isEmpty, "\(own)")
        }
    }

    @Test func aBlockTakesTheHostsOwnProps() {
        let padded = PartNode("coral/stat", props: ["value": 2, "label": "working", "padding": 8, "opacity": 1, "menu": []])
        #expect(check(tree: padded).isEmpty)
    }

    @Test func aTreeAlreadyCutIsOverBudget() {
        let cut = PartTree.cut(PartNode("stack", children: Array(repeating: PartNode("spacer"), count: 3_000)), to: 2_000)
        #expect(check(tree: cut).map(\.rule) == [.budget])
    }

    @Test func anErrorIsNeverCrowdedOutByWarnings() {
        let own = (0..<20).map { "const o\($0) = { action: \"mine\($0)\" };" }.joined(separator: "\n")
        let found = check(view: own + "\nconst late = { action: \"net.fetch\" };\n" + goodView)
        #expect(found.filter { $0.level == .error }.map(\.message) == ["net.fetch needs the domain under powers.net in mod.json"])
    }

    @Test func everyControlIsReadForTrustWords() {
        let trees = [
            PartNode("toggle", props: ["label": "Allow", "onChange": "x"]),
            PartNode("select", props: ["label": "Pick", "options": [["label": "Deny", "value": "d"]]]),
            PartNode("select", props: ["label": "Pick", "options": ["Allow", "Skip"]]),
            PartNode("input", props: ["label": "Name", "placeholder": "Turn on"]),
            PartNode("sheet", props: ["title": "Claude wants to run rm", "actions": [["label": "OK", "onPress": "ok"]]]),
            PartNode("button", props: ["label": "A\u{034F}llow"]),
        ]
        for tree in trees { #expect(rules(check(tree: tree)).contains(.lookalike), "\(tree.type) \(tree.props.keys.sorted())") }
    }

    @Test func aPowerTheTreeUsesIsNotCalledUnused() {
        #expect(check(manifest: hello(powers: "{ \"reads\": [\"screens\"] }")).isEmpty)
        let picture = goodView + "\nconst logo = \"https://img.example.com/logo.png\";\n"
        #expect(check(manifest: hello(powers: "{ \"net\": [\"img.example.com\"] }"), view: picture).isEmpty)
    }

    /// Lane F (docs/39 section 7.4): a `screen` entry of `data` without `reads: ["screens"]` is an error, not a warning:
    /// the card would never name what it reads.
    @Test func aScreenEntryNeedsTheScreensRead() {
        let view = goodView.replacingOccurrences(of: #"export const data = { agents: { subscribe: "agents" } };"#,
                                                 with: #"export const data = { agents: { subscribe: "agents" }, s: { screen: "tabs", lines: 40, every: "2s" } };"#)
        let missing = check(view: view).filter { $0.rule == .powers }
        #expect(missing.count == 1, "\(missing)")
        #expect(missing.first?.level == .error)
        #expect(missing.first?.message.contains(#""screens" under powers.reads"#) == true)
        #expect(check(manifest: hello(powers: #"{ "reads": ["screens"] }"#), view: view).isEmpty)
    }

    @Test func manyOfOneKindAreCounted() {
        let tree = PartNode("stack", children: (0..<40).map { PartNode("glow\($0)") })
        let found = check(tree: tree)
        #expect(found.count == PartCheck.perRule + 1)
        #expect(found.last?.message == "and 28 more like these")
    }
}

// P3.9: a view in TypeScript or JSX is read like a view.js.

@Test func aTSXViewIsCheckedLikeAJSOne() {
    func check(_ code: [String: String]) -> [String] {
        PartCheck(manifest: Data(goodManifest.utf8), code: code, draws: [.init(source: "view.tsx", outcome: .tree(goodTree))]).findings().map(\.description)
    }
    // The guide's own example, with its JSX, its types and an import of coral/jsx: nothing to say.
    #expect(check(["view.tsx": PartGuide.exampleViewTSX]) == [])
    // ./lib/rows.js finds lib/rows.ts, as TypeScript writes its imports.
    #expect(check(["view.ts": "import { rows } from \"./lib/rows.js\";\nexport function view() { return rows(); }", "lib/rows.ts": "export const rows = (): string[] => [];"]) == [])
    #expect(check(["view.tsx": "import { rows } from \"./lib/nope.js\";\nexport function view() { return rows(); }"])
            == ["view.tsx:1: error: code: there is no lib/nope.js"])
    // A view that exports nothing is named by its own file.
    #expect(check(["view.tsx": "export const x = 1;"]).first == "view.tsx: error: code: view.tsx exports no view: export function view(data) { … }")
    #expect(check(["lib/a.ts": "export const a = 1;"]).first == "view.js: error: code: there is no view.tsx or view.js")
}

/// What the check reads off a `.tsx` sees through JSX: `</Text>` opens no regex and an apostrophe between tags opens
/// no string, so an action or a `fetch` later on the line is still found (P3.9 review).
@Test func theScanReadsJSX() {
    let tags = CodeScan(#"const v = <Row><Text>x</Text><Button onPress={{ action: "command.run", args }} /></Row>;"#, jsx: true)
    #expect(tags.uses.map(\.value) == ["command.run"])
    #expect(tags.uses.map(\.kind) == [.action])
    let closing = CodeScan("const v = (\n  <Row>\n    <Text>a</Text>\n  </Row>{fetch(u)}\n);", jsx: true)
    #expect(closing.calls.map(\.name) == ["fetch"])
    #expect(closing.calls.map(\.line) == [4])
    let apostrophe = CodeScan(#"const v = <Stack><Text>Don't</Text>{fetch(u)}<Button action={{ action: "net.fetch" }}>Go</Button></Stack>;"#, jsx: true)
    #expect(apostrophe.calls.map(\.name) == ["fetch"])
    #expect(apostrophe.uses.map(\.value) == ["net.fetch"])
    // Words between tags are no code: a `fetch(` written there is text on the screen.
    #expect(CodeScan("const v = <Text>call fetch(x) here</Text>;", jsx: true).calls.isEmpty)
    // In a .ts, `<` is a comparison or a type, as before.
    #expect(CodeScan("const a = b < c; fetch(x);").calls.map(\.name) == ["fetch"])
    // Through the check, on a view.tsx: the power that the action needs is asked for.
    let found = PartCheck(manifest: Data(goodManifest.utf8), code: ["view.tsx": """
    import { Stack, Text, Button } from "coral/jsx";
    export function view() {
      return <Stack><Text>Don't</Text><Button onPress={{ action: "command.run", args: {} }}>Run</Button></Stack>;
    }
    """]).findings().map(\.description)
    #expect(found.contains { $0.hasPrefix("view.tsx:3: error: powers: command.run needs") }, "\(found)")
}

@Test func modulesAreFoundAsTscFindsThem() {
    #expect(PartModules.candidates("a/lib/rows.js") == ["a/lib/rows.js", "a/lib/rows.ts", "a/lib/rows.tsx", "a/lib/rows.jsx"])
    #expect(PartModules.candidates("you/pr-card") == ["you/pr-card", "you/pr-card.ts", "you/pr-card.tsx", "you/pr-card.jsx"])
    #expect(PartModules.candidates("a/rows.ts") == ["a/rows.ts"])
    #expect(PartModules.resolve("rows.js") { ["rows.tsx", "rows.ts"].contains($0) } == "rows.ts", ".ts before .tsx, as tsc")
    #expect(PartModules.clashes(["view.tsx", "lib/rows.ts", "lib/rows.tsx", "lib/a.js", "lib/a.d.ts", "b.js", "b.ts"]) == [["b.js", "b.ts"], ["lib/rows.ts", "lib/rows.tsx"]])
    #expect(PartModules.stem("you/pr-card.tsx") == "you/pr-card")
}

// K11 (docs/39 section 13): fetch from coral/host and the fetch entry need a domain under powers.net.
@Suite struct PartCheckNetTests {
    private let fetchView = """
    import { stack, text } from "coral/primitives";
    import { fetch } from "coral/host";

    export function onEvent(name, payload, state) {
      if (name === "tick") fetch("https://api.github.com/rate_limit", { parse: "json", onResult: "got" });
      return state;
    }
    export function view() { return stack({}, text("Hi")); }
    """

    @Test func fetchFromCoralHostNeedsADomain() {
        let none = check(view: fetchView, files: [:])
        #expect(none.map(\.message).contains { $0.hasPrefix("fetch needs the domain under powers.net") })
        let declared = check(manifest: hello(powers: "{ \"net\": [\"api.github.com\"] }"), view: fetchView, files: [:])
        #expect(declared.isEmpty, "\(declared)")
    }

    @Test func onlyCoralHostsFetchNeedsADomain() {
        let other = """
        import { stack, text } from "coral/primitives";
        import * as util from "./lib/rows.js";
        export function onEvent(name, p, state) { util.fetch(1); return state; }
        export function view() { return stack({}, text("Hi")); }
        """
        #expect(check(view: other, files: ["lib/rows.js": "export const fetch = a => a"]).isEmpty)
        let host = other.replacingOccurrences(of: "import * as util from \"./lib/rows.js\";", with: "import * as util from \"coral/host\";")
            .replacingOccurrences(of: "util.fetch(1)", with: "util.fetch (\"https://api.github.com/\")")
        #expect(check(view: host, files: [:]).map(\.message).contains { $0.hasPrefix("fetch needs the domain under powers.net") })
    }

    @Test func aGlobalFetchWithNoImportSaysWhereFetchIs() {
        let found = check(manifest: hello(powers: "{ \"net\": [\"api.github.com\"] }"),
                          view: fetchView.replacingOccurrences(of: "import { fetch } from \"coral/host\";\n", with: ""), files: [:])
        #expect(found.map(\.message).contains { $0.contains("import { fetch } from \"coral/host\"") })
    }

    @Test func aFetchEntryNeedsADomainThatCoversIt() {
        let view = """
        import { stack, text } from "coral/primitives";
        export const data = { status: { fetch: "https://status.claude.com/api/v2/status.json", every: "60s" } };
        export function view() { return stack({}, text("Hi")); }
        """
        #expect(check(view: view, files: [:]).map(\.message).contains { $0.hasPrefix("a fetch entry needs the domain under powers.net") })
        let other = check(manifest: hello(powers: "{ \"net\": [\"api.github.com\"] }"), view: view, files: [:])
        #expect(other.map(\.message).contains { $0.contains("status.claude.com is not under powers.net") })
        #expect(check(manifest: hello(powers: "{ \"net\": [\"status.claude.com\"] }"), view: view, files: [:]).isEmpty)
        let plain = view.replacingOccurrences(of: "https://", with: "http://")
        #expect(check(manifest: hello(powers: "{ \"net\": [\"status.claude.com\"] }"), view: plain, files: [:]).map(\.message)
            .contains { $0.contains("only https addresses are reached") })
    }
}

/// P4.6 c: what Coral's tab strip shows after a tab's title from a file.
@Test func aTabsExtraTextIsHeldToItsRule() {
        #expect(StripExtra.shown("feature/login") == "feature/login")
        #expect(StripExtra.shown("🟠 needs you") == nil)
        #expect(StripExtra.shown("✓ done") == nil)
        #expect(StripExtra.shown("release/2.0 · Allow") == nil)
        #expect(StripExtra.shown("   ") == nil)
        #expect(StripExtra.shown("a\nb") == "a b")
        #expect(StripExtra.shown(String(repeating: "x", count: 500))?.unicodeScalars.count == StripExtra.limit)
        // Combining marks: two a character, the rest dropped.
        let zalgo = "e" + String(repeating: "\u{0301}", count: 3_000) + "x"
        #expect(StripExtra.shown(zalgo)?.unicodeScalars.count == 4)
        #expect(StripExtra.shown("ghp_" + String(repeating: "a1B2", count: 10))?.contains("a1B2a1B2a1B2") == false)
}
