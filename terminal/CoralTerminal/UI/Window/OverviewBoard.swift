import AppKit
import SwiftUI

/// What Overview (O1) lists for a project, each section in sidebar order: tabs that need you, tabs working,
/// tabs done, worktrees and what runs. In All (AO1) it reads every project with tabs, each row carrying its
/// project, and adds a card per project (worktrees stay on each project's own Overview). Pure reading of the model
/// and the window's changes, so tests check it.
@MainActor
struct OverviewSections {
    struct Needs: Identifiable, Equatable {
        var tab: TabItem
        /// "Claude 1 asks: rm -rf src/"
        var line: String
        /// The row's project, shown on it in All only.
        var project: Project?
        var id: String { tab.id }
    }

    struct Working: Identifiable, Equatable {
        var tab: TabItem
        /// "Codex 1 · running the tests"
        var line: String
        var project: Project?
        var id: String { tab.id }
    }

    struct Done: Identifiable, Equatable {
        var tab: TabItem
        var line: String
        /// What the last turn changed, when the tab has changes to review.
        var added: Int?
        var removed: Int?
        var project: Project?
        var id: String { tab.id }
    }

    struct WorktreeRow: Identifiable, Equatable {
        var tab: TabItem
        var worktree: Worktree
        /// A debug sample launch: git is never asked.
        var isSample: Bool
        var id: String { tab.id }
    }

    struct Running: Identifiable, Equatable {
        var server: ServerItem
        var project: Project?
        var id: String { server.id }
    }

    /// All's card for one project with tabs (AO1, AO5): "2 working · :3000", its ⌃ key, Home last with none.
    struct ProjectCard: Identifiable, Equatable {
        var project: Project
        /// "2 working · :3000"; "1 Terminal" when nothing in it works, waits or runs.
        var line: String
        var needsYou: Bool
        /// "⌃1" for the first project in Projects, up to ⌃9.
        var key: String?
        var isHome: Bool
        var id: String { project.id }
    }

    var needsYou: [Needs] = []
    var working: [Working] = []
    var done: [Done] = []
    var worktrees: [WorktreeRow] = []
    var running: [Running] = []
    /// All only: one card per project with tabs, in the order of Projects (their ⌃ keys), Home last.
    var projects: [ProjectCard] = []

    var isEmpty: Bool {
        needsYou.isEmpty && working.isEmpty && done.isEmpty && worktrees.isEmpty && running.isEmpty
            && projects.isEmpty
    }

    /// Every row's id, so the board animates when one comes or goes.
    var ids: [String] {
        needsYou.map(\.id) + working.map(\.id) + done.map(\.id) + worktrees.map { "wt" + $0.id } + running.map(\.id)
            + projects.map { "p" + $0.id }
    }

    /// One project's Overview.
    init(model: any WorkspaceReading, ui: WorkspaceUI, project: Project) {
        read(model: model, ui: ui, project: project, inAll: false)
    }

