import CoreGraphics

/// Where every block of a layout's tree sits in the window (P4.2 step L2, `docs/36` §10.1), in window points from
/// the top-left. For the window an `api: 1` file means it gives exactly what the window drew before the tree
/// (`LayoutColumns`, the bar across the top, the strips); for any other tree, the same rules:
///
/// - A row shares its width and a column its height: a node with points takes them, the rest share what is left by
///   weight, each held to its `min` and `max`.
/// - Coral's own pieces have the room they always had when the file gives them none: the bar its height, a strip
///   its height (none while its list is empty). The sidebar's and the inspector's widths are the window's own
///   whatever the file gives (wide or folded, open or closed), until sizes can be set by hand (L4). A column of
///   the sidebar and views' blocks with no size of its own is as wide as the sidebar.
/// - Cards and strips keep `gap` between them and to the window's edges. The bar keeps none: its own height holds
///   the air around it.
/// - Whatever card sits in the window's top-left corner leaves the window buttons their room.
/// - A node may say its own room (L6): `gap` between a row's or a column's children, and `padding` inside its edges.
///   What it says is exactly the room. A node that says `padding` keeps none of Coral's own air to the window's edge,
///   nor does anything under it: the padding is the air, even 0. The window buttons' room is then the file's to leave
///   for Coral's own pieces; a view of the person's still draws clear of them (its box may lie under them).
/// - A `border` takes its width inside the node's edges, as padding does, so nothing the node holds is under it.
/// - A size is the whole node's: its padding and its border are inside it. One of Coral's own pieces that keeps its
///   own size (the bar, a strip, the sidebar, the inspector) keeps it inside its node's padding and border.
/// - A width in points on the sidebar or the inspector (a file's, or its line dragged) is a wish: in a window too
///   narrow for it and for what must be read beside it (the tab a prompt, the bar its search and needs you), the
///   sides give way toward the least they are read at, all by the same measure, as a Finder sidebar does when its
///   window narrows. So a side dragged wide in a large window never costs the tab its room in a small one.
/// - A row or a column may draw a line between its children (L4, `divider`): the line's width is room between them,
///   with `gap`. And the room between two children is a line a person drags, unless the row or the column says
///   `"resizable": false` or one of the two is a piece whose length is Coral's (the bar and the strips down the
///   window, the sidebar while it is folded).
struct LayoutFrames: Equatable {
    /// The window's own measures, as the views that draw each piece have them.
    struct Measures: Equatable {
        var gap: CGFloat
        /// The bar's height, which is also the room the window buttons take in a corner.
        var bar: CGFloat
        /// The tab strip's and the status strip's heights; 0 while its list is empty.
        var tabBar: CGFloat
        var statusBar: CGFloat
        /// The sidebar's width, wide or folded to its rail.
        var sidebar: CGFloat
        /// The inspector's width; 0 while it is closed.
        var inspector: CGFloat
        /// Whether the window shows its buttons (not in full screen).
        var windowButtons = true
        /// The corners of a view's block that says no `radius`: the ones Coral's own cards have (`MainPane.radius`).
        var corner: CGFloat = 12
        /// How far from the window's leading edge the window buttons' room reaches (`TopBar.lightsWidth`).
        var buttons: CGFloat = 84
        /// Whether the sidebar is wide. Folded, it is its rail's width (`sidebar`) whatever a file or a drag gave it.
        var sidebarWide = true
    }

    /// How wide the sidebar and the inspector are made by a file or by hand (L4; the user, 2026-11-13): narrower and
    /// wider than Coral draws them, as a Finder sidebar goes, and never too narrow to read.
    static let sideWidths: ClosedRange<CGFloat> = 200...480
    /// A width said for the sidebar or the inspector, held to those.
    static func sideWidth(_ points: CGFloat) -> CGFloat { min(max(points, sideWidths.lowerBound), sideWidths.upperBound) }
    /// The least width each of these is drawn at and still read (`LayoutRoom.least`): what a side gives way for. The
    /// bar with its search field and needs you, a strip with a few tabs, the tab with a prompt, a status strip with
    /// something in it.
    static let barLeast: CGFloat = 480
    static let tabBarLeast: CGFloat = 320
    static let canvasLeast: CGFloat = 320
    /// The least an agent's or a Terminal's block is drawn at (L12): its name row and a few lines.
    static let holderLeast = CGSize(width: 200, height: 160)
    static let stripLeast: CGFloat = 160
    /// The room between a tab's two sides when its frame says none (`MainPane.splitGap` is this).
    static let splitGap = 8.0
    /// The least a line that is dragged leaves on either side of it, and the least it is grabbed by.
    static let dragLeast: CGFloat = 24
    static let grab: CGFloat = 8

    /// A line drawn between two children of a row or a column (`divider`).
    struct Divider: Equatable {
        var rect: CGRect
        var line: LayoutPaint.Border
    }

    /// The room between two children of a row or a column, which a person drags to size them (L4).
    struct Handle: Equatable, Identifiable {
        /// The row or the column, from the root, and its two children on either side.
        var path: [Int]
        var before: Int
        var after: Int
        /// A row's: it moves sideways.
        var across: Bool
        /// Where it is grabbed: the room between the two, `grab` points at least.
        var rect: CGRect
        /// The two children's lengths along the row or the column.
        var lengthBefore: CGFloat
        var lengthAfter: CGFloat

        var id: String { LayoutFrames.Block.key(id: nil, path: path) + ".\(before)" }
    }

    /// A view of the person's own that is a block of the tree.
    struct Block: Equatable {
        /// Which child of which, from the root.
        var path: [Int]
        /// What tells this block from the view's others: the node's id, else its path. Never an id's own form
        /// (an id has no underscore), so the two can't meet.
        var key: String
        var view: LayoutView
        /// Where the view is drawn: inside its node's padding and border.
        var frame: CGRect
        /// The corners the view is cut to: its node's, less what the padding and the border keep.
        var radius: CGFloat = 12

        static func key(id: String?, path: [Int]) -> String {
            id ?? "_" + path.map(String.init).joined(separator: "_")
        }
    }

    /// A block that holds a tab apart from the open one (L12): an agent's or a Terminal's. Several may say the same;
    /// which of them holds what is `BlockHolding`'s to say.
    struct Holder: Equatable {
        /// Which child of which, from the root.
        var path: [Int]
        /// The node's id, else its path, as a view's block (`Block.key`).
        var key: String
        var element: LayoutElement
        /// Where the tab is drawn: inside its node's padding and border.
        var frame: CGRect
    }

    /// Each of Coral's own pieces. One with no room (a closed inspector, an empty strip) is empty, at the place it
    /// would open. One that is hidden or in a stack's other face has none.
    private(set) var frames: [LayoutElement: CGRect] = [:]
    /// The person's views that are blocks, in reading order.
    private(set) var blocks: [Block] = []
    /// The blocks that hold a tab (L12) and show, in reading order. One with no room has an empty frame, for the room
    /// rules to refuse (`shownHolders` leaves it out).
    private(set) var holders: [Holder] = []

    /// The tab blocks with room to draw in.
    var shownHolders: [Holder] { holders.filter { $0.frame.width >= 1 && $0.frame.height >= 1 } }
    /// What the nodes paint (L6), a parent before its children: the order they are drawn in, under every piece.
    private(set) var paints: [Paint] = []
    /// The lines rows and columns draw between their children (L4), and the ones a person drags.
    private(set) var dividers: [Divider] = []
    private(set) var handles: [Handle] = []
    /// Every side that was given a width, with the width this window shows of it: the same, or less where the sides
    /// give way.
    private(set) var wishes: [LayoutResize.Change] = []
    /// The bar's items that sit in a rail (L5): a block of a column, `LayoutPiece.railMost` wide at most. What opens
    /// from one opens beside it.
    private(set) var railed: Set<LayoutElement> = []
    /// The mods floating over nodes that show (L10), each with its node's room, parents before children.
    private(set) var floats: [Floats] = []
    /// The plain strips of tabs over stacks that say `header` (K6), parents before children.
    private(set) var strips: [Strip] = []
    /// Where a press and a drag move the window (P8.11): each node that says `window_drag`, in its room, and the
    /// system strip a layout that says `"titlebar": "system"` is drawn under.
    private(set) var windowDrags: [CGRect] = []
    /// How the open tab's sides are framed where it shows (L8): the `pane` of the tab's block on screen, which may be
    /// one of several (P8.11).
    private(set) var canvasPane: LayoutPaneFrame?
    /// The open tab's blocks on screen after the first (P8.11, decided 2026-11-24: herdr's layouts may say it several
    /// times): the tab shows in the first, these stay empty.
    private(set) var spareCanvases: [CGRect] = []

