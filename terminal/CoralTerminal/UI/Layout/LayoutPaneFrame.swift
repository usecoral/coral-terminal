import CoralKit
import CoralParts
import Foundation

/// How each side of the open tab is framed (P4.2 step L8, `docs/36` §10.8), in herdr's own words for a pane's frame.
/// The canvas's block says it:
///
///     { "id": "main", "type": "block", "content": "coral/canvas",
///       "pane": { "gap": 6, "radius": 6, "background": "surface", "border": { "width": 1, "color": "hairline" },
///                 "focus": { "width": 1, "color": "accent" }, "lone": true,
///                 "header": { "content": { "mod": "pane-title" }, "height": 30, "position": "top", "reveal": "always" } } }
///
/// A pane here is a side of the canvas: each of the two tabs of a pair (T1.2), and a tab on its own when the frame
/// says `lone`. A key left out keeps Coral's own (8 between sides, 12-point corners, its hairline, its brighter edge
/// on the open side); said, it is exact. The frame is the file's; which side is open and which one needs the person
/// stay Coral's to say (the dim over the other side, the amber edge), over whatever a file paints.
struct LayoutPaneFrame: Equatable, Sendable {
    /// The room between a pair's two sides.
    var gap: Double?
    var radius: Double?
    /// What is behind a side's own pieces, in place of Coral's card color.
    var background: LayoutPaint.Background?
    /// The line around a side, and the one that takes its place on the open side.
    var border: LayoutPaint.Border?
    var focus: LayoutPaint.Border?
    /// Frames a tab on its own too. Left out, only a pair's sides are framed and a tab on its own is Coral's card.
    var lone = false
    var header: Header?

    /// A view of the person's own drawn on every framed side in place of Coral's own row, one copy a side.
    struct Header: Equatable, Sendable {
        var view: LayoutView
        var height = Header.heightUnset
        var position = Position.top
        var reveal = Reveal.always

        enum Position: String, CaseIterable, Sendable {
            case top, bottom
        }

        enum Reveal: String, CaseIterable, Sendable {
            case always
            /// Drawn only while the pointer is on the side. Its room is kept either way: herdr lays such a header
            /// over the terminal, and here no view lies over a tab (an agent's prompt, the message box, an ask).
            case hover
        }

        /// herdr's own default, and what 81 of its 121 shared headers say.
        static let heightUnset = 30.0
        /// The gallery's run from 19 to 74.
        static let heights = 12.0...200.0

        /// The room it takes from the tab, whether it is always drawn or only under the pointer.
        var room: Double { height }
    }

    var isEmpty: Bool { self == LayoutPaneFrame() }

    /// The roundest corner a side takes. A side is cut to its corners, the terminal and an ask's buttons with it,
    /// so this is a number of its own, not a node's (whose corners only shape paint): herdr's gallery reaches 16.
    static let radiusLimit = 32.0

    /// Whether a side is framed by the file: every side of a pair, and a tab on its own only when it says so.
    func frames(paired: Bool) -> Bool { paired || lone }

    /// The widest line a side may wear, open or not: what its pieces are kept clear of, so nothing moves when the
    /// open side changes. Never under Coral's own (the open side's edge where the file says no `focus`, the amber
    /// of a side that needs you), which is drawn on a framed side too. Nil when the file says neither line: Coral's
    /// own is drawn over the side's edge, as before.
    var line: Double? {
        guard border != nil || focus != nil else { return nil }
        return max(border?.width ?? 0, focus?.width ?? 0, PaneLine.own)
    }

    /// The room the frame takes from a canvas, beyond what Coral's own takes: both sides' lines and what the gap
    /// adds across, a side's line and its header down. What the room rules hold the canvas to (`LayoutRoom`).
    func take(ownGap: Double) -> (width: Double, height: Double) {
        let line = line ?? 0
        return (4 * line + max(0, (gap ?? ownGap) - ownGap), 2 * line + (header.map { $0.room + Self.notesRoom } ?? 0))
    }

    /// The line Coral may still draw under a header that took its row's place (a side that needs the person, hooks
    /// off, the way back to both sides): counted with the header's room, so it never squeezes the tab.
    static let notesRoom = 34.0
}

