import CoralKit
import CoralParts
import SwiftUI

// A layout's own header on every framed side of the canvas (plan P4.2 L8, docs/36 §10.8), as herdr's layouts draw a
// pane's title bar with a mod. Decided by the user, 2026-11-13: it takes the place of Coral's own row (the name, the
// Chat and Terminal switch, All code, the changes chip, Hand off). Nothing of that row is a trust piece: needs you
// stays in the bar and an ask stays Coral's card. What the row did stays on its keys, in ⌘K and in the header's
// right-click menu, and the view's own buttons may run them for the tab they sit on, and for no other.

/// A side of the canvas: the first (a tab on its own, or a pair's left) and the second.
enum PaneSide: Int, CaseIterable, Sendable {
    case first, second
}

/// What a header's view is told of the side it sits on: what Coral's own row showed, and nothing a view would need
/// a power for (no path, no transcript).
struct PaneFacts: Equatable, Sendable {
    var side: PaneSide
    /// Whether the tab is one of a pair.
    var paired: Bool
    /// The open side: the one that takes the keyboard.
    var open: Bool
    /// The pair shows this side alone (⇧⌘↩).
    var zoomed: Bool
    /// The side is too narrow for a full row (`TabSplit.fullHeaderWidth`): where Coral's own row keeps only its
    /// switch and its changes chip.
    var compact: Bool
    var face: TabFace
    /// Whether the tab has both faces to switch between.
    var switches: Bool
    /// "+38 −12" when the tab's agent changed files this turn.
    var changes: String?
    var position: LayoutPaneFrame.Header.Position

    var sideName: String { paired ? (side == .first ? "left" : "right") : "only" }
}

extension WorkspaceUI {
    /// Where a header's view runs for one side of this window: a copy of its own for each side, as one herdr mod runs
    /// once a pane. A copy belongs to the side, not to the tab: switching tabs hands it other data and it draws
    /// again, with no load in between. Each window has its own, so one window's header never shows another's tab.
    func headerPlace(_ side: PaneSide, of view: LayoutView) -> PartPlace {
        PartPlace(id: view.part, block: PaneHeader.key(side, window: serial))
    }

    /// The header copies a layout holds in this window, each with what the file says it is for.
    func headerPlaces(of layout: CoralLayout) -> [PartPlace: JSONValue?] {
        guard let view = layout.headerView else { return [:] }
        return Dictionary(uniqueKeysWithValues: PaneSide.allCases.map { (headerPlace($0, of: view), view.props) })
    }
}

/// A layout's header on one side: the view's tree in a strip as tall as the file says, edge to edge, with nothing of
/// Coral's around it.
struct PaneHeader: View {
    let header: LayoutPaneFrame.Header
    let tab: TabItem
    let facts: PaneFacts
    let ui: WorkspaceUI
    let actions: CoralActions
    /// False for a header that shows only under the pointer (`"reveal": "hover"`) while the pointer is elsewhere: its
    /// room is kept and nothing of it is drawn, pressed or read.
    var revealed = true
    /// A hand-off of this tab is under way: Coral's line under the header has its button.
    var handingOff = false

    /// A copy's key among a view's blocks: never a node's id (an id has no underscore) nor a path's form (`_1_3`).
    static func key(_ side: PaneSide, window: Int) -> String { "_h\(side.rawValue)_\(window)" }

    /// The side and the window of a header's copy, from its name in the runner (`<view>.b._h0_3`); nil for any other
    /// copy.
    static func place(ofCopy name: String) -> (side: PaneSide, window: Int)? {
        guard let marker = name.range(of: ".b._h") else { return nil }
        let parts = name[marker.upperBound...].split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 2, let side = Int(parts[0]).flatMap(PaneSide.init(rawValue:)), let window = Int(parts[1]) else { return nil }
        return (side, window)
    }

    /// Whether a header's copy has something to draw. Until it has, and whenever its view is missing, never loaded,
    /// stopped by its own failing or let go by the runner, Coral's own row shows: a layout takes nothing away by
    /// naming a header that isn't there to draw. It goes by this side's own copy, which may fail where the view's
    /// own draws (its code may say something else for `slot: "header"`).
    @MainActor static func draws(_ place: PartPlace?) -> Bool {
        guard let place, PartsManager.shared.tree(at: place) != nil else { return false }
        if case .stopped = PartsManager.shared.parts[place.id]?.problem { return false }
        return true
    }

