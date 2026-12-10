#if canImport(CoreGraphics)
import CoreGraphics

extension PartSVG {
    /// Draws the picture into `rect` of a context whose y runs down (a flipped view, SwiftUI's `Canvas`), fit as its
    /// `preserveAspectRatio` says and clipped to `rect`. `currentColor` is the theme's ink.
    public func draw(in context: CGContext, rect: CGRect, currentColor: CGColor) {
        guard rect.width > 0, rect.height > 0 else { return }
        let ink = Self.rgba(currentColor)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        var sx = Double(rect.width) / viewBox.width, sy = Double(rect.height) / viewBox.height
        if !stretch {
            let scale = slice ? max(sx, sy) : min(sx, sy)
            sx = scale
            sy = scale
        }
        let tx = Double(rect.minX) + (Double(rect.width) - viewBox.width * sx) * alignX - viewBox.x * sx
        let ty = Double(rect.minY) + (Double(rect.height) - viewBox.height * sy) * alignY - viewBox.y * sy
        context.concatenate(CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty))
        for item in items { draw(item, in: context, ink: ink) }
    }

    /// The picture drawn at `width` × `height` pixels, for a check, a shot or a test.
    public func image(width: Int, height: Int, currentColor: CGColor) -> CGImage? {
        guard width > 0, height > 0, width <= 8_192, height <= 8_192,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(in: context, rect: CGRect(x: 0, y: 0, width: width, height: height), currentColor: currentColor)
        return context.makeImage()
    }

    /// The same, with the ink as numbers: what a view keys its drawing by.
    public func image(width: Int, height: Int, ink: RGBA) -> CGImage? {
        image(width: width, height: height, currentColor: Self.cgColor(ink))
    }

    public static func rgba(_ color: CGColor) -> RGBA {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = color.converted(to: space, intent: .defaultIntent, options: nil)?.components, c.count >= 4 else {
            return RGBA(0, 0, 0)
        }
        return RGBA(Double(c[0]), Double(c[1]), Double(c[2]), Double(c[3]))
    }

    static func cgColor(_ c: RGBA, alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a * alpha)
    }

    static func cgPath(_ segments: [Segment]) -> CGMutablePath {
        let path = CGMutablePath()
        var open = false
        for segment in segments {
            switch segment {
            case let .move(x, y):
                path.move(to: CGPoint(x: x, y: y))
                open = true
            case let .line(x, y):
                if open { path.addLine(to: CGPoint(x: x, y: y)) }
            case let .cubic(x1, y1, x2, y2, x, y):
                if open { path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2)) }
            case .close:
                if open { path.closeSubpath() }
            }
        }
        return path
    }

    static func cg(_ t: Affine) -> CGAffineTransform { CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: t.tx, ty: t.ty) }

    func draw(_ item: Item, in context: CGContext, ink: RGBA) {
        switch item {
        case .shape(let shape):
            draw(shape, in: context, ink: ink)
        case .group(let group):
            context.saveGState()
            defer { context.restoreGState() }
            if let clip = group.clip {
                // What its shapes cover together, each by its own rule. A clip that covers nothing hides the group.
                guard clips.indices.contains(clip.index), let region = Self.union(clips[clip.index], clip.transform) else { return }
                context.addPath(region)
                context.clip()
            }
            let layered = group.opacity < 1
            if layered {
                context.setAlpha(group.opacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                context.setAlpha(1)
            }
            for child in group.items { draw(child, in: context, ink: ink) }
            if layered { context.endTransparencyLayer() }
        }
    }

    func draw(_ shape: Shape, in context: CGContext, ink: RGBA) {
        let path = Self.cgPath(shape.segments)
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(Self.cg(shape.transform))
        let box = path.boundingBoxOfPath
        if let fill = shape.fill {
            let alpha = shape.opacity * shape.fillOpacity
            switch fill {
            case .color(let color):
                context.setFillColor(Self.cgColor(color, alpha: alpha))
                context.addPath(path)
                context.fillPath(using: shape.evenOdd ? .evenOdd : .winding)
            case .current:
                context.setFillColor(Self.cgColor(ink, alpha: alpha))
                context.addPath(path)
                context.fillPath(using: shape.evenOdd ? .evenOdd : .winding)
            case .gradient(let index):
                context.saveGState()
                context.addPath(path)
                context.clip(using: shape.evenOdd ? .evenOdd : .winding)
                drawGradient(index, box: box, alpha: alpha, in: context, ink: ink)
                context.restoreGState()
            }
        }
        if let stroke = shape.stroke {
            let alpha = shape.opacity * shape.strokeOpacity
            context.setLineWidth(shape.strokeWidth)
            context.setLineCap(shape.cap == .round ? .round : shape.cap == .square ? .square : .butt)
            context.setLineJoin(shape.join == .round ? .round : shape.join == .bevel ? .bevel : .miter)
            context.setMiterLimit(shape.miterLimit)
            if !shape.dashes.isEmpty { context.setLineDash(phase: shape.dashPhase, lengths: shape.dashes.map { CGFloat($0) }) }
            switch stroke {
            case .color(let color):
                context.setStrokeColor(Self.cgColor(color, alpha: alpha))
                context.addPath(path)
                context.strokePath()
            case .current:
                context.setStrokeColor(Self.cgColor(ink, alpha: alpha))
                context.addPath(path)
                context.strokePath()
            case .gradient(let index):
                context.saveGState()
                context.addPath(path)
                context.replacePathWithStrokedPath()
                context.clip()
                drawGradient(index, box: box, alpha: alpha, in: context, ink: ink)
                context.restoreGState()
            }
        }
    }

    static func union(_ shapes: [ClipShape], _ outer: Affine) -> CGPath? {
        var region: CGPath?
        for shape in shapes {
            var transform = cg(shape.transform.concatenating(outer))
            guard let placed = cgPath(shape.segments).copy(using: &transform) else { continue }
            let covered = placed.normalized(using: shape.evenOdd ? .evenOdd : .winding)
            region = region.map { $0.union(covered) } ?? covered
        }
        guard let region, !region.isEmpty, !region.boundingBoxOfPath.isEmpty else { return nil }
        return region
    }

    func drawGradient(_ index: Int, box: CGRect, alpha: Double, in context: CGContext, ink: RGBA) {
        guard gradients.indices.contains(index), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let gradient = gradients[index]
        let colors = gradient.stops.map { stop in
            Self.cgColor(stop.current ? RGBA(ink.r, ink.g, ink.b, ink.a * stop.color.a) : stop.color)
        }
        var locations = gradient.stops.map { CGFloat($0.offset) }
        guard let cgGradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: &locations) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if gradient.objectBox {
            guard box.width > 0, box.height > 0 else { return }
            context.concatenate(CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY))
        }
        context.concatenate(Self.cg(gradient.transform))
        context.setAlpha(alpha)
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        switch gradient.kind {
        case let .linear(x1, y1, x2, y2):
            context.drawLinearGradient(cgGradient, start: CGPoint(x: x1, y: y1), end: CGPoint(x: x2, y: y2), options: options)
        case let .radial(cx, cy, r, fx, fy):
            guard r > 0 else { return }
            context.drawRadialGradient(cgGradient, startCenter: CGPoint(x: fx, y: fy), startRadius: 0,
                                       endCenter: CGPoint(x: cx, y: cy), endRadius: r, options: options)
        }
    }
}
#endif
