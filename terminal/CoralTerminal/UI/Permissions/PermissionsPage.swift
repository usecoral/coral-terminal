import SwiftUI

/// The permissions page (I2, Figma C2, C2b, C2c): who may use one connection, and for a tool, which of its
/// actions. One "Can use" switch per agent, the actions' checkboxes under it, and a New agents column for the
/// agents started later. Opened from a Connections row (C1) or a "Can reach" row (C3); takes the canvas.
/// Every switch writes through `PermissionsStore` at once and is read back from it. A secret's page (C2d) has
/// one "Can see" switch per agent and terminal, Edit value (C2e) and Remove (C2f) through `ShellSecretsCenter`,
/// and once removed, Put it back (C2g).
struct PermissionsPage: View {
    let model: any WorkspaceReading
    let ui: WorkspaceUI
    let project: Project
    let itemID: String

    /// The read-only fold is open.
    @State private var foldOpen = false
    /// The sheet over a secret's page (C2e, C2f).
    @State private var sheet: SecretSheet?
    /// What the last Put it back said, when it didn't go through.
    @State private var putBackError: ShellSecretsError?
    /// A secret just put back that the last check didn't have: shown as set until the next check has it.
    @State private var putBack: ConnectionItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var connections: ConnectionsStore { ui.connections }
    /// The sample's own store while the sample connections show, however they were turned on.
    private var permissions: PermissionsStore { PermissionsStore.store(sample: sample) }
    private var lists: ToolListCenter { ToolListCenter.app }
    /// The sample's secrets stand in while the sample connections show, so the sample never touches a file.
    private var secrets: ShellSecretsCenter { ShellSecretsCenter.center(sample: sample) }
    /// The sample's lists, approvals and switches stand in while the sample connections show.
    private var sample: Bool { connections.source is SampleConnections }

