import SwiftUI

/// The inspector card (screen 1): what the agent did this turn, what it can reach (C3), its changes, how full
/// its context is, what it left running, and the phone line.
struct Inspector: View {
    let inspector: TabInspector?
    /// What the open tab can reach, from its project's last check; nil before one.
    var canReach: [ConnectionItem]? = nil
    /// A check of its project is running.
    var checking = false
    /// See all: the Connections page, filtered to this tab.
    var seeAll: () -> Void = {}
    /// A login or tool row: its permissions page (C2).
    var openItem: (String) -> Void = { _ in }
    /// Hand off (T5.14, HO4): at the hand-off mark the Context row offers it. Nil where it can't run (a sample tab).
    var handOff: (() -> Void)? = nil
    /// A real agent tab's This turn at a moment, from its transcript (R.2).
    var thisTurn: (Date) -> [TabInspector.Row] = { _ in [] }
    /// The agent works: This turn is asked again every 10 s, for its Working time.
    var ticking = false
    /// A real agent tab's context: tokens from its transcript, and the share of its real limit when the agent says
    /// it (R.2, `ContextUse`); nil when unknown.
    var context: ContextUse.Reading? = nil
    /// A real agent tab's This turn files and counts, from git (R.3); empty when it changed nothing.
    var changes: [TabInspector.Row] = []
    /// A Changes row clicked: its file in the Changes view.
    var openChange: (String) -> Void = { _ in }
    /// The open tab's pasted images (T5.7), between This turn and Can reach; it shows nothing while there are none.
    var images: InspectorImages? = nil
    /// The open tab's real servers (T6.4), with Stop and Start acting on the same process as the Servers list.
    var servers: [ServerItem] = []
    /// Agents start agents: the tabs the open one started, with their state and PR; nothing shows with none.
    var started: [StartedRows.Chip] = []
    var serverAction: (ServerItem) -> Void = { _ in }
    /// The server's page beside the tab (T5.21).
    var serverPreview: (ServerItem) -> Void = { _ in }
    /// The tab whose images the sections were last laid out for: they move for an image arriving, never for
    /// another tab showing.
    @State private var imagesTab: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where a real tab's Hand off link shows in the Context row: Settings › Agents; nil when it is off.
    private var handOffAt: Double? {
        let mark = TerminalSettings.shared.handOffAt
        return mark == TerminalSettings.handOffOff ? nil : Double(mark) / 100
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let inspector {
                    section("This turn") { rows(inspector.thisTurn, mono: false) }
                    if let images { images }
                    CanReachSection(items: canReach, checking: checking, seeAll: seeAll, openItem: openItem)
                    if !inspector.changes.isEmpty {
                        section("Changes") { rows(inspector.changes, mono: true) }
                    }
                    section("Context") { ContextMeter(used: inspector.contextUsed, handOffAt: handOffAt,
                                                             handOff: handOff) }
                    startedSection
                    if Unfinished.shows(.inspectorRows) {
                        if !inspector.running.isEmpty {
                            section("Running") { rows(inspector.running, mono: true) }
                        }
                        section("iPhone") {
                            Text("Live on your phone. Answer from anywhere.")
                                .font(TypeScale.body)
                                .foregroundStyle(Theme.textStrong)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    section("This turn") {
                        if ticking {
                            TimelineView(.periodic(from: .now, by: 10)) { context in liveTurn(thisTurn(context.date)) }
                        } else {
                            liveTurn(thisTurn(Date()))
                        }
                    }
                    if let images { images }
                    CanReachSection(items: canReach, checking: checking, seeAll: seeAll, openItem: openItem)
                    if !changes.isEmpty {
                        section("Changes") { rows(changes, mono: true) }
                            .transition(.opacity)
                    }
                    if let context {
                        section("Context") { ContextMeter(used: context.used, tokens: context.tokens, handOffAt: handOffAt,
                                                          handOff: handOff) }
                            .transition(.opacity)
                    }
                    startedSection
                    if !servers.isEmpty {
                        section("Running") {
                            VStack(alignment: .leading, spacing: 9) {
                                ForEach(servers) { server in
                                    RunningRow(server: server, preview: { serverPreview(server) }) { serverAction(server) }
                                        .transition(.opacity)
                                }
                            }
                        }
                        .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The sections under Images make room for it, and close up after it, in one move.
            .animation(images?.tab == imagesTab ? (reduceMotion ? Motion.hover : Motion.standard) : nil,
                       value: images.map { $0.count > 0 })
            .onChange(of: images?.tab, initial: true) { _, tab in imagesTab = tab }
            // Git's counts arriving or moving (R.3).
            .animation(reduceMotion ? Motion.hover : Motion.standard, value: changes)
            .animation(reduceMotion ? Motion.hover : Motion.standard, value: started)
            // A server coming, going, stopping or starting (T6.4).
            .animation(reduceMotion ? Motion.hover : Motion.standard, value: servers)
        }
        .scrollIndicators(.never)
        // The agent's own copies of the tab's images are looked for when its inspector shows, and now and then
        // while it does: an image pasted with the agent's own key never went through Coral.
        .task(id: images?.refreshKey) {
            guard let images, images.refreshKey != nil else { return }
            images.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: InspectorImages.refreshEvery)
                guard !Task.isCancelled else { break }
                images.refresh()
            }
        }
        .background(Theme.canvas, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.canvasHairline, lineWidth: 1))
        .clipShape(.rect(cornerRadius: 12))
    }

