import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// Where a canvas looks: how far it is zoomed and where its drawing's top-left corner sits in the view. The math is
/// here, apart from the view, so it can be checked without a pointer.
struct PartCanvasView: Equatable {
    var zoom: CGFloat = 1
    var offset = CGSize.zero

    static let zoomRange: ClosedRange<CGFloat> = 0.25...4
    /// One press of + or −.
    static let step: CGFloat = 1.25
    /// The room left around a drawing that was fitted.
    static let margin: CGFloat = 24

    /// Zoomed by `factor` with the point `anchor` of the view staying where it is (the pointer, or the middle).
    func zoomed(by factor: CGFloat, around anchor: CGPoint) -> PartCanvasView {
        let next = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        guard next != zoom, zoom > 0 else { return self }
        let ratio = next / zoom
        return PartCanvasView(zoom: next, offset: CGSize(width: anchor.x - (anchor.x - offset.width) * ratio,
                                                         height: anchor.y - (anchor.y - offset.height) * ratio))
    }

    func panned(by delta: CGSize) -> PartCanvasView {
        PartCanvasView(zoom: zoom, offset: CGSize(width: offset.width + delta.width, height: offset.height + delta.height))
    }

    /// The whole drawing in view, centered, never zoomed in past its own size.
    static func fitting(_ content: CGSize, in view: CGSize) -> PartCanvasView {
        guard content.width > 0, content.height > 0, view.width > margin * 2, view.height > margin * 2 else { return PartCanvasView() }
        let zoom = min(max(min((view.width - margin * 2) / content.width, (view.height - margin * 2) / content.height), zoomRange.lowerBound), 1)
        return PartCanvasView(zoom: zoom, offset: CGSize(width: (view.width - content.width * zoom) / 2, height: (view.height - content.height * zoom) / 2))
    }

    /// Held so that some of the drawing always stays in view: a canvas can't be lost off its own edge.
    func held(content: CGSize, in view: CGSize) -> PartCanvasView {
        let keep: CGFloat = 40
        var held = self
        held.offset.width = min(max(offset.width, keep - content.width * zoom), max(view.width - keep, keep - content.width * zoom))
        held.offset.height = min(max(offset.height, keep - content.height * zoom), max(view.height - keep, keep - content.height * zoom))
        return held
    }

    var percent: String { "\(Int((zoom * 100).rounded()))%" }
}

/// A canvas (P2.3, docs/36 §9.1, Figma T5): the Part gives boxes and lines, each child placed by its `x` and `y`;
/// Coral runs pan and zoom and draws the zoom control, so every canvas moves the same way and a Part never tracks
/// the pointer for it. Scroll pans, ⌘ scroll or a pinch zooms toward the pointer, the arrows pan while it has the
/// keyboard, and Fit shows the whole drawing.
struct PartCanvas: View {
    let node: PartNode

