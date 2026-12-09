import AppKit
import SwiftUI

/// SP3 and SP4: "Save as a prompt". A name, the text (`{ }` makes a blank), the `/` word and where it works. Text
/// that looks like a key turns Save off, says what it looks like and offers "Remove it"; the check runs on every
/// edit and again in the store on save.
struct SavePromptSheet: View {
    let draft: SavePromptDraft
    let model: SavedPromptsModel
    let done: () -> Void

    @State private var name: String
    @State private var text: String
    @State private var word: String
    /// The user typed the word: a name change no longer rewrites it.
    @State private var wordEdited: Bool
    @State private var thisProject: Bool
    @State private var saveError: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(draft: SavePromptDraft, model: SavedPromptsModel, done: @escaping () -> Void) {
        self.draft = draft
        self.model = model
        self.done = done
        let existing = draft.existing
        let start = existing?.name ?? Self.suggestedName(draft.text)
        _name = State(initialValue: start)
        _text = State(initialValue: existing?.text ?? draft.text)
        _word = State(initialValue: existing?.word ?? PromptTemplate.word(from: start))
        _wordEdited = State(initialValue: existing != nil)
        _thisProject = State(initialValue: existing.map { $0.project != nil } ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.existing == nil ? "Save as a prompt" : "Edit prompt")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            field("Name") {
                TextField("", text: $name)
                    .textFieldStyle(.plain)
                    .font(TypeScale.body)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(fieldBackground(alert: false))
                    .accessibilityLabel("Name")
                    .onChange(of: name) { _, new in
                        if !wordEdited { word = PromptTemplate.word(from: new) }
                    }
            }
            field("Prompt") {
                VStack(alignment: .leading, spacing: 8) {
                    PromptTextEditor(text: $text, finding: finding?.range)
                        .frame(minHeight: 40, maxHeight: 160)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(fieldBackground(alert: finding != nil))
                    if let finding {
                        KeyWarning(kind: finding.kind) { remove(finding) }
                            .transition(riseTransition)
                    } else {
                        Text("Put a word in { } to make a blank you fill each time.")
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textTertiary)
                            .transition(.opacity)
                    }
                }
            }
            HStack(alignment: .top, spacing: 16) {
                field("Type to use it") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 1) {
                            Text("/")
                                .font(TypeScale.mono(13))
                                .foregroundStyle(Theme.textSecondary)
                            TextField("", text: Binding(get: { word }, set: { new in
                                wordEdited = true
                                word = new.lowercased().replacingOccurrences(of: " ", with: "-")
                            }))
                            .textFieldStyle(.plain)
                            .font(TypeScale.mono(13))
                            .accessibilityLabel("Slash word")
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(fieldBackground(alert: wordProblem != nil))
                        if let wordProblem {
                            Text(wordProblem)
                                .font(TypeScale.small)
                                .foregroundStyle(Theme.failure)
                                .transition(.opacity)
                        }
                    }
                }
                .frame(width: 180)
                field("Use in") {
                    Picker("", selection: $thisProject) {
                        if let project = projectName { Text("\(project) only").tag(true) }
                        Text("Every project").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Use in")
                }
            }
            HStack(spacing: 10) {
                Text(saveError ?? "Works in every agent's Chat")
                    .font(TypeScale.small)
                    .foregroundStyle(saveError == nil ? Theme.textTertiary : Theme.failure)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                CTButton("Cancel") { done() }
                    .keyboardShortcut(.cancelAction)
                CTButton("Save", style: .coral) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .opacity(canSave ? 1 : 0.45)
                    .accessibilityHint(canSave ? "" : whyNot)
            }
        }
        .padding(22)
        .frame(width: 540)
        .background(Theme.card)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: finding?.kind)
        .animation(Motion.standard, value: wordProblem)
    }

    // MARK: Checks

    /// The first key-like thing in the name, text or word (SP4); the text's comes first since it can be removed.
    private var finding: SecretScan.Finding? {
        SecretScan.first(in: text)
    }

    private var otherKey: String? {
        (SecretScan.first(in: name) ?? SecretScan.first(in: word))?.kind
    }

    private var projectKey: String? { draft.existing?.project ?? draft.projectKey }
    private var projectName: String? { draft.existing?.projectName ?? draft.projectName }

    private var wordProblem: String? {
        guard !word.isEmpty else { return nil }
        guard PromptTemplate.isValidWord(word) else { return "Use a-z, 0-9 and -" }
        if model.taken(word: word, project: thisProject ? projectKey : nil, except: draft.existing?.id) != nil {
            return "Another prompt uses /\(word)"
        }
        return nil
    }

    private var canSave: Bool {
        finding == nil && otherKey == nil && wordProblem == nil && !word.isEmpty
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var whyNot: String {
        if let finding { return "This looks like a \(finding.kind)" }
        if let otherKey { return "The name looks like a \(otherKey)" }
        if let wordProblem { return wordProblem }
        return "Add a name, the prompt and a word"
    }

    private func remove(_ finding: SecretScan.Finding) {
        withAnimation(reduceMotion ? nil : Motion.standard) {
            text = SecretScan.removing(finding, from: text)
        }
    }

    private func save() {
        guard canSave else { return }
        let now = Date()
        var record = draft.existing ?? SavedPromptRecord(id: UUID().uuidString, name: "", text: "", word: "",
                                                         project: nil, projectName: nil, uses: 0, created: now,
                                                         updated: now, lastUsed: nil)
        record.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        record.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        record.word = word
        record.project = thisProject ? projectKey : nil
        record.projectName = thisProject ? projectName : nil
        record.updated = now
        if model.save(record) {
            done()
        } else {
            saveError = model.lastError
        }
    }

    /// A first guess at a name: the message's first few words.
    static func suggestedName(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(4).joined(separator: " ")
        let clean = words.trimmingCharacters(in: .punctuationCharacters)
        guard SecretScan.first(in: clean) == nil else { return "" }
        return String(clean.prefix(40))
    }

    // MARK: Pieces

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            content()
        }
    }

    private func fieldBackground(alert: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Theme.overlay(0.04))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(alert ? Theme.failure.opacity(0.75) : Theme.hairline(0.10), lineWidth: alert ? 1.5 : 1))
    }

    private var riseTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
    }
}

