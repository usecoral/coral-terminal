import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// P8.9 S2 (docs/36 §17.8): herdr's flexbox as `FlexSolver` works it out, with children of known sizes. Each case is
/// one rule of taffy's that the gallery's mods lean on.
final class FlexSolverTests: XCTestCase {
    /// A child as wide and tall as it says; asked for its least (0), as small as `least`; told a size, that size.
    private struct Child {
        var size: CGSize
        var least: CGSize = .zero
        var item = FlexItem()
    }

    private func solve(_ style: FlexStyle, _ children: [Child], width: CGFloat?, height: CGFloat?) -> FlexSolver.Solved {
        FlexSolver(style: style, items: children.map(\.item)) { i, p in
            let c = children[i]
            func side(_ asked: CGFloat?, _ own: CGFloat, _ least: CGFloat) -> CGFloat {
                guard let asked else { return own }
                return asked == 0 ? least : asked
            }
            return CGSize(width: side(p.width, c.size.width, c.least.width), height: side(p.height, c.size.height, c.least.height))
        }.solve(width: width, height: height)
    }

    private func json(_ text: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
    private func style(_ text: String) -> FlexStyle { FlexStyle(json(text)) }
    private func item(_ text: String) -> FlexItem { FlexItem(style(text)) }
    private func node(_ type: String, style text: String, _ children: [PartNode] = []) -> PartNode {
        PartNode(type, props: ["style": json(text)], children: children)
    }

    func testARowGivesWhatIsLeftToWhatGrows() {
        let row = style(#"{"dir": "row"}"#)
        var grows = Child(size: CGSize(width: 50, height: 10))
        grows.item = item(#"{"grow": 1}"#)
        let solved = solve(row, [Child(size: CGSize(width: 50, height: 10)), grows], width: 300, height: 40)
        XCTAssertEqual(solved.frames[0], CGRect(x: 0, y: 0, width: 50, height: 40), "a row stretches its children's heights")
        XCTAssertEqual(solved.frames[1], CGRect(x: 50, y: 0, width: 250, height: 40))
    }

    func testFlexOneSharesFromNothing() {
        // gpui's flex_1: grow 1, shrink 1, basis 0, so contents of 200 and 20 still get half each.
        let one = item(#"{"grow": 1, "shrink": 1, "basis": 0}"#)
        let solved = solve(style(#"{"dir": "row"}"#), [Child(size: CGSize(width: 200, height: 10), item: one),
                                                  Child(size: CGSize(width: 20, height: 10), item: one)], width: 300, height: 10)
        XCTAssertEqual(solved.frames.map(\.width), [150, 150])
    }

    func testShrinkingStopsAtTheLeastAndWhatClipsHasNone() {
        let row = style(#"{"dir": "row"}"#)
        // 200 + 200 in 300: each would give up 50, but the first can't go under 180; the one that clips can go to 0.
        var clips = Child(size: CGSize(width: 200, height: 10), least: CGSize(width: 190, height: 10))
        clips.item.clips = true
        let solved = solve(row, [Child(size: CGSize(width: 200, height: 10), least: CGSize(width: 180, height: 10)), clips],
                           width: 300, height: 10)
        XCTAssertEqual(solved.frames.map(\.width), [180, 120])
        // flex_none keeps its size and the box overflows.
        let fixed = item(#"{"grow": 0, "shrink": 0}"#)
        let none = solve(row, [Child(size: CGSize(width: 200, height: 10), item: fixed),
                               Child(size: CGSize(width: 200, height: 10), item: fixed)], width: 300, height: 10)
        XCTAssertEqual(none.frames.map(\.width), [200, 200])
        XCTAssertEqual(none.content.width, 400)
    }

    func testTheAutomaticLeastHoldsForSaidSizesAndFlexOne() {
        let row = style(#"{"dir": "row"}"#)
        // A box that says 250 still shrinks in a row of 200: its least is its content's (here 30), not its size.
        var said = Child(size: CGSize(width: 250, height: 10), least: CGSize(width: 30, height: 10))
        said.item = item(#"{"w": 250}"#)
        XCTAssertEqual(solve(row, [said], width: 200, height: 10).frames[0].width, 200)
        // flex_1 grows from nothing, but never under its content's least: the row overflows instead.
        var words = Child(size: CGSize(width: 300, height: 10), least: CGSize(width: 150, height: 10))
        words.item = item(#"{"grow": 1, "shrink": 1, "basis": 0}"#)
        var button = Child(size: CGSize(width: 100, height: 10))
        button.item = item(#"{"grow": 0, "shrink": 0}"#)
        let solved = solve(row, [words, button], width: 200, height: 10)
        XCTAssertEqual(solved.frames[0].width, 150)
        XCTAssertEqual(solved.frames[1].minX, 150)
    }

    func testJustifyAndItemsAsHerdrSaysThem() {
        let between = style(#"{"dir": "row", "justify": "between", "items": "center"}"#)
        let kids = [Child(size: CGSize(width: 20, height: 10)), Child(size: CGSize(width: 30, height: 20))]
        let solved = solve(between, kids, width: 100, height: 40)
        XCTAssertEqual(solved.frames[0], CGRect(x: 0, y: 15, width: 20, height: 10))
        XCTAssertEqual(solved.frames[1], CGRect(x: 70, y: 10, width: 30, height: 20))
        let centered = solve(style(#"{"dir": "column", "justify": "center", "items": "end"}"#), kids, width: 100, height: 100)
        XCTAssertEqual(centered.frames[0], CGRect(x: 80, y: 35, width: 20, height: 10))
        XCTAssertEqual(centered.frames[1], CGRect(x: 70, y: 45, width: 30, height: 20))
        // Overflowing content starts at the top (justify start), never centred on the box (S1's VStack did that).
        let tall = solve(style(#"{"dir": "column"}"#), [Child(size: CGSize(width: 10, height: 300))], width: 50, height: 100)
        XCTAssertEqual(tall.frames[0].minY, 0)
    }

    func testPaddingEdgeMarginsAndGaps() {
        let box = style(##"{"dir": "row", "padding": [4, 6, 4, 6], "gap": 5, "border": {"width": [1, 0, 1, 2], "color": "#ffffff"}}"##)
        var second = Child(size: CGSize(width: 10, height: 10))
        second.item.margin = EdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 0)
        let solved = solve(box, [Child(size: CGSize(width: 10, height: 10)), second], width: nil, height: nil)
        XCTAssertEqual(solved.frames[0].origin, CGPoint(x: 8, y: 5), "padding inside the edge")
        XCTAssertEqual(solved.frames[1].minX, 8 + 10 + 5 + 3)
        XCTAssertEqual(solved.content, CGSize(width: 8 + 10 + 5 + 3 + 10 + 6, height: 5 + 10 + 5))
    }

    func testWrapPutsWhatDoesNotFitOnTheNextLine() {
        let wrap = style(#"{"dir": "row", "wrap": true, "gapX": 10, "gapY": 4}"#)
        let kids = Array(repeating: Child(size: CGSize(width: 120, height: 20)), count: 3)
        let solved = solve(wrap, kids, width: 300, height: nil)
        XCTAssertEqual(solved.frames.map(\.origin), [CGPoint(x: 0, y: 0), CGPoint(x: 130, y: 0), CGPoint(x: 0, y: 24)])
        XCTAssertEqual(solved.content.height, 44)
    }

    func testAbsoluteChildrenAgainstTheInsideOfTheEdge() {
        let box = style(##"{"padding": [10, 10, 10, 10], "border": {"width": 2, "color": "#ffffff"}}"##)
        var corner = Child(size: CGSize(width: 20, height: 20))
        corner.item = item(#"{"absolute": {"top": 0, "right": 0}}"#)
        var fill = Child(size: CGSize(width: 5, height: 5))
        fill.item = item(#"{"absolute": {"top": 0, "left": 0, "right": 0, "bottom": 0}}"#)
        let solved = solve(box, [Child(size: CGSize(width: 50, height: 50)), corner, fill], width: 200, height: 100)
        XCTAssertEqual(solved.frames[1], CGRect(x: 178, y: 2, width: 20, height: 20), "the padding box: inside the edge, over the padding")
        XCTAssertEqual(solved.frames[2], CGRect(x: 2, y: 2, width: 196, height: 96))
        XCTAssertEqual(solved.frames[0].origin, CGPoint(x: 12, y: 12), "an absolute child takes no room from the rest")
    }

    func testSharesOfTheParentAndLimits() {
        var half = Child(size: CGSize(width: 10, height: 10))
        half.item = item(#"{"w": {"fraction": 0.5}, "h": "full"}"#)
        var capped = Child(size: CGSize(width: 10, height: 10))
        capped.item = item(#"{"grow": 1, "maxW": 60}"#)
        let solved = solve(style(#"{"dir": "row"}"#), [half, capped], width: 300, height: 50)
        XCTAssertEqual(solved.frames[0].size, CGSize(width: 150, height: 50))
        XCTAssertEqual(solved.frames[1].width, 60, "grow stops at its most")
    }

    func testStyleReadsHoldEveryValueToARange() {
        let s = style(#"""
            {"gap": 1000000000, "radius": -4, "opacity": 3, "shadow": 99, "spin": 1,
             "loop": [{"property": "opacity", "from": -1, "to": 1, "period": 10}, {"property": "colour", "from": 0, "to": 1}],
             "transition": {"width": {"duration": 10000000, "easing": "bounce"}}, "border": {"width": [99, 0, 0, 0], "color": "#ffffff"}}
            """#)
        XCTAssertEqual(s.gapX, 2_000)
        XCTAssertEqual(s.radius, 0)
        XCTAssertEqual(s.opacity, 1)
        XCTAssertEqual(s.shadow, 5)
        XCTAssertEqual(s.motion.spin, 0.1, "a turn takes 100 ms at least")
        XCTAssertEqual(s.motion.loops.count, 1, "only herdr's five properties loop")
        XCTAssertEqual(s.motion.loops.first?.from, 0)
        XCTAssertEqual(s.motion.loops.first?.period, 0.4, "opacity never flashes faster than 2.5 times a second")
        XCTAssertEqual(s.motion.transitions["width"]?.duration, 1, "a transition is a second at most")
        XCTAssertEqual(s.border?.widths.top, 16)
    }

    func testAMovingOrFadingBoxHidesItsFieldsAndCountsAsALoop() {
        let field = PartNode("input", props: ["label": .string("Name")])
        for extra in [#"{"loop": [{"property": "opacity", "from": 0, "to": 1}]}"#, #"{"spin": 400}"#, #"{"offset": {"top": 3}}"#] {
            XCTAssertTrue(PartFieldGuard.hides(node("box", style: extra, [field])), extra)
        }
        let looping = node("box", style: #"{"spin": 400}"#, [node("box", style: #"{"loop": [{"property": "left", "from": 0, "to": 4}]}"#)])
        XCTAssertEqual(PartLoopModel.count(in: looping), 2)
    }

    func testABoxsShadowAndFadeCountAgainstTheEffects() {
        let faint = node("box", style: #"{"opacity": 0.5, "shadow": 2}"#)
        let tree = PartNode("box", children: Array(repeating: faint, count: PartLimits.effects + 3))
        let held = PartLimits.held(tree)
        let kept = held.children.filter { $0["style"]?["shadow"] != nil }.count
        XCTAssertEqual(kept, PartLimits.effects)
        XCTAssertNil(held.children.last?["style"]?["opacity"], "past the limit the box shows whole, never more hidden")
    }

    /// Deep nesting stays quick: each box asks its children a few sizes and keeps the answers (S2's security review
    /// asked whether 40 rows in columns, each too narrow for its words, could hold the window).
    @MainActor
    func testDeepNestingLaysOutQuickly() throws {
        var inner = PartNode("text", props: ["text": .string(String(repeating: "wide words that do not fit ", count: 8))])
        for depth in 0..<40 {
            inner = node("box", style: depth.isMultiple(of: 2) ? #"{"dir": "row", "items": "center", "justify": "center", "padding": [1, 1, 1, 1]}"#
                                                          : #"{"dir": "column", "items": "center", "padding": [1, 1, 1, 1]}"#, [inner])
        }
        let view = PartNodeView(node: inner).frame(width: 320, height: 420)
        let start = Date()
        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.cgImage)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }
}
