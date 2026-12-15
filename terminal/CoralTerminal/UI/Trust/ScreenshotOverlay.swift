import AppKit

/// Screenshot anywhere's first step (T5.21 phase 4, Figma LP8): every screen dims over the picture taken when the key
/// was pressed, and the person drags an area (taken on release, as ⇧⌘4 does) or presses space and clicks a whole
/// window. Arrows place and nudge an area from the keyboard, ⇧ arrows resize it, Return takes it; Esc ends it all.
/// It dims the screen, so it lives in the trust layer. Its panels never make Coral the front app: the app the
/// person was in stays in front.
@MainActor
final class ScreenshotOverlay {
    /// What the person took.
    struct Taken {
        /// Global AppKit points.
        let rect: CGRect
        let image: CGImage
        /// Pixels per point.
        let scale: CGFloat
        /// The app it shows, when Coral can tell ("Safari").
        let source: String?
        /// A whole window (space, click) rather than an area.
        let wholeWindow: Bool
    }

    enum Mode { case area, window }

    /// The one running now; a second key press while it runs does nothing.
    private(set) static var current: ScreenshotOverlay?

    private let frozen: [ScreenCapture.Frozen]
    private let spots: [ScreenCapture.Spot]
    private let done: (Taken?) -> Void
    private var panels: [OverlayPanel] = []

    private(set) var mode: Mode = .area
    /// Where a drag started and where it is now (global points); nil while nothing is dragged.
    private(set) var dragStart: CGPoint?
    private(set) var dragNow: CGPoint?
    /// The area the arrows made, with its handles; nil until an arrow is pressed.
    private(set) var keyboardArea: CGRect?
    /// The pointer, global.
    private(set) var pointer: CGPoint = NSEvent.mouseLocation
    private var finished = false

    /// Starts the overlay over every screen. `done` gets what was taken, or nil when the person pressed Esc.
    static func run(frozen: [ScreenCapture.Frozen], spots: [ScreenCapture.Spot], done: @escaping (Taken?) -> Void) {
        guard current == nil, !frozen.isEmpty else { return }
        let overlay = ScreenshotOverlay(frozen: frozen, spots: spots, done: done)
        current = overlay
        overlay.show()
    }

    private init(frozen: [ScreenCapture.Frozen], spots: [ScreenCapture.Spot], done: @escaping (Taken?) -> Void) {
        self.frozen = frozen
        self.spots = spots
        self.done = done
    }

