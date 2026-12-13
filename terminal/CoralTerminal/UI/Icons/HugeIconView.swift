import AppKit
import SwiftUI

/// Draws a `HugeIcon` at `size` points in the current foreground style. The paths scale from the 24pt grid;
/// the line stays `lineWidth` points at every size, so small icons don't go thin.
struct Icon: View {
    let icon: HugeIcon
    var size: CGFloat = 16
    var lineWidth: CGFloat = 1.5

    init(_ icon: HugeIcon, size: CGFloat = 16, lineWidth: CGFloat = 1.5) {
        self.icon = icon
        self.size = size
        self.lineWidth = lineWidth
    }

    /// The sizes the app uses most, by name: `Icon(.tick, .small, .medium)`.
    init(_ icon: HugeIcon, _ size: Size, _ line: Line = .regular) {
        self.init(icon, size: size.points, lineWidth: line.points)
    }

    /// Named icon sizes. A size with no name stays a number at its call site.
    enum Size: Sendable {
        /// 11: chevrons in rows, small ticks.
        case small
        /// 12: chevrons on cards, file glyphs.
        case caption
        /// 13: pins, row actions.
        case regular
        /// 14: buttons' icons, step glyphs.
        case body
        /// 18: the send button and other large controls.
        case large

        var points: CGFloat {
            switch self {
            case .small: 11
            case .caption: 12
            case .regular: 13
            case .body: 14
            case .large: 18
            }
        }
    }

    /// Named line widths: the package's own 1.5, a firmer 1.75 for small icons, 2 for tiny ticks.
    enum Line: Sendable {
        case regular, medium, bold

        var points: CGFloat {
            switch self {
            case .regular: 1.5
            case .medium: 1.75
            case .bold: 2
            }
        }
    }

    var body: some View {
        let shapes = Self.paths(icon)
        let lineWidth = lineWidth
        Canvas { ctx, canvas in
            let k = canvas.width / 24
            let scale = CGAffineTransform(scaleX: k, y: k)
            for (path, shape) in shapes {
                let scaled = path.applying(scale)
                if shape.fill { ctx.fill(scaled, with: .foreground) }
                if shape.stroke {
                    ctx.stroke(scaled, with: .foreground,
                               style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Parsed once per icon: the data never changes.
    @MainActor private static var cache: [HugeIcon: [(Path, HugeIcon.Shape)]] = [:]

    @MainActor private static func paths(_ icon: HugeIcon) -> [(Path, HugeIcon.Shape)] {
        if let hit = cache[icon] { return hit }
        let parsed = icon.shapes.map { (Path(SVGPath.parse($0.d)), $0) }
        cache[icon] = parsed
        return parsed
    }
}

extension Icon {
    /// `icon` as an AppKit menu image: 16 pt with the 13 pt glyph centered, as macOS draws a menu's own icons, and a
    /// template so the menu tints it like its text (white when the row is highlighted).
    @MainActor static func menuImage(_ icon: HugeIcon, lineWidth: CGFloat = 1.5) -> NSImage {
        let shapes = paths(icon)
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let side: CGFloat = 13, k = side / 24
            ctx.translateBy(x: (rect.width - side) / 2, y: (rect.height - side) / 2)
            ctx.scaleBy(x: k, y: k)
            // No color set: a template uses only alpha, and the context starts filling and stroking opaque black.
            ctx.setLineWidth(lineWidth / k)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for (path, shape) in shapes {
                let cg = path.cgPath
                if shape.fill { ctx.addPath(cg); ctx.fillPath() }
                if shape.stroke { ctx.addPath(cg); ctx.strokePath() }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