    @State private var view = PartCanvasView()
    @State private var size = CGSize.zero
    @State private var content = CGSize.zero
    /// Fitted once, when both sizes are first known; after that the person's own view is kept.
    @State private var fitted = false
    @State private var hovering = false
    @State private var pinchStart: CGFloat?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partFieldFocus) private var innerFocus
    @Environment(\.isEnabled) private var enabled

    private static let space = "PartCanvas"

    var body: some View {
        ZStack(alignment: .topLeading) {
            PartCanvasDots(view: view)
            ZStack(alignment: .topLeading) {
                ForEach(PartChild.children(of: node)) { child in
                    PartNodeView(node: child.node)
                        .fixedSize()
                        .padding(.leading, child.node.number("x", in: 0...20_000) ?? 0)
                        .padding(.top, child.node.number("y", in: 0...20_000) ?? 0)
                }
            }
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { content = $0 }
            .scaleEffect(view.zoom, anchor: .topLeading)
            .offset(view.offset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(minHeight: 160)
        .background(Theme.canvasWash)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? Theme.coralHairline : Theme.canvasHairline, lineWidth: 1))
        .overlay(alignment: .bottomLeading) {
            Text("Scroll to pan · ⌘ scroll to zoom")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .padding(14)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .bottomTrailing) { controls.padding(12) }
        .contentShape(.rect)
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onChange(of: [size, content]) { _, _ in
            guard !fitted, size.width > 0, content.width > 0 else { return }
            fitted = true
            view = PartCanvasView.fitting(content, in: size)
        }
        .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
            if case .active(let point) = phase { hovering = true; pointer = point } else { hovering = false }
        }
        // No size of its own, at the canvas's top left: it hears the wheel only while the pointer is over the
        // canvas and the canvas can be used (not under a sheet), and lets the pane behind have what moves nothing.
        .background(alignment: .topLeading) {
            PartScrollReader(active: hovering && enabled, size: size) { delta, zooms in
                let before = view
                if zooms {
                    // A notch of the wheel is about a tenth; the trackpad's small steps add up smoothly.
                    set(view.zoomed(by: exp(delta.height * 0.01), around: pointer), glide: false)
                } else {
                    set(view.panned(by: delta), glide: false)
                }
                return view != before
            }
            .frame(width: 0, height: 0)
        }
        .simultaneousGesture(MagnifyGesture()
            .onChanged { value in
                let start = pinchStart ?? view.zoom
                pinchStart = start
                set(view.zoomed(by: start * value.magnification / view.zoom, around: value.startLocation), glide: false)
            }
            .onEnded { _ in pinchStart = nil })
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .simultaneousGesture(TapGesture().onEnded {
            innerFocus?.has = true
            focused = true
        })
        .onChange(of: focused) { _, has in innerFocus?.has = has }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            let step: CGFloat = 40
            switch press.key {
            case .upArrow: set(view.panned(by: CGSize(width: 0, height: step)), glide: false)
            case .downArrow: set(view.panned(by: CGSize(width: 0, height: -step)), glide: false)
            case .leftArrow: set(view.panned(by: CGSize(width: step, height: 0)), glide: false)
            default: set(view.panned(by: CGSize(width: -step, height: 0)), glide: false)
            }
            return .handled
        }
        .modifier(PartGroup(node: node))
    }

    @State private var pointer = CGPoint.zero

    /// Fit glides and a press of + or − eases; under Reduce Motion both jump.
    private func set(_ next: PartCanvasView, glide: Bool) {
        let held = next.held(content: content, in: size)
        if glide, !reduceMotion {
            withAnimation(.easeOut(duration: 0.12)) { view = held }
        } else {
            view = held
        }
    }

    private var middle: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

    /// Coral's own control, the same on every canvas: Fit, and − 100% +.
    private var controls: some View {
        HStack(spacing: 8) {
            CTButton("Fit") { set(PartCanvasView.fitting(content, in: size), glide: true) }
                .accessibilityLabel("Fit")
            HStack(spacing: 2) {
                zoomButton("−", label: "Zoom out", enabled: view.zoom > PartCanvasView.zoomRange.lowerBound) {
                    set(view.zoomed(by: 1 / PartCanvasView.step, around: middle), glide: true)
                }
                Text(view.percent)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .frame(minWidth: 44)
                    .accessibilityLabel("Zoom \(view.percent)")
                zoomButton("+", label: "Zoom in", enabled: view.zoom < PartCanvasView.zoomRange.upperBound) {
                    set(view.zoomed(by: PartCanvasView.step, around: middle), glide: true)
                }
            }
            .padding(3)
            .background(Theme.canvasControl, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
        }
    }

    private func zoomButton(_ glyph: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 28, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

/// The dots under a canvas: they move and spread with the drawing, so a pan is seen even over empty space.
private struct PartCanvasDots: View {
    let view: PartCanvasView

    var body: some View {
        Canvas { context, size in
            // Never closer than 12 pt, so a zoomed-out canvas isn't a grey wash.
            var gap = 24 * view.zoom
            while gap < 12 { gap *= 2 }
            let startX = view.offset.width.truncatingRemainder(dividingBy: gap), startY = view.offset.height.truncatingRemainder(dividingBy: gap)
            var dots = Path()
            var y = startY - gap
            while y < size.height + gap {
                var x = startX - gap
                while x < size.width + gap {
                    dots.addEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                    x += gap
                }
                y += gap
            }
            context.fill(dots, with: .color(Theme.canvasDot))
        }
        .accessibilityHidden(true)
    }
}

/// The scroll wheel over a canvas: taken while the pointer is on it (`active`, the canvas's own hover), so the pane
/// behind doesn't scroll too, and left alone everywhere else. `zooms` is true with ⌘ held.
private struct PartScrollReader: NSViewRepresentable {
    let active: Bool
    /// The canvas's size; the reader sits at its top left corner.
    let size: CGSize
    /// Whether the canvas moved; when it didn't, the event goes on to whatever is behind.
    let scrolled: (_ delta: CGSize, _ zooms: Bool) -> Bool

    final class Reader: NSView {
        var active = false
        var size = CGSize.zero
        var scrolled: ((CGSize, Bool) -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.active, event.window === self.window else { return event }
                // The pointer really is over the canvas: the reader's corner is the canvas's top left.
                let point = self.convert(event.locationInWindow, from: nil)
                let down = self.isFlipped ? point.y : -point.y
                guard point.x >= 0, point.x <= self.size.width, down >= 0, down <= self.size.height else { return event }
                let precise = event.hasPreciseScrollingDeltas
                let delta = CGSize(width: event.scrollingDeltaX * (precise ? 1 : 8), height: event.scrollingDeltaY * (precise ? 1 : 8))
                return self.scrolled?(delta, event.modifierFlags.contains(.command)) == true ? nil : event
            }
        }
    }

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.active = active
        view.size = size
        view.scrolled = scrolled
    }
}
