import SwiftUI

/// The one search box (Figma "One search box", ⌘K and ⇧⌘F): the bar's field grows into a card that lists
/// tabs in the open project, tabs in other projects, projects, and lines said in sessions. ⌘K also lists actions
/// (P0.2, Figma "⌘K command list · P0.2", A1 to A3): suggestions when the field is empty, matching actions with the
/// results, and a second step for an action that needs a target. Its keys come through the window's key monitor
/// (`WorkspaceWindowController`), like the bar's dropdowns.
struct SearchPanel: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let menus: TabMenus
    let windowWidth: CGFloat
    /// The tallest the card may be; a long list scrolls inside it.
    let maxHeight: CGFloat

    @FocusState private var fieldFocused: Bool
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let fieldHeight: CGFloat = 40
    static let footerHeight: CGFloat = 36
    static let maxHeight: CGFloat = 420
    /// The card's top: where the bar's field sits.
    static let top: CGFloat = (TopBar.height - 28) / 2

    /// At least 560 wide, wider with the bar's field, and kept 8pt inside the window.
    static func width(windowWidth: CGFloat) -> CGFloat {
        min(windowWidth - 16, max(TopBar.searchWidth(windowWidth: windowWidth), 560))
    }

    var body: some View {
        @Bindable var ui = ui
        let list = Self.list(model: model, ui: ui)
        let selected = Self.selected(in: list, ui: ui)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Icon(.search, size: 15)
                    .foregroundStyle(Theme.textTertiary)
                if let step = ui.searchStep {
                    StepChip(title: step.title)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                }
                TextField(Self.placeholder(ui), text: $ui.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($fieldFocused)
                Keycap("esc")
            }
            .padding(.horizontal, 12)
            .frame(height: Self.fieldHeight)
            Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
            ResultsList(maxHeight: max(maxHeight - Self.fieldHeight - Self.footerHeight - 2, 80), target: selected) {
                rows(list)
            }
            .animation(Motion.hover, value: list)
            Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
            footer(selected, step: ui.searchStep)
        }
        .frame(width: Self.width(windowWidth: windowWidth), alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 22, y: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .onAppear { fieldFocused = true }
        .onChange(of: ui.searchFocusRequest) { fieldFocused = true }
        // Typing starts the highlight over at the first result.
        .onChange(of: ui.searchQuery) { _, next in
            ui.searchSelection = next.isEmpty && ui.searchStep?.pick == .theme ? CommandList.themeStart() : 0
            #if CORAL_MEMORY
            if ui.searchStep == nil {
                ui.memorySearch.scheduleSearch(for: next)
            } else {
                ui.memorySearch.clear()
            }
            #endif
        }
        .onChange(of: list.order.count) { _, count in
            // Results that shrink take the highlight to the last one still there.
            if ui.searchSelection > max(count - 1, 0) { ui.searchSelection = max(count - 1, 0) }
        }
        // "Theme…" (Figma TH3) starts on the theme picked now, and every window shows the highlighted one as ↑ ↓ move;
        // ↵ keeps it, and esc or leaving the step puts the picked one back.
        .onChange(of: Self.themeTried(list, selected: selected, moved: ui.themeStepMoved)) { _, tried in ui.themePreview = tried }
        .onDisappear { ui.themePreview = nil }
    }

    /// The theme the window shows while "Theme…" lists: the highlighted one, once the person moved the highlight.
    /// Nil outside that step and before a move.
    static func themeTried(_ list: PanelList, selected: PanelRow?, moved: Bool) -> LayoutLook.ThemeChoice?? {
        guard moved, list.step?.pick == .theme, case .choice(let id)? = selected else { return nil }
        return .some(id == CoralTheme.coral.rawValue ? nil : .one(id))
    }

    // MARK: Results

    @ViewBuilder
    private func rows(_ list: PanelList) -> some View {
        let query = ui.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if let step = list.step {
            choiceRows(list.choices, step: step, query: query)
        } else if list.commandsLead {
            commandRows(list, start: 0, first: true, query: query)
            resultRows(list.results, start: list.commandCount, first: list.commandCount == 0, query: query)
            #if CORAL_MEMORY
            memoryRows(list, start: list.commandCount + list.results.order.count,
                       first: list.commandCount == 0 && list.results.isEmpty, query: query)
            #endif
        } else {
            resultRows(list.results, start: 0, first: true, query: query)
            #if CORAL_MEMORY
            memoryRows(list, start: list.results.order.count, first: list.results.isEmpty, query: query)
            commandRows(list, start: list.results.order.count + list.memoryRowCount,
                        first: list.results.isEmpty && list.memoryRowCount == 0, query: query)
            #else
            commandRows(list, start: list.results.order.count, first: list.results.isEmpty, query: query)
            #endif
        }
        if list.isEmpty, !query.isEmpty {
            Text("No matches for “\(query)”")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .transition(.opacity)
        }
    }

    /// "Suggested" on an empty field, else "Actions".
    @ViewBuilder
    private func commandRows(_ list: PanelList, start: Int, first: Bool, query: String) -> some View {
        if list.commandCount > 0 {
            ResultSection(title: query.isEmpty ? "Suggested" : "Actions", first: first) {
                ForEach(Array(list.commands.enumerated()), id: \.element.id) { i, item in
                    row(start + i, .command(item.name)) {
                        Self.run(item, actions: actions, ui: ui)
                    } content: {
                        CommandRow(item: item, keys: CommandList.keys(item.name), query: query)
                    }
                }
                // A provider's rows (a mod's commands), after Coral's own.
                ForEach(Array(list.provided.enumerated()), id: \.element.key) { i, provided in
                    row(start + list.commands.count + i, .provided(provided.key)) {
                        Self.runProvided(provided.key, actions: actions, ui: ui)
                    } content: {
                        CommandRow(title: provided.row.title, section: provided.row.section, picks: false, icon: .sidebarLeft,
                                   keys: provided.row.keys, query: query)
                    }
                }
            }
        }
    }

    /// A second step's targets (A3).
    @ViewBuilder
    private func choiceRows(_ choices: [CommandChoice], step: CommandItem, query: String) -> some View {
        if !choices.isEmpty {
            ResultSection(title: Self.choicesTitle(step, model: model), first: true) {
                ForEach(Array(choices.enumerated()), id: \.element.id) { i, choice in
                    row(i, .choice(choice.id)) {
                        Self.choose(choice.id, actions: actions, ui: ui)
                    } content: {
                        ChoiceRow(choice: choice, pick: step.pick, tab: model.tabs.first { $0.id == choice.id },
                                  query: query)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func resultRows(_ results: SearchResults, start: Int, first: Bool, query: String) -> some View {
        let here = start + results.tabsHere.count
        let elsewhere = here + results.tabsElsewhere.count
        let projects = elsewhere + results.projects.count
        if !results.isEmpty {
            if !results.tabsHere.isEmpty {
                ResultSection(title: "Tabs in \(model.selectedProject?.name ?? "")", first: first) {
                    ForEach(Array(results.tabsHere.enumerated()), id: \.element.id) { i, tab in
                        row(start + i, .tab(tab.id)) { TabResultRow(tab: tab, line: tab.subtitle, query: query) }
                    }
                }
            }
            if !results.tabsElsewhere.isEmpty {
                ResultSection(title: "Tabs in other projects", first: first && here == start) {
                    ForEach(Array(results.tabsElsewhere.enumerated()), id: \.element.id) { i, tab in
                        row(here + i, .tab(tab.id)) {
                            TabResultRow(tab: tab, line: "\(tab.shortName) · \(projectName(tab.projectID))",
                                         query: query)
                        }
                    }
                }
            }
            if !results.projects.isEmpty {
                ResultSection(title: "Projects", first: first && elsewhere == start) {
                    ForEach(Array(results.projects.enumerated()), id: \.element.id) { i, project in
                        row(elsewhere + i, .project(project.id)) {
                            ProjectResultRow(project: project, index: model.listedProjects.firstIndex { $0.id == project.id },
                                             query: query)
                        }
                    }
                }
            }
            if !results.sessions.isEmpty {
                ResultSection(title: "Said in sessions", first: first && projects == start) {
                    ForEach(Array(results.sessions.enumerated()), id: \.element.id) { i, hit in
                        row(projects + i, .session(hit.id)) {
                            SessionResultRow(hit: hit, projectName: projectName(hit.projectID), query: query)
                        }
                    }
                }
            }
        }
    }

    #if CORAL_MEMORY
    @ViewBuilder
    private func memoryRows(_ list: PanelList, start: Int, first: Bool, query: String) -> some View {
        let notesEnd = start + list.memoryNotes.count
        if !list.memoryNotes.isEmpty {
            ResultSection(title: "In Memory", first: first) {
                ForEach(Array(list.memoryNotes.enumerated()), id: \.element.id) { i, hit in
                    row(start + i, .memoryNote(hit.id)) {
                        Self.openMemoryNote(hit, ui: ui)
                    } content: {
                        MemoryNoteResultRow(hit: hit, query: query)
                    }
                }
            }
        }
        if !list.memorySessions.isEmpty {
            ResultSection(title: "Past sessions", first: first && notesEnd == start) {
                ForEach(Array(list.memorySessions.enumerated()), id: \.element.id) { i, hit in
                    row(notesEnd + i, .memorySession(hit.id)) {
                        Self.openMemorySession(hit, ui: ui, query: query)
                    } content: {
                        MemorySessionResultRow(hit: hit, query: query)
                    }
                }
            }
        }
    }
    #endif

    private func row(_ index: Int, _ result: SearchResult,
                     @ViewBuilder content: @escaping () -> some View) -> some View {
        row(index, .result(result)) {
            Self.open(result, actions: actions, ui: ui, menus: menus)
        } content: {
            content()
        }
    }

    private func row(_ index: Int, _ id: PanelRow, action: @escaping () -> Void,
                     @ViewBuilder content: @escaping () -> some View) -> some View {
        ResultRow(index: index, ui: ui, selection: selection, morph: !reduceMotion, action: action) {
            content()
        }
        .id(id)
        .transition(.opacity)
    }

    private func projectName(_ id: String) -> String {
        model.projects.first { $0.id == id }?.name ?? ""
    }

    /// "↵ open · esc close"; on a session, "⌘↵ resume in a new tab" too; on an action, "↵ run"; in a second step,
    /// its verb and "⌫ back".
    private func footer(_ selected: PanelRow?, step: CommandItem?) -> some View {
        let text = if let step {
            "↵ \(step.pick?.verb ?? "run") · ⌫ back · esc close"
        } else {
            switch selected {
            case .result(.session): "↵ open · ⌘↵ resume in a new tab · esc close"
            case .command, .provided: "↵ run · esc close"
            default: "↵ open · esc close"
            }
        }
        return HStack(spacing: 0) {
            Text(text)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.opacity)
                .animation(Motion.hover, value: text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.footerHeight)
    }
}

// MARK: Keys and opening (shared by clicks and the key monitor)

extension SearchPanel {
    /// What the box lists now, in order: a second step's targets; or the results with ⌘K's actions before them (an
    /// empty field's suggestions, or a query that names an action) or after them (at most 4).
    static func list(model: any WorkspaceReading, ui: WorkspaceUI) -> PanelList {
        var list = PanelList()
        let query = ui.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if let step = ui.searchStep, let pick = step.pick {
            list.step = step
            list.choices = CommandList.choices(pick, in: model, layout: ui.layout)
                .filter { query.isEmpty || $0.title.localizedStandardContains(query) }
            return list
        }
        list.results = model.search(ui.searchQuery)
        // Left out of the list, not only the view: ↑ ↓ and ↵ walk `order`, and "No matches" reads `isEmpty`.
        if !Unfinished.shows(.sessionSearch) { list.results.sessions = [] }
        #if CORAL_MEMORY
        if !query.isEmpty, ui.memorySearch.matchedQuery == query {
            list.memoryNotes = ui.memorySearch.notes
            list.memorySessions = ui.memorySearch.sessions
        }
        #endif
        guard ui.searchCommands else { return list }
        let tabShown = !ui.homeShown && !ui.connectionsShown
        let hasImages = ui.canShowImages(model.selectedTabID)
        let tabBarEdited = TabStripPiece.editedInUse(ui, model: model)
        if query.isEmpty {
            list.commands = CommandList.suggestions(uses: ui.commandUses, in: model, tabShown: tabShown, layout: ui.layout,
                                                    hasImages: hasImages, tabBarEdited: tabBarEdited)
            list.commandsLead = true
        } else {
            (list.commands, list.commandsLead) = CommandList.matches(query, in: model, tabShown: tabShown,
                                                                     layout: ui.layout, hasImages: hasImages, tabBarEdited: tabBarEdited)
            list.provided = CommandList.providedMatches(query, limit: list.commandsLead ? CommandList.leadingLimit : CommandList.mixedLimit)
            // D17.1b: a GitHub link pasted here leads with Bring in from herdr for that repo; ↵ opens the sheet with it.
            if let repo = HerdrBringIn.gitHubRepo(query), let entry = CommandList.entry(for: .modsBring),
               CommandList.available(entry, in: model, layout: ui.layout) {
                list.commands.removeAll { $0.name == .modsBring }
                list.commands.insert(CommandItem(name: .modsBring, title: "Import · \(repo)", section: entry.section,
                                                 target: .none), at: 0)
                list.commandsLead = true
            }
        }
        return list
    }

    /// The field's placeholder: a second step's question, ⌘K's or ⇧⌘F's.
    static func placeholder(_ ui: WorkspaceUI, sessions: Bool = Unfinished.shows(.sessionSearch)) -> String {
        if let pick = ui.searchStep?.pick { return pick.prompt }
        if ui.searchCommands { return "Search or type a command" }
        return sessions ? "Search tabs, projects and sessions" : "Search tabs and projects"
    }

    /// A second step's section label: "Tabs in core-api", "Groups in core-api", "Colors", "Sidebar".
    static func choicesTitle(_ step: CommandItem, model: any WorkspaceReading) -> String {
        let project = model.selectedProject?.name ?? ""
        switch step.pick {
        case .otherTab, .peekTab: return "Tabs in \(project)"
        case .scroll: return "Terminal"
        case .group: return "Groups in \(project)"
        case .tint, .projectColor: return "Colors"
        case .sidebarMode, .allSort, nil: return "Sidebar"
        case .yoursView: return "Mods"
        case .yoursPlace: return "Move to"
        case .appearance: return "Appearance"
        case .theme: return "Themes"
        case .snoozeTime: return "Snooze"
        case .snoozedTab: return "Snoozed"
        }
    }

    /// The highlighted row, the selection clamped to what is listed; nil when nothing is.
    static func selected(in list: PanelList, ui: WorkspaceUI) -> PanelRow? {
        let order = list.order
        guard !order.isEmpty else { return nil }
        return order[min(max(ui.searchSelection, 0), order.count - 1)]
    }

    /// ↑ ↓: the highlight moves through the rows in order, stopping at both ends. Each key lists once.
    static func move(_ step: Int, model: any WorkspaceReading, ui: WorkspaceUI) {
        ui.keyboardNavigatedAt = Date()
        let count = list(model: model, ui: ui).order.count
        let next = min(max(ui.searchSelection + step, 0), max(count - 1, 0))
        guard next != ui.searchSelection else { return }
        withAnimation(Motion.hover) { ui.searchSelection = next }
    }

    /// ↵: opens the highlighted result, runs the highlighted action or picks the highlighted target. Nothing listed,
    /// nothing happens.
    static func openSelected(actions: CoralActions, ui: WorkspaceUI, menus: TabMenus) {
        let list = list(model: actions.workspace, ui: ui)
        switch selected(in: list, ui: ui) {
        case .result(let result): open(result, actions: actions, ui: ui, menus: menus)
        #if CORAL_MEMORY
        case .memoryNote(let id):
            guard let hit = list.memoryNotes.first(where: { $0.id == id }) else { return }
            openMemoryNote(hit, ui: ui)
        case .memorySession(let id):
            guard let hit = list.memorySessions.first(where: { $0.id == id }) else { return }
            openMemorySession(hit, ui: ui, query: ui.searchQuery)
        #endif
        case .command(let name):
            guard let item = list.commands.first(where: { $0.name == name }) else { return }
            run(item, actions: actions, ui: ui)
        case .provided(let key): runProvided(key, actions: actions, ui: ui)
        case .choice(let id): choose(id, actions: actions, ui: ui)
        case nil: return
        }
    }

    #if CORAL_MEMORY
    static func openMemoryNote(_ hit: MemoryQuickSearch.NoteHit, ui: WorkspaceUI) {
        ui.closeSearch(refocus: false)
        MemoryPageModel.shared.prepareQuickSearchFile(hit.path)
        SettingsWindowController.shared.show(page: .memory)
        Task { @MainActor in
            await MemoryPageModel.shared.openFileFromQuickSearch(hit.path)
        }
    }

    static func openMemorySession(_ hit: MemoryQuickSearch.PastSessionHit, ui: WorkspaceUI, query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQuery = trimmed.isEmpty ? hit.summary : trimmed
        ui.closeSearch(refocus: false)
        MemoryPageModel.shared.prepareQuickSearchQuery(effectiveQuery)
        SettingsWindowController.shared.show(page: .memory)
        Task { @MainActor in
            await MemoryPageModel.shared.openQueryFromQuickSearch(effectiveQuery)
        }
    }
    #endif

    /// ⌘↵ on a session: "Resume in a new tab" comes with real sessions.
    static func resumeSelected(model: any WorkspaceReading, ui: WorkspaceUI, menus: TabMenus) {
        guard case .result(.session) = selected(in: list(model: model, ui: ui), ui: ui) else { return }
        menus.notInBuild()
    }

    /// ⌫ on an empty field in a second step goes back to the list it came from. False: the key types as usual.
    static func stepBack(ui: WorkspaceUI) -> Bool {
        guard ui.searchStep != nil, ui.searchQuery.isEmpty else { return false }
        ui.setSearchStep(nil)
        return true
    }

    /// Runs an action from ⌘K for the open tab, through the dispatcher; one that needs a target opens its second
    /// step instead. The box closes first, so what the action opens (a rename's field, the composer, a sheet) gets
    /// the keyboard.
    static func run(_ item: CommandItem, actions: CoralActions, ui: WorkspaceUI) {
        if item.pick != nil {
            ui.setSearchStep(item)
            return
        }
        // D17.1b: the pasted link goes into the sheet's field; nothing is fetched before its Next.
        if item.name == .modsBring, HerdrBringIn.gitHubRepo(ui.searchQuery) != nil {
            let link = ui.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            return finish(item, .herdrBring(link), actions: actions, ui: ui)
        }
        guard let action = CommandList.action(item, in: actions.workspace) else { return }
        finish(item, action, actions: actions, ui: ui)
    }

    /// A provider's row (docs/39 section 10.2): the box closes, the command goes to its mod, and the terminal gets the
    /// keyboard back.
    static func runProvided(_ key: String, actions: CoralActions, ui: WorkspaceUI) {
        ui.closeSearch(refocus: false)
        CommandList.runProvided(key)
        ui.focusTerminal()
    }

    /// A second step's target was picked: its action runs with it.
    static func choose(_ choice: String, actions: CoralActions, ui: WorkspaceUI) {
        guard let step = ui.searchStep,
              let action = CommandList.action(step, choice: choice, in: actions.workspace) else { return }
        finish(step, action, actions: actions, ui: ui)
    }

    /// The box closes without taking the keyboard back, the action runs, and the terminal gets the keyboard unless
    /// what the action opened took it. Only an action that ran counts toward the suggestions.
    private static func finish(_ item: CommandItem, _ action: CoralAction, actions: CoralActions, ui: WorkspaceUI) {
        ui.closeSearch(refocus: false)
        let ran = actions.perform(action)
        if ran { ui.countCommandUse(item.name) }
        if !ran || !CommandList.takesFocus(item.name) { ui.focusTerminal() }
    }

    /// A tab opens in place of what showed; a project becomes the open one; a session line opens its tab while
    /// that tab is still there, or for a closed session says it isn't in this build and the box stays.
    static func open(_ result: SearchResult, actions: CoralActions, ui: WorkspaceUI, menus: TabMenus) {
        let model = actions.workspace
        switch result {
        case .tab(let id):
            openTab(id, actions: actions, ui: ui)
        case .project(let id):
            ui.closeSearch()
            actions.perform(.projectSwitch(id))
        case .session(let id):
            guard let tabID = model.sessionHits.first(where: { $0.id == id })?.tabID,
                  model.tabs.contains(where: { $0.id == tabID }) else {
                menus.notInBuild()
                return
            }
            openTab(tabID, actions: actions, ui: ui)
        }
    }

    private static func openTab(_ id: String, actions: CoralActions, ui: WorkspaceUI) {
        ui.closeSearch()
        ui.hideHome()
        actions.perform(.tabFocus(id))
        ui.focusOpened(id, model: actions.workspace)
    }

    // MARK: Bold matches

    /// The text with every case- and diacritic-insensitive match of the trimmed query bold. Matches never
    /// overlap: the next one is looked for from the end of the last.
    static func highlight(_ text: String, query: String) -> AttributedString {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return AttributedString(text) }
        var out = AttributedString()
        var from = text.startIndex
        while from < text.endIndex,
              let match = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive],
                                     range: from..<text.endIndex), !match.isEmpty {
            out += AttributedString(text[from..<match.lowerBound])
            var bold = AttributedString(text[match])
            bold.inlinePresentationIntent = .stronglyEmphasized
            out += bold
            from = match.upperBound
        }
        out += AttributedString(text[from...])
        return out
    }
}

// MARK: Pieces

/// A section: its 11pt label, then its rows.
private struct ResultSection<Content: View>: View {
    let title: String
    let first: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .padding(.leading, 4)
                .padding(.top, first ? 4 : 10)
                .padding(.bottom, 2)
            content()
        }
        .transition(.opacity)
    }
}