/// The line a side of the canvas wears now: the file's, or Coral's own where the file says none.
struct PaneLine: Equatable, Sendable {
    enum Ink: Equatable, Sendable {
        /// Coral's own: its hairline, the brighter edge of a pair's open side, the amber of a side that needs you.
        case hairline, open, needs
        case file(LayoutColor)
    }

    var ink: Ink
    var width: Double

    /// How wide Coral's own brighter edge and its amber one are.
    static let own = 1.5

    init(ink: Ink, width: Double) {
        self.ink = ink
        self.width = width
    }

    /// `frame`: the layout's, when it frames this side. `open`: the side that takes the keys. `asking`: a side of a
    /// pair that isn't open and whose agent needs the person.
    init(_ frame: LayoutPaneFrame?, open: Bool, paired: Bool, asking: Bool) {
        let rest = frame?.border.map { (ink: Ink.file($0.color), width: $0.width) } ?? (ink: .hairline, width: 1)
        if asking {
            // Coral's to say, over whatever line a file draws: never thinner than Coral's own.
            (ink, width) = (.needs, max(Self.own, rest.width))
        } else if open, let focus = frame?.focus {
            (ink, width) = (.file(focus.color), focus.width)
        } else if open, paired {
            // A pair's open side with no `focus` said keeps Coral's brighter edge.
            (ink, width) = (.open, max(Self.own, rest.width))
        } else {
            (ink, width) = rest
        }
    }
}

// MARK: Reading a file

extension LayoutPaneFrame {
    static let keys = ["gap", "radius", "background", "border", "focus", "lone", "header"]
    static let headerKeys = ["content", "height", "position", "reveal"]

    private static func quoted(_ text: String) -> String { "\"\(PartFinding.plain(text, limit: 60))\"" }

    /// Read strictly, as the rest of a layout file, each value by the words a node's paint is read by.
    init(_ value: JSONValue) throws(LayoutPaintProblem) {
        guard case .object(let object) = value else {
            throw LayoutPaintProblem(words: "pane is { \"gap\": 6, \"radius\": 6, \"border\": { … }, \"focus\": { … }, \"lone\": true, \"header\": { … } }")
        }
        if let unknown = object.keys.sorted().first(where: { !Self.keys.contains($0) }) {
            // herdr's own frame has a shadow no shared layout says: its own words, as what a node says and isn't drawn.
            throw LayoutPaintProblem(words: unknown == "shadow"
                ? "\"shadow\" on a pane is not drawn by this Coral yet"
                : "\(Self.quoted(unknown)) is not something a pane's frame says: \(Self.keys.joined(separator: ", "))")
        }
        if let said = object["gap"] { gap = try LayoutPaint.points(said, of: "a pane's gap") }
        if let said = object["radius"] { radius = try LayoutPaint.points(said, of: "a pane's radius", limit: Self.radiusLimit) }
        if let said = object["background"] { background = try LayoutPaint.background(said) }
        if let said = object["border"] { border = try LayoutPaint.border(said, of: "border") }
        if let said = object["focus"] { focus = try LayoutPaint.border(said, of: "focus") }
        // The amber edge is how Coral marks a side that needs the person: no side wears it by a file's word.
        for line in [border, focus] where line?.color == .named("needsYou") {
            throw LayoutPaintProblem(words: "\"needsYou\" is Coral's own mark on a side that needs you: it is not a pane's line")
        }
        if let said = object["lone"] {
            guard case .bool(let lone) = said else { throw LayoutPaintProblem(words: "lone is true or false") }
            self.lone = lone
        }
        if let said = object["header"] { header = try Header(said) }
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [:]
        if let gap { object["gap"] = .number(gap) }
        if let radius { object["radius"] = .number(radius) }
        if let background { object["background"] = background.json }
        if let border { object["border"] = border.json }
        if let focus { object["focus"] = focus.json }
        if lone { object["lone"] = .bool(true) }
        if let header { object["header"] = header.json }
        return .object(object)
    }
}