    /// Whether a press at `point` moves the window: in a place that drags it, and on none of Coral's own pieces
    /// (the open tab, a tab's block, a stack's strip) nor a floating mod, which take their own presses.
    func dragsWindow(at point: CGPoint) -> Bool {
        guard windowDrags.contains(where: { $0.contains(point) }) else { return false }
        // A floating mod's room too: what floats over a drag place is the mod's, not the window's.
        let coral = frames.values.filter { $0.width > 0 && $0.height > 0 } + holders.map(\.frame) + strips.map(\.frame) + floats.map(\.room)
        return !coral.contains { $0.contains(point) }
    }

    /// The window buttons' room in the top-left corner for a tree whose root says `titlebar`; nil in full screen,
    /// where there are none, and over a system strip, which holds them over nothing of the layout's.
    static func buttonsRoom(_ titlebar: LayoutTitlebar?, _ measures: Measures) -> CGRect? {
        guard measures.windowButtons else { return nil }
        guard let titlebar else { return CGRect(x: 0, y: 0, width: measures.buttons, height: measures.bar) }
        return titlebar.kind == .layout ? titlebar.buttonsRoom : nil
    }

    /// A stack's strip of tabs: one tab a child, by its `title`, the one that shows marked. A press turns the stack
    /// (`layout.select`), the same as a view's button may.
    struct Strip: Equatable {
        struct Tab: Equatable {
            var id: String
            var title: String
        }

        var path: [Int]
        var stack: String
        var frame: CGRect
        var tabs: [Tab]
        var active: String
    }

    /// The mods floating over one node, and the room they float in: the node's own box, never past the room of the
    /// node it is in.
    struct Floats: Equatable {
        var path: [Int]
        var room: CGRect
        var floating: [LayoutFloat]
    }

    /// What one node paints, and where.
    struct Paint: Equatable {
        /// Which child of which, from the root.
        var path: [Int]
        /// The node's own box: its whole cell for a row, a column, a stack and a block that says its own padding;
        /// the card inside Coral's air for any other block. Never past the room of the node it is in: a child that
        /// asks for more than its parent has paints no further than the parent reaches.
        var rect: CGRect
        var paint: LayoutPaint
        /// The corners it is drawn with, held to what the box can round.
        var radius: CGFloat
    }

    subscript(_ element: LayoutElement) -> CGRect? { frames[element] }

    /// `sidesAtLeast`: every side that was given a width at its least, whatever the window has room for (what the
    /// room rules also judge a layout by).
    init(_ root: LayoutNode, size: CGSize, measures: Measures, sidesAtLeast: Bool = false) {
        func solve(give: CGFloat) -> Solver { Solver.solved(root, in: size, measures: measures, give: give) }
        var solver = solve(give: sidesAtLeast ? 0 : 1)
        // A side that was given a width gives way when the window is too narrow for it and for what must be read:
        // the widest the sides can be, all by one measure, found in a few solves. Most trees are solved once.
        if !sidesAtLeast, Solver.hasWish(root, measures), !Solver.fits(solver, root, in: size) {
            solver = solve(give: 0)
            // Too narrow even with every side at its least: left so, and the room rules say what lacks room.
            if Solver.fits(solver, root, in: size) {
                var low: CGFloat = 0, high: CGFloat = 1
                for _ in 0..<8 {
                    let middle = (low + high) / 2, tried = solve(give: middle)
                    if Solver.fits(tried, root, in: size) {
                        low = middle
                        solver = tried
                    } else {
                        high = middle
                    }
                }
            }
        }
        frames = solver.frames
        blocks = solver.blocks
        holders = solver.holders
        paints = solver.paints
        dividers = solver.dividers
        handles = solver.handles
        wishes = solver.wishes
        railed = solver.railed
        strips = solver.strips
        windowDrags = solver.windowDrags
        canvasPane = solver.canvasPane
        spareCanvases = solver.spareCanvases
        // A mod floats over its node, but never over Coral's own bar, sidebar or strips (docs/36 §11): a float on the
        // root, as the gallery's are, floats over what is left of the window beside them.
        // A stack's strip of tabs is Coral's to draw too (K6): nothing floats over it.
        let coral = ([LayoutElement.topBar, .tabBar, .sidebar, .statusBar].compactMap { solver.frames[$0] } + solver.strips.map(\.frame))
            .filter { !$0.isEmpty }
        floats = solver.floats.compactMap { group in
            var group = group
            group.room = Self.room(group.room, clearOf: coral)
            return group.room.isEmpty ? nil : group
        }
    }

    /// The largest part of `room` that none of `pieces` is in: for each piece that reaches into it, the side of the
    /// piece with the most room is kept.
    static func room(_ room: CGRect, clearOf pieces: [CGRect]) -> CGRect {
        var room = room
        for piece in pieces where room.intersects(piece) {
            let sides = [
                CGRect(x: room.minX, y: room.minY, width: piece.minX - room.minX, height: room.height),
                CGRect(x: piece.maxX, y: room.minY, width: room.maxX - piece.maxX, height: room.height),
                CGRect(x: room.minX, y: room.minY, width: room.width, height: piece.minY - room.minY),
                CGRect(x: room.minX, y: piece.maxY, width: room.width, height: room.maxY - piece.maxY),
            ].filter { $0.width > 0 && $0.height > 0 }
            room = sides.max { $0.width * $0.height < $1.width * $1.height } ?? .zero
        }
        return room
    }

    /// Whether any side of the tree was given a width it could give some of in a narrow window.
    static func hasWish(_ root: LayoutNode, measures: Measures) -> Bool { Solver.hasWish(root, measures) }

    /// Whether a window of `size` shows every side as wide as it was given: none has to give way.
    static func showsWhole(_ root: LayoutNode, in size: CGSize, measures: Measures) -> Bool {
        guard Solver.hasWish(root, measures) else { return true }
        return Solver.fits(Solver.solved(root, in: size, measures: measures, give: 1), root, in: size)
    }

    /// Each child's length along a row or a column with `free` points to share: points as asked, the rest by weight,
    /// every one held to its `min` and `max`.
    static func lengths(_ asks: [(room: LayoutSize, min: Double?, max: Double?)], in free: CGFloat) -> [CGFloat] {
        Solver.lengths(asks, in: free)
    }

    /// What the canvas and the inspector cover together: the composer may spread over both.
    var canvasAndInspector: CGRect? {
        guard let canvas = frames[.canvas] else { return nil }
        // Only when they are side by side: an inspector elsewhere in a tree is not the canvas's.
        guard let inspector = frames[.inspector], inspector.minY == canvas.minY, inspector.height == canvas.height else { return canvas }
        // And only with nothing between them: a rail of the bar's items or a view's block there (L5) is not the
        // composer's to spread over.
        let both = canvas.union(inspector)
        let others = frames.filter { $0.key != .canvas && $0.key != .inspector }.map(\.value) + blocks.map(\.frame) + holders.map(\.frame)
        let between = others.contains { other in
            let shared = other.intersection(both)
            return !shared.isNull && shared.width > 0.5 && shared.height > 0.5
        }
        return between ? canvas : both
    }
}

/// Which of the window's edges a node's own edge lies on.
private struct Touching {
    var top: Bool
    var leading: Bool
    var bottom: Bool
    var trailing: Bool

    static let none = Touching(top: false, leading: false, bottom: false, trailing: false)
}

private enum Side {
    case top, leading, bottom, trailing
}

