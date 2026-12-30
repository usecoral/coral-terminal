import SwiftUI

/// Where each row (or rail square) sits, so the hover card can float next to it from the window's root.
struct RowAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// One agent in the sidebar (A1): its mark with the status ring, the title over what it is doing, and how
/// long it has been at it. The selected row's background slides from row to row.
struct TabRow: View {
    let tab: TabItem
    let selected: Bool
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let selection: Namespace.ID
    /// The rail's namespace: the mark travels there when the sidebar folds.
    let marks: Namespace.ID
    /// Off with Reduce Motion: the fold is a crossfade.
    let morph: Bool
    /// All by state and All as one list: the tab's project, at the end of the second line, so a narrow row cuts it
    /// and never the state.
    var lead: String? = nil
    /// Opens the tab menu under ⋯ (T2.12); nil: no ⋯ and × on hover.
    var menu: ((CGRect) -> Void)? = nil
    /// Agents start agents (Figma AS1, AS13): what the second line says in a group ("only what differs"), or one line.
    var line: StartedRows.Line = .plain
    /// Drawn under its lead in the group's tree: set in 18 pt, its mark a point the tree's line reaches.
    var underLead = false
    /// The lead of a tree in its group: its mark is where the line starts.
    var leadsTree = false
    /// Every tab in the window, for VoiceOver's "started by Claude 4".
    var tabs: [TabItem] = []
    /// A row in a Put away or Snoozed fold: its mark and words dim, its time (a snooze's countdown) stays readable.
    var dimmed = false

    @State private var hovering = false
    @State private var frame: CGRect = .zero
    @State private var draft = ""
    @FocusState private var editing: Bool
    /// A tab an agent just started: a blue tint that fades over 1.5 s (Figma AS13).
    @State private var tint = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the end of the row has a first line (a woke clock, the time): without either, nothing takes its room
    /// above a mod's mark.
    static func hasTimeLine(woke: SnoozeWake?, time: String?) -> Bool { woke != nil || time != nil }

    /// How far a row under its lead is set in.
    static let treeIndent: CGFloat = 18

    private var renaming: Bool { model.renamingTabID == tab.id }
    /// Its agent waits on an ask card.
    private var needsYou: Bool { model.ask(for: tab.id) != nil }
    private var hasKeys: Bool {
        selected && ui.listKeys == .tabs && !ui.homeShown && ui.menuTabID != tab.id
    }
    /// ⋯ and × (T2.12, Figma HV1): under the pointer, and while the tab's menu shows; never while renaming or dragging.
    private var showsControls: Bool {
        menu != nil && (hovering || ui.menuTabID == tab.id) && !renaming && !ui.sidebarDrag.isActive
    }

    /// AS9: when a snoozed tab comes back; nil when it isn't snoozed.
    private var snoozedUntil: Date? { model.snoozeTime(tab.id) }

    /// What the second line says instead of its usual words: why the tab put itself away (AP2), the limit that stops
    /// its agent (SZ4, amber), or a snoozed tab's agent and state (SZ2).
    private var note: (text: String, amber: Bool)? {
        if LimitCardRule.atRest(tab, asking: needsYou), let reset = SnoozeMenu.usageReset(for: tab, now: model.clock()) {
            return ("limit · " + SnoozeText.when(reset, now: model.clock()), true)
        }
        if model.isPutAway(tab.id), let reason = model.awayReason(tab.id) { return (reason.text, false) }
        // With the project after it (All), the state alone: the agent's name would cut it in the middle.
        if snoozedUntil != nil, tab.isAgent {
            return (lead == nil ? tab.subtitle : tab.subtitle.components(separatedBy: " · ").dropFirst().joined(separator: " · "), false)
        }
        return nil
    }

