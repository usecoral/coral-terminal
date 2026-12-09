import AppKit
import SwiftUI

/// The terminal settings' Text view (Figma T2): the whole file in mono, line numbers in a gutter, each changed
/// line marked with a 3 pt green bar and a faint green wash. Plain text only: undo, ⌘F's find bar, and none of
/// the smart quotes, dashes, spelling, completion, text replacements or Writing Tools that would break a shell
/// line. Lines don't wrap.
struct SettingsTextEditor: NSViewRepresentable {
    @Binding var text: String
    /// 0-based lines to mark as changed.
    var changed: Set<Int>
    /// A 1-based line to select and show, and a count that asks again for the same line.
    var focus: (line: Int, request: Int)?
    /// The focused line gets the cursor at its end instead of being selected (a value to type after "KEY=").
    var caretAtEnd = false
    var label: String
    /// Syntax colors for this language; nil: one color.
    var language: String?
    /// A 0-based line to wash red.
    var bad: Int?
    /// Long lines wrap, so nothing sits out of sight to the right.
    var wraps = false
    /// A change of this lets go of what is marked.
    var deselects = 0
    /// The selection moved.
    var selected: ((NSRange) -> Void)?
    /// ⌘↵ while the editor has the keys (the SQL editor's Run).
    var run: (() -> Void)?

    static let fontSize: CGFloat = 12.5
    static let lineSpacing: CGFloat = 4
    static let inset = NSSize(width: 10, height: 10)
    static let gutterWidth: CGFloat = 44

    /// One line's height, for the editor's ideal height.
    @MainActor static var lineHeight: CGFloat {
        NSLayoutManager().defaultLineHeight(for: font) + lineSpacing
    }

    @MainActor static var font: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let textView = SettingsTextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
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
        // Writing Tools would rewrite shell lines, and send the file (secret lines included) to be rewritten.
        if #available(macOS 15.0, *) { textView.writingToolsBehavior = .none }
        textView.drawsBackground = false
        textView.textContainerInset = Self.inset
        textView.font = Self.font
        textView.textColor = Theme.textPrimaryNS
        textView.insertionPointColor = Theme.textPrimaryNS
        textView.defaultParagraphStyle = Self.paragraph
        textView.typingAttributes = Self.attributes
        // No wrapping: the text runs as wide as its longest line and scrolls sideways.
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                       height: CGFloat.greatestFiniteMagnitude)
        if wraps {
            scroll.hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            textView.textContainer?.widthTracksTextView = true
        }
        textView.setAccessibilityLabel(label)
        scroll.documentView = textView

        let gutter = LineGutter(textView: textView, scrollView: scroll)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        context.coordinator.textView = textView
        context.coordinator.gutter = gutter
        context.coordinator.language = language
        context.coordinator.selected = selected
        textView.onRun = run
        textView.bad = bad
        context.coordinator.set(text)
        textView.changed = changed
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        guard let textView = coordinator.textView else { return }
        coordinator.selected = selected
        textView.onRun = run
        textView.bad = bad
        if textView.string != text { coordinator.set(text) }
        if textView.changed != changed {
            textView.changed = changed
            coordinator.gutter?.needsDisplay = true
        }
        if coordinator.deselects != deselects {
            coordinator.deselects = deselects
            textView.setSelectedRange(NSRange(location: textView.selectedRange().location, length: 0))
        }
        if let focus, focus.request != coordinator.focusRequest {
            coordinator.focusRequest = focus.request
            coordinator.show(line: focus.line, caretAtEnd: caretAtEnd)
        }
    }

    static var paragraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        return style
    }

    @MainActor static var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: Theme.textPrimaryNS, .paragraphStyle: paragraph]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        weak var textView: SettingsTextView?
        weak var gutter: LineGutter?
        var focusRequest = 0
        var deselects = 0
        var language: String?
        var selected: ((NSRange) -> Void)?
        /// The editor's own undo: text put in from outside (Discard, a save) starts it again.
        let undo = UndoManager()

        init(text: Binding<String>) {
            self.text = text
        }

        /// Text from outside: shown as it is, in the editor's look, with nothing to undo.
        func set(_ string: String) {
            guard let textView else { return }
            textView.string = string
            textView.textStorage?.setAttributes(SettingsTextEditor.attributes,
                                                range: NSRange(location: 0, length: (string as NSString).length))
            textView.linesChanged()
            undo.removeAllActions()
            gutter?.needsDisplay = true
            color()
        }

        /// Syntax colors, over the text and never in it.
        private func color() {
            guard let family = CodeSyntax.family(language), let textView, let layout = textView.layoutManager else { return }
            let text = textView.string
            let all = NSRange(location: 0, length: (text as NSString).length)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            guard text.utf8.count <= CodeSyntax.maxLength else { return }
            for token in CodeSyntax.tokens(text, family: family) {
                guard let color = CodeSyntax.nsColor(for: token.role) else { continue }
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: NSRange(token.range, in: text))
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            selected?(textView.selectedRange())
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            textView.linesChanged()
            gutter?.needsDisplay = true
            color()
            if text.wrappedValue != textView.string { text.wrappedValue = textView.string }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        /// Puts the cursor at the start of `line` (1-based), selects it, scrolls to it and takes the keys.
        func show(line: Int, caretAtEnd: Bool = false, tries: Int = 0) {
            // A view just made isn't in its window yet: ask again in a moment, a few times.
            if textView?.window == nil, tries < 10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    MainActor.assumeIsolated { self?.show(line: line, caretAtEnd: caretAtEnd, tries: tries + 1) }
                }
                return
            }
            if let container = textView?.textContainer { textView?.layoutManager?.ensureLayout(for: container) }
            guard let textView, let range = textView.range(ofLine: line - 1) else { return }
            textView.window?.makeFirstResponder(textView)
            if caretAtEnd {
                var end = range.location + range.length
                let text = textView.string as NSString
                while end > range.location, [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
                textView.setSelectedRange(NSRange(location: end, length: 0))
            } else {
                textView.setSelectedRange(range)
            }
            textView.scrollRangeToVisible(range)
        }
    }
}

