import AppKit
import SwiftUI

// What a layout's nodes paint (plan P4.2 L6, docs/36 §10.7), drawn by Coral: one layer under every piece of the
// window, a parent's paint under its children's. Nothing here is over a piece, takes a click or is read aloud. Where
// paint would leave Coral's own words unread, Coral's own color goes back under them (`LayoutContrast`).

// MARK: Keeping Coral's own words read

/// Whether the words of Coral's own pieces can be read over what a layout paints behind them, and how much of
/// Coral's own color it takes under a piece to make it so. Paint is the file's; needs you, search and the list of
/// agents are the person's way around, so a white window under white words is those pieces hidden by another name.
///
/// The measure is WCAG's: 4.5 to 1 for a piece's words and 3 to 1 for its quieter and its faint ones (the search
/// field's label, the bar's marks, a row's second line) and for the count of what needs the person, or what Coral's
/// own window gives each where that is less. Over paint the faint ones are drawn in their stronger set, the one glass
/// has (`Theme.chromeTertiary`), and are measured in it. Under Increase Contrast, no paint is left under Coral's
/// pieces at all.
enum LayoutContrast {
    /// A color as sRGB, each from 0 to 1, with how much of what is under it it covers.
    struct Shade: Equatable {
        var red: Double
        var green: Double
        var blue: Double
        var alpha = 1.0

        /// The two ends of what a color can be.
        static let darkest = Shade(red: 0, green: 0, blue: 0)
        static let lightest = Shade(red: 1, green: 1, blue: 1)

        /// This over `under`, as the window composites it.
        func over(_ under: Shade) -> Shade {
            Shade(red: alpha * red + (1 - alpha) * under.red, green: alpha * green + (1 - alpha) * under.green,
                  blue: alpha * blue + (1 - alpha) * under.blue)
        }
    }

    /// Every color that may lie behind a piece: for each of red, green and blue the least and the most. A color's
    /// lightness grows with each of the three, so the darkest that may be there is `low` and the lightest `high`.
    struct Hull: Equatable {
        var low: Shade
        var high: Shade

        init(_ shade: Shade) {
            low = shade
            high = shade
        }

        init(low: Shade, high: Shade) {
            self.low = low
            self.high = high
        }

        static let anything = Hull(low: Shade.darkest, high: Shade.lightest)

        func with(_ other: Hull) -> Hull {
            Hull(low: Shade(red: min(low.red, other.low.red), green: min(low.green, other.low.green), blue: min(low.blue, other.low.blue)),
                 high: Shade(red: max(high.red, other.high.red), green: max(high.green, other.high.green), blue: max(high.blue, other.high.blue)))
        }

        func under(_ shade: Shade) -> Hull { Hull(low: shade.over(low), high: shade.over(high)) }
    }

    /// Something a layout draws that may lie behind a piece.
    struct Behind: Equatable {
        var rect: CGRect
        /// How round its corners are; nil for what never fills its rect (a shadow, a picture that may be see-through
        /// or shown whole with room beside it).
        var radius: CGFloat?
        /// The colors it may show there: one for a color, each stop for a gradient. Nil for a picture, which may
        /// show any.
        var shades: [Shade]?

        /// Whether all of `piece` is under it: inside its box, and clear of its round corners. A corner of radius r
        /// cuts 0.29 r off the box's own corner along the diagonal, so a piece that far inside every edge is under
        /// the paint whatever the corner's curve.
        func covers(_ piece: CGRect) -> Bool {
            guard let radius else { return false }
            return rect.insetBy(dx: 0.3 * radius, dy: 0.3 * radius).contains(piece)
        }
    }

    /// How light a color is, from 0 to 1 (WCAG's relative luminance).

