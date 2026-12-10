import AppKit
import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// K6 (P4.7): the small drawing and pointer gaps herdr's gallery leans on. A
/// tooltip on any node, the scroll wheel to a mod, text frames, rows carried between the lists of a board, a stack's
/// plain strip of tabs and herdr's `movable`. Nothing is typed, clicked or scrolled (no synthetic input): what a person
/// does is checked through the functions it calls, and what VoiceOver reads through the AX API.
@MainActor
final class PartDrawGapsTests: XCTestCase {
    private func text(_ value: String, _ props: [String: JSONValue] = [:]) -> PartNode {
        PartNode("text", props: props.merging(["text": .string(value)]) { $1 })
    }

    // MARK: Tooltips

    func testATooltipSaysTheNodesWordsAndNothingOfCorals() {
        func words(_ said: JSONValue) -> String? { PartTooltip.words(PartNode("button", props: ["tooltip": said])) }
        XCTAssertEqual(words(.string("  core-api#12 · failing\n\nFix the bell \u{2028}x")), "core-api#12 · failing · Fix the bell · x",
                       "one line: herdr's line breaks are folded")
        XCTAssertNil(words(.string("")))
        XCTAssertNil(words(.string("   ")))
        XCTAssertNil(words(.number(3)), "a tip is words")
        XCTAssertNil(words(.string("Allow this")), "never the words of Coral's own asks")
        XCTAssertNil(words(.string("Аllow")), "nor a lookalike of them")
        XCTAssertEqual(words(.string("a\u{202E}b\u{0007}c")), "abc", "what doesn't show, bidi marks too, is taken out")
        XCTAssertEqual(words(.string(String(repeating: "x", count: 900)))?.count, PartTooltip.limit)
    }

    /// Outside a workspace window (a render, this test) the tip is the system's help, which VoiceOver reads as the
    /// node's help; in the window it is Coral's own card with the same words as VoiceOver's hint.
    /// A tip is held inside the mod's area: placed against the part of its node that shows there, and none at all for a
    /// node clipped away. One shows at a time, after the rest; a click puts it away.
    func testATipStaysInTheModsArea() async throws {
        let area = CGSize(width: 300, height: 30)
        XCTAssertEqual(PartTooltip.anchor(CGRect(x: 250, y: -20, width: 100, height: 40), in: area), CGRect(x: 250, y: 0, width: 50, height: 20))
        XCTAssertNil(PartTooltip.anchor(CGRect(x: 320, y: 0, width: 40, height: 20), in: area), "clipped away: no tip")
        let card = CGSize(width: 200, height: 40)
        let origin = TipPlacement.origin(anchor: CGRect(x: 250, y: 0, width: 50, height: 20), size: card, in: CGSize(width: 300, height: 200))
        XCTAssertTrue(CGRect(origin: origin, size: card).maxX <= 300 && origin.x >= 0, "inside the area's width")
        let tips = PartTips()
        tips.delay = .zero
        let a = UUID(), b = UUID()
        tips.hover(a, text: "one", anchor: .zero)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(tips.shown?.text, "one")
        tips.hover(b, text: "two", anchor: .zero)
        XCTAssertEqual(tips.shown?.text, "two", "to a neighbor at once")
        tips.leave(a)
        XCTAssertEqual(tips.shown?.text, "two", "leaving another node changes nothing")
        tips.dismiss()
        XCTAssertNil(tips.shown)
    }

    func testVoiceOverHearsATooltip() throws {
        let tree = PartNode("stack", props: ["label": .string("Tips")], children: [
            PartNode("button", props: ["label": .string("Refresh"), "tooltip": .string("Fetch the PRs again"), "onPress": .string("r")]),
        ])
        _ = window(PartSurface(tree: tree, host: PartHost(send: { _ in }), name: "Tips area"))
        let button = try XCTUnwrap(try elements(under: "Tips area").first { role($0) == "AXButton" })
        XCTAssertEqual(attribute(button, kAXHelpAttribute) as? String, "Fetch the PRs again")
    }

    // MARK: herdr's box (P8.9)

