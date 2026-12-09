import AppKit
import Observation
import SwiftUI

/// A project's environment variables on the right (Figma EV1 to EV9, 1770:8140): every .env file's keys, the keys the
/// code reads that nothing sets (Needed), and Add variable. Values never reach the agent: Tell names keys only.
@MainActor
@Observable
final class EnvModel {
    /// The project's folder, links resolved.
    let root: String
    let projectName: String
    private(set) var scan: EnvScan?
    private(set) var git: [String: EnvGitState] = [:]
    /// Values shown on purpose, by "path|key"; `showAll` shows every one.
    private(set) var shown: Set<String> = []
    private(set) var showAll = false
    var query = ""
    /// Needed keys the person said aren't needed here, kept per project.
    private(set) var notNeeded: Set<String>
    var showHidden = false
    var add: AddDraft?
    /// After a save: what Tell sends the agent, key names only.
    private(set) var note: String?

    struct AddDraft: Equatable {
        struct Row: Equatable, Identifiable {
            let id = UUID()
            var key = ""
            var value = ""
            var revealed = false
        }
        var app: String
        var rows: [Row]
        var target: String
        /// The .gitignore card shows (EV3): the state it warns of.
        var warning: EnvGitState?
        var saving = false
    }

    init(root: String, projectName: String) {
        self.root = root
        self.projectName = projectName
        notNeeded = Set(UserDefaults.standard.stringArray(forKey: Self.notNeededKey(root)) ?? [])
    }

    private static func notNeededKey(_ root: String) -> String { "env.notNeeded." + root }
    private static func targetKey(_ root: String, app: String) -> String { "env.target." + root + "|" + app }

    // MARK: Reading

    /// When the last full scan ran, and the .env files' dates then.
    @ObservationIgnored private var scannedAt = Date.distantPast
    @ObservationIgnored private var stamp: [String: Date] = [:]

    /// A full scan only when a .env file or its folder changed, or every minute (code that reads a new key).
    func refreshIfChanged() async {
        guard let scan else { return await refresh() }
        let now = await Task.detached(priority: .utility) { EnvVars.stamp(scan) }.value
        if now != stamp || Date().timeIntervalSince(scannedAt) > 60 { await refresh() }
    }

    func refresh() async {
        let root = root
        let next = await Task.detached(priority: .utility) { EnvVars.scan(root) }.value
        scannedAt = Date()
        stamp = await Task.detached(priority: .utility) { EnvVars.stamp(next) }.value
        guard next != scan else { return }
        withAnimation(scan == nil ? nil : Motion.standard) { scan = next }
        if add != nil { updateTargets() }
        await readGit(next.ownFiles.map(\.path))
    }

    private func readGit(_ paths: [String]) async {
        for path in paths.prefix(40) where git[path] == nil {
            git[path] = await EnvWrites.gitState(path)
        }
    }

    var files: [EnvFile] {
        guard let scan else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return scan.ownFiles.compactMap { file in
            guard !q.isEmpty else { return file }
            var kept = file
            kept.entries = file.entries.filter { $0.key.lowercased().contains(q) }
            return kept.entries.isEmpty && !file.shown.lowercased().contains(q) ? nil : kept
        }
    }

    var needed: [EnvNeed] {
        guard let scan else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return scan.needed.filter { (showHidden || !notNeeded.contains($0.key)) && (q.isEmpty || $0.key.lowercased().contains(q)) }
    }

    var hiddenCount: Int { scan?.needed.filter { notNeeded.contains($0.key) }.count ?? 0 }

    var anySecret: Bool { scan?.ownFiles.contains { $0.entries.contains { FileEdits.isSecretKey($0.key) } } ?? false }

    func isShown(_ file: EnvFile, _ entry: EnvEntry) -> Bool {
        showAll || !FileEdits.isSecretKey(entry.key) || shown.contains(file.path + "|" + entry.key)
    }

