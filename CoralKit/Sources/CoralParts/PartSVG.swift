import Foundation

/// An SVG picture a mod ships in `assets/` (V1.4, docs/36 §36 "Pictures are decoded in the app"), read by Coral's own
/// parser into plain shapes before anything is drawn. Only a small subset is read: `svg`, `g`, `path`, `rect`,
/// `circle`, `ellipse`, `line`, `polyline`, `polygon`, `linearGradient`, `radialGradient`, `clipPath`, fills, strokes,
/// opacity, transforms and `viewBox`. Nothing in a picture runs, loads or points outside the file:
///
/// - A `<script>`, an `on…` attribute, `<foreignObject>`, `<image>`, a link, `<style>`, motion, filters, masks,
///   markers, words, `<use>` and any element Coral doesn't draw are refused, each with its reason.
/// - A DOCTYPE is refused, so no entity is ever declared or grown (billion laughs); only XML's five and `&#…;` are read.
/// - An `href` or `url(…)` may only name something in the same file (`#id`).
/// - The bytes, elements, depth, attributes, path commands, gradient stops and every number are capped, and the
///   reader goes through the bytes once, so a hostile file is refused in time linear in its size.
///
/// `currentColor` is the theme's ink when drawn, so an icon drawn with it follows Light, Dark and Increase Contrast.
public struct PartSVG: Sendable, Equatable {
    /// Why a file isn't drawn, in words fit to follow "assets/x.svg is refused: ".
    public struct Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        public let reason: String
        public var description: String { reason }
        public init(_ reason: String) { self.reason = reason }
    }

    public enum Limits {
        public static let bytes = 512 * 1024
        public static let elements = 10_000
        public static let depth = 32
        public static let attributes = 64
        public static let valueBytes = 128 * 1024
        public static let nameBytes = 128
        /// Path commands and points in the whole file.
        public static let commands = 50_000
        public static let stops = 64
        public static let transforms = 16
        public static let dashes = 64
        /// The longest a picture's own width or height may be, in points.
        public static let side = 4_096.0
        /// The largest number anywhere, either way.
        public static let number = 10_000_000.0
        /// Gradients that take from one another through `href`.
        public static let references = 8
        /// Dashes along every shape of the file together: past them a dashed shape is drawn as a plain line.
        public static let dashCount = 100_000.0
        /// Groups seen through one opacity: each is drawn into a layer of its own.
        public static let layers = 64
        /// How deep such groups may sit inside one another: each one nested holds a layer the size of the whole draw
        /// at once (V1.6 security audit: 30 deep cost 2 GB at 4096 px for a 794-byte file).
        public static let layerDepth = 4
    }

    public struct Box: Sendable, Equatable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    /// A 2D affine map, as CoreGraphics and SVG write it: x' = a x + c y + tx, y' = b x + d y + ty.
    public struct Affine: Sendable, Equatable {
        public var a, b, c, d, tx, ty: Double
        public static let identity = Affine(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
            self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
        }
        /// This map, then `outer`.
        public func concatenating(_ outer: Affine) -> Affine {
            Affine(a: a * outer.a + b * outer.c, b: a * outer.b + b * outer.d,
                   c: c * outer.a + d * outer.c, d: c * outer.b + d * outer.d,
                   tx: tx * outer.a + ty * outer.c + outer.tx, ty: tx * outer.b + ty * outer.d + outer.ty)
        }
        public func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) { (a * x + c * y + tx, b * x + d * y + ty) }
    }

    /// Path data with every command made absolute, and quadratics and arcs made cubic.
    public enum Segment: Sendable, Equatable {
        case move(Double, Double)
        case line(Double, Double)
        case cubic(Double, Double, Double, Double, Double, Double)
        case close
    }

    public struct RGBA: Sendable, Equatable {
        public var r, g, b, a: Double
        public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    }

    public enum Paint: Sendable, Equatable {
        case color(RGBA)
        /// The theme's ink, given when drawn.
        case current
        /// One of `gradients`.
        case gradient(Int)
    }

    public struct Stop: Sendable, Equatable {
        public var offset: Double
        public var color: RGBA
        /// The theme's ink, at `color.a`.
        public var current: Bool
    }

    public struct Gradient: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case linear(x1: Double, y1: Double, x2: Double, y2: Double)
            case radial(cx: Double, cy: Double, r: Double, fx: Double, fy: Double)
        }
        public var kind: Kind
        /// Its numbers are fractions of the shape's box (`objectBoundingBox`, SVG's default), or points.
        public var objectBox: Bool
        public var transform: Affine
        public var stops: [Stop]
    }

    public enum Cap: Sendable, Equatable { case butt, round, square }
    public enum Join: Sendable, Equatable { case miter, round, bevel }

    public struct Shape: Sendable, Equatable {
        public var segments: [Segment]
        /// From the shape's own numbers to the `viewBox`'s.
        public var transform: Affine
        public var fill: Paint?
        public var fillOpacity: Double
        public var evenOdd: Bool
        public var stroke: Paint?
        public var strokeOpacity: Double
        public var strokeWidth: Double
        public var cap: Cap
        public var join: Join
        public var miterLimit: Double
        public var dashes: [Double]
        public var dashPhase: Double
        public var opacity: Double
    }

    public struct ClipShape: Sendable, Equatable {
        public var segments: [Segment]
        /// From the shape's own numbers to the user space of whatever the clip is put on.
        public var transform: Affine
        public var evenOdd: Bool
    }

    public struct ClipRef: Sendable, Equatable {
        /// One of `clips`.
        public var index: Int
        /// From the clip's user space to the `viewBox`'s.
        public var transform: Affine
    }

    public struct Group: Sendable, Equatable {
        public var opacity: Double
        public var clip: ClipRef?
        public var items: [Item]
    }

    public indirect enum Item: Sendable, Equatable {
        case shape(Shape)
        case group(Group)
    }

    /// Its size in points, as the file says (or its `viewBox`'s).
    public var width: Double
    public var height: Double
    public var viewBox: Box
    /// `preserveAspectRatio`: where the `viewBox` sits in a box of another shape (0, 0.5 or 1 each way), and whether it
    /// covers the box (`slice`) or is stretched to it (`none`).
    public var alignX: Double = 0.5
    public var alignY: Double = 0.5
    public var slice = false
    public var stretch = false
    public var items: [Item]
    public var gradients: [Gradient]
    public var clips: [[ClipShape]]
    /// Some of it is drawn in `currentColor`, so it follows the theme.
    public var followsTheme: Bool

    /// Whether bytes are text that might be an SVG (anything starting with `<`, after a byte order mark and space),
    /// rather than a PNG, JPEG or GIF. `read` says whether it is one.
    public static func sniff(_ data: Data) -> Bool {
        var i = data.startIndex
        if data.count >= 3, data[i] == 0xEF, data[i + 1] == 0xBB, data[i + 2] == 0xBF { i += 3 }
        while i < data.endIndex, XML.isSpace(data[i]) { i += 1 }
        return i < data.endIndex && data[i] == UInt8(ascii: "<")
    }

    /// The picture in `data`, or why it isn't drawn.
    public static func read(_ data: Data) throws(Refusal) -> PartSVG {
        guard data.count <= Limits.bytes else { throw Refusal("it is \(data.count / 1024) KB, over the \(Limits.bytes / 1024) KB an SVG may be") }
        let root = try XML.read(Array(data))
        var builder = try Builder(root: root)
        return try builder.build()
    }

    /// The same as `read`, as a result.
    public static func result(_ data: Data) -> Result<PartSVG, Refusal> {
        do { return .success(try read(data)) } catch { return .failure(error) }
    }
}