private struct Solver {
    let measures: LayoutFrames.Measures
    /// How much of a side's wish above its least it gets: 1 in a window with room, less in a narrow one.
    var give: CGFloat = 1
    var frames: [LayoutElement: CGRect] = [:]
    var blocks: [LayoutFrames.Block] = []
    var holders: [LayoutFrames.Holder] = []
    var paints: [LayoutFrames.Paint] = []
    var dividers: [LayoutFrames.Divider] = []
    var handles: [LayoutFrames.Handle] = []
    var wishes: [LayoutResize.Change] = []
    var railed: Set<LayoutElement> = []
    var floats: [LayoutFrames.Floats] = []
    var strips: [LayoutFrames.Strip] = []
    var windowDrags: [CGRect] = []
    var canvasPane: LayoutPaneFrame?
    var spareCanvases: [CGRect] = []
    /// The root's `titlebar`: where the window buttons sit, and whether the tree is drawn under a system strip.
    var titlebar: LayoutTitlebar?
    /// The room of the node each of `blocks` is in: where it may move to clear the window buttons.
    var blockRooms: [CGRect] = []

    /// The tree placed in a window of `size`, with the sides given `give` of what they wish for above their least.
    static func solved(_ root: LayoutNode, in size: CGSize, measures: LayoutFrames.Measures, give: CGFloat) -> Solver {
        var solver = Solver(measures: measures, give: give)
        solver.titlebar = root.titlebar
        let window = CGRect(origin: .zero, size: size)
        // Under a system strip (herdr's default title bar) the tree has what is left; the strip moves the window.
        let room = root.titlebar?.tree(in: window) ?? window
        if let strip = root.titlebar?.strip(width: size.width) { solver.windowDrags.append(strip) }
        solver.place(root, in: room, touching: Touching(top: true, leading: true, bottom: true, trailing: true), path: [], clip: room)
        // A layout that draws its own top put what it wanted under the buttons, with room left for them: it stays.
        // Coral's own pieces it holds step clear of them, as Coral's cards do.
        if root.titlebar?.kind == .layout { solver.clearPiecesOfButtons() } else { solver.clearViewsOfButtons() }
        return solver
    }

    /// Along which way a container lays its children.
    enum Axis {
        case across, down
    }

    // MARK: What a node asks for

    /// A node's room along its parent: the file's, else what the piece always had, else an even share.
    func room(_ node: LayoutNode, _ axis: Axis) -> LayoutSize {
        // What the node's own padding and border take along the way: a piece that keeps its own size keeps it
        // inside them.
        let own = Self.own(node, axis)
        if case .block(let element) = node.kind {
            // The sidebar and the inspector are as wide as the window has them, and a strip with nothing in it takes
            // no room, whatever the file gives them.
            // A closed inspector and an empty strip take none along either way: in a column or a row.
            switch (element, axis) {
            case (.inspector, _) where measures.inspector == 0: return .px(0)
            case (.tabBar, _) where measures.tabBar == 0: return .px(0)
            case (.statusBar, _) where measures.statusBar == 0: return .px(0)
            case (.inspector, .across): return .px(sideWidth(node, own: measures.inspector) + own)
            case (.sidebar, .across): return .px(sideWidth(node, own: measures.sidebar, held: measures.sidebarWide) + own)
            default: break
            }
            if let size = node.size { return size }
            switch (element, axis) {
            case (.topBar, .down): return .px(measures.bar + own)
            case (.tabBar, .down): return .px(measures.tabBar + own)
            case (.statusBar, .down): return .px(measures.statusBar + own)
            default:
                // One of the bar's items as a block of its own (L5): the room its own drawing takes.
                guard let room = LayoutPiece.room(element, across: axis == .across) else { return .weight(1) }
                if case .px(let points) = room { return .px(points + Double(own)) }
                return room
            }
        }
        // A column of the sidebar and views' blocks, given no size, is as wide as the sidebar (L3): a block under or
        // over it shares its column, as the block under herdr's own side column does. With anything else of Coral's
        // in it (the bar over the sidebar) the column shares the row as it did.
        // Hidden blocks count: the column is as wide whether a command has one of them shown or not.
        // Given points (a file, or its line dragged: L4) it is that wide while the sidebar is wide, and the rail's
        // width again whenever the sidebar is folded: the fold is the person's, whatever a size says.
        if axis == .across, let sidebar = Self.sidebarOfColumn(node) {
            let around = own + Self.own(sidebar, axis)
            guard case .px(let points)? = node.size else {
                return node.size ?? .px(measures.sidebar + around)
            }
            if !measures.sidebarWide { return .px(measures.sidebar + around) }
            // The column's points give way in a narrow window as the sidebar's own do.
            return .px(Double(given(CGFloat(points), over: LayoutFrames.sideWidths.lowerBound + around)))
        }
        return node.size ?? .weight(1)
    }

    /// The sidebar's or the inspector's width: the points its own block says (a file, or its line dragged: L4), held
    /// to what it is read at; Coral's own (`own`) when it says none. `held` false: the sidebar is folded to its rail.
    func sideWidth(_ node: LayoutNode, own: CGFloat, held: Bool = true) -> CGFloat {
        guard held, case .px(let points)? = node.size else { return own }
        return given(LayoutFrames.sideWidth(CGFloat(points)), over: LayoutFrames.sideWidths.lowerBound)
    }

    /// A side's wish as the window lets it be: all of it, or its least and a share of the rest, in whole points.
    func given(_ wish: CGFloat, over least: CGFloat) -> CGFloat {
        give >= 1 || wish <= least ? wish : least + ((wish - least) * max(give, 0)).rounded(.down)
    }

    /// Whether any side of the tree has a width it could give some of: a sidebar that is wide, an open inspector or
    /// the sidebar's own column, with points above the least.
    static func hasWish(_ root: LayoutNode, _ measures: LayoutFrames.Measures) -> Bool {
        // A width is a wish only across the window: for a row's own child.
        func wishes(_ node: LayoutNode, inRow: Bool) -> Bool {
            if inRow, !node.hidden, case .px(let points)? = node.size, CGFloat(points) > LayoutFrames.sideWidths.lowerBound {
                switch node.kind {
                case .block(.sidebar): if measures.sidebarWide { return true }
                case .block(.inspector): if measures.inspector > 0 { return true }
                default: if measures.sidebarWide, sidebarOfColumn(node) != nil { return true }
                }
            }
            let row = if case .row = node.kind { true } else { false }
            return node.children.contains { wishes($0, inRow: row) }
        }
        return wishes(root, inRow: false)
    }

    /// Whether the window can show this solve: every rule the room rules judge a solve by (`LayoutJudge`), not a part of
    /// them. A side that takes a width moves what shares its row, across and (where a card crosses the window buttons'
    /// corner and slides under their row) down the window too: at a width the rules don't solve, a wish that would put
    /// anything off the window, under the window buttons, over another piece or under its least is not given
    /// (found by L5's security review: two sides that give way by one measure moved needs you 180 points in 10).
    static func fits(_ solver: Solver, _ root: LayoutNode, in size: CGSize) -> Bool {
        LayoutJudge.problem(frames: solver.frames, blocks: solver.blocks, holders: solver.holders, floats: solver.floats.map(\.room),
                            canvasPane: solver.canvasPane, root: root,
                            window: size, measures: solver.measures) == nil
    }

    /// The sidebar's block when `node` is a column of the sidebar and views' blocks and nothing else of Coral's, with
    /// the sidebar showing: the column that is as wide as the sidebar.
    static func sidebarOfColumn(_ node: LayoutNode) -> LayoutNode? {
        guard case .column(let children) = node.kind else { return nil }
        let others = children.filter { $0.kind != .block(.sidebar) }
        let allViews = others.allSatisfy { if case .block(.yours) = $0.kind { true } else { false } }
        guard !others.isEmpty, allViews else { return nil }
        return children.first { !$0.hidden && $0.kind == .block(.sidebar) }
    }

    /// Whether a line beside the node may move it along `axis` (L4). Not a piece whose length there is Coral's: the
    /// bar and the strips down the window, and the sidebar (or its column) across it while it is folded to its rail.
    func drags(_ node: LayoutNode, _ axis: Axis) -> Bool {
        switch node.kind {
        case .block(.topBar), .block(.tabBar), .block(.statusBar): return axis == .across
        case .block(.sidebar): return axis == .down || measures.sidebarWide
        default: return axis == .down || measures.sidebarWide || Self.sidebarOfColumn(node) == nil
        }
    }

    /// Whether the node is the sidebar or the inspector across the window, or the sidebar's own column: what a drag
    /// holds to `LayoutFrames.sideWidths`.
    func isSide(_ node: LayoutNode, _ axis: Axis) -> Bool {
        guard axis == .across else { return false }
        return node.kind == .block(.sidebar) || node.kind == .block(.inspector) || Self.sidebarOfColumn(node) != nil
    }

