import SwiftUI

/// The Connections page (Figma C1): what the agents in the open project can reach, as logins, connected tools
/// and secrets in the terminal settings, each with what it can do and who can use it. Opened from the top bar; takes the canvas
/// like the home. Before the user's first yes (C4) it reads nothing and asks over an empty page.
struct ConnectionsPage: View {
    let model: any WorkspaceReading
    let ui: WorkspaceUI
    let project: Project

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var store: ConnectionsStore { ui.connections }
    /// The secrets Coral removed (C2g) still show, as removed: the sample's while the sample shows.
    private var secrets: ShellSecretsCenter { ShellSecretsCenter.center(sample: store.source is SampleConnections) }

    var body: some View {
        let tabs = model.sidebarOrder(project.id)
        let agents = tabs.filter(\.isAgent)
        // A filter on a tab that closed, or of another project, reads as All agents.
        let agent = ui.connectionsAgent.flatMap { id in agents.first { $0.id == id } }
        let mayCheck = store.mayCheck
        let report = mayCheck ? store.report(for: project.path) : nil
        let checking = store.phase(for: project.path) == .checking
        let items = report.map { report in
            let all = ConnectionWords.withRemoved(report.items, removed: secrets.removed, readAt: report.startedAt)
            return agent.map { tab in all.filter { $0.reachable(by: tab) || $0.removed } } ?? all
        }
        ZStack {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    header(agents: agents, agent: agent, enabled: mayCheck, checking: checking)
                    if !mayCheck {
                        SkeletonCards(pulsing: false)
                            .opacity(0.35)
                    } else if let items {
                        content(items, tabs: tabs, agent: agent)
                        footer(report?.checkedAt)
                    } else {
                        SkeletonCards(pulsing: checking && !reduceMotion)
                            .transition(.opacity)
                        footer(nil)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Motion.standard, value: items?.map(\.id))
                .animation(Motion.standard, value: report == nil)
            }
            .scrollIndicators(.automatic)
            .allowsHitTesting(mayCheck)
            if !mayCheck {
                ConsentSheet(
                    notNow: {
                        ui.hideConnections()
                        ui.focusTerminal()
                    },
                    showMe: {
                        withAnimation(Motion.standard) { store.consent() }
                        store.check(project.path)
                    })
                    // The first-time ask shows no look (L7): it is Coral's own, as every card that asks for a yes.
                    .environment(\.look, nil)
                    .padding(24)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .animation(Motion.standard, value: mayCheck)
        // On appear, on a yes, and when the reports go (the Sample menu's source switch): check once.
        .task(id: "\(project.path)|\(mayCheck)|\(report == nil)") {
            if store.mayCheck, store.report(for: project.path) == nil { store.check(project.path) }
        }
    }

    // MARK: Header

    private func header(agents: [TabItem], agent: TabItem?, enabled: Bool, checking: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Connections")
                    .font(TypeScale.name)
                    .tracking(-0.2)
                    .foregroundStyle(Theme.textPrimary)
                Text(agent.map { "What \($0.agentName) can reach" } ?? "What the agents in \(project.name) can reach")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                AgentFilter(agents: agents, agent: agent) { id in
                    withAnimation(Motion.standard) { ui.connectionsAgent = id }
                }
                ChipButton(title: checking ? "Checking" : "Check again", busy: checking) {
                    store.check(project.path, force: true)
                }
                .disabled(checking || !enabled)
                .tip("Read this Mac again")
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
        }
    }

    // MARK: List

