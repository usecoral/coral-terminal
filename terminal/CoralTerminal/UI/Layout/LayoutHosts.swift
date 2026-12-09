import SwiftUI

/// The status strip along the window's bottom (F.3, Figma P5): the layout's `statusbar` items in a row. Empty in
/// every layout that ships, so it takes no room; a view of the person's own fills it (P4.1), each taking an equal
/// share of the width unless the layout gives it one.
struct LayoutStrip: View {
    let elements: [LayoutElement]
    let actions: CoralActions
    let ui: WorkspaceUI

    static let height: CGFloat = 28
    static let heights: ClosedRange<CGFloat> = 20...48

    /// The strip's height: the tallest its views ask for, 28 when none asks.
    static func height(_ elements: [LayoutElement]) -> CGFloat {
        elements.compactMap(\.view).filter { $0.height != nil }.map { $0.height(height, in: heights) }.max() ?? height
    }

    /// What the strip takes from the columns' height: none while it's empty.
    static func room(_ elements: [LayoutElement]) -> CGFloat {
        elements.isEmpty ? 0 : height(elements) + WorkspaceView.gap
    }

    var body: some View {
        if !elements.isEmpty {
            HStack(spacing: 4) {
                ForEach(elements, id: \.self) { element in
                    if let view = element.view {
                        YoursStripItem(view: view, ui: ui, actions: actions)
                    } else {
                        BarItem(element: element, actions: actions, ui: ui)
                    }
                }
                if !elements.contains(where: { $0.view != nil }) { Spacer(minLength: 0) }
            }
            .frame(height: Self.height(elements))
            .background(Theme.canvas, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.canvasHairline, lineWidth: 1))
            .clipShape(.rect(cornerRadius: 8))
            .padding(.top, WorkspaceView.gap)
        }
    }
}

/// Panels above the window (F.3, Figma P4): the layout's `floating` items. Empty in every layout that ships; a view
/// of the person's own is a panel that can be dragged anywhere (`YoursPanel`), and ⌥⌘F puts them all away.
struct LayoutFloating: View {
    let elements: [LayoutElement]
    let actions: CoralActions
    let ui: WorkspaceUI
    /// The window's size: a panel stays inside it.
    let window: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The panels that show, in the order they are drawn.
    static func shown(_ elements: [LayoutElement], ui: WorkspaceUI) -> [LayoutView] {
        ui.floatingHidden ? [] : elements.compactMap(\.view).filter { !ui.floatingClosed.contains($0.part) }
    }

    /// Where each panel that shows rests in a window of `window`: what one of the bar's items that is a block (L5)
    /// may have behind it.
    static func frames(_ elements: [LayoutElement], ui: WorkspaceUI, window: CGSize) -> [CGRect] {
        shown(elements, ui: ui).enumerated().map { YoursPanel.rest($0.element, index: $0.offset, window: window, ui: ui) }
    }

    var body: some View {
        let views = Self.shown(elements, ui: ui)
        ZStack(alignment: .topLeading) {
            ForEach(Array(views.enumerated()), id: \.element.part) { index, view in
                YoursPanel(view: view, index: index, window: window, ui: ui, actions: actions)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
    }
}

/// The strip under the top bar (T2.8): the layout's `tabbar` items across the window. Empty in Coral's own, so
/// it takes no room there.
struct LayoutTabBar: View {
    let elements: [LayoutElement]
    let actions: CoralActions
    let ui: WorkspaceUI
    let menus: TabMenus
    /// Each tab's mark, shared with the sidebar's rows: switching side and top flies them into place.
    let marks: Namespace.ID

    /// What the strip takes above the columns: none while it's empty.
    static func room(_ elements: [LayoutElement]) -> CGFloat {
        elements.isEmpty ? 0 : TabStrip.height + WorkspaceView.gap
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(elements, id: \.self) { element in
                switch element {
                case .tabStrip: TabStrip(actions: actions, ui: ui, menus: menus, marks: marks)
                default: EmptyView()
                }
            }
        }
        .frame(height: TabStrip.height)
        .padding(.horizontal, WorkspaceView.gap)
    }
}