    /// What a node's padding and border take of its room along `axis`, both sides together.
    static func own(_ node: LayoutNode, _ axis: Axis) -> CGFloat {
        let padding = node.padding.map { axis == .across ? $0.horizontal : $0.vertical } ?? 0
        return 2 * CGFloat(padding + (node.paint.border?.width ?? 0))
    }

    /// The room inside a node's padding and border.
    static func inside(_ rect: CGRect, of node: LayoutNode) -> CGRect {
        let border = CGFloat(node.paint.border?.width ?? 0)
        let across = CGFloat(node.padding?.horizontal ?? 0) + border, down = CGFloat(node.padding?.vertical ?? 0) + border
        return CGRect(x: rect.minX + across, y: rect.minY + down, width: max(rect.width - 2 * across, 0),
                      height: max(rect.height - 2 * down, 0))
    }

    /// Takes no room and no gap: hidden, sized to nothing, or holding nothing that shows.
    func isGone(_ node: LayoutNode, _ axis: Axis) -> Bool {
        if node.hidden { return true }
        if case .px(let points) = room(node, axis), points <= 0 { return true }
        switch node.kind {
        case .block: return false
        case .row(let children): return children.allSatisfy { isGone($0, .across) }
        case .column(let children): return children.allSatisfy { isGone($0, .down) }
        case .stack: return face(of: node).map { isGone($0, axis) } ?? true
        }
    }

    /// A stack's child that shows.
    func face(of node: LayoutNode) -> LayoutNode? {
        guard case .stack(let children) = node.kind else { return nil }
        return children.first { $0.id != nil && $0.id == node.active } ?? children.first
    }

    /// Whether everything on that side of the node is the bar, which keeps no gap. `toEdge`: whether it keeps none of
    /// Coral's air to the window's edge there, which is also so for a node that says its own `padding` (L6).
    func isBare(_ node: LayoutNode, _ side: Side, toEdge: Bool = false) -> Bool {
        if toEdge, node.padding != nil { return true }
        switch node.kind {
        case .block(let element): return element == .topBar
        case .stack: return face(of: node).map { isBare($0, side, toEdge: toEdge) } ?? true
        case .row(let children):
            let shown = children.filter { !isGone($0, .across) }
            switch side {
            case .leading: return shown.first.map { isBare($0, side, toEdge: toEdge) } ?? true
            case .trailing: return shown.last.map { isBare($0, side, toEdge: toEdge) } ?? true
            case .top, .bottom: return shown.allSatisfy { isBare($0, side, toEdge: toEdge) }
            }
        case .column(let children):
            let shown = children.filter { !isGone($0, .down) }
            switch side {
            case .top: return shown.first.map { isBare($0, side, toEdge: toEdge) } ?? true
            case .bottom: return shown.last.map { isBare($0, side, toEdge: toEdge) } ?? true
            case .leading, .trailing: return shown.allSatisfy { isBare($0, side, toEdge: toEdge) }
            }
        }
    }

    // MARK: Placing

    /// `clip`: the room of the node this one is in, which its paint stays inside.
    mutating func place(_ node: LayoutNode, in rect: CGRect, touching: Touching, path: [Int], clip: CGRect) {
        guard !node.hidden else { return }
        let inner = Self.inside(rect, of: node)
        let within = inner.intersection(clip)
        if node.dragsWindow {
            let held = rect.intersection(clip)
            if !held.isNull, held.width > 0, held.height > 0 { windowDrags.append(held) }
        }
        // A node that says its own padding keeps exactly that: nothing under it lies on the window's edge.
        let edges = node.padding == nil ? touching : .none
        switch node.kind {
        case .block(let element):
            // Its box: the whole cell when it says its own padding, and for the bar; the card inside Coral's air
            // for any other.
            // One of the bar's items (L5) sits in the window buttons' row as the bar does, never under it: in the
            // corner itself it is refused (`LayoutRoom`), so the file leaves the corner to something else.
            let box = node.padding != nil || element == .topBar ? rect : inset(rect, touching, underButtons: !LayoutPiece.all.contains(element))
            // A view of the person's that a padding leaves under the window buttons is moved clear of them once the
            // whole tree is placed (`clearViewsOfButtons`), where it can see what else is beside it.
            let frame = Self.inside(box, of: node)
            // A view's block that says no radius keeps the corners Coral's own cards have.
            let corner = held(node.paint.radius.map { CGFloat($0) } ?? (element.view == nil ? 0 : measures.corner), in: box)
            paint(node, in: box, radius: corner, path: path, clip: clip)
            float(node, in: box, path: path, clip: clip)
            if let view = element.view {
                blocks.append(.init(path: path, key: LayoutFrames.Block.key(id: node.id, path: path), view: view, frame: frame,
                                    radius: max(corner - max(frame.minX - box.minX, frame.minY - box.minY), 0)))
                blockRooms.append(clip)
            } else if element.holdsTab {
                holders.append(.init(path: path, key: LayoutFrames.Block.key(id: node.id, path: path), element: element, frame: frame))
            } else if element == .canvas, frames[.canvas] != nil {
                // The open tab is drawn once: a second block of it on screen at the same time stays empty.
                spareCanvases.append(frame)
            } else {
                frames[element] = frame
                if element == .canvas { canvasPane = node.pane }
            }
        case .stack(let children):
            guard let face = face(of: node), let index = children.firstIndex(of: face) else { return }
            paint(node, in: rect, radius: held(CGFloat(node.paint.radius ?? 0), in: rect), path: path, clip: clip)
            float(node, in: rect, path: path, clip: clip)
            if let height = node.tabs, let stack = node.id {
                // The strip sits where the face's card would start, as tall as it says; the face takes the rest under
                // it, with no gap: the tabs are the face's top edge.
                let card = node.padding != nil ? inner : inset(inner, edges)
                let strip = CGRect(x: card.minX, y: card.minY, width: card.width, height: min(CGFloat(height), card.height))
                let shown = strip.intersection(clip)
                if !shown.isNull, shown.width >= 1, shown.height >= 1 {
                    strips.append(.init(path: path, stack: stack, frame: shown,
                                        // A hidden child has no tab: a press on it would show nothing.
                                        tabs: children.enumerated().compactMap { place, child in
                                            child.hidden ? nil : child.id.map { .init(id: $0, title: child.title ?? String(place + 1)) }
                                        },
                                        active: face.id ?? ""))
                }
                var below = edges
                below.top = false
                let rest = CGRect(x: inner.minX, y: strip.maxY, width: inner.width, height: max(inner.maxY - strip.maxY, 0))
                place(face, in: rest, touching: below, path: path + [index], clip: within)
            } else {
                place(face, in: inner, touching: edges, path: path + [index], clip: within)
            }
        case .row(let children):
            paint(node, in: rect, radius: held(CGFloat(node.paint.radius ?? 0), in: rect), path: path, clip: clip)
            float(node, in: rect, path: path, clip: clip)
            share(node, children, .across, in: inner, touching: edges, path: path, clip: within)
        case .column(let children):
            paint(node, in: rect, radius: held(CGFloat(node.paint.radius ?? 0), in: rect), path: path, clip: clip)
            float(node, in: rect, path: path, clip: clip)
            share(node, children, .down, in: inner, touching: edges, path: path, clip: within)
        }
    }

    /// Notes the width this window shows of a side that was given one, as its node would say it.
    private mutating func noteWish(_ node: LayoutNode, path: [Int]) {
        guard case .px(let points)? = node.size else { return }
        switch node.kind {
        case .block(.sidebar) where measures.sidebarWide:
            wishes.append(.init(path: path, size: .px(Double(sideWidth(node, own: measures.sidebar)))))
        case .block(.inspector) where measures.inspector > 0:
            wishes.append(.init(path: path, size: .px(Double(sideWidth(node, own: measures.inspector)))))
        case .column where measures.sidebarWide:
            guard let sidebar = Self.sidebarOfColumn(node) else { return }
            let around = Self.own(node, .across) + Self.own(sidebar, .across)
            wishes.append(.init(path: path, size: .px(Double(given(CGFloat(points), over: LayoutFrames.sideWidths.lowerBound + around)))))
        default: break
        }
    }

