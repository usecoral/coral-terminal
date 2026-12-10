import AppKit
import Observation
import SwiftUI

/// One tab's Commands pane on the right (Figma SC2, SC3, SC8): its project's saved commands, Everywhere's, the ones
/// found in the project, and the Save command form.
@MainActor
@Observable
final class CommandsModel {
    /// The project's folder; nil in Home (Everywhere only).
    let project: String?
    let projectName: String
    var query = ""
    var draft: Draft?

    struct Draft: Equatable {
        var editing: String?
        var name = ""
        var alias = ""
        var command = ""
        var everywhere = false
        var runsHere = false
        var problem: String?
    }

    init(project: String?, projectName: String, draft: Draft? = nil) {
        self.project = project
        self.projectName = projectName
        self.draft = draft
    }

    func startNew(command: String = "", name: String? = nil) {
        draft = Draft(name: name ?? (command.isEmpty ? "" : SavedCommands.suggestedName(for: command)),
                      command: command, everywhere: project == nil)
    }

    func startEdit(_ c: SavedCommandRecord) {
        draft = Draft(editing: c.id, name: c.name, alias: c.alias ?? "", command: c.command,
                      everywhere: c.project == nil, runsHere: c.runsHere)
    }

    /// Saves the draft; on a problem, keeps the form open with it said under the field.
    func save(store: SavedCommandsStore) -> Bool {
        guard let d = draft else { return false }
        let existing = d.editing.flatMap { id in store.all.first { $0.id == id } }
        let now = Date()
        let record = SavedCommandRecord(
            id: d.editing ?? UUID().uuidString, name: d.name, command: d.command,
            alias: d.alias.trimmingCharacters(in: .whitespaces).isEmpty ? nil : d.alias.trimmingCharacters(in: .whitespaces),
            project: d.everywhere ? nil : project, projectName: d.everywhere ? nil : projectName,
            runsHere: d.runsHere, uses: existing?.uses ?? 0, created: existing?.created ?? now, updated: now,
            lastUsed: existing?.lastUsed)
        do {
            try store.save(record)
            draft = nil
            return true
        } catch let error as SavedCommandError {
            draft?.problem = error.words
        } catch {
            draft?.problem = "Couldn't save: \(error.localizedDescription)"
        }
        return false
    }

    /// The alias as typed is fine to save (live, before Save): nil, or what's wrong in words.
    func aliasProblem(store: SavedCommandsStore) -> String? {
        guard let d = draft else { return nil }
        let alias = d.alias.trimmingCharacters(in: .whitespaces)
        guard !alias.isEmpty else { return nil }
        guard CommandAliases.isValidName(alias) else { return SavedCommandError.badAlias.words }
        let place = d.everywhere ? nil : project
        if store.all.contains(where: { $0.id != d.editing && $0.alias == alias && $0.project == place }) {
            return SavedCommandError.aliasInUse(alias).words
        }
        if store.isTaken(alias, by: d.editing ?? "") { return SavedCommandError.aliasTaken(alias).words }
        return nil
    }

    func matches(_ text: String...) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || text.contains { $0.localizedCaseInsensitiveContains(q) }
    }
}

/// What the pane asks of its window.
struct CommandsPaneActions {
    /// Runs it: in a new tab, or (`here`) in this one.
    var run: (SavedCommandRecord, _ here: Bool) -> Void
    /// Sends Ctrl-C to the tab that runs it.
    var stop: (String) -> Void
    /// Shows that tab.
    var show: (String) -> Void
    var close: () -> Void
    var toast: (String) -> Void
    /// The project's Terminal tabs, where a command may be running.
    var tabs: () -> [String]
    /// Lines run lately in this project, newest first (From history).
    var recent: () -> [String]

    /// Does nothing (before the window set the real ones).
    @MainActor static var inert: CommandsPaneActions { CommandsPaneActions(run: { _, _ in }, stop: { _ in }, show: { _ in }, close: {}, toast: { _ in },
                                           tabs: { [] }, recent: { [] }) }
}

