import CoreGraphics

/// Where a dragged tab lands in the Groups view (U.5).
enum TabDrop: Hashable, Sendable {
    /// Before the `index`th tab of the group (nil: the loose tabs), counted without the dragged tab; the
    /// group's count puts it last.
    case slot(group: String?, index: Int)
    /// On a closed group's header: dropping puts it last in that group and opens it, so the row is seen
    /// landing; holding opens the group first, to pick a spot.
    case header(String)
    /// Below the last group: a new group with just this tab.
    case newGroup
}

/// The sidebar's list as the drop math sees it: the loose rows, then each group header and visible row with
/// its frame, top to bottom, all in the list's own coordinates (so scrolling doesn't move them).
struct SidebarDropLayout: Sendable {
    enum Item: Hashable, Sendable {
        case header(group: String, collapsed: Bool)
        case row(tab: String, group: String?)

        var tab: String? {
            if case .row(let tab, _) = self { return tab }
            return nil
        }
    }

    struct Entry: Sendable {
        var item: Item
        var frame: CGRect
    }

    var entries: [Entry]
    /// The dashed "New group" slot under the last group, while a tab is dragged.
    var newGroupZone: CGRect?
}

/// Where a drag over the sidebar would drop (U.5). Pure, so the views stay thin and the tests can reach it.
enum SidebarDrop {
    /// The drop under the pointer's `y` while dragging `tab`, and the y of the coral line that shows it (nil
    /// for a closed header or the new-group slot, which light up instead). Every gap between rows is a spot,
    /// and the nearest one wins, so the pointer over an open group's header picks the end of the group above
    /// (its upper half) or the top of that group (its lower half). The loose zone sits at the top, above the
    /// first header: with no loose rows to aim at, the top of that header's spacing is the loose spot.
    static func tabDrop(at y: CGFloat, dragging tab: String,
                        in layout: SidebarDropLayout) -> (drop: TabDrop, lineY: CGFloat?)? {
        if let zone = layout.newGroupZone, y >= zone.minY { return (.newGroup, nil) }
        let entries = layout.entries.filter { entry in
            if case .row(let id, _) = entry.item { return id != tab }
            return true
        }
        // No loose rows (or only the dragged one): the first header's top spacing is the loose zone.
        var leadingHeader: CGRect?
        if let first = entries.first, case .header = first.item { leadingHeader = first.frame }
        for (i, entry) in entries.enumerated() {
            guard case .header(let group, true) = entry.item else { continue }
            let top = i == 0 ? entry.frame.minY + Self.looseZoneHeight : entry.frame.minY
            if top <= y, y < entry.frame.maxY { return (.header(group), nil) }
        }
        var spots: [(y: CGFloat, drop: TabDrop)] = []
        if let leadingHeader { spots.append((leadingHeader.minY + Self.looseLineInset, .slot(group: nil, index: 0))) }
        // The open section the walk is in (a group, or `.some(nil)` for the loose tabs), its rows so far, and
        // its bottom edge.
        var section: String??
        var count = 0
        var bottom: CGFloat = 0
        func endSection() {
            if let open = section { spots.append((bottom, .slot(group: open, index: count))) }
            section = nil
        }
        for entry in entries {
            switch entry.item {
            case .header(let group, let collapsed):
                endSection()
                if !collapsed {
                    section = .some(group)
                    count = 0
                    bottom = entry.frame.maxY
                }
            case .row(_, let group):
                if section != .some(group) {
                    endSection()
                    section = .some(group)
                    count = 0
                }
                spots.append((entry.frame.minY, .slot(group: group, index: count)))
                count += 1
                bottom = entry.frame.maxY
            }
        }
        endSection()
        guard let nearest = spots.min(by: { abs($0.y - y) < abs($1.y - y) }) else { return nil }
        return (nearest.drop, nearest.y)
    }

    /// All by project: a tab moves among its own project's rows only (its project is its folder). `rows` are
    /// that section's rows; the pointer further than `sectionReach` above or below them drops nowhere.
    static func sectionDrop(at y: CGFloat, dragging tab: String,
                            rows: [SidebarDropLayout.Entry]) -> (drop: TabDrop, lineY: CGFloat?)? {
        let others = rows.filter { $0.item.tab != tab }
        guard let top = others.map(\.frame.minY).min(), let bottom = others.map(\.frame.maxY).max(),
              y >= top - sectionReach, y <= bottom + sectionReach else { return nil }
        return tabDrop(at: y, dragging: tab, in: SidebarDropLayout(entries: others, newGroupZone: nil))
    }

    /// Past a section's first or last row by up to this much (its header, the gap under it), the drop still counts.
    static let sectionReach: CGFloat = 40

    /// The top of the first header that counts as the loose zone when no loose row is there to aim at: inside
    /// its top spacing, above where a closed header lights up. The line shows this far down in it, clear of
    /// the list's top edge.
    static let looseZoneHeight: CGFloat = 8
    static let looseLineInset: CGFloat = 4

    /// Where a dragged group lands: its index among the project's groups counted without it, and the y of
    /// the line. A group's block is its header and the rows under it; the spots are the tops of the other
    /// blocks and the bottom of the last one. Loose tabs always stay above every group.
    static func groupDrop(at y: CGFloat, dragging group: String,
                          in layout: SidebarDropLayout) -> (index: Int, lineY: CGFloat)? {
        var blocks: [(top: CGFloat, bottom: CGFloat)] = []
        var inBlock = false
        for entry in layout.entries {
            switch entry.item {
            case .header(let id, _):
                inBlock = id != group
                if inBlock { blocks.append((entry.frame.minY, entry.frame.maxY)) }
            case .row(_, let owner):
                if inBlock, owner != nil, let last = blocks.indices.last { blocks[last].bottom = entry.frame.maxY }
                if owner == nil { inBlock = false }
            }
        }
        guard let last = blocks.last else { return nil }
        let spots = blocks.enumerated().map { ($0.element.top, $0.offset) } + [(last.bottom, blocks.count)]
        guard let nearest = spots.min(by: { abs($0.0 - y) < abs($1.0 - y) }) else { return nil }
        return (nearest.1, nearest.0)
    }
}
