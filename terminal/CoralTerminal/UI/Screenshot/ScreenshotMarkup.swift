import AppKit
import CoreImage

// The Screenshot card's drawing (T5.21 phase 4, Figma LP9): six tools, the shapes they leave, and the picture that
// goes out with them burned in. Shapes live in the picture's own pixels, top-left first, so the card can show the
// picture at any size and what goes out is drawn once, at full size.

/// The card's tools, in the card's order, each with its key (R C A P T B).
enum ScreenshotTool: String, CaseIterable, Sendable {
    case rectangle, circle, arrow, pen, text, blur

    var title: String {
        switch self {
        case .rectangle: "Rectangle"
        case .circle: "Circle"
        case .arrow: "Arrow"
        case .pen: "Pen"
        case .text: "Text"
        case .blur: "Blur"
        }
    }

    /// The tool's key on the card (when the note doesn't have the keyboard).
    var key: Character {
        switch self {
        case .rectangle: "r"
        case .circle: "c"
        case .arrow: "a"
        case .pen: "p"
        case .text: "t"
        case .blur: "b"
        }
    }

    var icon: HugeIcon {
        switch self {
        case .rectangle: .square
        case .circle: .circle
        case .arrow: .arrowUpRight
        case .pen: .pen
        case .text: .text
        case .blur: .blur
        }
    }

    static func forKey(_ key: String) -> ScreenshotTool? {
        allCases.first { String($0.key) == key.lowercased() }
    }
}

/// One thing drawn on the picture, in its pixels (top-left origin).
struct ScreenshotShape: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case rectangle(CGRect)
        case circle(CGRect)
        case arrow(from: CGPoint, to: CGPoint)
        case pen([CGPoint])
        case text(at: CGPoint, String)
        case blur(CGRect)
    }

    let id = UUID()
    var kind: Kind

    static func == (a: Self, b: Self) -> Bool { a.kind == b.kind }

    /// The shape a drag from `start` to `end` makes with `tool`; nil for one too small to mean anything (a click),
    /// and for Text and Pen, which are made their own way.
    static func dragged(_ tool: ScreenshotTool, from start: CGPoint, to end: CGPoint, minimum: CGFloat) -> ScreenshotShape? {
        let box = ScreenshotGeometry.rect(start, end)
        switch tool {
        case .rectangle:
            return box.width >= minimum || box.height >= minimum ? .init(kind: .rectangle(box)) : nil
        case .circle:
            return box.width >= minimum || box.height >= minimum ? .init(kind: .circle(box)) : nil
        case .blur:
            return box.width >= minimum && box.height >= minimum ? .init(kind: .blur(box)) : nil
        case .arrow:
            return hypot(end.x - start.x, end.y - start.y) >= minimum ? .init(kind: .arrow(from: start, to: end)) : nil
        case .pen, .text:
            return nil
        }
    }
}

enum ScreenshotGeometry {
    /// The rectangle two corners make, whichever way the drag went.
    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Where the card goes for an area (all global AppKit points): under the area when it fits there, else above
    /// it, else over the area's bottom; its middle on the area's middle; always inside `visible`.
    static func cardOrigin(area: CGRect, card: CGSize, visible: CGRect, gap: CGFloat = 12) -> CGPoint {
        var x = area.midX - card.width / 2
        var y: CGFloat
        if area.minY - gap - card.height >= visible.minY {
            y = area.minY - gap - card.height
        } else if area.maxY + gap + card.height <= visible.maxY {
            y = area.maxY + gap
        } else {
            y = area.minY + gap
        }
        x = min(max(x, visible.minX + gap), visible.maxX - card.width - gap)
        y = min(max(y, visible.minY + gap), visible.maxY - card.height - gap)
        return CGPoint(x: x, y: y)
    }

    /// `rect` moved by `by` and kept inside `bounds` (the keyboard's nudge).
    static func nudged(_ rect: CGRect, by: CGVector, in bounds: CGRect) -> CGRect {
        var moved = rect.offsetBy(dx: by.dx, dy: by.dy)
        moved.origin.x = min(max(moved.minX, bounds.minX), bounds.maxX - moved.width)
        moved.origin.y = min(max(moved.minY, bounds.minY), bounds.maxY - moved.height)
        return moved
    }