    static func luminance(_ shade: Shade) -> Double {
        func linear(_ channel: Double) -> Double {
            let value = min(max(channel, 0), 1)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(shade.red) + 0.7152 * linear(shade.green) + 0.0722 * linear(shade.blue)
    }

    /// The contrast between two lightnesses, from 1 to 21.
    static func ratio(_ one: Double, _ other: Double) -> Double {
        (max(one, other) + 0.05) / (min(one, other) + 0.05)
    }

    /// Every color that may lie behind `rect`, with `paints` drawn in order over `base`: the window's own color, or
    /// every color it may be where the window is glass. Nil when none of them is behind it: the window is Coral's own
    /// there.
    static func hull(behind rect: CGRect, of paints: [Behind], over base: Shade) -> Hull? {
        hull(behind: rect, of: paints, over: Hull(base))
    }

    static func hull(behind rect: CGRect, of paints: [Behind], over base: Hull) -> Hull? {
        var hull = base
        var painted = false
        for paint in paints {
            let shared = paint.rect.intersection(rect)
            guard !shared.isNull, shared.width > 0, shared.height > 0 else { continue }
            painted = true
            var over: Hull?
            if let shades = paint.shades {
                for shade in shades { over = over.map { $0.with(hull.under(shade)) } ?? hull.under(shade) }
            } else {
                over = .anything
            }
            guard let over else { continue }
            // Where it leaves some of the piece uncovered, what was there before may still show.
            hull = paint.covers(rect) ? over : hull.with(over)
        }
        return painted ? hull : nil
    }

    /// Words and the least contrast they keep.
    struct Words: Equatable {
        var shade: Shade
        var least: Double
    }

    /// Whether every one of `words` keeps its contrast against every color of `hull`.
    static func reads(_ words: [Words], over hull: Hull) -> Bool {
        let low = luminance(hull.low), high = luminance(hull.high)
        return words.allSatisfy { word in
            let own = luminance(word.shade)
            // Lighter than all of it, or darker than all of it: a color between the two could be the words' own.
            return (own >= high && ratio(own, high) >= word.least) || (own <= low && ratio(own, low) >= word.least)
        }
    }

    /// How much of `chrome` (Coral's own color for the window) goes under a piece so that `words` are read over
    /// `hull`: 0 when they are read as it is, 1 for all of it. The least that does, and that every stronger one
    /// does too, in steps of a fiftieth.
    static func plate(over hull: Hull, chrome: Shade, words: [Words]) -> Double {
        // What Coral's own window gives is all that can be asked for: with all of its color back, that is what is there.
        let own = luminance(chrome)
        let held = words.map { Words(shade: $0.shade, least: min($0.least, ratio(luminance($0.shade), own))) }
        var least = 1.0
        for step in stride(from: 50, through: 0, by: -1) {
            let strength = Double(step) / 50
            var plate = chrome
            plate.alpha = strength
            guard reads(held, over: hull.under(plate)) else { break }
            least = strength
        }
        return least
    }

    static let wordsLeast = 4.5
    static let quietLeast = 3.0
}

/// Coral's own color under one of its pieces, where a layout's paint would leave the piece's words unread.
struct LayoutPlate: Equatable {
    var piece: LayoutElement
    var rect: CGRect
    var radius: CGFloat
    /// How much of Coral's own color: above 0, 1 at most.
    var strength: Double
}

extension LayoutFrames {
    /// Coral's pieces that draw their words straight on the window, each with the room its drawing takes: the bar, the
    /// sidebar, and the two strips with the gap they bring. The canvas and the inspector are cards with a fill of
    /// their own.
    func onWindow(gap: CGFloat) -> [(piece: LayoutElement, rect: CGRect, radius: CGFloat)] {
        var pieces: [(piece: LayoutElement, rect: CGRect, radius: CGFloat)] = []
        for (piece, grow, radius) in [(LayoutElement.topBar, CGFloat(0), CGFloat(0)), (.tabBar, gap, 10), (.sidebar, 0, 10), (.statusBar, gap, 10)] {
            guard let frame = frames[piece], frame.width > 0, frame.height > 0 else { continue }
            pieces.append((piece, frame.insetBy(dx: -grow, dy: -grow), radius))
        }
        // The bar's items as blocks of their own (L5): each is marks and words on whatever its block paints, in the
        // middle of its block and as large as its own drawing.
        for (piece, rect) in drawnPieces { pieces.append((piece, rect, 8)) }
        return pieces
    }