    /// VoiceOver's box: a pressable one is a button with its own words or its label, its tooltip is its help, and its
    /// press is the person's; one that isn't pressed has no press.
    func testVoiceOverPressesAHerdrBox() throws {
        var pressed: [PartSignal] = []
        let words = { PartNode("text", props: ["text": .string($0)]) }
        let tree = PartNode("box", props: ["style": .object([:])], children: [
            PartNode("box", props: ["style": .object([:]), "onPress": .string("h:/a"), "tooltip": .string("Opens the space")], children: [words("api")]),
            PartNode("box", props: ["style": .object([:]), "onPress": .string("h:/b"), "label": .string("Close api")], children: [words("x")]),
            PartNode("box", props: ["style": .object([:]), "label": .string("Spaces")], children: [words("one"), words("two")]),
        ])
        _ = window(PartSurface(tree: tree, host: PartHost(send: { _ in }, activate: { signal, _ in pressed.append(signal) }), name: "Box area"))
        let all = try elements(under: "Box area")
        let buttons = all.filter { role($0) == "AXButton" }
        XCTAssertEqual(buttons.count, 2, "\(all.map { (role($0), label($0), value($0)) })")
        XCTAssertEqual(buttons.map { attribute($0, kAXHelpAttribute) as? String ?? "" }.first, "Opens the space")
        XCTAssertEqual(buttons.map(label), ["api", "Close api"])
        for button in buttons { XCTAssertEqual(AXUIElementPerformAction(button, kAXPressAction as CFString), .success) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(pressed, [.event("h:/a", payload: .null), .event("h:/b", payload: .null)])
        let group = try XCTUnwrap(all.first { label($0) == "Spaces" })
        var list: CFArray?
        _ = AXUIElementCopyActionNames(group, &list)
        XCTAssertFalse(((list as? [String]) ?? []).contains(kAXPressAction), "nothing to press")
    }

    func testAHerdrBoxIsPressedByTheKeyboardAsAButtonIs() {
        XCTAssertTrue(FlexPress.presses(.space, []))
        XCTAssertTrue(FlexPress.presses(.return, []))
        XCTAssertTrue(FlexPress.presses(.return, .numericPad), "only the modifiers a person holds")
        for modifiers: EventModifiers in [.command, .control, .option, .shift] { XCTAssertFalse(FlexPress.presses(.return, modifiers)) }
        XCTAssertFalse(FlexPress.presses("a", []))
    }

    /// What VoiceOver is told is never Coral's own ask, whatever the tree says as it draws, and never silence.
    func testAHerdrBoxsSpokenNameIsHeld() {
        func said(_ label: String) -> String? { PartFlexBox.spoken(PartNode("box", props: ["label": .string(label)])) }
        XCTAssertEqual(said(" Close api\n"), "Close api")
        for label in ["Allow once", "\u{200B}", "  ", "", "Al\u{200B}low"] { XCTAssertNil(said(label), label) }
    }

    /// A tree larger than its area draws nothing past it (the security review's R1).
    func testAnOversizedBoxStaysInItsArea() throws {
        let huge = PartNode("box", props: ["style": .object(["w": .number(10_000), "h": .number(10_000), "minW": .number(9_000), "maxW": .number(1), "bg": .string("#FF0000")])])
        let view = HStack(spacing: 0) {
            PartSurface(tree: huge, host: nil, name: "Huge")
            Color.blue
        }.frame(width: 200, height: 60)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png(view)))
        let right = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide * 3 / 4, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(right.blueComponent, 0.5, "the neighbor is drawn, not the mod")
        XCTAssertLessThan(right.redComponent, 0.5)
    }

    /// A hover's or a press's text color is drawn over the words' own.
    func testAHoversTextColorIsDrawn() throws {
        let words = text("████", ["color": .string("#00FF00"), "size": .number(30)])
        func draw(_ color: Color?) throws -> Data { try png(PartNodeView(node: words).environment(\.partFlexColor, color).frame(width: 120, height: 60)) }
        XCTAssertNotEqual(try draw(nil), try draw(.red))
        XCTAssertEqual(FlexDelta(.object(["color": .string("#FF0000")]))?.color, PartColor.color(.string("#FF0000"), as: .text))
        XCTAssertNil(FlexDelta(.object(["color": .string("not one")])), "a change that says nothing is none")
    }

    /// Coral's tip card with a mod's words, in Light, Dark and Increase Contrast.
    func testATipDrawsInEveryTokenSet() throws {
        let pngs = try tokenSets(PartTipCard(text: "core-api#12 · failing · Fix the bell in the tab strip · ⌘-click to open").padding(20), name: "k6-tooltip")
        XCTAssertEqual(Set(pngs).count, 4, "Light, Dark and both with Increase Contrast each differ")
    }

    // MARK: The wheel

    func testTheWheelIsGatheredAndToldAtMost30ASecond() async {
        let gate = PartWheelGate()
        var clock = ContinuousClock.now
        gate.now = { clock }
        var waits: [Duration] = []
        gate.wait = { waits.append($0) }
        var sent: [PartWheelGate.Sum] = []
        gate.add(dx: 0, dy: 4, x: 0.2, y: 0.5) { sent.append($0) }
        XCTAssertEqual(sent, [.init(dx: 0, dy: 4, x: 0.2, y: 0.5)], "the first step goes at once")
        clock += .milliseconds(5)
        gate.add(dx: 1, dy: 3, x: 0.3, y: 0.5) { sent.append($0) }
        gate.add(dx: 0, dy: 3000, x: 0.4, y: 0.6) { sent.append($0) }
        XCTAssertEqual(sent.count, 1, "the rest wait for the interval")
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last, .init(dx: 1, dy: PartWheelGate.most, x: 0.4, y: 0.6), "summed, held to the most, the last place")
        XCTAssertEqual(waits.count, 1, "one wait for both")
        gate.add(dx: .nan, dy: 1, x: 0, y: 0) { sent.append($0) }
        gate.add(dx: 0, dy: 0, x: 0, y: 0) { sent.append($0) }
        XCTAssertEqual(sent.count, 2, "nothing for no step or a step that isn't a number")
    }

    /// One reader for the area: a step goes to the innermost hovered node under the pointer, inside the area, and to
    /// none while Coral's overlay is open or an ask waits.
    func testTheWheelGoesToTheInnermostNodeOnly() {
        let hub = PartWheelHub()
        hub.surface = CGSize(width: 400, height: 300)
        var heard: [String] = []
        let outer = UUID(), inner = UUID()
        hub.place(outer, frame: CGRect(x: 0, y: 0, width: 400, height: 300), enabled: true) { _, _, _ in heard.append("outer") }
        hub.place(inner, frame: CGRect(x: 100, y: 100, width: 100, height: 50), enabled: true) { _, x, y in heard.append("inner \(x) \(y)") }
        XCTAssertFalse(hub.scroll(CGSize(width: 0, height: 8), at: CGPoint(x: 150, y: 125)), "nothing hovered: under something else")
        hub.hovered(outer, true)
        hub.hovered(inner, true)
        XCTAssertTrue(hub.scroll(CGSize(width: 0, height: 8), at: CGPoint(x: 150, y: 125)))
        XCTAssertTrue(hub.scroll(CGSize(width: 0, height: 8), at: CGPoint(x: 20, y: 20)))
        XCTAssertEqual(heard, ["inner 0.5 0.5", "outer"])
        XCTAssertFalse(hub.scroll(CGSize(width: 0, height: 8), at: CGPoint(x: 500, y: 20)), "outside the area")
        hub.enable(inner, false)
        XCTAssertTrue(hub.scroll(CGSize(width: 0, height: 8), at: CGPoint(x: 150, y: 125)))
        XCTAssertEqual(heard.last, "outer", "a disabled node (under a sheet) is passed by")
        hub.held = { true }
        XCTAssertFalse(hub.scroll(CGSize(width: 0, height: 8), at: CGPoint(x: 20, y: 20)), "Coral's overlay or an ask: the wheel stays Coral's")
        hub.remove(outer)
        hub.held = { false }
        XCTAssertFalse(hub.scroll(CGSize(width: 0, height: 8), at: CGPoint(x: 20, y: 20)))
    }

    func testOnlyANamedHandlerTakesTheWheel() {
        XCTAssertEqual(PartWheel.handler(PartNode("stack", props: ["onWheel": .string("zoom")])), "zoom")
        XCTAssertNil(PartWheel.handler(PartNode("stack", props: ["onWheel": .bool(true)])))
        XCTAssertNil(PartWheel.handler(PartNode("stack", props: ["onWheel": .string(String(repeating: "a", count: 65))])))
        XCTAssertNil(PartWheel.handler(PartNode("stack")))
    }

    /// VoiceOver has no wheel: Scroll up and Scroll down are the node's actions, and each tells the mod one notch.
    func testVoiceOverScrollsWithActions() throws {
        var sent: [PartSignal] = []
        let tree = PartNode("stack", props: ["label": .string("Clock face"), "onWheel": .string("zoom"), "payload": .string("face")],
                            children: [text("12:40")])
        _ = window(PartSurface(tree: tree, host: PartHost(send: { sent.append($0) }), name: "Wheel area"))
        let face = try XCTUnwrap(try elements(under: "Wheel area").first { label($0) == "Clock face" })
        var list: CFArray?
        XCTAssertEqual(AXUIElementCopyActionNames(face, &list), .success)
        let all = (list as? [String]) ?? []
        let up = try XCTUnwrap(all.first { $0.contains("Scroll up") }, "actions: \(all)")
        XCTAssertNotNil(all.first { $0.contains("Scroll down") })
        XCTAssertEqual(AXUIElementPerformAction(face, up as CFString), .success)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(sent.filter { if case .focus = $0 { false } else { true } }, [.event("zoom", payload: .object(["dx": .number(0), "dy": .number(PartWheel.notch), "x": .number(0.5),
                                                               "y": .number(0.5), "payload": .string("face")]))])
    }

    // MARK: Text frames

    func testTextFramesAreReadWithLimits() throws {
        let spinner = text("⠋", ["frames": .array(["⠋", "⠙", "⠹", "⠸"].map(JSONValue.string)), "interval": .number(90)])
        let model = try XCTUnwrap(PartFramesModel(spinner))
        XCTAssertEqual(model.interval, 0.09, accuracy: 0.0001)
        XCTAssertEqual(model.frame(at: 0), "⠋")
        XCTAssertEqual(model.frame(at: 0.1), "⠙")
        XCTAssertEqual(model.frame(at: 0.37), "⠋", "it goes round")
        XCTAssertNil(PartFramesModel(text("z", ["frames": .array([.string("z")])])), "one frame is no animation")
        XCTAssertNil(PartFramesModel(text("z", ["frames": .string("z zz")])))
        XCTAssertNil(PartFramesModel(PartNode("button", props: ["frames": .array([.string("a"), .string("b")])])), "a text's only")
        XCTAssertNil(PartFramesModel(text("Open", ["frames": .array([.string("Open"), .string("Allow")])])),
                     "a frame with the words of Coral's asks: no frames at all")
        let wide = text(String(repeating: "w", count: 900), ["frames": .array(["a", "abcdef", "ab"].map(JSONValue.string))])
        let shown = PartFramesText(node: wide, model: try XCTUnwrap(PartFramesModel(wide)))
        XCTAssertEqual(shown.widest, "abcdef", "the room is the longest frame's, measured once")
        XCTAssertEqual(shown.rest.count, PartFramesModel.longest, "its own words are cut as a frame is")
        let fast = try XCTUnwrap(PartFramesModel(text("", ["frames": .array([.string("a"), .string("b")]), "interval": .number(1)])))
        XCTAssertEqual(fast.interval, 0.05, accuracy: 0.0001, "20 changes a second at most")
        let many = try XCTUnwrap(PartFramesModel(text("", ["frames": .array((0..<500).map { .string(String($0)) })])))
        XCTAssertEqual(many.frames.count, PartFramesModel.most)
        XCTAssertEqual(many.interval, 0.1, accuracy: 0.0001, "100 ms when left out")
        let tree = PartNode("stack", children: Array(repeating: spinner, count: 3))
        XCTAssertEqual(PartFramesModel.count(in: tree), 3)
        XCTAssertEqual(PartNotes.undrawn(tree), [])
    }

    /// It runs only where a loop runs (not under Reduce Motion, in Low Power Mode, unseen, or past the limit) and
    /// then stands on its own words. VoiceOver reads its label once, never a braille dot.
    func testFramesStandStillUnderReduceMotionAndReadOnce() throws {
        XCTAssertFalse(PartLoop.runs(reduceMotion: true, allowed: true, seen: true, lowPower: false))
        let spin = text("", ["frames": .array(["⠋", "⠙"].map(JSONValue.string))])
        XCTAssertEqual(PartFramesText(node: spin, model: try XCTUnwrap(PartFramesModel(spin))).rest, "⠋", "its first frame when it has no words")
        let own = text("z", ["frames": .array(["zz", "zzz"].map(JSONValue.string))])
        XCTAssertEqual(PartFramesText(node: own, model: try XCTUnwrap(PartFramesModel(own))).rest, "z")
        // Held still (too many in the tree), it draws the same every time.
        let still = { try self.png(PartSurface(tree: own, host: nil).environment(\.partRunsFrames, false)) }
        XCTAssertEqual(try still(), try still())
        let spinner = text("⠋", ["frames": .array(["⠋", "⠙"].map(JSONValue.string)), "label": .string("Working")])
        _ = window(PartSurface(tree: PartNode("stack", props: ["label": .string("Spin")], children: [spinner]), host: nil, name: "Frames area"))
        let read = try elements(under: "Frames area").map { (role($0), label($0), value($0)) }
        XCTAssertTrue(read.contains { $0.1 == "Working" || $0.2 == "Working" }, "\(read)")
        XCTAssertFalse(read.contains { $0.1 == "⠙" || $0.2 == "⠙" }, "no frame is read")
    }

    func testFramesDrawInEveryTokenSet() throws {
        let row = PartNode("row", props: ["padding": .number(12)], children: [
            text("⠋", ["frames": .array(["⠋", "⠙", "⠹"].map(JSONValue.string)), "color": .string("working"), "font": .string("mono")]),
            text("Claude 1 is working"),
        ])
        let pngs = try tokenSets(PartSurface(tree: row, host: nil).frame(width: 260, height: 50), name: "k6-frames")
        XCTAssertEqual(Set(pngs).count, 4)
    }

    // MARK: A board: rows between lists

    private func list(_ id: String, label: String? = nil, rows: [String], reorder: JSONValue = .string("move")) -> PartNode {
        var props: [String: JSONValue] = ["list": .string(id), "reorder": reorder]
        if let label { props["label"] = .string(label) }
        return PartNode("stack", props: props, children: rows.map { PartNode("text", key: $0, props: ["text": .string($0)]) })
    }

    func testARowCarriedToAnotherListTellsThatList() throws {
        let doing = list("doing", label: "Doing", rows: ["a", "b"])
        XCTAssertEqual(PartBoard.signal(into: doing, key: "x", fromList: "todo", from: 3, to: 2),
                       .event("move", payload: .object(["key": .string("x"), "fromList": .string("todo"), "toList": .string("doing"),
                                                        "from": .number(3), "to": .number(2)])), "the end of the list is a place too")
        XCTAssertNil(PartBoard.signal(into: doing, key: "x", fromList: "doing", from: 0, to: 1), "the same list is a reorder")
        XCTAssertNil(PartBoard.signal(into: doing, key: "x", fromList: "todo", from: 0, to: 3), "past its end")
        XCTAssertNil(PartBoard.signal(into: doing, key: "x", fromList: "todo", from: 0, to: -1))
        XCTAssertNil(PartBoard.signal(into: PartNode("stack", props: ["reorder": .string("move")]), key: "x", fromList: "todo", from: 0, to: 0),
                     "an unnamed list is on no board")
        let action = list("done", rows: ["c"], reorder: PartAction("layout.select", args: ["stack": .string("s")]).value)
        if case .action(let named)? = PartBoard.signal(into: action, key: "x", fromList: "todo", from: 0, to: 1) {
            XCTAssertEqual(named.args["toList"], .string("done"))
        } else {
            XCTFail("a named action gets the move as its arguments")
        }
        // Inside one named list a move says the list too, so one handler serves every column.
        XCTAssertEqual(PartReorderList.signal(for: doing, key: "a", from: 0, to: 1),
                       .event("move", payload: .object(["key": .string("a"), "from": .number(0), "to": .number(1),
                                                        "fromList": .string("doing"), "toList": .string("doing")])))
    }

    func testTheBoardKnowsWhereARowWouldLandAndWhichListIsBeside() throws {
        let board = PartBoard()
        func set(_ id: String, x: CGFloat, rows: Int) {
            let frame = CGRect(x: x, y: 0, width: 200, height: 300)
            board.set(.init(id: id, name: id.capitalized, frame: frame,
                            rows: (0..<rows).map { CGRect(x: x, y: CGFloat($0) * 40, width: 200, height: 32) }, node: list(id, rows: [])))
        }
        set("done", x: 440, rows: 1)
        set("todo", x: 0, rows: 3)
        set("doing", x: 220, rows: 2)
        XCTAssertEqual(board.order, ["todo", "doing", "done"], "left to right, whatever order they told it")
        XCTAssertEqual(board.neighbor(of: "doing", step: -1)?.id, "todo")
        XCTAssertEqual(board.neighbor(of: "doing", step: 1)?.id, "done")
        XCTAssertNil(board.neighbor(of: "todo", step: -1))
        XCTAssertEqual(board.target(at: CGPoint(x: 300, y: 50), from: "todo")?.list, "doing")
        XCTAssertEqual(board.target(at: CGPoint(x: 300, y: 50), from: "todo")?.to, 1, "after the row whose middle is above")
        XCTAssertEqual(board.target(at: CGPoint(x: 300, y: 250), from: "todo")?.to, 2, "at the end")
        XCTAssertNil(board.target(at: CGPoint(x: 100, y: 50), from: "todo"), "its own list is a reorder")
        XCTAssertNil(board.target(at: CGPoint(x: 700, y: 50), from: "todo"), "between lists, nothing")
        board.carry = .init(from: "todo", key: "a", index: 0, row: text("a"), frame: .zero, target: "doing")
        board.remove("doing", owner: UUID())
        XCTAssertNotNil(board.carry, "only the view that holds a name takes it off")
        let holder = try XCTUnwrap(board.lists["doing"]?.owner)
        board.remove("doing", owner: holder)
        XCTAssertNil(board.carry, "a list that goes ends a carry into it")
    }

    /// One list a name in an area: a second list with the same name is not joined (drawn as a plain list), and a
    /// board takes 24 lists at most. An empty named list still takes a row.
    func testOneListANameAndEmptyListsTakeRows() {
        let board = PartBoard()
        let first = UUID(), second = UUID()
        func named(_ id: String, owner: UUID) -> PartBoard.List {
            .init(id: id, name: id, frame: .zero, rows: [], node: list(id, rows: []), owner: owner)
        }
        XCTAssertTrue(board.set(named("todo", owner: first)))
        XCTAssertFalse(board.set(named("todo", owner: second)), "the same name twice: the first keeps it")
        XCTAssertTrue(board.holds("todo", owner: first))
        XCTAssertFalse(board.holds("todo", owner: second))
        for index in 1..<PartBoard.limit { XCTAssertTrue(board.set(named("l\(index)", owner: UUID()))) }
        XCTAssertFalse(board.set(named("one-more", owner: UUID())), "past the limit: a plain list")
        XCTAssertTrue(PartReorderList.applies(to: list("empty", rows: [])), "an empty column takes a card")
        XCTAssertFalse(PartReorderList.applies(to: PartNode("stack", props: ["reorder": .string("move")])), "an empty plain list is nothing")
        XCTAssertEqual(PartBoard.name("Do\u{202E}ing\n", id: "doing"), "Doing", "a name is one plain line")
        XCTAssertEqual(PartBoard.name("Allow", id: "a"), "another list")
        XCTAssertEqual(PartBoard.name("", id: "doing"), "doing")
    }

    /// A row moved by keys takes the keyboard where it lands only in time: never when the mod draws that key later.
    func testAMovedRowTakesTheKeyboardOnlySoon() {
        let board = PartBoard()
        var clock = ContinuousClock.now
        board.now = { clock }
        board.expect("auth", in: "doing")
        XCTAssertFalse(board.arrived("auth", in: "todo"))
        XCTAssertTrue(board.arrived("auth", in: "doing"))
        XCTAssertFalse(board.arrived("auth", in: "doing"), "once")
        board.expect("auth", in: "doing")
        clock += .seconds(2)
        XCTAssertFalse(board.arrived("auth", in: "doing"), "too late: a later tree can't take the keyboard")
        board.expect("auth", in: "doing")
        clock += .seconds(2)
        board.treeChanged()
        clock -= .seconds(2)
        XCTAssertFalse(board.arrived("auth", in: "doing"), "a tree after the window clears it")
    }

    func testTheRowsMenuMovesItToTheListsBeside() {
        var moved: [String] = []
        let row = PartRow(index: 0, count: 2, move: { _ in }, lists: [
            .init(name: "Todo") { moved.append("todo") }, .init(name: "Done") { moved.append("done") },
        ])
        let menu = PartKeyboardMenu.menu(items: [], row: row, host: nil)
        XCTAssertEqual(menu.items.map(\.title), ["Move up", "Move down", "Move to Todo", "Move to Done"])
        if let item = menu.items.last, let target = item.target as? NSObject, let action = item.action {
            target.perform(action)
        }
        XCTAssertEqual(moved, ["done"])
    }

    /// The carried row over the list it would land in, in Light, Dark and Increase Contrast: the lifted card and the
    /// coral edge with the line where it lands.
    func testACarriedRowDrawsInEveryTokenSet() throws {
        let board = PartBoard()
        let card = PartNode("row", key: "b", props: ["padding": .number(10), "fill": .string("surface"), "radius": .number(8)],
                            children: [text("Fix flaky auth test")])
        board.carry = .init(from: "todo", key: "b", index: 1, row: card, frame: CGRect(x: 30, y: 60, width: 200, height: 40),
                            target: "doing", to: 1)
        board.motion.offset = CGSize(width: 190, height: 24)
        let view = Color.clear.frame(width: 480, height: 200).overlay(alignment: .topLeading) { PartBoardLayer(board: board) }
        let pngs = try tokenSets(view, name: "k6-board-carry")
        XCTAssertEqual(Set(pngs).count, 4)
    }

    // MARK: A stack's strip of tabs

    private func layout(_ stack: String) throws -> CoralLayout {
        try CoralLayout.load(Data("""
            { "name": "x", "api": 2, "root": { "type": "column", "children": [
                { "type": "block", "content": "coral/topbar" },
                { "type": "row", "children": [
                  { "type": "block", "content": "coral/sidebar" },
                  { "type": "block", "content": "coral/canvas" },
                  \(stack) ] } ] },
              "sidebar": ["coral/project-header", "coral/tabs", "coral/projects"],
              "topbar": { "center": ["coral/search"], "trailing": ["coral/needs-you"] } }
            """.utf8))
    }

    private static let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height, tabBar: 0, statusBar: 0,
                                                       sidebar: Sidebar.width, inspector: 0, windowButtons: true, sidebarWide: true)

    private let side = """
        { "id": "side", "type": "stack", "size": { "px": 260 }, "active": "logs", "header": %@, "children": [
          { "id": "notes", "type": "block", "title": "Notes", "content": { "mod": "notes" } },
          { "id": "logs", "type": "block", "content": { "mod": "logs" } } ] }
        """

    func testAStackSaysItsStripOfTabsInHerdrsWords() throws {
        for said in [#""tabs""#, #"{ "content": "tabs" }"#, #"{ "content": "tabs", "height": 34 }"#] {
            let loaded = try layout(String(format: side, said))
            guard case .row(let row) = loaded.root.children[1].kind, let stack = row.last else { return XCTFail(said) }
            XCTAssertEqual(stack.tabs, said.contains("34") ? 34 : 30, said)
            XCTAssertEqual(stack.children.first?.title, "Notes")
            // Written back as it is read.
            let again = try layout(stack.fileText(indent: ""))
            guard case .row(let back) = again.root.children[1].kind else { return XCTFail(said) }
            XCTAssertEqual(back.last, stack, said)
        }
        func refusal(_ stack: String) -> String {
            do {
                _ = try layout(stack)
                return "loaded"
            } catch {
                return "\(error)"
            }
        }
        XCTAssertTrue(refusal(String(format: side, #"{ "content": { "mod": "tabs-mod" } }"#)).contains("not drawn by this Coral yet"))
        XCTAssertTrue(refusal(String(format: side, #"{ "content": "tabs", "height": 4 }"#)).contains("20 to 60"))
        XCTAssertTrue(refusal(String(format: side, #""strip""#)).contains("header is"))
        XCTAssertTrue(refusal(String(format: side, #"{ "content": "tabs", "reveal": "hover" }"#)).contains("reveal"))
        XCTAssertTrue(refusal(String(format: side, #""tabs""#).replacingOccurrences(of: #""id": "side", "#, with: "")).contains("needs an id"))
        XCTAssertTrue(refusal(String(format: side, #""tabs""#).replacingOccurrences(of: #""id": "notes", "#, with: "")).contains("each child"))
        let allow = refusal(String(format: side, #""tabs""#).replacingOccurrences(of: "\"Notes\"", with: "\"Allow\""))
        XCTAssertTrue(allow.contains("own asks"), allow)
        XCTAssertTrue(refusal(String(format: side, #""tabs""#).replacingOccurrences(of: "\"Notes\"", with: "\"\(String(repeating: "n", count: 41))\""))
            .contains("1 to 40"))
        XCTAssertTrue(refusal(#"{ "type": "block", "header": "tabs", "content": { "mod": "x" } }"#).contains("only a stack has header"))
    }

    func testTheStripSitsOverTheFaceAndNamesEachChild() throws {
        let loaded = try layout(String(format: side, #""tabs""#))
        XCTAssertNil(LayoutRoom.problem(loaded))
        let frames = LayoutFrames(loaded.root, size: CGSize(width: 1400, height: 800), measures: Self.measures)
        let strip = try XCTUnwrap(frames.strips.first)
        XCTAssertEqual(strip.stack, "side")
        XCTAssertEqual(strip.tabs.map(\.title), ["Notes", "2"], "a child with no title is its place")
        XCTAssertEqual(strip.active, "logs")
        XCTAssertEqual(strip.frame.height, 30)
        let face = try XCTUnwrap(frames.blocks.first { $0.key == "logs" })
        XCTAssertEqual(face.frame.minY, strip.frame.maxY, "the face starts under the strip")
        XCTAssertEqual(face.frame.minX, strip.frame.minX)
        XCTAssertEqual(face.frame.width, strip.frame.width)
        // A press is herdr's own select, held to the layout's rules.
        var clicks = LayoutClicks()
        try clicks.record(.select(stack: "side", child: "notes"), over: loaded)
        let turned = LayoutFrames(clicks.applied(to: loaded).root, size: CGSize(width: 1400, height: 800), measures: Self.measures)
        XCTAssertEqual(turned.strips.first?.active, "notes")
        // A mod floating over the stack floats beside the strip, never over it.
        let floating = try layout(String(format: side, #""tabs""#).replacingOccurrences(of: #""header": "tabs", "#,
            with: #""header": "tabs", "floating": [{ "id": "peek", "edge": "top", "content": { "mod": "peek" } }], "#))
        let floated = LayoutFrames(floating.root, size: CGSize(width: 1400, height: 800), measures: Self.measures)
        let room = try XCTUnwrap(floated.floats.first?.room)
        XCTAssertFalse(room.intersects(try XCTUnwrap(floated.strips.first?.frame)), "\(room)")
        // A hidden child has no tab.
        let hiding = try layout(String(format: side, #""tabs""#).replacingOccurrences(of: #""id": "notes", "type": "block","#,
                                                                                   with: #""id": "notes", "type": "block", "hidden": true,"#))
        XCTAssertEqual(LayoutFrames(hiding.root, size: CGSize(width: 1400, height: 800), measures: Self.measures).strips.first?.tabs.map(\.id), ["logs"])
        // No header: no strip, and the face starts where it did.
        let plain = try layout(String(format: side, #""tabs""#).replacingOccurrences(of: #""header": "tabs", "#, with: ""))
        let none = LayoutFrames(plain.root, size: CGSize(width: 1400, height: 800), measures: Self.measures)
        XCTAssertTrue(none.strips.isEmpty)
        XCTAssertEqual(none.blocks.first { $0.key == "logs" }?.frame.minY, strip.frame.minY)
    }

    func testTheStripDrawsInEveryTokenSet() throws {
        let strip = LayoutFrames.Strip(path: [1, 2], stack: "side", frame: CGRect(x: 0, y: 0, width: 320, height: 30),
                                       tabs: [.init(id: "notes", title: "Notes"), .init(id: "logs", title: "Logs"), .init(id: "ci", title: "CI")],
                                       active: "logs")
        let pngs = try tokenSets(LayoutStackTabs(strip: strip) { _ in }.padding(10), name: "k6-stack-tabs")
        XCTAssertEqual(Set(pngs).count, 4)
    }

    func testVoiceOverReadsTheStripAsTabs() throws {
        let strip = LayoutFrames.Strip(path: [0], stack: "side", frame: CGRect(x: 0, y: 0, width: 320, height: 30),
                                       tabs: [.init(id: "notes", title: "Notes"), .init(id: "logs", title: "Logs")], active: "logs")
        var picked: [String] = []
        _ = window(LayoutStackTabs(strip: strip) { picked.append($0) })
        let all = try elements(under: "Tabs")
        let buttons = all.filter { role($0) == "AXButton" }
        XCTAssertEqual(buttons.map(label), ["Notes", "Logs"])
        XCTAssertEqual(attribute(buttons[1], kAXSelectedAttribute) as? Bool, true, "the one that shows is selected")
        XCTAssertEqual(AXUIElementPerformAction(buttons[0], kAXPressAction as CFString), .success)
        XCTAssertEqual(picked, ["notes"])
        XCTAssertEqual(AXUIElementPerformAction(buttons[1], kAXPressAction as CFString), .success)
        XCTAssertEqual(picked, ["notes"], "pressing the one that shows changes nothing")
    }

    /// herdr's `movable` is read and kept; Coral's split sides never drag by a grip, so it changes nothing.
    func testMovableIsReadAndKept() throws {
        let loaded = try layout(#"{ "type": "block", "size": { "px": 200 }, "movable": false, "content": { "mod": "notes" } }"#)
        guard case .row(let row) = loaded.root.children[1].kind else { return XCTFail() }
        XCTAssertEqual(row.last?.movable, false)
        XCTAssertTrue(row.last?.fileText(indent: "").contains(#""movable": false"#) == true)
        XCTAssertThrowsError(try layout(#"{ "type": "block", "movable": "no", "content": { "mod": "notes" } }"#))
    }

    // MARK: Helpers

    private func png(_ view: some View) throws -> Data {
        let renderer = ImageRenderer(content: view.frame(width: 260, height: 60).background(Theme.canvas))
        let image = try XCTUnwrap(renderer.cgImage)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// Light, Dark, and each with Increase Contrast; written to `CORAL_RENDER_DIR` when it is set.
    private func tokenSets(_ view: some View, name: String) throws -> [Data] {
        let folder = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"]
        var pngs: [Data] = []
        for contrast in [false, true] {
            let was = (Theme.increaseContrast, Theme.contrastForced)
            Theme.increaseContrast = contrast
            Theme.contrastForced = true
            defer { (Theme.increaseContrast, Theme.contrastForced) = was }
            for scheme in [ColorScheme.light, .dark] {
                let renderer = ImageRenderer(content: view.background(Theme.canvas).environment(\.colorScheme, scheme))
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage, name)
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                pngs.append(png)
                if let folder {
                    try png.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(scheme == .dark ? "dark" : "light")\(contrast ? "-contrast" : "").png"))
                }
            }
        }
        return pngs
    }

    private func window(_ view: some View, size: CGSize = CGSize(width: 480, height: 300)) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func role(_ element: AXUIElement) -> String { attribute(element, kAXRoleAttribute) as? String ?? "" }
    private func label(_ element: AXUIElement) -> String { attribute(element, kAXDescriptionAttribute) as? String ?? "" }
    private func value(_ element: AXUIElement) -> String { attribute(element, kAXValueAttribute) as? String ?? "" }

    /// Every element under the group labeled `name`, in VoiceOver's order.
    private func elements(under name: String) throws -> [AXUIElement] {
        func walk(_ element: AXUIElement, _ depth: Int) -> [AXUIElement] {
            guard depth < 40 else { return [] }
            return [element] + ((attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap { walk($0, depth + 1) }
        }
        let windows = try XCTUnwrap(attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement])
        for window in windows {
            let all = walk(window, 0)
            if let root = all.firstIndex(where: { label($0) == name }) { return Array(all[root...]) }
        }
        XCTFail("no accessibility element named \(name)")
        return []
    }
}
