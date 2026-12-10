import SwiftUI

/// The ⌘N composer (B1, B2): the start card floating over the canvas and the inspector on a dim, the open tab
/// still under it; the sidebar and the top bar stay live and undimmed. The card is 600 wide (less on a narrow
/// canvas), centered on the canvas and 64 pt below its top, with a Group chip before the agent chip. It opens
/// growing from the New agent button's corner (a fade, from 0.96 and 8 pt above) and closes with a quick fade;
/// Reduce Motion fades only. A click on the dim closes it; on ↵ the whole layer fades so only the card's copy
/// flies into the sidebar, and it comes back if nothing started.
struct QuickComposer: View {
    let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    let ui: WorkspaceUI
    let menus: TabMenus
    let starter: TabStarter
    /// The canvas, and the canvas with the inspector (what the dim covers), in the layer's coordinates.
    let canvas: CGRect
    let covered: CGRect

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 600
    static let top: CGFloat = 64

    var body: some View {
        ZStack(alignment: .topLeading) {
            // A mod's offer names its project (K10); ⌘N's is the open one.
            if ui.composerShown, let project = ui.composerOffer.flatMap({ offer in model.projects.first { $0.id == offer.projectID } })
                ?? model.selectedProject {
                SlotDim(opacity: colorScheme == .dark ? 0.32 : 0.18, cornerRadius: MainPane.radius) {
                    ui.hideComposer()
                }
                .frame(width: max(covered.width, 0), height: max(covered.height, 0))
                .padding(.leading, covered.minX)
                .padding(.top, covered.minY)
                .transition(.opacity)
                let width = max(min(Self.width, canvas.width - 48), 0)
                StartCard(actions: actions, ui: ui, menus: menus, starter: starter, project: project, floating: true)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityLabel(ui.composerOffer.map { "New agent, \($0.sourceLine)" } ?? "New agent")
                    .padding(.leading, canvas.midX - width / 2)
                    .padding(.top, canvas.minY + Self.top)
                    .id(ui.composerOffer.map { "\(project.id)/\($0.id)" } ?? project.id)
                    .transition(cardTransition)
                    .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // ↵ pressed: the dim and the card fade while the copy flies; they come back if nothing started.
        .opacity(ui.composerLifted ? 0 : 1)
        .allowsHitTesting(ui.composerShown && !ui.composerLifted)
    }

    /// In: a fade, growing from 0.96 at the corner toward the New agent button (the sidebar's side), sliding 8 pt
    /// down. Out: a quick fade.
    private var cardTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let corner: UnitPoint = ui.layout.sidebarLeads ? .topLeading : .topTrailing
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: corner)).combined(with: .offset(y: -8)),
            removal: .opacity)
    }
}