    /// A corner as round as the box can be: half its shorter side at most.
    private func held(_ radius: CGFloat, in box: CGRect) -> CGFloat {
        max(min(radius, box.width / 2, box.height / 2), 0)
    }

    /// Notes what a node paints, when it paints anything and has room to. A box that reaches past the room of the
    /// node it is in (a child that asks for more than there is) is cut to that room, square where it is cut: its
    /// paint and its line are never behind a piece of another part of the window.
    private mutating func paint(_ node: LayoutNode, in box: CGRect, radius: CGFloat, path: [Int], clip: CGRect) {
        guard !node.paint.isEmpty else { return }
        let shown = box.intersection(clip)
        guard !shown.isNull, shown.width > 0, shown.height > 0 else { return }
        paints.append(.init(path: path, rect: shown, paint: node.paint, radius: shown == box ? radius : 0))
    }

    /// Notes the mods floating over a node that shows, when any of them shows and the node has room.
    private mutating func float(_ node: LayoutNode, in box: CGRect, path: [Int], clip: CGRect) {
        let shown = node.floating.filter { !$0.hidden }
        guard !shown.isEmpty else { return }
        var room = box.intersection(clip)
        guard !room.isNull, room.width > 0, room.height > 0 else { return }
        // A mod floats clear of the window buttons, as a view's block draws (a padded root's top-leading float).
        if let buttons = buttonsRoom { room = LayoutFrames.room(room, clearOf: [buttons]) }
        guard room.width > 0, room.height > 0 else { return }
        floats.append(.init(path: path, room: room, floating: shown))
    }

    /// Whether a cell along the window's top that starts at `x` has the window buttons over it: the one in the
    /// corner, and any that starts before their room ends (a narrow block or the sidebar's rail may be all that is
    /// before it).
    private func underButtons(_ touching: Touching, x: CGFloat) -> Bool {
        guard let room = buttonsRoom else { return false }
        return touching.leading || x < room.maxX
    }

    /// The window buttons' room in the top-left corner; nil in full screen, where there are none.
    var buttonsRoom: CGRect? { LayoutFrames.buttonsRoom(titlebar, measures) }

    /// How far down a card in the corner starts to clear the window buttons.
    private var buttonsBottom: CGFloat { buttonsRoom?.maxY ?? measures.bar }

    /// Moves what each view of the person's draws clear of the window buttons, where a padding left it under them
    /// (G2: the Agent board's root said `"padding": 8` and its title was drawn under them). Kept its size, it moves
    /// beside them when the room of the node it is in has room there and nothing else is there, else under their row
    /// the same way. Neither: it is cut to the larger of the two parts clear of them, when that keeps at least
    /// `LayoutPiece.least` of it (or all of a smaller side), never to a sliver; else it stays where it was, under them,
    /// as every view did before G2, so a layout that loaded then still does. What the block paints and floats moves
    /// with it; a cut leaves them where they were.
    mutating func clearViewsOfButtons() {
        guard let buttons = buttonsRoom else { return }
        func covers(_ one: CGRect, _ other: CGRect) -> Bool {
            let shared = one.intersection(other)
            return !shared.isNull && shared.width > 0.5 && shared.height > 0.5
        }
        for index in blocks.indices {
            let frame = blocks[index].frame
            guard covers(frame, buttons) else { continue }
            let others = frames.values.filter { $0.width > 0 && $0.height > 0 } + holders.map(\.frame)
                + blocks.indices.filter { $0 != index }.map { blocks[$0].frame } + strips.map(\.frame)
            let room = blockRooms[index].insetBy(dx: -0.5, dy: -0.5)
            let beside = frame.offsetBy(dx: buttons.maxX - frame.minX, dy: 0)
            let below = frame.offsetBy(dx: 0, dy: buttons.maxY - frame.minY)
            if let moved = [beside, below].first(where: { place in room.contains(place) && !others.contains { covers(place, $0) } }) {
                let path = blocks[index].path
                let (dx, dy) = (moved.minX - frame.minX, moved.minY - frame.minY)
                blocks[index].frame = moved
                for paint in paints.indices where paints[paint].path == path { paints[paint].rect = paints[paint].rect.offsetBy(dx: dx, dy: dy) }
                for group in floats.indices where floats[group].path == path {
                    floats[group].room = floats[group].room.offsetBy(dx: dx, dy: dy)
                }
                continue
            }
            let least = CGSize(width: min(frame.width, LayoutPiece.least.width), height: min(frame.height, LayoutPiece.least.height))
            let parts = [CGRect(x: buttons.maxX, y: frame.minY, width: frame.maxX - buttons.maxX, height: frame.height),
                         CGRect(x: frame.minX, y: buttons.maxY, width: frame.width, height: frame.maxY - buttons.maxY)]
                .filter { $0.width >= least.width - 0.01 && $0.height >= least.height - 0.01 }
            guard let kept = parts.max(by: { $0.width * $0.height < $1.width * $1.height }) else { continue }
            let cut = max(kept.minX - frame.minX, kept.minY - frame.minY)
            blocks[index].frame = kept
            blocks[index].radius = max(blocks[index].radius - cut, 0)
        }
    }

    /// Under a top the layout draws itself (P8.11): each of the bar's items that lies under the window buttons is cut
    /// to what is beside them, when that keeps it at least `LayoutPiece.least`; else it stays, for the room rules to
    /// refuse. herdr's own bars leave the buttons their room this way; Coral's strip, added over the open tab, does too.
    mutating func clearPiecesOfButtons() {
        guard let buttons = buttonsRoom else { return }
        for (element, frame) in frames where LayoutPiece.all.contains(element) {
            let under = frame.intersection(buttons)
            guard !under.isNull, under.width > 0.5, under.height > 0.5 else { continue }
            let beside = CGRect(x: buttons.maxX, y: frame.minY, width: frame.maxX - buttons.maxX, height: frame.height)
            if beside.width >= LayoutPiece.least.width - 0.01 { frames[element] = beside }
        }
    }

    /// A card or a strip inside its cell: `gap` from each edge of the window it lies on, and the window buttons'
    /// room under them.
    private func inset(_ rect: CGRect, _ touching: Touching, underButtons goesUnder: Bool = true) -> CGRect {
        let top = !touching.top ? 0 : goesUnder && underButtons(touching, x: rect.minX) ? buttonsBottom : measures.gap
        let leading = touching.leading ? measures.gap : 0
        let trailing = touching.trailing ? measures.gap : 0
        let bottom = touching.bottom ? measures.gap : 0
        return CGRect(x: rect.minX + leading, y: rect.minY + top, width: max(rect.width - leading - trailing, 0),
                      height: max(rect.height - top - bottom, 0))
    }