/// The editor's text view: knows where each line starts, washes the changed lines and opens the find bar on ⌘F. A mod's
/// editor (`PartEditorTextView`, K13) is one too, with no changed lines.
class SettingsTextView: NSTextView {
    /// 0-based lines to wash green.
    var changed: Set<Int> = [] {
        didSet { if changed != oldValue { needsDisplay = true } }
    }

    /// A 0-based line to wash red: where an error is.
    var bad: Int? {
        didSet { if bad != oldValue { needsDisplay = true } }
    }

    /// ⌘↵ here, sent by the window's key handling before anything else that answers it.
    var onRun: (() -> Void)?

    /// Each line's first character (UTF-16), the empty line after a final line break left out.
    private(set) var lineStarts: [Int] = [0]

    func linesChanged() {
        let string = self.string as NSString
        var starts = [0]
        var index = 0
        while index < string.length {
            let found = string.range(of: "\n", options: .literal, range: NSRange(location: index,
                                                                                  length: string.length - index))
            guard found.location != NSNotFound else { break }
            index = found.location + 1
            starts.append(index)
        }
        if starts.count > 1, starts.last == string.length { starts.removeLast() }
        lineStarts = starts
        needsDisplay = true
    }

    /// The characters of one 0-based line, its line break left out.
    func range(ofLine line: Int) -> NSRange? {
        guard lineStarts.indices.contains(line) else { return nil }
        let string = self.string as NSString
        let start = lineStarts[line]
        var end = line + 1 < lineStarts.count ? lineStarts[line + 1] : string.length
        if end > start, end <= string.length, string.character(at: end - 1) == 10 { end -= 1 }
        return NSRange(location: start, length: max(end - start, 0))
    }

    /// One 0-based line's rect in this view, its first fragment only.
    func rect(ofLine line: Int) -> NSRect? {
        guard let layout = layoutManager, let container = textContainer, lineStarts.indices.contains(line) else {
            return nil
        }
        let start = lineStarts[line]
        let length = (string as NSString).length
        var rect: NSRect
        if start >= length {
            rect = layout.extraLineFragmentRect
            if rect.isEmpty {
                guard length > 0 else {
                    rect = NSRect(x: 0, y: 0, width: container.size.width,
                                  height: SettingsTextEditor.lineHeight)
                    return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
                }
                let glyph = layout.glyphIndexForCharacter(at: length - 1)
                rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            }
        } else {
            let glyph = layout.glyphIndexForCharacter(at: start)
            rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// The 0-based lines whose first fragment shows in `visible` (this view's coordinates).
    func lines(in visible: NSRect) -> Range<Int> {
        guard let layout = layoutManager, let container = textContainer, !lineStarts.isEmpty else { return 0..<0 }
        var inContainer = visible
        inContainer.origin.x -= textContainerOrigin.x
        inContainer.origin.y -= textContainerOrigin.y
        let glyphs = layout.glyphRange(forBoundingRect: inContainer, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = max((lineStarts.lastIndex { $0 <= chars.location }) ?? 0, 0)
        var last = first
        while last + 1 < lineStarts.count, lineStarts[last + 1] <= NSMaxRange(chars) { last += 1 }
        return first..<min(last + 1, lineStarts.count)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if let bad, var line = self.rect(ofLine: bad) {
            NSColor(Theme.diffRemovedFill).setFill()
            line.origin.x = rect.minX
            line.size.width = rect.width
            line.fill()
        }
        guard !changed.isEmpty else { return }
        NSColor(Theme.diffAddedFill).setFill()
        for line in lines(in: rect) where changed.contains(line) {
            guard var line = self.rect(ofLine: line) else { continue }
            line.origin.x = rect.minX
            line.size.width = rect.width
            line.fill()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if window?.firstResponder === self, mods == .command, event.shortcutKey == "f" {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            performTextFinderAction(item)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The gutter: each line's number, right aligned, and a 3 pt green bar beside a changed line.
final class LineGutter: NSRulerView {
    private weak var textView: SettingsTextView?

    init(textView: SettingsTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = SettingsTextEditor.gutterWidth
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let scrollView else { return }
        let visible = scrollView.contentView.bounds
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        for line in textView.lines(in: visible) {
            guard let lineRect = textView.rect(ofLine: line) else { continue }
            let top = convert(NSPoint(x: 0, y: lineRect.minY), from: textView).y
            let height = lineRect.height
            let changed = textView.changed.contains(line)
            if changed {
                NSColor(Theme.diffAddedFill).setFill()
                NSRect(x: 0, y: top, width: bounds.width, height: height).fill()
                NSColor(Theme.diffAdded).setFill()
                NSRect(x: 0, y: top, width: 3, height: height).fill()
            }
            let number = NSAttributedString(string: "\(line + 1)", attributes: [
                .font: font,
                .foregroundColor: changed ? Theme.textSecondaryNS : Theme.textTertiaryNS,
            ])
            let size = number.size()
            let glyphHeight = height - SettingsTextEditor.lineSpacing
            number.draw(at: NSPoint(x: bounds.width - 10 - size.width, y: top + (glyphHeight - size.height) / 2 + 1))
        }
    }
}