extension LayoutPaneFrame.Header {
    init(_ value: JSONValue) throws(LayoutPaintProblem) {
        let shape = "header is { \"content\": { \"mod\": \"<a mod's folder>\" }, \"height\": 30, \"position\": \"top\", \"reveal\": \"always\" }"
        guard case .object(let object) = value else { throw LayoutPaintProblem(words: shape) }
        if let unknown = object.keys.sorted().first(where: { !LayoutPaneFrame.headerKeys.contains($0) }) {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(unknown, limit: 60))\" is not something a pane's header says: \(LayoutPaneFrame.headerKeys.joined(separator: ", "))")
        }
        guard case .object(let content)? = object["content"] else { throw LayoutPaintProblem(words: shape) }
        // `part` is what a mod's header said before M1, still read.
        if let unknown = content.keys.sorted().first(where: { !["mod", "part", "props"].contains($0) }) {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(unknown, limit: 60))\" is not something a header's content says: mod, props")
        }
        guard content["mod"] == nil || content["part"] == nil else {
            throw LayoutPaintProblem(words: "a header's content says \"mod\" once, not \"part\" too")
        }
        guard let part = (content["mod"] ?? content["part"])?.string else {
            throw LayoutPaintProblem(words: "a header's content needs \"mod\": a mod's folder name")
        }
        guard PartFiles.isID(part) else {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(part, limit: 60))\" is not a mod's name: lowercase letters, digits and dashes")
        }
        var props: JSONValue?
        if let said = content["props"] {
            guard case .object = said else { throw LayoutPaintProblem(words: "props is { … }: what the header is for") }
            guard said.depth(limit: LayoutNode.propsDepth + 1) <= LayoutNode.propsDepth else {
                throw LayoutPaintProblem(words: "props nests more than \(LayoutNode.propsDepth) deep")
            }
            props = said
        }
        view = LayoutView(part, props: props)
        if let said = object["height"] {
            let heights = LayoutPaneFrame.Header.heights
            guard case .number(let points) = said, points.isFinite, heights.contains(points) else {
                throw LayoutPaintProblem(words: "a header's height is a number of points, \(Int(heights.lowerBound)) to \(Int(heights.upperBound))")
            }
            height = points
        }
        if let said = object["position"] {
            guard let position = said.string.flatMap(Position.init(rawValue:)) else {
                throw LayoutPaintProblem(words: "position is \"top\" or \"bottom\"")
            }
            self.position = position
        }
        if let said = object["reveal"] {
            guard let reveal = said.string.flatMap(Reveal.init(rawValue:)) else {
                throw LayoutPaintProblem(words: "reveal is \"always\" or \"hover\"")
            }
            self.reveal = reveal
        }
    }

    /// As it was said, with what herdr's own files always say written out: a file reads the same in both apps.
    var json: JSONValue {
        var content: [String: JSONValue] = ["mod": .string(view.part)]
        if let props = view.props { content["props"] = props }
        return .object(["content": .object(content), "height": .number(height), "position": .string(position.rawValue),
                        "reveal": .string(reveal.rawValue)])
    }
}

// MARK: Where a layout says it

extension LayoutNode {
    /// The frame of the open tab's sides: what the canvas's block says, wherever the tree puts it. With several
    /// blocks of it (P8.11), the one on screen's, else the first's.
    var paneFrame: LayoutPaneFrame? {
        if let shown = shownCanvas { return shown.pane }
        var found: LayoutPaneFrame?
        var seen = false
        walk { node, _ in
            if !seen, case .block(.canvas) = node.kind { found = node.pane; seen = true }
        }
        return found
    }

    /// The first block of the open tab on screen as the tree stands (`showsCanvas`).
    var shownCanvas: LayoutNode? {
        guard !hidden else { return nil }
        switch kind {
        case .block(let element): return element == .canvas ? self : nil
        case .row(let children), .column(let children): return children.lazy.compactMap(\.shownCanvas).first
        case .stack(let children):
            let face = children.first { $0.id != nil && $0.id == active } ?? children.first
            return face?.shownCanvas
        }
    }
}

extension CoralLayout {
    var paneFrame: LayoutPaneFrame? { root.paneFrame }

    /// The view a layout draws on every framed side, when it names one.
    var headerView: LayoutView? { paneFrame?.header?.view }

    /// The mod a right-click on a terminal opens, and the one that draws Coral's plain notices (L11).
    var menuView: LayoutView? { root.menu.map { LayoutView($0) } }
    var noticeView: LayoutView? { root.notices.map { LayoutView($0) } }

    /// Every view the layout brings to the window: the ones it places, its header's, its menu's and its notices'.
    var viewsWithHeader: [LayoutView] {
        var all = views
        for view in [headerView, menuView, noticeView].compactMap(\.self) where !all.contains(where: { $0.part == view.part }) {
            all.append(view)
        }
        return all
    }
}