    /// Coral's pieces that have something of a layout's paint behind them. Their faint words are drawn in their
    /// stronger set (`\.onGlass`), which is the one the plates are measured with.
    func painted(gap: CGFloat) -> Set<LayoutElement> {
        guard !paints.isEmpty else { return [] }
        return Set(onWindow(gap: gap).filter { piece in
            paints.contains { paint in
                let reach = paint.paint.shadow?.reach ?? 0
                return paint.rect.insetBy(dx: -reach, dy: -reach).intersects(piece.rect)
            }
        }.map(\.piece))
    }

    /// The plates this window needs. `shade` gives a layout's color as it is drawn now. `chrome` is Coral's own color
    /// for the window and `words` what its pieces are written in, each with the least it keeps; `base` is every color
    /// the window may be before any paint (`chrome` alone, or more where the window is glass). `increased`: Increase
    /// Contrast is on, and no paint stays under a piece.
    func plates(gap: CGFloat, base: LayoutContrast.Hull, chrome: LayoutContrast.Shade, words: [LayoutContrast.Words],
                increased: Bool, shade: (LayoutColor) -> LayoutContrast.Shade) -> [LayoutPlate] {
        guard !paints.isEmpty else { return [] }
        let behind = behind(shade: shade)
        return onWindow(gap: gap).compactMap { piece, rect, radius in
            guard let hull = LayoutContrast.hull(behind: rect, of: behind, over: base) else { return nil }
            let strength = increased ? 1 : LayoutContrast.plate(over: hull, chrome: chrome, words: words)
            return strength > 0 ? LayoutPlate(piece: piece, rect: rect, radius: radius, strength: strength) : nil
        }
    }

    /// Everything the layout's nodes draw that may lie behind a piece, in the order it is drawn.
    func behind(shade: (LayoutColor) -> LayoutContrast.Shade) -> [LayoutContrast.Behind] {
        var behind: [LayoutContrast.Behind] = []
        for paint in paints {
            // Its shadow first: it is drawn under the paint, and reaches past the node's own edge.
            if let shadow = paint.paint.shadow {
                var dark = LayoutContrast.Shade.darkest
                dark.alpha = Theme.paintShadowDarkest
                behind.append(.init(rect: paint.rect.insetBy(dx: -shadow.reach, dy: -shadow.reach), radius: nil, shades: [dark]))
            }
            switch paint.paint.background {
            case .color(let color)?:
                behind.append(.init(rect: paint.rect, radius: paint.radius, shades: [shade(color)]))
            case .gradient(let colors, _)?:
                behind.append(.init(rect: paint.rect, radius: paint.radius, shades: colors.map(shade)))
            case .picture?:
                // Whether or not it is read yet: what is under a piece doesn't change as a picture comes in.
                behind.append(.init(rect: paint.rect, radius: nil, shades: nil))
            case nil: break
            }
            // Its line last, over its background: a ring that covers nothing whole. A node's own line is never
            // under what the node holds, but it may be under a piece of another part of the window.
            if let border = paint.paint.border, border.width > 0 {
                behind.append(.init(rect: paint.rect, radius: nil, shades: [shade(border.color)]))
            }
        }
        return behind
    }
}

extension LayoutPaneFrame {
    /// How much of Coral's card color goes back over a side's `background` (L8) so that a tab's own words are read:
    /// its header's, the chat's, a banner's. `base`: every color that may show through it (the window behind the
    /// canvas, with what the layout paints there); `card`: Coral's color for the canvas; `words`: what a tab is
    /// written in, each with the least it keeps. 0 when they are read as it is. A picture may show any color.
    static func plate(over background: LayoutPaint.Background, behind base: LayoutContrast.Hull, card: LayoutContrast.Shade,
                      words: [LayoutContrast.Words], shade: (LayoutColor) -> LayoutContrast.Shade) -> Double {
        let hull: LayoutContrast.Hull
        switch background {
        case .color(let color):
            hull = base.under(shade(color))
        case .gradient(let colors, _):
            let each = colors.map { base.under(shade($0)) }
            guard let first = each.first else { return 0 }
            hull = each.dropFirst().reduce(first) { $0.with($1) }
        case .picture:
            hull = .anything
        }
        return LayoutContrast.plate(over: hull, chrome: card, words: words)
    }
}

// MARK: Colors and shadows as they are drawn

extension LayoutColor {
    /// The color as the window draws it. One of Coral's by name follows Light, Dark and Increase Contrast.
    var color: Color {
        switch self {
        case .named("chrome"): Theme.chrome
        case .named(let name): PartColor.token(name, as: .fill) ?? .clear
        // The file's own color, drawn as a view's raw color is.
        case .raw: PartColor.raw(text) ?? .clear
        }
    }
}

extension LayoutContrast.Shade {
    /// A color as it is drawn in `environment`.
    init(_ color: Color, in environment: EnvironmentValues) {
        let resolved = color.resolve(in: environment)
        self.init(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue), alpha: Double(resolved.opacity))
    }
}