    func toggleShown(_ file: EnvFile, _ entry: EnvEntry) {
        let id = file.path + "|" + entry.key
        if shown.contains(id) { shown.remove(id) } else { shown.insert(id) }
    }

    func toggleShowAll() {
        showAll.toggle()
        shown = []
    }

    func setNotNeeded(_ key: String, _ hidden: Bool) {
        if hidden { notNeeded.insert(key) } else { notNeeded.remove(key) }
        UserDefaults.standard.set(notNeeded.sorted(), forKey: Self.notNeededKey(root))
    }

    func app(_ folder: String) -> EnvApp? { scan?.apps.first { $0.folder == folder } }

    /// "dashboard/" or the project's name for the root app.
    func appName(_ folder: String) -> String {
        guard let app = app(folder), !app.shown.isEmpty else { return projectName }
        return String(app.shown.dropLast())
    }

    // MARK: Adding (EV2, EV3, EV8)

    /// Worked out when Add starts and after a scan, not on every render (it asks the disk which files exist).
    private(set) var targets: [EnvTarget] = []

    private func updateTargets() {
        guard let scan, let add, let app = app(add.app) else { return targets = [] }
        targets = EnvVars.targets(for: app, in: scan)
    }

    var target: EnvTarget? { targets.first { $0.path == add?.target } }

    /// Add variable: for `need`'s app with its key filled in, or the project's own app; `pairs` from a pasted .env.
    func startAdd(need: EnvNeed? = nil, pairs: [(key: String, value: String)]? = nil) {
        guard let scan else { return }
        let app = need?.app ?? scan.root
        var rows = (pairs ?? []).map { AddDraft.Row(key: $0.key, value: $0.value) }
        if let need { rows = [AddDraft.Row(key: need.key)] }
        if rows.isEmpty { rows = [AddDraft.Row()] }
        let all = self.app(app).map { EnvVars.targets(for: $0, in: scan) } ?? []
        let remembered = UserDefaults.standard.string(forKey: Self.targetKey(root, app: app))
        let pick = all.first { $0.path == remembered && $0.read } ?? EnvVars.defaultTarget(all)
        withAnimation(Motion.standard) {
            note = nil
            add = AddDraft(app: app, rows: rows, target: pick?.path ?? (app as NSString).appendingPathComponent(".env"))
        }
        targets = all
        Task { await readGit(all.map(\.path)) }
    }

    func pick(_ target: EnvTarget) {
        guard var draft = add else { return }
        draft.target = target.path
        draft.warning = nil
        add = draft
        UserDefaults.standard.set(target.path, forKey: Self.targetKey(root, app: draft.app))
        Task { await readGit([target.path]) }
    }

    func cancelAdd() {
        withAnimation(Motion.standard) { add = nil }
    }

    /// The rows that will be written: a key name, the last of a repeated key winning.
    var pairs: [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        for row in add?.rows ?? [] {
            let key = row.key.trimmingCharacters(in: .whitespaces)
            guard EnvVars.isKeyName(key) else { continue }
            out.removeAll { $0.key == key }
            out.append((key, row.value))
        }
        return out
    }

    var badKey: String? {
        add?.rows.map { $0.key.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !EnvVars.isKeyName($0) }
    }

    /// A whole .env pasted into a Key field: one row a line.
    func pasted(_ text: String, into id: UUID) -> Bool {
        guard text.contains("\n") || text.contains("="), let found = EnvVars.pasted(text), var draft = add,
              let at = draft.rows.firstIndex(where: { $0.id == id }) else { return false }
        let rows = found.map { AddDraft.Row(key: $0.key, value: $0.value) }
        draft.rows.replaceSubrange(at...at, with: rows)
        withAnimation(Motion.standard) { add = draft }
        return true
    }

