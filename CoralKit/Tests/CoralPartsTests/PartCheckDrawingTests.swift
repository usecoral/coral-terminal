import CoralKit
import Foundation
import Testing
@testable import CoralParts

// P3.10: the drawing-test rules, each with a fixture that fails it and one that passes, and the four defects P1.2's
// drawing test found that the check missed (words under a faint opacity loop, a moving loop cut by its own clip, token
// words on a raw fill, words on a full amber card) as the trees their views draw with the check's sample agents.

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .number(value) }
}

private let manifest = """
{ "id": "drawn", "name": "Drawn", "kind": "mod", "version": "1.0.0", "api": 1, "slots": ["pane"] }
"""

private func check(_ tree: PartNode, shared: Bool = false) -> [PartFinding] {
    PartCheck(manifest: Data(manifest.utf8), code: ["view.js": "export function view() {}"],
              draws: [PartCheck.Draw(source: "sample/busy.json", outcome: .tree(tree))], shared: shared).findings()
}

/// Only the drawing rules' findings, so a fixture's raw colors (their own rule) don't hide what these say.
private func drawing(_ tree: PartNode, shared: Bool = false) -> [PartFinding] {
    check(tree, shared: shared).filter { !$0.message.contains("stays the same in Light, Dark") }
}

private func text(_ words: String, _ props: [String: JSONValue] = [:]) -> PartNode {
    var props = props
    props["text"] = .string(words)
    return PartNode("text", props: props)
}

private func loop(_ property: String, from: Double, to: Double, _ props: [String: JSONValue] = [:], _ children: [PartNode]) -> PartNode {
    var props = props
    props["property"] = .string(property)
    props["from"] = .number(from)
    props["to"] = .number(to)
    props["period"] = 900
    return PartNode("loop", props: props, children: children)
}

private func loop(_ property: String, from: Double, to: Double, _ children: [PartNode]) -> PartNode {
    loop(property, from: from, to: to, [:] as [String: JSONValue], children)
}

private func shape(_ fill: String, _ props: [String: JSONValue] = [:]) -> PartNode {
    var props = props
    props["kind"] = "rect"
    props["fill"] = .string(fill)
    return PartNode("shape", props: props)
}

@Suite struct PartCheckDrawingTests {
    // MARK: A loop on opacity that rests low over words

