import AppKit
import SwiftUI

/// A sheet over the terminal settings page.
enum TerminalSettingsSheet: Equatable {
    /// T3, with that kind picked.
    case add(ShellSettingEntry.Kind)
    case remove(ShellSettingEntry)
    case putBack(SettingsBackup)
    /// Unsaved text, before showing that view.
    case discard(then: TerminalSettingsMode)
    /// A secret chip's Edit in the Text view: C2e.
    case replace(ShellSettingEntry)
}

enum TerminalSettingsMode: String, CaseIterable {
    case simple = "Simple"
    case text = "Text"
}

// MARK: Add (T3)

/// T3: one new line for the terminal settings. Kind chips (picked from the section it came from), the fields for
/// that kind, the exact line it adds (a secret's value as dots) and who gets it. A secret's value is typed into a
/// secure field and lives only in this sheet's state; switching to or from Secret clears the value, so a secret
/// never shows in a plain field. Esc cancels, ↵ adds once it is valid.
struct TerminalSettingsAddSheet: View {
    let ui: WorkspaceUI
    let display: String
    let syntax: ShellSecretLine.Syntax
    let home: String
    /// Throws a `ShellSettingsError`; `exists` goes to `exists` instead of a line here.
    let add: @MainActor (TerminalSettingsDraft) async throws -> Void
    let exists: (String, ShellSettingEntry.Kind) -> Void
    let cancel: () -> Void

    @State private var draft: TerminalSettingsDraft
    @State private var error: String?
    @State private var busy = false
    @State private var keys: WorkspaceUI.SheetKeys?
    @FocusState private var focus: Field?

    private enum Field: Hashable { case name, value }

    /// `demo`: the Debug screenshots' stand-in, so the sheet shows filled in.
    init(ui: WorkspaceUI, kind: ShellSettingEntry.Kind, display: String, syntax: ShellSecretLine.Syntax,
         home: String, demo: TerminalSettingsDraft? = nil,
         add: @escaping @MainActor (TerminalSettingsDraft) async throws -> Void,
         exists: @escaping (String, ShellSettingEntry.Kind) -> Void, cancel: @escaping () -> Void) {
        self.ui = ui
        self.display = display
        self.syntax = syntax
        self.home = home
        self.add = add
        self.exists = exists
        self.cancel = cancel
        _draft = State(initialValue: demo ?? TerminalSettingsDraft(kind: kind))
    }

    private typealias Model = TerminalSettingsPageModel

    private var valid: Bool { Model.isValid(draft, syntax: syntax, home: home) }

