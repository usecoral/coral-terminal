import CoralParts
import SwiftUI

// A layout's agent and Terminal blocks (L12, docs/36 §10.14; Figma L12.1 to L12.4): one tab apart from the open one,
// drawn by Coral as its tab draws it: Coral's name row, its face, its ask card, Coral's amber edge when it needs you.

extension WorkspaceUI {
    /// What each block of the drawn tree holds now (`BlockHolding`).
    func holding(_ frames: LayoutFrames?, model: any WorkspaceReading) -> BlockHolding {
        guard let frames, !frames.shownHolders.isEmpty, !layoutPreviewHoldsViews else { return .none }
        let canvasShowsTab = !homeShown && !(connectionsShown && model.selectedProject != nil) && yoursTab == nil
        return BlockHolding.solve(holders: frames.shownHolders.map { ($0.key, $0.element) },
                                  tabs: model.scopeTabs().map(BlockHolding.Candidate.init),
                                  canvas: canvasShowsTab ? model.canvasSides.map(\.id) : [],
                                  open: model.selectedTabID, pick: agentPick, moved: movedToBlock)
    }

    /// The agent a layout's agent block shows (`agent.focus`). A Show here made for another pick is over.
    func pickAgent(_ id: String) {
        if agentPick != id { movedToBlock = nil }
        agentPick = id
    }

    /// The next (1) or the previous (-1) agent of `tabs` in the agent block (`agent.next`, `agent.prev`), from the one
    /// it shows; false with no agent to go to.
    @discardableResult
    func pickAgent(step: Int, in tabs: [TabItem]) -> Bool {
        var agents = tabs.filter(\.isAgent).map(\.id)
        guard !agents.isEmpty else { return false }
        // `agents.order` first, in its order; the rest after them as the list has them.
        if !agentOrder.isEmpty {
            let first = agentOrder.filter(agents.contains)
            agents = first + agents.filter { !first.contains($0) }
        }
        // From the last pick, so two quick steps are two; else from what the block showed when last drawn.
        let shown = agentPick.flatMap { agents.contains($0) ? $0 : nil } ?? blockHolding.shows.values.lazy.compactMap { shows -> String? in
            switch shows {
            case .tab(let id), .onCanvas(let id, _): agents.contains(id) ? id : nil
            case .nothing: nil
            }
        }.first
        let next = shown.flatMap { agents.firstIndex(of: $0) }.map { ($0 + step + agents.count) % agents.count }
            ?? (step > 0 ? 0 : agents.count - 1)
        pickAgent(agents[next])
        return true
    }

    /// Show here, on a block that says its tab is on the canvas: the block holds it, and the canvas says where it is.
    func moveIntoBlock(_ tab: String, agent: Bool) {
        if agent { agentPick = tab }
        movedToBlock = tab
    }

    /// Show here, on the canvas that says its tab is in a block: the canvas holds it again.
    func takeBackFromBlock() {
        movedToBlock = nil
        focusTerminal()
    }
}

/// One agent's or one Terminal's block, at its frame: the tab's page, or a line that says where the tab is.
struct HeldTab: View {
    let holder: LayoutFrames.Holder
    let shows: BlockHolding.Shows
    let actions: CoralActions
    let ui: WorkspaceUI
    let store: SurfaceStore
    let menus: TabMenus
    let starter: TabStarter
    private var model: any WorkspaceReading { actions.workspace }

    /// Under this size an ask is not drawn in the block (its card needs the room, and a card cut off could be
    /// answered unread): the block says so, the tab shows it, and the keys answer nothing from the block.
    static let cardLeast = CGSize(width: 320, height: 360)