    /// All's Overview: every project with tabs, in All by project's order, then the projects' cards.
    static func all(model: any WorkspaceReading, ui: WorkspaceUI) -> OverviewSections {
        var sections = OverviewSections()
        let listed = model.allSections().map(\.project)
        for project in listed { sections.read(model: model, ui: ui, project: project, inAll: true) }
        let keys = Dictionary(model.listedProjects.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let cards = listed.map { project in
            sections.card(project, model: model, key: keys[project.id].flatMap { $0 < 9 ? "⌃\($0 + 1)" : nil })
        }
        sections.projects = cards.filter { !$0.isHome } + cards.filter(\.isHome)
        return sections
    }

    private init() {}

    private mutating func read(model: any WorkspaceReading, ui: WorkspaceUI, project: Project, inAll: Bool) {
        let tagged = inAll ? project : nil
        let tabs = model.sidebarOrder(project.id)
        for tab in tabs {
            if let ask = model.ask(for: tab.id) {
                needsYou.append(Needs(tab: tab, line: "\(tab.agentName) asks: \(ask.waitingLine)", project: tagged))
            } else if tab.status == .working {
                working.append(Working(tab: tab, line: Self.line(tab), project: tagged))
            } else if tab.status == .done {
                let set = ui.changes(for: tab)?.session.sets[.thisTurn]
                let changed = set.map { $0.added + $0.removed > 0 } ?? false
                done.append(Done(tab: tab, line: Self.line(tab), added: changed ? set?.added : nil,
                                 removed: changed ? set?.removed : nil, project: tagged))
            }
            // Closed tabs' worktrees come with T2.1's database: only open tabs' are known here. All leaves them to
            // each project's own Overview.
            if !inAll, let launch = model.launches[tab.id], let worktree = launch.worktree {
                worktrees.append(WorktreeRow(tab: tab, worktree: worktree, isSample: launch.isSample))
            }
        }
        // T6.4: the same servers as the top bar's list, with the same Stop and Start; a sample tab's other running
        // rows (a watcher with no port) stay as they were.
        running += (model.outsideServers[project.id] ?? []).map { Running(server: $0, project: tagged) }
        for tab in tabs {
            let real = model.serverItems(for: tab.id)
            if !real.isEmpty {
                running += real.map { Running(server: $0, project: tagged) }
                continue
            }
            for row in model.inspector(for: tab.id)?.running ?? [] {
                running.append(Running(server: ServerItem(id: tab.id + row.label, port: row.label, label: row.value,
                                                          tabID: tab.id, owner: tab.agentName), project: tagged))
            }
        }
    }

    /// "1 needs you · 2 working", or the first port that runs after one count, or how many tabs when nothing does.
    /// Counted from this board's own rows, so a card and its rows always agree. Home has no ⌃ key (no row in
    /// Projects), so `key` is nil for it.
    private func card(_ project: Project, model: any WorkspaceReading, key: String?) -> ProjectCard {
        let mine = { (row: Project?) in row?.id == project.id }
        let needs = needsYou.count { mine($0.project) }
        let counts = [(needs, "needs you"), (working.count { mine($0.project) }, "working"),
                      (done.count { mine($0.project) }, "done")]
        var parts = counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        // A sample tab's running rows can be a watcher with no port: only a port names what runs.
        if let port = running.first(where: { mine($0.project) && $0.server.port.hasPrefix(":") })?.server.port {
            parts.append(port)
        }
        let home = model.isHome(project.id)
        if parts.isEmpty {
            let n = model.tabs(in: project.id).count
            parts = [home ? "\(n) \(n == 1 ? "Terminal" : "Terminals")" : "\(n) \(n == 1 ? "tab" : "tabs")"]
        }
        return ProjectCard(project: project, line: parts.prefix(2).joined(separator: " · "), needsYou: needs > 0,
                           key: key, isHome: home)
    }

    /// "Claude 1 · Ran the tests" (where it stopped, first letter up), or just the name.
    private static func line(_ tab: TabItem) -> String {
        guard let first = tab.last.first else { return tab.agentName }
        return "\(tab.agentName) · \(first.uppercased())\(tab.last.dropFirst())"
    }
}

/// Overview (O1): the project at a glance. The name and its status line with "+ New agent", then Needs you,
/// Working, Done, Worktrees and Running, each only when it has rows. Rows come and go with the states. In All
/// (AO1): "All" with every project's counts and "+ New Terminal", rows tagged with their project, and the projects'
/// cards at the foot.
struct OverviewBoard: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let project: Project
    let menus: TabMenus
    let starter: TabStarter
    let sections: OverviewSections
    /// All's Overview (AO1): `project` is only the one selected underneath.
    var inAll = false