    var body: some View {
        let suggested = actions.suggestedProject(for: tab.id)
        let snoozedUntil = snoozedUntil
        HStack(spacing: 10) {
            // A snoozed agent's ring goes quiet (Figma SZ2): faint, a slow orbit while it works. Needs you stays amber.
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, quiet: snoozedUntil != nil, size: 22)
                .matched("mark-\(tab.id)", in: marks, enabled: morph)
                .anchorPreference(key: TreeMarkKey.self, value: .bounds) { underLead || leadsTree ? [tab.id: $0] : [:] }
                .opacity(dimmed ? 0.7 : 1)
            VStack(alignment: .leading, spacing: 1) {
                title
                switch line {
                case .plain:
                    RowLineText(tab: tab, folder: RowLineText.folderName(of: tab, in: model), lead: lead, note: note,
                                open: { ui.openLeft($0, by: tab, actions: actions) })
                        .transition(.opacity)
                case .one:
                    EmptyView()
                case .words(let words):
                    GroupLineText(words: words, lead: lead, needsYou: tab.status == .needsYou)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(dimmed ? 0.7 : 1)
            // The pull request its agent opened (docs/41 §4): the title gives way first.
            if let pr, !showsControls {
                PRPill(number: pr)
                    .transition(.opacity)
            }
            // A Home agent working inside a project's folder (Figma AG1): that project, offered, never moved to on its own.
            if let project = suggested, !ui.sidebarDrag.isActive {
                MoveChip(project: project, folder: model.launches[tab.id]?.workingFolder) { moveToSuggested(project) }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            if tab.pinned {
                Icon(.pin, .regular, .medium)
                    .foregroundStyle(Theme.chromeTertiary)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            if showsControls {
                // The time and a mod's mark step aside: nothing sits under the buttons. A snoozed row's clock gives
                // way to Wake now (Figma SZ2).
                HStack(spacing: 2) {
                    if snoozedUntil != nil {
                        WakeNowButton { actions.perform(.tabWake(tab.id)) }
                    }
                    TabHoverButtons(more: menu, close: { actions.perform(.tabClose(tab.id)) }, side: 22,
                                    menuOpen: ui.menuTabID == tab.id)
                }
                .transition(.opacity)
            } else {
                // The time on the first line, a mod's mark (I3) at the end of the second.
                VStack(alignment: .trailing, spacing: 3) {
                    if let snoozedUntil {
                        SnoozeCountdown(until: snoozedUntil, now: model.clock)
                            .transition(.opacity)
                    } else if Self.hasTimeLine(woke: model.wokeReason(tab.id), time: tab.time) {
                        // A woke tab's clock sits left of its time, on the same line (Figma SZ3).
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if let reason = model.wokeReason(tab.id) {
                                WokeMark(reason: reason)
                                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                            }
                            if let time = tab.time {
                                Text(time)
                                    .font(TypeScale.small)
                                    .foregroundStyle(Theme.chromeTertiary)
                                    .contentTransition(.numericText())
                                    .transition(.opacity)
                                    .accessibilityLabel(tab.spokenTime ?? time)
                            }
                        }
                    }
                    TabMarkView(tab: tab.id)
                }
                .transition(.opacity)
            }
        }
        // Handed off (T5.14): the work went on in the tab under it; this one stays, dimmed.
        .opacity(tab.handedOffTo == nil ? 1 : 0.55)
        .animation(Motion.status, value: tab.handedOffTo)
        .padding(.leading, underLead ? Self.treeIndent : 0)
        .padding(.horizontal, 10)
        .padding(.vertical, line == .one ? 5 : 7)
        .animation(reduceMotion ? Motion.hover : Motion.standard, value: line)
        .animation(.easeOut(duration: 0.2), value: pr)
        .background { background }
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.working.opacity(0.16 * tint))
                .allowsHitTesting(false)
        }
        // Landed from a drag or ⌥⌘↑ / ⌥⌘↓ (U.5): a short coral glow.
        .overlay { DropGlow().opacity(ui.sidebarDrag.glowingTab == tab.id ? 1 : 0) }
        // The start card's copy is flying into this row: it shows once the copy is in place.
        .opacity(ui.launchFlight?.tab?.id == tab.id ? 0 : 1)
        .overlay {
            if ui.menuTabID == tab.id {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.textSecondary, lineWidth: 1.5)
                    .transition(.opacity)
            }
        }
        // The list has the keys and they are on this row (a click, then ↑ ↓). The right-click border wins.
        .overlay { KeysRing(shown: hasKeys, cornerRadius: 10) }
        .contentShape(.rect(cornerRadius: 10))
        // A double-click renames (T2.12, Figma HV3), as Warp and Finder do. Beside the single click, not instead of it:
        // the first click opens the tab at once, never after a double-click's wait.
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard !renaming, !ui.sidebarDrag.suppressesTap else { return }
            actions.perform(.tabRename(tab.id))
        })
        .onTapGesture {
            // The end of a drag is not a click: the open tab never changes from a drag.
            guard !ui.sidebarDrag.suppressesTap else { return }
            ui.hideCard()
            ui.hideHome()
            actions.perform(.tabFocus(tab.id))
            // A tab that needs you gives the keys to its picker (5k); any other keeps them in the list.
            if needsYou {
                ui.giveKeysToPicker(of: tab, model: model)
            } else {
                ui.focusTerminal()
                ui.takeListKeys(.tabs)
            }
        }
        .onHover { inside in
            withAnimation(Motion.hover) { hovering = inside }
            // No card while something is dragged over the rows.
            if !renaming && !ui.sidebarDrag.isActive { ui.rowHover(tab.id, inside) }
        }
        .anchorPreference(key: RowAnchorKey.self, value: .bounds) { [tab.id: $0] }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            frame = $0
            ui.setRowFrame(tab.id, $0, from: .sidebar)
        }
        .onDisappear { ui.setRowFrame(tab.id, nil, from: .sidebar) }
        .onAppear {
            guard StartedLog.shared.isFresh(tab.id, startedBy: tab.startedBy) else { return }
            tint = 1
            withAnimation(.easeOut(duration: StartedLog.fresh)) { tint = 0 }
        }
        // A started tab's turn ended: its transcript's tail may name the PR it opened. Once on show too, for a tab
        // already at rest.
        .task(id: tab.startedBy == nil ? nil : tab.id) { readPR() }
        .onChange(of: tab.status) { old, now in
            if old == .working && now != .working { readPR() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(spokenExtras)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(needsYou ? "Needs you. Press Return to answer." : "")
        // The hover buttons' work, for VoiceOver: the buttons themselves show only under the pointer.
        .accessibilityAction(named: "Rename") { actions.perform(.tabRename(tab.id)) }
        .accessibilityAction(named: "Close tab") { actions.perform(.tabClose(tab.id)) }
        .accessibilityActions {
            if snoozedUntil != nil { Button("Wake now") { actions.perform(.tabWake(tab.id)) } }
            if let project = suggested { Button("Move to \(project.name)") { moveToSuggested(project) } }
            if tab.inBackground != nil { Button("Show background work") { ui.showCardFromKeys(tab.id) } }
            if let left = tab.leftOpen {
                ForEach(left.open) { task in
                    if let short = task.short { Button("Open \(short)") { ui.openLeft(task, by: tab, actions: actions) } }
                }
            }
        }
        .modifier(MenuAction(menu: menu, frame: frame))
        .animation(Motion.standard, value: suggested?.id)
        .animation(Motion.standard, value: snoozedUntil)
        .animation(Motion.status, value: model.wokeReason(tab.id))
    }

    /// The PR pill's number: from the tab's transcript, unless its mod mark already shows a pull request.
    private var pr: Int? {
        guard tab.isAgent else { return nil }
        return StartedRows.pill(found: StartedPR.shared.number(for: tab.id),
                                markLabel: TabMarks.shared.mark(for: tab.id)?.mark.label)
    }

    /// What VoiceOver adds after the row's words: a one-line row's state, the PR, who started it.
    private var spokenExtras: String {
        var parts: [String] = []
        if line == .one { parts.append(StartedRows.stateWords(tab, waiting: 0)) }
        if let left = tab.leftOpen { parts.append("left open: " + left.open.map(\.spoken).joined(separator: ", ")) }
        if let pr { parts.append("pull request \(pr)") }
        if let by = StartedRows.spokenStartedBy(tab, tabs: tabs, remembered: StartedLog.shared.leadNames[tab.id]) {
            parts.append(by)
        }
        return parts.joined(separator: ", ")
    }

    private func readPR() {
        guard tab.startedBy != nil, tab.isAgent, tab.status != .working else { return }
        let id = tab.id
        Task { @MainActor in
            StartedPR.shared.turnEnded(id, path: await ui.stories.sessionPath(id))
        }
    }

    private func moveToSuggested(_ project: Project) {
        guard actions.moveTab(tab.id, toProject: project.id, group: nil, at: 0, announce: .sidebar) else { return }
        ui.sidebarDrag.glow(tab.id)
    }

    @ViewBuilder
    private var title: some View {
        if renaming {
            TextField("Tab name", text: $draft)
                .textFieldStyle(.plain)
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textPrimary)
                .focused($editing)
                .onAppear {
                    draft = tab.title
                    ui.hideCard()
                    DispatchQueue.main.async { editing = true }
                }
                .onSubmit {
                    actions.renameTab(tab.id, to: draft)
                    ui.focusTerminal()
                }
                .onExitCommand {
                    actions.cancelRename()
                    ui.focusTerminal()
                }
                .onChange(of: editing) { _, now in
                    // While the name is typed, ↵, Esc and the arrows are the field's, not the list's (a double-click's
                    // first click gave the list the keys).
                    if now { ui.releaseListKeys() }
                    // Clicking away keeps what was typed, as Finder does.
                    if !now && model.renamingTabID == tab.id { actions.renameTab(tab.id, to: draft) }
                }
                .frame(height: 17)
        } else {
            Text(tab.title)
                .font(TypeScale.rowTitle)
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textStrong)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: 17)
                .contentTransition(.opacity)
        }
    }

    @ViewBuilder
    private var background: some View {
        if selected {
            SelectedBackground(cornerRadius: 10)
                .matchedGeometryEffect(id: "selection", in: selection)
        } else if hovering && !ui.sidebarDrag.isActive {
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.overlay(0.04))
                .transition(.opacity)
        }
    }
}


