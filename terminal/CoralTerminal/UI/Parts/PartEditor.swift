import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// `editor` (K13, docs/39 section 15): an editable code box a mod places. The text view holds what is typed, so typing
/// never waits for the mod; the mod hears about it in pauses (`PartEditorPacer`), never a keystroke at a time, and on ⌘S.
/// Built on the terminal settings' text view (`SettingsTextView`): the same mono, gutter, undo of its own and ⌘F find
/// bar, with the chat's syntax colors (`CodeSyntax`). Keys typed in it are its own; Coral's keys are read by the window
/// before they reach it, and none of them reach the mod as `key` events.
struct PartEditor: View {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.partFieldFocus) private var fieldFocus
    @Environment(\.partFieldsTakeKeys) private var takesKeys
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focused = false

    var body: some View {
        PartEditorView(node: node, host: host, fieldFocus: fieldFocus, takesKeys: takesKeys, focused: $focused)
            .frame(minHeight: 72, idealHeight: 220, maxHeight: .infinity)
            // A field's look (`input`), larger: a box of the mod's own, never Coral's composer or an ask.
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
            .clipShape(.rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Theme.coralHairline : Theme.hairline(0.08), lineWidth: 1))
            .animation(reduceMotion ? nil : Motion.hover, value: focused)
    }
}

extension PartEditor {
    /// For tests: past this many bytes colors come off the main thread.
    static var colorAtOnceForTests: Int { PartEditorView.Coordinator.colorAtOnce }
}

extension EnvironmentValues {
    /// False under a node `PartFieldGuard` says hides what it holds: an `input` or `editor` there takes no keys and no
    /// paste (K13's security review: an invisible field must not catch what the person types or pastes).
    @Entry var partFieldsTakeKeys = true
    /// Whether the tree has a field: only then does each box measure what it clips to.
    @Entry var partHasFields = true
    /// What every box around a node leaves of the area, in the area's own space; nil until measured.
    @Entry var partClip: CGRect?
}

/// When a field can't be the person's: drawn faint (opacity under 0.9) or blurred, placed by `x`/`y` (over whatever
/// else is there), moved or faded by a `loop`, covered in a `layer` (every child but the last: `PartChildren`) or by a herdr box's
/// absolute children (`PartFlexBox`), under a thick edge, or too small to see.
enum PartFieldGuard {
    static let leastOpacity = 0.9
    static let leastSize = CGSize(width: 24, height: 12)

    /// An edge is drawn over what it goes around: one thicker than this may cover a field. Padding is no promise it
    /// doesn't: in a fixed size the content runs over it (S1's security review).
    static let thinEdge: CGFloat = 4

    static func hides(_ node: PartNode) -> Bool {
        // A herdr box (P8.9) says its opacity, its edge and its place inside `style`, and fades on hover or press too.
        if node.type == PartPrimitive.box.rawValue {
            func faint(_ key: String) -> Bool {
                guard case .object(let o)? = node.props[key], case .number(let n)? = o["opacity"], n.isFinite else { return false }
                return n < leastOpacity
            }
            if faint("style") || faint("hover") || faint("active") { return true }
            // Placed over others, moved from its place, or moving and fading on its own (S2's loop and spin).
            if case .object(let s)? = node.props["style"],
               ["absolute", "margin", "offset", "loop", "spin"].contains(where: { s[$0] != nil }) { return true }
            let style = FlexStyle(node.props["style"])
            // Fading in or out over more than a moment: faint for a while whatever its target says.
            if let fade = style.motion.transitions["opacity"], fade.duration + fade.delay > 0.3 { return true }
            if let edge = style.border?.widths, max(edge.top, edge.leading, edge.bottom, edge.trailing) > thinEdge { return true }
        }
        if node.props["stroke"] != nil, let edge = node.number("strokeWidth", in: 0.5...12), edge > thinEdge { return true }
        return (node.number("opacity", in: 0...1).map { Double($0) < leastOpacity } ?? false)
            || (node.number("blur", in: 0...100) ?? 0) > 0
            || node.props["x"] != nil || node.props["y"] != nil
            || node.type == PartPrimitive.loop.rawValue
    }

    /// Whether a field's `frame` shows through every box around it, each of which clips to its own edges.
    static func seen(_ frame: CGRect, through clip: CGRect?) -> Bool {
        let shown = clip.map { frame.intersection($0) } ?? frame
        return !shown.isNull && seen(shown.size)
    }