struct CommandsPane: View {
    let model: CommandsModel
    let actions: CommandsPaneActions
    private var store: SavedCommandsStore { .shared }

    /// Lines run lately in the project, read once when the pane opens (not on every redraw).
    @State private var recent: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            head
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            Group {
                if model.draft != nil {
                    CommandForm(model: model, store: store)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12)))
                } else {
                    SavedCommandRows(model: model, store: store, actions: actions)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            foot
        }
        .animation(Motion.standard, value: model.draft == nil)
        .background(Theme.canvas)
        .onAppear {
            store.loadIfNeeded()
            if let project = model.project { store.refreshFound(project) }
            if model.project != nil { recent = actions.recent() }
        }
        .onChange(of: store.all) { if model.project != nil { recent = actions.recent() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Commands, \(model.projectName)")
    }

    private var head: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.opacity)
                Text(subtitle)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            GlyphButton(glyph: "×", help: "Close", action: actions.close)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
    }

    private var title: String {
        guard let draft = model.draft else { return "Commands" }
        return draft.editing == nil ? "Save command" : "Edit command"
    }

    private var subtitle: String {
        if model.draft != nil { return "\(model.projectName) · not saved" }
        let shown = store.shown(project: model.project)
        var parts: [String] = []
        if model.project != nil { parts += [model.projectName, "\(shown.here.count) here"] }
        parts.append("\(shown.everywhere.count) everywhere")
        return parts.joined(separator: " · ")
    }

    private var foot: some View {
        HStack(spacing: 8) {
            if let draft = model.draft {
                CTButton("Save", key: "⌘S", style: .coral) { save() }
                    .keyboardShortcut("s", modifiers: .command)
                CTButton("Cancel") { model.draft = nil }
                if let id = draft.editing {
                    CTButton("Delete", style: .destructive) {
                        store.delete(id)
                        model.draft = nil
                        actions.toast("Deleted \(draft.name)")
                    }
                }
                Spacer(minLength: 8)
            } else {
                CTButton("+ New command", style: .coral) { model.startNew() }
                historyMenu
                Spacer(minLength: 8)
                Text("⇧⌘R runs any")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var historyMenu: some View {
        if !recent.isEmpty {
            Menu {
                ForEach(recent, id: \.self) { line in
                    Button(line) { model.startNew(command: line) }
                }
            } label: {
                Text("From history")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Save a line you ran in \(model.projectName) lately")
        }
    }

    private func save() {
        let name = model.draft?.name ?? ""
        if model.save(store: store) { actions.toast("Saved \(name)") }
    }
}

// MARK: The list (SC2)

private struct SavedCommandRows: View {
    let model: CommandsModel
    let store: SavedCommandsStore
    let actions: CommandsPaneActions

    @State private var hovered: String?
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = store.shown(project: model.project)
        let here = shown.here.filter { model.matches($0.name, $0.command, $0.alias ?? "") }
        let everywhere = shown.everywhere.filter { model.matches($0.name, $0.command, $0.alias ?? "") }
        let found = model.project.map { store.unsaved(in: $0) }?.filter { model.matches($0.name, $0.command) } ?? []
        let tabs = actions.tabs()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                search.padding(.bottom, 8)
                if model.project != nil {
                    header(model.projectName, count: here.count, note: "this project")
                    if here.isEmpty { emptyLine(model.query.isEmpty ? "Nothing saved for \(model.projectName) yet" : "No matches") }
                    ForEach(here) { row($0, tabs: tabs) }
                }
                header("Everywhere", count: everywhere.count, note: "any folder")
                if everywhere.isEmpty { emptyLine(model.query.isEmpty ? "Commands kept here show in every project" : "No matches") }
                ForEach(everywhere) { row($0, tabs: tabs) }
                if !found.isEmpty {
                    header("Found in \(model.projectName)", count: nil, note: "not saved yet")
                    ForEach(found, id: \.command) { foundRow($0) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .animation(reduceMotion ? nil : Motion.standard, value: store.all)
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Icon(.search, size: 13).foregroundStyle(Theme.textTertiary)
            TextField("Find a command", text: Binding(get: { model.query }, set: { model.query = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($searching)
                .onExitCommand { model.query = ""; searching = false }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
    }

    private func header(_ title: String, count: Int?, note: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(TypeScale.section).foregroundStyle(Theme.textSecondary)
            if let count, count > 0 {
                Text("\(count)").font(TypeScale.section).foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            Text(note).font(TypeScale.small).foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 2)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(TypeScale.small)
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }

    private func row(_ c: SavedCommandRecord, tabs: [String]) -> some View {
        let runningTab = store.runningTab(of: c, among: tabs)
        let over = hovered == c.id
        let danger = AskedCommands.danger(c.command)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(c.name)
                        .font(TypeScale.rowTitle)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if let alias = c.alias { AliasChip(alias: alias) }
                }
                Text(c.command)
                    .font(TypeScale.mono(11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if let runningTab {
                Circle().fill(Theme.done).frame(width: 7, height: 7)
                Text("Running").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.doneText)
                CTButton("Stop") { actions.stop(runningTab) }
            } else {
                if danger != nil {
                    Text("Asks first")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.needsText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.needs.opacity(0.12), in: .rect(cornerRadius: 4))
                        .help(danger ?? "")
                }
                if over {
                    Button("Edit") { model.startEdit(c) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .transition(.opacity)
                }
                CTButton("Run", style: over ? .coral : .standard) { actions.run(c, false) }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(runningTab != nil ? Theme.done.opacity(0.08) : over ? Theme.overlay(0.04) : .clear,
                    in: .rect(cornerRadius: 7))
        .contentShape(.rect)
        .onHover { inside in withAnimation(Motion.hover) { hovered = inside ? c.id : (hovered == c.id ? nil : hovered) } }
        .onTapGesture(count: 2) { if let runningTab { actions.show(runningTab) } else { actions.run(c, false) } }
        .contextMenu {
            Button("Run in a New Tab") { actions.run(c, false) }
            Button("Run in This Tab") { actions.run(c, true) }
            if let runningTab { Button("Show Its Tab") { actions.show(runningTab) } }
            Divider()
            Button("Edit…") { model.startEdit(c) }
            Button("Copy Command") { Clipboard.copy(c.command); actions.toast("Copied") }
            if let alias = c.alias {
                Button("Copy as Alias Line") {
                    Clipboard.copy("alias \(alias)=\(ShellSecrets.shQuoted(c.command))")
                    actions.toast("Copied the alias line for other terminals")
                }
            }
            Divider()
            Button("Delete") { store.delete(c.id); actions.toast("Deleted \(c.name)") }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(c, running: runningTab != nil, danger: danger))
        .accessibilityAction(named: "Run") { actions.run(c, false) }
        .accessibilityAction(named: "Run in this tab") { actions.run(c, true) }
        .accessibilityAction(named: "Edit") { model.startEdit(c) }
    }

    private func accessibilityText(_ c: SavedCommandRecord, running: Bool, danger: String?) -> String {
        var parts = [c.name]
        if let alias = c.alias { parts.append("alias \(alias)") }
        parts.append(c.command)
        if running { parts.append("running") }
        if danger != nil { parts.append("asks first") }
        return parts.joined(separator: ", ")
    }

    private func foundRow(_ f: ProjectCommands.Found) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(TypeScale.rowTitle).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(f.command).font(TypeScale.mono(11.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            CTButton("Save") { model.startNew(command: f.command, name: f.name) }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(f.name), \(f.command), found, not saved")
        .accessibilityAction(named: "Save") { model.startNew(command: f.command, name: f.name) }
    }
}

struct AliasChip: View {
    let alias: String

    var body: some View {
        Text(alias)
            .font(TypeScale.mono(11))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
            .help("Type \(alias) at the prompt")
    }
}

// MARK: Save command (SC3, SC8)

private struct CommandForm: View {
    let model: CommandsModel
    let store: SavedCommandsStore

    @FocusState private var focus: Field?

    enum Field: Hashable { case name, alias, command }

    var body: some View {
        let draft = model.draft ?? .init()
        let aliasProblem = model.aliasProblem(store: store)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                field("Name") {
                    input(text: bind(\.name), placeholder: "Run bot", mono: false).focused($focus, equals: .name)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        label("Alias")
                        Text("optional").font(TypeScale.small).foregroundStyle(Theme.textTertiary)
                    }
                    input(text: bind(\.alias), placeholder: "bot", mono: true, warn: aliasProblem != nil)
                        .frame(width: 200)
                        .focused($focus, equals: .alias)
                    let alias = draft.alias.trimmingCharacters(in: .whitespaces)
                    if let aliasProblem {
                        hint(aliasProblem, ok: false)
                    } else if !alias.isEmpty {
                        hint(draft.everywhere || model.project == nil ? "Type \(alias) in any Coral tab"
                             : "Type \(alias) in any \(model.projectName) tab", ok: true)
                    }
                }
                field("Command") {
                    TextEditor(text: bind(\.command))
                        .font(TypeScale.mono(12.5))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 54, maxHeight: 120)
                        .padding(6)
                        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
                        .focused($focus, equals: .command)
                        .accessibilityLabel("Command")
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("Keep in")
                    Choice(options: model.project == nil ? ["Everywhere"] : [model.projectName, "Everywhere"],
                           selected: draft.everywhere || model.project == nil ? (model.project == nil ? 0 : 1) : 0) { i in
                        model.draft?.everywhere = model.project == nil || i == 1
                    }
                    hint(draft.everywhere || model.project == nil ? "Shows in every project · runs in the folder you're in"
                         : "Shows in \(model.projectName) only · runs in \(Self.short(model.project ?? ""))", ok: true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    label("Runs in")
                    Choice(options: ["A new tab", "This tab"], selected: draft.runsHere ? 1 : 0) { i in
                        model.draft?.runsHere = i == 1
                    }
                }
                if let problem = draft.problem {
                    Text(problem)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.needsText)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .animation(Motion.standard, value: draft.problem)
            .animation(Motion.hover, value: aliasProblem)
        }
        .onExitCommand { model.draft = nil }
        .onAppear {
            DispatchQueue.main.async { focus = draft.name.isEmpty ? .name : (draft.command.isEmpty ? .command : .alias) }
        }
    }

    static func short(_ path: String) -> String { Project.shownPath(path) }

    private func bind(_ key: WritableKeyPath<CommandsModel.Draft, String>) -> Binding<String> {
        Binding(get: { model.draft?[keyPath: key] ?? "" },
                set: { model.draft?[keyPath: key] = $0; model.draft?.problem = nil })
    }

    private func label(_ text: String) -> some View {
        Text(text).font(TypeScale.small).foregroundStyle(Theme.textSecondary)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            label(title)
            content()
        }
    }

    private func input(text: Binding<String>, placeholder: String, mono: Bool, warn: Bool = false) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(mono ? TypeScale.mono(12.5) : .system(size: 12.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(warn ? Theme.needs.opacity(0.7) : Theme.hairline(0.07), lineWidth: 1))
    }

    private func hint(_ text: String, ok: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(ok ? "✓" : "!").font(.system(size: 11, weight: .bold))
                .foregroundStyle(ok ? Theme.doneText : Theme.needsText)
            Text(text).font(TypeScale.small).foregroundStyle(ok ? Theme.textSecondary : Theme.needsText)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Two or three choices side by side, one picked.
private struct Choice: View {
    let options: [String]
    let selected: Int
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, title in
                Button { withAnimation(Motion.hover) { pick(i) } } label: {
                    Text(title)
                        .font(.system(size: 12.5, weight: i == selected ? .medium : .regular))
                        .foregroundStyle(i == selected ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(i == selected ? Theme.overlay(0.12) : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(i == selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
    }
}