/// The branch under a row's title (T2.12, Figma HV1), the folder outside a repo, or the words when they ask something
/// of you. All's lists add the tab's project at the end, so a narrow row cuts it and never the branch.
struct RowLineText: View {
    let tab: TabItem
    /// The tab's folder by its name (`folderName`).
    let folder: String?
    var lead: String? = nil
    /// Words in place of the line's own (AS9), amber when they are a limit.
    var note: (text: String, amber: Bool)? = nil
    /// Opens a server or an artifact the turn left open (BG-D); nil draws them as plain words.
    var open: ((BackgroundWork.Task) -> Void)? = nil

    var body: some View {
        let line = note.map { TabItem.RowLine.words($0.text) } ?? tab.rowLine(folder: folder)
        Group {
            if note == nil, let left = tab.leftOpen, left.open.count > 1 {
                // Two labels only where the branch still reads; else one, and `+1`.
                ViewThatFits(in: .horizontal) {
                    row(line, named: BackgroundWork.named, branch: 56)
                    row(line, named: 1)
                }
            } else {
                row(line, named: BackgroundWork.named)
            }
        }
        .animation(Motion.status, value: tab.inBackground?.running.count)
        .animation(Motion.status, value: tab.leftOpen)
        .foregroundStyle(tab.status == .needsYou || note?.amber == true ? AnyShapeStyle(Theme.needsText) : AnyShapeStyle(Theme.chromeTertiary))
        .contentTransition(.opacity)
        .animation(Motion.status, value: line)
    }

