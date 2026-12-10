import SwiftUI

/// One changeable view as the pick layer sees it: the name it shows and where it is.
struct PickAnchor {
    let name: String
    let bounds: Anchor<CGRect>
}

/// Every changeable view on screen, by target. Views publish it with `.pickTarget(_:name:)`; the window reads it.
struct PickAnchorKey: PreferenceKey {
    static let defaultValue: [PickTarget: PickAnchor] = [:]
    static func reduce(value: inout [PickTarget: PickAnchor], nextValue: () -> [PickTarget: PickAnchor]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks this view as something a person can point at to change (P3.3): its whole frame is the target.
    func pickTarget(_ target: PickTarget, name: String) -> some View {
        anchorPreference(key: PickAnchorKey.self, value: .bounds) { [target: PickAnchor(name: name, bounds: $0)] }
    }
}

/// Pick mode over the window (Figma W6c): a faint dashed outline on everything that can be changed, the full border
/// and a name chip on the one under the pointer or the keys, and a hint near the bottom. A click on an outline opens
/// the request box beside it; a click anywhere else opens it for something new. It never dims anything, and it sits
/// under the trust layer. While a box beside a target is open (not picking), only that target keeps its border.
struct PickLayer: View {
    let ui: WorkspaceUI
    let anchors: [PickTarget: PickAnchor]
    let proxy: GeometryProxy

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let inset: CGFloat = 2
    static let radius: CGFloat = 10
    /// What the name chip needs above a target to sit there: its own height and a little air.
    static let chipRoom: CGFloat = 22
    /// The hint's center, this far above the window's bottom edge.
    static let hintRise: CGFloat = 170

    var body: some View {
        let frames = anchors.mapValues { proxy[$0.bounds] }
        let order = PickOrder.order(frames)
        let names = anchors.mapValues(\.name)
        ZStack(alignment: .topLeading) {
            // What is on screen, for the keys and for ⇧⌘E with nothing to point at.
            Color.clear
                .allowsHitTesting(false)
                .onChange(of: PickSeen(order: order, names: names), initial: true) { _, seen in
                    ui.setPickTargets(seen.order, names: seen.names)
                }
            if ui.pickMode {
                // Under the outlines: a click on nothing asks for something new. The bar stays live above it, so its
                // button turns the mode off and its other buttons end it.
                // In a tree that draws its own bar (L5) Coral's bar is not there to step around: the bar's items are,
                // each where the tree puts it.
                Color.clear
                    .contentShape(PickCatch(top: ui.layout.isLists || ui.layout.root.shownBlocks.contains(.topBar) ? TopBar.height : 0,
                                            holes: ui.layout.isLists ? [] : ui.pieceRects), eoFill: true)
                    .onTapGesture { ui.pick(nil) }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                ForEach(order, id: \.self) { target in
                    if let rect = frames[target] {
                        outline(target, name: ui.pickName(target), rect: rect)
                            .transition(.opacity)
                    }
                }
                hint
                    .position(x: proxy.size.width / 2, y: proxy.size.height - Self.hintRise)
                    .transition(hintTransition)
            } else if let anchor = ui.partAsk?.anchor, let rect = frames[anchor] {
                border(rect: rect, focused: true)
                    .offset(x: rect.minX + Self.inset, y: rect.minY + Self.inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }

    /// One target's outline: faint and dashed, full with a fill and the name chip while it has the focus.
    private func outline(_ target: PickTarget, name: String, rect: CGRect) -> some View {
        let focused = ui.pickFocus == target
        return border(rect: rect, focused: focused)
            .overlay(alignment: .topLeading) {
                if focused {
                    // Above the border, as an element's label sits in a browser's inspector, so it never covers the
                    // view's own title; just inside it when the target touches the window's top.
                    NameChip(name: name)
                        .padding(.leading, 10)
                        .offset(y: rect.minY >= Self.chipRoom ? -Self.chipRoom + 3 : 6)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9, anchor: .bottomLeading)))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect(cornerRadius: Self.radius))
            .onContinuousHover { phase in
                guard case .active = phase, ui.pickFocus != target else { return }
                withAnimation(Motion.hover) { ui.pickFocus = target }
            }
            .onTapGesture { ui.pick(target) }
            .animation(Motion.hover, value: focused)
            .accessibilityElement()
            .accessibilityLabel("Change \(name)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(focused ? .isSelected : [])
            .accessibilityAction { ui.pick(target) }
            .offset(x: rect.minX + Self.inset, y: rect.minY + Self.inset)
    }

    /// The dashed rounded rectangle, sized 2 pt inside the target (the caller moves it there).
    private func border(rect: CGRect, focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius)
        return shape
            .fill(focused ? Theme.yoursText.opacity(0.06) : .clear)
            .overlay(shape.strokeBorder(Theme.yoursText.opacity(focused ? 0.85 : 0.32),
                                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .frame(width: max(rect.width - Self.inset * 2, 0), height: max(rect.height - Self.inset * 2, 0))
    }

    /// "Click what you want to change  esc", on a card. It never takes clicks; the announcement says it to VoiceOver.
    private var hint: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.yoursText).frame(width: 7, height: 7)
            Text("Click what you want to change")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize()
            Keycap("esc")
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background {
            Capsule().fill(Theme.canvas).shadow(color: Theme.popoverShadow, radius: 14, y: 6)
        }
        .overlay(Capsule().strokeBorder(Theme.yoursText.opacity(0.5), lineWidth: 1))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Rises 8 pt and fades in over 0.18 s; Reduce Motion fades only.
    private var hintTransition: AnyTransition {
        let move: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
        return move.animation(.easeOut(duration: 0.18))
    }
}

/// What the layer reports to the window: the targets in order and their names, compared as one.
private struct PickSeen: Equatable {
    let order: [PickTarget]
    let names: [PickTarget: String]
}

/// The focused target's name, on its border's top edge.
private struct NameChip: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.onYoursButton)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.yoursButton, in: .rect(cornerRadius: 6))
    }
}

/// Where a click on nothing lands while picking: the window under Coral's bar, less the bar's own items where a tree
/// places them as blocks (L5). They keep their clicks, so the pick button turns the mode off wherever it is.
struct PickCatch: Shape {
    var top: CGFloat
    var holes: [CGRect]

    func path(in rect: CGRect) -> Path {
        let catcher = CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: max(rect.height - top, 0))
        var path = Path(catcher)
        // Even-odd: a hole inside the catcher is not part of it. Only the part of a hole that is in it: what reaches
        // past its edge would be added to it.
        for hole in holes {
            let cut = hole.intersection(catcher)
            if !cut.isNull, cut.width > 0, cut.height > 0 { path.addRect(cut) }
        }
        return path
    }
}