    private func show() {
        for screen in frozen {
            let panel = OverlayPanel(frozen: screen, overlay: self)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        let home = panels.first { $0.frame.contains(pointer) } ?? panels.first
        home?.makeKey()
        NSCursor.crosshair.push()
        // The tint fades in (120 ms, Figma LP8's motion).
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panels.forEach { $0.animator().alphaValue = 1 }
        }
        NSAccessibility.post(element: home?.contentView as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Drag to take a screenshot. Space for a whole window. Escape to stop.",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: What the screens show

    /// The area being made now: a drag's, else the keyboard's.
    var area: CGRect? {
        if let dragStart, let dragNow { return clamp(ScreenshotGeometry.rect(dragStart, dragNow), to: dragStart) }
        return keyboardArea
    }

    /// The window under the pointer, in window mode.
    var hovered: ScreenCapture.Spot? {
        guard mode == .window else { return nil }
        return spots.first { $0.frame.contains(pointer) }
    }

    /// An area stays on the screen where it started.
    private func clamp(_ rect: CGRect, to point: CGPoint) -> CGRect {
        guard let screen = frozen.first(where: { $0.screen.frame.contains(point) })?.screen else { return rect }
        return rect.intersection(screen.frame)
    }

    /// Screens drawn on at the last redraw: what they showed must go when it moves away.
    private var drawnOn: Set<ObjectIdentifier> = []

    /// Redraws only the screens with something of the overlay on them now or at the last redraw: the hint follows
    /// the pointer, the area and the window highlight their own screens. The frozen picture itself is a layer and
    /// is never drawn again.
    private func redraw() {
        var now: Set<ObjectIdentifier> = []
        for panel in panels {
            let frame = panel.frame
            let shows = frame.contains(pointer) || area.map(frame.intersects) == true || hovered.map { frame.intersects($0.frame) } == true
            if shows { now.insert(ObjectIdentifier(panel)) }
            if shows || drawnOn.contains(ObjectIdentifier(panel)) { (panel.contentView as? OverlayView)?.tint.needsDisplay = true }
        }
        drawnOn = now
    }

    // MARK: Pointer and keys

    func mouseMoved(to point: CGPoint) {
        pointer = point
        redraw()
    }

    func mouseDown(at point: CGPoint) {
        pointer = point
        switch mode {
        case .area:
            keyboardArea = nil
            dragStart = point
            dragNow = point
        case .window:
            if let spot = hovered { takeWindow(spot) }
        }
        redraw()
    }

    func mouseDragged(to point: CGPoint) {
        pointer = point
        guard dragStart != nil else { return }
        dragNow = point
        redraw()
    }

    func mouseUp(at point: CGPoint) {
        guard let start = dragStart else { return }
        dragNow = point
        let rect = clamp(ScreenshotGeometry.rect(start, point), to: start)
        dragStart = nil
        dragNow = nil
        // A click is no area (as ⇧⌘4): nothing is taken.
        if rect.width >= 4, rect.height >= 4 { takeArea(rect) } else { redraw() }
    }

    /// True when the key was the overlay's.
    func keyDown(_ event: NSEvent) -> Bool {
        let shift = event.modifierFlags.contains(.shift)
        let step: CGFloat = event.modifierFlags.contains(.option) ? 1 : 10
        switch event.keyCode {
        case 53:
            finish(nil)
        case 49 where dragStart == nil && !event.isARepeat:
            mode = mode == .area ? .window : .area
            keyboardArea = nil
            NSCursor.pop()
            (mode == .area ? NSCursor.crosshair : NSCursor.arrow).push()
            announce(mode == .area ? "Drag to take an area" : "Click a window to take it")
            redraw()
        case 36, 76:
            if mode == .window, let spot = hovered {
                takeWindow(spot)
            } else if let keyboardArea {
                takeArea(keyboardArea)
            }
        case 123, 124, 125, 126:
            // A `where` here would guard only the last key: each arrow checks on its own.
            guard mode == .area, dragStart == nil else { return true }
            let screen = frozen.first { $0.screen.frame.contains(keyboardArea.map { CGPoint(x: $0.midX, y: $0.midY) } ?? pointer) }?.screen.frame
                ?? frozen[0].screen.frame
            let by: CGVector = switch event.keyCode {
            case 123: CGVector(dx: -step, dy: 0)
            case 124: CGVector(dx: step, dy: 0)
            case 125: CGVector(dx: 0, dy: -step)
            default: CGVector(dx: 0, dy: step)
            }
            if let current = keyboardArea {
                keyboardArea = shift ? ScreenshotGeometry.resized(current, by: by, in: screen)
                    : ScreenshotGeometry.nudged(current, by: by, in: screen)
            } else {
                let size = CGSize(width: min(320, screen.width), height: min(200, screen.height))
                let start = CGRect(x: pointer.x - size.width / 2, y: pointer.y - size.height / 2, width: size.width, height: size.height)
                keyboardArea = ScreenshotGeometry.nudged(start, by: .zero, in: screen)
            }
            if let keyboardArea { announce("\(Int(keyboardArea.width)) by \(Int(keyboardArea.height))") }
            redraw()
        default:
            return false
        }
        return true
    }

    private func announce(_ words: String) {
        NSAccessibility.post(element: panels.first?.contentView as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Taking it

    private func takeArea(_ rect: CGRect) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard let screen = frozen.first(where: { $0.screen.frame.contains(center) }) ?? frozen.first(where: { $0.screen.frame.intersects(rect) }),
              let image = screen.crop(rect) else { return finish(nil) }
        // The app is the front window under the area's middle.
        let source = spots.first { $0.frame.contains(center) }?.app
        finish(Taken(rect: rect, image: image, scale: screen.scale, source: source, wholeWindow: false))
    }

    private func takeWindow(_ spot: ScreenCapture.Spot) {
        guard !finished else { return }
        close()
        Task { @MainActor in
            let image = try? await ScreenCapture.window(spot.id)
            let scale = image.map { CGFloat($0.width) / max(spot.frame.width, 1) } ?? 1
            self.report(image.map { Taken(rect: spot.frame, image: $0, scale: scale, source: spot.app, wholeWindow: true) })
        }
    }

    private func finish(_ taken: Taken?) {
        guard !finished else { return }
        close()
        report(taken)
    }

    private func close() {
        guard !finished else { return }
        finished = true
        NSCursor.pop()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    private func report(_ taken: Taken?) {
        Self.current = nil
        done(taken)
    }
}

/// One screen's part of the overlay: above everything, on every Space, taking keys without making Coral active.
private final class OverlayPanel: NSPanel {
    init(frozen: ScreenCapture.Frozen, overlay: ScreenshotOverlay) {
        super.init(contentRect: frozen.screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(frozen.screen.frame, display: false)
        contentView = OverlayView(frozen: frozen, overlay: overlay)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class OverlayView: NSView {
    let frozen: ScreenCapture.Frozen
    weak var overlay: ScreenshotOverlay?
    /// What changes: the tint, the area, the hint. Drawn over the picture, which is this view's layer.
    let tint: OverlayTint

    init(frozen: ScreenCapture.Frozen, overlay: ScreenshotOverlay) {
        self.frozen = frozen
        self.overlay = overlay
        tint = OverlayTint(frozen: frozen)
        super.init(frame: CGRect(origin: .zero, size: frozen.screen.frame.size))
        wantsLayer = true
        layer?.contents = frozen.image
        layer?.contentsGravity = .resize
        tint.autoresizingMask = [.width, .height]
        tint.view = self
        addSubview(tint)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Take a screenshot")
    }

    required init?(coder: NSCoder) { nil }

    /// Every click and key is the overlay's, not the tint's.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    private func global(_ event: NSEvent) -> CGPoint { NSEvent.mouseLocation }

    override func mouseMoved(with event: NSEvent) { overlay?.mouseMoved(to: global(event)) }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        overlay?.mouseDown(at: global(event))
    }
    override func mouseDragged(with event: NSEvent) { overlay?.mouseDragged(to: global(event)) }
    override func mouseUp(with event: NSEvent) { overlay?.mouseUp(at: global(event)) }
    override func keyDown(with event: NSEvent) {
        if overlay?.keyDown(event) != true { super.keyDown(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {}

}

/// The overlay's moving parts over one screen's picture.
private final class OverlayTint: NSView {
    weak var view: OverlayView?
    let frozen: ScreenCapture.Frozen

    init(frozen: ScreenCapture.Frozen) {
        self.frozen = frozen
        super.init(frame: CGRect(origin: .zero, size: frozen.screen.frame.size))
    }

    required init?(coder: NSCoder) { nil }

    private func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -frozen.screen.frame.minX, dy: -frozen.screen.frame.minY) }

    override func draw(_ dirtyRect: NSRect) {
        guard let overlay = view?.overlay else { return }
        // The tint over everything but what will be taken.
        let tint = NSBezierPath(rect: bounds)
        let area = overlay.area.map(local)
        let window = overlay.hovered.map { local($0.frame) }
        if let hole = area ?? window {
            tint.appendRect(hole)
            tint.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.35).setFill()
        tint.fill()
        if let window, area == nil {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
            NSBezierPath(rect: window).fill()
        }
        if let area, area.width > 0, area.height > 0 {
            NSColor.white.setStroke()
            let edge = NSBezierPath(rect: area.insetBy(dx: -0.5, dy: -0.5))
            edge.lineWidth = 1
            edge.stroke()
            if overlay.keyboardArea != nil { drawHandles(area) }
            // The size only on the area's own screen (it starts there and stays there).
            if let own = overlay.area, frozen.screen.frame.intersects(own) {
                drawSize(area, near: overlay.dragNow.map { local(CGRect(origin: $0, size: .zero)).origin })
            }
        }
        if frozen.screen.frame.contains(overlay.pointer) { drawHint(overlay.mode) }
    }

    private func drawHandles(_ area: CGRect) {
        let points = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.midX, y: area.minY), CGPoint(x: area.maxX, y: area.minY),
                      CGPoint(x: area.minX, y: area.midY), CGPoint(x: area.maxX, y: area.midY),
                      CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.midX, y: area.maxY), CGPoint(x: area.maxX, y: area.maxY)]
        NSColor.white.setFill()
        for point in points { NSBezierPath(rect: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)).fill() }
    }

    /// "560 × 151" by the pointer while dragging, else under the area's bottom-right corner.
    private func drawSize(_ area: CGRect, near pointer: CGPoint?) {
        let words = NSAttributedString(string: "\(Int(area.width.rounded())) × \(Int(area.height.rounded()))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let size = words.size()
        let pill = CGSize(width: size.width + 14, height: size.height + 6)
        var origin = pointer.map { CGPoint(x: $0.x + 14, y: $0.y - pill.height - 10) }
            ?? CGPoint(x: area.maxX - pill.width, y: area.minY - pill.height - 6)
        origin.x = min(max(origin.x, 4), bounds.maxX - pill.width - 4)
        origin.y = min(max(origin.y, 4), bounds.maxY - pill.height - 4)
        let frame = CGRect(origin: origin, size: pill)
        NSColor(white: 0.08, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
        words.draw(at: CGPoint(x: frame.minX + 7, y: frame.minY + 3))
    }

    /// The pill under the menu bar: what to do now, and Esc.
    private func drawHint(_ mode: ScreenshotOverlay.Mode) {
        let lead = mode == .area ? "Drag to take a screenshot" : "Click a window to take it"
        let other = mode == .area ? "space: a whole window" : "space: an area"
        let text = NSMutableAttributedString(string: lead, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
        ])
        text.append(NSAttributedString(string: "    " + other, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white.withAlphaComponent(0.62),
        ]))
        let esc = NSAttributedString(string: "esc", attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.7),
        ])
        let textSize = text.size(), escSize = esc.size()
        let pill = CGSize(width: textSize.width + escSize.width + 12 + 16 + 32, height: 32)
        let menuBar = frozen.screen.frame.maxY - frozen.screen.visibleFrame.maxY
        let frame = CGRect(x: bounds.midX - pill.width / 2, y: bounds.maxY - menuBar - 10 - pill.height,
                           width: pill.width, height: pill.height)
        NSColor(white: 0.1, alpha: 0.88).setFill()
        NSBezierPath(roundedRect: frame, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        let border = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: pill.height / 2, yRadius: pill.height / 2)
        border.lineWidth = 1
        border.stroke()
        text.draw(at: CGPoint(x: frame.minX + 16, y: frame.midY - textSize.height / 2))
        let cap = CGRect(x: frame.maxX - 16 - escSize.width - 12, y: frame.midY - 9, width: escSize.width + 12, height: 18)
        NSColor.white.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
        esc.draw(at: CGPoint(x: cap.minX + 6, y: cap.midY - escSize.height / 2))
    }
}
