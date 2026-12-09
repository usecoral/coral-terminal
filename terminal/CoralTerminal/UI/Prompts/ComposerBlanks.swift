import AppKit

/// SP2: a blank in the message box. The characters it covers carry one `BlankMark` (a new object per blank, so two
/// blanks side by side stay two). Unfilled, they spell the blank's name and are outlined in coral; filled, they
/// are the value, on a gray pill.
final class BlankMark: NSObject {
    let name: String
    let filled: Bool

    init(name: String, filled: Bool) {
        self.name = name
        self.filled = filled
    }
}

extension NSAttributedString.Key {
    static let coralBlank = NSAttributedString.Key("CoralTerminal.blank")
    /// T5.13: an `@path` naming a file or folder in the project, drawn as a chip (`ComposerFileChips`).
    static let coralFileChip = NSAttributedString.Key("CoralTerminal.fileChip")
}

/// Draws each blank's pill behind its glyphs: a coral outline on a coral wash while empty, a gray pill once
/// filled, and a short coral glow on the one just filled.
final class BlankLayoutManager: NSLayoutManager {
    /// The blank that just settled and how much of its glow is left, 0 to 1.
    var glowMark: BlankMark?
    var glow: CGFloat = 0
    /// The blank the caret is in: drawn a step stronger.
    var currentMark: BlankMark?

    static let padX: CGFloat = 4

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(.coralFileChip, in: chars) { value, range, _ in
            guard value != nil else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                    in: container) { rect, _ in
                var box = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -Self.padX, dy: 0.5)
                box.origin.x = max(box.origin.x, origin.x)
                Theme.blankFilledNS.setFill()
                NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            }
        }
        storage.enumerateAttribute(.coralBlank, in: chars) { value, range, _ in
            guard let mark = value as? BlankMark else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                    in: container) { rect, _ in
                var box = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -Self.padX, dy: 0.5)
                box.origin.x = max(box.origin.x, origin.x)
                let path = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
                if mark.filled {
                    Theme.blankFilledNS.setFill()
                    path.fill()
                } else {
                    Theme.blankWashNS.setFill()
                    path.fill()
                    (mark === self.currentMark ? Theme.blankStrokeStrongNS : Theme.blankStrokeNS).setStroke()
                    path.lineWidth = mark === self.currentMark ? 1.5 : 1
                    path.stroke()
                }
                if mark === self.glowMark, self.glow > 0 {
                    Theme.coralNS.withAlphaComponent(0.55 * self.glow).setStroke()
                    let ring = NSBezierPath(roundedRect: box.insetBy(dx: -1, dy: -1), xRadius: 6, yRadius: 6)
                    ring.lineWidth = 1 + 2 * self.glow
                    ring.stroke()
                }
            }
        }
    }
}

extension Theme {
    static let blankWashNS = dynamicNS(light: (0xFF6F61, 0.10), dark: (0xFF6F61, 0.16))
    static let blankStrokeNS = dynamicNS(light: (0xE0483A, 0.55), dark: (0xFF8F84, 0.55))
    static let blankStrokeStrongNS = dynamicNS(light: (0xE0483A, 1), dark: (0xFF8F84, 1))
    static let blankFilledNS = dynamicNS(light: (0x000000, 0.06), dark: (0xFFFFFF, 0.09))
    static let coralTextNS = dynamicNS(light: (0xE0483A, 1), dark: (0xFF8F84, 1))
}

/// The blanks in a text view: find, select, fill and style them. Every edit goes through the text view's own
/// change calls, so undo and the delegate see it.
@MainActor
enum ComposerBlanks {
    struct Blank {
        let mark: BlankMark
        let range: NSRange
    }