/// A node's shadow by its name: how far it blurs, how far it falls, how dark it is.
extension LayoutPaint.Shadow {
    var blur: CGFloat {
        switch self {
        case .sm: 3
        case .md: 9
        case .lg: 22
        }
    }

    var fall: CGFloat {
        switch self {
        case .sm: 1
        case .md: 4
        case .lg: 10
        }
    }

    var color: Color {
        switch self {
        case .sm: Theme.paintShadowSmall
        case .md: Theme.paintShadowMedium
        case .lg: Theme.paintShadowLarge
        }
    }

    /// How far past the node's edge it may be seen.
    var reach: CGFloat { 2 * blur + fall }
}

// MARK: Pictures

/// The pictures of `backgrounds/` that the layouts on screen paint with, read and decoded off the main thread and
/// kept while a window's layout names them. A view's own pictures are the views' manager's (`PartsManager.picture`).
@MainActor
@Observable
final class LayoutPictures {
    static let shared = LayoutPictures()

    private(set) var images: [String: CGImage] = [:]
    /// Counts the times there was reason to look at the files again: the app came forward, or something under
    /// `backgrounds/` changed (`YoursLayout`'s watcher says so). A window's holding follows it.
    private(set) var looks = 0
    @ObservationIgnored private var stamps: [String: PartFiles.LayoutListing.Stamp] = [:]
    @ObservationIgnored private var held: [ObjectIdentifier: Set<String>] = [:]
    /// The files being read now: two windows that name one file read it once.
    @ObservationIgnored private var reading: Set<String> = []
    @ObservationIgnored private var forward: (any NSObjectProtocol)?

    init() {
        forward = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    func look() { looks += 1 }

    /// Whether a changed path is a file of the folder's `backgrounds/`.
    nonisolated static func isBackground(_ path: String, in folder: ConfigFolder) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent as NSString
        return parent.lastPathComponent == PartFiles.backgroundsName
            && (parent.deletingLastPathComponent as NSString).lastPathComponent == folder.url.lastPathComponent
    }

    /// What a window asks for: the files, and the count of looks it has seen.
    struct Wanted: Equatable {
        var files: Set<String>
        var looks: Int
    }

    /// A window says which files of `backgrounds/` its layouts name. The new and the changed are read; what no
    /// window names any more is let go.
    func hold(_ names: Set<String>, for window: ObjectIdentifier, in folder: ConfigFolder) async {
        held[window] = names.isEmpty ? nil : names
        let wanted = held.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for name in Array(images.keys) where !wanted.contains(name) { images[name] = nil }
        for name in Array(stamps.keys) where !wanted.contains(name) { stamps[name] = nil }
        for name in names.sorted() {
            // A newer call for this window has started: it reads what is left.
            guard !Task.isCancelled else { return }
            guard reading.insert(name).inserted else { continue }
            let read = await Self.read(name, in: folder, unless: stamps[name])
            reading.remove(name)
            // A picture that was read is kept even when a newer call has started since, so it is not read twice;
            // unless no window names the file any more.
            guard held.values.contains(where: { $0.contains(name) }) else { continue }
            switch read {
            case .same: continue
            case .none(let stamp):
                // What the file was is remembered, so one that is no picture is not read again until it changes.
                images[name] = nil
                stamps[name] = stamp
            case .picture(let image, let stamp):
                images[name] = image
                stamps[name] = stamp
            }
        }
    }

