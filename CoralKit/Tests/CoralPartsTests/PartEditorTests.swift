import CoralKit
import Foundation
import Testing
@testable import CoralParts

// K13 (docs/39 section 15): the editor's limits, the shape it tells a mod, what `mods check` says about one, and its
// place in the guide and the types.

private let manifest = #"{ "id": "scratch", "name": "Scratch", "kind": "mod", "version": "1.0.0", "api": 1 }"#
private let view = """
import { editor } from "coral/primitives";
export const view = () => editor({ label: "Script", value: "", language: "ts", onChange: "edit", onSave: "save" });
"""

private func check(_ editor: PartNode) -> [PartFinding] {
    let draws = [PartCheck.Draw(outcome: .tree(PartNode("stack", children: [editor])))]
    return PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view], draws: draws).findings()
}

private func editor(_ props: [String: JSONValue]) -> PartNode { PartNode("editor", props: props) }

@Test func anEditorHoldsWellUnderWhatAnEventCarries() {
    // Its text as JSON, with the selection and a payload beside it, stays under the runner's 256 KB for an event.
    #expect(PartEditorSpec.escapedBytes + 8 * 1024 < 256 * 1024)
    #expect(PartEditorSpec.bytes <= PartEditorSpec.escapedBytes)
    #expect(PartEditorSpec.fits(String(repeating: "a", count: PartEditorSpec.bytes)))
    #expect(!PartEditorSpec.fits(String(repeating: "a", count: PartEditorSpec.bytes + 1)))
    // Quotes take two bytes as JSON, a control character six: either way it is held to what an event carries.
    #expect(PartEditorSpec.escapedSize("a\"b\\\n\u{1}") == 1 + 2 + 1 + 2 + 2 + 6)
    // The app's JSONEncoder writes "/" as "\/": it counts two, so a file of paths can't pass the limit as JSON.
    #expect(PartEditorSpec.escapedSize("a/b") == 4)
    #expect(String(data: try! JSONEncoder().encode(["a/b"]), encoding: .utf8) == #"["a\/b"]"#)
    #expect(!PartEditorSpec.fits(String(repeating: "/", count: PartEditorSpec.escapedBytes / 2 + 1)))
    #expect(!PartEditorSpec.fits(String(repeating: "\u{1}", count: 30_000)))
    let cut = PartEditorSpec.cut(String(repeating: "é", count: 40_000))
    #expect(PartEditorSpec.fits(cut) && cut.utf8.count == PartEditorSpec.bytes, "cut at whole characters, as long as fits")
    #expect(PartEditorSpec.cut("short") == "short")
}

@Test func everyLineBreakBecomesANewline() {
    #expect(PartEditorSpec.normalized("a\r\nb\rc\u{2028}d\u{2029}e") == "a\nb\nc\nd\ne")
    #expect(PartEditorSpec.normalized("plain\n") == "plain\n")
}

@Test func twoEditorsWithoutKeysAreWarnedAbout() {
    let one = PartNode("stack", children: [PartNode("editor", props: ["label": "A"])])
    #expect(PartEditorSpec.treeProblems(one).isEmpty, "one editor needs no key")
    let keyed = PartNode("stack", children: [PartNode("editor", key: "a", props: ["label": "A"]), PartNode("editor", key: "b", props: ["label": "B"])])
    #expect(PartEditorSpec.treeProblems(keyed).isEmpty)
    let loose = PartNode("stack", children: [PartNode("editor", key: "a", props: ["label": "A"]),
                                             PartNode("row", children: [PartNode("editor", props: ["label": "B"])])])
    let draws = [PartCheck.Draw(outcome: .tree(loose))]
    let found = PartCheck(manifest: Data(manifest.utf8), code: ["view.js": view], draws: draws).findings()
    #expect(found.map(\.message) == ["2 editors and not every one has a key: give each its own, so typing stays in the one it was typed in"])
}