    var body: some View {
        let manager = PartsManager.shared
        let place = ui.headerPlace(facts.side, of: header.view)
        let name = manager.parts[header.view.part]?.name ?? header.view.part
        // What is drawn names the tab it was drawn for. For the moment after the side shows another tab, the old
        // words are still there: they take no press until the copy has drawn for this one.
        let fresh = manager.drawnPaneTab(ofCopy: place.name) == tab.id
        // A strip: what the view draws is centered top to bottom, as in the status strip.
        PartSurface(tree: manager.tree(at: place), host: manager.host(at: place, project: tab.projectID, tab: tab.id), name: name, alignment: .leading,
                    keyboard: false)
            // The right-click here is Coral's own menu: a node's own `menu` would stand in its place.
            .environment(\.partMenus, false)
            .allowsHitTesting(fresh && revealed)
            .opacity(revealed ? 1 : 0)
            .frame(maxWidth: .infinity)
            .frame(height: header.height)
            .clipped()
            .contentShape(.rect)
            .contextMenu { PaneHeaderMenu(tab: tab, facts: facts, view: header.view, name: name, ui: ui, actions: actions, handingOff: handingOff) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(tab.isAgent && tab.agentName != tab.title ? "\(tab.title), \(tab.agentName), header" : "\(tab.title), header")
            .accessibilityHidden(!revealed)
    }
}

/// Keeps a header's copy for one side running and told of its tab while the side is on screen, whether Coral's own
/// row or the header shows there: the copy has to draw before there is a header to show.
struct PaneHeaderFeed: ViewModifier {
    let place: PartPlace?
    /// The tab's project, where the header's powers run.
    var project: String? = nil
    let data: JSONValue?

    func body(content: Content) -> some View {
        content
            .onAppear { start(place) }
            .onDisappear { if let place { PartsManager.shared.disappeared(place) } }
            .onChange(of: place) { old, new in
                if let old { PartsManager.shared.disappeared(old) }
                start(new)
            }
            .onChange(of: data) { _, new in
                if let place, let new { PartsManager.shared.setData(new, at: place, project: project) }
            }
    }

    private func start(_ place: PartPlace?) {
        guard let place else { return }
        if let data { PartsManager.shared.setData(data, at: place, project: project) }
        PartsManager.shared.appeared(place)
    }
}

/// The header's room in a layout that only shows behind the list and was never kept (L9): empty. None of the view's
/// code draws before the person says keep.
struct PaneHeaderHeld: View {
    let height: CGFloat

    var body: some View {
        Rectangle()
            .fill(Theme.overlay(0.04))
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel("A header's place, empty until the layout is kept")
    }
}

/// What a right-click on a layout's header offers: everything Coral's own row did, by the same names, then the view's
/// own section. The menu is the system's, so no view draws or covers it.
struct PaneHeaderMenu: View {
    let tab: TabItem
    let facts: PaneFacts
    let view: LayoutView
    let name: String
    let ui: WorkspaceUI
    let actions: CoralActions
    /// A hand-off of this tab is under way: Coral's line under the header has its button.
    var handingOff = false

    var body: some View {
        // As Coral's own row has them: the switch and All code for an agent with both faces, the changes for one
        // that isn't a tab the start card started, hand off for any agent.
        let launched = actions.workspace.launches[tab.id] != nil
        if facts.switches {
            Button(facts.face == .chat ? "Show Terminal" : "Show Chat") { PaneHeaderAction.face.run(on: tab, ui: ui, actions: actions) }
            Button("All code") {
                PaneHeaderAction.focus.run(on: tab, ui: ui, actions: actions)
                ui.toggleAllCode(for: tab)
            }
        }
        if tab.isAgent, !launched, ui.changes(for: tab) != nil {
            Button(ui.changesShown[tab.id] == nil ? "Show changes" : "Hide changes") { PaneHeaderAction.changes.run(on: tab, ui: ui, actions: actions) }
        }
        if tab.isAgent {
            // Coral's own words on Coral's own menu: it types into the agent, so no view's button runs it.
            Button("Hand off to a fresh session") { actions.perform(.tabHandOff(tab.id)) }
                .disabled(handingOff)
        }
        Divider()
        Button("New Terminal beside") { PaneHeaderAction.splitNew.run(on: tab, ui: ui, actions: actions) }
        if facts.paired {
            Button("Swap sides") { PaneHeaderAction.swap.run(on: tab, ui: ui, actions: actions) }
            Button(facts.zoomed ? "Show both sides" : "Show one side") { PaneHeaderAction.zoom.run(on: tab, ui: ui, actions: actions) }
            Button("Separate the tabs") { PaneHeaderAction.separate.run(on: tab, ui: ui, actions: actions) }
        }
        Divider()
        Button(facts.paired ? "Close this side" : "Close tab") { PaneHeaderAction.close.run(on: tab, ui: ui, actions: actions) }
        if PartsManager.shared.isAvailable {
            Section(name) {
                Button("Change this…") { ui.openAsk(.part(id: view.part, name: name), anchor: .placed(id: view.part)) }
                if ui.canShare(mod: view.part) { Button("Share…") { ui.openShare(.mod(view.part), name: name) } }
            }
        }
    }
}

/// What a button of a header's view may run with nothing granted: the commands of the tab it sits on, the ones
/// Coral's own row and the tab's menu have, by their own names. The tab is never the view's to say: whatever
/// arguments it sends are dropped, and the tab is the one its side shows when the person presses.
///
/// Not Hand off: it types Coral's request into the agent, and a button's words are the view's. It stays on its key
/// and on Coral's own menu.
enum PaneHeaderAction: String, CaseIterable, Sendable {
    case close = "tab.close"
    case focus = "tab.focus"
    case changes = "tab.changes"
    case splitNew = "split.new"
    case zoom = "split.zoom"
    case swap = "split.swap"
    case separate = "split.separate"
    case face = "agent.face"