    /// `rect` made bigger or smaller by `by` from its bottom-left corner, at least 8 points and inside `bounds`
    /// (⇧ arrows).
    static func resized(_ rect: CGRect, by: CGVector, in bounds: CGRect) -> CGRect {
        var sized = rect
        sized.size.width = min(max(rect.width + by.dx, 8), bounds.maxX - rect.minX)
        // ↑ grows the area upward (AppKit's y), ↓ shrinks it.
        sized.size.height = min(max(rect.height + by.dy, 8), bounds.maxY - rect.minY)
        return sized
    }
}

/// The picture with its shapes drawn in, for Send, Add to message, Copy and Save.
enum ScreenshotRender {
    /// The red every tool draws with: reads on light and dark pages.
    static let ink = NSColor(srgbRed: 0.96, green: 0.26, blue: 0.24, alpha: 1)

    /// A line's width in the picture's pixels: 3 points on the screen it came from.
    static func lineWidth(scale: CGFloat) -> CGFloat { 3 * scale }

    /// Text's size in pixels: 16 points on the screen it came from.
    static func fontSize(scale: CGFloat) -> CGFloat { 16 * scale }

    static func textAttributes(scale: CGFloat) -> [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.white.withAlphaComponent(0.9)
        shadow.shadowBlurRadius = 2 * scale
        shadow.shadowOffset = .zero
        return [.font: NSFont.systemFont(ofSize: fontSize(scale: scale), weight: .semibold), .foregroundColor: ink,
                .shadow: shadow]
    }

    /// How big Blur's blocks are: at least 16 points, and as tall as the tallest Blur area, so a line of text under
    /// it is at most one block high and each block spans letters. Pixelated text with small blocks can be guessed
    /// back letter by letter; blocks this big, smeared after, leave nothing to match.
    nonisolated static func blockSize(_ shapes: [ScreenshotShape], scale: CGFloat) -> CGFloat {
        let tallest = shapes.compactMap { if case .blur(let box) = $0.kind { box.height } else { nil } }.max() ?? 0
        // In steps of 8, so a Blur being dragged makes the picture again only now and then.
        return max(16 * scale, (tallest / 8).rounded(.up) * 8)
    }

    private nonisolated(unsafe) static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The whole picture made unreadable, for Blur's areas: blocks of `blocks` pixels, then smeared by half a block.
    nonisolated static func blurred(_ image: CGImage, blocks: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let extent = input.extent
        guard let pixellate = CIFilter(name: "CIPixellate"), let soften = CIFilter(name: "CIGaussianBlur") else { return nil }
        pixellate.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        pixellate.setValue(blocks, forKey: kCIInputScaleKey)
        pixellate.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
        soften.setValue(pixellate.outputImage, forKey: kCIInputImageKey)
        soften.setValue(blocks / 2, forKey: kCIInputRadiusKey)
        guard let output = soften.outputImage?.cropped(to: extent) else { return nil }
        return context.createCGImage(output, from: extent)
    }

    /// `base` with `shapes` drawn on it at full size. Blur goes first, so a line drawn over a blurred area stays.
    static func render(_ base: CGImage, blurred: CGImage?, shapes: [ScreenshotShape], scale: CGFloat) -> CGImage? {
        let width = base.width, height = base.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(base, in: full)
        if let blurred {
            for case .blur(let box) in shapes.map(\.kind) {
                context.saveGState()
                // Shapes count from the top; the context from the bottom.
                context.clip(to: CGRect(x: box.minX, y: CGFloat(height) - box.maxY, width: box.width, height: box.height))
                context.draw(blurred, in: full)
                context.restoreGState()
            }
        }
        // From here, top-left like the shapes.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }
        for shape in shapes { draw(shape.kind, scale: scale) }
        return context.makeImage()
    }