    /// All's cards past two rows show only once "+N more" is clicked (AO5).
    @State private var allCardsShown = false
    /// Each worktree's count of changes not committed, by path, read once while Overview shows.
    @State private var uncommitted: [String: Int?] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let maxWidth: CGFloat = 720

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if !sections.needsYou.isEmpty {
                    section("Needs you", dot: Theme.needs) {
                        ForEach(sections.needsYou) { row in
                            BoardRow(title: row.tab.title, line: row.line, lineColor: Theme.needsText,
                                     action: "Answer", actionStyle: .coral, mark: row.tab, tag: tag(row.project)) {
                                answer(row.tab)
                            }
                            .transition(rowTransition)
                        }
                    }
                }
                if !sections.working.isEmpty {
                    section("Working", dot: Theme.working) {
                        ForEach(sections.working) { row in
                            BoardRow(title: row.tab.title, line: row.line, time: row.tab.time,
                                     spokenTime: row.tab.spokenTime, mark: row.tab, tag: tag(row.project)) {
                                open(row.tab)
                            }
                            .transition(rowTransition)
                        }
                    }
                }
                if !sections.done.isEmpty {
                    section("Done", dot: Theme.done) {
                        ForEach(sections.done) { row in
                            BoardRow(title: row.tab.title, line: row.line, added: row.added, removed: row.removed,
                                     action: row.added == nil ? nil : "Review", mark: row.tab,
                                     tag: tag(row.project)) {
                                if row.added == nil { open(row.tab) } else { review(row.tab) }
                            }
                            .transition(rowTransition)
                        }
                    }
                }
                if !sections.worktrees.isEmpty {
                    section("Worktrees", dot: nil) {
                        ForEach(sections.worktrees) { row in
                            BoardRow(title: row.worktree.branch, mono: true, line: worktreeLine(row),
                                     action: "Open") {
                                open(row.tab)
                            }
                            .transition(rowTransition)
                        }
                    }
                }
                if !sections.running.isEmpty {
                    section("Running", dot: nil) {
                        ForEach(sections.running) { row in
                            let server = row.server
                            let live = server.pid != nil || server.stopped
                            BoardRow(title: server.port, mono: true, line: ServerRow.line(server),
                                     action: live ? (server.stopped ? "Start" : "Stop") : nil, tag: tag(row.project)) {
                                actions.perform(server.stopped ? .serverStart(server.id) : .serverStop(server.id))
                            }
                            .transition(rowTransition)
                        }
                    }
                }
                if !sections.projects.isEmpty {
                    section("Projects", dot: nil) { projectCards }
                }
            }
            .frame(maxWidth: Self.maxWidth, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 36)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: sections.ids)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: allCardsShown)
        }
        .scrollIndicators(.automatic)
        .task(id: sections.worktrees.map { $0.worktree.path }) { await countWorktrees() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(inAll ? "All" : project.name)
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if inAll {
                    HStack(spacing: 12) {
                        StatusLine(counts: allCounts)
                        // Home has no row in Projects, so it isn't counted as one.
                        let n = sections.projects.count { !$0.isHome }
                        Text("\(n) \(n == 1 ? "project" : "projects")")
                            .font(TypeScale.body)
                            .foregroundStyle(Theme.textTertiary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                    }
                } else {
                    StatusLine(counts: model.statusCounts(project.id))
                }
            }
            Spacer(minLength: 12)
            if inAll {
                // A Terminal in Home, as ⌘T does in All; an agent asks for a folder first, so it stays in ⌘N.
                CTButton("New Terminal", key: starter.newTabIsTerminal ? ShortcutMap.shown(.newTab) : nil,
                         icon: .plus) { actions.perform(.terminalNew) }
                    .accessibilityLabel("New Terminal")
            } else {
                CTButton("New agent", key: "⌘N", icon: .plus) { actions.perform(.agentNew) }
                    .accessibilityLabel("New agent")
            }
        }
    }

    /// Every project's "needs you", "working" and "done today": the board's own rows, so the line matches them.
    private var allCounts: [(status: AgentStatus, count: Int)] {
        [(AgentStatus.needsYou, sections.needsYou.count), (.working, sections.working.count),
         (.done, sections.done.count)].filter { $0.1 > 0 }.map { (status: $0.0, count: $0.1) }
    }

    /// In All, the row's project in front of its line; nothing on a project's own Overview.
    private func tag(_ project: Project?) -> BoardRow.Tag? {
        project.map { .init(name: $0.name, color: model.isHome($0.id) ? Theme.neutralDot : Color(rgb: $0.color)) }
    }

    /// Four to a row at the board's width (fewer in a narrow window), in the order of Projects (AO1). Past eight the
    /// eighth place is "+N more", which opens the rest in place; open, the last place folds them again (AO5). Never
    /// a sideways scroll: it hides projects.
    private var projectCards: some View {
        let cards = sections.projects
        let folds = cards.count > Self.cardsShown
        let shown = folds && !allCardsShown ? Array(cards.prefix(Self.cardsShown - 1)) : cards
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .top)],
                         alignment: .leading, spacing: 8) {
            ForEach(shown) { card in
                ProjectCardView(card: card, color: card.isHome ? Theme.neutralDot : Color(rgb: card.project.color)) {
                    openProject(card)
                }
                .transition(rowTransition)
            }
            if folds {
                MoreCard(hidden: allCardsShown ? nil : cards.count - shown.count) { allCardsShown.toggle() }
                    .transition(rowTransition)
            }
        }
        // Back to eight or fewer: the next time it grows past them it folds again.
        .onChange(of: folds) { _, now in if !now { allCardsShown = false } }
    }

    /// Two rows of four.
    private static let cardsShown = 8

    private func section<Rows: View>(_ title: String, dot: Color?,
                                     @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 8) { rows() }
        }
        .transition(rowTransition)
    }

    private var rowTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6))
    }

    /// "Search speed · 3 changes not committed"; "counting…" until git answers; the title alone when it can't.
    private func worktreeLine(_ row: OverviewSections.WorktreeRow) -> String {
        let title = row.tab.title
        guard !row.isSample else { return title }
        guard let known = uncommitted[row.worktree.path] else { return "\(title) · counting…" }
        guard let n = known else { return title }
        if n == 0 { return "\(title) · nothing to commit" }
        return "\(title) · \(n) \(n == 1 ? "change" : "changes") not committed"
    }

    /// Asks git once for each worktree not counted yet while Overview shows, all at once; each line fills in as
    /// its count comes back.
    private func countWorktrees() async {
        var seen = Set<String>()
        let worktrees = sections.worktrees
            .filter { !$0.isSample && uncommitted[$0.worktree.path] == nil }
            .map(\.worktree)
            .filter { seen.insert($0.path).inserted }
        let starter = self.starter
        await withTaskGroup(of: (String, Int?).self) { group in
            for worktree in worktrees {
                group.addTask { (worktree.path, await starter.uncommitted(in: worktree, sample: false)) }
            }
            for await (path, n) in group {
                guard !Task.isCancelled else { return }
                withAnimation(Motion.standard) { uncommitted[path] = .some(n) }
            }
        }
    }

    // MARK: Actions

    /// The project's own Overview. Home has none (it lives in All), so its card opens its first tab.
    private func openProject(_ card: OverviewSections.ProjectCard) {
        if card.isHome {
            if let tab = model.sidebarOrder(card.project.id).first { open(tab) }
            return
        }
        actions.perform(.projectSwitch(card.project.id))
        ui.showHome()
    }

    /// The tab opens, as a click on its row does.
    private func open(_ tab: TabItem) {
        ui.hideHome()
        actions.perform(.tabFocus(tab.id))
        ui.focusOpened(tab.id, model: model)
    }

    /// The tab opens and its picker takes the keys, as a click on its row does when it needs you.
    private func answer(_ tab: TabItem) {
        ui.hideHome()
        actions.perform(.tabFocus(tab.id))
        ui.giveKeysToPicker(of: tab, model: model)
    }

    /// The tab opens with its changes beside it, their keys ready.
    private func review(_ tab: TabItem) {
        ui.hideHome()
        actions.perform(.tabFocus(tab.id))
        if ui.changesShown[tab.id] == nil { ui.toggleChanges(for: tab) }
        // The pane's keys (J, K, N, P) need the keyboard, which the terminal or message box would take.
        DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
    }
}