    static let actions = allCases.map(\.rawValue)

    /// Runs it on `tab`, as the row's own button, the key or the tab's menu would.
    @MainActor func run(on tab: TabItem, ui: WorkspaceUI, actions: CoralActions) {
        let model = actions.workspace
        // The side that was pressed becomes the open one first, as a click anywhere on it does; a close needs none.
        if self != .close, model.selectedTabID != tab.id {
            ui.hideCard()
            actions.perform(.tabFocus(tab.id))
        }
        switch self {
        case .focus: ui.focusTerminal()
        case .close: actions.perform(.tabClose(tab.id))
        case .changes:
            guard ui.changes(for: tab) != nil else { return }
            let opening = ui.changesShown[tab.id] == nil
            ui.toggleChanges(for: tab)
            // The pane's keys (J, K, N, P) need the keyboard, which the composer or terminal holds: as the row's chip.
            if opening { NSApp.keyWindow?.makeFirstResponder(nil) }
        case .splitNew: actions.perform(.splitNew(tab.id))
        case .zoom: if model.split(of: tab.id) != nil { actions.perform(.splitZoom(tab.id)) }
        case .swap: actions.perform(.splitSwap(tab.id))
        case .separate: actions.perform(.splitSeparate(tab.id))
        case .face: ui.toggleFace(tab)
        }
    }
}

extension WorkspaceReading {
    /// The tabs the canvas shows side by side, first to second: the open tab alone, or its pair's two.
    var canvasSides: [TabItem] {
        guard let tab = selectedTab else { return [] }
        guard let pair = split(of: tab.id), let left = tabs.first(where: { $0.id == pair.left }),
              let right = tabs.first(where: { $0.id == pair.right }) else { return [tab] }
        return [left, right]
    }
}

extension WorkspaceWindowController {
    /// A named action from a button of a header's copy (`name`: the copy in the runner). True when it was one of the
    /// header's own, run or not. It is run only for the window the copy belongs to, while that window's layout
    /// draws this view as its header, its canvas shows a tab on that side, the header on screen was drawn for that
    /// tab, and no sheet or ask of Coral's is up.
    static func runHeaderAction(_ action: PartAction, view: String, copy name: String) -> Bool {
        guard let known = PaneHeaderAction(rawValue: action.action), let place = PaneHeader.place(ofCopy: name) else { return false }
        guard let controller = all.first(where: { $0.ui.serial == place.window }) else { return true }
        let ui = controller.ui, model = controller.model
        let sides = model.canvasSides
        guard !ui.layoutPreviewHoldsViews, let frame = ui.layout.paneFrame, frame.header?.view.part == view,
              frame.frames(paired: sides.count == 2), !ui.homeShown, ui.yoursTab == nil, !ui.connectionsShown,
              sides.indices.contains(place.side.rawValue) else { return true }
        let tab = sides[place.side.rawValue]
        // The words under the pointer are the ones drawn for this tab, and nothing of Coral's waits for an answer.
        guard PartsManager.shared.drawnPaneTab(ofCopy: name) == tab.id, controller.canOpenTerminal, ui.layoutList == nil else { return true }
        known.run(on: tab, ui: ui, actions: controller.actions)
        return true
    }
}