/// One result: moving the pointer over it makes it the highlighted one; the highlight slides from row to row.
/// A row that only slides under a still pointer (the list scrolling for ↑ ↓) leaves it alone.
private struct ResultRow<Content: View>: View {
    let index: Int
    let ui: WorkspaceUI
    let selection: Namespace.ID
    /// False with Reduce Motion: the highlight fades instead of sliding.
    let morph: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    /// Where the pointer last was over this row, so a redraw at the same spot isn't a move.
    @State private var lastHover: CGPoint?

    var body: some View {
        let selected = ui.searchSelection == index
        Button(action: action) {
            content()
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if selected {
                        if morph {
                            RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.06))
                                .matchedGeometryEffect(id: "selection", in: selection)
                        } else {
                            RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.06))
                                .transition(.opacity)
                        }
                    }
                }
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                guard location != lastHover else { return }
                lastHover = location
                guard ui.hoverMaySelect, ui.searchSelection != index else { return }
                withAnimation(Motion.hover) { ui.searchSelection = index }
            case .ended:
                lastHover = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A tab: its mark, the title with the matches bold, and a second line.
private struct TabResultRow: View {
    let tab: TabItem
    let line: String
    let query: String

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(SearchPanel.highlight(tab.title, query: query))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(line)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A project: its tile, the name with the matches bold, and ⌃1 to ⌃9 at the end.
private struct ProjectResultRow: View {
    let project: Project
    /// Its place in the project list, for the ⌃ key.
    let index: Int?
    let query: String