    /// The box's base look: 15 pt on a 20 pt line, primary text, natural direction.
    static func baseAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ComposerField.lineHeight
        paragraph.maximumLineHeight = ComposerField.lineHeight
        paragraph.baseWritingDirection = .natural
        paragraph.alignment = .natural
        return [.font: ComposerField.font, .foregroundColor: Theme.textPrimaryNS, .paragraphStyle: paragraph]
    }

    /// A template as box text: plain words, and each `{name}` as an unfilled blank spelling `name`.
    static func attributed(template: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let base = baseAttributes()
        for part in PromptTemplate.parts(template) {
            switch part {
            case .text(let words):
                out.append(NSAttributedString(string: words, attributes: base))
            case .blank(let name):
                var attrs = base
                attrs[.coralBlank] = BlankMark(name: name, filled: false)
                out.append(NSAttributedString(string: name, attributes: attrs))
            }
        }
        return out
    }

    /// Every blank in order.
    static func blanks(in storage: NSAttributedString) -> [Blank] {
        var out: [Blank] = []
        storage.enumerateAttribute(.coralBlank, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let mark = value as? BlankMark { out.append(Blank(mark: mark, range: range)) }
        }
        return out
    }

    static func unfilledCount(in storage: NSAttributedString) -> Int {
        blanks(in: storage).filter { !$0.mark.filled }.count
    }

    /// The blank the caret is in or touches (an empty selection at either edge counts), or that a selection
    /// lies inside.
    static func blank(at selection: NSRange, in storage: NSAttributedString) -> Blank? {
        blanks(in: storage).first { blank in
            let r = blank.range
            if selection.length == 0 { return selection.location >= r.location && selection.location <= NSMaxRange(r) }
            return selection.location >= r.location && NSMaxRange(selection) <= NSMaxRange(r)
        }
    }

    /// Selects the next blank after the caret (the previous one when `backward`), unfilled ones first, wrapping.
    /// False when there are none.
    @discardableResult
    static func selectNext(in view: NSTextView, backward: Bool = false) -> Bool {
        guard let storage = view.textStorage else { return false }
        let all = blanks(in: storage)
        guard !all.isEmpty else { return false }
        let caret = view.selectedRange()
        let pool = all.contains { !$0.mark.filled } ? all.filter { !$0.mark.filled } : all
        let target: Blank
        if backward {
            target = pool.last { NSMaxRange($0.range) < caret.location } ?? pool.last!
        } else {
            let from = NSMaxRange(caret)
            let current = blank(at: caret, in: storage)
            target = pool.first { $0.range.location >= from && $0.mark !== current?.mark }
                ?? pool.first { $0.mark !== current?.mark } ?? pool[0]
        }
        view.setSelectedRange(target.range)
        view.scrollRangeToVisible(target.range)
        return true
    }

    /// Fills `blank` with `value` (a pick, or what was typed) as one undoable edit, and puts the caret after it.
    static func fill(_ blank: Blank, with value: String, in view: NSTextView) -> BlankMark? {
        guard !value.isEmpty, let storage = view.textStorage, NSMaxRange(blank.range) <= storage.length else { return nil }
        let mark = BlankMark(name: blank.mark.name, filled: true)
        var attrs = baseAttributes()
        attrs[.coralBlank] = mark
        let replacement = NSAttributedString(string: value, attributes: attrs)
        replace(blank.range, with: replacement, in: view)
        view.setSelectedRange(NSRange(location: blank.range.location + replacement.length, length: 0))
        return mark
    }

    /// Puts an emptied blank back: its name, outlined again.
    static func unfill(_ blank: Blank, in view: NSTextView) {
        var attrs = baseAttributes()
        attrs[.coralBlank] = BlankMark(name: blank.mark.name, filled: false)
        let placeholder = NSAttributedString(string: blank.mark.name, attributes: attrs)
        replace(blank.range, with: placeholder, in: view)
        view.setSelectedRange(NSRange(location: blank.range.location, length: placeholder.length))
    }

    /// Replaces `range` through the text view, so undo records it and the delegate's textDidChange runs.
    static func replace(_ range: NSRange, with text: NSAttributedString, in view: NSTextView) {
        guard let storage = view.textStorage else { return }
        applying = true
        defer { applying = false }
        guard view.shouldChangeText(in: range, replacementString: text.string) else { return }
        storage.replaceCharacters(in: range, with: text)
        view.didChangeText()
    }

    /// True while `replace` runs, so its own change call doesn't come back through `willChange`.
    private static var applying = false

    /// Sets the look from the marks: unfilled blanks in coral, filled ones in mono, and room for each pill's
    /// padding (kern on the character before a blank and on its last character). Attributes only.
    static func restyle(_ storage: NSTextStorage) {
        let whole = NSRange(location: 0, length: storage.length)
        guard whole.length > 0 else { return }
        let all = blanks(in: storage)
        storage.beginEditing()
        storage.removeAttribute(.kern, range: whole)
        storage.addAttribute(.foregroundColor, value: Theme.textPrimaryNS, range: whole)
        storage.addAttribute(.font, value: ComposerField.font, range: whole)
        for blank in all {
            if blank.mark.filled {
                storage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular),
                                     range: blank.range)
            } else {
                storage.addAttribute(.foregroundColor, value: Theme.coralTextNS, range: blank.range)
            }
            let pad = BlankLayoutManager.padX * 2
            if blank.range.location > 0 {
                storage.addAttribute(.kern, value: pad, range: NSRange(location: blank.range.location - 1, length: 1))
            }
            if blank.range.length > 0 {
                storage.addAttribute(.kern, value: pad, range: NSRange(location: NSMaxRange(blank.range) - 1, length: 1))
            }
        }
        storage.endEditing()
    }

    /// What an edit does to the blanks, decided before it lands. `.handled` means the edit was done here instead.
    enum EditResult { case allow, handled }

    /// Typing into an unfilled blank replaces its name with what's typed; deleting into one removes the whole
    /// blank; emptying a filled blank puts its name back. Other edits go ahead as usual.
    static func willChange(_ range: NSRange, replacement: String?, in view: NSTextView) -> (EditResult, BlankMark?) {
        guard !applying, !view.hasMarkedText(), let storage = view.textStorage, let replacement else {
            return (.allow, nil)
        }
        let all = blanks(in: storage)
        guard !all.isEmpty else { return (.allow, nil) }
        if let blank = all.first(where: { !$0.mark.filled && touches(range, $0.range) }) {
            if replacement.isEmpty {
                replace(blank.range, with: NSAttributedString(string: "", attributes: baseAttributes()), in: view)
                view.setSelectedRange(NSRange(location: blank.range.location, length: 0))
                return (.handled, nil)
            }
            return (.handled, fill(blank, with: replacement, in: view))
        }
        if replacement.isEmpty, let blank = all.first(where: { $0.mark.filled && NSEqualRanges(range, $0.range) }) {
            unfill(blank, in: view)
            return (.handled, nil)
        }
        return (.allow, nil)
    }

    /// An edit range that lies inside the blank, or a caret at its edges.
    private static func touches(_ edit: NSRange, _ blank: NSRange) -> Bool {
        if edit.length == 0 { return edit.location >= blank.location && edit.location <= NSMaxRange(blank) }
        return edit.location >= blank.location && NSMaxRange(edit) <= NSMaxRange(blank)
    }
}