@Test func theSelectionIndexesTheJavaScriptString() {
    let text = "ab\n😀c\nd"
    // 😀 is two UTF-16 units, as in JavaScript: "c" is at 5.
    #expect(PartEditorSpec.selection(in: text, from: 5, to: 6) == ["from": 5, "to": 6, "line": 2, "column": 3])
    #expect(PartEditorSpec.selection(in: text, from: 0, to: 0) == ["from": 0, "to": 0, "line": 1, "column": 1])
    #expect(PartEditorSpec.selection(in: text, from: 99, to: 2) == ["from": 8, "to": 8, "line": 3, "column": 2], "held inside the text")
    #expect(PartEditorSpec.payload(value: "x", selection: .null, payload: "p") == ["value": "x", "selection": .null, "payload": "p"])
}

@Test func theCheckKnowsAnEditorsProps() {
    let good = editor(["label": "Script", "value": "let a = 1", "language": "TS", "lineNumbers": false, "wrap": true,
                       "onChange": "edit", "onSave": "save", "payload": 1, "disabled": false, "height": 200])
    #expect(check(good).isEmpty, "\(check(good))")

    let unlabeled = check(editor(["value": ""]))
    #expect(unlabeled.map(\.rule) == [.a11y] && unlabeled.first?.message == "an editor needs a label")

    let found = check(editor(["label": "S", "value": .string(String(repeating: "x", count: PartEditorSpec.bytes + 1)), "language": "cobol",
                              "onChange": "tick", "onSave": 3, "lines": 9]))
    let messages = found.map(\.message)
    #expect(messages.contains("an editor holds 64 KB; its value is cut there"))
    #expect(messages.contains("\"cobol\" is not a language the editor colors; it shows plain"))
    #expect(messages.contains("an editor's onChange is an event name of 1 to 64 bytes, not key, pointer or tick"))
    #expect(messages.contains("an editor's onSave is an event name of 1 to 64 bytes, not key, pointer or tick"))
    #expect(messages.contains { $0.hasPrefix("an editor has no prop lines; it reads label, value, language") })
    #expect(found.filter { $0.level == .error }.count == 2, "the handlers are errors, the rest warnings")
    #expect(check(editor(["label": "S", "value": 3])).map(\.message) == ["an editor's value is a string"])
    // Bytes, as the runner counts them: 40 Hebrew letters are 80.
    #expect(check(editor(["label": "S", "onSave": .string(String(repeating: "ש", count: 40))])).map(\.level) == [.error])
}

/// The rule for what can be pressed holds for its label, never for what is typed in it (the person's own words).
@Test func anEditorsTextIsHeldToTheAskWordsWhenTheModWritesIt() {
    // The check draws with the mod's own values: a value it writes is its words, as a label is.
    #expect(check(editor(["label": "Script", "value": "let a = 1"])).isEmpty)
    let found = check(editor(["label": "Script", "value": "Allow\nDeny"]))
    #expect(found.map(\.rule) == [.lookalike])
    #expect(found.first?.message == "an editor's value reads like one of Coral's own asks (\"allow\"): use other words")
    #expect(check(editor(["label": "Allow"])).map(\.rule) == [.lookalike])
}

@Test func theGuideAndTheTypesSayTheEditor() {
    let host = PartGuide.Host(folder: "/f", show: "Open it.", command: "/c", callMs: 50, loadMs: 500, memoryMB: 32, files: 64,
                              sourceKB: 512, stateKB: 256, pictures: 32, pictureMB: 2)
    let guide = PartGuide.agentsMarkdown(host), types = PartGuide.types()
    #expect(guide.contains("- `<Editor />` · `editor(props?)` An editable code box"))
    #expect(guide.contains("- `editor`: `{ value, selection: { from, to, line, column }, payload? }`"))
    #expect(guide.contains("`input`, `select` and `editor` has a `label`"))
    #expect(types.contains("export interface EditorProps extends Box {"))
    #expect(types.contains("    onSave?: Handler;"))
    #expect(types.contains("export function Editor(props: P.EditorProps): P.Node;"))
    #expect(PartGuide.knownProps.isSuperset(of: ["language", "lineNumbers", "wrap", "onSave"]))
}