    /// Whether the node or anything under it takes keys.
    static func holdsField(_ node: PartNode) -> Bool {
        node.type == PartPrimitive.input.rawValue || node.type == PartPrimitive.editor.rawValue || node.children.contains(where: holdsField)
    }

    static func seen(_ size: CGSize) -> Bool { size.width >= leastSize.width && size.height >= leastSize.height }
}

/// When the mod hears what was typed: `pause` after typing stops, and at least every `most` while it goes on; at once
/// when the editor loses the keyboard or saves. It also tells the tree's own value from an echo of what was said, so a
/// draw that only catches up never puts older text over newer typing.
@MainActor
final class PartEditorPacer {
    var pause: Duration = .milliseconds(PartEditorSpec.pauseMs)
    var most: Duration = .milliseconds(PartEditorSpec.mostMs)
    /// Tells the mod this text.
    var tell: (String) -> Void = { _ in }

    /// What a draw's value means for the editor.
    enum Outcome: Equatable {
        /// Nothing new: the same value, an echo of a change it was told, or SwiftUI drawing the same tree again.
        case same
        /// The mod set this text.
        case replace(String)
        /// The mod set a text while the person is typing: their typing stays and is told again, after it.
        case keepTyping
    }

    /// Typed and not told yet.
    private(set) var pending: String?
    private var since: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?
    /// What was told and hasn't come back in a tree yet, oldest first.
    private(set) var said: [String] = []
    /// The tree's value as last seen: only a change of it can replace the text.
    private var treeValue: String?
    /// The mod's draw the value came with (`PartHost.draws`), and the draw that was last when a change was told.
    private var lastDraw: Int?
    private var toldAt: Int?

