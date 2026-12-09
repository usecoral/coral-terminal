import CoralKit
import CoralParts
import SwiftUI

// A layout's notices (plan P4.2 L11, docs/36 §10.13, Figma L11.3 and L11.4). A layout's `"toast"` names a mod that
// draws Coral's plain notices, as herdr's layouts restyle every notification. Coral keeps the place, the time, the
// hold under the pointer and what the action does: the mod is told the notice and draws it, and its buttons run the
// notice's own action or put it away. Only plain notices (`Toast.plain`) are the mod's; every other is Coral's.

/// What a button of a layout's notices mod may run: the notice's own action (Undo, Move, Show) and putting it away.
enum NoticeAction: String, CaseIterable, Sendable {
    case act = "notice.act"
    case close = "notice.close"

    static let actions = allCases.map(\.rawValue)
}

/// A notice where Coral shows one: drawn by the layout's mod when it names one that draws and the notice is a plain
/// one, by Coral otherwise. Until the mod has drawn this notice Coral's own shows, so a mod that is slow or fails
/// never hides one.
struct LayoutNotice: View {
    let toast: Toast
    let ui: WorkspaceUI
    let actions: CoralActions
    var wraps = false
    /// The second pill's (V1.2: History); only Coral's own toasts have one.
    var onSecond: () -> Void = {}
    let onAction: () -> Void

    @State private var natural: CGSize = .zero
    @Environment(\.colorScheme) private var colorScheme

    /// The most room a notice takes: herdr's toast is 340 wide and 72 tall unless the mod says.
    static let largest = CGSize(width: 420, height: 96)
    static let least = CGSize(width: 80, height: 20)
    static let radius: CGFloat = 12

    var body: some View {
        let manager = PartsManager.shared
        let view = !toast.plain || ui.layoutPreviewHoldsViews ? nil : ui.layout.noticeView
        let place = view.map { ui.noticePlace(of: $0) }
        let drawn = place.map { manager.drawnPaneTab(ofCopy: $0.name) == toast.id.uuidString && PaneHeader.draws($0) } ?? false
        Group {
            // A drawing too small to read is no notice: Coral's own shows.
            if let place, let view, drawn, natural.width >= Self.least.width, natural.height >= Self.least.height {
                let name = manager.parts[view.part]?.name ?? view.part
                let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                PartSurface(tree: manager.tree(at: place), host: manager.host(at: place), name: name, keyboard: false)
                    .frame(width: min(natural.width, Self.largest.width), height: min(natural.height, Self.largest.height),
                           alignment: .topLeading)
                    .clipped()
                    .background { shape.fill(Theme.card).shadow(color: Theme.popoverShadow, radius: 14, y: 6) }
                    .overlay(shape.strokeBorder(Theme.popoverHairline, lineWidth: 1))
                    .clipShape(shape)
                    // VoiceOver hears what Coral said, not the mod's drawing.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(toast.text)
                    .accessibilityAddTraits(toast.action == nil ? [] : .isButton)
                    .accessibilityAction { if toast.action != nil { onAction() } }
            } else {
                ToastView(toast: toast, onAction: onAction, onSecond: onSecond, wraps: wraps)
            }
        }
        .background(alignment: .topLeading) {
            if let place, let view {
                // What the mod draws with all the room it wants, read off a copy never seen, pressed or read aloud.
                PartSurface(tree: manager.tree(at: place), host: PartHost(send: { _ in }, picture: manager.host(at: place).picture),
                            name: view.part)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { natural = $0 }
                    .hidden()
                    .disabled(true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onAppear { tell(place) }
        .onChange(of: place) { _, new in tell(new) }
        .onDisappear { if ui.noticeRun?.id == toast.id { ui.noticeRun = nil } }
    }

    /// The copy draws this notice, and its `notice.act` runs this notice's action.
    private func tell(_ place: PartPlace?) {
        ui.noticeRun = (toast.id, onAction)
        guard let place else { return }
        PartsManager.shared.setData(PartData.notice(actions.workspace, toast: toast, dark: colorScheme == .dark), at: place)
    }
}

extension WorkspaceWindowController {
    /// A named action from a button of a notices' copy (`name`: the copy in the runner). True when it was the
    /// notices', run or not: only for the notice the copy drew, while it still shows, in the window the copy is of.
    static func runNoticeAction(_ action: PartAction, view: String, copy name: String) -> Bool {
        guard let known = NoticeAction(rawValue: action.action),
              let controller = all.first(where: { window in window.ui.layout.noticeView.map { window.ui.noticePlace(of: $0).name } == name }) else { return false }
        let ui = controller.ui
        guard ui.layout.noticeView?.part == view, let toast = controller.model.toast, toast.plain,
              PartsManager.shared.drawnPaneTab(ofCopy: name) == toast.id.uuidString else { return true }
        switch known {
        case .act:
            guard toast.action != nil, controller.canOpenTerminal, !controller.askIsUp, let run = ui.noticeRun, run.id == toast.id else { return true }
            run.run()
        case .close:
            controller.actions.dismissToast()
        }
        return true
    }
}
