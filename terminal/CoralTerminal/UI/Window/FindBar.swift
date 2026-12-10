import AppKit
import SwiftUI

/// What a tab's find bar holds (K3+++, Figma FD1): the text it looks for and what the engine found. A tab keeps it
/// while another tab shows; Esc ends it.
struct FindState: Equatable {
    var text = ""
    /// How many matches in the whole history; nil until the engine says.
    var total: Int?
    /// The current match, from 0; nil before ↩ picks one.
    var selected: Int?
    /// Bumped to put the keyboard in the bar's field.
    var focus = 0

    /// "3 of 8", "8 matches", "No matches", or nothing while there is nothing to say.
    var count: String {
        guard !text.isEmpty, let total else { return "" }
        if total == 0 { return "No matches" }
        if let selected, selected < total { return "\(selected + 1) of \(total)" }
        return total == 1 ? "1 match" : "\(total) matches"
    }
}

/// The find bar's steps, shared by the window's keys and the bar's own buttons. Ghostty searches; the bar shows.
@MainActor
enum FindBarSteps {
    /// Opens the tab's bar with `text`, or what it had, and puts the keyboard in it. False without a terminal.
    static func open(_ tab: String, text: String?, ui: WorkspaceUI, store: SurfaceStore) -> Bool {
        guard let surface = store.existing(tab) else { return false }
        listen(tab, surface: surface, ui: ui)
        var state = ui.finds[tab] ?? FindState()
        let changed = text != nil && text != state.text
        if let text, changed {
            state.text = text
            state.total = nil
            state.selected = nil
        }
        state.focus += 1
        ui.finds[tab] = state
        // An empty text clears what an earlier one lit.
        if !state.text.isEmpty || changed { surface.search(state.text) }
        return true
    }

    /// The field's text changed: the engine looks again from the start.
    static func type(_ tab: String, _ text: String, ui: WorkspaceUI, store: SurfaceStore) {
        guard var state = ui.finds[tab], state.text != text else { return }
        state.text = text
        state.total = nil
        state.selected = nil
        ui.finds[tab] = state
        store.existing(tab)?.search(text)
    }

    /// ↩ or ⌘G: the next match; ⇧↩ or ⇧⌘G: the one before.
    static func step(_ tab: String, back: Bool, ui: WorkspaceUI, store: SurfaceStore) {
        guard let state = ui.finds[tab], !state.text.isEmpty, state.total != 0 else { return }
        store.existing(tab)?.stepSearch(back: back)
    }

    /// Esc or ×: the matches go, the bar closes and the terminal takes the keys again.
    static func close(_ tab: String, ui: WorkspaceUI, store: SurfaceStore) {
        guard ui.finds[tab] != nil else { return }
        store.existing(tab)?.endSearch()
        ui.finds[tab] = nil
        ui.focusTerminal()
    }

    /// What the engine says comes to the tab's bar. One started by the engine itself opens the bar.
    static func listen(_ tab: String, surface: SurfaceView, ui: WorkspaceUI) {
        surface.searchReported = { [weak ui] news in
            guard let ui else { return }
            switch news {
            case .started(let needle):
                var state = ui.finds[tab] ?? FindState()
                if let needle, !needle.isEmpty { state.text = needle }
                ui.finds[tab] = state
            case .ended:
                ui.finds[tab] = nil
            case .total(let total):
                ui.finds[tab]?.total = total
            case .selected(let selected):
                ui.finds[tab]?.selected = selected
            }
        }
    }
}

/// ⌘F's bar at the terminal's top right (Figma FD1, Ghostty's place): the field, how many, ↑ ↓ and ×.
struct FindBar: View {
    let state: FindState
    let type: (String) -> Void
    let step: (_ back: Bool) -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Icon(.search, size: 13)
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            FindField(text: state.text, focus: state.focus, type: type, step: step, close: close)
                .frame(minWidth: 120)
            Text(state.count)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(state.total == 0 && !state.text.isEmpty ? Theme.failure : Theme.textTertiary)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
                .accessibilityLabel(state.count)
                .accessibilityAddTraits(.updatesFrequently)
            Rectangle().fill(Theme.textPrimary.opacity(0.12)).frame(width: 1, height: 16).accessibilityHidden(true)
            let canStep = !state.text.isEmpty && state.total != 0
            barButton(.arrowUp, label: "Previous match", key: "⇧↩", enabled: canStep) { step(true) }
            barButton(.arrowDown, label: "Next match", key: "↩", enabled: canStep) { step(false) }
            barButton(.cancel, label: "Close", key: "Esc", enabled: true, action: close)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .frame(width: 330)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.textPrimary.opacity(0.12)))
        .shadow(color: Theme.cardShadow, radius: 12, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in terminal")
    }

    private func barButton(_ icon: HugeIcon, label: String, key: String, enabled: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon(icon, size: 14)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Theme.textPrimary : Theme.textTertiary)
        .disabled(!enabled)
        .help("\(label) (\(key))")
        .accessibilityLabel(label)
    }
}

/// The bar's field: an AppKit field so ↩, ⇧↩ and Esc reach the bar before the window's keys.
private struct FindField: NSViewRepresentable {
    let text: String
    let focus: Int
    let type: (String) -> Void
    let step: (_ back: Bool) -> Void
    let close: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = Theme.textPrimaryNS
        field.placeholderString = "Find"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Find in terminal")
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        // Typing keeps them equal; a different text came from elsewhere (`terminal.search`) and shows, as looked for.
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.focused != focus {
            context.coordinator.focused = focus
            // On the next turn: the bar may only just be in the window.
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FindField
        var focused = 0

        init(_ parent: FindField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.type(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
                return true
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.step(true)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.close()
                return true
            case #selector(NSResponder.moveUp(_:)):
                parent.step(true)
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.step(false)
                return true
            default:
                return false
            }
        }
    }
}