    /// "Started" (Figma AS1): each tab the open one started, "Codex 2 · done · PR 44437".
    @ViewBuilder
    private var startedSection: some View {
        if !started.isEmpty {
            section("Started") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(started) { chip in
                        Text(chip.text)
                            .font(TypeScale.body)
                            .foregroundStyle(chip.status == .needsYou ? AnyShapeStyle(Theme.needsText)
                                : AnyShapeStyle(Theme.textStrong))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentTransition(.opacity)
                            .accessibilityLabel(chip.spoken)
                    }
                }
            }
            .transition(.opacity)
        }
    }

    private func liveTurn(_ turn: [TabInspector.Row]) -> some View {
        Group {
            if turn.isEmpty {
                Text("Nothing yet")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textTertiary)
                    .transition(.opacity)
            } else {
                rows(turn, mono: false)
                    .transition(.opacity)
            }
        }
        .animation(Motion.status, value: turn)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(TypeScale.section)
                .foregroundStyle(Theme.textTertiary)
            content()
        }
    }

    private func rows(_ rows: [TabInspector.Row], mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(rows, id: \.self) { row in
                if let path = row.path {
                    Button { openChange(path) } label: { line(row, mono: mono).contentShape(.rect) }
                        .buttonStyle(PressStyle())
                        .help("Show the diff")
                        .accessibilityLabel("\(row.label), \(row.value)")
                        .accessibilityHint("Shows the diff")
                } else {
                    line(row, mono: mono)
                }
            }
        }
    }

    private func line(_ row: TabInspector.Row, mono: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(row.label)
                .font(mono ? TypeScale.mono(12.5) : TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            (mono ? Self.counts(row.value) : Text(row.value))
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
    }

    /// A Changes row's "+111 −4": the added count in the diff's green, the removed one in its red, as the diff shows them.
    private static func counts(_ value: String) -> Text {
        value.split(separator: " ", omittingEmptySubsequences: false).enumerated().reduce(Text(verbatim: "")) { text, part in
            let word = String(part.element)
            let piece = switch word.first {
            case "+": Text(verbatim: word).foregroundStyle(Theme.diffAdded)
            case "−", "-": Text(verbatim: word).foregroundStyle(Theme.diffRemoved)
            default: Text(verbatim: word)
            }
            return part.offset == 0 ? Text("\(text)\(piece)") : Text("\(text) \(piece)")
        }
    }
}

/// "48% used · 371k" and "hand off at 80%" over a thin bar whose coral fill grows and shrinks with the number. With
/// tokens but no share (Claude Code before it shows its own context line, `ContextUse`): "371k tokens" alone, no bar
/// and no mark, since a share of a guessed limit would be wrong.
private struct ContextMeter: View {
    let used: Double?
    var tokens: Int? = nil
    /// nil: Hand off is off (Settings › Agents), so no mark, no amber and no link.
    let handOffAt: Double?
    /// HO4: past the mark the row turns amber and "hand off at 80%" becomes a Hand off ⇧H link. Never automatic.
    var handOff: (() -> Void)?

    var body: some View {
        let over = used.flatMap { used in handOffAt.map { used >= $0 } } ?? false
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                headline(over: over)
                    .font(TypeScale.body)
                    .contentTransition(.numericText())
                Spacer(minLength: 8)
                if over, let handOff {
                    Button(action: handOff) {
                        HStack(spacing: 6) {
                            Text("Hand off").font(TypeScale.chip)
                            Keycap("⇧H")
                        }
                        .foregroundStyle(Theme.coralText)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Context nearly full. Hand off to a fresh session")
                    .transition(.opacity)
                } else if used != nil, let handOffAt {
                    Text("hand off at \(Int((handOffAt * 100).rounded()))%")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .transition(.opacity)
                }
            }
            if let used {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.overlay(0.08))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(over ? AnyShapeStyle(Theme.needs)
                                  : AnyShapeStyle(LinearGradient(colors: [Theme.coral.opacity(0.6), Theme.coral],
                                                                 startPoint: .leading, endPoint: .trailing)))
                            .frame(width: proxy.size.width * min(max(used, 0), 1))
                    }
                }
                .frame(height: 4)
                .animation(Motion.status, value: used)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: over)
        .animation(Motion.status, value: used == nil)
        .help(used == nil ? "Claude Code shows how close it is to compacting once it gets near. The bar appears then." : "")
    }

    @ViewBuilder private func headline(over: Bool) -> some View {
        if let used {
            let share = Text("\(Int((used * 100).rounded()))% used")
                .foregroundStyle(over ? Theme.needsText : Theme.textPrimary)
            if let tokens {
                Text("\(share)\(Text(verbatim: " · \(ThisTurn.tokens(tokens))").foregroundStyle(Theme.textTertiary))")
            } else {
                share
            }
        } else if let tokens {
            Text("\(ThisTurn.tokens(tokens)) tokens").foregroundStyle(Theme.textPrimary)
        }
    }
}

