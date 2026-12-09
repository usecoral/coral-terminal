import CoralKit
import CoralParts
import SwiftUI

// Mods floating over the nodes of the window's tree (plan P4.2 L10, docs/36 §10.12, Figma L10.1 to L10.3), drawn as
// herdr draws them: Coral's panel around what the mod draws (the card's color, a line, rounded corners, a shadow, 5
// points above and below), as large as what the mod draws, on one edge of its node and a third along it, 12 points
// in. Dragged from anywhere on it, it follows the pointer, the twelve spots it could land on show over its node, and
// on release it springs to the nearest one. With `peek` on a side edge it is a drawer: the panel shows the edge side
// of the mod until it is pointed at, then widens to show all of it. Nothing inside moves; only the cut does.

/// Every mod floating over a node that shows, each over its node, above the columns and under Coral's own bar items
/// and the trust layer. None while ⌥⌘F has put the floating panels away.
struct LayoutFloats: View {
    let frames: LayoutFrames
    let ui: WorkspaceUI
    let actions: CoralActions

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !ui.floatingHidden {
                ForEach(frames.floats, id: \.path) { group in
                    ForEach(group.floating, id: \.id) { float in
                        YoursFloat(float: float, room: group.room, ui: ui, actions: actions)
                            .zIndex(ui.floatDragged == float.id ? 1 : 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One mod floating over a node: `room` is the node's own box, in window points.
struct YoursFloat: View {
    let float: LayoutFloat
    let room: CGRect
    let ui: WorkspaceUI
    let actions: CoralActions

    /// What the mod draws, as last measured: the panel is this large inside its frame.
    @State private var natural: CGSize = .zero
    /// How far it has been dragged, while it is.
    @State private var drag: CGSize?
    /// Whether the drag gesture is live: it goes false on a cancel too (another app comes forward), when `onEnded`
    /// never runs.
    @GestureState private var live = false
    /// Whether the spots it could land on show: on from the drag's start to its end, faded.
    @State private var carrying = false
    /// The spot it was let go on, until the layout says so: it springs there at once.
    @State private var landing: LayoutClicks.Spot.Place?
    /// A drawer slid all the way out.
    @State private var open = YoursFloat.startsOpen
    @State private var hovered = false
    @State private var hoverWait: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// The room above and below what the mod draws, its line, and its corners: herdr's own.
    static let pad: CGFloat = 5
    static let line: CGFloat = 1
    static let radius: CGFloat = 12
    /// How long the pointer rests before a drawer opens, so passing over it on the way elsewhere does nothing, and
    /// how long after it leaves the drawer closes.
    static let openWait = Duration.milliseconds(120)
    static let closeWait = Duration.milliseconds(400)
    /// Whether drawers start open: `-SampleFloatOpen 1`, in a Debug build, for renders (nothing is pointed at then).
    static var startsOpen: Bool {
        #if DEBUG
        LaunchArgument.integer("SampleFloatOpen") == 1
        #else
        false
        #endif
    }

    /// A mod that never loaded says so on a line this large.
    static let trouble = CGSize(width: 260, height: 52)

    private var filed: LayoutClicks.Spot.Place { .init(edge: float.edge, align: float.align) }
    private var spot: LayoutClicks.Spot.Place { landing ?? filed }
    private var isDrawer: Bool { float.peek != nil && spot.edge.isSide }

    var body: some View {
        let manager = PartsManager.shared
        let place = float.place
        let part = manager.parts[float.view.part]
        let name = part?.name ?? float.view.part
        let tree = manager.tree(at: place)
        let troubled = part == nil || part?.neverLoaded == true || (tree == nil && part?.problem != nil)
        // What the mod draws, held to the node's room less the margin and the panel's own.
        let wants = troubled ? Self.trouble : natural
        let content = CGSize(width: min(wants.width, max(room.width - 2 * (LayoutFloat.margin + Self.line), 0)),
                             height: min(wants.height, max(room.height - 2 * (LayoutFloat.margin + Self.pad + Self.line), 0)))
        let shown = isDrawer ? LayoutFloat.cut(width: content.width, peek: CGFloat(float.peek ?? 0), open: open ? 1 : 0) : content.width
        let outer = CGSize(width: shown + 2 * Self.line, height: content.height + 2 * (Self.pad + Self.line))
        let rest = LayoutFloat.frame(size: outer, edge: spot.edge, align: spot.align, in: room)
        let at = drag.map { rest.offsetBy(dx: $0.width, dy: $0.height) } ?? rest
        let empty = content.width < 1 || content.height < 1
        ZStack(alignment: .topLeading) {
            if carrying {
                let target = Self.place(LayoutFloat.snap(CGPoint(x: at.midX, y: at.midY), in: room))
                YoursFloatSpots(room: room, target: target,
                                landing: LayoutFloat.frame(size: outer, edge: target.edge, align: target.align, in: room))
                    .transition(.opacity)
            }
            if !empty {
                panel(name: name, tree: tree, troubled: troubled, content: content, shown: shown, rest: rest)
                    .frame(width: outer.width, height: outer.height)
                    .offset(x: at.minX, y: at.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .topLeading) {
            // What the mod draws with all the room it wants, read off a copy never seen, pressed or read aloud.
            PartSurface(tree: tree, host: PartHost(send: { _ in }, picture: manager.host(at: place).picture), name: name)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { natural = $0 }
                .hidden()
                .disabled(true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: filed) { _, _ in landing = nil }
        // A drag cancelled before its end: back where it rests, as Esc would.
        .onChange(of: live) { _, now in
            guard !now, drag != nil else { return }
            ui.floatDragged = nil
            withAnimation(reduceMotion ? nil : .spring(duration: LayoutFloat.snapSeconds, bounce: 0.15)) { drag = nil }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { carrying = false }
        }
        // Where it rests is what one of the bar's items may have behind it (L5); not while it is carried.
        .onChange(of: empty ? CGRect.null : rest, initial: true) { _, frame in
            ui.floatFrames[float.id] = frame.isNull ? nil : frame
        }
        .onDisappear {
            ui.floatFrames[float.id] = nil
            if ui.floatDragged == float.id { ui.floatDragged = nil }
            hoverWait?.cancel()
        }
        .modifier(YoursFloatShowing(float: float, spot: spot, hovered: hovered, dragging: drag != nil, actions: actions))
    }

    private func panel(name: String, tree: PartNode?, troubled: Bool, content: CGSize, shown: CGFloat, rest: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        return Group {
            if troubled {
                YoursTrouble(name: name)
                    .frame(width: content.width, height: content.height, alignment: .topLeading)
            } else {
                // The press carries this window and its open project: a copy two windows hold counts only in its own (L1).
                PartSurface(tree: tree, host: PartsManager.shared.host(at: float.place, project: actions.workspace.selectedProjectID,
                                                                       window: ObjectIdentifier(ui)), name: name)
                    .frame(width: content.width, height: content.height, alignment: .topLeading)
            }
        }
        // A drawer is held to its edge: the side away from it is what the cut hides.
        .frame(width: shown, height: content.height, alignment: spot.edge == .right ? .trailing : .leading)
        .clipped()
        .padding(.vertical, Self.pad)
        .padding(Self.line)
        .background {
            shape.fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: drag == nil ? 18 : 28, y: drag == nil ? 6 : 14)
        }
        .overlay(shape.strokeBorder(drag == nil ? Theme.popoverHairline : Theme.coral, lineWidth: Self.line))
        .clipShape(shape)
        .opacity(drag == nil ? 1 : 0.92)
        .contentShape(shape)
        .onHover { over in hover(over) }
        .gesture(DragGesture(minimumDistance: LayoutFloat.dragStart, coordinateSpace: .global)
            .updating($live) { _, live, _ in live = true }
            .onChanged { value in
                if drag == nil {
                    ui.floatDragged = float.id
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { carrying = true }
                }
                drag = value.translation
            }
            .onEnded { value in
                let center = CGPoint(x: rest.midX + value.translation.width, y: rest.midY + value.translation.height)
                drop(on: Self.place(LayoutFloat.snap(center, in: room)))
            })
        .contextMenu { YoursFloatMenu(float: float, name: name, ui: ui) }
        // Whose it is, on a rest of the pointer: a mod looks like Coral's own panel, so its name is a hover away.
        .help(name)
        .pickTarget(.block(id: float.view.part, key: float.id), name: name)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), floating")
        .accessibilityValue(Self.words(spot) + (isDrawer ? (open ? ", expanded" : ", collapsed") : ""))
        .accessibilityAction(named: "Move to the next spot") { move(by: 1) }
        .accessibilityAction(named: "Move to the previous spot") { move(by: -1) }
        .modifier(DrawerAction(isDrawer: isDrawer, open: open) { slide(open: !open) })
    }

    // MARK: Moving it

    private static func place(_ snapped: (LayoutFloat.Edge, LayoutFloat.Align)) -> LayoutClicks.Spot.Place {
        .init(edge: snapped.0, align: snapped.1)
    }

    /// The twelve spots in the order VoiceOver's next and previous walk them: around the node, clockwise from the top.
    static let spots: [LayoutClicks.Spot.Place] = LayoutFloat.Edge.allCases.flatMap { edge in
        LayoutFloat.Align.allCases.map { LayoutClicks.Spot.Place(edge: edge, align: $0) }
    }

    /// A spot as VoiceOver says it: "right edge, middle".
    static func words(_ spot: LayoutClicks.Spot.Place) -> String {
        let along = switch spot.align {
        case .start: spot.edge.isSide ? "top" : "left end"
        case .center: "middle"
        case .end: spot.edge.isSide ? "bottom" : "right end"
        }
        return "\(spot.edge.rawValue) edge, \(along)"
    }

    private func drop(on target: LayoutClicks.Spot.Place) {
        ui.floatDragged = nil
        let spring: Animation? = reduceMotion ? nil : .spring(duration: LayoutFloat.snapSeconds, bounce: 0.15)
        withAnimation(spring) {
            drag = nil
            landing = target == filed ? nil : target
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { carrying = false }
        // A spot the window can't show it at is said in a toast, and it springs back.
        if target != filed, !ui.placeFloat(float.id, edge: target.edge, align: target.align) {
            withAnimation(spring) { landing = nil }
        }
    }

    private func move(by step: Int) {
        guard let index = Self.spots.firstIndex(of: spot) else { return }
        drop(on: Self.spots[(index + step + Self.spots.count) % Self.spots.count])
    }

    // MARK: The drawer

    private func hover(_ over: Bool) {
        hovered = over
        hoverWait?.cancel()
        guard isDrawer, drag == nil else { return }
        hoverWait = Task { @MainActor in
            try? await Task.sleep(for: over ? Self.openWait : Self.closeWait)
            guard !Task.isCancelled else { return }
            slide(open: over)
        }
    }

    private func slide(open now: Bool) {
        guard now != open else { return }
        withAnimation(reduceMotion ? nil : now ? .easeOut(duration: 0.22) : .easeInOut(duration: 0.26)) { open = now }
    }
}

/// A drawer opens and closes from VoiceOver and Voice Control as from the pointer.
private struct DrawerAction: ViewModifier {
    let isDrawer: Bool
    let open: Bool
    let slide: () -> Void

    func body(content: Content) -> some View {
        if isDrawer {
            content.accessibilityAction(named: open ? "Collapse" : "Expand", slide)
        } else {
            content
        }
    }
}

/// While a floating mod is carried (Figma L10.1): a mark for each of the twelve spots over its node, the one it would
/// land on longer and in coral, and a dashed outline where it would rest.
struct YoursFloatSpots: View {
    let room: CGRect
    let target: LayoutClicks.Spot.Place
    let landing: CGRect

    static let mark: CGFloat = 28
    static let targetMark: CGFloat = 44
    static let thickness: CGFloat = 4
    static let inset: CGFloat = 6

    /// Where each spot's mark is drawn, in window points: along its edge, `inset` in, at the middle of its third.
    static func marks(in room: CGRect, target: LayoutClicks.Spot.Place) -> [(spot: LayoutClicks.Spot.Place, rect: CGRect)] {
        YoursFloat.spots.map { spot in
            let length = spot == target ? targetMark : mark
            let share: CGFloat = switch spot.align {
            case .start: 1.0 / 6
            case .center: 0.5
            case .end: 5.0 / 6
            }
            let rect: CGRect = switch spot.edge {
            case .top: CGRect(x: room.minX + room.width * share - length / 2, y: room.minY + inset, width: length, height: thickness)
            case .bottom: CGRect(x: room.minX + room.width * share - length / 2, y: room.maxY - inset - thickness, width: length, height: thickness)
            case .left: CGRect(x: room.minX + inset, y: room.minY + room.height * share - length / 2, width: thickness, height: length)
            case .right: CGRect(x: room.maxX - inset - thickness, y: room.minY + room.height * share - length / 2, width: thickness, height: length)
            }
            return (spot, rect)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: YoursFloat.radius, style: .continuous)
                .fill(Theme.coral.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: YoursFloat.radius, style: .continuous)
                    .strokeBorder(Theme.coral.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                .frame(width: landing.width, height: landing.height)
                .offset(x: landing.minX, y: landing.minY)
                .animation(.easeOut(duration: 0.12), value: landing)
            ForEach(Self.marks(in: room, target: target), id: \.spot) { mark in
                Capsule()
                    .fill(mark.spot == target ? Theme.coral : Theme.overlay(0.22))
                    .frame(width: mark.rect.width, height: mark.rect.height)
                    .offset(x: mark.rect.minX, y: mark.rect.minY)
                    .animation(.easeOut(duration: 0.12), value: target)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What a right-click on a floating mod offers: its name first, then Change this… and Remove from window.
struct YoursFloatMenu: View {
    let float: LayoutFloat
    let name: String
    let ui: WorkspaceUI

    var body: some View {
        Section(name) {
            if PartsManager.shared.isAvailable {
                Button("Change this…") {
                    ui.openAsk(.part(id: float.view.part, name: name), anchor: .block(id: float.view.part, key: float.id))
                }
                if ui.canShare(mod: float.view.part) { Button("Share…") { ui.openShare(.mod(float.view.part), name: name) } }
            }
            Button("Remove from window") { ui.removeYoursFloat(float) }
        }
    }
}

/// Tells the manager a floating mod is on screen, and with what data: the open project, the theme, what it is for
/// and where it sits (`placement`).
private struct YoursFloatShowing: ViewModifier {
    let float: LayoutFloat
    let spot: LayoutClicks.Spot.Place
    let hovered: Bool
    let dragging: Bool
    let actions: CoralActions

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let model = actions.workspace
        let place = float.place
        let data = PartData.floating(model, project: model.selectedProjectID, dark: colorScheme == .dark, props: float.view.props,
                                     edge: spot.edge, align: spot.align, hovered: hovered, dragging: dragging)
        content
            // A floating mod takes the window's open project, as a slot does (docs/39 section 1.3): its powers run there.
            .onAppear {
                PartsManager.shared.setData(data, at: place, project: model.selectedProjectID)
                PartsManager.shared.appeared(place)
            }
            .onDisappear { PartsManager.shared.disappeared(place) }
            .onChange(of: data) { _, new in PartsManager.shared.setData(new, at: place, project: model.selectedProjectID) }
    }
}
