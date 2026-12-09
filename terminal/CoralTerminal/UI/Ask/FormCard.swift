import SwiftUI

/// A5: an MCP server asks for details. Text, picker and switch fields; ⇥ moves between them, ↑↓ or Space
/// changes a picker, Space flips a switch; ↵ sends, ⌘⌫ declines. Esc only leaves a field.
struct FormCard: View {
    let state: AskCardState
    let form: FormAsk
    let agent: AskAgent

    @Environment(\.askAct) private var act

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(form.server) asks \(agent.name) for details")
            if let message = form.message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(AskStyle.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .readingDirection(of: message)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(form.fields.enumerated()), id: \.offset) { i, field in
                    row(field, at: i)
                }
            }
            HStack(spacing: 10) {
                AskButton(title: "Send", key: "↵", role: .primary) { act { state.sendForm() } }
                AskButton(title: "Decline", key: "⌘⌫") { act { state.declineForm() } }
                AskHint("⇥ next field")
            }
        }
    }

    @ViewBuilder private func row(_ field: FormAsk.Field, at i: Int) -> some View {
        let focused = state.formFocus == i
        let value = state.formValues.indices.contains(i) ? state.formValues[i] : field.value
        switch field.kind {
        case .text(let placeholder):
            labeled(field.label, needed: state.formNeeds == i) {
                AskInput(text: Self.text(value), placeholder: placeholder, focused: focused) {
                    act { state.focus(.form(i)) }
                }
            }
        case .choice(let options):
            labeled(field.label) {
                ChoiceBox(value: Self.text(value), focused: focused) {
                    act {
                        state.focus(.form(i))
                        let at = options.firstIndex(of: Self.text(value)) ?? 0
                        if !options.isEmpty { state.setFormValue(.choice(options[(at + 1) % options.count]), at: i) }
                    }
                }
            }
        case .toggle:
            let on = if case .flag(let on) = value { on } else { false }
            HStack(spacing: 10) {
                AskSwitch(on: on, focused: focused)
                Text(field.label)
                    .font(.system(size: 14))
                    .foregroundStyle(AskStyle.primary)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
            .onTapGesture {
                act {
                    state.focus(.form(i))
                    state.setFormValue(.flag(!on), at: i)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(field.label)
            .accessibilityValue(on ? "On" : "Off")
            .accessibilityAddTraits(.isButton)
        }
    }

    /// `needed`: Send stopped here; the words say why, not only the color.
    private func labeled(_ label: String, needed: Bool = false, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label)
                    .font(AskStyle.labelFont)
                    .foregroundStyle(AskStyle.secondary)
                if needed {
                    Text("Needed")
                        .font(AskStyle.labelFont)
                        .foregroundStyle(AskStyle.production)
                        .transition(.opacity.combined(with: .offset(x: -4)))
                }
            }
            .animation(.snappy(duration: 0.2), value: needed)
            content()
        }
    }

    private static func text(_ value: FormValue) -> String {
        switch value {
        case .text(let s), .choice(let s): s
        case .flag(let on): on ? "On" : "Off"
        }
    }
}

/// A picker drawn like a field: the value and a chevron. A click or ↓ moves to the next choice.
private struct ChoiceBox: View {
    let value: String
    let focused: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(value)
                .font(.system(size: 13))
                .foregroundStyle(AskStyle.primary)
                .contentTransition(.opacity)
            Icon(.unfoldMore, size: 13, lineWidth: 1.75)
                .foregroundStyle(AskStyle.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AskStyle.overlay(0.05), in: .rect(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused ? AskStyle.coral.opacity(0.6) : AskStyle.overlay(0.08), lineWidth: 1)
        }
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
    }
}

/// A 34×20 switch whose knob slides.
private struct AskSwitch: View {
    let on: Bool
    let focused: Bool

    var body: some View {
        Capsule()
            .fill(on ? AskStyle.switchOn : AskStyle.overlay(0.16))
            .frame(width: 34, height: 20)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle()
                    .fill(Theme.knob)
                    .shadow(color: Theme.knobShadow, radius: 1, y: 0.5)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
            .overlay {
                Capsule()
                    .strokeBorder(AskStyle.coral.opacity(focused ? 0.6 : 0), lineWidth: 1.5)
                    .padding(-3)
            }
    }
}