    /// The person changed the text.
    func typed(_ text: String) {
        pending = text
        let now = ContinuousClock.now
        let first = since ?? now
        since = first
        let due = min(now + pause, first + most)
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Tells the mod what is pending, now.
    func flush() {
        timer?.cancel()
        timer = nil
        since = nil
        guard let text = pending else { return }
        pending = nil
        said.append(text)
        if said.count > 32 { said.removeFirst(said.count - 32) }
        toldAt = lastDraw
        tell(text)
    }

    /// A draw's value. `draw`: the mod's draw it came with, nil where nobody counts draws (a render). `typing`: the
    /// editor has the keyboard.
    func treeSays(_ value: String, showing: @autoclosure () -> String, draw: Int?, typing: Bool) -> Outcome {
        // SwiftUI drawing the same tree again says nothing new.
        if let draw, draw == lastDraw { return .same }
        let newDraw = draw != nil
        lastDraw = draw
        guard value != treeValue else {
            // The newest thing said came back, in a draw merged with the ones before it: all of it is taken up, so
            // none of it can later pass for an echo of a value the mod sets on purpose. Only from the second draw after
            // the change was told: the first may have left before the mod had it.
            if newDraw, value == said.last, let draw, let toldAt, draw - toldAt >= 2 { said = [] }
            return .same
        }
        treeValue = value
        if let echo = said.firstIndex(of: value) {
            said.removeSubrange(...echo)
            return .same
        }
        guard value != showing() else { return .same }
        said = []
        // The mod set it while the person types: their typing stays and is told again.
        if typing, pending != nil { return .keepTyping }
        pending = nil
        since = nil
        timer?.cancel()
        timer = nil
        return .replace(value)
    }

    /// Another editor now (its key or handlers changed): nothing it said or saw counts.
    func reset() {
        stop()
        pending = nil
        since = nil
        said = []
        treeValue = nil
        lastDraw = nil
        toldAt = nil
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}

/// The text view in its scroll view, with a gutter of line numbers.
struct PartEditorView: NSViewRepresentable {
    let node: PartNode
    let host: PartHost?
    let fieldFocus: PartFieldFocus?
    var takesKeys = true
    @Binding var focused: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let textView = PartEditorTextView(usingTextLayoutManager: false)
        let coordinator = context.coordinator
        textView.delegate = coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.smartInsertDeleteEnabled = false
        // Writing Tools, predictions and math results would rewrite code, and the first sends it away.
        if #available(macOS 15.0, *) { textView.writingToolsBehavior = .none }
        if #available(macOS 14.0, *) { textView.inlinePredictionType = .no }
        if #available(macOS 15.0, *) { textView.mathExpressionCompletionType = .no }
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.drawsBackground = false
        textView.textContainerInset = SettingsTextEditor.inset
        textView.font = SettingsTextEditor.font
        textView.textColor = Theme.textPrimaryNS
        textView.insertionPointColor = Theme.textPrimaryNS
        textView.defaultParagraphStyle = SettingsTextEditor.paragraph
        textView.typingAttributes = SettingsTextEditor.attributes
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = textView

        let gutter = LineGutter(textView: textView, scrollView: scroll)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true

        coordinator.textView = textView
        coordinator.gutter = gutter
        textView.save = { [weak coordinator] in coordinator?.save() ?? false }
        textView.focusChanged = { [weak coordinator] has in coordinator?.focusChanged(has) }
        textView.committed = { [weak coordinator] in coordinator?.pacer.flush() }
        coordinator.pacer.tell = { [weak coordinator] text in coordinator?.tell(text) }
        coordinator.update(self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        // Leaving the tree: what was typed is told, not lost.
        coordinator.pacer.flush()
        coordinator.pacer.stop()
        coordinator.leftTheTree()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var textView: PartEditorTextView?
        weak var gutter: LineGutter?
        let pacer = PartEditorPacer()
        /// Its own undo, so ⌘Z in it never undoes something of the window's, and the window's never undoes it.
        let undo = UndoManager()
        private var node = PartNode(PartPrimitive.editor.rawValue)
        private var hasNode = false
        private var host: PartHost?
        private var fieldFocus: PartFieldFocus?
        private var focused: Binding<Bool>?
        private var language: String?
        private var wraps: Bool?
        private var lastRaw: String?
        private var lastCut = ""
        /// Whether it has the keyboard, as it last heard (AppKit doesn't always tell a view taken out of its window).
        private(set) var hasKeys = false
        /// The text's size now, raw and as JSON, so a keystroke is judged without reading the whole text; `expected`
        /// is what the change just allowed will make it, with the UTF-16 length it will have.
        private var size = (raw: 0, escaped: 0)
        private var expected: (raw: Int, escaped: Int, length: Int)?
        private var coloring: Task<Void, Never>?
        private var colorVersion = 0
        /// The mod's replacements are spaced (at most one per `setSpacing`), the last one winning.
        private var lastSet: ContinuousClock.Instant?
        private var waitingSet: Task<Void, Never>?

        static let setSpacing: Duration = .milliseconds(250)
        /// Up to this many bytes, colors follow each change at once; past it the text is read off the main thread.
        static let colorAtOnce = 16 * 1024

        func update(_ view: PartEditorView) {
            // Another editor in this place now (unkeyed editors trade places by position): what was typed goes to the
            // one it was typed in, and this one starts from its own value.
            let next = view.node
            let another = hasNode && Self.identity(node) != Self.identity(next)
            if another {
                pacer.flush()
                pacer.reset()
                lastRaw = nil
            }
            hasNode = true
            node = next
            host = view.host
            fieldFocus = view.fieldFocus
            focused = view.$focused
            guard let textView, let scroll = textView.enclosingScrollView else { return }
            let label = node.label("label")
            textView.setAccessibilityLabel(label.isEmpty ? "Code editor" : label)
            textView.isEditable = !node.flag("disabled")
            textView.isSelectable = true
            textView.takesKeys = view.takesKeys
            textView.saves = node.text("onSave") != nil
            if !view.takesKeys, textView.window?.firstResponder === textView { textView.window?.makeFirstResponder(nil) }
            scroll.rulersVisible = node.props["lineNumbers"]?.bool ?? true
            let wrap = node.flag("wrap")
            if wrap != wraps {
                wraps = wrap
                Self.setWrap(wrap, textView, scroll)
            }
            // Mid-composition the text is the input method's: the value is read once it is committed.
            if !textView.hasMarkedText() {
                // Cut once a value, not on every draw: most draws repeat the last one.
                let raw = node.text("value") ?? ""
                if raw != lastRaw {
                    lastRaw = raw
                    lastCut = PartEditorSpec.cut(PartEditorSpec.normalized(raw))
                }
                switch pacer.treeSays(lastCut, showing: textView.string, draw: host?.draws(), typing: hasKeys) {
                case .same: break
                // Another editor's value is no replacement to space out: it is shown at once.
                case .replace(let value): another ? set(value) : setSpaced(value)
                case .keepTyping: pacer.flush()
                }
            }
            let language = node.text("language")
            if language != self.language {
                self.language = language
                color()
            }
        }

        private static func identity(_ node: PartNode) -> [JSONValue?] {
            [node.key.map(JSONValue.string), node.props["onChange"], node.props["onSave"], node.props["payload"]]
        }

        private static func setWrap(_ wrap: Bool, _ textView: NSTextView, _ scroll: NSScrollView) {
            textView.isHorizontallyResizable = !wrap
            textView.textContainer?.widthTracksTextView = wrap
            let width = wrap ? scroll.contentSize.width : CGFloat.greatestFiniteMagnitude
            textView.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            if wrap { textView.frame.size.width = scroll.contentSize.width }
            scroll.hasHorizontalScroller = !wrap
        }

        /// The mod's text, at most one replacement per `setSpacing`: a mod that swaps 64 KB values on every draw can't
        /// hold the main thread.
        private func setSpaced(_ value: String) {
            waitingSet?.cancel()
            let now = ContinuousClock.now
            guard let lastSet, now - lastSet < Self.setSpacing else {
                set(value)
                return
            }
            waitingSet = Task { [weak self] in
                try? await Task.sleep(until: lastSet + Self.setSpacing, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                // Typed meanwhile: the person's typing stays and is told again.
                if self.hasKeys, self.pacer.pending != nil { return self.pacer.flush() }
                self.set(value)
            }
        }

        /// Text from the mod: shown as it is, with nothing to undo (as the settings' editor takes a file from disk). The
        /// caret and selection stay where they were, inside the new text.
        func set(_ string: String) {
            guard let textView else { return }
            lastSet = .now
            let selected = textView.selectedRange()
            textView.string = string
            let length = (string as NSString).length
            textView.textStorage?.setAttributes(SettingsTextEditor.attributes, range: NSRange(location: 0, length: length))
            let start = min(selected.location, length)
            textView.setSelectedRange(NSRange(location: start, length: min(selected.length, length - start)))
            textView.linesChanged()
            size = (string.utf8.count, PartEditorSpec.escapedSize(string))
            undo.removeAllActions()
            color()
            gutter?.needsDisplay = true
        }

        /// Syntax colors as temporary attributes: they change no layout, and each color resolves at draw time, so Light,
        /// Dark and Increase Contrast follow without coloring again. A long text is read off the main thread, from a
        /// copy, once changes pause; what comes back is used only if nothing changed meanwhile.
        func color() {
            guard let textView else { return }
            colorVersion += 1
            coloring?.cancel()
            guard let family = CodeSyntax.family(language) else { return apply([]) }
            var copy = textView.string
            if size.raw <= Self.colorAtOnce { return apply(Self.spans(copy, family)) }
            copy.makeContiguousUTF8()
            let version = colorVersion, text = copy
            coloring = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                let spans = await Task.detached(priority: .userInitiated) { Self.spans(text, family) }.value
                guard let self, !Task.isCancelled, self.colorVersion == version else { return }
                self.apply(spans)
            }
        }

        private func apply(_ spans: [(NSRange, CodeSyntax.Role)]) {
            guard let textView, let layout = textView.layoutManager else { return }
            let length = (textView.string as NSString).length
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
            for (range, role) in spans where NSMaxRange(range) <= length {
                guard let color = CodeSyntax.nsColor(for: role) else { continue }
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
            }
        }

        nonisolated static func spans(_ text: String, _ family: CodeSyntax.Family) -> [(NSRange, CodeSyntax.Role)] {
            CodeSyntax.tokens(text, family: family).map { (NSRange($0.range, in: text), $0.role) }
        }

        // MARK: What the mod hears

        private var selection: JSONValue {
            guard let textView else { return .null }
            let range = textView.selectedRange()
            return PartEditorSpec.selection(in: textView.string, from: range.location, to: NSMaxRange(range))
        }

        func tell(_ text: String) {
            guard let signal = node.signal("onChange", payload: PartEditorSpec.payload(value: text, selection: selection, payload: node.props["payload"])) else { return }
            // Typing is no activation (docs/39 section 1.2), as an input's onChange isn't.
            host?.send(signal)
        }

        /// ⌘S: what was typed first, then the save, as the person's own act (Return in a field's kind). False when there
        /// is nothing to save to (no `onSave`, or read only), so the key goes on.
        func save() -> Bool {
            guard let textView, textView.isEditable, node.text("onSave") != nil else { return false }
            pacer.flush()
            guard let signal = node.signal("onSave", payload: PartEditorSpec.payload(value: textView.string, selection: selection, payload: node.props["payload"])) else { return false }
            host?.activate(signal, .submit)
            return true
        }

        func focusChanged(_ has: Bool) {
            hasKeys = has
            fieldFocus?.has = has
            focused?.wrappedValue = has
            if !has { pacer.flush() }
            // A field it took the keyboard from clears the flag a turn later (`PartInput`'s focus change): set it again.
            if has {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.hasKeys else { return }
                    self.fieldFocus?.has = true
                }
            }
        }

        func leftTheTree() {
            if hasKeys { fieldFocus?.has = false }
            hasKeys = false
            coloring?.cancel()
            waitingSet?.cancel()
        }

        // MARK: NSTextViewDelegate

        /// Every change, one range or many (the find bar's Replace All, typing in a column), is judged by what it adds up
        /// to. A change that doesn't grow the text always goes, so one over the limit can still be cut down.
        func textView(_ textView: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings strings: [String]?) -> Bool {
            let text = textView.string as NSString
            var raw = size.raw, escaped = size.escaped, length = text.length
            for (index, value) in ranges.enumerated() {
                let range = value.rangeValue
                guard NSMaxRange(range) <= text.length else { return true }
                let gone = text.substring(with: range)
                let put = strings.flatMap { index < $0.count ? $0[index] : nil } ?? ""
                raw += put.utf8.count - gone.utf8.count
                escaped += PartEditorSpec.escapedSize(put) - PartEditorSpec.escapedSize(gone)
                length += (put as NSString).length - range.length
            }
            let grows = raw > size.raw || escaped > size.escaped
            guard !grows || (raw <= PartEditorSpec.bytes && escaped <= PartEditorSpec.escapedBytes) else {
                // Past what an editor holds: nothing goes in, as a full field refuses a key.
                NSSound.beep()
                return false
            }
            expected = (raw, escaped, length)
            return true
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            self.textView(textView, shouldChangeTextInRanges: [NSValue(range: range)], replacementStrings: text.map { [$0] })
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            textView.linesChanged()
            gutter?.needsDisplay = true
            let length = (textView.string as NSString).length
            if let expected, expected.length == length {
                size = (expected.raw, expected.escaped)
            } else {
                let text = textView.string
                size = (text.utf8.count, PartEditorSpec.escapedSize(text))
            }
            expected = nil
            // Mid-composition nothing is told; the commit is told at once (`PartEditorTextView.committed`).
            if textView.hasMarkedText() { return }
            color()
            pacer.typed(textView.string)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        /// A link in it opens nothing (it detects none, but a paste could carry one).
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool { true }
    }
}

/// The editor's text view: Tab and ⇧Tab indent and outdent (every selected line), Return keeps the line's indent, ⌘S
/// saves, Esc gives the keyboard back. Everything else is the settings' text view: ⌘F's find bar, line starts.
final class PartEditorTextView: SettingsTextView {
    /// Sends `onSave`; false when there was nothing to send.
    var save: () -> Bool = { false }
    var focusChanged: (Bool) -> Void = { _ in }
    /// False while `PartFieldGuard` says it can't be seen: then it takes no keyboard and no paste.
    var takesKeys = true

    /// It can be the person's: the guard allows it and enough of it shows.
    var mayTakeKeys: Bool {
        takesKeys && PartFieldGuard.seen((enclosingScrollView ?? self).visibleRect.size)
    }

    override var acceptsFirstResponder: Bool { mayTakeKeys && super.acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        guard mayTakeKeys else { return false }
        let took = super.becomeFirstResponder()
        if took { focusChanged(true) }
        return took
    }

    override func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave { focusChanged(false) }
        return gave
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // ⌘S is no key of Coral's (a person's own binding is read by the window before this); ⌘↩ is left alone, it
        // answers Coral's ask card. Taken only when a save is sent; held down, it saves once.
        if window?.firstResponder === self, mods == .command, event.shortcutKey == "s" {
            if event.isARepeat { return isEditable && saves }
            return save()
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Set by the coordinator's node: whether it has an `onSave`.
    var saves = false

    override func insertTab(_ sender: Any?) {
        // Read only, Tab moves on as it does anywhere else.
        guard isEditable else { return window?.selectNextKeyView(self) ?? () }
        if selectedRange().length > 0, (string as NSString).substring(with: selectedRange()).contains("\n") {
            shiftLines(by: 1)
        } else {
            insertText(PartEditorSpec.indent, replacementRange: selectedRange())
        }
    }

    override func insertBacktab(_ sender: Any?) {
        guard isEditable else { return window?.selectPreviousKeyView(self) ?? () }
        shiftLines(by: -1)
    }

    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return }
        let text = string as NSString
        let line = text.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        // The line's indent, but no more than what stands before the caret.
        let before = text.substring(with: NSRange(location: line.location, length: selectedRange().location - line.location))
        let indent = String(before.prefix { $0 == " " || $0 == "\t" })
        insertText("\n" + indent, replacementRange: selectedRange())
    }

    // A line break is always "\n" (the gutter and the `line` a mod is told count only those).
    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }
    override func insertParagraphSeparator(_ sender: Any?) { insertNewline(sender) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertNewline(sender) }