    var body: some View {
        let report = connections.mayCheck ? connections.report(for: project.path) : nil
        // The secrets Coral removed show too, as removed (C2g).
        let items = report.map { ConnectionWords.withRemoved($0.items, removed: secrets.removed, readAt: $0.startedAt) }
        let item = items.flatMap { items in items.first { $0.id == itemID } ?? putBack.flatMap { $0.id == itemID ? $0 : nil } }
        ZStack(alignment: .top) {
            page(item, report: report)
            sheetLayer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .animation(Motion.standard, value: sheet)
        .task(id: "\(project.path)|\(report?.checkedAt.timeIntervalSince1970 ?? 0)") {
            if connections.mayCheck, report == nil { connections.check(project.path) }
            guard let report else { return }
            let servers = Set(report.items.filter { $0.kind == .tool }.map(\.name))
            lists.load(project: project.path, servers: servers, sample: sample)
            if sample { Self.seedSample(project: project, tabs: model.sidebarOrder(project.id), servers: servers) }
            // The next check has the secret put back: it shows from there.
            if putBack != nil, report.items.contains(where: { $0.id == itemID }) { putBack = nil }
        }
        .task(id: "\(itemID)|\(sample)|\(report == nil)") {
            guard let name = secretName else { return }
            await secrets.refresh(name)
            #if DEBUG
            // After the check, so a sample removal reads as newer than it.
            if report != nil { runSampleDemo(name) }
            #endif
        }
    }

    /// The secret's name on a secret's page.
    private var secretName: String? {
        itemID.hasPrefix("secret:") ? String(itemID.dropFirst("secret:".count)) : nil
    }

    private func page(_ item: ConnectionItem?, report: ConnectionsReport?) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                BackLink { ui.hideConnectionDetail() }
                    .padding(.leading, 20)
                    .padding(.top, 13)
                    .padding(.bottom, 14)
                Group {
                    if let item {
                        content(item)
                            .transition(.opacity)
                    } else {
                        Text(report == nil ? "Checking" : "\(project.name) no longer has this connection.")
                            .font(TypeScale.body)
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.top, 4)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(Motion.standard, value: item == nil)
        }
        .scrollIndicators(.automatic)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The sample's switches go to `PermissionsStore.sample`, in memory only, so they never reach the real
    /// `permissions.json`. Once per project and run.
    @MainActor private static var seeded: Set<String> = []

    private static func seedSample(project: Project, tabs: [TabItem], servers: Set<String>) {
        guard !seeded.contains(project.path) else { return }
        seeded.insert(project.path)
        SamplePermissions.seed(PermissionsStore.sample, project: project.path, tabs: tabs, servers: servers)
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ item: ConnectionItem) -> some View {
        if item.kind == .secret {
            secretContent(item)
        } else {
            connectionContent(item)
        }
    }

    @ViewBuilder
    private func connectionContent(_ item: ConnectionItem) -> some View {
        let columns = PermissionsPageModel.columns(item: item, tabs: model.sidebarOrder(project.id))
        let list = item.kind == .tool ? lists.list(project: project.path, server: item.name, sample: sample) : nil
        let approval = lists.approval(project: project.path, server: item.name, sample: sample)
        let status = PermissionsPageModel.status(
            list: list, approved: approval?.approved ?? true,
            askDismissed: lists.isDismissed(project: project.path, server: item.name, sample: sample),
            phase: lists.phase(project: project.path, server: item.name, sample: sample))
        let rows = list.flatMap { $0.needsLogin ? nil : $0 }
            .map { PermissionsPageModel.rows($0.actions, labels: sample ? SamplePermissions.labels[item.name] ?? [] : []) }
            ?? []
        let targets = [PermissionsPageModel.mainTarget(item)]
            + rows.flatMap { row in row.names.map { PermissionTarget.action(server: item.name, name: $0) } }

        VStack(alignment: .leading, spacing: 16) {
            titleRow(item, list: list, rows: rows, status: status, approval: approval)
            grid(item, columns: columns, rows: rows, status: status, approval: approval)
            writeError(permissions.lastWriteError)
            legend(legendLines(item, columns: columns, targets: targets))
            footer(item, rows: rows)
            whereFound(item)
                .padding(.top, 8)
        }
        .animation(Motion.standard, value: permissions.lastWriteError)
    }

    /// The lines under the grid, from what each column's cells say (`mark`).
    private func legendLines(_ item: ConnectionItem, columns: [PermissionsColumn],
                             targets: [PermissionTarget]) -> [LegendLine] {
        let marks = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, mark($0, targets: targets)) })
        let waiting = Set(columns.filter { marks[$0.id]?.nextStart == true }.map(\.id))
        let unguarded = Set(columns.filter { column in
            guard case .agent(let id) = column.column else { return false }
            return waiting.contains(column.id) && !permissions.isGuarded(agent: id, project: project.path)
        }.map(\.id))
        let unenforced = Set(columns.filter { marks[$0.id]?.none == true }.map(\.id))
        var lines = PermissionsPageModel.legend(item, columns: columns, waiting: waiting, unguarded: unguarded,
                                                unenforced: unenforced)
        if let locked = lockedLine(item, targets: targets) { lines.append(locked) }
        return lines
    }

    /// F.8: what a source the person can't change turned off on this page, by row title. The same for every
    /// column, so New agents' switches say it.
    private func lockedLine(_ item: ConnectionItem, targets: [PermissionTarget]) -> LegendLine? {
        let effective = permissions.effectiveRules(.newAgents, project: project.path)
        var names: [String] = []
        var source: RuleSource?
        for target in targets {
            guard let by = effective.lockedBy(target) else { continue }
            source = RuleSource.strongest([source, by].compactMap { $0 })
            switch target {
            case .action(_, let name): names.append((sample ? Self.sampleTitles[name] : nil) ?? name)
            default: names.append(item.kind == .login ? PermissionsPageModel.cliName(item) : item.name)
            }
        }
        var seen = Set<String>()
        names = names.filter { seen.insert($0).inserted }
        return PermissionsPageModel.lockedLine(names: names, source: source, everything: effective.blocksEverything)
    }

    /// The sample's plain words for its actions, by action name.
    @MainActor private static let sampleTitles: [String: String] = {
        var titles: [String: String] = [:]
        for labels in SamplePermissions.labels.values {
            for label in labels { for name in label.names { titles[name] = label.title } }
        }
        return titles
    }()

    // MARK: Title

    private func titleRow(_ item: ConnectionItem, list: ToolList?, rows: [PermissionsActionRow],
                          status: ToolListStatus, approval: ToolApproval.Server?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.diffAddedFill)
                .frame(width: 36, height: 36)
                .overlay {
                    Text(item.initial)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.diffAdded)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let flag = item.flag { FlagPill(flag: flag, size: 10.5) }
                }
                Text(PermissionsPageModel.subtitle(item, rowCount: list.map { $0.needsLogin ? nil : rows.count } ?? nil))
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            if item.kind == .tool {
                listSide(item, list: list, status: status, approval: approval)
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard, value: status)
    }

    /// Right of the title: where the list came from and Refresh, or why there's none.
    @ViewBuilder
    private func listSide(_ item: ConnectionItem, list: ToolList?, status: ToolListStatus,
                          approval: ToolApproval.Server?) -> some View {
        let canList = sample || approval?.lister != nil
        HStack(spacing: 10) {
            switch status {
            case .listed, .refreshing:
                if let list {
                    TimelineView(.everyMinute) { context in
                        sideText(PermissionsPageModel.listedLine(list, agentName: listedFrom(list),
                                                                 now: context.date))
                    }
                } else {
                    sideText("Listing actions")
                }
                if canList { SmallButton(title: "Refresh", busy: status == .refreshing) { refresh(item) } }
            case .failed:
                sideText("Couldn't list them")
                if canList { SmallButton(title: "Refresh") { refresh(item) } }
            case .notListed:
                sideText("Not listed yet")
                if canList {
                    SmallButton(title: "List") {
                        if approval?.approved == false {
                            withAnimation(Motion.standard) {
                                lists.setDismissed(false, project: project.path, server: item.name, sample: sample)
                            }
                        } else {
                            refresh(item)
                        }
                    }
                }
            case .needsLogin:
                let agent = list.map { PermissionsPageModel.lister($0.source).displayName } ?? "Claude Code"
                sideText("Log in to \(item.name) in \(agent) to list its actions")
                if canList { SmallButton(title: "Refresh") { refresh(item) } }
            case .ask:
                EmptyView()
            }
        }
    }

    private func sideText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textTertiary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
    }

    /// The sample names the tab whose session saved the list; a real list says which agent kind.
    private func listedFrom(_ list: ToolList) -> String? {
        sample && list.source == .claudeSession ? SamplePermissions.listedFrom : nil
    }

    /// `consentedTo`: the digest of the start the ask showed, when the user said List actions.
    private func refresh(_ item: ConnectionItem, consentedTo: String? = nil) {
        lists.refresh(project: project.path, server: item.name, sample: sample, consentedTo: consentedTo)
    }

    // MARK: Grid

    private func grid(_ item: ConnectionItem, columns: [PermissionsColumn], rows: [PermissionsActionRow],
                      status: ToolListStatus, approval: ToolApproval.Server?) -> some View {
        let main = PermissionsPageModel.mainTarget(item)
        let isTool = item.kind == .tool
        let folded = PermissionsPageModel.fold(rows, open: foldOpen)
        var gridRows: [PermissionsGridRow] = [.head, .main]
        if isTool {
            gridRows += folded.shown.map { .action($0) }
            if !folded.folded.isEmpty { gridRows.append(.more(folded.folded)) }
        }
        return PermissionsGrid(
            rows: gridRows, columns: columns, ask: status == .ask ? askRow(item, approval: approval) : nil,
            label: { row in AnyView(label(row, item: item)) },
            cell: { row, column in AnyView(cell(row, column: column, item: item, main: main)) })
            .animation(Motion.standard, value: foldOpen)
            .animation(Motion.standard, value: rows.map(\.id))
    }

    @ViewBuilder
    private func label(_ row: PermissionsGridRow, item: ConnectionItem) -> some View {
        switch row {
        case .head:
            VStack(alignment: .leading, spacing: 2) {
                Text(item.kind == .tool ? "What it can do" : item.kind == .secret ? "Who can see it" : "Who can use it")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                Text(item.kind == .tool ? "The risky ones first" : "Agents and terminals in \(project.name)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary.opacity(0.8))
            }
            .fixedSize(horizontal: false, vertical: true)
        case .main:
            let name = item.kind == .login ? PermissionsPageModel.cliName(item) : item.name
            VStack(alignment: .leading, spacing: 2) {
                Text("\(item.kind == .secret ? "Can see" : "Can use") \(name)")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(item.kind == .tool ? "Off locks every action below for that agent"
                     : item.kind == .secret ? "Off starts that agent without it"
                     : "Off stops the \(name) command for that agent")
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textTertiary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .action(let action):
            VStack(alignment: .leading, spacing: 2) {
                // The pill beside the name when both fit, else under it, so the name never wraps for it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        actionTitle(action)
                            .fixedSize()
                        if action.production { FlagPill(flag: .production, size: 10.5) }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        actionTitle(action)
                            .fixedSize(horizontal: false, vertical: true)
                        if action.production { FlagPill(flag: .production, size: 10.5) }
                    }
                }
                if action.title != nil {
                    Text(action.names.joined(separator: " · "))
                        .font(TypeScale.mono(11))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        case .more(let hidden):
            Button {
                withAnimation(Motion.standard) { foldOpen = true }
            } label: {
                // One text, so a narrow column wraps it as a sentence with Show right after the last word. The
                // non-breaking hyphen and space keep "read-only" and "Show ›" whole.
                (Text("\(hidden.count) more read\u{2011}only actions")
                    .font(.system(size: 12.5))
                 + Text("  Show\u{00A0}\u{203A}")
                    .font(.system(size: 12, weight: .medium)))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Show \(hidden.count) more read-only actions")
        }
    }

    @ViewBuilder
    private func actionTitle(_ action: PermissionsActionRow) -> some View {
        if let title = action.title {
            Text(title)
                .font(TypeScale.rowTitle)
                .foregroundStyle(Theme.textPrimary)
        } else {
            Text(action.names.joined(separator: " · "))
                .font(TypeScale.mono(12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
        }
    }

    @ViewBuilder
    private func cell(_ row: PermissionsGridRow, column: PermissionsColumn, item: ConnectionItem,
                      main: PermissionTarget) -> some View {
        let columnRules = rules(column)
        switch row {
        case .head:
            ColumnHead(column: column)
        case .main:
            let on = columnRules.allows(main)
            let locked = columnRules.lockedBy(main)
            let mark = mark(column, targets: [main])
            VStack(spacing: 6) {
                SwitchControl(on: on, enabled: PermissionsPageModel.mainEnabled(column) && locked == nil,
                              label: mainLabel(item) + ", \(column.name), \(column.subtitle)",
                              hint: locked.map(PermissionsPageModel.lockText)) {
                    write(main, on: !on, column: column)
                }
                if let locked {
                    LockMark(source: locked)
                } else if item.kind != .tool, let strength = PermissionsPageModel.strength(item, column: column) {
                    StrengthTag(strength: mark.none ? .none : strength, size: 10)
                } else if mark.none {
                    StrengthTag(strength: .none, size: 10)
                        .transition(.opacity)
                }
                if mark.nextStart { NextStartMark() }
            }
        case .action(let action):
            checkCell(names: action.names, title: action.title ?? action.names.joined(separator: ", "),
                      column: column, rules: columnRules, item: item)
        case .more(let hidden):
            checkCell(names: hidden.flatMap(\.names), title: "\(hidden.count) more read-only actions",
                      column: column, rules: columnRules, item: item)
        }
    }

    /// "Can use supabase", "Can use vercel", "Can see GEMINI_API_KEY".
    private func mainLabel(_ item: ConnectionItem) -> String {
        switch item.kind {
        case .tool: "Can use \(item.name)"
        case .login: "Can use \(PermissionsPageModel.cliName(item))"
        case .secret: "Can see \(item.name)"
        }
    }

    private func checkCell(names: [String], title: String, column: PermissionsColumn, rules: EffectiveRules,
                           item: ConnectionItem) -> some View {
        let state = PermissionsPageModel.checkState(rules, server: item.name, names: names)
        let targets = names.map { PermissionTarget.action(server: item.name, name: $0) }
        let locked = PermissionsPageModel.lockedBy(rules, targets: targets)
        let enabled = PermissionsPageModel.actionsEnabled(rules, server: item.name) && locked == nil
        // A locked checkbox has no mark: the tool's switch above, or the lock, carries it.
        let mark = enabled ? mark(column, targets: targets) : CellMark()
        return VStack(spacing: 6) {
            CheckBox(state: state, enabled: enabled, label: "\(title), \(column.name), \(column.subtitle)",
                     hint: locked.map(PermissionsPageModel.lockText)) {
                // A box with some actions locked changes only the person's own.
                let on = PermissionsPageModel.checkboxTurnsOn(rules, server: item.name, names: names)
                for target in targets where rules.lockedBy(target) == nil { write(target, on: on, column: column) }
            }
            if let locked { LockMark(source: locked) }
            if mark.none { StrengthTag(strength: .none, size: 10).transition(.opacity) }
            if mark.nextStart { NextStartMark() }
        }
    }

    // MARK: Ask (C2c)

    /// The ask shows exactly what Coral would start: the command as written with every arg (a possible secret
    /// as dots) and the env's names. A config Coral won't start from here gets no button.
    private func askRow(_ item: ConnectionItem, approval: ToolApproval.Server?) -> AnyView {
        let agent = (approval?.lister ?? .claudeCode).displayName
        let launch = approval?.project?.launch
        let changed = lists.hasChanged(project: project.path, server: item.name, sample: sample)
        return AnyView(HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(launch == nil ? "Coral can't list this one" : "List \(item.name)'s actions?")
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                if let launch {
                    if changed {
                        Text("It changed since you looked. Check it again.")
                            .font(TypeScale.rowSubtitle)
                            .foregroundStyle(Theme.needsText)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    (Text("Coral starts it once, as \(agent) would:  ")
                        .font(TypeScale.rowSubtitle)
                        .foregroundColor(Theme.textTertiary)
                     + Text(launch.shownCommand)
                        .font(TypeScale.mono(11.5))
                        .foregroundColor(Theme.textStrong))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .contentTransition(.opacity)
                    if let env = launch.shownEnv {
                        Text(env)
                            .font(TypeScale.mono(11.5))
                            .foregroundStyle(Theme.textStrong)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .transition(.opacity)
                    }
                } else {
                    Text("\(agent) would start it with more than Coral can show here.")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .animation(Motion.standard, value: changed)
            .animation(Motion.standard, value: launch)
            Spacer(minLength: 8)
            if let launch {
                SmallButton(title: "Not now") {
                    withAnimation(Motion.standard) {
                        lists.setDismissed(true, project: project.path, server: item.name, sample: sample)
                    }
                }
                CoralSmallButton(title: "List actions") { refresh(item, consentedTo: launch.digest) }
            }
        }
        .padding(.leading, 40)
        .padding(.trailing, 24)
        .padding(.vertical, 18))
    }

    // MARK: Under the grid

    /// A switch that couldn't be saved: one small line, gone with the next change that goes through.
    @ViewBuilder
    private func writeError(_ text: String?) -> some View {
        if let text {
            Text(text)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.needsText)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    @ViewBuilder
    private func legend(_ lines: [LegendLine]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines, id: \.text) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        switch line.tag {
                        case .strength(let strength): StrengthTag(strength: strength, size: 10.5)
                        case .nextStart: NextStartTag()
                        case .locked(let source): LockTag(source: source)
                        }
                        Text(line.text)
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                    }
                    .transition(.opacity)
                }
            }
            .animation(Motion.standard, value: lines)
        }
    }

    @ViewBuilder
    private func footer(_ item: ConnectionItem, rows: [PermissionsActionRow]) -> some View {
        let text: String? = item.kind == .login
            ? "Coral never copies the login. Production deploys still ask first."
            : PermissionsPageModel.showsProduction(item, rows: rows)
                ? "Production steps still ask first, even when checked." : nil
        if let text {
            Text(text)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func whereFound(_ item: ConnectionItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Where Coral found it")
                .font(TypeScale.section)
                .foregroundStyle(Theme.textTertiary)
            ForEach(item.foundIn, id: \.self) { line in
                Text(line)
                    .font(line.hasPrefix("~") || line.hasPrefix("/") ? TypeScale.mono(11) : TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            // A secret lives in the terminal settings: open them there (T1).
            if item.kind == .secret {
                TerminalSettingsLink(title: "Open in Terminal settings") {
                    ui.showConnectionDetail(TerminalSettingsPageModel.pageID)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: Secret (C2d to C2g)

    /// A secret's page: who can see it, Edit value and Remove while Coral can change its line (C2d), and once
    /// removed, the banner with Put it back over the dimmed grid (C2g).
    @ViewBuilder
    private func secretContent(_ item: ConnectionItem) -> some View {
        let columns = PermissionsPageModel.columns(item: item, tabs: model.sidebarOrder(project.id))
        let target = PermissionsPageModel.mainTarget(item)
        let state = secrets.state(item.name)
        VStack(alignment: .leading, spacing: 16) {
            secretTitle(item, state: item.removed ? nil : state)
            if item.removed {
                removedBanner(item)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            PermissionsGrid(
                rows: [.head, .main], columns: columns, ask: nil,
                label: { row in AnyView(label(row, item: item)) },
                cell: { row, column in AnyView(cell(row, column: column, item: item, main: target)) })
                .opacity(item.removed ? 0.45 : 1)
                .disabled(item.removed)
            writeError(permissions.lastWriteError)
            legend(legendLines(item, columns: columns, targets: [target]))
            Text("Coral never shows the value.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            whereFound(item)
                .padding(.top, 8)
        }
        .animation(Motion.standard, value: item.removed)
        .animation(Motion.standard, value: state)
        .animation(Motion.standard, value: permissions.lastWriteError)
    }

    /// The `$` tile, the name in mono with its Secret pill, what it is; Edit value and Remove when Coral can
    /// change its line, else why not. `state` nil: removed, or not looked up yet.
    private func secretTitle(_ item: ConnectionItem, state: ShellSecretState?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.diffAddedFill)
                .frame(width: 36, height: 36)
                .overlay {
                    Text("$")
                        .font(TypeScale.mono(14, weight: .semibold))
                        .foregroundStyle(Theme.diffAdded)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(TypeScale.mono(15, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    FlagPill(flag: .secret, size: 10.5)
                }
                Text(PermissionsPageModel.secretSubtitle(item))
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                if case .notEditable(let reason) = state {
                    Text(reason)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(reason)
                        .transition(.opacity)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            if case .editable(let line) = state {
                HStack(spacing: 8) {
                    SmallButton(title: "Edit value") { open(.replace(line)) }
                    SmallButton(title: "Remove", tint: Theme.diffRemoved) { open(.remove(line)) }
                }
                .transition(.opacity)
            }
        }
    }

    /// C2g's banner: what removing did, and Put it back; when it is back already, only that.
    private func removedBanner(_ item: ConnectionItem) -> some View {
        let alreadyBack: Bool = if case .alreadyBack = putBackError { true } else { false }
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(PermissionsPageModel.removedBanner)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let putBackError {
                    Text(putBackError.message)
                        .font(TypeScale.caption)
                        .foregroundStyle(alreadyBack ? Theme.textSecondary : Theme.diffRemoved)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
            Spacer(minLength: 8)
            if !alreadyBack {
                SmallButton(title: "Put it back") { putItBack(item) }
                    .transition(.opacity)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
        .animation(Motion.standard, value: putBackError)
    }

    private func open(_ sheet: SecretSheet) {
        Task { @MainActor in
            // The line as it is now: a sheet never starts from a stale one.
            await secrets.refresh(sheet.line.name)
            guard case .editable(let line) = secrets.state(sheet.line.name) else { return }
            withAnimation(Motion.standard) {
                switch sheet {
                case .replace: self.sheet = .replace(line)
                case .remove: self.sheet = .remove(line)
                }
            }
        }
    }

    private func closeSheet() {
        guard let sheet else { return }
        withAnimation(Motion.standard) { self.sheet = nil }
        Task { @MainActor in await secrets.refresh(sheet.line.name) }
    }

    /// Puts the removed line back. When the last check didn't have it, the page shows it as set until the next
    /// check, which starts now.
    private func putItBack(_ item: ConnectionItem) {
        guard let record = secrets.removed(item.name) else { return }
        let inReport = connections.report(for: project.path)?.items.contains { $0.id == item.id } ?? false
        Task { @MainActor in
            do {
                try await secrets.putBack(record)
                withAnimation(Motion.standard) {
                    putBackError = nil
                    if !inReport {
                        var back = item
                        back.removed = false
                        back.flag = .secret
                        back.source = "set in your terminal settings"
                        back.agents = ConnectionItem.everyAgent.union([.shell])
                        putBack = back
                    }
                }
                if !inReport { connections.check(project.path, force: true) }
            } catch let failure as ShellSecretsError {
                withAnimation(Motion.standard) { putBackError = failure }
            } catch {
                withAnimation(Motion.standard) { putBackError = .failed("your terminal settings") }
            }
        }
    }

    /// The sheet over the page, on a dimmed page (the trust layer's page sheet).
    private var sheetLayer: some View {
        TrustPageSheet(item: sheet, top: 150) { sheet in
            Group {
                switch sheet {
                case .replace(let line):
                    SecretReplaceSheet(name: line.name, ui: ui, demoValue: demoValue,
                                       replace: { value in
                                           try await secrets.replace(line, with: value)
                                           closeSheet()
                                       },
                                       cancel: closeSheet)
                case .remove(let line):
                    SecretRemoveSheet(name: line.name, ui: ui,
                                      remove: {
                                          try await secrets.remove(line)
                                          withAnimation(Motion.standard) { putBackError = nil }
                                          closeSheet()
                                      },
                                      cancel: closeSheet)
                }
            }
        }
    }

    /// The Debug screenshots' stand-in value for C2e, so its field shows dots.
    private var demoValue: String? {
        #if DEBUG
        if sample, LaunchArgument.string("SampleConnectionsTool") == itemID + "#edit" { return "sample-value-0000" }
        #endif
        return nil
    }

    #if DEBUG
    @MainActor private static var demoDone = false

    /// `-SampleConnectionsTool secret:GEMINI_API_KEY#edit`, `#remove` or `#removed`, with the sample
    /// connections only: opens C2e or C2f, or removes it from the sample (C2g). Once per run.
    private func runSampleDemo(_ name: String) {
        guard sample, !Self.demoDone, let arg = LaunchArgument.string("SampleConnectionsTool"),
              arg.hasPrefix(itemID + "#"), case .editable(let line) = secrets.state(name) else { return }
        Self.demoDone = true
        switch arg.dropFirst(itemID.count + 1) {
        case "edit": open(.replace(line))
        case "remove": open(.remove(line))
        case "removed": Task { @MainActor in _ = try? await secrets.remove(line) }
        default: break
        }
    }
    #endif

    // MARK: Store

    /// A column's switches with every rule source merged (F.8). A tab Coral didn't start shows the New agents
    /// switches, which its first change copies (`PermissionsStore.set` with its kind).
    private func rules(_ column: PermissionsColumn) -> EffectiveRules {
        permissions.effectiveRules(column.column, project: project.path)
    }

    private func write(_ target: PermissionTarget, on: Bool, column: PermissionsColumn) {
        withAnimation(Motion.standard) {
            permissions.set(target, on: on, column: column.column, project: project.path, kind: column.kind)
        }
    }

    /// What a cell says under its control: "next start" when a switch holds only once Coral starts the agent
    /// again, "None" when nothing Coral has holds it (`PermissionsStore.enforcement`). Nothing for New agents or
    /// a shell, whose own tags say it.
    private func mark(_ column: PermissionsColumn, targets: [PermissionTarget]) -> CellMark {
        guard case .agent(let id) = column.column, !column.isShell else { return CellMark() }
        var mark = CellMark()
        for target in targets {
            switch permissions.enforcement(target, agent: id, project: project.path, kind: column.kind) {
            case .nextStart: mark.nextStart = true
            case .none: mark.none = true
            case .live: break
            }
            if sample && SamplePermissions.waitsForNextStart(target, agent: id) { mark.nextStart = true }
        }
        return mark
    }
}

/// The marks under one cell's control.
private struct CellMark {
    var nextStart = false
    var none = false
}

// MARK: Grid layout

/// One row of the grid: the column heads, the "Can use" switches, an action, or the read-only fold.
enum PermissionsGridRow: Identifiable, Equatable {
    case head, main
    case action(PermissionsActionRow)
    case more([PermissionsActionRow])

    var id: String {
        switch self {
        case .head: "head"
        case .main: "main"
        case .action(let row): "action:" + row.id
        case .more: "more"
        }
    }

    var isAction: Bool {
        switch self {
        case .action, .more: true
        case .head, .main: false
        }
    }
}

/// The grid card: the row labels pinned on the left, the columns beside them at 128 pt each. When the columns
/// don't fit, they scroll sideways inside the card and the labels stay. Each row is as tall as its taller
/// half, so labels that wrap and cells with tags line up.
private struct PermissionsGrid: View {
    let rows: [PermissionsGridRow]
    let columns: [PermissionsColumn]
    let ask: AnyView?
    let label: (PermissionsGridRow) -> AnyView
    let cell: (PermissionsGridRow, PermissionsColumn) -> AnyView

    @State private var width: CGFloat = 0
    @State private var heights: [String: CGFloat] = [:]
    /// How far the columns are scrolled (0 or less), for the fades that say more columns sit past an edge.
    @State private var offset: CGFloat = 0

    static let column: CGFloat = 128
    static let minLabel: CGFloat = 220
    static let trailing: CGFloat = 14

    var body: some View {
        let cellsWidth = CGFloat(columns.count) * Self.column + Self.trailing
        let labelWidth = max(Self.minLabel, width - cellsWidth)
        let fits = labelWidth + cellsWidth <= width + 0.5
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                labels
                    .frame(width: labelWidth, alignment: .leading)
                ScrollView(.horizontal) {
                    cells
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("columns")).minX } action: {
                            offset = $0
                        }
                }
                .coordinateSpace(name: "columns")
                .overlay(alignment: .leading) {
                    if !fits, offset < -1 { edgeFade(leading: true) }
                }
                .overlay(alignment: .trailing) {
                    if !fits, -offset + (width - labelWidth) < cellsWidth - 1 { edgeFade(leading: false) }
                }
                .animation(Motion.hover, value: offset < -1)
                .scrollDisabled(fits)
                // A scroller that stays while columns hide past the edge, so New agents is never missed.
                .scrollIndicators(fits ? .never : .visible)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: max(width - labelWidth, 0), alignment: .leading)
            }
            if let ask {
                Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
                ask.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Theme.overlay(0.03), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline(0.07), lineWidth: 1))
        .clipShape(.rect(cornerRadius: 12))
    }

    private var labels: some View {
        let head = rows.filter { !$0.isAction }
        let actions = rows.filter(\.isAction)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(head) { row in
                rowChrome(row) {
                    label(row)
                        .padding(.leading, 16)
                        .padding(.trailing, 12)
                        .padding(.vertical, row == .head ? 12 : 10)
                        .synced(row.id, side: "L", heights: $heights, alignment: .leading, fill: true)
                }
            }
            if !actions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { divider(0.06) }
                        label(row)
                            .padding(.leading, 40)
                            .padding(.trailing, 12)
                            .padding(.vertical, 10)
                            .synced(row.id, side: "L", heights: $heights, alignment: .leading, fill: true)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.overlay(0.12))
                        .frame(width: 1.5)
                        .padding(.vertical, 8)
                        .padding(.leading, 24)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var cells: some View {
        let head = rows.filter { !$0.isAction }
        let actions = rows.filter(\.isAction)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(head) { row in
                rowChrome(row) {
                    cellRow(row)
                        .padding(.vertical, row == .head ? 12 : 10)
                        .synced(row.id, side: "R", heights: $heights, alignment: row == .head ? .top : .center,
                                fill: false)
                }
            }
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, row in
                if index > 0 { divider(0.06) }
                cellRow(row)
                    .padding(.vertical, 10)
                    .synced(row.id, side: "R", heights: $heights, alignment: .center, fill: false)
                    .transition(.opacity)
            }
        }
    }

    private func cellRow(_ row: PermissionsGridRow) -> some View {
        // Heads line up at their marks; a task that wraps grows downward.
        HStack(alignment: row == .head ? .top : .center, spacing: 0) {
            ForEach(columns) { column in
                cell(row, column)
                    .frame(width: Self.column)
            }
        }
        .padding(.trailing, Self.trailing)
    }

    /// The heads' and the switches' rows: a hairline under each, and the switches on a faint wash.
    private func rowChrome(_ row: PermissionsGridRow, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            content()
                // An explicit rectangle: a bare color would take the card's rounded container shape.
                .background(row == .main ? Theme.overlay(0.02) : .clear, in: Rectangle())
            if row == .head || rows.contains(where: \.isAction) {
                divider(row == .head ? 0.07 : 0.06)
            }
        }
    }

    /// A 36 pt fade over the columns' edge while more of them sit past it.
    private func edgeFade(leading: Bool) -> some View {
        LinearGradient(colors: [Theme.canvas.opacity(0), Theme.canvas],
                       startPoint: leading ? .trailing : .leading, endPoint: leading ? .leading : .trailing)
            .frame(width: 36)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
    }

    private func divider(_ alpha: Double) -> some View {
        Rectangle().fill(Theme.hairline(alpha)).frame(height: 1)
    }
}

/// Measures a row half's own height before it is stretched, and stretches it to the taller half's.
private struct SyncedHeight: ViewModifier {
    let key: String
    let side: String
    @Binding var heights: [String: CGFloat]
    let alignment: Alignment
    let fill: Bool

    func body(content: Content) -> some View {
        let target = max(heights["L" + key] ?? 0, heights["R" + key] ?? 0)
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if abs((heights[side + key] ?? 0) - height) > 0.5 { heights[side + key] = height }
            }
            .frame(maxWidth: fill ? .infinity : nil, minHeight: target, alignment: alignment)
    }
}

private extension View {
    func synced(_ key: String, side: String, heights: Binding<[String: CGFloat]>, alignment: Alignment,
                fill: Bool) -> some View {
        modifier(SyncedHeight(key: key, side: side, heights: heights, alignment: alignment, fill: fill))
    }
}

// MARK: Cells

/// A column's head: the agent's mark, its name and task; New agents with a dashed "+".
private struct ColumnHead: View {
    let column: PermissionsColumn

    var body: some View {
        VStack(spacing: 5) {
            if let kind = column.kind {
                AgentIcon(kind: kind, size: 22)
            } else {
                Circle()
                    .strokeBorder(Theme.hairline(0.25), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .frame(width: 22, height: 22)
                    .overlay { Icon(.plus, .small).foregroundStyle(Theme.textSecondary) }
            }
            Text(column.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
            Text(column.subtitle)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(column.name), \(column.subtitle)")
    }
}

/// The "Can use" switch: 26 by 16, coral when on. A shell's is dimmed and takes no clicks.
private struct SwitchControl: View {
    let on: Bool
    let enabled: Bool
    let label: String
    /// Read after the value: "Set by your company" on a locked switch.
    var hint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(on ? Theme.coral : Theme.overlay(0.2))
                .frame(width: 26, height: 16)
                .overlay {
                    Circle()
                        .fill(Theme.knob)
                        .frame(width: 12, height: 12)
                        .shadow(color: Theme.knobShadow, radius: 1, y: 0.5)
                        .offset(x: on ? 5 : -5)
                }
                .frame(width: 44, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .animation(Motion.standard, value: on)
        .animation(Motion.standard, value: enabled)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "on" : "off")
        .accessibilityHint(hint ?? "")
        .accessibilityAddTraits(.isToggle)
    }
}

/// An action's checkbox: coral with a tick when checked, a dash when some of its actions are. Locked and
/// faded while the column's "Can use" is off, keeping its state.
private struct CheckBox: View {
    let state: CheckState
    let enabled: Bool
    let label: String
    /// Read after the value: "Set by your company" on a locked box.
    var hint: String? = nil
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var markTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity)
    }

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 4)
                .fill(state == .off ? Color.clear : Theme.coral)
                .frame(width: 16, height: 16)
                .overlay {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Theme.hairline(0.28), lineWidth: 1.2)
                        .opacity(state == .off ? 1 : 0)
                }
                .overlay {
                    if state == .on {
                        Icon(.tick, .caption, .bold)
                            .foregroundStyle(Theme.onCoral)
                            .transition(markTransition)
                    } else if state == .mixed {
                        Capsule().fill(Theme.onCoral).frame(width: 8, height: 2)
                            .transition(markTransition)
                    }
                }
                .frame(width: 32, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .animation(Motion.standard, value: state)
        .animation(Motion.standard, value: enabled)
        .accessibilityLabel(label)
        .accessibilityValue(state == .on ? "on" : state == .off ? "off" : "some on")
        .accessibilityHint(hint ?? "")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Under a control the person can't change (F.8, Figma C2h): a lock and "Set by your company". The words carry
/// it, not color; VoiceOver hears them on the control itself.
private struct LockMark: View {
    let source: RuleSource

    var body: some View {
        HStack(spacing: 3) {
            Icon(.lock, size: 10)
            Text(PermissionsPageModel.lockText(source))
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(Theme.textSecondary)
        .fixedSize()
        .accessibilityHidden(true)
        .transition(.opacity)
    }
}

/// The legend's lock tag: "Your company", grey like "None".
private struct LockTag: View {
    let source: RuleSource

    var body: some View {
        HStack(spacing: 3) {
            Icon(.lock, size: 10.5)
            Text(PermissionsPageModel.lockTag(source))
                .font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.textSecondary.opacity(0.14), in: .rect(cornerRadius: 5))
        .fixedSize()
    }
}

/// "Strong" green, "Partial" amber, "None" grey.
private struct StrengthTag: View {
    let strength: PermissionStrength
    var size: CGFloat = 10.5

    var body: some View {
        let (text, fill): (Color, Color) = switch strength {
        case .strong: (Theme.diffAdded, Theme.diffAddedFill)
        case .partial: (Theme.needsText, Theme.needsPill)
        case .none: (Theme.textSecondary, Theme.textSecondary.opacity(0.14))
        }
        Text(strength.title)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(text)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(fill, in: .rect(cornerRadius: 5))
            .fixedSize()
    }
}

/// Under a control whose change waits for the agent's next start.
private struct NextStartMark: View {
    var body: some View {
        Text("next start")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Theme.needsText)
            .fixedSize()
            .transition(.opacity)
    }
}

/// The legend's "next start" tag, amber like the mark.
private struct NextStartTag: View {
    var body: some View {
        Text("next start")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Theme.needsText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.needsPill, in: .rect(cornerRadius: 5))
            .fixedSize()
    }
}

// MARK: Buttons

/// "‹ Connections": back to the list.
struct BackLink: View {
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("\u{2039} Connections")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Back to Connections")
        .accessibilityLabel("Back to Connections")
    }
}

/// Refresh, List, Not now, Edit value, Remove: 12 medium on a soft wash with a hairline. `busy` puts a small spinner before it.
struct SmallButton: View {
    let title: String
    var busy = false
    /// The label's color: Remove's red; nil, the primary text.
    var tint: Color?
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                        .transition(.opacity)
                }
                Text(title)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint ?? Theme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.overlay(hovering ? 0.09 : 0.06), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
            .contentShape(.rect(cornerRadius: 7))
            .animation(Motion.standard, value: busy)
        }
        .buttonStyle(PressStyle())
        .disabled(busy)
        .fixedSize()
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// "List actions": white on solid coral.
struct CoralSmallButton: View {
    let title: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.onCoral)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Theme.coral.opacity(hovering ? 0.88 : 1), in: .rect(cornerRadius: 7))
                .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