    /// A window that is gone names none.
    func release(_ window: ObjectIdentifier) {
        held[window] = nil
        let wanted = held.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for name in Array(images.keys) where !wanted.contains(name) { images[name] = nil }
        for name in Array(stamps.keys) where !wanted.contains(name) { stamps[name] = nil }
    }

    private enum Read: Sendable {
        /// The file is the one already held.
        case same
        /// Nothing there that is a picture: missing, or a link, too large, another kind of file as it is now.
        case none(PartFiles.LayoutListing.Stamp?)
        case picture(CGImage, PartFiles.LayoutListing.Stamp)
    }

    private nonisolated static func read(_ name: String, in folder: ConfigFolder, unless known: PartFiles.LayoutListing.Stamp?) async -> Read {
        guard let stamp = PartFiles.backgroundStamp(name, in: folder) else { return .none(nil) }
        if stamp == known { return .same }
        guard let data = PartFiles.background(name, in: folder), let image = PartPictures.background(data) else { return .none(stamp) }
        return .picture(image, stamp)
    }
}

extension LayoutPicture {
    /// The picture, when it is there to draw.
    @MainActor var image: Image? {
        switch source {
        case .backgrounds(let file):
            LayoutPictures.shared.images[file].map { Image(decorative: $0, scale: 1) }
        case .view(let part, let file):
            // A layout paints with PNG and JPEG: an SVG is drawn only where its cost is bounded, in the mod's own view.
            PartsManager.shared.picture("assets/\(file)", of: part).flatMap { $0.svg == nil ? Image(nsImage: $0.image) : nil }
        }
    }
}

extension WorkspaceUI {
    /// The files of `backgrounds/` this window has read: those of the layout that is drawn, unless it only shows
    /// behind the list and was never kept (L9: nothing of such a layout is read), and those of the layout in use,
    /// which stay read under a preview as its views stay running.
    var backgroundFiles: Set<String> {
        (layoutPreviewHoldsViews ? [] : layout.root.backgroundFiles).union(layoutAsFiled.root.backgroundFiles)
    }
}

/// Keeps the window's pictures read while it is there (`LayoutPictures.hold`), whatever kind of layout it shows.
struct LayoutPicturesHeld: ViewModifier {
    let ui: WorkspaceUI

    func body(content: Content) -> some View {
        let files = ui.backgroundFiles
        content
            .task(id: LayoutPictures.Wanted(files: files, looks: LayoutPictures.shared.looks)) {
                await LayoutPictures.shared.hold(files, for: ObjectIdentifier(ui), in: ui.yoursLayout.folder)
            }
            .onDisappear { LayoutPictures.shared.release(ObjectIdentifier(ui)) }
    }
}

extension LayoutNode {
    /// The files of `backgrounds/` the tree paints with.
    var backgroundFiles: Set<String> {
        Set(pictures.compactMap { picture in
            if case .backgrounds(let file) = picture.source { file } else { nil }
        })
    }
}

// MARK: Drawing

/// Everything a layout's nodes paint, then Coral's own color under the pieces that need it.
struct LayoutPaintLayer: View {
    let frames: LayoutFrames
    /// Whether pictures are drawn: not for a layout that only shows behind the list and was never kept (L9), whose
    /// files are not read either (`WorkspaceUI.backgroundFiles`).
    let pictures: Bool
    /// Whether the window is glass: what is behind it then is the desktop's, not Coral's own color.
    var glass = false

