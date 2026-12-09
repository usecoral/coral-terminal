import AppKit
import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// The rest of P2.3 (docs/36 §9.1, §9.4): menus, reordering, sheets, the
/// canvas and loops. Nothing here types or clicks: what a press would send is asked of the same code a press runs,
/// and what is drawn is rendered offscreen.
@MainActor
final class PartInteractionTests: XCTestCase {
    private func text(_ value: String, key: String? = nil) -> PartNode { PartNode("text", key: key, props: ["text": .string(value)]) }

    private func png(_ tree: PartNode, _ scheme: ColorScheme = .dark, name: String = "Open PRs") throws -> Data {
        let view = PartSurface(tree: tree, host: nil, name: name).frame(width: 540, height: 420).background(Theme.canvas).environment(\.colorScheme, scheme)
        let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func pixel(_ data: Data, x: Int, y: Int) throws -> NSColor {
        try XCTUnwrap(XCTUnwrap(NSBitmapImageRep(data: data)).colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }

    // MARK: Menus (M1)

    func testAMenusItemsAreTheNodesOwn() {
        let open = PartAction("url.open", args: ["url": .string("https://example.com/412")])
        let row = PartNode("row", props: ["menu": .array([
            .object(["label": .string("Open on GitHub"), "action": .string("url.open"), "args": .object(["url": .string("https://example.com/412")])]),
            .object(["label": .string("Copy link"), "onPress": .string("copy"), "payload": .number(412)]),
            .object(["label": .string("Close PR"), "onPress": .string("close"), "destructive": .bool(true), "disabled": .bool(true)]),
            .object(["label": .string("Does nothing")]),
            .object(["onPress": .string("nameless")]),
            .string("not an item"),
        ])])
        let items = PartMenuItem.items(of: row)
        XCTAssertEqual(items.map(\.label), ["Open on GitHub", "Copy link", "Close PR", "Does nothing"])
        XCTAssertEqual(items.map(\.signal), [.action(open), .event("copy", payload: .number(412)), .event("close", payload: .null), nil])
        XCTAssertEqual(items.map(\.disabled), [false, false, true, true], "an item that does nothing is dimmed")
        XCTAssertEqual(items.map(\.destructive), [false, false, true, false])
        let many = PartNode("row", props: ["menu": .array((0..<50).map { .object(["label": .string("Item \($0)"), "onPress": .string("x")]) })])
        XCTAssertEqual(PartMenuItem.items(of: many).count, PartMenuItem.limit)
        XCTAssertEqual(PartMenuItem.items(of: PartNode("row", props: ["menu": .string("x")])), [])
    }

    /// The keyboard's menu (⌃↵) holds the same items as right-click, and for a row Move up and Move down, dimmed at
    /// the ends and never hidden.
    func testTheKeyboardMenuIsTheSameMenu() throws {
        var sent: [PartSignal] = [], moved: [Int] = []
        var kinds: [ModActivation] = []
        let host = PartHost(send: { sent.append($0) }, activate: { sent.append($0); kinds.append($1) })
        let items = PartMenuItem.items(of: PartNode("row", props: ["menu": .array([.object(["label": .string("Copy link"), "onPress": .string("copy")])])]))
        let first = PartKeyboardMenu.menu(items: items, row: PartRow(index: 0, count: 3) { moved.append($0) }, host: host)
        XCTAssertEqual(first.items.map(\.title), ["Copy link", "", "Move up", "Move down"])
        XCTAssertEqual(first.items.map(\.isEnabled), [true, false, false, true], "Move up is dimmed on the first row")
        let last = PartKeyboardMenu.menu(items: [], row: PartRow(index: 2, count: 3) { moved.append($0) }, host: host)
        XCTAssertEqual(last.items.map(\.title), ["Move up", "Move down"])
        XCTAssertEqual(last.items.map(\.isEnabled), [true, false])
        // Picking an item is what the menu does when a person picks it.
        for item in [first.items[0], first.items[3], last.items[0]] {
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        XCTAssertEqual(sent, [.event("copy", payload: .null)])
        XCTAssertEqual(kinds, [.menu], "a menu item is the person's, as a menu item (docs/39 section 1.2)")
        XCTAssertEqual(moved, [1, -1])
        XCTAssertTrue(PartKeyboardMenu.menu(items: [], row: nil, host: host).items.isEmpty)
    }

    // MARK: Reordering (M2, M3)

    private var list: PartNode {
        PartNode("stack", props: ["reorder": .string("moved"), "gap": .number(0)], children: [
            PartNode("row", key: "412", props: ["label": .string("Search p95 under 200 ms")], children: [text("Search p95 under 200 ms")]),
            PartNode("row", key: "409", children: [PartNode("shape"), text("Latency badge in README")]),
            PartNode("row", key: "405", children: [text("Fix flaky auth test")]),
            PartNode("row", key: "398", children: [text("Bench runs table")]),
        ])
    }

    func testAMoveSaysWhichRowAndWhere() {
        XCTAssertTrue(PartReorderList.applies(to: list))
        XCTAssertEqual(PartReorderList.signal(for: list, key: "405", from: 2, to: 1),
                       .event("moved", payload: .object(["key": .string("405"), "from": .number(2), "to": .number(1)])))
        XCTAssertNil(PartReorderList.signal(for: list, key: "405", from: 2, to: 2), "dropped where it was: nothing moved")
        XCTAssertNil(PartReorderList.signal(for: list, key: "412", from: 0, to: -1), "the first row has no place above it")
        XCTAssertNil(PartReorderList.signal(for: list, key: "398", from: 3, to: 4))
        // A named action gets the same three beside its own values.
        var acts = list
        acts.props["reorder"] = PartAction("part.state.set", args: ["list": .string("prs")]).value
        XCTAssertEqual(PartReorderList.signal(for: acts, key: "412", from: 0, to: 3), .action(PartAction("part.state.set", args: [
            "list": .string("prs"), "key": .string("412"), "from": .number(0), "to": .number(3),
        ])))
        // Rows are told apart by their keys: without one each, or with one used twice, it is a plain stack.
        var unkeyed = list
        unkeyed.children[1].key = nil
        XCTAssertFalse(PartReorderList.applies(to: unkeyed))
        unkeyed.children[1].key = "412"
        XCTAssertFalse(PartReorderList.applies(to: unkeyed))
        XCTAssertFalse(PartReorderList.applies(to: PartNode("stack", props: ["reorder": .string("moved")])))
        XCTAssertFalse(PartReorderList.applies(to: PartNode("stack", children: list.children)), "no reorder: no rows")
    }

    /// Where a dragged row lands: after every other row whose middle is above the middle of the card.
    func testWhereADraggedRowLands() {
        let frames = (0..<4).map { CGRect(x: 0, y: CGFloat($0) * 40, width: 480, height: 40) }
        XCTAssertEqual(PartReorderList.landing(of: 2, middle: 100, frames: frames), 2, "not moved")
        XCTAssertEqual(PartReorderList.landing(of: 2, middle: 61, frames: frames), 2, "past the row above's middle, not before")
        XCTAssertEqual(PartReorderList.landing(of: 2, middle: 59, frames: frames), 1)
        XCTAssertEqual(PartReorderList.landing(of: 2, middle: -500, frames: frames), 0, "far above: first")
        XCTAssertEqual(PartReorderList.landing(of: 2, middle: 141, frames: frames), 3)
        XCTAssertEqual(PartReorderList.landing(of: 2, middle: 9_000, frames: frames), 3, "far below: last")
        XCTAssertEqual(PartReorderList.landing(of: 0, middle: 20, frames: [frames[0]]), 0, "a list of one")
    }

    func testARowIsCalledByItsLabelOrItsFirstWords() {
        XCTAssertEqual(list.children.map(PartReorderList.name(of:)), ["Search p95 under 200 ms", "Latency badge in README", "Fix flaky auth test", "Bench runs table"])
        XCTAssertEqual(PartReorderList.name(of: PartNode("row", children: [PartNode("shape")])), "Row")
    }

    func testAReorderListDrawsItsRows() throws {
        var plain = list
        plain.props["reorder"] = nil
        // At rest the list looks as the same stack does: the ring, the hints and the line show only in use.
        XCTAssertEqual(try png(list), try png(plain))
    }

    // MARK: Sheets (T1, T2)

    private var confirm: PartNode {
        PartNode("sheet", props: ["title": .string("Merge #412?"), "line": .string("Search p95 under 200 ms · 3/3 checks"), "actions": .array([
            .object(["label": .string("Cancel"), "onPress": .string("close")]),
            .object(["label": .string("Merge"), "onPress": .string("merge"), "payload": .number(412)]),
        ])])
    }

    private var form: PartNode {
        PartNode("sheet", props: ["title": .string("Review #409"), "fields": .array([
            .object(["name": .string("comment"), "label": .string("Comment"), "value": .string("Badge reads well.")]),
            .object(["name": .string("verdict"), "label": .string("Verdict"), "options": .array([
                .string("Approve"), .object(["value": .string("changes"), "label": .string("Request changes")]), .string("Comment"), .string("Approve"),
            ])]),
            .object(["name": .string("comment"), "label": .string("A name used twice")]),
            .object(["label": .string("No name")]),
        ]), "actions": .array([
            .object(["label": .string("Send"), "onPress": .string("send"), "primary": .bool(true)]),
            .object(["label": .string("Cancel"), "onPress": .string("close"), "cancel": .bool(true)]),
            .object(["label": .string("Docs"), "action": .string("url.open"), "args": .object(["url": .string("https://example.com")])]),
            .object(["label": .string("A fourth")]),
        ])])
    }

    func testASheetIsReadFromItsNode() throws {
        let sheet = try XCTUnwrap(PartSheetModel(confirm))
        XCTAssertEqual(sheet.title, "Merge #412?")
        XCTAssertEqual(sheet.actions.map(\.label), ["Cancel", "Merge"])
        XCTAssertEqual(sheet.primary, 1, "unmarked: the last button confirms")
        XCTAssertEqual(sheet.cancel, 0, "and the first cancels")
        XCTAssertEqual(sheet.signal(for: sheet.actions[1], values: sheet.start()), .event("merge", payload: .object(["values": .object([:]), "payload": .number(412)])))
        XCTAssertNil(sheet.refusal)

        let review = try XCTUnwrap(PartSheetModel(form))
        XCTAssertEqual(review.fields.map(\.name), ["comment", "verdict"], "a field has a name of its own")
        XCTAssertEqual(review.fields[1].options.map(\.id), ["Approve", "changes", "Comment"])
        XCTAssertEqual(review.fields[1].options.map(\.label), ["Approve", "Request changes", "Comment"])
        XCTAssertEqual(review.start(), ["comment": "Badge reads well.", "verdict": "Approve"], "a picker always has one picked")
        XCTAssertEqual(review.actions.count, PartSheetModel.actionLimit)
        XCTAssertEqual(review.primary, 0)
        XCTAssertEqual(review.cancel, 1)
        // A button's handler hears what the fields hold; a named action is the host's and carries only its own values.
        XCTAssertEqual(review.signal(for: review.actions[0], values: ["comment": "Units look right.", "verdict": "changes"]),
                       .event("send", payload: .object(["values": .object(["comment": .string("Units look right."), "verdict": .string("changes")])])))
        XCTAssertEqual(review.signal(for: review.actions[2], values: [:]), .action(PartAction("url.open", args: ["url": .string("https://example.com")])))

        // One button: it confirms, and nothing is Esc's.
        let one = try XCTUnwrap(PartSheetModel(PartNode("sheet", props: ["title": .string("Done"), "actions": .array([.object(["label": .string("OK"), "onPress": .string("ok")])])])))
        XCTAssertEqual(one.primary, 0)
        XCTAssertNil(one.cancel)
        XCTAssertNil(PartSheetModel(PartNode("stack")))
    }

    /// What Coral won't draw as a sheet or a menu item, whatever the check said: Coral's own words, and a sheet
    /// with no way out. And a second sheet never shows what was typed into the first.
    func testASheetCanNotPassForCoralsOwnOrLockTheArea() throws {
        func sheet(_ title: String, _ labels: [String], handler: String? = "x") -> PartNode {
            PartNode("sheet", props: ["title": .string(title), "actions": .array(labels.map { label in
                .object(handler.map { ["label": .string(label), "onPress": .string($0)] } ?? ["label": .string(label)])
            })])
        }
        for lookalike in [sheet("Claude wants to run rm -rf", ["Cancel", "OK"]), sheet("Run it?", ["Deny", "Allow"]), sheet("Run it?", ["No", "Аllоw"]),
                          sheet("Turn on sync?", ["No", "Yes"])] {
            XCTAssertNotNil(PartSheetModel(lookalike)?.refusal)
            XCTAssertNil(PartSheetModel.first(in: PartNode("stack", children: [lookalike, confirm]))?.refusal)
            XCTAssertEqual(PartSheetModel.first(in: PartNode("stack", children: [lookalike, confirm]))?.title, "Merge #412?", "the next sheet that may be drawn")
        }
        XCTAssertEqual(PartSheetModel(sheet("Stuck", ["OK"], handler: nil))?.refusal, "a sheet needs a button that does something")
        XCTAssertEqual(PartSheetModel(sheet("Stuck", []))?.refusal, "a sheet needs a button that does something")
        XCTAssertNil(PartSheetModel.first(in: sheet("Stuck", [])))
        XCTAssertEqual(PartNotes.undrawn(sheet("Run it?", ["Deny", "Allow"])), ["sheet is not drawn: a sheet can't use the words of Coral's own asks (\"deny\")"])
        let menu = PartNode("row", props: ["menu": .array([.object(["label": .string("Allow"), "onPress": .string("x")]), .object(["label": .string("Copy"), "onPress": .string("c")])])])
        XCTAssertEqual(PartMenuItem.items(of: menu).map(\.label), ["Copy"])
        XCTAssertEqual(PartNotes.undrawn(menu), ["a menu item is left out: it uses the words of Coral's own asks"])
        // The first of two buttons marked to confirm: Esc is the other one's.
        let flipped = try XCTUnwrap(PartSheetModel(PartNode("sheet", props: ["title": .string("Send?"), "actions": .array([
            .object(["label": .string("Send"), "onPress": .string("send"), "primary": .bool(true)]), .object(["label": .string("Back"), "onPress": .string("back")])])])))
        XCTAssertEqual([flipped.primary, flipped.cancel], [0, 1])
        // One sheet's words never go out with another's: only its own fields are sent.
        let review = try XCTUnwrap(PartSheetModel(form))
        XCTAssertEqual(review.signal(for: review.actions[0], values: ["comment": "mine", "leftover": "from the sheet before"]),
                       .event("send", payload: .object(["values": .object(["comment": .string("mine"), "verdict": .string("Approve")])])))
        XCTAssertNotEqual(review.identity, try XCTUnwrap(PartSheetModel(confirm)).identity)
    }

    func testAPartShowsOneSheetTheFirstInItsTree() throws {
        let tree = PartNode("stack", children: [text("Open PRs"), PartNode("row", children: [confirm]), form])
        XCTAssertEqual(PartSheetModel.first(in: tree)?.title, "Merge #412?")
        XCTAssertNil(PartSheetModel.first(in: PartNode("stack", children: [text("x")])))
        XCTAssertNil(PartSheetModel.first(in: nil))
    }

    /// The sheet is drawn over the Part's own area, which dims under it; where it stands in the tree it takes no room.
    func testASheetDimsOnlyThePartsArea() throws {
        let board = PartNode("stack", props: ["padding": .number(16)], children: [text("Open PRs"), PartNode("spacer")])
        var asking = board
        asking.children.insert(confirm, at: 0)
        for scheme in [ColorScheme.dark, .light] {
            let plain = try png(board, scheme), sheet = try png(asking, scheme)
            XCTAssertNotEqual(plain, sheet)
            // Bottom left: nothing of the sheet there, only the area, dimmed.
            let before = try pixel(plain, x: 10, y: 400), after = try pixel(sheet, x: 10, y: 400)
            XCTAssertLessThan(after.brightnessComponent, before.brightnessComponent + (scheme == .dark ? 0.001 : -0.05), "\(scheme)")
            // The card stands on the dim: at the top, in the middle.
            XCTAssertNotEqual(try pixel(sheet, x: 270, y: 30), after, "\(scheme)")
        }
        XCTAssertNotEqual(try png(asking, .light), try png(asking, .dark), "the sheet follows the theme")
        var form = board
        form.children.append(self.form)
        XCTAssertNotEqual(try png(form), try png(asking), "fields and a picker are drawn")
    }

    /// VoiceOver lands in the sheet and reads whose it is first; what is under it is not read until it is gone.
    func testVoiceOverReadsTheSheetAndNothingUnderIt() throws {
        let tree = PartNode("stack", children: [text("Under the sheet"), PartNode("button", props: ["label": .string("Refresh"), "onPress": .string("refresh")]), form])
        var sent: [PartSignal] = []
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 540, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PartSurface(tree: tree, host: PartHost(send: { sent.append($0) }), name: "Sheet VO").frame(width: 540, height: 420))
        window.orderBack(nil)
        addTeardownBlock { @MainActor in window.close() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))

        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func walk(_ element: AXUIElement, _ depth: Int) -> [(role: String, label: String, value: String, element: AXUIElement)] {
            guard depth < 40 else { return [] }
            let own = (attribute(element, kAXRoleAttribute) as? String ?? "", attribute(element, kAXDescriptionAttribute) as? String ?? "",
                       attribute(element, kAXValueAttribute) as? String ?? "", element)
            return [own] + ((attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap { walk($0, depth + 1) }
        }
        let windows = try XCTUnwrap(attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement])
        let all = windows.map { walk($0, 0) }.first { $0.contains { $0.label == "Sheet VO" } } ?? []
        let said = all.map { $0.label.isEmpty ? $0.value : $0.label }.filter { !$0.isEmpty }
        XCTAssertTrue(said.contains("Sheet VO, Review #409"), "\(said)")
        XCTAssertTrue(said.contains("Review #409"))
        XCTAssertTrue(said.contains("Comment"))
        XCTAssertTrue(said.contains("Request changes"))
        XCTAssertFalse(said.contains("Under the sheet"), "what is under the sheet is not read: \(said)")
        XCTAssertFalse(said.contains("Refresh"))
        // A press from VoiceOver on the sheet's button is the button's press, with what the fields hold.
        let send = try XCTUnwrap(all.first { $0.role == "AXButton" && $0.label == "Send" }?.element)
        XCTAssertEqual(AXUIElementPerformAction(send, kAXPressAction as CFString), .success)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(sent.filter { if case .focus = $0 { false } else { true } },
                       [.event("send", payload: .object(["values": .object(["comment": .string("Badge reads well."), "verdict": .string("Approve")])]))])
    }

    // MARK: The canvas (T5)

    func testZoomKeepsThePointUnderThePointer() {
        let view = PartCanvasView(zoom: 1, offset: CGSize(width: 20, height: 10))
        let pointer = CGPoint(x: 120, y: 60)
        let closer = view.zoomed(by: 2, around: pointer)
        XCTAssertEqual(closer.zoom, 2)
        // The drawing's point under the pointer before is under it after.
        let before = CGPoint(x: (pointer.x - view.offset.width) / view.zoom, y: (pointer.y - view.offset.height) / view.zoom)
        let after = CGPoint(x: (pointer.x - closer.offset.width) / closer.zoom, y: (pointer.y - closer.offset.height) / closer.zoom)
        XCTAssertEqual(before.x, after.x, accuracy: 0.001)
        XCTAssertEqual(before.y, after.y, accuracy: 0.001)
        // Held to 25% and 400%.
        XCTAssertEqual(view.zoomed(by: 100, around: pointer).zoom, 4)
        XCTAssertEqual(view.zoomed(by: 0.001, around: pointer).zoom, 0.25)
        XCTAssertEqual(PartCanvasView(zoom: 4).zoomed(by: 2, around: pointer), PartCanvasView(zoom: 4), "at the end nothing moves")
        XCTAssertEqual(view.panned(by: CGSize(width: -5, height: 7)).offset, CGSize(width: 15, height: 17))
        XCTAssertEqual(PartCanvasView(zoom: 1.25).percent, "125%")
    }

    func testFitShowsTheWholeDrawing() {
        let room = CGSize(width: 480, height: 400)
        let wide = PartCanvasView.fitting(CGSize(width: 864, height: 300), in: room)
        XCTAssertEqual(wide.zoom, 0.5, accuracy: 0.001)
        XCTAssertEqual(wide.offset.width, 24, accuracy: 0.001, "the margin on each side")
        XCTAssertEqual(wide.offset.height, (400 - 150) / 2, accuracy: 0.001, "and centered the other way")
        let small = PartCanvasView.fitting(CGSize(width: 100, height: 50), in: room)
        XCTAssertEqual(small.zoom, 1, "a small drawing is not blown up")
        XCTAssertEqual(small.offset, CGSize(width: 190, height: 175))
        XCTAssertEqual(PartCanvasView.fitting(CGSize(width: 100_000, height: 10), in: room).zoom, 0.25)
        XCTAssertEqual(PartCanvasView.fitting(.zero, in: room), PartCanvasView())
        // A canvas can't be lost off its own edge: some of the drawing stays in view.
        let lost = PartCanvasView(zoom: 1, offset: CGSize(width: -9_000, height: 9_000)).held(content: CGSize(width: 300, height: 200), in: room)
        XCTAssertEqual(lost.offset, CGSize(width: -260, height: 360))
    }

    func testACanvasDrawsItsNodesWhereTheyAre() throws {
        func box(_ label: String, x: Double, y: Double) -> PartNode {
            PartNode("row", key: label, props: ["x": .number(x), "y": .number(y), "fill": .string("surface"), "radius": .number(9), "padding": .number(10)], children: [text(label)])
        }
        let graph = PartNode("canvas", children: [box("main", x: 20, y: 120), box("search-p95", x: 130, y: 40)])
        var moved = graph
        moved.children[1].props["x"] = .number(260)
        XCTAssertNotEqual(try png(graph), try png(PartNode("canvas")), "the boxes are drawn")
        XCTAssertNotEqual(try png(graph), try png(moved), "each where its x and y put it")
        XCTAssertNotEqual(try png(PartNode("canvas")), try png(PartNode("stack")), "an empty canvas still shows its dots and Coral's control")
        XCTAssertNotEqual(try png(graph, .light), try png(graph, .dark))
        XCTAssertEqual(PartNotes.undrawn(graph), [])
    }

    // MARK: Loops

    func testALoopSwingsBetweenItsEnds() throws {
        let pulse = try XCTUnwrap(PartLoopModel(PartNode("loop", props: ["property": .string("opacity"), "from": .number(0.4), "to": .number(1), "period": .number(1_200)])))
        XCTAssertEqual(pulse.period, 1.2)
        XCTAssertEqual(pulse.value(at: 0), 0.4, accuracy: 0.0001)
        XCTAssertEqual(pulse.value(at: 0.6), 1, accuracy: 0.0001, "halfway through it is at the far end")
        XCTAssertEqual(pulse.value(at: 1.2), 0.4, accuracy: 0.0001, "and back where it started")
        XCTAssertEqual(pulse.value(at: 0.3), 0.7, accuracy: 0.0001)
        XCTAssertEqual(pulse.rest, 1, "standing still it shows in full")
        // A turn goes round and starts over.
        let spin = try XCTUnwrap(PartLoopModel(PartNode("loop", props: ["property": .string("rotate"), "period": .number(900)])))
        XCTAssertEqual(spin.value(at: 0.45), 180, accuracy: 0.0001)
        XCTAssertEqual(spin.value(at: 0.9), 0, accuracy: 0.0001)
        // Nothing in a tree is trusted: values are held, a property Coral doesn't run is no loop.
        let wild = try XCTUnwrap(PartLoopModel(PartNode("loop", props: ["property": .string("scale"), "from": .number(-9), "to": .number(900), "period": .number(1)])))
        XCTAssertEqual([wild.from, wild.to, wild.period], [0.1, 4, 0.2])
        // Opacity never strobes: at most 2.5 times a second.
        XCTAssertEqual(PartLoopModel(PartNode("loop", props: ["property": .string("opacity"), "period": .number(1)]))?.period, 0.4)
        XCTAssertNil(PartLoopModel(PartNode("loop", props: ["property": .string("width")])))
        XCTAssertNil(PartLoopModel(PartNode("loop")))
    }

    func testALoopRunsOnlyWhileItCanBeSeen() throws {
        XCTAssertTrue(PartLoop.runs(reduceMotion: false, allowed: true, seen: true, lowPower: false))
        XCTAssertFalse(PartLoop.runs(reduceMotion: true, allowed: true, seen: true, lowPower: false), "Reduce Motion")
        XCTAssertFalse(PartLoop.runs(reduceMotion: false, allowed: true, seen: false, lowPower: false), "its window doesn't show")
        XCTAssertFalse(PartLoop.runs(reduceMotion: false, allowed: true, seen: true, lowPower: true), "Low Power Mode")
        XCTAssertFalse(PartLoop.runs(reduceMotion: false, allowed: false, seen: true, lowPower: false), "too many loops in one tree")
        func dot(_ props: [String: JSONValue]) -> PartNode {
            PartNode("loop", props: props, children: [PartNode("shape", props: ["kind": .string("circle"), "fill": .string("working"), "width": .number(40), "height": .number(40)])])
        }
        let tree = PartNode("stack", children: Array(repeating: dot(["property": .string("opacity")]), count: 17))
        XCTAssertEqual(PartLoopModel.count(in: tree), 17)
        XCTAssertGreaterThan(PartLoopModel.count(in: tree), PartLoopModel.limit)
        // In a render nothing is seen, so a loop stands at its rest: in full, as the same thing without a loop.
        let still = PartNode("stack", children: [PartNode("stack", children: dot([:]).children)])
        XCTAssertEqual(try png(PartNode("stack", children: [dot(["property": .string("opacity"), "from": .number(0.1)])])), try png(still))
        XCTAssertEqual(try png(PartNode("stack", children: [dot([:])])), try png(still), "a loop of nothing Coral runs still shows what is inside")
    }
}