    /// The line with up to `named` labels. `branch` is the width its words ask for, which `ViewThatFits` goes by.
    private func row(_ line: TabItem.RowLine, named: Int, branch: CGFloat? = nil) -> some View {
        HStack(spacing: 4) {
            switch line {
            case .branch: Icon(.gitBranch, size: 11).accessibilityHidden(true)
            case .folder: Icon(.folder, size: 11).accessibilityHidden(true)
            case .words: EmptyView()
            }
            Text([Self.text(line), lead].compactMap { $0 }.joined(separator: " · "))
                .font(TypeScale.rowSubtitle)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(idealWidth: branch, alignment: .leading)
                .accessibilityLabel(spoken(line))
            // BG-A: the turn ended and work still runs. Never cut: a narrow row cuts the branch first.
            if let work = tab.inBackground {
                Text("· \(work.count)")
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.workingText)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText())
                    .transition(.opacity)
                    .accessibilityHidden(true)
            } else if let left = tab.leftOpen, note == nil {
                // BG-D: done, with a server or an artifact left open. Grey, and never cut.
                LeftOpenLabels(tasks: left.open, named: named, open: open)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
    }

    static func text(_ line: TabItem.RowLine) -> String {
        switch line {
        case .words(let text), .branch(let text), .folder(let text): text
        }
    }

    /// The line as VoiceOver reads it: the branch drops the agent and its state, so they are said here.
    private func spoken(_ line: TabItem.RowLine) -> String {
        let place = switch line {
        case .words(let words): words
        case .branch(let branch): "\(tab.subtitle), on \(branch)"
        case .folder(let folder): "\(tab.subtitle), in \(folder)"
        }
        return [place, lead].compactMap { $0 }.joined(separator: ", ")
    }

    /// The tab's folder by its name ("core-api", "~"): where its agent or shell started, else its project's.
    @MainActor
    static func folderName(of tab: TabItem, in model: any WorkspaceReading) -> String? {
        let path = model.launches[tab.id]?.workingFolder
            ?? model.projects.first { $0.id == tab.projectID }.map { $0.folder ?? $0.path }
        guard let path, !path.isEmpty else { return nil }
        let shown = Project.shownPath(path)
        return shown == "~" ? shown : (shown as NSString).lastPathComponent
    }
}