    var body: some View {
        HStack(spacing: 10) {
            ProjectTile(project: project, size: 20, radius: 6)
            Text(SearchPanel.highlight(project.name, query: query))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let index, index < 9 {
                Keycap("⌃\(index + 1)")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A line said in a session: the line in quotes with the matches bold, then where and when.
private struct SessionResultRow: View {
    let hit: SessionHit
    let projectName: String
    let query: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(.terminal, size: 15)
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 20, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(AttributedString("“") + SearchPanel.highlight(hit.text, query: query) + AttributedString("”"))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(projectName) · \(PreviewPolicy.agentWord(hit.agentName)) · \(hit.when)")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The rows, growing up to `maxHeight`, then scrolling. The highlighted result stays in view.
private struct ResultsList<Content: View>: View {
    let maxHeight: CGFloat
    let target: PanelRow?
    @ViewBuilder let content: () -> Content

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let scrolls = contentHeight > maxHeight
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) { content() }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollDisabled(!scrolls)
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .frame(height: scrolls ? maxHeight : nil)
            .fixedSize(horizontal: false, vertical: !scrolls)
            .onChange(of: target) { _, target in
                guard scrolls, let target else { return }
                withAnimation(Motion.hover) { proxy.scrollTo(target) }
            }
        }
    }
}

// MARK: ⌘K's actions (P0.2)

/// One row of the box, in the order ↑ ↓ and ↵ go through.
enum PanelRow: Hashable {
    case result(SearchResult)
    #if CORAL_MEMORY
    case memoryNote(String)
    case memorySession(String)
    #endif
    case command(CoralAction.Name)
    /// A provider's row, by `ProvidedRow.key`.
    case provided(String)
    /// A second step's target, by its argument.
    case choice(String)
}

/// What the box lists.
struct PanelList: Equatable {
    var results = SearchResults()
    #if CORAL_MEMORY
    var memoryNotes: [MemoryQuickSearch.NoteHit] = []
    var memorySessions: [MemoryQuickSearch.PastSessionHit] = []
    var memoryRowCount: Int { memoryNotes.count + memorySessions.count }
    #endif
    var commands: [CommandItem] = []
    /// A provider's rows the query names, after the actions (docs/39 section 10.2).
    var provided: [ProvidedRow] = []
    var commandCount: Int { commands.count + provided.count }
    /// The actions list before the results.
    var commandsLead = false
    /// The action a second step picks for, and its targets; the results and actions aren't listed then.
    var step: CommandItem?
    var choices: [CommandChoice] = []

    var order: [PanelRow] {
        if step != nil { return choices.map { .choice($0.id) } }
        let commands = commands.map { PanelRow.command($0.name) } + provided.map { PanelRow.provided($0.key) }
        #if CORAL_MEMORY
        let memRows = memoryNotes.map { PanelRow.memoryNote($0.id) } + memorySessions.map { PanelRow.memorySession($0.id) }
        let results = results.order.map(PanelRow.result) + memRows
        #else
        let results = results.order.map(PanelRow.result)
        #endif
        return commandsLead ? commands + results : results + commands
    }

    var isEmpty: Bool { order.isEmpty }
}

#if CORAL_MEMORY
private struct MemoryNoteResultRow: View {
    let hit: MemoryQuickSearch.NoteHit
    let query: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(.brain, size: 15)
                .foregroundStyle(Theme.coral)
                .frame(width: 20, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(SearchPanel.highlight(hit.cleanLine, query: query))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(hit.projectLabel)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MemorySessionResultRow: View {
    let hit: MemoryQuickSearch.PastSessionHit
    let query: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(.terminal, size: 15)
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 20, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(SearchPanel.highlight(hit.summary, query: query))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(hit.projectLabel) \u{00B7} \(hit.agent) \u{00B7} \(hit.when)")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif

/// The action a second step picks for, in the field before the text (Figma A3).
private struct StepChip: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.coralText)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.coralWashBottom))
            .accessibilityLabel("\(title), step 2")
    }
}

/// An action: a plain glyph (never an agent mark, so it can't pass for a tab), the title with the matches bold, its
/// section while typing, and its keys.
private struct CommandRow: View {
    let title: String
    let section: String
    /// It opens a second step ("…" after the title).
    let picks: Bool
    let icon: HugeIcon
    let keys: String?
    let query: String