/// One Overview row: the tab's mark (or none), a title (mono for a branch or a port), a line under it, and on
/// the right a time, the changes' counts and an action button. 12 pt in, 12 radius, a faint wash and hairline.
/// A click anywhere does the row's action; VoiceOver reads it as one button with that action.
private struct BoardRow: View {
    let title: String
    var mono = false
    let line: String
    var lineColor: Color = Theme.textTertiary
    var time: String?
    /// `time` as VoiceOver says it ("for 9 minutes").
    var spokenTime: String?
    var added: Int?
    var removed: Int?
    var action: String?
    var actionStyle: CTButton.Style = .standard
    var mark: TabItem?
    /// In All: the row's project, its dot and name before the line.
    var tag: Tag?
    let run: () -> Void

    struct Tag {
        var name: String
        var color: Color
    }

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            if let mark {
                AgentMark(kind: mark.kind, status: mark.status, size: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(mono ? TypeScale.mono(13, weight: .medium) : TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                HStack(spacing: 5) {
                    if let tag {
                        Circle().fill(tag.color).frame(width: 6, height: 6)
                        // Capped, so a long project name never pushes out what the row says (an ask's question).
                        Text(tag.name)
                            .font(TypeScale.caption.weight(.medium))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(maxWidth: 140, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                        Text("·")
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.textTertiary.opacity(0.6))
                    }
                    Text(line)
                        .font(TypeScale.caption)
                        .foregroundStyle(lineColor)
                        .contentTransition(.opacity)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if let added, let removed {
                HStack(spacing: 6) {
                    if added > 0 { Text("+\(added)").foregroundStyle(Theme.diffAdded) }
                    if removed > 0 { Text("\u{2212}\(removed)").foregroundStyle(Theme.diffRemoved) }
                }
                .font(TypeScale.chip)
                .contentTransition(.numericText())
            }
            if let time {
                Text(time)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
            }
            if let action {
                CTButton(action, style: actionStyle, action: run)
                    .accessibilityHidden(true)
            }
        }
        .padding(12)
        .boardCard(hovering: hovering)
        .onTapGesture(perform: run)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { run() }
        .accessibilityAction(named: Text(action ?? "Open")) { run() }
    }

    private var accessibilityText: String {
        var parts = [tag?.name, title, line].compactMap { $0 }
        if let added, let removed { parts.append("\(added) added, \(removed) removed") }
        if let time { parts.append(spokenTime ?? time) }
        return parts.joined(separator: ", ")
    }
}

/// All's card for a project (AO1): its dot, name and ⌃ key, and under them what it has going ("1 needs you" in
/// the needs color). Long names end in "…" so the key stays. A click opens the project's Overview.
private struct ProjectCardView: View {
    let card: OverviewSections.ProjectCard
    let color: Color
    let run: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(card.project.name)
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let key = card.key { Keycap(key) }
            }
            Text(card.line)
                .font(TypeScale.caption)
                .foregroundStyle(card.needsYou ? Theme.needsText : Theme.textTertiary)
                .contentTransition(.opacity)
        }
        .lineLimit(1)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .boardCard(hovering: hovering)
        .onTapGesture(perform: run)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([card.project.name, card.line, card.key.map { "Control \($0.dropFirst())" }]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(card.isHome ? "Opens its first tab" : "Opens its Overview")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { run() }
    }
}

