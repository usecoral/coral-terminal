import AppKit
import CoralKit
import CoralParts
import SwiftUI
import XCTest
@testable import CoralTerminal

/// K13 (docs/39 section 15): the `editor` primitive. What is typed reaches the mod in pauses, never a keystroke at a
/// time; ⌘S saves as the person's act; Tab, ⇧Tab and Return edit as in a code editor; the mod's own value replaces the
/// text and an echo of what was typed never does; it draws in Light, Dark and Increase Contrast; through the real
/// runner a mod gets its changes and its save. Every test uses its own temp folder; nothing reads the person's own.
@MainActor
final class PartEditorTests: XCTestCase {
    private var root: URL!
    private var managers: [PartsManager] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PartEditor-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for manager in managers {
            manager.stop()
            for id in manager.parts.keys { await manager.client.unload(part: id) }
        }
        managers = []
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    @MainActor
    private final class Heard {
        var sent: [PartSignal] = []
        var activated: [(PartSignal, ModActivation)] = []
        var host: PartHost {
            PartHost(send: { [unowned self] in sent.append($0) }, activate: { [unowned self] in activated.append(($0, $1)) })
        }
    }

    private func until(timeout: TimeInterval = 5, _ holds: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !holds() {
            guard Date() < deadline else {
                XCTFail("did not hold within \(timeout) s", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A window that is never shown (no app comes forward): the editor in it, its text view found.
    private static func json(_ props: [String: Any]) -> [String: JSONValue] {
        props.mapValues { value in
            switch value {
            case let value as JSONValue: value
            case let value as Bool: .bool(value)
            case let value as Int: .number(Double(value))
            default: .string("\(value)")
            }
        }
    }

    private func editor(_ props: [String: Any], host: PartHost?, size: CGSize = CGSize(width: 420, height: 180),
                        appearance: NSAppearance.Name = .aqua, focus: PartFieldFocus = PartFieldFocus()) throws -> (NSWindow, PartEditorTextView, NSHostingView<AnyView>) {
        let content = Self.content(PartNode("editor", props: Self.json(props)), host: host, size: size, focus: focus)
        return try window(content, size: size, appearance: appearance)
    }

    /// Any view in a window that is never shown, and the editor's text view in it.
    private func window(_ content: AnyView, size: CGSize = CGSize(width: 420, height: 180),
                        appearance: NSAppearance.Name = .aqua) throws -> (NSWindow, PartEditorTextView, NSHostingView<AnyView>) {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let hosting = NSHostingView(rootView: content)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        addTeardownBlock { @MainActor in window.close() }
        let text = try XCTUnwrap(Self.find(PartEditorTextView.self, in: hosting), "the editor's text view is in the window")
        return (window, text, hosting)
    }

    /// The same views each time, so a new tree draws into the same text view, as a surface's does.
    private static func content(_ node: PartNode, host: PartHost?, size: CGSize = CGSize(width: 420, height: 180),
                                focus: PartFieldFocus = PartFieldFocus()) -> AnyView {
        AnyView(PartEditor(node: node).environment(\.partHost, host).environment(\.partFieldFocus, focus)
            .padding(10).frame(width: size.width, height: size.height).background(Theme.canvas))
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let found = view as? T { return found }
        for child in view.subviews { if let found = find(type, in: child) { return found } }
        return nil
    }

    private func type(_ text: String, into view: NSTextView) {
        view.insertText(text, replacementRange: view.selectedRange())
    }

    private func commandS(_ window: NSWindow, repeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: `repeat`, keyCode: 1))
    }

    private static func selection(_ from: Double, _ to: Double, _ line: Double, _ column: Double) -> JSONValue {
        .object(["from": .number(from), "to": .number(to), "line": .number(line), "column": .number(column)])
    }

    private static func value(_ signal: PartSignal) -> (name: String, value: String?, payload: JSONValue)? {
        guard case .event(let name, let payload) = signal else { return nil }
        return (name, payload["value"]?.string, payload)
    }

    // MARK: Pace

    /// A burst of typing is one change, told once it pauses, with the last text.
    func testABurstOfTypingIsOneChange() async throws {
        let pacer = PartEditorPacer()
        pacer.pause = .milliseconds(40)
        pacer.most = .seconds(30)
        var told: [String] = []
        pacer.tell = { told.append($0) }
        for n in 1...40 { pacer.typed("text \(n)") }
        XCTAssertEqual(told, [], "nothing is told while typing goes on")
        try await until { !told.isEmpty }
        XCTAssertEqual(told, ["text 40"])
        XCTAssertNil(pacer.pending)
    }

    /// Typing that never pauses is still told, at most once per `most`, and what is left goes on a flush.
    func testTypingThatGoesOnIsToldAtMostOncePerInterval() async throws {
        let pacer = PartEditorPacer()
        pacer.pause = .seconds(30)
        pacer.most = .milliseconds(60)
        var told: [String] = []
        pacer.tell = { told.append($0) }
        var typed = 0
        let deadline = Date().addingTimeInterval(0.4)
        while Date() < deadline {
            typed += 1
            pacer.typed("t\(typed)")
            try await Task.sleep(for: .milliseconds(4))
        }
        try await until { !told.isEmpty }
        XCTAssertGreaterThan(typed, told.count * 3, "far fewer changes than keystrokes: \(told.count) of \(typed)")
        XCTAssertFalse(told.contains(""), "only typed text")
        pacer.flush()
        XCTAssertEqual(told.last, "t\(typed)", "a flush tells the last text")
        pacer.flush()
        XCTAssertEqual(told.filter { $0 == "t\(typed)" }.count, 1, "nothing twice")
    }

    /// The tree's value replaces the text only when the mod set something new: an echo of what was told, or a draw that
    /// repeats the same value while typing goes on, never does.
    func testOnlyANewValueFromTheModReplacesTheText() {
        let pacer = PartEditorPacer()
        pacer.pause = .seconds(30)
        XCTAssertEqual(pacer.treeSays("start", showing: "", draw: 1, typing: false), .replace("start"), "the first value fills it")
        XCTAssertEqual(pacer.treeSays("start", showing: "start", draw: 2, typing: false), .same)
        pacer.typed("start!")
        XCTAssertEqual(pacer.treeSays("start", showing: "start!", draw: 3, typing: true), .same, "a draw with the same value doesn't undo the typing")
        pacer.flush()
        pacer.typed("start!!")
        XCTAssertEqual(pacer.treeSays("start!", showing: "start!!", draw: 4, typing: true), .same, "an echo of what was told")
        XCTAssertEqual(pacer.said, [])
        XCTAssertEqual(pacer.treeSays("from disk", showing: "start!!", draw: 5, typing: true), .keepTyping,
                       "while the person types, their typing stays and is told again")
        pacer.flush()
        XCTAssertEqual(pacer.treeSays("from disk 2", showing: "start!!", draw: 6, typing: false), .replace("from disk 2"),
                       "without typing pending, the mod's own new text")
        XCTAssertNil(pacer.pending)
    }

    /// Changes told while the mod's draws merged into one never pass later for an echo: "xy" typed then undone to "x",
    /// the draw says "x" again, and when the mod later sets "xy" itself it is shown.
    func testAnOldChangeIsNoEchoOnceTheNewestCameBack() {
        let pacer = PartEditorPacer()
        pacer.pause = .seconds(30)
        XCTAssertEqual(pacer.treeSays("x", showing: "x", draw: 1, typing: false), .same)
        pacer.typed("xy")
        pacer.flush()
        pacer.typed("x")
        pacer.flush()
        XCTAssertEqual(pacer.said, ["xy", "x"])
        // SwiftUI drawing the same tree again, any number of times, says nothing and takes nothing up.
        for _ in 1...5 { XCTAssertEqual(pacer.treeSays("x", showing: "x", draw: 1, typing: false), .same) }
        XCTAssertEqual(pacer.said, ["xy", "x"], "no new draw of the mod's")
        // The mod's next draw may have left before it had the change: it takes nothing up either.
        XCTAssertEqual(pacer.treeSays("x", showing: "x", draw: 2, typing: false), .same)
        XCTAssertEqual(pacer.said, ["xy", "x"])
        XCTAssertEqual(pacer.treeSays("x", showing: "x", draw: 3, typing: false), .same)
        XCTAssertEqual(pacer.said, [], "the second draw after it: all of it is taken up")
        XCTAssertEqual(pacer.treeSays("xy", showing: "x", draw: 4, typing: false), .replace("xy"))
        // Where nobody counts draws (a render), the value alone decides, and never clears what was said.
        let plain = PartEditorPacer()
        plain.pause = .seconds(30)
        XCTAssertEqual(plain.treeSays("a0", showing: "", draw: nil, typing: false), .replace("a0"))
        plain.typed("a1")
        plain.flush()
        for _ in 1...3 { XCTAssertEqual(plain.treeSays("a0", showing: "a1", draw: nil, typing: true), .same) }
        XCTAssertEqual(plain.said, ["a1"])
    }

    // MARK: The text view

    func testTabShiftTabAndReturnEditAsCode() throws {
        let heard = Heard()
        let (_, text, _) = try editor(["label": "Script", "value": "if a {\n  b\n}"], host: heard.host)
        XCTAssertEqual(text.string, "if a {\n  b\n}")
        text.setSelectedRange(NSRange(location: 6, length: 0))
        text.insertNewline(nil)
        XCTAssertEqual(text.string, "if a {\n\n  b\n}", "a line with no indent starts with none")
        text.setSelectedRange(NSRange(location: 11, length: 0))
        text.insertNewline(nil)
        XCTAssertEqual(text.string, "if a {\n\n  b\n  \n}", "Return keeps the line's indent")
        text.insertTab(nil)
        XCTAssertEqual(text.string, "if a {\n\n  b\n    \n}", "Tab puts in two spaces, never a tab")
        // Every selected line moves, as one step.
        text.setSelectedRange(NSRange(location: 0, length: 11))
        text.insertTab(nil)
        XCTAssertEqual(text.string, "  if a {\n\n    b\n    \n}", "empty lines stay empty")
        text.insertBacktab(nil)
        text.insertBacktab(nil)
        XCTAssertEqual(text.string, "if a {\n\nb\n    \n}")
        // Return inside the indent keeps only what stands before the caret.
        text.string = "    foo"
        text.setSelectedRange(NSRange(location: 2, length: 0))
        text.insertNewline(nil)
        XCTAssertEqual(text.string, "  \n    foo")
        XCTAssertTrue(heard.activated.isEmpty, "editing is no activation")
    }

    func testUndoIsTheEditorsOwn() throws {
        let (_, text, _) = try editor(["label": "Script", "value": "one"], host: nil)
        text.setSelectedRange(NSRange(location: 3, length: 0))
        type(" two", into: text)
        XCTAssertEqual(text.string, "one two")
        let undo = try XCTUnwrap(text.undoManager)
        XCTAssertNotIdentical(undo, text.window?.undoManager, "its own, not the window's")
        undo.undo()
        XCTAssertEqual(text.string, "one", "undo")
        undo.redo()
        XCTAssertEqual(text.string, "one two", "redo")
    }

    /// Past 64 KB nothing goes in; a value over it is shown cut.
    func testItHoldsAtMostWhatAnEventCarries() throws {
        let full = String(repeating: "a", count: PartEditorSpec.bytes - 1)
        let (_, text, _) = try editor(["label": "Script", "value": full + "bcd"], host: nil)
        XCTAssertEqual(text.string.utf8.count, PartEditorSpec.bytes, "a longer value is cut")
        text.setSelectedRange(NSRange(location: 0, length: 0))
        type("x", into: text)
        XCTAssertEqual(text.string.utf8.count, PartEditorSpec.bytes, "one more character is refused")
        text.setSelectedRange(NSRange(location: 0, length: 1))
        type("y", into: text)
        XCTAssertTrue(text.string.hasPrefix("y"), "a change that keeps it within goes in")
        // Indenting lines past it is refused whole, and the selection stays inside the text.
        let length = (text.string as NSString).length
        text.setSelectedRange(NSRange(location: 0, length: length))
        text.shiftLines(by: 1)
        XCTAssertEqual(text.string.utf8.count, PartEditorSpec.bytes)
        XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: length))
    }