    /// One shape in the current (top-left) graphics context.
    static func draw(_ kind: ScreenshotShape.Kind, scale: CGFloat) {
        ink.setStroke()
        ink.setFill()
        let line = lineWidth(scale: scale)
        switch kind {
        case .rectangle(let box):
            let path = NSBezierPath(roundedRect: box, xRadius: 2 * scale, yRadius: 2 * scale)
            path.lineWidth = line
            path.stroke()
        case .circle(let box):
            let path = NSBezierPath(ovalIn: box)
            path.lineWidth = line
            path.stroke()
        case .arrow(let from, let to):
            arrow(from: from, to: to, line: line).forEach { $0.lineWidth = line; $0.stroke() }
        case .pen(let points):
            guard let first = points.first else { return }
            let path = NSBezierPath()
            path.move(to: first)
            points.dropFirst().forEach { path.line(to: $0) }
            if points.count == 1 { path.line(to: CGPoint(x: first.x + 0.1, y: first.y)) }
            path.lineWidth = line
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        case .text(let at, let words):
            NSAttributedString(string: words, attributes: textAttributes(scale: scale)).draw(at: at)
        case .blur:
            break
        }
    }

    /// The arrow's shaft and its open head, the head's arms 28° off the shaft.
    static func arrow(from: CGPoint, to: CGPoint, line: CGFloat) -> [NSBezierPath] {
        let shaft = NSBezierPath()
        shaft.move(to: from)
        shaft.line(to: to)
        shaft.lineCapStyle = .round
        let angle = atan2(to.y - from.y, to.x - from.x)
        let arm = max(line * 4.5, 10)
        let spread = CGFloat.pi * 28 / 180
        let head = NSBezierPath()
        head.move(to: CGPoint(x: to.x - arm * cos(angle - spread), y: to.y - arm * sin(angle - spread)))
        head.line(to: to)
        head.line(to: CGPoint(x: to.x - arm * cos(angle + spread), y: to.y - arm * sin(angle + spread)))
        head.lineCapStyle = .round
        head.lineJoinStyle = .round
        return [shaft, head]
    }

    static func png(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

extension ScreenshotShape.Kind {
    /// The same shape through `transform`, a scale and a move (no turn): from a page's pixels to the pane, or to a
    /// picture's pixels.
    func applying(_ transform: CGAffineTransform) -> Self {
        switch self {
        case .rectangle(let box): .rectangle(box.applying(transform))
        case .circle(let box): .circle(box.applying(transform))
        case .arrow(let from, let to): .arrow(from: from.applying(transform), to: to.applying(transform))
        case .pen(let points): .pen(points.map { $0.applying(transform) })
        case .text(let at, let words): .text(at: at.applying(transform), words)
        case .blur(let box): .blur(box.applying(transform))
        }
    }

    /// Whether `point` is on the shape, within `slop`: a rectangle's or circle's outline (so a new one can be drawn
    /// inside it), an arrow's shaft, a pen line, or a text's box.
    func hit(_ point: CGPoint, slop: CGFloat) -> Bool {
        func nearSegment(_ a: CGPoint, _ b: CGPoint) -> Bool {
            let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
            let t = length == 0 ? 0 : max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length))
            return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy)) <= slop
        }
        switch self {
        case .rectangle(let box), .blur(let box):
            return box.insetBy(dx: -slop, dy: -slop).contains(point) && !box.insetBy(dx: slop, dy: slop).contains(point)
        case .circle(let box):
            guard box.width > 0, box.height > 0 else { return false }
            let rx = box.width / 2, ry = box.height / 2
            let nx = (point.x - box.midX) / rx, ny = (point.y - box.midY) / ry
            // How far from the outline, about, in points.
            return abs(hypot(nx, ny) - 1) * min(rx, ry) <= slop
        case .arrow(let from, let to):
            return nearSegment(from, to)
        case .pen(let points):
            if points.count == 1 { return hypot(point.x - points[0].x, point.y - points[0].y) <= slop }
            return zip(points, points.dropFirst()).contains { nearSegment($0, $1) }
        case .text:
            return bounds.insetBy(dx: -slop, dy: -slop).contains(point)
        }
    }

    /// About where it is: a text's box is guessed from its length (16 point letters), a line's leaves room for its
    /// width.
    var bounds: CGRect {
        switch self {
        case .rectangle(let box), .circle(let box), .blur(let box):
            return box
        case .arrow(let from, let to):
            return ScreenshotGeometry.rect(from, to).insetBy(dx: -12, dy: -12)
        case .pen(let points):
            guard let first = points.first else { return .null }
            return points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -4, dy: -4)
        case .text(let at, let words):
            return CGRect(x: at.x, y: at.y, width: CGFloat(words.count) * 9 + 8, height: 22)
        }
    }
}