/// SP4's note: what it looks like, why keys stay out, where they go instead, and "Remove it".
private struct KeyWarning: View {
    let kind: String
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(.alert, size: 16)
                .foregroundStyle(Theme.failure)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("This looks like a \(kind)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Prompts are saved as plain text, so keys stay out. Add it in Connections › Secrets instead.")
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            CTButton("Remove it", action: remove)
        }
        .padding(12)
        .background(Theme.failure.opacity(0.08), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.failure.opacity(0.30), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("This looks like a \(kind). Save is off.")
    }
}

/// The prompt's text in the sheet: `{ }` blanks on a coral wash, a key-like run in red mono. Tab moves on to the
/// next field instead of typing a tab.
struct PromptTextEditor: NSViewRepresentable {
    @Binding var text: String
    let finding: NSRange?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.font = .systemFont(ofSize: 13)
        view.textColor = Theme.textPrimaryNS
        view.insertionPointColor = Theme.textPrimaryNS
        view.string = text
        view.setAccessibilityLabel("Prompt")
        context.coordinator.view = view
        context.coordinator.restyle()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = context.coordinator.view else { return }
        if view.string != text {
            view.string = text
        }
        context.coordinator.restyle()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextEditor
        weak var view: NSTextView?

        init(_ parent: PromptTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            restyle()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertTab(_:)) {
                textView.window?.selectNextKeyView(nil)
                return true
            }
            if selector == #selector(NSResponder.insertBacktab(_:)) {
                textView.window?.selectPreviousKeyView(nil)
                return true
            }
            return false
        }

        /// Attributes only: the text and the caret stay.
        func restyle() {
            guard let view, let storage = view.textStorage else { return }
            let whole = NSRange(location: 0, length: storage.length)
            guard whole.length > 0 else { return }
            storage.beginEditing()
            storage.setAttributes([.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.textPrimaryNS],
                                  range: whole)
            for range in PromptTemplate.blankRanges(in: storage.string) {
                storage.addAttributes([.backgroundColor: Theme.blankWashNS, .foregroundColor: Theme.coralTextNS],
                                      range: range)
            }
            if let finding = parent.finding, NSMaxRange(finding) <= whole.length {
                storage.addAttributes([.backgroundColor: Theme.invalidTextNS.withAlphaComponent(0.18),
                                       .foregroundColor: Theme.invalidTextNS,
                                       .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)],
                                      range: finding)
            }
            storage.endEditing()
        }
    }
}
