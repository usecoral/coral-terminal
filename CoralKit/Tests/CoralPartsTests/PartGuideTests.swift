import CoralKit
import Foundation
import Testing
@testable import CoralParts

// P3.1: the guide, the types and the skill name every primitive, block and command, from the lists
// the renderer, the runner and the check use.

private let host = PartGuide.Host(folder: "/Users/me/Library/Application Support/Coral Terminal/Config", show: "Open it from the menu.",
                                  command: "/Applications/Coral Terminal.app/Contents/Helpers/coral-terminal",
                                  callMs: 50, loadMs: 500, memoryMB: 32, files: 64, sourceKB: 512, stateKB: 256, pictures: 32, pictureMB: 2)
private let guide = PartGuide.agentsMarkdown(host)
private let types = PartGuide.types()
private let skill = PartGuide.skill(folder: host.folder, command: "/Applications/Coral Terminal.app/Contents/Helpers/coral-terminal")

@Test func theGuideNamesEveryPrimitiveWithHowItIsCalled() {
    for primitive in PartPrimitive.allCases {
        #expect(guide.contains("- `\(PartGuide.element(primitive))` · `\(PartGuide.signature(primitive))`"), "\(primitive.rawValue)")
        #expect(types.contains("export function \(primitive.rawValue)("), "\(primitive.rawValue)")
        // Its element in coral/jsx too (P3.9).
        #expect(types.contains("export function \(PartGuide.elementName(primitive))(props: P.\(primitive.propsType)"), "\(primitive.rawValue)")
        #expect(types.contains("export interface \(primitive.propsType) extends Box {"), "\(primitive.rawValue)")
        for prop in primitive.spec.props {
            #expect(guide.contains("`\(prop.name)`"), "\(primitive.rawValue).\(prop.name)")
            #expect(types.contains("    \(prop.name)?: \(prop.type);"), "\(primitive.rawValue).\(prop.name)")
        }
    }
}

@Test func theGuideNamesEveryBlockWithItsInputs() throws {
    #expect(CoralBlocks.all.count == CoralBlocks.catalog.names.count)
    for block in CoralBlocks.all {
        let export = try #require(CoralBlocks.exportName(block.name), "\(block.name)")
        #expect(guide.contains("- `\(export)` from `\"\(block.name)\"`"), "\(block.name)")
        #expect(types.contains("declare module \"\(block.name)\" {"), "\(block.name)")
        #expect(types.contains("export function \(export)(props: \(export)Props"), "\(block.name)")
        for (input, type) in block.inputs {
            #expect(guide.contains("\(input): \(type)"), "\(block.name).\(input)")
            #expect(types.contains("    \(input)\(type.optional ? "?" : ""): \(PartGuide.typescript(type));"), "\(block.name).\(input)")
        }
    }
}

@Test func theGuideAndTheSkillNameEveryCommand() {
    #expect(!PartGuide.commands.isEmpty)
    for command in PartGuide.commands {
        // By the build's own full path, as one shell word: an agent in any terminal can paste the line.
        #expect(guide.contains("- `'\(host.command)' mods \(command.usage)`"), "\(command.usage)")
        #expect(skill.contains("- `'\(host.command)' mods \(command.usage)`"), "\(command.usage)")
    }
    // The loop (P3.2): each of its commands is in the steps an agent follows, not only in the list under them.
    for word in ["status", "check", "shot", "logs"] {
        #expect(PartGuide.commands.contains { $0.word == word }, "\(word)")
        #expect(guide.contains("`'\(host.command)' mods \(word) <id>`"), "\(word)")
    }
    #expect(skill.contains("mods status <id>`") && skill.contains("mods check <id>`") && skill.contains("mods shot <id>`"))
    #expect(Set(PartGuide.commands.map(\.word)).count == PartGuide.commands.count, "told apart by their first word")
}

/// A config folder that isn't the build's own (Debug) goes with every command the skill prints, as one shell word.
@Test func aNamedFolderGoesWithEveryCommand() {
    let named = PartGuide.skill(folder: "/tmp/my run/Config", command: "/usr/local/bin/coral-terminal", namesFolder: true)
    for command in PartGuide.commands {
        #expect(named.contains("- `/usr/local/bin/coral-terminal mods --folder '/tmp/my run/Config' \(command.usage)`"), "\(command.usage)")
    }
    #expect(!skill.contains("--folder"))
}