    /// Lays a row's or a column's children out along it, with the line it draws between them and the ones that drag.
    private mutating func share(_ node: LayoutNode, _ children: [LayoutNode], _ axis: Axis, in rect: CGRect, touching: Touching,
                                path: [Int], clip: CGRect) {
        let gap = node.gap
        // The line between children takes its width of the room between them, with the gap (herdr's separator).
        let line = max(CGFloat(node.divider?.width ?? 0), 0)
        let (lead, trail): (Side, Side) = axis == .across ? (.leading, .trailing) : (.top, .bottom)
        let shown = children.indices.filter { !isGone(children[$0], axis) }
        let length = axis == .across ? rect.width : rect.height
        // The gap before each shown child: none before the first. What the row or the column says (L6), else
        // Coral's own, which is none beside the bar.
        var gapBefore: [Int: CGFloat] = [:]
        for (before, after) in zip(shown, shown.dropFirst()) {
            gapBefore[after] = gap.map { CGFloat($0) }
                ?? (isBare(children[before], trail) || isBare(children[after], lead) ? 0 : measures.gap)
        }
        // What the first and the last keep to the window's edge, inside their own cell.
        func edge(_ index: Int) -> CGFloat {
            var extra: CGFloat = 0
            let atStart = axis == .across ? touching.leading : touching.top
            let atEnd = axis == .across ? touching.trailing : touching.bottom
            if index == shown.first, atStart, !isBare(children[index], lead, toEdge: true) {
                extra += startInset(children[index], axis, touching, x: rect.minX)
            }
            if index == shown.last, atEnd, !isBare(children[index], trail, toEdge: true) { extra += measures.gap }
            return extra
        }
        let free = length - gapBefore.values.reduce(0, +) - line * CGFloat(max(shown.count - 1, 0)) - shown.map(edge).reduce(0, +)
        let lengths = Self.lengths(shown.map { (room(children[$0], axis), children[$0].min, children[$0].max) }, in: free)
        var cursor = axis == .across ? rect.minX : rect.minY
        // Where a child with no room would open: the far edge of what came before it.
        var opening = cursor + (shown.first.map { edge($0) } ?? 0)
        for index in children.indices {
            let child = children[index]
            let first = index == shown.first, last = index == shown.last
            let inner = Touching(top: axis == .across ? touching.top : touching.top && first,
                                 leading: axis == .across ? touching.leading && first : touching.leading,
                                 bottom: axis == .across ? touching.bottom : touching.bottom && last,
                                 trailing: axis == .across ? touching.trailing && last : touching.trailing)
            guard let place = shown.firstIndex(of: index) else {
                // No room: an empty frame where it would open, as tall (or wide) as its neighbors.
                guard !child.hidden, case .block(let element) = child.kind, element.view == nil else { continue }
                // A tab's block with no room is noted with none, so the room rules say it gets none.
                if element.holdsTab {
                    holders.append(.init(path: path + [index], key: LayoutFrames.Block.key(id: child.id, path: path + [index]),
                                         element: element, frame: .zero))
                    continue
                }
                let across = Touching(top: touching.top, leading: false, bottom: touching.bottom, trailing: false)
                let down = Touching(top: false, leading: touching.leading, bottom: false, trailing: touching.trailing)
                frames[element] = axis == .across
                    ? inset(CGRect(x: opening, y: rect.minY, width: 0, height: rect.height), across)
                    : inset(CGRect(x: rect.minX, y: opening, width: rect.width, height: 0), down)
                continue
            }
            if place > 0 {
                let between = gapBefore[index] ?? 0
                separate(node, before: shown[place - 1], after: index, axis, at: cursor, room: between + line, in: rect,
                         lengths: (lengths[place - 1], lengths[place]), path: path, clip: clip)
                cursor += between + line
            }
            let cell = lengths[place] + edge(index)
            // A width is a wish only across the window: in a row.
            if axis == .across { noteWish(child, path: path + [index]) }
            let frame = axis == .across
                ? CGRect(x: cursor, y: rect.minY, width: cell, height: rect.height)
                : CGRect(x: rect.minX, y: cursor, width: rect.width, height: cell)
            self.place(child, in: frame, touching: inner, path: path + [index], clip: clip)
            if axis == .down, case .block(let element) = child.kind, element.view == nil, !element.holdsTab,
               frame.width <= LayoutPiece.railMost {
                railed.insert(element)
            }
            cursor += cell
            opening = cursor - (last && (axis == .across ? touching.trailing : touching.bottom) && !isBare(child, trail, toEdge: true) ? measures.gap : 0)
        }
    }

    /// The room between two children that show: the line the row or the column draws there, in its middle, and the
    /// line a person drags, as wide as the room and `LayoutFrames.grab` at least.
    private mutating func separate(_ node: LayoutNode, before: Int, after: Int, _ axis: Axis, at start: CGFloat, room: CGFloat,
                                   in rect: CGRect, lengths: (CGFloat, CGFloat), path: [Int], clip: CGRect) {
        func strip(_ from: CGFloat, _ width: CGFloat) -> CGRect {
            axis == .across ? CGRect(x: from, y: rect.minY, width: width, height: rect.height)
                : CGRect(x: rect.minX, y: from, width: rect.width, height: width)
        }
        if let divider = node.divider, divider.width > 0 {
            let width = CGFloat(divider.width)
            let drawn = strip(start + (room - width) / 2, width).intersection(clip)
            if !drawn.isNull, drawn.width > 0, drawn.height > 0 { dividers.append(.init(rect: drawn, line: divider)) }
        }
        let children = node.children
        guard node.resizable != false, drags(children[before], axis), drags(children[after], axis) else { return }
        let grab = max(room, LayoutFrames.grab)
        let held = strip(start + (room - grab) / 2, grab).intersection(clip)
        guard !held.isNull, held.width > 0, held.height > 0 else { return }
        handles.append(.init(path: path, before: before, after: after, across: axis == .across, rect: held,
                             lengthBefore: lengths.0, lengthAfter: lengths.1))
    }

    /// What the first child keeps to the window's leading or top edge: the gap, or under the window buttons their
    /// room when the piece in its top-left corner is a card.
    private func startInset(_ child: LayoutNode, _ axis: Axis, _ touching: Touching, x: CGFloat) -> CGFloat {
        axis == .down && underButtons(touching, x: x) && cornerIsCard(child) ? buttonsBottom : measures.gap
    }

    /// Whether the piece in the node's own top-left corner is a card or a strip, not the bar.
    private func cornerIsCard(_ node: LayoutNode) -> Bool {
        // A node that says its own padding asks for none of Coral's.
        if node.padding != nil { return false }
        switch node.kind {
        case .block(let element): return element != .topBar && !LayoutPiece.all.contains(element)
        case .stack: return face(of: node).map(cornerIsCard) ?? false
        case .row(let children): return children.first { !isGone($0, .across) }.map(cornerIsCard) ?? false
        case .column(let children): return children.first { !isGone($0, .down) }.map(cornerIsCard) ?? false
        }
    }

    /// Each child's length: points as asked, the rest shared by weight, every one held to its `min` and `max`. Shared
    /// the way a flex row is: when the shares that a `min` holds up outweigh the ones a `max` holds down, those are
    /// set first, else the others, and the rest is shared again. So no child ever gets less in a larger window, and
    /// what a `max` leaves over goes to the others.
    static func lengths(_ asks: [(room: LayoutSize, min: Double?, max: Double?)], in free: CGFloat) -> [CGFloat] {
        func held(_ value: CGFloat, _ ask: (room: LayoutSize, min: Double?, max: Double?)) -> CGFloat {
            var value = value
            if let max = ask.max { value = min(value, CGFloat(max)) }
            if let min = ask.min { value = max(value, CGFloat(min)) }
            return max(value, 0)
        }
        var lengths = [CGFloat?](repeating: nil, count: asks.count)
        for (index, ask) in asks.enumerated() {
            if case .px(let points) = ask.room { lengths[index] = held(CGFloat(points), ask) }
        }
        while true {
            let open = asks.indices.filter { lengths[$0] == nil }
            guard !open.isEmpty else { break }
            let left = max(free - lengths.compactMap { $0 }.reduce(0, +), 0)
            let weights = open.map { index -> CGFloat in
                if case .weight(let share) = asks[index].room { CGFloat(share) } else { 1 }
            }
            let total = weights.reduce(0, +)
            let shares = zip(open, weights).map { (index: $0, share: total > 0 ? left * $1 / total : 0) }
            let over = shares.map { held($0.share, asks[$0.index]) - $0.share }
            let sum = over.reduce(0, +)
            // Every share within its bounds: done.
            guard over.contains(where: { $0 != 0 }) else {
                for share in shares { lengths[share.index] = share.share }
                break
            }
            for (share, delta) in zip(shares, over) where sum > 0 ? delta > 0 : sum < 0 ? delta < 0 : delta != 0 {
                lengths[share.index] = share.share + delta
            }
        }
        return lengths.map { $0 ?? 0 }
    }
}

/// What dragging a line of the layout gives the nodes beside it (L4, `docs/36` §10.10), by herdr's own rule
/// (`drag_to` in its `window.rs`): the one before the line takes points when it has points, else the one after does,
/// else both take shares in the measure the line now cuts them. Two that both have points both take them. Neither gets under `LayoutFrames.dragLeast`, each
/// stays inside its own `min` and `max` (herdr holds the first one's only), and the sidebar and the inspector inside
/// `LayoutFrames.sideWidths`. Whether the window can show the result is the caller's to ask (`LayoutClicks.problem`).
enum LayoutResize {
    struct Change: Equatable {
        /// Which child of which, from the root.
        var path: [Int]
        var size: LayoutSize
    }

