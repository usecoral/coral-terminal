import CoreGraphics

/// The bar's own items as blocks of the tree (P4.2 step L5, `docs/36` §10.11; Figma Q1 to Q4): needs you, search, the
/// tab strip and the bar's five buttons, each placed anywhere by a layout that draws its own bar. A file says a
/// block's size and nothing else: the piece draws the form its room has place for (the user, 2026-11-14: "go with
/// a"). Everything here is pure, so the room rules, the window and the tests read the same numbers.
enum LayoutPiece {
    /// The pieces, in the order the bar has them.
    static let all: [LayoutElement] = [.sidebarToggle, .tabStrip, .search, .pick, .updates, .usage, .needsYou, .servers, .connections, .inspectorToggle]

    /// The least room a piece is drawn in and still pressed: a block under it refuses its layout (`LayoutRoom`).
    /// 24 is the least target WCAG 2.2 names (2.5.8).
    static let least = CGSize(width: 28, height: 24)
    /// A button's own side, and what it is in a block under that tall (the user, 2026-11-14: a small size for strips
    /// 24 to 27 tall).
    static let button: CGFloat = 28
    static let smallButton: CGFloat = 24

    /// Whether a block this tall draws the small size.
    static func isSmall(_ size: CGSize) -> Bool { size.height < button }

    /// The least width a count is drawn beside its icon at: needs you's pill, and the plain numbers of servers and
    /// connections.
    static let needsWide: CGFloat = 56
    static let countWide: CGFloat = 44
    /// The least width Usage is drawn with its tool and percent beside the ring ("Claude 41%").
    static let usageWide: CGFloat = 120

    // MARK: Needs you

    enum Needs: Equatable {
        /// The bell and the count beside it, as in Coral's bar.
        case wide
        /// The bell alone, the count on its corner.
        case corner
    }

    /// `count`: how many need the person. Each digit past the first takes its own room beside the bell.
    static func needs(_ size: CGSize, count: Int = 0) -> Needs { size.width >= needsWide + digitsRoom(count) ? .wide : .corner }

    /// Whether a plain count (servers, connections) is drawn beside its icon.
    static func counts(_ size: CGSize, count: Int = 0) -> Bool { size.width >= countWide + digitsRoom(count) }

    /// The room a count's digits past the first take.
    static let digit: CGFloat = 7
    static func digitsRoom(_ count: Int) -> CGFloat { CGFloat(max(String(max(count, 0)).count - 1, 0)) * digit }

    /// Whether the count on the bell's corner stays inside the button's own square: in a block with no room around
    /// the button, where a count past the corner would be cut by what is beside the block or by the window's edge.
    static func cornerInside(_ size: CGSize) -> Bool { size.width < 36 || size.height < 36 }

    // MARK: Search

    enum Search: Equatable {
        /// The field; `keys`: with its key hint.
        case field(keys: Bool)
        case button
    }

    /// The field's least width (`TopBar.centerLeast` is this), the least it shows its key hint at, and the most it
    /// grows to.
    static let fieldLeast: CGFloat = 150
    static let fieldKeys: CGFloat = 200
    static let fieldMost: CGFloat = 420

    static func search(_ size: CGSize) -> Search {
        size.width >= fieldLeast ? .field(keys: size.width >= fieldKeys) : .button
    }

    // MARK: Switching

    enum Switching: Equatable {
        /// Tabs on top's strip (Figma H1), as it is.
        case strip
        /// The project's square and the open tab's name; its list holds the rest.
        case chip
        /// The project's square alone, the same list (the user, 2026-11-14: switching may get this small).
        case square
        /// The folded sidebar's marks, one an agent, in a narrow, tall block.
        case column
    }

    /// The strip's least room (`LayoutFrames.tabBarLeast` wide, its own height tall), the chip's least width and the
    /// most it grows to, and the column's least room: a mark's 36-point square with 4 on each side, and enough height
    /// for the project, new agent and Overview (163 points) and three marks. A shorter block gets the square, whose
    /// list holds every tab.
    static let stripLeast = CGSize(width: 320, height: 38)
    static let chipLeast: CGFloat = 120
    static let chipMost: CGFloat = 240
    static let columnLeast = CGSize(width: 44, height: 300)

    static func switching(_ size: CGSize) -> Switching {
        if size.width >= stripLeast.width, size.height >= stripLeast.height { return .strip }
        if size.width >= chipLeast { return .chip }
        if size.width >= columnLeast.width, size.height >= columnLeast.height { return .column }
        return .square
    }

    // MARK: Room

    /// The room a piece takes along a row (`across`) or down a column when its block says no size: a button its own
    /// side, with its count where it has one; search and the tab strip a share of what is left across, and the strip
    /// down a column too, where it is the column of marks.
    static func room(_ piece: LayoutElement, across: Bool) -> LayoutSize? {
        switch piece {
        case .tabStrip: .weight(1)
        case .search: across ? .weight(1) : .px(Double(button))
        case .needsYou: .px(Double(across ? needsWide : button))
        case .usage: .px(Double(across ? usageWide : button))
        case .updates: .px(Double(across ? countWide : button))
        case .servers, .connections: .px(Double(across ? countWide : button))
        case .sidebarToggle, .pick, .inspectorToggle: .px(Double(button))
        default: nil
        }
    }

    /// The chip's own height, and the widest the column of marks is drawn (`AgentRail.width`).
    static let chipHeight: CGFloat = 30
    static let columnMost: CGFloat = 68

    /// The room an item's own drawing takes in a block of `size`, in the block's middle: what Coral's own color comes
    /// back under where the block's paint would leave the item unread (`LayoutFrames.onWindow`). A plate the size of
    /// the button, not of a block that may be much larger.
    static func drawn(_ piece: LayoutElement, in size: CGSize) -> CGSize {
        let small = isSmall(size), side = small ? smallButton : button
        let own: CGSize = switch piece {
        case .tabStrip:
            switch switching(size) {
            case .strip: CGSize(width: size.width, height: stripLeast.height)
            case .chip: CGSize(width: min(size.width, chipMost), height: min(chipHeight, size.height))
            case .square: CGSize(width: side, height: side)
            case .column: CGSize(width: min(size.width, columnMost), height: size.height)
            }
        case .search:
            if case .field = search(size) { CGSize(width: min(size.width, fieldMost), height: side) } else { CGSize(width: side, height: side) }
        case .needsYou: CGSize(width: needs(size) == .wide ? needsWide : side, height: side)
        case .servers, .connections, .updates: CGSize(width: size.width >= countWide ? countWide : side, height: side)
        case .usage: CGSize(width: size.width >= usageWide ? usageWide : side, height: side)
        default: CGSize(width: side, height: side)
        }
        return CGSize(width: min(own.width, size.width), height: min(own.height, size.height))
    }

    /// A block at most this wide in a column is a rail: what opens from a piece in it opens beside it, toward the
    /// window's middle, not under or over it (Figma Q3).
    static let railMost: CGFloat = 120
}