    var body: some View {
        let titles = Model.fieldTitles(draft.kind)
        SecretSheetCard {
            Text("Add to terminal settings")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            ChipFlow(spacing: 6) {
                ForEach(ShellSettingEntry.Kind.allCases, id: \.self) { kind in
                    KindChip(title: Model.kindTitle(kind), selected: draft.kind == kind) { pick(kind) }
                }
            }
            .padding(.top, 2)
            .padding(.bottom, 4)
            fieldTitle(titles.name)
            if draft.kind == .folder {
                HStack(spacing: 8) {
                    field(TextField("~/bin", text: $draft.name), field: .name, label: "Folder")
                    SmallButton(title: "Choose\u{2026}") { chooseFolder() }
                        .accessibilityLabel("Choose a folder")
                }
            } else {
                field(TextField(draft.kind == .shortcut ? "gs" : "NAME", text: $draft.name), field: .name,
                      label: titles.name)
            }
            if let valueTitle = titles.value {
                fieldTitle(valueTitle)
                    .padding(.top, 2)
                if draft.kind == .secret {
                    field(SecureField("Value", text: $draft.value), field: .value, label: "Value")
                } else {
                    field(TextField(draft.kind == .shortcut ? "git status" : "Value", text: $draft.value),
                          field: .value, label: valueTitle)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(Model.previewTitle(display))
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Model.preview(draft, syntax: syntax, home: home))
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .accessibilityLabel("Line it adds")
            }
            .padding(.top, 8)
            Text(Model.addNote(draft.kind))
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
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
                SheetButton(title: "Add", style: .coral, action: confirm)
                    .disabled(!valid || busy)
                    .opacity(valid && !busy ? 1 : 0.5)
                    .animation(Motion.hover, value: valid)
                    .accessibilityLabel("Add to terminal settings")
            }
            .padding(.top, 4)
        }
        .animation(Motion.standard, value: draft.kind)
        .animation(Motion.standard, value: error)
        .onAppear {
            focus = .name
            let keys = WorkspaceUI.SheetKeys(cancel: cancel, confirm: confirm)
            self.keys = keys
            ui.connectionsSheet = keys
        }
        .onDisappear {
            draft.value = ""
            if ui.connectionsSheet?.id == keys?.id { ui.connectionsSheet = nil }
        }
        .onChange(of: draft) { if error != nil { error = nil } }
    }

    private func fieldTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .accessibilityHidden(true)
    }

    private func field(_ content: some View, field: Field, label: String) -> some View {
        content
            .textFieldStyle(.plain)
            .font(TypeScale.mono(13))
            .foregroundStyle(Theme.textPrimary)
            .autocorrectionDisabled()
            .focused($focus, equals: field)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focus == field ? Theme.coral : Theme.hairline(0.14), lineWidth: focus == field ? 1.5 : 1))
            .animation(Motion.hover, value: focus == field)
            .accessibilityLabel(label)
    }

    private func pick(_ kind: ShellSettingEntry.Kind) {
        guard kind != draft.kind else { return }
        // A secret's value never moves into a plain field, nor a plain value into a secret's.
        if kind == .secret || draft.kind == .secret { draft.value = "" }
        if kind == .folder || draft.kind == .folder { draft.name = "" }
        draft.kind = kind
        focus = .name
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        let home = home
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                draft.name = Model.folderInput(url.path, home: home)
            }
        }
        TrustSheets.run(panel, on: NSApp.keyWindow, completion: handle)
    }

    private func confirm() {
        guard valid, !busy else { return }
        busy = true
        let typed = draft
        Task { @MainActor in
            defer { busy = false }
            do {
                try await add(typed)
                draft.value = ""
            } catch ShellSettingsError.exists(let name) {
                exists(name, typed.kind)
            } catch {
                self.error = ((error as? ShellSettingsError) ?? .failed("your terminal settings")).message
            }
        }
    }
}

/// One kind chip: coral wash and text when picked, a soft wash otherwise.
private struct KindChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Theme.coralText : Theme.textStrong)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(selected ? Theme.coral.opacity(0.16) : Theme.overlay(hovering ? 0.09 : 0.06),
                            in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Theme.coralHairline : Theme.hairline(0.08), lineWidth: 1))
                .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .animation(Motion.standard, value: selected)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Confirm

/// A small question over the page: Remove, Put back, Discard. One line under the title at most. Esc cancels,
/// ↵ does what it asks; a failure shows as one line.
struct TerminalSettingsConfirmSheet: View {
    let ui: WorkspaceUI
    let title: String
    let line: String?
    let confirmTitle: String
    let style: SheetButton.Style
    let confirm: @MainActor () async throws -> Void
    let cancel: () -> Void

    @State private var error: String?
    @State private var busy = false
    @State private var keys: WorkspaceUI.SheetKeys?

    var body: some View {
        SecretSheetCard {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let line {
                Text(line)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
                SheetButton(title: confirmTitle, style: style, action: run)
                    .disabled(busy)
                    .opacity(busy ? 0.5 : 1)
            }
            .padding(.top, 4)
        }
        .animation(Motion.standard, value: error)
        .onAppear {
            let keys = WorkspaceUI.SheetKeys(cancel: cancel, confirm: run)
            self.keys = keys
            ui.connectionsSheet = keys
        }
        .onDisappear { if ui.connectionsSheet?.id == keys?.id { ui.connectionsSheet = nil } }
    }

    private func run() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await confirm()
            } catch {
                self.error = ((error as? ShellSettingsError) ?? .failed("your terminal settings")).message
            }
        }
    }
}