    /// Save: the .gitignore card first when git would commit the file (EV3); `force` after the person chose.
    /// Nil when saved or waiting on the card; else what to tell the person.
    func save(force: Bool = false) async -> String? {
        guard let draft = add, !draft.saving else { return nil }
        if let bad = badKey { return "\(bad) can't be a key: letters, digits and _ only" }
        let pairs = pairs
        guard !pairs.isEmpty else { return "Type a key first" }
        let path = draft.target
        // Saving from here on: a second Save waits, and Cancel meanwhile wins (checked after each wait).
        add?.saving = true
        if !force {
            let state = await EnvWrites.gitState(path)
            git[path] = state
            guard add != nil, add?.target == path else { return nil }
            if state == .notIgnored || state == .tracked {
                withAnimation(Motion.standard) {
                    add?.warning = state
                    add?.saving = false
                }
                return nil
            }
        }
        let root = root
        let result = await Task.detached(priority: .userInitiated) { EnvWrites.save(pairs, to: path, root: root) }.value
        add?.saving = false
        switch result {
        case .failed(let words):
            return words
        case .saved(let added, let changed):
            let keys = added + changed
            let shown = EnvVars.relative(path, to: scan?.root ?? root)
            withAnimation(Motion.standard) {
                add = nil
                note = keys.isEmpty ? nil : "I set \(Self.list(keys)) in \(shown)."
            }
            git[path] = nil
            await refresh()
            await readGit([path])
            return keys.isEmpty ? "Nothing changed in \(shown)" : nil
        }
    }

    /// Add to .gitignore and save.
    func ignoreAndSave() async -> String? {
        guard let path = add?.target else { return nil }
        if let problem = await EnvWrites.ignore(path, root: root) { return problem }
        git[path] = .ignored
        return await save(force: true)
    }

    func clearNote() { note = nil }

    nonisolated static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    /// "Next.js loads it · in .gitignore": the target's reason and what git would do with it.
    func reason(_ target: EnvTarget) -> (text: String, warn: String?) {
        switch git[target.path] {
        case .ignored?: (target.reason + " · gitignored", nil)
        case .notIgnored?: (target.reason, "not gitignored")
        case .tracked?: (target.reason, "committed to git")
        default: (target.reason, nil)
        }
    }
}

/// The pane: the list (EV1) or Add variable (EV2), the .gitignore card (EV3), and Tell after a save.
struct EnvPane: View {
    let model: EnvModel
    let onClose: () -> Void
    let toast: (String) -> Void
    /// Types a line into the tab's agent; nil where there is no agent.
    var tell: ((String) -> Void)?
    /// Opens a .env in the file pane's editor at a line.
    let edit: (String, Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            head
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            Group {
                if model.add != nil {
                    EnvAddForm(model: model, toast: toast)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12)))
                } else {
                    EnvList(model: model, toast: toast, edit: edit)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let note = model.note, let tell {
                EnvTellCard(note: note) {
                    tell(note)
                    withAnimation(Motion.standard) { model.clearNote() }
                } dismiss: {
                    withAnimation(Motion.standard) { model.clearNote() }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
            }
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            foot
        }
        .animation(Motion.standard, value: model.add == nil)
        .animation(Motion.standard, value: model.note)
        .background(Theme.canvas)
        .task(id: model.root) {
            await model.refresh()
            // The files change under the pane (the agent writes one, the person edits one): read again now and then.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { break }
                if model.add == nil { await model.refreshIfChanged() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Environment variables, \(model.projectName)")
    }

    private var head: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.add == nil ? "Environment" : "Add variable")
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
            GlyphButton(glyph: "×", help: "Close", action: onClose)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
    }

    private var subtitle: String {
        if model.add != nil { return "\(model.projectName) · not saved" }
        guard let scan = model.scan else { return model.projectName }
        let files = scan.ownFiles.count, keys = scan.keyCount, needed = model.needed.count
        var parts = [model.projectName, files == 1 ? "1 file" : "\(files) files", keys == 1 ? "1 key" : "\(keys) keys"]
        if needed > 0 { parts.append("\(needed) needed") }
        return parts.joined(separator: " · ")
    }

    private var foot: some View {
        HStack(spacing: 8) {
            if model.add != nil {
                let ready = !model.pairs.isEmpty && model.add?.saving == false && model.add?.warning == nil
                CTButton("Save", key: "⌘S", style: ready ? .coral : .standard) { save() }
                    .disabled(!ready)
                    .opacity(ready ? 1 : 0.5)
                    .keyboardShortcut("s", modifiers: .command)
                CTButton("Cancel") { model.cancelAdd() }
                Spacer(minLength: 8)
                let n = model.pairs.count
                Text(n == 1 ? "1 key" : "\(n) keys")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText())
            } else {
                CTButton("+ Add variable", style: .coral) { model.startAdd() }
                    .disabled(model.scan == nil)
                CTButton("Paste .env") { paste() }
                    .disabled(model.scan == nil)
                    .help("Add every KEY=value line on the clipboard")
                Spacer(minLength: 8)
                if model.anySecret {
                    Button(model.showAll ? "Hide values" : "Show values") {
                        withAnimation(Motion.standard) { model.toggleShowAll() }
                    }
                    .buttonStyle(.plain)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textSecondary)
                    .help("Values of keys that look secret show as dots")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func save() {
        Task { if let problem = await model.save() { toast(problem) } }
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string), let pairs = EnvVars.pasted(text) else {
            toast("No KEY=value lines on the clipboard")
            return
        }
        model.startAdd(pairs: pairs)
    }
}

