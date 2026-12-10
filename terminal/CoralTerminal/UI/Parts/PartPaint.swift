import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// `shape` and `gradient` (docs/36 §9.1): a rectangle, circle, capsule or path, filled and stroked with tokens or raw
/// colors. A gradient is a rectangle filled with `colors` along `direction`. Decoration: hidden from VoiceOver unless
/// it carries a `label`.
struct PartPaint: View {
    let node: PartNode
    let gradient: Bool

    var body: some View {
        let outline = PartOutline(kind: gradient ? "rect" : node.text("kind") ?? "rect", radius: node.number("radius", in: 0...200) ?? 0,
                                  path: node.text("d").map(PartPath.parse))
        let stroke = PartColor.color(node["stroke"], as: .fill)
        let label = node.label("label")
        ZStack {
            if gradient {
                outline.fill(LinearGradient(colors: colors, startPoint: direction.0, endPoint: direction.1))
            } else {
                outline.fill(PartColor.color(node["fill"], as: .fill) ?? (stroke == nil ? Theme.overlay(0.1) : .clear))
            }
            if let stroke { outline.stroke(stroke, lineWidth: node.number("strokeWidth", in: 0.5...12) ?? 1) }
        }
        .frame(minWidth: node.props["width"] == nil ? 8 : nil, minHeight: node.props["height"] == nil ? 8 : nil)
        .modifier(PartLabel(label: label))
    }

    private var colors: [Color] {
        let named = (node["colors"]?.array ?? []).prefix(8).compactMap { PartColor.color($0, as: .fill) }
        return named.count >= 2 ? Array(named) : [Theme.overlay(0.04), Theme.overlay(0.12)]
    }

    private var direction: (UnitPoint, UnitPoint) {
        switch node.text("direction") {
        case "right": (.leading, .trailing)
        case "diagonal": (.topLeading, .bottomTrailing)
        default: (.top, .bottom)
        }
    }
}

private struct PartOutline: Shape {
    let kind: String
    let radius: CGFloat
    let path: Path?

    func path(in rect: CGRect) -> Path {
        switch kind {
        case "circle": Path(ellipseIn: rect)
        case "capsule": Capsule().path(in: rect)
        case "path": path ?? Path()
        default: Path(roundedRect: rect, cornerRadius: min(radius, min(rect.width, rect.height) / 2))
        }
    }
}

/// An SVG path's `d`, in points from the node's top left: M L H V C Q Z, absolute or relative. Anything else ends
/// the path where it stands; numbers are held to ±10,000 and commands to 2,000, since the text is a Part's.
enum PartPath {
    static let commandLimit = 2_000

    static func parse(_ d: String) -> Path {
        var path = Path()
        var scanner = Scanner(d.utf8.prefix(64 * 1024))
        var current = CGPoint.zero, start = CGPoint.zero
        var command: UInt8 = 0
        var count = 0
        while count < commandLimit {
            if let letter = scanner.letter() { command = letter } else if command == 0 || scanner.atEnd { break }
            // After a move, more pairs are lines.
            let relative = command >= UInt8(ascii: "a")
            func point() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            }
            count += 1
            switch UInt8(ascii: "A") + (command - (relative ? UInt8(ascii: "a") : UInt8(ascii: "A"))) {
            case UInt8(ascii: "M"):
                guard let to = point() else { return path }
                path.move(to: to)
                (current, start) = (to, to)
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "L"):
                guard let to = point() else { return path }
                path.addLine(to: to)
                current = to
            case UInt8(ascii: "H"):
                guard let x = scanner.number() else { return path }
                current.x = relative ? current.x + x : x
                path.addLine(to: current)
            case UInt8(ascii: "V"):
                guard let y = scanner.number() else { return path }
                current.y = relative ? current.y + y : y
                path.addLine(to: current)
            case UInt8(ascii: "C"):
                guard let c1 = point(), let c2 = point(), let to = point() else { return path }
                path.addCurve(to: to, control1: c1, control2: c2)
                current = to
            case UInt8(ascii: "Q"):
                guard let c = point(), let to = point() else { return path }
                path.addQuadCurve(to: to, control: c)
                current = to
            case UInt8(ascii: "Z"):
                path.closeSubpath()
                current = start
                command = 0
            default:
                return path
            }
        }
        return path
    }

    private struct Scanner {
        private let bytes: [UInt8]
        private var index = 0

        init(_ bytes: some Sequence<UInt8>) { self.bytes = Array(bytes) }

        private mutating func skipSpace() {
            while index < bytes.count, [UInt8(ascii: " "), UInt8(ascii: ","), 9, 10, 13].contains(bytes[index]) { index += 1 }
        }

        var atEnd: Bool {
            mutating get {
                skipSpace()
                return index >= bytes.count
            }
        }

        mutating func letter() -> UInt8? {
            skipSpace()
            guard index < bytes.count, (bytes[index] | 0x20) >= UInt8(ascii: "a"), (bytes[index] | 0x20) <= UInt8(ascii: "z") else { return nil }
            defer { index += 1 }
            return bytes[index]
        }

        mutating func number() -> CGFloat? {
            skipSpace()
            let from = index
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: "+") { index += 1 }
            var dot = false
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: "."), !dot { dot = true } else if byte < UInt8(ascii: "0") || byte > UInt8(ascii: "9") { break }
                index += 1
            }
            guard index > from, let value = Double(String(decoding: bytes[from..<index], as: UTF8.self)), value.isFinite else {
                index = from
                return nil
            }
            return CGFloat(min(max(value, -10_000), 10_000))
        }
    }
}