    @Test func wordsInALoopThatRestsFaintAreAnError() {
        let faint = drawing(PartNode("stack", children: [loop("opacity", from: 1, to: 0.15, [text("INSERT COIN")])]))
        #expect(faint.map(\.description) == [
            #"sample/busy.json: warning: a11y: a loop on opacity rests at 0.15 under Reduce Motion and in Low Power Mode, so "INSERT COIN" stays that faint: let it rest at 0.5 or more (to), or swing a shape behind the words"#,
        ])
        // At rest it is whole: the loop dips while it runs and stands at `to`.
        #expect(drawing(loop("opacity", from: 0.15, to: 1, [text("INSERT COIN")])).isEmpty)
        // A shape alone may rest faint: nothing to read.
        #expect(drawing(loop("opacity", from: 1, to: 0.1, [shape("needsYou", ["decorative": true])])).isEmpty)
        // Two loops multiply: 0.7 under 0.6 rests at 0.42.
        #expect(drawing(loop("opacity", from: 1, to: 0.7, [loop("opacity", from: 1, to: 0.6, [text("hi")])])).map(\.rule) == [.a11y])
        // A block holds words too, and is named by its title.
        let block = drawing(loop("opacity", from: 1, to: 0.2, [PartNode("coral/header", props: ["title": "Needs you"])]))
        #expect(block.first?.message.contains("\"Needs you\"") == true)
    }

    // MARK: A loop that moves past its own edge

    @Test func aLoopThatMovesPastItsPaddingIsCut() {
        let cut = drawing(loop("y", from: -14, to: 14, [shape("working", ["width": 64, "height": 36])]))
        #expect(cut.map(\.description) == [
            "sample/busy.json: warning: tree: a loop on y moves what's inside up to 14 points past its bottom edge, and every node clips to its box: it is drawn cut, and stays cut where it rests. Give the loop padding of 14 on that side (bottom), or move it less",
            "sample/busy.json: warning: tree: a loop on y moves what's inside up to 14 points past its top edge, and every node clips to its box: it is drawn cut, and stays cut where it rests. Give the loop padding of 14 on that side (top), or move it less",
        ])
        // Each way needs room only on its own side (a walker from 0 to 200 needs trailing room, none leading).
        #expect(drawing(loop("x", from: 0, to: 200, ["padding": ["trailing": 200]], [shape("working")])).isEmpty)
        #expect(drawing(loop("y", from: 1, to: -3, ["padding": ["top": 3, "bottom": 1]], [shape("working")])).isEmpty)
        let short = drawing(loop("x", from: 0, to: 200, ["padding": ["leading": 200]], [shape("working")]))
        #expect(short.count == 1 && short[0].message.hasPrefix("a loop on x moves what's inside up to 200 points past its trailing edge"))
        #expect(drawing(loop("y", from: -14, to: 14, ["padding": ["y": 14]], [shape("working")])).isEmpty)
        #expect(drawing(loop("x", from: -6, to: 6, ["padding": 8], [shape("working")])).isEmpty)
        // One side short is still cut.
        #expect(drawing(loop("x", from: -6, to: 6, ["padding": ["leading": 6, "trailing": 2]], [shape("working")])).count == 1)
        #expect(drawing(loop("scale", from: 1, to: 1.2, [shape("working")])).map(\.rule) == [.tree])
        #expect(drawing(loop("scale", from: 0.9, to: 1, [shape("working")])).isEmpty)
        // Room on one axis only: still cut on the other.
        #expect(drawing(loop("scale", from: 1, to: 1.5, ["padding": ["x": 10]], [shape("working")])).count == 1)
        #expect(drawing(loop("rotate", from: 0, to: 360, [shape("working")])).isEmpty)
        // A mod's own number in a block never traps the check (it is said with %g).
        #expect(drawing(loop("opacity", from: 1, to: 0.1, [PartNode("you/score", props: ["value": .number(1e300)])])).contains { $0.message.contains("\"1e+300\" stays that faint") })
        // Shared, it is an error.
        #expect(drawing(loop("y", from: 0, to: 20, [shape("working")]), shared: true).map(\.level) == [.error])
    }

    // MARK: Words over a raw fill, or over ink

    @Test func tokenWordsOverARawFillAreFlagged() {
        let sand = drawing(PartNode("layer", children: [shape("#E3CC96", ["height": 44]), text("Claude 1", ["color": "textStrong"])]))
        #expect(sand.map(\.description) == [
            "sample/busy.json: warning: a11y: words in textStrong over #E3CC96: the token follows Light and Dark and the fill doesn't, so in one of them they can't be read. Put the words on a surface or canvas plate over the picture",
        ])
        // A # color on the words is measured against the fill: dark on sand reads, light gray doesn't.
        #expect(drawing(PartNode("layer", children: [shape("#E3CC96"), text("Claude 1", ["color": "#2A2016"])])).isEmpty)
        let gray = drawing(PartNode("layer", children: [shape("#E3CC96"), text("Claude 1", ["color": "#C8C8C8"])]))
        #expect(gray.first?.message.hasPrefix("words in #C8C8C8 over #E3CC96 have a contrast of") == true)
        // A title is large: 3 to 1 is enough.
        #expect(drawing(PartNode("layer", children: [shape("#5A5A5A"), text("Big", ["color": "#000000", "style": "title"])])).isEmpty)
        #expect(drawing(PartNode("layer", children: [shape("#5A5A5A"), text("Small", ["color": "#000000"])])).count == 1)
        // Words with alpha are measured as they show: black at 20% on white is faint.
        #expect(drawing(PartNode("layer", children: [shape("#FFFFFF"), text("Faint", ["color": "#00000033"])])).count == 1)
        // A parent's own fill is under its words, and so is the text's own.
        #expect(drawing(PartNode("stack", props: ["fill": "#1E6F9F"], children: [text("Deep")])).count == 1)
        #expect(drawing(text("Tag", ["fill": "#1E6F9F"])).count == 1)
        // A gradient's colors each are under the words.
        #expect(drawing(PartNode("layer", children: [PartNode("gradient", props: ["colors": ["#7FD6E8", "#1E6F9F"]]), text("Reef")])).count == 2)
    }

    @Test func whatIsNotUnderTheWordsIsLeftAlone() {
        // Words on Coral's own grounds.
        #expect(drawing(PartNode("layer", children: [shape("surface"), text("ok")])).isEmpty)
        #expect(drawing(PartNode("stack", props: ["fill": "canvas"], children: [text("ok")])).isEmpty)
        // A small mark drawn first is not a ground.
        #expect(drawing(PartNode("layer", children: [shape("#E3CC96", ["width": 8, "height": 8]), text("ok")])).isEmpty)
        // A faint wash is not a ground.
        #expect(drawing(PartNode("layer", children: [shape("needsYou", ["opacity": 0.2]), text("ok")])).isEmpty)
        // A fill drawn after the words is over them, not under.
        #expect(drawing(PartNode("layer", children: [text("ok"), shape("#E3CC96", ["opacity": 0.5])])).isEmpty)
        // Siblings in a stack sit side by side.
        #expect(drawing(PartNode("stack", children: [shape("#E3CC96"), text("ok")])).isEmpty)
        // A small badge drawn first in a layer is no ground for the words after it.
        #expect(drawing(PartNode("layer", children: [text("NEW", ["fill": "accent", "width": 30, "height": 16]), text("ok")])).count == 1)
        // A block that draws its own card is left alone over any ground.
        #expect(drawing(PartNode("stack", props: ["fill": "#0B0B1E"], children: [
            PartNode("coral/status-card", props: ["agent": "codex", "status": "working", "name": "Codex 1", "line": "l"])])).isEmpty)
        // A button draws its own ground.
        #expect(drawing(PartNode("layer", children: [shape("#E3CC96"), PartNode("button", props: ["label": "Go"])])).isEmpty)
    }

    @Test func wordsOverAnInkFillAreFlagged() {
        let card = drawing(PartNode("layer", children: [shape("needsYou"), text("Needs you", ["color": "needsYou"])]))
        #expect(card.map(\.message) == [
            "words in needsYou over a needsYou fill can't be read in every appearance: put them on surface or canvas, and keep needsYou for an edge, a dot or a faint wash",
        ])
    }

    // MARK: One lead headline (Figma B3.2)

    @Test func oneLeadHeadlinePerScreen() {
        func headline(_ lead: Bool) -> PartNode { PartNode("coral/headline", props: ["title": "News", "lead": .bool(lead)]) }
        #expect(drawing(PartNode("stack", children: [headline(true), headline(false), headline(false)])).isEmpty)
        #expect(drawing(PartNode("stack", children: [headline(true), headline(true)])).map(\.message) == ["2 headlines are lead: keep one, the rest plain"])
    }

    // MARK: The four defects of P1.2

    /// `prim-h8-arcade-r2/mods/high-scores/view.js:34` and `:54`.
    @Test func arcadeR2() {
        let tree = PartNode("stack", props: ["padding": 20, "fill": "#0B0B1E", "grow": true], children: [
            loop("opacity", from: 1, to: 0.2, [text("PRESS START", ["color": "#2DE2E6", "font": "mono", "size": 13])]),
            PartNode("stack", children: [
                text("CLAUDE 1", ["color": "#FFFFFF", "font": "mono", "size": 13]),
                loop("opacity", from: 1, to: 0.15, [text("INSERT COIN", ["color": "#FFE600", "font": "mono", "size": 12])]),
            ]),
        ])
        let found = drawing(tree).filter { $0.message.contains("loop on opacity") }
        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.level == .warning })
        #expect(found.contains { $0.message.contains("\"INSERT COIN\"") })
    }

    /// `prim-h1-reef-r1/mods/reef/view.js`, with the sample's working agent: the fish swims `y` -14 to 14 and `x` -6
    /// to 6, the names sit on the sand and the gradient.
    @Test func reefR1() {
        let body = PartNode("layer", props: ["width": 64, "height": 36, "decorative": true], children: [shape("working", ["width": 48, "height": 36])])
        func column(_ name: String, fish: PartNode) -> PartNode {
            PartNode("stack", props: ["grow": true, "height": 300, "align": "center", "gap": 4], children: [
                shape("#000000", ["width": 1, "height": 110, "opacity": 0, "decorative": true]),
                fish,
                text(name, ["style": "small", "color": "textStrong", "lines": 1]),
                PartNode("spacer"),
            ])
        }
        let tree = PartNode("stack", props: ["padding": 16, "grow": true, "gap": 8], children: [
            PartNode("layer", props: ["height": 300, "radius": 16, "stroke": "hairline", "label": "Agent reef"], children: [
                PartNode("gradient", props: ["colors": ["#7FD6E8", "#1E6F9F"], "direction": "down", "height": 300, "grow": true]),
                PartNode("stack", props: ["height": 300, "grow": true], children: [PartNode("spacer"), shape("#E3CC96", ["height": 44, "grow": true])]),
                PartNode("row", props: ["gap": 0, "grow": true, "align": "start"], children: [
                    column("Claude 1", fish: PartNode("stack", children: [loop("x", from: -4, to: 4, [body])])),
                    column("Codex 1", fish: loop("y", from: -14, to: 14, [loop("x", from: -6, to: 6, [body])])),
                    column("OpenCode 1", fish: PartNode("stack", props: ["opacity": 0.75], children: [body])),
                ]),
            ]),
            text("Needs you taps the glass · done rests on the sand", ["style": "caption", "color": "textMuted"]),
        ])
        let found = drawing(tree)
        // The swimming fish is cut.
        #expect(found.contains { $0.message.hasPrefix("a loop on y moves what's inside up to 14 points") })
        // The names on the sand.
        #expect(found.contains { $0.message.hasPrefix("words in textStrong over #E3CC96") })
        // The caption under the tank sits on the mod's own ground.
        #expect(!found.contains { $0.message.contains("textMuted") })
    }

    /// `prim-h1-reef-r2/mods/reef/view.js`, with the sample's agents: the names in a token over the gradient and on
    /// the sand row.
    @Test func reefR2() {
        func fish(_ name: String) -> PartNode {
            PartNode("stack", props: ["gap": 2, "width": 72, "align": "center"], children: [
                PartNode("row", children: [shape("done", ["width": 12, "height": 14]), shape("done", ["width": 34, "height": 18, "opacity": 0.85])]),
                text(name, ["style": "small", "color": "textStrong", "lines": 1]),
            ])
        }
        let tree = PartNode("layer", props: ["grow": true, "radius": 12], children: [
            PartNode("gradient", props: ["colors": ["#7FD6E8", "#1B6FA0"], "direction": "down", "grow": true]),
            PartNode("stack", props: ["grow": true, "gap": 0], children: [
                PartNode("row", props: ["gap": 28, "padding": ["x": 24, "top": 28], "align": "center"], children: [
                    loop("x", from: -8, to: 14, [fish("Codex 1")]),
                ]),
                PartNode("spacer"),
                PartNode("row", props: ["gap": 20, "padding": ["x": 20, "top": 14, "bottom": 14], "align": "center", "grow": true, "fill": "#E6CF9A"],
                         children: [fish("OpenCode 1")]),
            ]),
        ])
        let found = drawing(tree)
        #expect(found.contains { $0.message.hasPrefix("words in textStrong over #E6CF9A") })
        #expect(found.contains { $0.message.hasPrefix("words in textStrong over #1B6FA0") })
        #expect(found.contains { $0.message.hasPrefix("a loop on x moves what's inside up to 14 points") })
    }

    /// `prim-h5-wall-r2/mods/agent-wall/view.js`: a needsYou card at 0.9 under the status words and the agent row.
    @Test func wallR2() {
        let tile = PartNode("layer", props: ["grow": true, "height": 150, "radius": 14, "fill": "surface", "stroke": "needsYou", "strokeWidth": 3], children: [
            loop("opacity", from: 0.1, to: 0.9, [shape("needsYou", ["grow": true, "height": 150, "radius": 14, "decorative": true])]),
            PartNode("stack", props: ["gap": 10, "padding": 16, "grow": true], children: [
                text("Needs you", ["style": "section", "color": "needsYou", "weight": "bold"]),
                PartNode("coral/agent-row", props: ["agent": "claudeCode", "status": "needsYou", "name": "Claude 1", "place": "main", "line": "Add the orders migration"]),
            ]),
        ])
        let found = drawing(PartNode("grid", props: ["columns": 2], children: [tile]))
        #expect(found.contains { $0.message.hasPrefix("words in needsYou over a needsYou fill") })
        #expect(found.contains { $0.message.hasPrefix("coral/agent-row's words over a needsYou fill") })
        // The same tile with a soft wash reads.
        var calm = tile
        calm.children[0] = loop("opacity", from: 0.05, to: 0.2, [shape("needsYou", ["grow": true, "height": 150, "decorative": true])])
        #expect(drawing(calm).isEmpty)
    }
}
