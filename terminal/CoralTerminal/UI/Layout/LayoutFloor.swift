import AppKit

// MARK: The floor a layout sets (P8.11)

/// Decided by the user, 2026-11-24 (P8.11): herdr has no smallest window, so a layout that doesn't
/// fit Coral's (1000 × 600) sets its own floor. It loads, and while it is in use the window can't be made smaller than
/// the least size it is shown whole at, held by the same rules, in all eight states. One that the largest screen can't
/// show whole is still refused, with the reason at the screen's size.
extension LayoutRoom {
    /// The usable size of the largest screen: the most a layout's floor may ask of the window. Under the tests it is
    /// always `large`, so what fits doesn't depend on the machine's screen (CI's is 1024 × 677).
    @MainActor static var screen: CGSize {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return large }
        return NSScreen.screens.map(\.visibleFrame.size).max { $0.width * $0.height < $1.width * $1.height } ?? large
    }

    /// The least window the layout is shown whole in, from `smallest` up and no larger than `screen`: the least width
    /// in a window as tall as the screen, then the least height at that width, each to the point. Nil when even the
    /// screen's size is too little. Each size it returns passed every rule.
    static func floor(_ layout: CoralLayout, screen: CGSize) -> CGSize? {
        func fits(_ least: CGSize) -> Bool { problem(layout, least: least) == nil }
        if fits(smallest) { return smallest }
        let most = CGSize(width: max(screen.width, smallest.width).rounded(.down), height: max(screen.height, smallest.height).rounded(.down))
        guard fits(most) else { return nil }
        // The least of `low...high` that fits, when `high` does: halved to the point.
        func least(_ low: CGFloat, _ high: CGFloat, _ ok: (CGFloat) -> Bool) -> CGFloat {
            var low = low, high = high
            while high - low > 1 {
                let middle = ((low + high) / 2).rounded(.down)
                if ok(middle) { high = middle } else { low = middle }
            }
            return high
        }
        let width = fits(CGSize(width: smallest.width, height: most.height)) ? smallest.width
            : least(smallest.width, most.width) { fits(CGSize(width: $0, height: most.height)) }
        let height = fits(CGSize(width: width, height: smallest.height)) ? smallest.height
            : least(smallest.height, most.height) { fits(CGSize(width: width, height: $0)) }
        return CGSize(width: width, height: height)
    }

    /// The floor of `layout` on the largest screen, the last few found kept (the whole layout: its strips change the
    /// measures too): a drag asks it on every step, and the layout in use and one shown behind the list take turns.
    @MainActor static func floor(_ layout: CoralLayout) -> CGSize? {
        let screen = screen
        if let known = floors.first(where: { $0.layout == layout && $0.screen == screen }) { return known.floor }
        let found = floor(layout, screen: screen)
        floors.insert((layout, screen, found), at: 0)
        if floors.count > 8 { floors.removeLast() }
        return found
    }

    @MainActor private static var floors: [(layout: CoralLayout, screen: CGSize, floor: CGSize?)] = []

    /// Why the layout can't be used, as one line; nil when it can, at Coral's smallest window or at a floor of its
    /// own the screen has room for. What every place that loads a layout asks.
    @MainActor static func refusal(_ layout: CoralLayout) -> String? { refusal(layout, screen: screen) }

    @MainActor static func refusal(_ layout: CoralLayout, screen: CGSize) -> String? {
        guard let strict = problem(layout) else { return nil }
        let found = screen == self.screen ? floor(layout) : floor(layout, screen: screen)
        if found != nil { return nil }
        let most = CGSize(width: max(screen.width, smallest.width).rounded(.down), height: max(screen.height, smallest.height).rounded(.down))
        let words = "in a window as large as the screen (\(Int(most.width)) × \(Int(most.height)))"
        return problem(layout, least: most, said: words) ?? strict
    }

    // MARK: The window at its floor

    /// A floor found for the largest screen as the window keeps it: no more than its own screen has room for, never
    /// under Coral's smallest. `room`: the screen's usable size; nil when the window is on none.
    static func held(_ floor: CGSize, to room: CGSize?) -> CGSize {
        guard let room else { return floor }
        return CGSize(width: max(min(floor.width, room.width), smallest.width), height: max(min(floor.height, room.height), smallest.height))
    }

    /// A window's content grown to `floor` from its top-left corner, in the screen's bottom-left coordinates.
    static func grown(_ content: CGRect, to floor: CGSize) -> CGRect {
        let height = max(content.height, floor.height)
        return CGRect(x: content.minX, y: content.maxY - height, width: max(content.width, floor.width), height: height)
    }

    /// A window's frame moved onto its screen's usable part; one larger than it keeps the bottom-left corner there.
    static func kept(_ frame: CGRect, on visible: CGRect?) -> CGRect {
        guard let visible else { return frame }
        var kept = frame
        kept.origin.x = min(max(frame.minX, visible.minX), max(visible.maxX - frame.width, visible.minX))
        kept.origin.y = min(max(frame.minY, visible.minY), max(visible.maxY - frame.height, visible.minY))
        return kept
    }
}
