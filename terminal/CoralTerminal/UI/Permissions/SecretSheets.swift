import SwiftUI

/// A sheet over a secret's page: Edit value (C2e) or Remove (C2f), for the line Coral found.
enum SecretSheet: Equatable {
    case replace(ShellSecretLine)
    case remove(ShellSecretLine)

    var line: ShellSecretLine {
        switch self {
        case .replace(let line), .remove(let line): line
        }
    }
}

/// C2e: a new value for one secret, from its page or from the terminal settings' Text view (T2). The value lives
/// only in this sheet's state: it goes to `replace`, then it is cleared, and it is cleared when the sheet goes
/// too. Dots only, with no way to show it; the secure field turns on Secure Input while it has the keys. Esc
/// cancels, ↵ replaces once something is typed.
struct SecretReplaceSheet: View {
    let name: String
    let ui: WorkspaceUI
    /// Throws a `ShellSecretsError` or a `ShellSettingsError` the sheet shows as one line.
    let replace: @MainActor (String) async throws -> Void
    let cancel: () -> Void

    @State private var value: String
    @State private var error: String?
    @State private var busy = false
    @State private var keys: WorkspaceUI.SheetKeys?
    @FocusState private var focused: Bool

    /// `demoValue`: the Debug screenshots' stand-in, so the field shows its dots.
    init(name: String, ui: WorkspaceUI, demoValue: String? = nil,
         replace: @escaping @MainActor (String) async throws -> Void, cancel: @escaping () -> Void) {
        self.name = name
        self.ui = ui
        self.replace = replace
        self.cancel = cancel
        _value = State(initialValue: demoValue ?? "")
    }

    var body: some View {
        SecretSheetCard {
            Text("Replace \(name)?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(PermissionsPageModel.replaceLine)
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("New value", text: $value)
                .textFieldStyle(.plain)
                .font(TypeScale.mono(13))
                .foregroundStyle(Theme.textPrimary)
                .focused($focused)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? Theme.coral : Theme.hairline(0.14), lineWidth: focused ? 1.5 : 1))
                .animation(Motion.hover, value: focused)
                .accessibilityLabel("New value for \(name)")
                .padding(.top, 4)
            if let error {
                Text(error)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.diffRemoved)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SheetButton(title: "Cancel", style: .plain, action: cancel)
                SheetButton(title: "Replace", style: .coral, action: confirm)
                    .disabled(value.isEmpty || busy)
                    .opacity(value.isEmpty || busy ? 0.5 : 1)
                    .animation(Motion.hover, value: value.isEmpty)
            }
            .padding(.top, 4)
        }
        .animation(Motion.standard, value: error)
        .onAppear {
            focused = true
            let keys = WorkspaceUI.SheetKeys(cancel: cancel, confirm: confirm)
            self.keys = keys
            ui.connectionsSheet = keys
        }
        .onDisappear {
            value = ""
            // Another sheet may have set its keys since: only this one's go.
            if ui.connectionsSheet?.id == keys?.id { ui.connectionsSheet = nil }
        }
        // A new value clears the last error.
        .onChange(of: value) { if error != nil { error = nil } }
    }

    private func confirm() {
        guard !value.isEmpty, !busy else { return }
        busy = true
        let typed = value
        Task { @MainActor in
            defer { busy = false }
            do {
                try await replace(typed)
                value = ""
            } catch let failure as ShellSecretsError {
                error = failure.message
            } catch let failure as ShellSettingsError {
                error = failure.message
            } catch {
                self.error = ShellSecretsError.failed("your terminal settings").message
            }
        }
    }
}

/// C2f: removing one secret from the terminal settings, after saying who stops working without it. Esc
/// cancels, ↵ removes.
struct SecretRemoveSheet: View {
    let name: String
    let ui: WorkspaceUI
    /// Throws a `ShellSecretsError` the sheet shows as one line.
    let remove: @MainActor () async throws -> Void
    let cancel: () -> Void

    @State private var error: String?
    @State private var busy = false
    @State private var keys: WorkspaceUI.SheetKeys?

    var body: some View {
        SecretSheetCard {
            Text("Remove \(name)?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(PermissionsPageModel.removeLine(name))
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.diffRemoved)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SheetButton(title: "Cancel", style: .plain, action: cancel)
                SheetButton(title: "Remove", style: .destructive, action: confirm)
                    .disabled(busy)
                    .opacity(busy ? 0.5 : 1)
            }
            .padding(.top, 4)
        }
        .animation(Motion.standard, value: error)
        .onAppear {
            let keys = WorkspaceUI.SheetKeys(cancel: cancel, confirm: confirm)
            self.keys = keys
            ui.connectionsSheet = keys
        }
        .onDisappear { if ui.connectionsSheet?.id == keys?.id { ui.connectionsSheet = nil } }
    }

    private func confirm() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await remove()
            } catch let failure as ShellSecretsError {
                error = failure.message
            } catch {
                self.error = ShellSecretsError.failed("your terminal settings").message
            }
        }
    }
}

/// The sheets' card: 400 wide, the card color with a hairline and a soft shadow, like the C4 ask.
struct SecretSheetCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(20)
        .frame(width: 400, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// Cancel (a soft wash), Replace (coral), Remove (red): 13 medium, 30 tall.
struct SheetButton: View {
    enum Style { case plain, coral, destructive }

    let title: String
    let style: Style
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(style == .plain ? Theme.textPrimary : Theme.onCoral)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(fill, in: .rect(cornerRadius: 8))
                .overlay {
                    if style == .plain {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.1), lineWidth: 1)
                    }
                }
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }

    private var fill: Color {
        switch style {
        case .plain: Theme.overlay(hovering ? 0.09 : 0.06)
        case .coral: Theme.coral.opacity(hovering ? 0.88 : 1)
        case .destructive: Theme.diffRemoved.opacity(hovering ? 0.88 : 1)
        }
    }
}