/// `image`: a picture from the Part's own `assets/`, found by the host. It needs `alt`, or it is decoration and
/// VoiceOver passes it by. `fit`: "contain" (the default) or "cover". An animated one is played by the host (§9.1):
/// its first frame alone under Reduce Motion, and paused while it can't be seen or the Mac saves power. An SVG is
/// drawn natively at the size it is shown (V1.4), its `currentColor` the theme's ink.
struct PartImage: View {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partPlaysPictures) private var playsPictures

    /// Whether the host plays this picture, or draws it once as its first frame.
    static func plays(_ picture: PartPicture, reduceMotion: Bool, allowed: Bool = true) -> Bool {
        picture.animated && !reduceMotion && allowed
    }

    var body: some View {
        let alt = node.label("alt")
        if let picture = host?.picture(node.text("src") ?? "") {
            Group {
                if let svg = picture.svg {
                    PartSVGView(picture: svg)
                        .aspectRatio(svg.svg.width / max(svg.svg.height, 0.001), contentMode: node.text("fit") == "cover" ? .fill : .fit)
                } else if Self.plays(picture, reduceMotion: reduceMotion, allowed: playsPictures) {
                    PartAnimatedImage(image: picture.image, cover: node.text("fit") == "cover")
                        .aspectRatio(picture.image.size.width / max(picture.image.size.height, 1),
                                     contentMode: node.text("fit") == "cover" ? .fill : .fit)
                } else {
                    Image(nsImage: picture.image).resizable()
                        .aspectRatio(contentMode: node.text("fit") == "cover" ? .fill : .fit)
                }
            }
            .modifier(PartTint(tint: PartColor.color(node["tint"], as: .text)))
            .modifier(PartLabel(label: alt))
        }
    }
}

/// herdr's `svg()` (P8.9 S2): the picture as a shape, filled with one color (the words' around it unless it says its
/// own), its own colors ignored, as herdr draws an icon.
private struct PartTint: ViewModifier {
    let tint: Color?
    func body(content: Content) -> some View {
        // The picture keeps its own size; the color is drawn through it.
        if let tint { content.hidden().overlay { tint.mask { content } } } else { content }
    }
}

/// An SVG drawn by Coral's own renderer off the main thread, into a bitmap the size it is laid out at: sharp at any
/// size, drawn again when its size or Light, Dark or Increase Contrast changes its ink, and never again once a draw
/// was slow (`PartSVGPicture`).
struct PartSVGView: View {
    let picture: PartSVGPicture
    @Environment(\.displayScale) private var scale
    @Environment(\.self) private var environment
    @Environment(\.partDrawsSVGInPlace) private var inPlace
    @State private var drawn: (key: PartSVGRaster.Key, image: CGImage)?

    var body: some View {
        if inPlace {
            Canvas { context, size in
                let ink = Theme.textPrimary.resolve(in: context.environment).cgColor
                context.withCGContext { cg in picture.svg.draw(in: cg, rect: CGRect(origin: .zero, size: size), currentColor: ink) }
            }
        } else {
            raster
        }
    }