/// "· :3000 · Artifact", at most two and then "+1" (Figma BG-D). Each opens what it names; the rest of the row still
/// opens the tab.
private struct LeftOpenLabels: View {
    let tasks: [BackgroundWork.Task]
    let named: Int
    let open: ((BackgroundWork.Task) -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tasks.prefix(named)) { task in
                Text("·")
                if let open { Label(task: task) { open(task) } } else { Text(task.short ?? "") }
            }
            if tasks.count > named { Text("+\(tasks.count - named)") }
        }
        .font(TypeScale.rowSubtitle)
        .lineLimit(1)
        .fixedSize()
    }

    private struct Label: View {
        let task: BackgroundWork.Task
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Text(task.short ?? "")
                    .underline(hovering)
                    .foregroundStyle(hovering ? AnyShapeStyle(Theme.textStrong) : AnyShapeStyle(.foreground))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
            .tip(task.port.map { "Open localhost:\($0) beside its agent" } ?? "Open the artifact on claude.ai")
        }
    }
}

extension WorkspaceUI {
    /// Opens what a turn left open: a server's page beside its agent, an artifact on claude.ai.
    func openLeft(_ task: BackgroundWork.Task, by tab: TabItem, actions: CoralActions) {
        // The end of a drag is not a click.
        guard !sidebarDrag.suppressesTap else { return }
        hideCard()
        if let link = task.link {
            NSWorkspace.shared.open(link)
        } else if let url = task.port.flatMap(ServerWatch.url) {
            hideHome()
            if actions.workspace.selectedTabID != tab.id { actions.perform(.tabFocus(tab.id)) }
            showPreview(url, project: tab.projectID, for: tab)
        }
    }
}

/// The coral ring on the row a sidebar list's keys are on, after a click on the list (↑ ↓ move it). The same
/// ring as the card's when the card has the keys: one visible focus at a time. It fades in and out, which is
/// all it does with Reduce Motion too.
struct KeysRing: View {
    let shown: Bool
    let cornerRadius: CGFloat
    /// Focus rings show only in the window in front, as macOS draws them.
    @Environment(\.controlActiveState) private var active

    var body: some View {
        let shown = shown && active == .key
        ZStack {
            if shown {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Theme.coralText, lineWidth: 2)
                    .transition(.opacity)
            }
        }
        .animation(Motion.hover, value: shown)
        .allowsHitTesting(false)
    }
}

/// "Tab menu" for VoiceOver on a row that has ⋯: the menu opens under the row.
struct MenuAction: ViewModifier {
    let menu: ((CGRect) -> Void)?
    let frame: CGRect

    func body(content: Content) -> some View {
        if let menu {
            content.accessibilityAction(named: "Tab menu") { menu(frame) }
        } else {
            content
        }
    }
}

/// "→ web-app" on a Home agent's row (Figma AG1): where its folder sits. A click moves it there; nothing restarts.
private struct MoveChip: View {
    let project: Project
    let folder: String?
    let move: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: move) {
            Text("→ \(project.name)")
                .font(TypeScale.small.weight(.medium))
                .foregroundStyle(hovering ? Theme.coralText : Theme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Theme.overlay(hovering ? 0.10 : 0.06), in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .onHover { inside in withAnimation(Motion.hover) { hovering = inside } }
        .tip(folder.map { "Works in \(Project.shownPath($0)). Move it there?" } ?? "Move it to \(project.name)?")
        .accessibilityLabel("Move to \(project.name)")
    }
}

/// A group row's "only what differs" line (G7): a narrow row cuts what differs and never the state words at its end.
private struct GroupLineText: View {
    let words: String
    let lead: String?
    let needsYou: Bool

    var body: some View {
        let parts = words.components(separatedBy: " · ")
        let head = parts.dropLast().joined(separator: " · ")
        let tail = [parts.last, lead].compactMap { $0 }.joined(separator: " · ")
        HStack(spacing: 3) {
            if !head.isEmpty {
                Text(head + " ·").lineLimit(1).truncationMode(.tail)
            }
            Text(tail).lineLimit(1).fixedSize().contentTransition(.opacity)
        }
        .font(TypeScale.rowSubtitle)
        .foregroundStyle(needsYou ? AnyShapeStyle(Theme.needsText) : AnyShapeStyle(Theme.chromeTertiary))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([words, lead].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Where each tree row's mark sits, so the sidebar draws one line per tree over the rows (Figma AS1).
struct TreeMarkKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The pull request a started agent opened: a branch icon and its number in green (Figma AS13). The icon stays
/// with Differentiate Without Color, so the number never rests on the green alone.
struct PRPill: View {
    let number: Int

    var body: some View {
        HStack(spacing: 3) {
            Icon(.gitBranch, size: 11).accessibilityHidden(true)
            Text(verbatim: "\(number)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(Theme.doneText)
        .fixedSize()
        .help("Pull request \(number)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pull request \(number)")
    }
}