    @Environment(\.self) private var environment
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(frames.paints, id: \.path) { paint in
                LayoutPaintView(paint: paint.paint, size: paint.rect.size, radius: paint.radius, pictures: pictures)
                    .offset(x: paint.rect.minX, y: paint.rect.minY)
                    .transition(.opacity)
            }
            ForEach(plates, id: \.piece) { plate in
                RoundedRectangle(cornerRadius: plate.radius, style: .continuous)
                    .fill(Theme.chrome.opacity(plate.strength))
                    .frame(width: plate.rect.width, height: plate.rect.height)
                    .offset(x: plate.rect.minX, y: plate.rect.minY)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var plates: [LayoutPlate] {
        // As every color of Coral's own decides it (`Theme.contrasted`); the environment's word redraws this when
        // the Mac's setting changes.
        _ = contrast
        let increased = Theme.contrasted(NSApp.effectiveAppearance)
        func shade(_ color: Color) -> LayoutContrast.Shade { .init(color, in: environment) }
        let chrome = shade(Theme.chrome)
        // Through glass anything may show, under the tint the window lays on it.
        let base = glass ? LayoutContrast.Hull.anything.under(shade(Theme.chromeGlassTint)) : LayoutContrast.Hull(chrome)
        let words = [LayoutContrast.Words(shade: shade(Theme.textPrimary), least: LayoutContrast.wordsLeast),
                     .init(shade: shade(Theme.textSecondary), least: LayoutContrast.quietLeast),
                     // The faint words, in the set they are drawn in over paint.
                     .init(shade: shade(Theme.textTertiaryOnGlass), least: LayoutContrast.quietLeast),
                     .init(shade: shade(Theme.needsText), least: LayoutContrast.quietLeast)]
        return frames.plates(gap: WorkspaceView.gap, base: base, chrome: chrome, words: words, increased: increased) { shade($0.color) }
    }
}

/// One node's paint, in the node's own box: its shadow outside it, its background inside its corners, its border along
/// its edge.
struct LayoutPaintView: View {
    let paint: LayoutPaint
    let size: CGSize
    let radius: CGFloat
    let pictures: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if let shadow = paint.shadow {
                // The box's own shape, blurred and let fall: outside the box only, as a box's shadow is, so a node
                // with no background shows none of it inside.
                shape.fill(shadow.color)
                    .blur(radius: shadow.blur)
                    .offset(y: shadow.fall)
                    .mask {
                        Rectangle()
                            .padding(-shadow.reach)
                            .overlay { shape.blendMode(.destinationOut) }
                            .compositingGroup()
                    }
            }
            switch paint.background {
            case .color(let color)?:
                shape.fill(color.color)
            case .gradient(let colors, let angle)?:
                let line = Self.line(angle: angle, in: size)
                // Mixed channel by channel, as CSS mixes: every color between two of them is then between them in
                // red, green and blue, which is what the contrast of Coral's words is measured by.
                shape.fill(.linearGradient(Gradient(colors: colors.map(\.color)).colorSpace(.device), startPoint: line.start, endPoint: line.end))
            case .picture(let picture)?:
                if pictures, let image = picture.image {
                    image
                        .resizable()
                        .aspectRatio(contentMode: picture.fit == .cover ? .fill : .fit)
                        .frame(width: size.width, height: size.height)
                        .clipShape(shape)
                }
            case nil:
                EmptyView()
            }
            if let border = paint.border, border.width > 0 {
                shape.strokeBorder(border.color.color, lineWidth: min(CGFloat(border.width), size.width / 2, size.height / 2))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// Where a gradient's line starts and ends in a box of `size`, as CSS draws `angle`: 0 runs up, 90 across from
    /// the leading edge, 180 down, and the line is as long as it takes for the first and last colors to reach the
    /// corners.
    static func line(angle: Double, in size: CGSize) -> (start: UnitPoint, end: UnitPoint) {
        guard size.width > 0, size.height > 0 else { return (.top, .bottom) }
        let radians = angle * .pi / 180
        let across = sin(radians), down = -cos(radians)
        let half = (abs(across) * size.width + abs(down) * size.height) / 2
        let x = across * half / size.width, y = down * half / size.height
        return (UnitPoint(x: 0.5 - x, y: 0.5 - y), UnitPoint(x: 0.5 + x, y: 0.5 + y))
    }
}