/// T5.13: the file chips in the message box. Worked out from the text after each change, so a draft kept as plain
/// text gets its chips back: each `@path` (or `@"path with spaces"`) that starts the text or follows a space and
/// names a file or folder in the project.
@MainActor
enum ComposerFileChips {
    private static let token = try! NSRegularExpression(pattern: #"(?<![^\s])@(?:"([^"\n]+)"|([^\s"]+))"#)

    /// The chips' ranges in `text` with the paths they name, from `folder`: checked against the @ menu's list when it
    /// was read, so typing never waits on the disk; on the disk only before that.
    static func chips(in text: String, folder: String) -> [(range: NSRange, path: String)] {
        let known = ProjectFiles.shared.knownPaths(for: folder)
        let ns = text as NSString
        return token.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let group = match.range(at: 1).location != NSNotFound ? 1 : 2
            var path = ns.substring(with: match.range(at: group))
            if path.count > 1, path.hasSuffix("/") { path.removeLast() }
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                  known?.contains(path)
                    ?? FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent(path))
            else { return nil }
            return (match.range, path)
        }
    }

    /// Marks the chips in `storage`; true when there are any.
    @discardableResult
    static func restyle(_ storage: NSTextStorage, folder: String) -> Bool {
        let whole = NSRange(location: 0, length: storage.length)
        let found = storage.string.contains("@") ? chips(in: storage.string, folder: folder) : []
        storage.beginEditing()
        storage.removeAttribute(.coralFileChip, range: whole)
        for chip in found { storage.addAttribute(.coralFileChip, value: true, range: chip.range) }
        storage.endEditing()
        return !found.isEmpty
    }

    /// The message as `agent` takes a file: Claude Code, opencode and Copilot read `@path`; Codex's own picker puts in
    /// the bare path, so the `@` comes off there.
    static func forAgent(_ text: String, kind: AgentKind, folder: String?) -> String {
        guard kind == .codex, let folder, text.contains("@") else { return text }
        let out = NSMutableString(string: text)
        for chip in chips(in: text, folder: folder).reversed() {
            out.replaceCharacters(in: NSRange(location: chip.range.location, length: 1), with: "")
        }
        return out as String
    }
}