// MARK: The list (EV1)

private struct EnvList: View {
    let model: EnvModel
    let toast: (String) -> Void
    let edit: (String, Int) -> Void

    @State private var hovered: String?
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                search
                    .padding(.bottom, 8)
                if model.scan == nil {
                    Text("Reading the project…")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 20)
                } else {
                    needed
                    ForEach(model.files) { file in group(file) }
                    if model.files.isEmpty && model.needed.isEmpty {
                        empty
                    }
                    if model.scan?.partial == true {
                        Text("A big project: Coral read part of the code, so Needed may miss some keys.")
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.top, 10)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .animation(reduceMotion ? nil : Motion.standard, value: model.needed)
            .animation(reduceMotion ? nil : Motion.standard, value: model.files)
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Icon(.search, size: 13).foregroundStyle(Theme.textTertiary)
            TextField("Find a key", text: Binding(get: { model.query }, set: { model.query = $0 }))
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

    @ViewBuilder private var needed: some View {
        let list = model.needed
        if !list.isEmpty || model.hiddenCount > 0 {
            HStack(spacing: 6) {
                Text("Needed")
                    .font(TypeScale.section)
                    .foregroundStyle(Theme.needsText)
                if !list.isEmpty {
                    Text("\(list.count)")
                        .font(TypeScale.section)
                        .foregroundStyle(Theme.needsText.opacity(0.7))
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 8)
                Text("the code uses them, nothing sets them")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(list) { need in neededRow(need) }
            if model.hiddenCount > 0 {
                Button(model.showHidden ? "Hide the ones not needed" : "Show \(model.hiddenCount) marked not needed") {
                    withAnimation(Motion.standard) { model.showHidden.toggle() }
                }
                .buttonStyle(.plain)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 2)
            }
            Spacer().frame(height: 10)
        }
    }

    private func neededRow(_ need: EnvNeed) -> some View {
        let hidden = model.notNeeded.contains(need.key)
        let app = model.appName(need.app)
        let seen = (model.scan?.apps.count ?? 1) > 1 ? "\(need.seenIn) · \(app)" : need.seenIn
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(need.key)
                    .font(TypeScale.mono(12.5))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                Text(seen)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            CTButton("Add") { model.startAdd(need: need) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(Theme.needs.opacity(hidden ? 0.03 : 0.08), in: .rect(cornerRadius: 7))
        .opacity(hidden ? 0.6 : 1)
        .contextMenu {
            Button(hidden ? "Needed after all" : "Not needed") {
                withAnimation(Motion.standard) { model.setNotNeeded(need.key, !hidden) }
            }
            Button("Copy key") { Clipboard.copy(need.key); toast("Copied \(need.key)") }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(need.key), needed, read in \(need.seenIn)")
        .accessibilityAction(named: "Add") { model.startAdd(need: need) }
        .accessibilityAction(named: hidden ? "Needed after all" : "Not needed") { model.setNotNeeded(need.key, !hidden) }
    }

    private func group(_ file: EnvFile) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(file.shown)
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(meta(file))
                    .font(TypeScale.small)
                    .foregroundStyle(model.git[file.path] == .notIgnored || model.git[file.path] == .tracked
                                     ? Theme.needsText : Theme.textTertiary)
            }
            .padding(.horizontal, 2)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if file.entries.isEmpty {
                Text("No keys yet")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            ForEach(file.entries, id: \.self) { entry in row(file, entry) }
        }
        .transition(.opacity)
    }

    private func meta(_ file: EnvFile) -> String {
        let n = file.entries.count
        let keys = n == 1 ? "1 key" : "\(n) keys"
        switch model.git[file.path] {
        case .ignored?: return "gitignored · \(keys)"
        case .notIgnored?: return "not gitignored · \(keys)"
        case .tracked?: return "committed · \(keys)"
        default: return keys
        }
    }

    private func row(_ file: EnvFile, _ entry: EnvEntry) -> some View {
        let id = file.path + "|" + entry.key
        let over = hovered == id
        let secret = FileEdits.isSecretKey(entry.key)
        let visible = model.isShown(file, entry)
        return HStack(spacing: 8) {
            Text(entry.key)
                .font(TypeScale.mono(12.5))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 170, alignment: .leading)
            Group {
                if entry.value.isEmpty {
                    Text("empty").italic().foregroundStyle(Theme.textTertiary)
                } else if visible {
                    Text(entry.value).foregroundStyle(Theme.needsText).textSelection(.enabled)
                } else {
                    Text(String(repeating: "•", count: 12)).foregroundStyle(Theme.textTertiary)
                }
            }
            .font(TypeScale.mono(12.5))
            .lineLimit(1)
            .truncationMode(.tail)
            .contentTransition(.opacity)
            Spacer(minLength: 8)
            if over {
                HStack(spacing: 10) {
                    if secret && !model.showAll && !entry.value.isEmpty {
                        rowButton(visible ? "Hide" : "Show") { withAnimation(Motion.hover) { model.toggleShown(file, entry) } }
                    }
                    rowButton("Edit") { edit(file.path, entry.line) }
                    Menu {
                        Button("Copy key") { Clipboard.copy(entry.key); toast("Copied \(entry.key)") }
                        Button("Copy value") { Clipboard.copy(entry.value); toast("Copied the value of \(entry.key)") }
                    } label: {
                        Text("⋯").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textSecondary)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(over ? Theme.overlay(0.05) : .clear, in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onHover { inside in withAnimation(Motion.hover) { hovered = inside ? id : (hovered == id ? nil : hovered) } }
        .onTapGesture(count: 2) { edit(file.path, entry.line) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.key), in \(file.shown), \(entry.value.isEmpty ? "empty" : visible ? entry.value : "hidden")")
        .accessibilityAction(named: "Edit") { edit(file.path, entry.line) }
        .accessibilityAction(named: visible ? "Hide value" : "Show value") { model.toggleShown(file, entry) }
        .accessibilityAction(named: "Copy key") { Clipboard.copy(entry.key) }
    }

    private func rowButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No .env files yet")
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textStrong)
            Text("Add variable makes one, in the file this project reads.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, 16)
    }
}

// MARK: Add variable (EV2, EV3, EV8)

private struct EnvAddForm: View {
    let model: EnvModel
    let toast: (String) -> Void

    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Field: Hashable {
        case key(UUID)
        case value(UUID)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    label("Key").frame(width: 200, alignment: .leading)
                    label("Value")
                }
                ForEach(model.add?.rows ?? []) { row in entry(row) }
                Button { addRow() } label: {
                    Text("+ Another")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Theme.hairline(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Text("Or paste a whole .env into Key.")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                if let bad = model.badKey {
                    Text("\(bad) can't be a key: letters, digits and _ only.")
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.needsText)
                        .transition(.opacity)
                }
                Spacer().frame(height: 8)
                label("Goes in")
                picker
                status
                if let warning = model.add?.warning, let target = model.target {
                    warningCard(warning, target)
                        .padding(.top, 4)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .animation(reduceMotion ? nil : Motion.standard, value: model.add?.rows.count)
            .animation(Motion.standard, value: model.add?.warning)
            .animation(Motion.standard, value: model.badKey)
        }
        .onExitCommand { model.cancelAdd() }
        .onAppear {
            // The first empty field takes the keys: a Needed key's value, or a new key.
            guard let rows = model.add?.rows, let first = rows.first else { return }
            DispatchQueue.main.async { focus = first.key.isEmpty ? .key(first.id) : .value(first.id) }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.textTertiary)
    }

    private func binding(_ id: UUID, _ keyPath: WritableKeyPath<EnvModel.AddDraft.Row, String>) -> Binding<String> {
        Binding(
            get: { model.add?.rows.first { $0.id == id }?[keyPath: keyPath] ?? "" },
            set: { text in
                guard let at = model.add?.rows.firstIndex(where: { $0.id == id }),
                      model.add?.rows[at][keyPath: keyPath] != text else { return }
                // A whole .env pasted into Key: one row a line.
                let before = model.add?.rows[at][keyPath: keyPath] ?? ""
                if keyPath == \.key, text.contains("\n") || (text.contains("=") && text.count - before.count > 1),
                   model.pasted(text, into: id) { return }
                model.add?.rows[at][keyPath: keyPath] = text
                if model.add?.warning != nil { model.add?.warning = nil }
            })
    }

    private func entry(_ row: EnvModel.AddDraft.Row) -> some View {
        HStack(spacing: 8) {
            TextField("KEY", text: binding(row.id, \.key))
                .textFieldStyle(.plain)
                .font(TypeScale.mono(12.5))
                .autocorrectionDisabled()
                .focused($focus, equals: .key(row.id))
                .onSubmit { focus = .value(row.id) }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(width: 200)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
                    focus == .key(row.id) ? Theme.coral.opacity(0.6) : Theme.hairline(0.07), lineWidth: focus == .key(row.id) ? 1.5 : 1))
                .accessibilityLabel("Key")
            HStack(spacing: 6) {
                Group {
                    if row.revealed {
                        TextField("Value", text: binding(row.id, \.value))
                    } else {
                        SecureField("Value", text: binding(row.id, \.value))
                    }
                }
                .textFieldStyle(.plain)
                .font(TypeScale.mono(12.5))
                .focused($focus, equals: .value(row.id))
                .onSubmit { save() }
                .accessibilityLabel("Value of \(row.key.isEmpty ? "the key" : row.key)")
                Button(row.revealed ? "Hide" : "Show") { reveal(row.id) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
                focus == .value(row.id) ? Theme.coral.opacity(0.6) : Theme.hairline(0.07), lineWidth: focus == .value(row.id) ? 1.5 : 1))
            if (model.add?.rows.count ?? 0) > 1 {
                GlyphButton(glyph: "×", help: "Remove this key") { remove(row.id) }
            }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
    }

    private var picker: some View {
        let targets = model.targets
        let current = model.target
        return Menu {
            if let add = model.add {
                let app = model.app(add.app)
                Section(app?.loader.map { "\(model.appName(add.app)) is a \($0) app" }
                        ?? "Coral couldn't tell what loads \(model.appName(add.app))'s files") {
                    ForEach(targets) { target in
                        // A toggle, so the menu draws its own checkmark by the file in use.
                        let reason = model.reason(target)
                        let picked = target.path == current?.path
                        Toggle("\(target.shown)    \(reason.text)\(reason.warn.map { " · " + $0 } ?? "")\(picked || target.exists ? "" : " · new")",
                               isOn: Binding(get: { picked }, set: { _ in withAnimation(Motion.standard) { model.pick(target) } }))
                        .disabled(!target.read)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(current?.shown ?? "Pick a file")
                    .font(TypeScale.mono(12.5))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                Icon(.unfoldMore, size: 12)
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Goes in \(current?.shown ?? "no file")")
    }

    /// "✓ Next.js loads it · in .gitignore · only you can read it" under the picker.
    @ViewBuilder private var status: some View {
        if let target = model.target {
            let state = model.git[target.path]
            let warn = state == .notIgnored || state == .tracked
            HStack(spacing: 6) {
                Text(warn ? "!" : "✓")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(warn ? Theme.needsText : Theme.doneText)
                Text(statusWords(target, state))
                    .font(TypeScale.small)
                    .foregroundStyle(warn ? Theme.needsText : Theme.textTertiary)
                    .lineLimit(2)
            }
            .padding(.leading, 2)
            .contentTransition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }

    private func statusWords(_ target: EnvTarget, _ state: EnvGitState?) -> String {
        var parts = [target.reason]
        switch state {
        case .ignored?: parts.append("in .gitignore")
        case .notIgnored?: parts.append("not in .gitignore")
        case .tracked?: parts.append("committed to git")
        default: break
        }
        if !target.exists { parts.append("a new file only you can read") }
        return parts.joined(separator: " · ")
    }

    private func warningCard(_ state: EnvGitState, _ target: EnvTarget) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state == .tracked ? "\(target.shown) is committed to git" : "\(target.shown) isn't in .gitignore")
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textStrong)
            Text(state == .tracked ? "Git keeps it even if .gitignore lists it. Your next commit would include these secrets."
                 : "Your next commit would include these secrets.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if state == .notIgnored {
                    CTButton("Add to .gitignore and save", key: "↵", style: .coral) { ignoreAndSave() }
                        .keyboardShortcut(.defaultAction)
                }
                CTButton("Save anyway") { saveAnyway() }
                CTButton("Pick another file") { withAnimation(Motion.standard) { model.add?.warning = nil } }
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.needs.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.needs.opacity(0.32), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state == .tracked ? "\(target.shown) is committed to git" : "\(target.shown) isn't in .gitignore")
        .onAppear {
            let words = state == .tracked ? "\(target.shown) is committed to git" : "\(target.shown) isn't in .gitignore"
            NSAccessibility.post(element: NSApp.mainWindow as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private func addRow() {
        let row = EnvModel.AddDraft.Row()
        withAnimation(Motion.standard) { model.add?.rows.append(row) }
        DispatchQueue.main.async { focus = .key(row.id) }
    }

    private func remove(_ id: UUID) {
        withAnimation(Motion.standard) { model.add?.rows.removeAll { $0.id == id } }
    }

    private func reveal(_ id: UUID) {
        guard let at = model.add?.rows.firstIndex(where: { $0.id == id }) else { return }
        model.add?.rows[at].revealed.toggle()
    }

    private func save() {
        Task { if let problem = await model.save() { toast(problem) } }
    }

    private func saveAnyway() {
        Task { if let problem = await model.save(force: true) { toast(problem) } }
    }

    private func ignoreAndSave() {
        Task { if let problem = await model.ignoreAndSave() { toast(problem) } }
    }
}

/// After a save: what Send tells the agent, key names only (as FE4's card).
private struct EnvTellCard: View {
    let note: String
    let send: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tell the agent")
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textStrong)
            Text("“\(note)”")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                CTButton("Send", style: .coral, action: send)
                CTButton("Not now", action: dismiss)
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