    /// ⌘S tells what was typed first, then saves with the text and the selection, as the person's act; held down, once.
    func testCommandSSavesAfterTheChange() throws {
        let heard = Heard()
        let (window, text, _) = try editor(["label": "Script", "value": "a", "onChange": "edit", "onSave": "save", "payload": "f.ts"],
                                           host: heard.host)
        XCTAssertTrue(window.makeFirstResponder(text))
        text.setSelectedRange(NSRange(location: 1, length: 0))
        type("bc", into: text)
        XCTAssertTrue(heard.sent.isEmpty, "typing waits for a pause")
        XCTAssertTrue(text.performKeyEquivalent(with: try commandS(window)))
        XCTAssertEqual(heard.sent.compactMap(Self.value).map(\.name), ["edit"])
        XCTAssertEqual(heard.sent.compactMap(Self.value).first?.value, "abc")
        let saved = try XCTUnwrap(heard.activated.first)
        XCTAssertEqual(saved.1, .submit)
        let save = try XCTUnwrap(Self.value(saved.0))
        XCTAssertEqual(save.name, "save")
        XCTAssertEqual(save.value, "abc")
        XCTAssertEqual(save.payload["payload"], .string("f.ts"))
        XCTAssertEqual(save.payload["selection"], Self.selection(3, 3, 1, 4))
        XCTAssertTrue(text.performKeyEquivalent(with: try commandS(window, repeat: true)), "a held ⌘S is still the editor's")
        XCTAssertEqual(heard.activated.count, 1, "held down, it saves once")
        // Not its key while another view has the keyboard; read only, ⌘S saves nothing.
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertFalse(text.performKeyEquivalent(with: try commandS(window)))
        text.isEditable = false
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertFalse(text.performKeyEquivalent(with: try commandS(window)), "read only, ⌘S goes on")
        XCTAssertEqual(heard.activated.count, 1, "a read-only editor's ⌘S acts on nothing")
        // With no onSave, ⌘S isn't the editor's to take.
        let (other, plain, _) = try editor(["label": "Notes", "value": "a"], host: heard.host)
        XCTAssertTrue(other.makeFirstResponder(plain))
        XCTAssertFalse(plain.performKeyEquivalent(with: try commandS(other)))
    }

