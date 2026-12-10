import SwiftUI

/// The canvas while there is no project yet (Figma "First launch · empty state", B, picked 2026-11-08): the folders
/// the person's agents worked in lately (`AgentFolders`), the three newest ticked, added with one key. With no such
/// folder it is A: one button to open a folder.
struct FirstLaunch: View {
    let actions: CoralActions
    let ui: WorkspaceUI
    let starter: TabStarter

    /// nil while the history is read.
    @State private var folders: [AgentFolder]?
    @State private var ticked: Set<String> = []
    @State private var highlight: String?
    @State private var shown = false
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How many of the newest folders start ticked.
    static let preticked = 3

    var body: some View {
        // A ZStack with a clear base: it is there while the history is read, so its task runs (an empty Group's never does).
        ZStack {
            Color.clear
            Group {
                if let folders, !folders.isEmpty {
                    picker(folders)
                } else if folders != nil {
                    openFolder
                }
            }
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let found = await Task.detached(priority: .userInitiated) { AgentFolders.scan(home: home) }.value
            folders = found
            ticked = Set(found.prefix(Self.preticked).map(\.path))
            highlight = found.first?.path
            // The next turn, once the list is there: its rows fade in and it can take the keys.
            DispatchQueue.main.async {
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard) { shown = true }
                listFocused = !found.isEmpty
            }
        }
        // The window asks for the home's text box (it became key, a panel closed): the list takes the keys instead.
        .onChange(of: ui.homeFocusRequest) {
            if folders?.isEmpty == false { listFocused = true }
        }
    }

    // MARK: B

    private func picker(_ folders: [AgentFolder]) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Your agents' folders")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("Found in Claude Code and Codex history on this Mac.")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(folders.enumerated()), id: \.element.path) { index, folder in
                    if index > 0 { Rectangle().fill(Theme.cardHairline).frame(height: 1) }
                    row(folder, index: index)
                }
            }
            .padding(.vertical, 4)
            .background(Theme.card, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.cardHairline, lineWidth: 1))
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(.upArrow) { move(-1, in: folders) }
            .onKeyPress(.downArrow) { move(1, in: folders) }
            .onKeyPress(.space) {
                if let highlight { toggle(highlight) }
                return .handled
            }
            .onKeyPress(.return) {
                add(folders)
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Folders")
            HStack(spacing: 10) {
                CTButton(addTitle, key: "↩", style: .coral) { add(folders) }
                    .disabled(ticked.isEmpty)
                    .opacity(ticked.isEmpty ? 0.5 : 1)
                CTButton("Open another folder\u{2026}", key: "⇧⌘O") { actions.perform(.projectAdd) }
                newTerminal
            }
        }
        .frame(width: 560)
    }

    private func row(_ folder: AgentFolder, index: Int) -> some View {
        let on = ticked.contains(folder.path)
        let name = (folder.path as NSString).lastPathComponent
        let shownPath = Project.shownPath(folder.path)
        let when = folder.lastUsed.formatted(.relative(presentation: .named, unitsStyle: .wide))
        return HStack(spacing: 12) {
            Checkbox(on: on)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.onCoral)
                .frame(width: 26, height: 26)
                .background(tileColor(folder.path), in: .rect(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(TypeScale.rowTitle).foregroundStyle(Theme.textPrimary)
                Text(shownPath).font(TypeScale.small).foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 12)
            Text("\(folder.agent.displayName) · \(when)")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(highlight == folder.path && listFocused ? Theme.overlay(0.04) : .clear)
        .contentShape(.rect)
        .onTapGesture {
            highlight = folder.path
            toggle(folder.path)
        }
        .opacity(shown || reduceMotion ? 1 : 0)
        .animation(reduceMotion ? nil : Motion.standard.delay(Double(index) * 0.03), value: shown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(shownPath), \(folder.agent.displayName) \(when)")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "checked" : "unchecked")
        .accessibilityAction { toggle(folder.path) }
    }

    /// The color the project will get: added in list order, each takes the palette's next color, as `addProject`
    /// gives them. An unticked row's tile is neutral.
    private func tileColor(_ path: String) -> Color {
        guard let folders, ticked.contains(path),
              let rank = folders.filter({ ticked.contains($0.path) }).firstIndex(where: { $0.path == path })
        else { return Theme.textTertiary }
        return Color(rgb: Palette.projects[rank % Palette.projects.count])
    }

    private var addTitle: String {
        ticked.count == 1 ? "Add 1 project" : "Add \(ticked.count) projects"
    }

    private func toggle(_ path: String) {
        withAnimation(Motion.hover) {
            if ticked.contains(path) { ticked.remove(path) } else { ticked.insert(path) }
        }
    }

    private func move(_ step: Int, in folders: [AgentFolder]) -> KeyPress.Result {
        let at = folders.firstIndex { $0.path == highlight } ?? 0
        highlight = folders[min(max(at + step, 0), folders.count - 1)].path
        return .handled
    }

    /// The ticked folders become projects in the list's order; the first opens with a Terminal in its folder.
    private func add(_ folders: [AgentFolder]) {
        let picked = folders.filter { ticked.contains($0.path) }
        guard !picked.isEmpty else { return }
        let ids = picked.map { actions.addProject(folder: $0.path, toast: false).id }
        // The home folder is Home, which is no project of its own: it isn't counted, and opens only when alone.
        let model = actions.workspace
        let added = zip(picked, ids).filter { !model.isHome($0.1) }
        guard let first = added.first?.1 ?? ids.first else { return }
        actions.perform(.projectSwitch(first))
        starter.openTerminal(at: .init(projectID: first, groupID: nil, afterTab: nil, folder: nil))
        guard let named = added.first?.0 else { return }
        let name = (named.path as NSString).lastPathComponent
        actions.showToast(Toast(text: added.count == 1 ? "Added \(name)" : "Added \(added.count) projects", plain: true))
    }

    // MARK: A

    private var openFolder: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Text("Open a project folder")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("Tabs and agents are filed under it.")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 10) {
                CTButton("Open a folder\u{2026}", key: "⇧⌘O", style: .coral) { actions.perform(.projectAdd) }
                newTerminal
            }
        }
    }

    /// The way in with no project (Figma "Home · A1"): a Terminal in the home folder, listed in All.
    private var newTerminal: some View {
        CTButton("New Terminal", key: starter.newTabIsTerminal ? ShortcutMap.shown(.newTab) : nil) {
            actions.perform(.terminalNew)
        }
    }
}

/// A ticked or empty box, coral when ticked; the check mark says it, not the color alone.
/// A coral checkbox (first launch, Restore agents?). Its row carries the toggle for VoiceOver.
struct Checkbox: View {
    let on: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4.5)
                .fill(on ? Theme.coral : Theme.card)
            RoundedRectangle(cornerRadius: 4.5)
                .strokeBorder(on ? Color.clear : Theme.textTertiary.opacity(0.6), lineWidth: 1)
            if on {
                Icon(.tick, size: 12, lineWidth: 2.2)
                    .foregroundStyle(Theme.onCoral)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}