@Test func theGuideNamesWhatAnyNodeCarriesAndEveryToken() {
    // One list of what the host reads around a node: the check's.
    #expect(PartGuide.box.map(\.name) == PartCheck.boxProps)
    for prop in PartGuide.box {
        #expect(guide.contains("`\(prop.name)`"), "\(prop.name)")
        #expect(types.contains("    \(prop.name)?: \(prop.type);"), "\(prop.name)")
    }
    for word in PartGuide.colorTokens + PartGuide.textStyles + PartGuide.weights {
        #expect(guide.contains("`\(word)`"), "\(word)")
        #expect(types.contains("\"\(word)\""), "\(word)")
    }
    for word in PartGuide.loopProperties + PartGuide.transitions + PartGuide.pointerKinds { #expect(types.contains("\"\(word)\""), "\(word)") }
    for field in PartGuide.data + PartGuide.agentFields {
        #expect(guide.contains("`\(field.name)`"), "\(field.name)")
        #expect(types.contains("    \(field.name): \(field.type);"), "\(field.name)")
    }
    for word in PartCheck.trustWords { #expect(guide.lowercased().contains("\"\(word)\""), "\(word)") }
    for name in PartCheck.unavailable.keys { #expect(guide.contains(name), "\(name)") }
}

/// Lane F (docs/39 section 7): the guide says how a view reads its project's terminals and what it never gets.
@Test func theGuideSaysHowToReadTheTerminals() {
    #expect(guide.contains("## Terminals' screens"))
    #expect(guide.contains(#"`"reads": ["screens"]`"#))
    #expect(guide.contains("Read this project's terminals"))
    for words in ["hidden while a password is typed", "not drawn yet", "32 KB a tab", "`every` 2 s at least", "Another project's tab is an error",
                  "Nothing is scrubbed", "power log"] {
        #expect(guide.contains(words), "\(words)")
    }
    #expect(!guide.contains("**Terminals' screens.**"), "no longer under Not in this build yet")
    #expect(types.contains("type Screens = Record<string, { text: string; lines: number; at: string; cut: boolean } | { error: string }>"))
}

/// K10+ (docs/39 section 16): the guide says how a mod sends its own text to an agent, and that Coral asks every time.
@Test func theGuideSaysHowToSendTextToAnAgent() {
    #expect(guide.contains("## Sending text to an agent"))
    for words in [#"`run("agent.send", { tab, text }, { onResult })`"#, #"`"agents": ["send"]`"#, "Coral shows its own ask every time",
                  "nothing goes before the person's Send", "never a Terminal", "32 KB", "no `enter` or `keys`", #"`hc send <terminal> "text"`"#] {
        #expect(guide.contains(words), "\(words)")
    }
    #expect(types.contains("interface AgentSend { tab: string; text: string }"))
}

@Test func theGuideSaysWhereAndWhatThisBuildHoldsAPartTo() {
    #expect(guide.contains(host.folder + "/"))
    #expect(guide.contains(host.show))
    #expect(guide.contains("50 ms for one call"))
    #expect(guide.contains("64 files and 512 KB"))
    #expect(guide.contains("\(PartTreeLimits().nodes) nodes"))
    #expect(guide.contains("\"api\": \(PartsAPI.current)"))
    // Short enough to read whole before writing anything. TSX first with JavaScript beside it (P3.9) cost 8 lines;
    // commands, live data and the view tick (P2.8) 15 and 2.9 KB; K6 (tooltip, wheel, frames, a board's lists) about 300 bytes;
    // the recipe lines and a line per gallery lane not served yet (docs/39 sections 9, 10.2) 7 lines and 1.6 KB;
    // kept and shared state (K4, Lane C) 6 lines and 700 bytes; Coral's actions from a view (Lane B, docs/39 section 3)
    // 8 lines and 1.9 KB; Lane E's "Files" section, less its not-yet line, 5 lines and 1 KB; Lane F's "Terminals' screens",
    // less its not-yet line, 6 lines and 800 bytes; Lane D's key commands, less its not-yet line, 6 lines and 1 KB;
    // Lanes A and A2's projects, tabs, per-tab and every-project runs (docs/39 section 2), less their not-yet line, 9 lines
    // and 1.4 KB; K9's "Notices and sounds" (docs/39 section 11) 10 lines and 1.7 KB; K3+'s herdr names and what is left
    // out (docs/39 "As built (K3+)") 3 lines and 2 KB; I3's marks and sends 6 lines and 1.5 KB; K10's "Starting agents"
    // and `app.agents` (docs/39 section 12) 7 lines and 1.7 KB; K11's "The network" (docs/39 section 13) 8 lines and 2.3 KB;
    // K10+'s "Sending text to an agent" (docs/39 section 16) 8 lines and 1.3 KB; K13's editor (its primitive and its event, docs/39 section 15) 2 lines and 500 bytes; K8's "Agents' conversations and usage" (docs/39 section 14) 8 lines and 1.8 KB.
    // K12a's "Machines" (docs/39 "As built (K12a)") 7 lines and 1 KB; K3++'s actions 1 line and 700 bytes; K14's "Asking a model" (docs/39 section 18) 7 lines and 1.5 KB.
    // Put away (`tab.settle`, `tab.unsettle`, a tab's `settled` and `settledAt`) 500 bytes. K3+++'s text size, feedback and
    // find (`app.zoom_*`, `app.feedback`, `terminal.search`) 1 line and 700 bytes. P4.6's four blocks of Coral's own
    // Running servers and the line on their children and presses, 5 lines and 1,038 bytes (measured). P4.6's two blocks
    // of Coral's own tab strip and the line saying they draw only there, 3 lines and 545 bytes (measured).
    // P3.10's three drawing rules (a loop's rest, a loop's padding, words on a fill), 3 lines; its three blocks, 3.
    // V1.4's "SVG pictures", 4 lines. The line sending an agent to CORAL.md first (2026-11-19), 2 lines and 400 bytes. Sharing from an agent (7428ca81, 6be173fe, 2026-11-19), 2 lines and 1,396 bytes (measured).
    // SW2's "Claude's working words" (docs/36 §6.2), 13 lines and 1.6 KB. A tab's `startedBy` and `startedTask`
    // (c3d411d6), 2 lines and 160 bytes. AS9's `tab.snooze`, `tab.wake` and `snoozedUntil`, 1 line and 500 bytes.
    #expect(guide.split(separator: "\n", omittingEmptySubsequences: false).count < 256 + 5 + 6 + 6 + 9 + 10 + 3 + 6 + 7 + 8 + 8 + 2 + 8 + 7 + 1 + 7 + 1 + 5 + 3 + 3 + 3 + 4 + 2 + 2 + 13 + 1)
    #expect(guide.utf8.count < 25_800 + 1_000 + 800 + 1_000 + 1_400 + 1_700 + 2_000 + 1_500 + 1_700 + 2_300 + 1_300 + 500 + 1_800 + 1_000 + 700 + 1_500 + 500 + 700 + 1_050 + 600 + 400 + 1_400 + 1_600 + 160 + 500)
}

/// The agent's kinds and states are the Agent row's own inputs, so a view can hand one to the other.
@Test func anAgentsFieldsFitTheAgentRow() throws {
    let row = try #require(CoralBlocks.catalog.block("coral/agent-row"))
    let fields = Dictionary(uniqueKeysWithValues: PartGuide.agentFields.map { ($0.name, $0.type) })
    #expect(fields["agent"] == PartGuide.typescript(try #require(row.inputs["agent"])))
    #expect(fields["status"] == "\"needsYou\" | \"working\" | \"done\" | \"idle\"")
}

@Test func blockInputTypesInTypeScript() throws {
    func ts(_ text: String) throws -> String { PartGuide.typescript(try #require(BlockInputType(text))) }
    #expect(try ts("text") == "string")
    #expect(try ts("number?") == "number")
    #expect(try ts("bool") == "boolean")
    #expect(try ts("initials") == "string")
    #expect(try ts("action?") == "Action")
    #expect(try ts("list<any>") == "unknown[]")
    #expect(try ts("pass|fail") == "\"pass\" | \"fail\"")
    #expect(try ts("list<pass|fail>") == "(\"pass\" | \"fail\")[]")
    #expect(try ts("list<list<text>>") == "string[][]")
}

@Test func aBlocksExportName() {
    #expect(CoralBlocks.exportName("coral/stat") == "Stat")
    #expect(CoralBlocks.exportName("coral/list-row") == "ListRow")
    #expect(CoralBlocks.exportName("coral/a-b-c-d") == "ABCD")
    for bad in ["coral/primitives", "you/pr-card", "coral/", "coral/List", "coral/a--b", "coral/a-b-c-d-e", "coral/1st", "coral/a/b", "coral/a.b"] {
        #expect(CoralBlocks.exportName(bad) == nil, "\(bad)")
    }
}

/// What the guide teaches passes Coral's own check: the example as written, drawn with its two blocks.
@Test func theGuidesExamplePassesTheCheck() throws {
    #expect(guide.contains(PartGuide.exampleManifest))
    #expect(guide.contains(PartGuide.exampleViewTSX))
    let manifest = try PartManifest.read(Data(PartGuide.exampleManifest.utf8))
    #expect(manifest.id == PartGuide.exampleID)
    #expect(manifest.powers.isEmpty)
    let tree = PartNode("stack", props: ["gap": 12, "padding": 16, "grow": true], children: [
        PartNode("row", props: ["gap": 8], children: [
            PartNode("text", props: ["text": "core-api", "style": "title"]), PartNode("spacer"),
            PartNode("toggle", props: ["label": "Working only", "value": false, "onChange": "flip"]),
        ]),
        PartNode("coral/agent-row", key: "t1", props: ["agent": "claudeCode", "status": "working", "name": "Claude 1", "place": "main", "line": "Fix the test"]),
        PartNode("coral/empty-state", props: ["title": "No agents", "line": "Start one in this project.", "compact": true]),
    ])
    let check = PartCheck(manifest: Data(PartGuide.exampleManifest.utf8), code: ["view.js": PartGuide.exampleView],
                          draws: [.init(outcome: .tree(tree), milliseconds: 1)], shared: true)
    #expect(check.findings() == [])
    // And as its view.tsx (P3.9).
    let tsx = PartCheck(manifest: Data(PartGuide.exampleManifest.utf8), code: ["view.tsx": PartGuide.exampleViewTSX],
                        draws: [.init(source: "view.tsx", outcome: .tree(tree), milliseconds: 1)], shared: true)
    #expect(tsx.findings() == [])
}

/// The command in the skill is pasted into a shell: a path is one quoted word, whatever is in it.
@Test func theSkillsCommandIsOneShellWord() {
    #expect(PartGuide.skill(folder: "/f", command: "/usr/local/bin/coral-terminal").contains("- `/usr/local/bin/coral-terminal mods --skill`"))
    #expect(PartGuide.skill(folder: "/f", command: "/A pp/$(touch x)/it's/coral-terminal").contains(#"- `'/A pp/$(touch x)/it'\''s/coral-terminal' mods --skill`"#))
}

@Test func theSkillSaysWhereTheFolderIsAndToReadTheGuideFirst() {
    #expect(skill.hasPrefix("---\nname: coral-terminal-window\ndescription: "))
    #expect(skill.contains("1. Read `\(host.folder)/CORAL.md` first: what Coral already does"))
    #expect(skill.contains("2. Read the guide: `\(host.folder)/AGENTS.md`"))
    #expect(skill.contains("`\(host.folder)/mods/<id>/`"))
    #expect(skill.contains("view.error"))
    #expect(skill.contains("Not in this build yet") && guide.contains("## Not in this build yet"))
    #expect(skill.hasSuffix("\n"))
    #expect(skill.split(separator: "\n", omittingEmptySubsequences: false).count < 40)
    #expect(skill.utf8.count < 6_000, "short: it is read on every request")
}

/// The house rules for words: no long dash, none of the soft words, and "mod" where the kind is named, as Claude Code
/// and herdr say it (M1): never "Part", `parts/`, `part.json` or "a view of yours".
@Test func theWordsKeepTheHouseRules() {
    for text in [guide, types, skill] {
        #expect(!text.contains("\u{2014}"))
        for word in ["calm", "peace of mind", "mindful"] { #expect(!text.lowercased().contains(word), "\(word)") }
        for old in ["Part", "parts/", "part.json", "\"part\"", "view of yours", "views of yours", " parts "] { #expect(!text.contains(old), "\(old)") }
    }
    #expect(guide.contains("Each folder is a mod") && skill.contains("mods/<id>/"))
}

@Test func everyKnownPropIsNamedOnce() {
    for primitive in PartPrimitive.allCases {
        let names = primitive.spec.props.map(\.name)
        #expect(Set(names).count == names.count, "\(primitive.rawValue)")
        // What any node carries is said once, not again on each primitive.
        #expect(Set(names).isDisjoint(with: PartCheck.boxProps), "\(primitive.rawValue)")
    }
    #expect(PartGuide.knownProps.isSuperset(of: ["text", "label", "src", "padding", "menu", "primary", "placeholder", "reorder"]))
}

/// P4.1: a build whose window has more than the pane says where a view can sit and how the layout file places it,
/// with the numbers the app hands in; one without says the pane is all there is.
@Test func theGuideSaysWhereAViewShowsOnlyWhenTheWindowHasPlaces() {
    let plain = PartGuide.agentsMarkdown(host)
    #expect(plain.contains("A mod shows in the right pane of a tab only"))
    #expect(!plain.contains("## Where it shows"))

    var placed = host
    placed.places = PartGuide.Places(layouts: ["coral", "tabs-on-top"], edited: "-edited", chosen: "layout.json", sidebarHeight: 40...480,
                                     sidebarHeightUnset: 220, chips: 3, chipWidth: 220...560, stripHeight: 20...48, stripHeightUnset: 28, strips: 4,
                                     panelWidth: 220...720, panelHeight: 80...600)
    let guide = PartGuide.agentsMarkdown(placed)
    #expect(guide.contains("## Where it shows"))
    #expect(!guide.contains("A mod shows in the right pane of a tab only"))
    #expect(guide.contains("`layouts/coral.json` and `layouts/tabs-on-top.json` are Coral's own"))
    // L9: every other file is a layout of the list, `layout.json` names the one in use, and an edit to Coral's own
    // lands in the list under another name.
    #expect(guide.contains("your edit lands in the list as `<name>-edited.json`, not in use"))
    #expect(guide.contains("Every other `layouts/<name>.json` is a layout in the person's list (⌃⇧L), called by its `\"title\"`"))
    #expect(guide.contains("`layout.json` names the one in use: `{ \"api\": 1, \"layout\": \"<name>\" }`"))
    #expect(guide.contains("`layouts/<name>.error`"))
    #expect(guide.contains("(40 to 480; 220 when left out)"))
    #expect(guide.contains("28 tall (`\"height\"` 20 to 48), 4 at most"))
    for slot in PartGuide.slots { #expect(guide.contains("`\"\(slot)\"`:"), "\(slot)") }
    // The slots a view's data may name are slots a manifest may name.
    #expect(Set(PartGuide.slots).isSubset(of: PartManifest.knownSlots))
    #expect(PartGuide.data.map(\.name) == ["project", "agents", "theme", "slot", "props"])
    #expect(guide.contains("view({ project, agents, theme, slot, props, state })"))
    #expect(!guide.contains("\u{2014}"))
    // Where it shows costs 18 lines: still short enough to read whole.
    // Lane E's "Files" 5 lines; Lane F's screens 6; Lane D's key commands 6; Lane A's projects and tabs 9; K9's notices 10;
    // K3+ 3; I3's marks and sends 6; K10's starting agents 7; K11's network 8; K10+'s sending text 8; K13's editor 2; K8's conversations and usage 8.
    // K12a's machines 7; K3++ 1; K14's asks 7; P4.6's blocks 5 lines and 1,038 bytes (measured); the tab strip's 3 and 545.
    // P3.10's drawing rules 3, its blocks 3. V1.4's SVG pictures 4. CORAL.md first, 2.
    // Sharing from an agent (7428ca81, 6be173fe) 2 lines and 1,396 bytes, `yours.open`'s props (de0c4f82) 500 (measured).
    // SW2's working words 13 lines and 1.6 KB.
    #expect(guide.split(separator: "\n", omittingEmptySubsequences: false).count < 276 + 5 + 6 + 6 + 9 + 10 + 3 + 6 + 7 + 8 + 8 + 2 + 8 + 7 + 1 + 7 + 1 + 5 + 3 + 3 + 3 + 4 + 2 + 2 + 13 + 1)
    // K6 (those and a stack's strip of tabs) cost about 550; Lane 0's recipe and not-yet lines 1.6 KB; Lane C's 700;
    // Lane B's actions 1.9 KB and 2 lines; Lane E's "Files" 1 KB; Lane F's screens 800 bytes; Lane D's key commands 1 KB;
    // Lane A's projects and tabs 1.4 KB; K9's notices 1.7 KB; K3+'s herdr names and what is left out 2 KB; I3's marks
    // and sends 1.5 KB; K10's starting agents 1.7 KB; K11's network 2.3 KB; K10+'s sending text 1.3 KB; K13's editor 500 bytes; K8's conversations and usage 1.8 KB.
    // K12a's machines 1 KB; K3++ 700 bytes; K14's asks 1.5 KB; Put away 500 bytes; K3+++ 700 bytes. `startedBy` and
    // `startedTask` (c3d411d6) 160 bytes. AS9's snooze 500 bytes and 1 line.
    #expect(guide.utf8.count < 28_300 + 1_000 + 800 + 1_000 + 1_400 + 1_700 + 2_000 + 1_500 + 1_700 + 2_300 + 1_300 + 500 + 1_800 + 1_000 + 700 + 1_500 + 500 + 700 + 1_050 + 600 + 1_400 + 500 + 1_600 + 160 + 500)
}

@Test func theChipIsAPrimitiveWithItsToneAndItsTypes() {
    #expect(PartPrimitive.chip.spec.form == .leading("label"))
    #expect(PartPrimitive.chip.spec.props.map(\.name) == ["tone"])
    #expect(PartGuide.knownProps.contains("tone"))
    #expect(PartGuide.types().contains("ChipProps"))
    #expect(Set(PartGuide.chipTones).isSubset(of: Set(PartGuide.colorTokens)))
}

// P3.9: TypeScript and JSX first.

@Test func theGuideTheTypesAndTheSkillShowTSXFirst() throws {
    let tsx = try #require(guide.range(of: "## view.tsx\n\n```tsx\n"))
    let js = try #require(guide.range(of: "Plain JavaScript works too"))
    #expect(tsx.lowerBound < js.lowerBound, "TSX first, then JavaScript")
    #expect(guide.contains(PartGuide.exampleViewTSX))
    #expect(guide.contains("`\(PartGuide.tsconfigFile)`"))
    #expect(skill.contains("`view.tsx`"))
    #expect(types.contains("declare module \"coral/jsx\" {"))
    #expect(types.contains("declare module \"coral/jsx-runtime\" {"))
    #expect(types.contains("    type Element = Node;"))
    // A block takes children in JSX.
    #expect(types.contains("export interface AgentRowProps extends Box {\n    /** What it holds, in JSX: <AgentRow>…</AgentRow>. */\n    children?: Child;"))
}

@Test func theTSConfigIsJSONThatChecksAgainstTheTypes() throws {
    let config = try #require(try JSONSerialization.jsonObject(with: Data(PartGuide.tsconfig().utf8)) as? [String: Any])
    let options = try #require(config["compilerOptions"] as? [String: Any])
    #expect(options["jsx"] as? String == "react-jsx")
    #expect(options["jsxImportSource"] as? String == "coral")
    #expect(options["lib"] as? [String] == ["ES2022"], "no DOM: fetch is no more a name in a mod than in the runner")
    #expect((config["include"] as? [String])?.contains(PartGuide.typesFile) == true)
}