    /// The sizes a drag of `delta` points gives, from the lengths the two had as it began (`handle`). Nil when the
    /// line can't move: nothing there to drag, or too little room for both.
    static func sizes(_ root: LayoutNode, handle: LayoutFrames.Handle, by delta: CGFloat, measures: LayoutFrames.Measures) -> [Change]? {
        guard let container = root.node(at: handle.path), container.resizable != false else { return nil }
        let children = container.children
        guard children.indices.contains(handle.before), children.indices.contains(handle.after), handle.before != handle.after else { return nil }
        switch (container.kind, handle.across) {
        case (.row, true), (.column, false): break
        default: return nil
        }
        let solver = Solver(measures: measures)
        let axis: Solver.Axis = handle.across ? .across : .down
        let first = children[handle.before], second = children[handle.after]
        guard solver.drags(first, axis), solver.drags(second, axis), !first.hidden, !second.hidden else { return nil }
        let total = handle.lengthBefore + handle.lengthAfter, least = LayoutFrames.dragLeast
        guard delta.isFinite, total.isFinite, total > 2 * least else { return nil }
        // What each may be along the way: its own `min` and `max`, and for the sidebar and the inspector the widths
        // they are read at, around their node's own padding and border.
        func bounds(_ node: LayoutNode) -> ClosedRange<CGFloat> {
            var low = max(CGFloat(node.min ?? 0), least), high = CGFloat(node.max ?? .infinity)
            if solver.isSide(node, axis) {
                let own = Solver.own(node, axis) + (Solver.sidebarOfColumn(node).map { Solver.own($0, axis) } ?? 0)
                low = max(low, LayoutFrames.sideWidths.lowerBound + own)
                high = min(high, LayoutFrames.sideWidths.upperBound + own)
            }
            return low...max(low, high)
        }
        let one = bounds(first), other = bounds(second)
        var length = handle.lengthBefore + delta
        length = min(max(length, total - other.upperBound), total - other.lowerBound)
        length = min(max(length, one.lowerBound), one.upperBound)
        length = min(max(length, least), total - least)
        // A side's points are its own width, inside its node's padding and border (`Solver.room`).
        func points(_ length: CGFloat, of node: LayoutNode) -> LayoutSize {
            let inside = node.kind == .block(.sidebar) || node.kind == .block(.inspector) ? Solver.own(node, axis) : 0
            return .px(Double(max((length - inside).rounded(), 1)))
        }
        func isPoints(_ node: LayoutNode) -> Bool {
            if case .px = solver.room(node, axis) { true } else { false }
        }
        // Both have points: both take them, so the line is where the pointer is and nothing else in the row moves
        // (herdr gives the first one its points and lets a share elsewhere take up the rest, and the line stays).
        if isPoints(first), isPoints(second) {
            return [Change(path: handle.path + [handle.before], size: points(length, of: first)),
                    Change(path: handle.path + [handle.after], size: points(total - length, of: second))]
        }
        if isPoints(first) { return [Change(path: handle.path + [handle.before], size: points(length, of: first))] }
        if isPoints(second) { return [Change(path: handle.path + [handle.after], size: points(total - length, of: second))] }
        func weight(_ node: LayoutNode) -> Double {
            if case .weight(let share)? = node.size { share } else { 1 }
        }
        let sum = weight(first) + weight(second)
        let shares = [Change(path: handle.path + [handle.before], size: .weight(sum * Double(length / total))),
                      Change(path: handle.path + [handle.after], size: .weight(sum * Double((total - length) / total)))]
        // Both or neither: one share past what a file may say, taken alone, would put the line somewhere else.
        return shares.allSatisfy { $0.size.problem == nil } ? shares : nil
    }
}

/// Whether the window can show a layout's tree as it is solved (`docs/36` §10.1, §10.3). The check knows what every
/// layout must show is not hidden and in no stack; this knows it can be read and reached: on the window, under
/// nothing, with room. A tree may squeeze the bar to a sliver, push it off the window's edge with a neighbor that asks
/// for 5,000 points, or lay the canvas over the sidebar: each is hidden by another name.
@MainActor
enum LayoutRoom {
    /// The window's smallest size (`WorkspaceWindowController`), and a large one. A row shares its width so that
    /// nothing gets less in a wider window (`LayoutFrames.lengths`), and a column its height the same way; so each
    /// way is tried at its least and at a large one, in all four pairings: a tall narrow window is not a small one
    /// made larger.
    static let smallest = CGSize(width: 1000, height: 600)
    static let large = CGSize(width: 2560, height: 1440)
    static let sizes = [smallest, large, CGSize(width: smallest.width, height: large.height), CGSize(width: large.width, height: smallest.height)]

    /// What a person changes about the window that changes the room: the sidebar folded to its rail, the inspector
    /// closed (as it is whenever Overview shows), and full screen, where the window has no buttons. A piece that goes
    /// away gives its room to the others, and they move: a layout is held in every one of the eight.
    struct State: Equatable, CaseIterable {
        var sidebarWide = true
        var inspectorOpen = true
        var windowButtons = true

        static let allCases: [State] = [true, false].flatMap { wide in
            [true, false].flatMap { open in [true, false].map { State(sidebarWide: wide, inspectorOpen: open, windowButtons: $0) } }
        }

        /// As a refusal says it; nothing for the window as it opens.
        var words: String {
            let said = [sidebarWide ? nil : "the sidebar folded", inspectorOpen ? nil : "the inspector closed", windowButtons ? nil : "full screen"]
                .compactMap { $0 }
            return said.isEmpty ? "" : " with " + said.joined(separator: ", ")
        }
    }

    /// Why the layout is not shown, as one line for its `.error`; nil when the window can show it. Measured as the
    /// window opens first (the sidebar wide, the inspector open), at its smallest and at a large size, then in every
    /// other state and pairing of sizes.
    ///
    /// `least`: the smallest window measured from (P8.11: a layout's floor is found by measuring from larger ones);
    /// `said`: how a refusal names it.
    static func problem(_ layout: CoralLayout, least: CGSize = smallest, said: String? = nil) -> String? {
        let big = CGSize(width: max(large.width, least.width), height: max(large.height, least.height))
        let sizes = least == smallest ? sizes
            : [least, big, CGSize(width: least.width, height: big.height), CGSize(width: big.width, height: least.height)]
        for state in State.allCases {
            for size in sizes {
                if let problem = problem(layout, in: size, state, said: size == least ? said : nil) { return problem }
            }
        }
        // The open tab's block off screen (P8.11): picking a tab must be able to bring it back, and what that shows is
        // held to the same rules, so a pick never answers "Not changed".
        guard !layout.root.showsCanvas else { return nil }
        let back = "\(LayoutElement.canvas.words) can't be brought back on screen"
        guard let reveal = layout.root.canvasReveal else { return back + ": give each hidden node and stack face on the way to it an id" }
        var clicks = LayoutClicks()
        do {
            for change in reveal { try clicks.record(change, over: layout) }
        } catch {
            return back + ": " + error.words
        }
        return problem(clicks.applied(to: layout), least: least, said: said)
    }

    static func problem(_ layout: CoralLayout, in window: CGSize, _ state: State = State(), said: String? = nil) -> String? {
        func points(_ size: CGSize) -> String { "\(Int(size.width.rounded(.down))) × \(Int(size.height.rounded(.down)))" }
        let at = (said ?? (window == smallest ? "in the smallest window (\(points(window)))" : "in a window of \(points(window))")) + state.words
        let sidebarWidth = state.sidebarWide ? Sidebar.width : AgentRail.width
        let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height,
                                             tabBar: layout.tabbar.isEmpty ? 0 : TabStrip.height,
                                             statusBar: layout.statusbar.isEmpty ? 0 : LayoutStrip.height(layout.statusbar),
                                             sidebar: sidebarWidth, inspector: state.inspectorOpen ? WorkspaceView.inspectorWidth : 0,
                                             windowButtons: state.windowButtons, sidebarWide: state.sidebarWide)
        func judge(_ frames: LayoutFrames) -> String? {
            LayoutJudge.problem(frames: frames.frames, blocks: frames.blocks, holders: frames.holders, floats: frames.floats.map(\.room),
                                canvasPane: frames.canvasPane,
                                root: layout.root, window: window, measures: measures,
                                at: at, state: state.words)
        }
        if let problem = judge(LayoutFrames(layout.root, size: window, measures: measures)) { return problem }
        // And with every side that was given a width at its least: the sides take up a wider window's room before
        // anything else does, so this is the tree that "no piece gets less in a wider window" is true of. What holds
        // of it at the smallest size holds at every size between the ones solved here.
        guard LayoutFrames.hasWish(layout.root, measures: measures) else { return nil }
        return judge(LayoutFrames(layout.root, size: window, measures: measures, sidesAtLeast: true))
    }
}

