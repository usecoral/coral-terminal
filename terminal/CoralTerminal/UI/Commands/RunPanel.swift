import SwiftUI

/// Run a command (⇧⌘R, Figma SC1): this project's saved commands, then Everywhere's, then the ones found in the
/// project. Its keys come through the window's key monitor, like the search box: Esc, ↑ ↓, ↵ (a new tab), ⌥↵ (this
/// tab), ⌘E (edit), ⌘N (new).
struct RunPanel: View {
    let ui: WorkspaceUI
    /// The open project's folder and name; nil folder in Home.
    let project: String?
    let projectName: String
    let windowWidth: CGFloat
    let maxHeight: CGFloat
    /// The project's Terminal tabs, for Running.
    let tabs: [String]
    let pick: (Row, _ here: Bool) -> Void

    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store: SavedCommandsStore { .shared }

    enum Row: Equatable, Identifiable {
        case saved(SavedCommandRecord)
        case found(ProjectCommands.Found)

        var id: String {
            switch self {
            case .saved(let c): return "s:" + c.id
            case .found(let f): return "f:" + f.command
            }
        }
    }

    struct Sections: Equatable {
        var here: [Row] = []
        var everywhere: [Row] = []
        var found: [Row] = []
        var all: [Row] { here + everywhere + found }
    }

    @MainActor
    static func sections(project: String?, query: String, store: SavedCommandsStore = .shared) -> Sections {
        let q = query.trimmingCharacters(in: .whitespaces)
        let hit: (String...) -> Bool = { texts in q.isEmpty || texts.contains { $0.localizedCaseInsensitiveContains(q) } }
        let shown = store.shown(project: project)
        var s = Sections()
        s.here = shown.here.filter { hit($0.name, $0.command, $0.alias ?? "") }.map(Row.saved)
        s.everywhere = shown.everywhere.filter { hit($0.name, $0.command, $0.alias ?? "") }.map(Row.saved)
        if let project { s.found = store.unsaved(in: project).filter { hit($0.name, $0.command) }.map(Row.found) }
        return s
    }

    static let width: CGFloat = 640

    var body: some View {
        @Bindable var ui = ui
        let sections = Self.sections(project: project, query: ui.runQuery)
        let all = sections.all
        let selected = all.indices.contains(ui.runSelection) ? all[ui.runSelection].id : nil
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("▶").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                TextField("Run a command", text: $ui.runQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($fieldFocused)
                if project != nil {
                    Text(projectName).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.textTertiary)
                }
                Keycap("esc")
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if project != nil { section(projectName, note: "this project", sections.here, start: 0, selected: selected) }
                        section("Everywhere", note: "any folder", sections.everywhere, start: sections.here.count,
                                selected: selected)
                        section("Found in \(projectName)", note: "not saved yet", sections.found,
                                start: sections.here.count + sections.everywhere.count, selected: selected)
                        if all.isEmpty { empty }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: max(maxHeight - 80, 80))
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: selected) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : Motion.hover) { proxy.scrollTo(id, anchor: nil) }
                }
            }
            Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
            HStack(spacing: 14) {
                keyHint("↵", "New tab")
                keyHint("⌥↵", "This tab")
                keyHint("⌘E", "Edit")
                keyHint("⌘N", "New command")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(Theme.overlay(0.03))
        }
        .frame(width: min(Self.width, windowWidth - 16))
        .background {
            RoundedRectangle(cornerRadius: 12).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 22, y: 8)
        }
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .onAppear {
            store.loadIfNeeded()
            if let project { store.refreshFound(project) }
            fieldFocused = true
        }
        .onChange(of: ui.runFocusRequest) { fieldFocused = true }
        .onChange(of: ui.runQuery) { ui.runSelection = 0 }
        .onChange(of: all.count) { _, count in
            if ui.runSelection > max(count - 1, 0) { ui.runSelection = max(count - 1, 0) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Run a command")
    }

    @ViewBuilder
    private func section(_ title: String, note: String, _ rows: [Row], start: Int, selected: String?) -> some View {
        if !rows.isEmpty {
            HStack {
                Text(title).font(TypeScale.section).foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(note).font(TypeScale.small).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                line(row, index: start + i, selected: row.id == selected).id(row.id)
            }
        }
    }

    private func line(_ row: Row, index: Int, selected: Bool) -> some View {
        let (name, command, alias, isFound): (String, String, String?, Bool) = {
            switch row {
            case .saved(let c): return (c.name, c.command, c.alias, false)
            case .found(let f): return (f.name, f.command, nil, true)
            }
        }()
        let runningTab: String? = { if case .saved(let c) = row { return store.runningTab(of: c, among: tabs) }; return nil }()
        let danger = isFound ? nil : AskedCommands.danger(command)
        return HStack(spacing: 10) {
            Text(name).font(TypeScale.rowTitle).foregroundStyle(Theme.textPrimary).lineLimit(1).layoutPriority(1)
            if let alias { AliasChip(alias: alias) }
            Text(command).font(TypeScale.mono(11.5)).foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if runningTab != nil {
                Circle().fill(Theme.done).frame(width: 7, height: 7)
                Text("Running").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.doneText)
            }
            if danger != nil {
                Text("Asks first").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.needsText)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.needs.opacity(0.12), in: .rect(cornerRadius: 4))
            }
            if isFound { Text("Save").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.textSecondary) }
            if selected { Keycap("↵") }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(selected ? Theme.overlay(0.08) : .clear, in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Theme.coralHairline : .clear, lineWidth: 1))
        .contentShape(.rect)
        .onTapGesture { ui.runSelection = index; pick(row, false) }
        .onHover { if $0 { ui.runSelection = index } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([name, alias.map { "alias \($0)" }, command, runningTab != nil ? "running" : nil,
                             isFound ? "found, not saved" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Text(ui.runQuery.isEmpty ? "No saved commands yet" : "No matches for “\(ui.runQuery)”")
                .font(TypeScale.body).foregroundStyle(Theme.textSecondary)
            Text("⌘N saves one").font(TypeScale.small).foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Keycap(key)
            Text(label).font(TypeScale.small).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// "./run_bot.sh restart · ran 3 times this week · ☐ Don't ask again · Save command · Not now" (Figma SC4).
/// With Don't ask again ticked, either button also turns the offer off (`neverAgain`).
struct CommandOfferBar: View {
    let text: String
    var count: Int = 3
    let save: () -> Void
    let notNow: () -> Void
    var neverAgain: () -> Void = {}

    @State private var dontAsk = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            Text("▶").font(.system(size: 11)).foregroundStyle(Theme.coralText)
            Text(text)
                .font(TypeScale.mono(12.5))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 320, alignment: .leading)
            Text("ran \(count) times this week").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
            Button {
                withAnimation(reduceMotion ? nil : Motion.standard) { dontAsk.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Checkbox(on: dontAsk)
                    Text("Don't ask again").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Don't ask again")
            .accessibilityValue(dontAsk ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
            CTButton("Save command", style: .coral) { finish(save) }
            CTButton("Not now") { finish(notNow) }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("You ran \(text) \(count) times this week. Save it as a command?")
    }

    private func finish(_ action: () -> Void) {
        if dontAsk { neverAgain() }
        action()
    }
}