    /// An input method's text was committed: told at once.
    var committed: () -> Void = {}

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let committing = hasMarkedText()
        defer { if committing, !hasMarkedText() { committed() } }
        switch string {
        case let text as String: super.insertText(PartEditorSpec.normalized(text), replacementRange: replacementRange)
        case let text as NSAttributedString: super.insertText(PartEditorSpec.normalized(text.string), replacementRange: replacementRange)
        default: super.insertText(string, replacementRange: replacementRange)
        }
    }

    // MARK: Paste and drop: words only

    /// Words pasted or dragged in are taken; a file is not, not even its name or path: a mod learns of a file only
    /// through `onDrop` and the file broker (docs/39 section 6).
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard mayTakeKeys, isEditable, !Self.carriesFiles(pboard), let text = pboard.string(forType: .string) else {
            NSSound.beep()
            return false
        }
        insertText(text, replacementRange: selectedRange())
        return true
    }

    override func readSelection(from pboard: NSPasteboard) -> Bool {
        readSelection(from: pboard, type: .string)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.carriesFiles(sender.draggingPasteboard) || !mayTakeKeys ? [] : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.carriesFiles(sender.draggingPasteboard) || !mayTakeKeys ? [] : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        Self.carriesFiles(sender.draggingPasteboard) || !mayTakeKeys ? false : super.performDragOperation(sender)
    }

    static func carriesFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pasteboard.types?.contains(where: { $0 == .fileURL || $0.rawValue == "NSFilenamesPboardType" }) == true
    }

    // MARK: Nothing that sends the text away

    /// The menu is the editor's own: Cut, Copy, Paste, Select All and Find. No Services, Speech, Substitutions,
    /// Transformations or sharing, which hand the text to something else.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action, key) in [("Cut", #selector(cut(_:)), "x"), ("Copy", #selector(copy(_:)), "c"),
                                     ("Paste", #selector(paste(_:)), "v")] {
            menu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "a"))
        let find = NSMenuItem(title: "Find…", action: #selector(performTextFinderAction(_:)), keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        menu.addItem(find)
        for item in menu.items { item.target = self }
        return menu
    }

    /// No Services: the app menu's Services can't take its text.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? { nil }

    /// Esc leaves the editor; Tab then moves on from where it was, so the keyboard is never held in it.
    override func cancelOperation(_ sender: Any?) {
        window?.makeFirstResponder(nil)
    }

    /// Indents (1) or outdents (-1) every line the selection touches, as one step to undo.
    func shiftLines(by step: Int) {
        let text = string as NSString
        let lines = text.lineRange(for: selectedRange())
        let block = text.substring(with: lines)
        var parts = block.components(separatedBy: "\n")
        // The line break that ends the block is no line of its own.
        let trailing = block.hasSuffix("\n")
        if trailing { parts.removeLast() }
        let indent = PartEditorSpec.indent
        let shifted = parts.map { line -> String in
            if step > 0 { return line.isEmpty ? line : indent + line }
            let spaces = line.prefix { $0 == " " }.prefix(indent.count).count
            if spaces > 0 { return String(line.dropFirst(spaces)) }
            return line.hasPrefix("\t") ? String(line.dropFirst()) : line
        }
        let replacement = shifted.joined(separator: "\n") + (trailing ? "\n" : "")
        guard replacement != block else { return }
        let before = string
        insertText(replacement, replacementRange: lines)
        // Refused (past what an editor holds): the text and the selection stay as they were.
        guard string != before else { return }
        setSelectedRange(NSRange(location: lines.location, length: (replacement as NSString).length - (trailing ? 1 : 0)))
    }
}