/// The eighth card past two rows: "+4 more · Show all", and once open, "Show fewer" (AO5).
private struct MoreCard: View {
    /// How many cards it holds back; nil when they show.
    let hidden: Int?
    let run: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hidden.map { "+\($0) more" } ?? "Show fewer")
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textSecondary)
                .contentTransition(.opacity)
            Text(hidden == nil ? "Back to two rows" : "Show all")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
        }
        .lineLimit(1)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .boardCard(hovering: hovering)
        .onTapGesture(perform: run)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hidden.map { "\($0) more projects" } ?? "Show fewer projects")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { run() }
    }
}

private extension View {
    /// An Overview row's face: a faint wash that brightens on hover and a hairline, 12 radius.
    func boardCard(hovering: Bool) -> some View {
        background(Theme.overlay(hovering ? 0.055 : 0.035), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
            .contentShape(.rect(cornerRadius: 12))
    }
}

/// "● 1 needs you  ● 1 working  ● 3 done today", one stat block (`coral/stat`) each. Parts at zero are left out.
struct StatusLine: View {
    let counts: [(status: AgentStatus, count: Int)]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(counts.map { $0.status }, id: \.self) { status in
                let n = counts.first { $0.status == status }?.count ?? 0
                StatBlock(value: n, label: Self.label(status), dot: Theme.statusColor(status))
                    .transition(.opacity)
            }
        }
        .animation(Motion.status, value: counts.map { $0.count })
        .frame(minHeight: 16)
    }

    /// What a count of agents in `status` counts: "needs you".
    static func label(_ status: AgentStatus) -> String {
        switch status {
        case .needsYou: "needs you"
        case .working: "working"
        case .done: "done today"
        case .idle: "idle"
        }
    }
}