/// One solve of a tree, judged: whether the window can show it soundly. Pure, and the one judge there is: the room
/// rules ask it of a layout at the sizes and in the states they solve (`LayoutRoom.problem`), and the solver asks it of
/// every window that has to decide how much of a side's wish to give (`Solver.fits`), so nothing a rule refuses at the
/// sizes it solves can come about at a size between them.
enum LayoutJudge {
    /// The least an open inspector is tall, and the sidebar and the canvas.
    static let inspectorLeast: CGFloat = 120
    static let cardLeast: CGFloat = 240

    /// Why the window can't show the solve, as one line; nil when it can. `at` and `state` are the refusal's own
    /// words for the window's size and state.
    static func problem(frames: [LayoutElement: CGRect], blocks: [LayoutFrames.Block], holders: [LayoutFrames.Holder] = [],
                        floats: [CGRect] = [], canvasPane: LayoutPaneFrame? = nil, root: LayoutNode, window: CGSize,
                        measures: LayoutFrames.Measures, at: String = "", state: String = "") -> String? {
        func points(_ size: CGSize) -> String { "\(Int(size.width.rounded(.down))) × \(Int(size.height.rounded(.down)))" }
        // The canvas is always there. The bar is there unless the tree draws its own (L5): needs you, search and a
        // way to switch are then blocks of their own, which the check holds and the least below measures. A bar the
        // tree names and hides is refused as before.
        if frames[.topBar] == nil, root.blocks.contains(.topBar) {
            return "\(LayoutElement.topBar.words) has no place: it can't be hidden"
        }
        // The open tab's block may be in a stack's other face or hidden (P8.11, decided 2026-11-24): needs you stays on
        // screen, and bringing the tab back shows the block. What is measured below is the block that shows.
        let canvas = frames[.canvas]
        // Pick mode and the floating panels take Coral's bar to be along the window's top.
        if let bar = frames[.topBar], bar.minY != (root.titlebar?.kind == .system ? LayoutTitlebar.systemStrip : 0) {
            return "\(LayoutElement.topBar.words) is not at the window's top: this Coral draws it only there yet"
        }
        // Every piece on the window, and none over another. A view of the person's own that is a block is held to the
        // same (L3): one that asks for more room than its row has would lie over what is beside it, the bar included.
        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5)
        let pieces = frames.filter { $0.value.width > 0 && $0.value.height > 0 }.sorted { ($0.key.name ?? "") < ($1.key.name ?? "") }
        let placed = pieces.map { (words: $0.key.words, frame: $0.value) }
            + blocks.filter { $0.frame.width > 0 && $0.frame.height > 0 }.map { (words: LayoutElement.yours($0.view).words, frame: $0.frame) }
            + holders.filter { $0.frame.width > 0 && $0.frame.height > 0 }.map { (words: $0.element.words, frame: $0.frame) }
        for (words, frame) in placed where !bounds.contains(frame) {
            return "\(at) \(words) is pushed off the window: something beside it asks for more room than there is"
        }
        for (index, one) in placed.enumerated() {
            for other in placed[(index + 1)...] {
                let shared = one.frame.intersection(other.frame)
                if !shared.isNull, shared.width > 0.5, shared.height > 0.5 {
                    return "\(at) \(one.words) and \(other.words) are drawn over each other: something asks for more room than there is"
                }
            }
        }
        // A block with no room at all shows nothing of the view it holds.
        if let none = blocks.first(where: { $0.frame.width < 1 || $0.frame.height < 1 }) {
            return "\(at) \(LayoutElement.yours(none.view).words) gets no room"
        }
        // A tab's block (L12) is read where it shows: Coral's name row and a few lines of the tab under it. Narrower
        // than the card, it says where the tab is instead of drawing it (`HeldTab`).
        for holder in holders where holder.frame.width < LayoutFrames.holderLeast.width - 0.01
            || holder.frame.height < LayoutFrames.holderLeast.height - 0.01 {
            return "\(at) \(holder.element.words) gets \(points(holder.frame.size)) points and needs \(points(LayoutFrames.holderLeast))"
        }
        // What a piece needs is what it draws: the bar with its search field and needs you beside the window buttons,
        // a strip that holds tabs a few of them, the sidebar as narrow as it is read at (a file or a drag may give it
        // less than Coral's own: L4) or its rail when folded, the canvas a prompt, an open inspector its width whatever
        // its frame, a status strip with something in it. A piece that is there and gets nothing is refused here.
        var canvasLeast = CGSize(width: LayoutFrames.canvasLeast, height: cardLeast)
        // What frames the open tab's sides (L8) is room the tab doesn't get: the canvas needs that much more, so a
        // line 60 points wide or a header 200 tall never leaves an agent's prompt a sliver.
        var framed = false
        // The frame of the tab's block that shows: a layout may say the block several times, each framed its own way.
        if let taken = canvasPane?.take(ownGap: LayoutFrames.splitGap), taken.width > 0 || taken.height > 0 {
            canvasLeast.width += CGFloat(taken.width)
            canvasLeast.height += CGFloat(taken.height)
            framed = true
        }
        var needs: [(piece: LayoutElement, size: CGSize)] = [
            (.topBar, CGSize(width: LayoutFrames.barLeast, height: measures.bar)),
            (.sidebar, CGSize(width: measures.sidebarWide ? LayoutFrames.sideWidths.lowerBound : measures.sidebar, height: cardLeast)),
            (.canvas, canvasLeast),
        ]
        // A strip with nothing in it takes no room, and needs none; a closed inspector too.
        if measures.tabBar > 0 { needs.append((.tabBar, CGSize(width: LayoutFrames.tabBarLeast, height: measures.tabBar))) }
        if measures.inspector > 0 { needs.append((.inspector, CGSize(width: LayoutFrames.sideWidths.lowerBound, height: inspectorLeast))) }
        if measures.statusBar > 0 { needs.append((.statusBar, CGSize(width: LayoutFrames.stripLeast, height: measures.statusBar))) }
        // The bar's items as blocks of their own (L5): each the least it is pressed at.
        needs += LayoutPiece.all.map { (piece: $0, size: LayoutPiece.least) }
        for (piece, least) in needs {
            // A piece the tree doesn't hold has no frame.
            guard let frame = frames[piece] else { continue }
            // To a hundredth of a point: a side at its least inside padding measures 199.99999999999997.
            if frame.width < least.width - 0.01 || frame.height < least.height - 0.01 {
                return "\(at) \(piece.words) gets \(points(frame.size)) points and needs \(points(least))\(piece == .canvas && framed ? " with its pane frames" : "")"
            }
        }
        // The window buttons are the system's, over whatever is in the corner. A card of Coral's leaves them their room
        // by itself; a node that says its own padding (L6) took that over, and must leave it too; and one of the bar's
        // items (L5) sits in their row and never under them.
        if let buttons = LayoutFrames.buttonsRoom(root.titlebar, measures) {
            // A tab's block (L12) too: its name row is Coral's.
            let all = pieces.filter { $0.key != .topBar }.map { (words: $0.key.words, frame: $0.value) }
                + holders.map { (words: $0.element.words, frame: $0.frame) }
                + floats.map { (words: "a floating mod", frame: $0) }
            for (words, frame) in all {
                let under = frame.intersection(buttons)
                if !under.isNull, under.width > 0.5, under.height > 0.5 {
                    return "\(words) is under the window buttons\(state): leave them \(points(buttons.size)) points in the window's top-left corner"
                }
            }
        }
        // The sidebar's lists open toward the canvas (its hover card, the ⌘N composer): it sits beside it.
        // To half a point, as the rule on pieces drawn over each other: flush edges may differ in their last bit.
        if let sidebar = frames[.sidebar], let canvas, !(sidebar.maxX <= canvas.minX + 0.5 || sidebar.minX >= canvas.maxX - 0.5) {
            return "\(LayoutElement.sidebar.words) is above or under \(LayoutElement.canvas.words): this Coral draws it only beside it yet"
        }
        return nil
    }
}
