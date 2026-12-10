import SwiftUI

/// The terminal settings page (Figma T1, T2, T3): what every new terminal and agent starts with, from the login
/// shell's startup file. Simple shows the plain lines as Secrets, Shortcuts, Folders for apps and Settings, each
/// with Edit inline and Remove; Text shows the whole file to edit, secret values as dots. "+ Add" opens T3.
/// Opened from C1's "Terminal settings ›" and C2d's "Open in Terminal settings"; takes the canvas like a
/// permissions page. Every change goes through `TerminalSettingsCenter` (the sample's while the sample
/// connections show, so the sample never touches a file).
struct TerminalSettingsPage: View {
    let ui: WorkspaceUI

    @State private var mode: TerminalSettingsMode = .simple
    @State private var sheet: TerminalSettingsSheet?
    /// The row whose inline field shows, by `TerminalSettingsPageModel.rowIDs`.
    @State private var editing: String?
    @State private var editValue = ""
    @State private var editBusy = false
    @State private var editKeys: WorkspaceUI.SheetKeys?
    /// One line under a row whose change didn't go through.
    @State private var rowErrors: [String: String] = [:]
    @State private var textError: String?
    @State private var saving = false
    @State private var focusLine: FocusLine?
    @State private var addRequest: AddRequest?
    @FocusState private var editFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias Model = TerminalSettingsPageModel

    /// A line the editor shows and selects; `request` asks again for the same line.
    private struct FocusLine: Equatable {
        var line: Int
        var request: Int
    }

    /// The add sheet's kind and, for the Debug screenshots, what it shows filled in.
    private struct AddRequest: Equatable {
        var kind: ShellSettingEntry.Kind
        var demo: TerminalSettingsDraft?
    }

    private var sample: Bool { ui.connections.source is SampleConnections }
    private var center: TerminalSettingsCenter { TerminalSettingsCenter.center(sample: sample) }