    private var raster: some View {
        GeometryReader { geometry in
            let key = PartSVGRaster.Key(size: geometry.size, scale: scale,
                                        ink: PartSVG.rgba(Theme.textPrimary.resolve(in: environment).cgColor),
                                        maxPixels: picture.maxPixels)
            // Always a view here, before the first draw too, for the task to run from.
            ZStack {
                Color.clear
                if let drawn { Image(decorative: drawn.image, scale: scale).resizable() }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .task(id: key) {
                guard key.width > 0, key.height > 0, drawn?.key != key else { return }
                // While a window is resized the last one stands in, until the size rests.
                if drawn != nil {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled else { return }
                }
                if let image = await PartSVGRaster.draw(picture, key) { drawn = (key, image) }
            }
        }
    }
}

enum PartSVGRaster {
    /// The longest one draw may take before its picture is never drawn again.
    static let slowSeconds = 0.25

    struct Key: Equatable, Sendable {
        var width: Int
        var height: Int
        var ink: PartSVG.RGBA

        init(size: CGSize, scale: CGFloat, ink: PartSVG.RGBA, maxPixels: Int = .max) {
            var w = Double(min(Int((size.width * scale).rounded(.up)), 4_096))
            var h = Double(min(Int((size.height * scale).rounded(.up)), 4_096))
            // A draw that would cost more than its budget is made smaller, keeping its shape.
            if w * h > Double(maxPixels), w > 0, h > 0 {
                let shrink = (Double(maxPixels) / (w * h)).squareRoot()
                w = max(1, (w * shrink).rounded(.down))
                h = max(1, (h * shrink).rounded(.down))
            }
            width = Int(w)
            height = Int(h)
            self.ink = ink
        }
    }

    static func draw(_ picture: PartSVGPicture, _ key: Key, slowSeconds: Double = slowSeconds) async -> CGImage? {
        guard !picture.slow else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let start = DispatchTime.now().uptimeNanoseconds
            let image = picture.svg.image(width: key.width, height: key.height, ink: key.ink)
            guard Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 <= slowSeconds else {
                picture.markSlow()
                return nil
            }
            return image
        }.value
    }
}

/// Paint and pictures are one thing to VoiceOver when they say what they are, and nothing when they don't.
private struct PartLabel: ViewModifier {
    let label: String

    func body(content: Content) -> some View {
        if label.isEmpty {
            content.accessibilityHidden(true)
        } else {
            content.accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityAddTraits(.isImage)
        }
    }
}

/// An animated picture, played by AppKit. `PlayingImageView` stops it whenever nobody can see it.
struct PartAnimatedImage: NSViewRepresentable {
    let image: NSImage
    let cover: Bool

    func makeNSView(context: Context) -> PlayingImageView {
        let view = PlayingImageView()
        view.imageScaling = cover ? .scaleAxesIndependently : .scaleProportionallyUpOrDown
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        show(image, in: view)
        return view
    }

    func updateNSView(_ view: PlayingImageView, context: Context) {
        if view.source !== image { show(image, in: view) }
        view.refresh()
    }

    /// Each view plays its own copy: AppKit moves the picture's own frame along, so two views of one picture
    /// would each push the other on.
    private func show(_ image: NSImage, in view: PlayingImageView) {
        view.source = image
        view.image = image.copy() as? NSImage
        view.refresh()
    }
}

/// Plays only while it is in a window some of which shows, it isn't hidden, and Low Power Mode is off.
final class PlayingImageView: NSImageView {
    private var observers: [NSObjectProtocol] = []
    /// The picture its own copy was made from.
    var source: NSImage?

    static func plays(inWindow: Bool, windowVisible: Bool, hidden: Bool, lowPower: Bool) -> Bool {
        inWindow && windowVisible && !hidden && !lowPower
    }

    func refresh() {
        animates = Self.plays(inWindow: window != nil, windowVisible: window?.occlusionState.contains(.visible) == true,
                              hidden: isHiddenOrHasHiddenAncestor, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let window {
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                                    queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
            observers.append(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                                                    queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    override func viewDidHide() {
        super.viewDidHide()
        refresh()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refresh()
    }
}
