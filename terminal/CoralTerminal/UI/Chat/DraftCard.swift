import AppKit
import SwiftUI

/// What a copy card needs to be edited: the chat it is in and the window's toast. Put in the environment by the
/// canvas; absent (a render, a test), the card shows the agent's words and Copy only.
@MainActor
struct ChatDrafts {
    let session: String
    let toast: (String) -> Void
}

extension EnvironmentValues {
    @Entry var chatDrafts: ChatDrafts? = nil
    /// The reply a copy card is in: with the card's place there, it tells two cards with the same words apart.
    @Entry var chatEntry = ""
}

/// An email or message the agent wrote to be pasted elsewhere (Figma CC1 to CC6), in the code block's box: a click
/// in the text edits it in place, Copy takes the body only, To and Subject have a Copy of their own on hover, and
/// Open in Mail starts a draft in the person's mail app. Nothing here sends anything.
struct DraftCard: View {
    let original: ReplyDraft
    /// Its place in the reply.
    var index = 0
    var edits: DraftEdits = .shared

    @Environment(\.chatDrafts) private var context
    @Environment(\.chatEntry) private var entry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var bodyFocused = false
    @State private var handle = DraftTextHandle()
    @FocusState private var field: ReplyDraft.Field?

    private static let inset: CGFloat = 14

    private var place: String { "\(entry)#\(index)" }
    private var draft: ReplyDraft {
        context.map { edits.current(original, session: $0.session, place: place) } ?? original
    }
    private var edited: Bool { draft != original }
    private var editing: Bool { bodyFocused || field != nil }

    var body: some View {
        let draft = draft
        VStack(alignment: .leading, spacing: 0) {
            head(draft)
            VStack(alignment: .leading, spacing: 0) {
                if !original.fields.isEmpty {
                    ForEach(original.fields, id: \.self) { row($0, draft) }
                    Theme.hairline(0.07)
                        .frame(height: 1)
                        .padding(.horizontal, Self.inset)
                        .padding(.top, 6)
                }
                text(draft)
                    .padding(.horizontal, Self.inset)
                    .padding(.top, original.fields.isEmpty ? 4 : 12)
                    .padding(.bottom, 14)
            }
            // Labels, fields and body follow the text; the head and its buttons keep their place.
            .environment(\.layoutDirection, draft.isRightToLeft ? .rightToLeft : .leftToRight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Theme.hairline(editing ? 0.22 : 0.1), lineWidth: 1)
                .opacity(editing || (hovering && context != nil) ? 1 : 0)
                .allowsHitTesting(false)
        }
        .environment(\.layoutDirection, .leftToRight)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: editing)
        .animation(reduceMotion ? nil : Motion.standard, value: edited)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(edited ? "\(draft.name), edited" : draft.name)
    }

    private func head(_ draft: ReplyDraft) -> some View {
        HStack(spacing: 4) {
            Text(edited ? "\(draft.name) · edited" : draft.name)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.opacity)
            Spacer(minLength: 8)
            if edited {
                CodeButton(title: "Reset", tip: "Back to the agent's version", action: reset)
                    .transition(.opacity)
            }
            CopyButton(text: draft.body, tip: "Copy the \(draft.kind.rawValue)")
            if context != nil, draft.kind == .email {
                CodeButton(title: "Open in Mail", tip: "Starts a draft in your mail app, not sent", action: openInMail)
            }
        }
        .padding(.leading, Self.inset)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
    }

    private func row(_ field: ReplyDraft.Field, _ draft: ReplyDraft) -> some View {
        DraftRow(label: field.label(hebrew: draft.isHebrew), spoken: field.spoken, value: draft[field] ?? "",
                 active: self.field == field) {
            if context == nil {
                Text(draft[field] ?? "").textSelection(.enabled)
            } else {
                TextField("", text: Binding { draft[field] ?? "" } set: { value in
                    // One line, whatever was pasted.
                    change { $0[field] = value.split(whereSeparator: \.isNewline).joined(separator: " ") }
                }, axis: .vertical)
                // Every address in sight: a long line wraps rather than running out of the field.
                .textFieldStyle(.plain)
                // In a right-to-left row AppKit's field keeps to the left whatever the alignment says, so the field is
                // laid out left to right and its text put on the right.
                .multilineTextAlignment(draft.isRightToLeft ? .trailing : .leading)
                .environment(\.layoutDirection, .leftToRight)
                .focused($field, equals: field)
                .onExitCommand { self.field = nil }
                .onSubmit { self.field = nil }
                .accessibilityLabel(field.label(hebrew: false))
            }
        }
    }

    @ViewBuilder private func text(_ draft: ReplyDraft) -> some View {
        if context == nil {
            Text(draft.body)
                .font(TypeScale.chatBody)
                .lineSpacing(TypeScale.chatLineSpacing)
                .foregroundStyle(Theme.reply)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            DraftTextField(text: draft.body, label: "\(draft.name) text", rightToLeft: draft.isRightToLeft,
                           size: 15 * TypeScale.chatScale,
                           lineSpacing: TypeScale.chatLineSpacing, handle: handle,
                           changed: { value in change { $0.body = value } },
                           focused: { bodyFocused = $0; if !$0 { edits.save() } })
        }
    }

    private func change(_ edit: (inout ReplyDraft) -> Void) {
        guard let context else { return }
        var next = draft
        edit(&next)
        edits.set(next, for: original, session: context.session, place: place)
    }

    /// Back to what the agent wrote; ⌘Z brings the person's version back.
    private func reset() { put(original) }

    private func put(_ next: ReplyDraft) {
        guard let context else { return }
        let before = draft
        field = nil
        handle.replace(next.body) { put(before) }
        edits.set(next, for: original, session: context.session, place: place)
    }

    private func openInMail() {
        guard let link = draft.mailLink, NSWorkspace.shared.open(link) else {
            context?.toast("Couldn't open your mail app. Copy still works.")
            return
        }
    }
}