    static func drawsCard(_ size: CGSize) -> Bool { size.width >= cardLeast.width && size.height >= cardLeast.height }
    /// From this width the block's name row has room for the changes chip too.
    static let wide: CGFloat = 520

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tab = shownTab
        ZStack {
            switch shows {
            case .tab(let id):
                if let tab, tab.status == .needsYou, !Self.drawsCard(holder.frame.size) {
                    narrowAsk(tab)
                } else {
                    MainPane(actions: actions, ui: ui, store: store, menus: menus, starter: starter,
                             held: MainPane.Held(key: holder.key, tab: id, wide: holder.frame.width >= Self.wide))
                        .id(id)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 4)))
                }
            case .onCanvas(let id, let movable):
                if let tab = model.tabs.first(where: { $0.id == id }) {
                    onCanvas(tab, movable: movable)
                        .transition(.opacity)
                }
            case .nothing:
                nothing
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: shows)
        .frame(width: holder.frame.width, height: holder.frame.height)
        // Coral's amber edge on a block whose tab needs the person, over whatever the layout paints (Figma L12.3).
        .overlay {
            RoundedRectangle(cornerRadius: MainPane.radius)
                .strokeBorder(Theme.needs, lineWidth: PaneLine.own)
                .opacity(tab?.status == .needsYou ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: tab?.status == .needsYou)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label(tab))
    }

    /// The tab the block holds or says is on the canvas.
    private var shownTab: TabItem? {
        switch shows {
        case .tab(let id), .onCanvas(let id, _): model.tabs.first { $0.id == id }
        case .nothing: nil
        }
    }

    private func label(_ tab: TabItem?) -> String {
        guard let tab else { return holder.element == .agent ? "Agent block" : "Terminal block" }
        return "\(name(tab)), \(tab.isAgent ? "agent" : "Terminal")"
    }

    private func name(_ tab: TabItem) -> String { tab.isAgent ? tab.agentName : tab.title }

    /// Coral's name row, without the buttons: a block that shows no tab still says whose it is.
    private func nameRow(_ tab: TabItem) -> some View {
        HStack(spacing: 10) {
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 30)
                .padding(.horizontal, 2)
                .help(HeaderBranchLine.tip(tab))
            VStack(alignment: .leading, spacing: 1) {
                // As the pane header (Figma PH2): the tab's name, then the branch with its icon.
                Text(tab.title)
                    .font(TypeScale.name)
                    .tracking(-0.2)
                    .foregroundStyle(Theme.textPrimary)
                    .help(HeaderBranchLine.tip(tab))
                HeaderBranchLine(tab: tab)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: MainPane.headerRowHeight)
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .padding(.vertical, MainPane.headerPadding)
    }

    /// The block's tab is on the canvas (Figma L12.2): one tab, one place.
    private func onCanvas(_ tab: TabItem, movable: Bool) -> some View {
        card {
            nameRow(tab)
            Spacer(minLength: 0)
            VStack(spacing: 14) {
                Text("\(name(tab)) is in the tab")
                    .font(TypeScale.name)
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                if movable {
                    CTButton("Show here") { ui.moveIntoBlock(tab.id, agent: holder.element == .agent) }
                        .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
    }

    /// Too narrow for the card of an ask (Figma L12.3's weak spot): the block says so and the tab shows it.
    private func narrowAsk(_ tab: TabItem) -> some View {
        card {
            nameRow(tab)
            Spacer(minLength: 0)
            VStack(spacing: 14) {
                Text("Needs you")
                    .font(TypeScale.name)
                    .foregroundStyle(Theme.needsText)
                CTButton("Show in tab") {
                    ui.hideHome()
                    // Moved here by Show here, it is the open tab already: the canvas takes it back.
                    if ui.movedToBlock == tab.id {
                        ui.takeBackFromBlock()
                    } else {
                        actions.perform(.tabFocus(tab.id))
                        ui.focusTerminal()
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
    }

    /// Nothing to hold: herdr's own words for an agent block with no agent; a Terminal block says which title.
    @ViewBuilder
    private var nothing: some View {
        // Behind the list of layouts no tab is held (its views and pictures are held too): nothing is said.
        let said: String? = switch holder.element {
        case .agent: "No agents yet"
        case .terminal(let title) where title != LayoutElement.noTerminal: "No Terminal named \(PartFinding.plain(title, limit: 60))"
        default: nil
        }
        let words = ui.layoutPreviewHoldsViews ? nil : said
        card {
            Spacer(minLength: 0)
            if let words {
                Text(words)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            Spacer(minLength: 0)
        }
    }

    /// The block's card, as the canvas draws its own.
    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0, content: content)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
            .clipShape(.rect(cornerRadius: MainPane.radius))
            .overlay(RoundedRectangle(cornerRadius: MainPane.radius).strokeBorder(Theme.canvasHairline, lineWidth: 1))
    }
}

/// The canvas whose tab Show here moved into a block (Figma L12.2, the other way round).
struct LentTabNote: View {
    let tab: TabItem
    let ui: WorkspaceUI

    var body: some View {
        VStack(spacing: 14) {
            Text("\(tab.isAgent ? tab.agentName : tab.title) is in a block")
                .font(TypeScale.name)
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
            CTButton("Show here") { ui.takeBackFromBlock() }
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}