/// "Can reach" (C3): up to six of the open tab's connections, flagged ones first, each with its flag or a
/// short word. Nothing found, or not checked yet with a Check button.
private struct CanReachSection: View {
    let items: [ConnectionItem]?
    let checking: Bool
    let seeAll: () -> Void
    let openItem: (String) -> Void

    static let maxRows = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Can reach")
                    .font(TypeScale.section)
                    .foregroundStyle(Theme.textTertiary)
                Spacer(minLength: 8)
                SeeAllButton(title: items == nil && !checking ? "Check" : "See all", action: seeAll)
            }
            VStack(alignment: .leading, spacing: 9) {
                if let items {
                    if items.isEmpty {
                        Text("Nothing found")
                            .font(TypeScale.body)
                            .foregroundStyle(Theme.textTertiary)
                    } else {
                        ForEach(Self.shown(items)) { item in
                            CanReachRow(item: item) {
                                // A secret has no permissions page: the list shows where it was found.
                                if item.kind == .secret { seeAll() } else { openItem(item.id) }
                            }
                        }
                    }
                } else {
                    Text(checking ? "Checking" : "Not checked yet")
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .transition(.opacity)
            .animation(Motion.standard, value: items?.map(\.id))
        }
    }

    /// Flagged first, each half in the page's order; at most six.
    static func shown(_ items: [ConnectionItem]) -> [ConnectionItem] {
        Array((items.filter { $0.flag != nil } + items.filter { $0.flag == nil }).prefix(maxRows))
    }
}

/// One "Can reach" row: the name, then its flag or short word. A click opens its permissions (C2).
private struct CanReachRow: View {
    let item: ConnectionItem
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.kind == .tool ? "\(item.name) tool" : item.name)
                    .font(item.kind == .secret ? TypeScale.mono(12.5) : TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .underline(hovering, color: Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let flag = item.flag {
                    FlagPill(flag: flag, size: 10.5)
                } else {
                    Text(item.short)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityHint(item.kind == .secret ? "Show where it was found" : "Show who can use it")
    }
}

/// "See all ›": small and faint, secondary on hover.
private struct SeeAllButton: View {
    let title: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("\(title) \u{203A}")
                .font(TypeScale.rowSubtitle)
                .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(title == "Check" ? "See what this agent can reach" : "Every connection of this project")
    }
}

/// The inspector's Running row (T6.4): ":3000  vite dev" and a stop button beside the port (tooltip "Stop :3000"),
/// which turns into Start once stopped, so a server can be stopped without leaving the chat.
private struct RunningRow: View {
    let server: ServerItem
    /// Preview (T5.21): the page beside the tab.
    var preview: (() -> Void)? = nil
    let act: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(server.port)
                .font(TypeScale.mono(12.5))
                .foregroundStyle(server.stopped ? Theme.textTertiary : Theme.textPrimary)
            Spacer(minLength: 8)
            Text(server.stopped ? "stopped" : server.label)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .contentTransition(.opacity)
            if let preview, server.pid != nil, !server.stopped {
                IconButton(icon: .globe, help: "Preview \(server.port) here", size: 12, frame: 20, action: preview)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    .accessibilityLabel("Preview \(server.port)")
                    .transition(.opacity)
            }
            if server.pid != nil || server.stopped {
                Button(action: act) {
                    RunGlyph(stopped: server.stopped)
                        .frame(width: 20, height: 20)
                        .background(Theme.overlay(hovering ? 0.09 : 0), in: .rect(cornerRadius: 6))
                        .contentShape(.rect(cornerRadius: 6))
                }
                .buttonStyle(PressStyle())
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .onHover { over in withAnimation(Motion.hover) { hovering = over } }
                .tip(server.stopped ? "Start \(server.port)" : "Stop \(server.port)")
                .accessibilityLabel(server.stopped ? "Start \(server.port)" : "Stop \(server.port)")
            }
        }
        .animation(Motion.standard, value: server.stopped)
    }
}

/// Stop's square or Start's triangle, drawn in the icons' weight; one turns into the other.
private struct RunGlyph: View {
    let stopped: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.textSecondary)
                .frame(width: 8, height: 8)
                .opacity(stopped ? 0 : 1)
                .scaleEffect(stopped ? 0.6 : 1)
            Play()
                .fill(Theme.textSecondary)
                .frame(width: 8, height: 9)
                .offset(x: 0.5)
                .opacity(stopped ? 1 : 0)
                .scaleEffect(stopped ? 1 : 0.6)
        }
    }

    private struct Play: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}