// MARK: Lists

/// The action lists the page shows, per project: what agents saved, what a Refresh brought, which tools ask
/// before Coral starts them, and where each Refresh stands. Shared by every window. Saved lists are read once
/// per project and run, off the main thread; nothing starts without a click.
@MainActor
@Observable
final class ToolListCenter {
    static let app = ToolListCenter()

    /// By cache key, then lowercased server name.
    private var lists: [String: [String: ToolList]] = [:]
    private var approvals: [String: [String: ToolApproval.Server]] = [:]
    private var phases: [String: RefreshPhase] = [:]
    private var dismissed: Set<String> = []
    /// Asks whose server changed between the ask and List actions: they show the new start and say so.
    private var changed: Set<String> = []
    /// The servers each project's saved lists were read for; a check that finds others reads again.
    @ObservationIgnored private var loadedFor: [String: Set<String>] = [:]

    /// The sample keeps its own lists beside the real ones, so switching sources never mixes them.
    private func key(_ project: String, sample: Bool) -> String {
        (sample ? "sample:" : "") + PermissionsStore.key(project)
    }

    private func serverKey(_ project: String, _ server: String, sample: Bool) -> String {
        key(project, sample: sample) + "|" + server.lowercased()
    }

    func list(project: String, server: String, sample: Bool) -> ToolList? {
        lists[key(project, sample: sample)]?[server.lowercased()]
    }