    init(item: CommandItem, keys: String?, query: String) {
        self.init(title: item.title, section: item.section, picks: item.pick != nil, icon: Self.icon(item), keys: keys, query: query)
    }

    init(title: String, section: String, picks: Bool, icon: HugeIcon, keys: String?, query: String) {
        self.title = title
        self.section = section
        self.picks = picks
        self.icon = icon
        self.keys = keys
        self.query = query
    }

    var body: some View {
        HStack(spacing: 10) {
            Icon(icon, size: 15)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 20, height: 20)
            Text(SearchPanel.highlight(title, query: query) + (picks ? "…" : ""))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if !query.isEmpty {
                Text(section)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let keys { Keycap(keys) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, "action", keys].compactMap { $0 }.joined(separator: ", "))
    }

    static func icon(_ item: CommandItem) -> HugeIcon {
        if item.title.hasPrefix("New") { return .plus }
        switch item.section {
        case "Agents": return .asterisk
        case "Tabs": return .terminal
        case "Groups": return .unfoldMore
        case "Split": return .dashboardSquare
        default: return .sidebarLeft
        }
    }
}

/// A second step's target: a tab with its mark, a group, a color with its dot, a sidebar order.
private struct ChoiceRow: View {
    let choice: CommandChoice
    let pick: CommandPick?
    let tab: TabItem?
    let query: String

    var body: some View {
        HStack(spacing: 10) {
            if let tab {
                AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 20)
            } else if pick == .tint, let tint = GroupTint(rawValue: choice.id) {
                Circle()
                    .fill(tint.rgb.map { Color(rgb: $0) } ?? Theme.textTertiary.opacity(0.4))
                    .frame(width: 10, height: 10)
                    .frame(width: 20, height: 20)
            } else if pick == .projectColor, let color = ProjectColor(rawValue: choice.id) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(rgb: color.rgb))
                    .frame(width: 12, height: 12)
                    .frame(width: 20, height: 20)
            } else {
                Icon(pick == .group ? .unfoldMore : .sidebarLeft, size: 15)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(SearchPanel.highlight(choice.title, query: query))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let detail = choice.detail {
                    Text(detail)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