    @ViewBuilder
    private func content(_ items: [ConnectionItem], tabs: [TabItem], agent: TabItem?) -> some View {
        if let banner = ConnectionWords.banner(items) {
            Banner(title: banner.title, line: banner.line)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
        }
        if items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let agent {
                    Text("\(agent.agentName) can't reach anything Coral found.")
                        .font(TypeScale.rowTitle)
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Nothing to reach")
                        .font(TypeScale.rowTitle)
                        .foregroundStyle(Theme.textPrimary)
                    Text("No logins, connected tools or secrets found for this project.")
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 8)
            .transition(.opacity)
            // No secret found: the head and its link still show, so the terminal settings stay one click away.
            sectionHead(.secret)
                .transition(.opacity)
        } else {
            RowColumns {
                columnTitle("Connection")
                columnTitle("What it can do")
                columnTitle("Who can use it")
                Color.clear.frame(height: 1)
            }
            .padding(.horizontal, ConnectionRow.inset)
            .padding(.bottom, -8)
            ForEach(ConnectionItem.Kind.allCases, id: \.self) { kind in
                let shown = items.filter { $0.kind == kind }
                if !shown.isEmpty || kind == .secret {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHead(kind)
                        if !shown.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 {
                                        Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
                                    }
                                    // Every row opens its own page: a login or a tool its permissions (C2), a
                                    // secret who can see it (C2d), or Put it back once removed (C2g).
                                    ConnectionRow(item: item, tabs: tabs) { ui.showConnectionDetail(item.id) }
                                }
                            }
                            .background(Theme.card, in: .rect(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
                            .clipShape(.rect(cornerRadius: 10))
                            .transition(.opacity)
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    /// A section's title; the secrets' has "Terminal settings ›" on the right, even with no secret found.
    private func sectionHead(_ kind: ConnectionItem.Kind) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(kind.sectionTitle)
                .font(TypeScale.section)
                .foregroundStyle(Theme.textTertiary)
            if kind == .secret {
                Spacer(minLength: 8)
                TerminalSettingsLink(title: "Terminal settings \u{203A}") {
                    ui.showConnectionDetail(TerminalSettingsPageModel.pageID)
                }
            }
        }
    }

    private func columnTitle(_ title: String) -> some View {
        Text(title)
            .font(TypeScale.rowSubtitle)
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Footer

    private func footer(_ checkedAt: Date?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Read only. Coral reads each agent's settings and asks gh, vercel and supabase what each login can do. Tokens are never copied.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let checkedAt {
                TimelineView(.everyMinute) { context in
                    Text("Checked \(Self.relative(checkedAt, now: context.date))")
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                        .contentTransition(.opacity)
                }
                .transition(.opacity)
            }
        }
        .padding(.top, 4)
    }

    /// "just now", "2 minutes ago".
    static func relative(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

// MARK: Row

/// One connection: its tile, name and source; what it can do and its flag; who can use it; a chevron. A click
/// opens its own page (C2, C2d, C2g).
private struct ConnectionRow: View {
    let item: ConnectionItem
    let tabs: [TabItem]
    let action: () -> Void

    @State private var hovering = false

    /// The row's side padding, shared with the column titles.
    static let inset: CGFloat = 14
    static let tile: CGFloat = 26
    static let tileGap: CGFloat = 10

    var body: some View {
        Button(action: action) {
            RowColumns {
                nameColumn
                canColumn
                whoColumn
                Icon(.arrowRight, .caption)
                    .foregroundStyle(Theme.textTertiary)
                    .frame(height: Self.tile)
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? Theme.overlay(0.03) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.removed ? "Show how to put it back"
                           : item.kind == .secret ? "Show who can see it" : "Show who can use it")
    }

    private var nameColumn: some View {
        HStack(alignment: .top, spacing: Self.tileGap) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Theme.overlay(0.08))
                .frame(width: Self.tile, height: Self.tile)
                .overlay {
                    Text(item.initial)
                        .font(item.kind == .secret ? TypeScale.mono(12, weight: .semibold)
                              : .system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(item.kind == .secret ? TypeScale.mono(12.5, weight: .medium) : TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.source)
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var canColumn: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.can)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let flag = item.flag { FlagPill(flag: flag) }
        }
        .padding(.top, 1)
    }

    private var whoColumn: some View {
        let able = Array(tabs.filter { $0.isAgent && item.agents.contains($0.kind) }.prefix(4))
        let shell = item.agents.contains(.shell)
        return HStack(alignment: .top, spacing: 8) {
            if !able.isEmpty || shell {
                HStack(spacing: 2) {
                    ForEach(able) { tab in mark(tab.kind) }
                    if shell { mark(.shell) }
                }
                .accessibilityHidden(true)
            }
            Text(ConnectionWords.whoCanUse(item, tabs: tabs))
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 1)
        }
    }

    /// An 18pt icon. The icons stand side by side: a maker's icon is never drawn over another.
    private func mark(_ kind: AgentKind) -> some View {
        AgentIcon(kind: kind, size: 18)
    }
}

/// "Production" and "Full account" in red, "Secret" in amber.
struct FlagPill: View {
    let flag: ConnectionItem.Flag
    var size: CGFloat = 11

    var body: some View {
        let amber = flag == .secret
        Text(flag.title)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(amber ? Theme.needsText : Theme.diffRemoved)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(amber ? Theme.needsPill : Theme.diffRemovedFill, in: .rect(cornerRadius: 5))
            .fixedSize()
    }
}

/// The row's three columns at 34%, 33% and the rest, then the chevron. Each column wraps inside its width;
/// the row is as tall as its tallest column.
private struct RowColumns: Layout {
    static let spacing: CGFloat = 16
    static let chevron: CGFloat = 12