    func approval(project: String, server: String, sample: Bool) -> ToolApproval.Server? {
        approvals[key(project, sample: sample)]?[server.lowercased()]
    }

    func phase(project: String, server: String, sample: Bool) -> RefreshPhase {
        phases[serverKey(project, server, sample: sample)] ?? .idle
    }

    func isDismissed(project: String, server: String, sample: Bool) -> Bool {
        dismissed.contains(serverKey(project, server, sample: sample))
    }

    /// Not now hides the ask for this run; List brings it back.
    func setDismissed(_ value: Bool, project: String, server: String, sample: Bool) {
        let key = serverKey(project, server, sample: sample)
        if value { dismissed.insert(key) } else { dismissed.remove(key) }
        changed.remove(key)
    }

    /// The server's config changed after its ask showed; the ask shows the new one.
    func hasChanged(project: String, server: String, sample: Bool) -> Bool {
        changed.contains(serverKey(project, server, sample: sample))
    }

    /// Reads the saved lists and the approvals once per project. `servers`: the tools' config names.
    func load(project: String, servers: Set<String>, sample: Bool) {
        let key = key(project, sample: sample)
        guard loadedFor[key] != servers else { return }
        loadedFor[key] = servers
        if sample {
            lists[key] = SamplePermissions.lists(now: Date())
            approvals[key] = SamplePermissions.approvals
            return
        }
        let path = ConnectionsStore.expand(project)
        Task.detached(priority: .utility) {
            let saved = ToolLists().saved(projectPath: path, servers: servers)
            let found = ToolApproval().servers(projectPath: path)
            await ToolListCenter.app.finishLoad(key: key, saved: saved, approvals: found)
        }
    }

