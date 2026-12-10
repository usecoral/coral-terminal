import SwiftUI

/// Everything "Make it yours" lays over the window (P3.3), as one modifier: pick mode's outlines and the request box
/// (Figma W2, W6), the list of layouts (Z2), the one-time skill offer (W7), and the two things they watch. The window puts it under its tips
/// and its trust layer, so nothing here can cover an ask; none of it dims anything.
struct YoursLayers: ViewModifier {
    let ui: WorkspaceUI
    let actions: CoralActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(PickAnchorKey.self) { anchors in
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        PickLayer(ui: ui, anchors: anchors, proxy: proxy)
                        PartAskLayer(ui: ui, actions: actions, anchors: anchors, proxy: proxy)
                    }
                }
            }
            // The list of layouts (⌃⇧L, L9; Figma Z2): over the layout it shows behind itself.
            // It says who made each layout, and shows no look itself: what is drawn in Coral's own list stays Coral's
            // (each kept layout's small drawing is in its own look).
            .overlay { LayoutListLayer(ui: ui).environment(\.look, nil) }
            // History (V1.2, Figma H2): Coral's own panel, in Coral's own colors whatever the look.
            .overlay { HistoryPanelLayer(ui: ui).environment(\.look, nil) }
            // The pictures the window's layouts paint with (L6) are read while the window is there.
            .modifier(LayoutPicturesHeld(ui: ui))
            // The offer sits low in the window, and never comes while the person types a request or points.
            .overlay(alignment: .bottom) {
                let places = ui.partAsk == nil && !ui.pickMode ? SkillOfferFlow.shared.offered : nil
                ZStack {
                    if let places {
                        SkillOfferCard(places: places) { ticked in
                            let outcomes = SkillOfferFlow.shared.add(ticked)
                            ui.showToast(Toast(text: SkillOfferFlow.summary(outcomes)))
                        } onNotNow: {
                            SkillOfferFlow.shared.notNow()
                        }
                        // It asks before writing into an agent's folder: Coral's own colors, whatever the look.
                        .environment(\.look, nil)
                        .padding(.bottom, 150)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
                    }
                }
                .animation(Motion.standard, value: places != nil)
            }
            // A change on disk loaded (not what was there at start, not Try again): once that follows a request sent
            // through a way in, the skill offer may come.
            .onChange(of: PartsManager.shared.changesLoaded) { SkillOfferFlow.shared.changeLoaded() }
            // An agent's ask coming in ends pick mode: an ask is never covered or pointed at.
            .onChange(of: actions.workspace.totalNeedsCount) { old, new in ui.needsCountChanged(from: old, to: new) }
    }
}