    var body: some View {
        ZStack(alignment: .top) {
            page
            sheetLayer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .animation(Motion.standard, value: sheet)
        .animation(Motion.standard, value: mode)
        .task(id: sample) {
            await center.refresh()
            #if DEBUG
            runSampleDemo()
            #endif
        }
        .onDisappear { endEdit() }
    }

    // MARK: Page

    @ViewBuilder
    private var page: some View {
        let snapshot = center.snapshot
        switch mode {
        case .simple:
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    head
                    Group {
                        if let snapshot {
                            simple(snapshot)
                                .transition(.opacity)
                        } else {
                            status
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Motion.standard, value: snapshot == nil)
            }
            .scrollIndicators(.automatic)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        case .text:
            VStack(alignment: .leading, spacing: 0) {
                head
                Group {
                    if let snapshot {
                        text(snapshot)
                    } else {
                        status
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transition(.opacity)
        }
    }

    /// The back link and the title row.
    private var head: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackLink { ui.hideConnectionDetail() }
                .padding(.leading, 20)
                .padding(.top, 13)
                .padding(.bottom, 14)
            titleRow
                .padding(.horizontal, 24)
        }
    }

    /// Reading, or why the page can't show the settings.
    private var status: some View {
        Text(center.readError?.message ?? "Reading")
            .font(TypeScale.body)
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
            .transition(.opacity)
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.overlay(0.08))
                .frame(width: 36, height: 36)
                .overlay {
                    Text(">_")
                        .font(TypeScale.mono(13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(Model.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Model.subtitle)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            ModeSwitch(mode: mode) { setMode($0) }
                .disabled(center.snapshot == nil)
            CoralSmallButton(title: "+ Add") { openAdd(.secret) }
                .disabled(center.snapshot == nil)
                .opacity(center.snapshot == nil ? 0.5 : 1)
                .accessibilityLabel("Add to terminal settings")
        }
    }

    // MARK: Simple (T1)

    private func simple(_ snapshot: ShellSettingsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Model.sections(snapshot)) { section in
                sectionView(section)
            }
            VStack(alignment: .leading, spacing: 10) {
                if let other = Model.otherLinesLine(snapshot.otherLines) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(other)
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                        TextLink(title: "Show in Text \u{203A}") { setMode(.text) }
                            .accessibilityLabel("Show every line in Text")
                    }
                    .transition(.opacity)
                }
                simpleFooter(snapshot)
            }
        }
        .animation(Motion.standard, value: snapshot)
        .animation(Motion.standard, value: editing)
        .animation(Motion.standard, value: rowErrors)
    }

    private func sectionView(_ section: TerminalSettingsSection) -> some View {
        let ids = Model.rowIDs(section.entries)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(section.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize()
                Text(section.line)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                TextLink(title: "+ Add", tint: Theme.coralText) { openAdd(section.kind) }
                    .accessibilityLabel("Add a \(Model.kindTitle(section.kind).lowercased())")
            }
            if !section.entries.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(zip(ids, section.entries)), id: \.0) { id, entry in
                        VStack(spacing: 0) {
                            if id != ids.first {
                                Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
                            }
                            row(entry, id: id)
                        }
                        .transition(rowTransition)
                    }
                }
                .background(Theme.card, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
                .clipShape(.rect(cornerRadius: 10))
                .transition(.opacity)
            }
        }
    }

    private var rowTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4))
    }

    private func row(_ entry: ShellSettingEntry, id: String) -> some View {
        let isEditing = editing == id
        let note = entry.kind == .folder ? Model.folderNote(entry.name)
            : entry.kind == .secret ? Model.secretNote(entry.name) : nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(TypeScale.mono(12.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if let note {
                        Text(note)
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(minWidth: 150, maxWidth: entry.kind == .folder && !isEditing ? .infinity : 250,
                       alignment: .leading)
                if isEditing {
                    editField(entry, id: id)
                        .transition(.opacity)
                } else {
                    if let value = Model.shownValue(entry) {
                        Text(value)
                            .font(TypeScale.mono(12.5))
                            .foregroundStyle(entry.kind == .secret ? Theme.textTertiary : Theme.textStrong)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(entry.kind == .secret ? "Value hidden" : value)
                            .transition(.opacity)
                    }
                    HStack(spacing: 10) {
                        if entry.kind == .secret { FlagPill(flag: .secret, size: 10.5) }
                        TextLink(title: Model.editTitle(entry)) { startEdit(entry, id: id) }
                            .accessibilityLabel("\(Model.editTitle(entry)), \(entry.name)")
                        RowMenu(entry: entry) { action in
                            switch action {
                            case .remove: open(.remove(entry))
                            case .whoCanSee: ui.showConnectionDetail("secret:\(entry.name)")
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
            if let error = rowErrors[id] {
                Text(error)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.diffRemoved)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, note == nil && !isEditing ? 8 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isEditing ? Theme.overlay(0.02) : .clear, in: Rectangle())
    }

    /// The inline field: a secure one, empty, for a secret; the value for the others. ↵ saves, Esc cancels.
    private func editField(_ entry: ShellSettingEntry, id: String) -> some View {
        HStack(spacing: 8) {
            Group {
                if entry.kind == .secret {
                    SecureField("New value", text: $editValue)
                } else {
                    TextField(entry.kind == .folder ? "Folder" : "Value", text: $editValue)
                }
            }
            .textFieldStyle(.plain)
            .font(TypeScale.mono(12.5))
            .foregroundStyle(Theme.textPrimary)
            .autocorrectionDisabled()
            .focused($editFocused)
            .onSubmit { saveEdit(entry, id: id) }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(editFocused ? Theme.coral : Theme.hairline(0.14), lineWidth: editFocused ? 1.5 : 1))
            .animation(Motion.hover, value: editFocused)
            .accessibilityLabel("New value for \(entry.name)")
            SmallButton(title: "Cancel") { endEdit() }
                .accessibilityLabel("Cancel editing \(entry.name)")
            CoralSmallButton(title: "Save") { saveEdit(entry, id: id) }
                .disabled(editBusy || (entry.kind == .secret && editValue.isEmpty))
                .opacity(editBusy || (entry.kind == .secret && editValue.isEmpty) ? 0.5 : 1)
                .accessibilityLabel("Save \(entry.name)")
        }
        .frame(maxWidth: .infinity)
    }

    private func simpleFooter(_ snapshot: ShellSettingsSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(Model.simpleFooter(snapshot.display))
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let last = center.lastVersion {
                Text("\u{00B7}")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityHidden(true)
                TextLink(title: "Put back the last version", size: 11) { open(.putBack(last)) }
                    .accessibilityLabel("Put back the last version")
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard, value: center.lastVersion)
    }

    // MARK: Text (T2)

    private func text(_ snapshot: ShellSettingsSnapshot) -> some View {
        // A draft keeps the text it started from, so its changes and its save are against that.
        let original = center.textDraft?.base.maskedText ?? snapshot.maskedText
        let current = center.textDraft?.text ?? snapshot.maskedText
        let dirty = center.textDraft != nil
        let changed = Model.changedLines(original: original, edited: current)
        let lineCount = max(Model.lines(current).count, 1)
        let ideal = CGFloat(lineCount) * SettingsTextEditor.lineHeight + SettingsTextEditor.inset.height * 2 + 4
        let chips = Model.chips(snapshot)
        let binding = Binding<String>(
            get: { center.textDraft?.text ?? snapshot.maskedText },
            set: { new in
                let base = center.textDraft?.base ?? snapshot
                let draft = new == base.maskedText ? nil : TerminalTextDraft(text: new, base: base)
                if center.textDraft != draft { withAnimation(Motion.standard) { center.textDraft = draft } }
                if textError != nil { textError = nil }
            })
        return VStack(alignment: .leading, spacing: 12) {
            if !chips.isEmpty {
                ChipFlow(spacing: 8) {
                    ForEach(chips) { entry in
                        SecretChip(name: entry.name) { open(.replace(entry)) }
                    }
                }
                .transition(.opacity)
            }
            SettingsTextEditor(text: binding, changed: changed,
                               focus: focusLine.map { ($0.line, $0.request) }, label: "Terminal settings text")
                .frame(minHeight: 140, idealHeight: ideal, maxHeight: ideal)
                .background(Theme.overlay(0.03), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
                .clipShape(.rect(cornerRadius: 12))
                .layoutPriority(1)
            if let textError {
                Text(textError)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.diffRemoved)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if dirty {
                HStack(alignment: .center, spacing: 8) {
                    Text(Model.changedLine(Model.changedCount(original: original, edited: current)))
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                    Spacer(minLength: 8)
                    SmallButton(title: "Discard") { discardText() }
                        .accessibilityLabel("Discard your changes")
                    CoralSmallButton(title: "Save") { saveText() }
                        .disabled(saving)
                        .opacity(saving ? 0.5 : 1)
                        .accessibilityLabel("Save terminal settings")
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            Text(Model.textFooter(snapshot.display))
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .animation(Motion.standard, value: dirty)
        .animation(Motion.standard, value: textError)
        .animation(Motion.standard, value: chips)
    }

    // MARK: Actions

    private func setMode(_ new: TerminalSettingsMode) {
        guard new != mode else { return }
        if mode == .text, center.textDraft != nil {
            open(.discard(then: new))
            return
        }
        endEdit()
        withAnimation(Motion.standard) {
            mode = new
            textError = nil
        }
    }

    private func openAdd(_ kind: ShellSettingEntry.Kind, demo: TerminalSettingsDraft? = nil) {
        addRequest = AddRequest(kind: kind, demo: demo)
        open(.add(kind))
    }

    private func open(_ new: TerminalSettingsSheet) {
        endEdit()
        withAnimation(Motion.standard) { sheet = new }
    }

    private func closeSheet() {
        withAnimation(Motion.standard) { sheet = nil }
    }

    private func startEdit(_ entry: ShellSettingEntry, id: String, demoValue: String? = nil) {
        guard entry.editable else {
            // Set on more than one line: Text, at this one.
            withAnimation(Motion.standard) { mode = .text }
            focusLine = FocusLine(line: entry.index + 1, request: (focusLine?.request ?? 0) + 1)
            return
        }
        endEdit()
        withAnimation(Motion.standard) {
            editing = id
            editValue = demoValue ?? Model.editStart(entry)
            rowErrors[id] = nil
        }
        let keys = WorkspaceUI.SheetKeys(cancel: { endEdit() }, confirm: { saveEdit(entry, id: id) })
        editKeys = keys
        ui.connectionsSheet = keys
        Task { @MainActor in editFocused = true }
    }

    /// Closes the inline field; the typed value goes with it.
    private func endEdit() {
        if let editKeys, ui.connectionsSheet?.id == editKeys.id { ui.connectionsSheet = nil }
        editKeys = nil
        guard editing != nil else { return }
        withAnimation(Motion.standard) {
            editing = nil
            editValue = ""
        }
    }

    private func saveEdit(_ entry: ShellSettingEntry, id: String) {
        guard editing == id, !editBusy else { return }
        let value = editValue
        guard entry.kind != .secret || !value.isEmpty else { return }
        editBusy = true
        Task { @MainActor in
            defer { editBusy = false }
            do {
                try await center.setValue(entry, to: value)
                endEdit()
            } catch {
                withAnimation(Motion.standard) { rowErrors[id] = message(error) }
            }
        }
    }

    private func saveText() {
        guard let draft = center.textDraft, !saving else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await center.saveText(draft)
                withAnimation(Motion.standard) {
                    center.textDraft = nil
                    textError = nil
                }
            } catch {
                // Changed outside since the edit started: the draft stays until the user discards it.
                let stale = (error as? ShellSettingsError) == .changedSinceRead
                withAnimation(Motion.standard) { textError = stale ? Model.staleDraftLine : message(error) }
                if case ShellSettingsError.syntax(let line?) = error {
                    focusLine = FocusLine(line: line, request: (focusLine?.request ?? 0) + 1)
                }
            }
        }
    }

    private func discardText() {
        withAnimation(Motion.standard) {
            center.textDraft = nil
            textError = nil
        }
    }

    private func message(_ error: Error) -> String {
        ((error as? ShellSettingsError) ?? .failed("your terminal settings")).message
    }

    /// `exists` from the add sheet: the sheet goes and that row's Edit opens.
    private func openExisting(_ name: String, kind: ShellSettingEntry.Kind) {
        closeSheet()
        guard let snapshot = center.snapshot, let entry = Model.existing(name, kind: kind, in: snapshot) else { return }
        let section = Model.sections(snapshot).first { $0.kind == entry.kind }?.entries ?? []
        guard let index = section.firstIndex(of: entry) else { return }
        withAnimation(Motion.standard) { mode = .simple }
        startEdit(entry, id: Model.rowIDs(section)[index])
    }

    // MARK: Sheets

    /// The sheet over the page, on a dimmed page (the trust layer's page sheet), like a permissions page's.
    private var sheetLayer: some View {
        TrustPageSheet(item: center.snapshot.flatMap { snapshot in sheet.map { ($0, snapshot) } }, top: 104) { open in
            let (sheet, snapshot) = open
            Group {
                switch sheet {
                case .add(let kind):
                    TerminalSettingsAddSheet(
                        ui: ui, kind: addRequest?.kind ?? kind, display: snapshot.display, syntax: snapshot.syntax,
                        home: center.home, demo: addRequest?.demo,
                        add: { draft in
                            try await center.add(draft.kind, name: draft.name, value: draft.value)
                            closeSheet()
                        },
                        exists: { name, kind in openExisting(name, kind: kind) },
                        cancel: closeSheet)
                case .remove(let entry):
                    TerminalSettingsConfirmSheet(
                        ui: ui, title: Model.removeTitle(entry), line: Model.removeLine(entry),
                        confirmTitle: "Remove", style: .destructive,
                        confirm: {
                            try await center.remove(entry)
                            closeSheet()
                        },
                        cancel: closeSheet)
                case .putBack(let backup):
                    TerminalSettingsConfirmSheet(
                        ui: ui, title: Model.putBackQuestion(backup, now: Date()),
                        line: "Coral keeps a copy of what is there now.", confirmTitle: "Put back", style: .coral,
                        confirm: {
                            try await center.putBackLastVersion()
                            center.textDraft = nil
                            closeSheet()
                        },
                        cancel: closeSheet)
                case .discard(let then):
                    TerminalSettingsConfirmSheet(
                        ui: ui, title: "Discard your changes?", line: nil, confirmTitle: "Discard",
                        style: .destructive,
                        confirm: {
                            center.textDraft = nil
                            textError = nil
                            closeSheet()
                            withAnimation(Motion.standard) { mode = then }
                        },
                        cancel: closeSheet)
                case .replace(let entry):
                    SecretReplaceSheet(name: entry.name, ui: ui, demoValue: nil,
                                       replace: { value in
                                           try await center.setValue(entry, to: value)
                                           closeSheet()
                                       },
                                       cancel: closeSheet)
                }
            }
        }
    }

    #if DEBUG
    @MainActor private static var demoDone = false

    /// `-SampleConnectionsTool terminal-settings#text`, `#add` or `#edit-secret`, with the sample connections
    /// only: Text (T2), the add sheet filled in (T3), or the first secret's inline field. Once per run.
    private func runSampleDemo() {
        guard sample, !Self.demoDone, let arg = LaunchArgument.string("SampleConnectionsTool"),
              arg.hasPrefix(Model.pageID + "#"), let snapshot = center.snapshot else { return }
        Self.demoDone = true
        switch arg.dropFirst(Model.pageID.count + 1) {
        case "text":
            withAnimation(Motion.standard) {
                mode = .text
                center.textDraft = TerminalTextDraft(text: snapshot.maskedText.replacingOccurrences(
                    of: "alias ll='ls -la'\n", with: "alias ll='ls -la'\nalias dev2='npm run dev -- --port 3001'\n"),
                                                     base: snapshot)
            }
        case "add":
            openAdd(.secret, demo: TerminalSettingsDraft(kind: .secret, name: "OPENAI_API_KEY",
                                                         value: "sample-value-0000"))
        case "edit-secret":
            guard let first = snapshot.secrets.first else { return }
            startEdit(first, id: Model.rowIDs(snapshot.secrets)[0], demoValue: "sample-value-0000")
        default:
            break
        }
    }
    #endif
}

// MARK: Controls

/// Simple | Text: the picked one on a lifted pill that slides between them.
private struct ModeSwitch: View {
    let mode: TerminalSettingsMode
    let pick: (TerminalSettingsMode) -> Void

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TerminalSettingsMode.allCases, id: \.self) { item in
                Button { pick(item) } label: {
                    Text(item.rawValue)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(item == mode ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background {
                            if item == mode {
                                // Reduce Motion: the pill fades between them instead of sliding.
                                if reduceMotion {
                                    RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.12))
                                        .transition(.opacity)
                                } else {
                                    RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.12))
                                        .matchedGeometryEffect(id: "pill", in: pill)
                                }
                            }
                        }
                        .contentShape(.rect(cornerRadius: 6))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(item == mode ? .isSelected : [])
                .accessibilityHint(item == .simple ? "Show the settings as lists" : "Show every line to edit")
            }
        }
        .padding(2)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .animation(Motion.standard, value: mode)
        .fixedSize()
    }
}

/// A word that acts: Edit, + Add, Show in Text ›, Put back the last version.
private struct TextLink: View {
    let title: String
    var tint: Color?
    var size: CGFloat = 12
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(tint ?? (hovering ? Theme.textPrimary : Theme.textSecondary))
                .opacity(tint != nil && hovering ? 0.8 : 1)
                .fixedSize()
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// A row's "⋯": Remove, and for a secret, Who can see it (C2d).
private struct RowMenu: View {
    enum Action { case remove, whoCanSee }

    let entry: ShellSettingEntry
    let pick: (Action) -> Void

    @State private var hovering = false

    var body: some View {
        Menu {
            if entry.kind == .secret {
                Button("Who can see it") { pick(.whoCanSee) }
                Divider()
            }
            Button("Remove") { pick(.remove) }
        } label: {
            Text("\u{22EF}")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textTertiary)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("More for \(entry.name)")
    }
}

/// A secret over the Text view's editor: its name, dots, and Edit (C2e). Amber, like the Secret tag.
private struct SecretChip: View {
    let name: String
    let edit: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: edit) {
            HStack(spacing: 8) {
                Text(name)
                    .font(TypeScale.mono(11.5, weight: .medium))
                Text(String(repeating: "\u{2022}", count: 4))
                    .font(TypeScale.mono(11.5))
                    .opacity(0.8)
                Text("Edit")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(Theme.needsText)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(hovering ? Theme.needs.opacity(0.26) : Theme.needsPill, in: .rect(cornerRadius: 6))
            .contentShape(.rect(cornerRadius: 6))
            .fixedSize()
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("Edit \(name)")
        .accessibilityHint("Its value stays hidden")
    }
}

/// "Terminal settings ›" on C1's secrets head, "Open in Terminal settings" on C2d: opens the terminal settings.
struct TerminalSettingsLink: View {
    let title: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .fixedSize()
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel("Open terminal settings")
    }
}