    private func finishLoad(key: String, saved: [String: ToolList], approvals found: [String: ToolApproval.Server]) {
        var byName = lists[key] ?? [:]
        for (name, list) in saved where (byName[name.lowercased()]?.date ?? .distantPast) < list.date {
            byName[name.lowercased()] = list
        }
        lists[key] = byName
        approvals[key] = found
    }

    /// Refresh, List and List actions: asks the agent that has the server to list it. `consentedTo`: the user said
    /// yes to starting a server this project hasn't approved (C2c), as the ask showed it (its launch's digest).
    /// The config is read again first: if it changed, nothing starts and the ask shows the new start. The sample
    /// waits 0.8 s and starts nothing.
    func refresh(project: String, server: String, sample: Bool, consentedTo: String? = nil) {
        let serverKey = serverKey(project, server, sample: sample)
        guard phases[serverKey] != .running else { return }
        withAnimation(Motion.standard) {
            phases[serverKey] = .running
            changed.remove(serverKey)
        }
        let key = key(project, sample: sample)
        if sample {
            Task {
                try? await Task.sleep(for: .milliseconds(800))
                let list = SamplePermissions.refreshed(server, now: Date())
                finishRefresh(key: key, serverKey: serverKey, server: server,
                              found: list.map { [server: $0] } ?? [:])
            }
            return
        }
        let path = ConnectionsStore.expand(project)
        let lister = approvals[key]?[server.lowercased()]?.lister
        Task.detached(priority: .userInitiated) {
            let home = FileManager.default.homeDirectoryForCurrentUser
            // What the ask showed must still be what the config says.
            var consented: ToolApproval.Server?
            if let digest = consentedTo {
                let fresh = ToolApproval(home: home).servers(projectPath: path)[server.lowercased()]
                guard let fresh, fresh.lister == lister, let launch = fresh.project?.launch, launch.digest == digest
                else {
                    await ToolListCenter.app.finishChanged(key: key, serverKey: serverKey, server: server, fresh: fresh)
                    return
                }
                consented = fresh
            }
            var found: [String: ToolList] = [:]
            switch lister {
            case .claudeCode:
                let approved = ToolListRefresh.claudeApprovedServers(home: home, projectPath: path)
                let added = consented.flatMap { yes in yes.project?.launch.map { (name: yes.name, launch: $0) } }
                    .flatMap { approved[$0.name] == nil ? $0 : nil }
                found = await ToolListRefresh.claude(projectPath: path, approvedProjectServers: approved, added: added,
                                                     claude: nil)
            case .codex:
                // Codex skips an untrusted project's servers: after the yes, this one rides in the arguments.
                let added = consented.flatMap { yes in
                    yes.project?.launch.map { ToolListRefresh.CodexServer(name: yes.name, launch: $0) }
                }
                found = await ToolListRefresh.codex(projectPath: path, serverName: added?.name ?? server,
                                                    addServer: added, codex: nil)
            default:
                break
            }
            await ToolListCenter.app.finishRefresh(key: key, serverKey: serverKey, server: server, found: found)
        }
    }

    /// The config changed after the ask: nothing ran. The ask shows the new start, or goes when it no longer asks.
    private func finishChanged(key: String, serverKey: String, server: String, fresh: ToolApproval.Server?) {
        withAnimation(Motion.standard) {
            approvals[key, default: [:]][server.lowercased()] = fresh
            phases[serverKey] = .idle
            changed.insert(serverKey)
        }
    }

    private func finishRefresh(key: String, serverKey: String, server: String, found: [String: ToolList]) {
        var byName = lists[key] ?? [:]
        for (name, list) in found { byName[name.lowercased()] = list }
        let normalized = ToolLists.normalized(server).lowercased()
        let mine = found.first { $0.key.lowercased() == server.lowercased() }?.value
            ?? found.first { ToolLists.normalized($0.key).lowercased() == normalized }?.value
        if let mine { byName[server.lowercased()] = mine }
        withAnimation(Motion.standard) {
            lists[key] = byName
            phases[serverKey] = mine == nil ? .failed : .idle
        }
    }
}