/// "To  dwight@example.com", with a Copy of its own on hover, while it is edited, and always for the keyboard and
/// VoiceOver.
private struct DraftRow<Value: View>: View {
    let label: String
    let spoken: String
    let value: String
    let active: Bool
    @ViewBuilder let content: Value
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 50, alignment: .leading)
                .accessibilityHidden(true)
            content
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            CopyButton(text: value, tip: "Copy the \(spoken)")
                .opacity(hovering || active ? 1 : 0)
                .accessibilityLabel("Copy \(spoken)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minHeight: 30)
        .contentShape(.rect)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: active)
    }
}

/// Lets the card put a whole new text in its field (Reset) and take it back with ⌘Z.
@MainActor
final class DraftTextHandle {
    fileprivate weak var view: NSTextView?
    /// The field's own: typing here never lands in another box's undo.
    let undo = UndoManager()

    /// Puts `text` in and the keyboard with it, so the next ⌘Z runs `back`.
    func replace(_ text: String, back: @escaping @MainActor () -> Void) {
        guard let view else { return }
        view.string = text
        undo.removeAllActions()
        view.breakUndoCoalescing()
        // Later than the undo itself: `back` empties this same undo manager, which must not happen inside its own undo.
        undo.registerUndo(withTarget: self) { _ in DispatchQueue.main.async { MainActor.assumeIsolated { back() } } }
        view.invalidateIntrinsicContentSize()
        view.window?.makeFirstResponder(view)
    }
}

/// The card's body: plain text at the reply's size that grows with its lines and never scrolls by itself.
struct DraftTextField: NSViewRepresentable {
    let text: String
    let label: String
    var rightToLeft = false
    let size: CGFloat
    let lineSpacing: CGFloat
    let handle: DraftTextHandle
    let changed: (String) -> Void
    let focused: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> DraftTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let view = DraftTextView(frame: .zero, textContainer: container)
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.setAccessibilityLabel(label)
        view.onFocus = { [weak coordinator = context.coordinator] on in
            // After the responder change, outside SwiftUI's own update.
            DispatchQueue.main.async { coordinator?.parent.focused(on) }
        }
        handle.view = view
        style(view)
        view.string = text
        return view
    }

    func updateNSView(_ view: DraftTextView, context: Context) {
        let old = context.coordinator.parent
        context.coordinator.parent = self
        handle.view = view
        if old.size != size || old.lineSpacing != lineSpacing || old.rightToLeft != rightToLeft { style(view) }
        // The same draft changed elsewhere (the chat in another window). Never under an input method's marked text.
        if view.string != text, !view.hasMarkedText() {
            view.string = text
            handle.undo.removeAllActions()
        }
    }

    private func style(_ view: NSTextView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        // The whole text keeps to one side, as a mail app sends it; an English line inside still reads its own way.
        paragraph.alignment = rightToLeft ? .right : .left
        paragraph.baseWritingDirection = rightToLeft ? .rightToLeft : .natural
        let font = NSFont.systemFont(ofSize: size)
        let color = NSColor(Theme.reply)
        view.defaultParagraphStyle = paragraph
        view.font = font
        view.textColor = color
        view.insertionPointColor = Theme.textPrimaryNS
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        view.typingAttributes = attributes
        if let storage = view.textStorage, storage.length > 0 {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: DraftTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 300
        guard let layout = view.layoutManager, let container = view.textContainer else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: max(size + lineSpacing, layout.usedRect(for: container).height.rounded(.up)))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DraftTextField

        init(_ parent: DraftTextField) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            view.invalidateIntrinsicContentSize()
            parent.changed(view.string)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { parent.handle.undo }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)): view.window?.makeFirstResponder(nil)
            // Tab goes on to the next control, as in a form; an email has no use for a tab character.
            case #selector(NSResponder.insertTab(_:)): view.window?.selectNextKeyView(nil)
            case #selector(NSResponder.insertBacktab(_:)): view.window?.selectPreviousKeyView(nil)
            default: return false
            }
            return true
        }
    }
}

final class DraftTextView: NSTextView {
    var onFocus: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus?(true) }
        return took
    }

    override func resignFirstResponder() -> Bool {
        let left = super.resignFirstResponder()
        if left { onFocus?(false) }
        return left
    }
}