    private func widths(_ total: CGFloat, count: Int) -> [CGFloat] {
        let room = max(total - Self.chevron - Self.spacing * 3, 0)
        let first = (room * 0.34).rounded(.down)
        let second = (room * 0.33).rounded(.down)
        return Array([first, second, room - first - second, Self.chevron].prefix(count))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 640
        let sizes = widths(width, count: subviews.count)
        let height = zip(subviews, sizes).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max()
        return CGSize(width: width, height: height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(bounds.width, count: subviews.count)) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: nil))
            x += width + Self.spacing
        }
    }
}

// MARK: Banner

/// "3 can reach Production" over the names, on a faint red card.
private struct Banner: View {
    let title: String
    let line: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(Theme.diffRemoved)
                .frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(line)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Theme.diffRemovedFill, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.diffRemoved.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: Controls

/// The header's chip: 12.5 medium on a soft wash with a hairline. `busy` puts a small spinner before it.
private struct ChipButton: View {
    let title: String
    var busy = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ChipLabel(hovering: hovering) {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                            .frame(width: 12, height: 12)
                            .transition(.opacity)
                    }
                    Text(title)
                        .contentTransition(.opacity)
                }
            }
            .animation(Motion.standard, value: busy)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// The chip's look, shared by Check again and the agent filter.
private struct ChipLabel<Content: View>: View {
    var hovering = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Theme.textStrong)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.overlay(hovering ? 0.08 : 0.05), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
            .contentShape(.rect(cornerRadius: 8))
    }
}

/// "All agents ⌄": every agent or one of the project's agent tabs, in sidebar order.
private struct AgentFilter: View {
    let agents: [TabItem]
    let agent: TabItem?
    let pick: (String?) -> Void

    @State private var hovering = false

    var body: some View {
        Menu {
            Button("All agents") { pick(nil) }
            if !agents.isEmpty { Divider() }
            ForEach(agents) { tab in
                Button(tab.agentName) { pick(tab.id) }
            }
        } label: {
            ChipLabel(hovering: hovering) {
                HStack(spacing: 5) {
                    Text(agent?.agentName ?? "All agents")
                        .contentTransition(.opacity)
                    Icon(.arrowDown, .small)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Show what one agent can reach")
        .accessibilityLabel("Agent")
        .accessibilityValue(agent?.agentName ?? "All agents")
    }
}

// MARK: Loading

/// Three cards of grey bars while the first check runs, pulsing gently (no pulse with Reduce Motion). Before
/// the user's yes they stand in for the list, without the pulse.
private struct SkeletonCards: View {
    let pulsing: Bool

    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<3, id: \.self) { card in
                VStack(alignment: .leading, spacing: 8) {
                    bar(width: 120, height: 9)
                    VStack(spacing: 0) {
                        ForEach(0..<(card == 1 ? 3 : 2), id: \.self) { row in
                            if row > 0 { Rectangle().fill(Theme.hairline(0.06)).frame(height: 1) }
                            HStack(alignment: .top, spacing: 10) {
                                RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.06)).frame(width: 26, height: 26)
                                VStack(alignment: .leading, spacing: 6) {
                                    bar(width: 110, height: 10)
                                    bar(width: 170, height: 8)
                                }
                                Spacer(minLength: 16)
                                bar(width: 150, height: 9)
                                Spacer(minLength: 16)
                                bar(width: 90, height: 9)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                    }
                    .background(Theme.card, in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
                }
            }
        }
        .opacity(pulsing && dim ? 0.55 : 1)
        .onAppear { startPulse() }
        .onChange(of: pulsing) { startPulse() }
        .accessibilityElement()
        .accessibilityLabel(pulsing ? "Checking" : "")
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2)
            .fill(Theme.overlay(0.06))
            .frame(width: width, height: height)
    }

    private func startPulse() {
        guard pulsing else {
            dim = false
            return
        }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
    }
}

// MARK: Consent (C4)

/// The first-time ask over the page: what Coral reads, and a yes or a not now. Nothing is read before the yes.
private struct ConsentSheet: View {
    let notNow: () -> Void
    let showMe: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("See what your agents can reach?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Coral reads your agents' tool settings and your terminal settings, and asks gh, vercel and supabase what each login can do. Read only; tokens are never copied.")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                CTButton("Not now", action: notNow)
                CoralButton(title: "Show me", key: "\u{21B5}", action: showMe)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .frame(maxWidth: 420, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// The coral default button: white label and key on solid coral.
private struct CoralButton: View {
    let title: String
    let key: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(TypeScale.chip)
                    .foregroundStyle(Theme.onCoral)
                Text(key)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.onCoral.opacity(0.85))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Theme.onCoral.opacity(0.2), in: .rect(cornerRadius: 5))
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(Theme.coral.opacity(hovering ? 0.88 : 1), in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityHint("Return")
    }
}