    /// Leaving the editor tells what is pending at once; Esc leaves it.
    func testLeavingTellsWhatIsPending() throws {
        let heard = Heard()
        let fieldFocus = PartFieldFocus()
        let (window, text, _) = try editor(["label": "Script", "onChange": "edit"], host: heard.host, focus: fieldFocus)
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertTrue(fieldFocus.has, "the area knows a field has the keyboard")
        type("x", into: text)
        text.cancelOperation(nil)
        XCTAssertFalse(window.firstResponder === text, "Esc gave the keyboard back")
        XCTAssertFalse(fieldFocus.has)
        XCTAssertEqual(heard.sent.compactMap(Self.value).map(\.value), ["x"])
    }

    /// The mod's own value replaces the text with nothing to undo; read only, it can't be typed in but still selected.
    func testTheModsValueAndReadOnly() async throws {
        let heard = Heard()
        let props: [String: Any] = ["label": "Script", "value": "old", "onChange": "edit"]
        let (_, text, hosting) = try editor(props, host: heard.host)
        let coordinator = try XCTUnwrap(text.delegate as? PartEditorView.Coordinator)
        var next = props
        next["value"] = "new"
        next["disabled"] = true
        hosting.rootView = Self.content(PartNode("editor", props: Self.json(next)), host: heard.host)
        hosting.layoutSubtreeIfNeeded()
        // The mod's replacements are spaced (250 ms after the first value).
        try await until { text.string == "new" }
        XCTAssertFalse(coordinator.undo.canUndo, "the mod's text is no step to undo")
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.isSelectable)
        XCTAssertTrue(heard.sent.isEmpty, "the mod's own value isn't told back")
    }

    func testVoiceOverNamesItAndTheLanguagesAreColored() throws {
        let (_, text, _) = try editor(["label": "Deploy script", "language": "sh", "value": "echo hi # note"], host: nil)
        XCTAssertEqual(text.accessibilityLabel(), "Deploy script")
        XCTAssertEqual(text.accessibilityRole(), .textArea)
        let (_, unnamed, _) = try editor(["value": ""], host: nil)
        XCTAssertEqual(unnamed.accessibilityLabel(), "Code editor")
        // Colors are on the layout, not the text: a comment is the comment color.
        let layout = try XCTUnwrap(text.layoutManager)
        let comment = (text.string as NSString).range(of: "# note")
        let color = layout.temporaryAttribute(.foregroundColor, atCharacterIndex: comment.location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(color, CodeSyntax.commentNS)
        // Every language word the guide promises is one the editor colors.
        for word in PartEditorSpec.languages { XCTAssertNotNil(CodeSyntax.family(word), word) }
    }

    /// A dragged file never lands in the text as its path: files reach a mod only through `onDrop` and the broker.
    func testAFileIsNotDroppedIn() throws {
        let (_, text, _) = try editor(["label": "Script"], host: nil)
        XCTAssertEqual(text.acceptableDragTypes, [.string])
        // A pasteboard of its own, never the person's.
        let board = NSPasteboard(name: NSPasteboard.Name("PartEditorTests-\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([root.appendingPathComponent("secret.txt") as NSURL])
        XCTAssertTrue(PartEditorTextView.carriesFiles(board))
        board.clearContents()
        board.setString("words", forType: .string)
        XCTAssertFalse(PartEditorTextView.carriesFiles(board))
    }

    // MARK: The review round

    /// A change of many ranges (the find bar's Replace All, typing in a column) is held to the limit by what it adds up
    /// to; one that doesn't grow the text always goes.
    func testAChangeOfManyRangesIsHeldToTheLimit() throws {
        let half = String(repeating: "a", count: PartEditorSpec.bytes / 2)
        let (_, text, _) = try editor(["label": "Script", "value": half + "\n" + half.dropLast(2)], host: nil)
        XCTAssertEqual(text.string.utf8.count, PartEditorSpec.bytes - 1)
        let two = [NSValue(range: NSRange(location: 0, length: 1)), NSValue(range: NSRange(location: 10, length: 1))]
        XCTAssertFalse(text.shouldChangeText(inRanges: two, replacementStrings: ["bb", "cc"]), "two each fit, together they don't")
        XCTAssertTrue(text.shouldChangeText(inRanges: two, replacementStrings: ["", "d"]), "shrinking always goes")
        XCTAssertTrue(text.shouldChangeText(inRanges: two, replacementStrings: ["e", "f"]), "the same size goes")
    }

    /// The mod's own value, set while the person types, doesn't take their typing: it stays and is told again. Set when
    /// they aren't, the caret stays where it was, inside the new text.
    func testTheModsValueKeepsTypingAndTheCaret() async throws {
        let heard = Heard()
        var drawn = 1
        var host = heard.host
        host.draws = { drawn }
        let props: [String: Any] = ["label": "Script", "value": "0123456789", "onChange": "edit"]
        let (window, text, hosting) = try editor(props, host: host)
        text.setSelectedRange(NSRange(location: 8, length: 0))
        func draw(_ value: String) {
            var next = props
            next["value"] = value
            drawn += 1
            hosting.rootView = Self.content(PartNode("editor", props: Self.json(next)), host: host)
            hosting.layoutSubtreeIfNeeded()
        }
        draw("abc")
        try await until { text.string == "abc" }
        XCTAssertEqual(text.selectedRange(), NSRange(location: 3, length: 0), "held inside the new text")
        XCTAssertTrue(window.makeFirstResponder(text))
        type("!", into: text)
        draw("from the mod")
        try await until { !heard.sent.isEmpty }
        XCTAssertEqual(text.string, "abc!", "the person's typing stays")
        XCTAssertEqual(heard.sent.compactMap(Self.value).map(\.value), ["abc!"], "and is told again, after the mod's value")
    }

    /// An editor whose key or handlers changed in its place is another editor: what was typed goes to the one it was
    /// typed in, and the new one shows its own value.
    func testTypingGoesToTheEditorItWasTypedIn() throws {
        let heard = Heard()
        let (window, text, hosting) = try editor(["label": "A", "value": "a", "onChange": "editA"], host: heard.host)
        XCTAssertTrue(window.makeFirstResponder(text))
        text.setSelectedRange(NSRange(location: 1, length: 0))
        type("1", into: text)
        hosting.rootView = Self.content(PartNode("editor", props: Self.json(["label": "B", "value": "b", "onChange": "editB"])), host: heard.host)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(heard.sent.compactMap(Self.value).map(\.name), ["editA"])
        XCTAssertEqual(heard.sent.compactMap(Self.value).map(\.value), ["a1"])
        XCTAssertEqual(text.string, "b")
    }

    /// Taken out of the tree while it had the keyboard, it leaves the area's flag off, even when AppKit says nothing.
    func testLeavingTheTreeLetsTheAreaTakeClicksAgain() throws {
        let fieldFocus = PartFieldFocus()
        let (window, text, hosting) = try editor(["label": "Script"], host: nil, focus: fieldFocus)
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertTrue(fieldFocus.has)
        hosting.rootView = AnyView(Text("gone").environment(\.partFieldFocus, fieldFocus))
        hosting.layoutSubtreeIfNeeded()
        XCTAssertFalse(fieldFocus.has)
    }

    /// Composing with an input method tells nothing until the text is committed, then at once.
    func testComposingIsToldOnceCommitted() throws {
        let heard = Heard()
        let (window, text, _) = try editor(["label": "Script", "onChange": "edit"], host: heard.host)
        XCTAssertTrue(window.makeFirstResponder(text))
        text.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(text.hasMarkedText())
        let coordinator = try XCTUnwrap(text.delegate as? PartEditorView.Coordinator)
        XCTAssertNil(coordinator.pacer.pending, "nothing while composing")
        text.insertText("か", replacementRange: text.markedRange())
        XCTAssertFalse(text.hasMarkedText())
        XCTAssertEqual(heard.sent.compactMap(Self.value).map(\.value), ["か"], "the commit is told at once")
    }

    /// Every line break is "\n": in the mod's value, in a paste, and for ⌥↩ and the like.
    func testLineBreaksAreNewlines() throws {
        let (window, text, _) = try editor(["label": "Script", "value": "a\r\nb\rc"], host: nil)
        XCTAssertEqual(text.string, "a\nb\nc")
        XCTAssertTrue(window.makeFirstResponder(text))
        let board = NSPasteboard(name: NSPasteboard.Name("PartEditorTests-\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        board.clearContents()
        board.setString("x\r\ny\u{2028}z", forType: .string)
        text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
        XCTAssertTrue(text.readSelection(from: board, type: .string))
        XCTAssertEqual(text.string, "a\nb\ncx\ny\nz")
        text.insertLineBreak(nil)
        XCTAssertFalse(text.string.unicodeScalars.contains("\u{2028}"))
        XCTAssertTrue(text.string.hasSuffix("z\n"))
    }

    /// A field that can't be seen takes no keys and no paste: faint, placed over others, covered in a layer, too small.
    /// The same rule holds for `input`.
    func testAnUnseenFieldTakesNoKeys() throws {
        func tree(_ root: PartNode) -> AnyView {
            AnyView(PartNodeView(node: root).environment(\.partFieldFocus, PartFieldFocus()).frame(width: 420, height: 240))
        }
        let editor = PartNode("editor", props: ["label": .string("Script")])
        func box(_ style: [String: JSONValue], _ children: [PartNode]) -> PartNode { PartNode("box", props: ["style": .object(style)], children: children) }
        for (why, root) in [("drawn plainly", PartNode("stack", children: [editor])), ("in a herdr box", box([:], [editor])),
                            ("in a thin edge", box(["border": .object(["width": .number(1), "color": .string("#000000")])], [editor]))] {
            let shown = try window(tree(root), size: CGSize(width: 420, height: 240))
            XCTAssertTrue(shown.0.makeFirstResponder(shown.1), why)
            XCTAssertTrue(shown.1.acceptsFirstResponder, "\(why): it takes the keyboard")
        }
        for (why, root) in [
            ("faint", PartNode("stack", props: ["opacity": .number(0.5)], children: [editor])),
            ("blurred", PartNode("stack", props: ["blur": .number(4)], children: [editor])),
            ("covered", PartNode("layer", children: [editor, PartNode("shape", props: ["width": .number(400), "height": .number(200)])])),
            ("placed", PartNode("canvas", children: [PartNode("stack", props: ["x": .number(0), "y": .number(0)], children: [editor])])),
            ("a faint herdr box", box(["opacity": .number(0.5)], [editor])),
            ("a herdr box that fades on hover", PartNode("box", props: ["style": .object([:]), "hover": .object(["opacity": .number(0)])], children: [editor])),
            ("a herdr box that fades pressed", PartNode("box", props: ["style": .object([:]), "active": .object(["opacity": .number(0)])], children: [editor])),
            ("a placed herdr box", box([:], [box(["absolute": .object(["top": .number(0)])], [editor])])),
            ("under a placed herdr box", box([:], [editor, box(["absolute": .object(["top": .number(0)]), "w": .string("full"), "h": .string("full"), "bg": .string("#000000")], [])])),
            ("deep under a placed herdr box", box([:], [box([:], [editor]), box(["absolute": .object(["top": .number(0)])], [])])),
            // S2 draws children in order, so a box placed anywhere in a later sibling may lie over the field.
            ("beside a box holding a placed child", box([:], [box([:], [editor]), box([:], [box(["absolute": .object([:])], [])])])),
            ("beside a moved box", box([:], [box([:], [editor]), box(["offset": .object(["top": .number(-30)])], [])])),
            ("in a box that fades in slowly", box(["transition": .object(["opacity": .object(["duration": .number(900)])])], [editor])),
            ("under a thick edge", box(["border": .object(["width": .number(16), "color": .string("#000000")])], [editor])),
            ("under a thick stroke", PartNode("stack", props: ["stroke": .string("text"), "strokeWidth": .number(12)], children: [editor])),
            ("tiny", PartNode("stack", children: [PartNode("editor", props: ["label": .string("S"), "width": .number(4), "height": .number(4)])])),
        ] {
            let (window, text, _) = try self.window(tree(root), size: CGSize(width: 420, height: 240))
            // AppKit reports a refused responder as made, with the window itself in its place: look at who has it.
            window.makeFirstResponder(text)
            XCTAssertFalse(window.firstResponder === text, why)
            XCTAssertFalse(text.acceptsFirstResponder, why)
            let board = NSPasteboard(name: NSPasteboard.Name("PartEditorTests-\(UUID().uuidString)"))
            board.clearContents()
            board.setString("secret", forType: .string)
            XCTAssertFalse(text.readSelection(from: board, type: .string), "\(why): no paste")
            board.releaseGlobally()
            XCTAssertEqual(text.string, "", why)
        }
        XCTAssertTrue(PartFieldGuard.hides(PartNode("stack", props: ["opacity": .number(0.5)])))
        XCTAssertFalse(PartFieldGuard.hides(PartNode("stack", props: ["opacity": .number(0.95)])))
        // An input under the same rule is disabled: its text field can't be typed in.
        let input = PartNode("input", props: ["label": .string("Name")])
        for (root, enabled) in [
            (PartNode("stack", children: [input]), true), (PartNode("stack", props: ["opacity": .number(0.2)], children: [input]), false),
            (box([:], [input]), true),
            // Clipped away by a box around it, at its own size all the while.
            (box(["w": .number(0), "h": .number(0)], [PartNode("input", props: ["label": .string("N"), "width": .number(200)])]), false),
            (PartNode("stack", props: ["height": .number(40)], children: [box(["padding": .array([.number(400), .number(0), .number(0), .number(0)])], [input])]), false),
            (box(["h": .number(8), "border": .object(["width": .number(4), "color": .string("#000000")])], [input]), false),
        ] {
            let host = NSHostingView(rootView: tree(root).coordinateSpace(.named(PartSurface.space)))
            let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 420, height: 240), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            addTeardownBlock { @MainActor in window.close() }
            let field = try XCTUnwrap(Self.find(NSTextField.self, in: host))
            XCTAssertEqual(field.isEnabled, enabled)
        }
    }

    /// A copied file is not pasted in, not even as its name; the menu holds nothing that sends the text away.
    func testNothingCarriesFilesInOrTextOut() throws {
        let (window, text, _) = try editor(["label": "Script", "value": "a"], host: nil)
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertEqual(text.readablePasteboardTypes, [.string])
        let board = NSPasteboard(name: NSPasteboard.Name("PartEditorTests-\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([root.appendingPathComponent("secret.txt") as NSURL, "secret.txt" as NSString])
        XCTAssertFalse(text.readSelection(from: board, type: .string))
        XCTAssertEqual(text.string, "a")
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertEqual(text.menu(for: click)?.items.filter { !$0.isSeparatorItem }.map(\.title), ["Cut", "Copy", "Paste", "Select All", "Find…"])
        XCTAssertNil(text.validRequestor(forSendType: .string, returnType: nil), "no Services")
        XCTAssertEqual(text.inlinePredictionType, .no)
        XCTAssertTrue(text.layoutManager?.allowsNonContiguousLayout == true)
        let coordinator = try XCTUnwrap(text.delegate as? PartEditorView.Coordinator)
        XCTAssertTrue(coordinator.textView(text, clickedOnLink: URL(fileURLWithPath: "/"), at: 0), "a link opens nothing")
    }

    /// A long text is colored off the main thread once changes pause; the mod's quick replacements end on its last.
    func testLongTextAndQuickReplacements() async throws {
        let long = String(repeating: "let a = 1 // note\n", count: 1_500)
        var drawn = 1
        let heard = Heard()
        var host = heard.host
        host.draws = { drawn }
        let props: [String: Any] = ["label": "Script", "language": "ts", "value": long]
        let (_, text, hosting) = try editor(props, host: host)
        XCTAssertGreaterThan(long.utf8.count, PartEditor.colorAtOnceForTests)
        let layout = try XCTUnwrap(text.layoutManager)
        let comment = (text.string as NSString).range(of: "// note")
        try await until { layout.temporaryAttribute(.foregroundColor, atCharacterIndex: comment.location, effectiveRange: nil) as? NSColor == CodeSyntax.commentNS }
        for value in ["one", "two", "three"] {
            var next = props
            next["value"] = value
            drawn += 1
            hosting.rootView = Self.content(PartNode("editor", props: Self.json(next)), host: host)
            hosting.layoutSubtreeIfNeeded()
        }
        try await until { text.string == "three" }
        XCTAssertEqual(PartLimits.prefix("aéb", bytes: 2), "a", "held by bytes, at whole characters")
    }

    // MARK: Drawn

    /// The editor drawn with its gutter and colors in Light and Dark, each with and without Increase Contrast, by AppKit
    /// itself (the text view is AppKit's, which `ImageRenderer` doesn't draw). With `CORAL_RENDER_DIR` the PNGs are written.
    func testItDrawsInLightDarkAndIncreaseContrast() throws {
        let folder = ProcessInfo.processInfo.environment["CORAL_RENDER_DIR"]
        let code = "// Deploy the preview\nexport function deploy(branch: string) {\n  const url = `https://${branch}.preview.dev`;\n  return run(\"vercel\", [\"--prod\", 42]);\n}\n"
        var pngs: [String: Data] = [:]
        for contrast in [false, true] {
            let was = (Theme.increaseContrast, Theme.contrastForced)
            Theme.increaseContrast = contrast
            Theme.contrastForced = true
            defer { (Theme.increaseContrast, Theme.contrastForced) = was }
            for dark in [false, true] {
                let (window, text, hosting) = try editor(["label": "Deploy", "language": "ts", "value": code], host: nil,
                                                         size: CGSize(width: 520, height: 170), appearance: dark ? .darkAqua : .aqua)
                if contrast { XCTAssertTrue(window.makeFirstResponder(text), "the focused ring, drawn once") }
                hosting.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                let name = "editor-\(dark ? "dark" : "light")\(contrast ? "-contrast" : "")"
                pngs[name] = png
                if let folder { try png.write(to: URL(fileURLWithPath: "\(folder)/\(name).png")) }
            }
        }
        XCTAssertEqual(pngs.count, 4)
        XCTAssertNotEqual(pngs["editor-light"], pngs["editor-dark"], "follows Light and Dark")
        XCTAssertNotEqual(pngs["editor-light-contrast"], pngs["editor-dark-contrast"], "and with Increase Contrast")
    }

    // MARK: Through the real runner

    private static let scratch = """
    import { stack, text, editor } from "coral/primitives";
    export const state = { text: "let a = 1", edits: 0, saves: 0, saved: null, at: null };
    export function onEvent(name, payload, state) {
      if (name === "edit") return { ...state, text: payload.value, edits: state.edits + 1, at: payload.selection };
      if (name === "save") return { ...state, saves: state.saves + 1, saved: payload.value };
    }
    export function view({ state }) {
      return stack(
        editor({ key: "ed", label: "Scratch", language: "ts", value: state.text, onChange: "edit", onSave: "save" }),
        text(JSON.stringify({ edits: state.edits, saves: state.saves, saved: state.saved, text: state.text, at: state.at }), { key: "out" }));
    }
    """

    /// A mod with an editor loads; a burst of typing reaches it as one change, a save after it; the new text comes back
    /// in its tree and the editor keeps what was typed.
    func testAModGetsItsChangesAndItsSave() async throws {
        try XCTSkipUnless(PartsRunnerClient.isAvailable, "this build carries no Parts runner (Debug builds do)")
        let folder = ConfigFolder(url: root.appendingPathComponent("App/Parts", isDirectory: true), mirrorsToDatabase: false)
        try folder.prepare()
        let part = folder.url.appendingPathComponent("mods/scratch")
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        try #"{ "id": "scratch", "name": "Scratch", "kind": "mod", "version": "1.0.0", "api": 1 }"#
            .write(to: part.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
        try Self.scratch.write(to: part.appendingPathComponent("view.js"), atomically: true, encoding: .utf8)
        let manager = PartsManager(folder: folder, client: PartsRunnerClient())
        managers.append(manager)
        await manager.client.setPacing(.zero)
        manager.scan()
        await manager.settle()
        await manager.idle()
        let place = PartPlace(id: "scratch")
        manager.setData(.object([:]), at: place)
        manager.appeared(place)
        await manager.idle()
        func out() -> JSONValue? {
            guard let words = manager.tree(at: place)?.node(key: "out")?["text"]?.string else { return nil }
            return try? JSONDecoder().decode(JSONValue.self, from: Data(words.utf8))
        }
        try await until { out() != nil }
        let tree = try XCTUnwrap(manager.tree(at: place))
        let node = try XCTUnwrap(tree.node(key: "ed"))
        XCTAssertEqual(node.type, "editor")
        XCTAssertEqual(node["value"]?.string, "let a = 1")

        let host = manager.host(for: "scratch")
        let (window, text, hosting) = try self.window(Self.content(node, host: host))
        XCTAssertEqual(text.string, "let a = 1")
        XCTAssertTrue(window.makeFirstResponder(text))
        text.setSelectedRange(NSRange(location: 9, length: 0))
        for character in ";\nlet b = 2" { type(String(character), into: text) }
        try await until { out()?["edits"] == .number(1) }
        await manager.idle()
        XCTAssertEqual(out()?["edits"], .number(1), "twelve keystrokes, one change")
        XCTAssertEqual(out()?["text"]?.string, "let a = 1;\nlet b = 2")
        XCTAssertEqual(out()?["at"], Self.selection(20, 20, 2, 10))

        // The mod's tree now says what was typed: drawn again, it is an echo and the editor keeps its text.
        type(";", into: text)
        let echoed = try XCTUnwrap(manager.tree(at: place)?.node(key: "ed"))
        hosting.rootView = Self.content(echoed, host: host)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(text.string, "let a = 1;\nlet b = 2;", "a catching-up draw doesn't take back what was typed")

        XCTAssertTrue(text.performKeyEquivalent(with: try commandS(window)))
        try await until { out()?["saves"] == .number(1) }
        await manager.idle()
        XCTAssertEqual(out()?["edits"], .number(2), "the last typing went first")
        XCTAssertEqual(out()?["saved"]?.string, "let a = 1;\nlet b = 2;")
        XCTAssertFalse(PartFiles.logText(for: "scratch", in: folder)?.contains("error") ?? false)
    }
}
