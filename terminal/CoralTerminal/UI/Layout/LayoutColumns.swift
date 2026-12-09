import CoreGraphics

/// Where a layout's columns sit across the window, in window points from the top-left: what floats over them
/// (the composer, the hover card, the close sheet) is placed from these, not from a fixed side.
struct LayoutColumns: Equatable {
    /// Each column's own frame, its gap left out. A column with no width (the inspector, closed) is empty, at
    /// the place it would open.
    private(set) var frames: [LayoutElement: CGRect] = [:]

    /// `widths`: each fixed column's width, 0 while it's closed; the canvas takes the rest. `gap` sits around
    /// the columns and between them; `top` is the bar's height, `bottom` what the status strip takes.
    init(_ order: [LayoutElement], widths: [LayoutElement: CGFloat], size: CGSize, gap: CGFloat, top: CGFloat,
         bottom: CGFloat = 0) {
        let height = max(size.height - top - gap - bottom, 0)
        let open = order.map { $0 == .canvas || (widths[$0] ?? 0) > 0 }
        var fixed: CGFloat = 0
        for (i, element) in order.enumerated() where element != .canvas && open[i] {
            fixed += Self.lead(i, open: open, gap: gap) + (widths[element] ?? 0)
        }
        let canvasLead = order.firstIndex(of: .canvas).map { Self.lead($0, open: open, gap: gap) } ?? 0
        let canvasWidth = max(size.width - 2 * gap - fixed - canvasLead, 0)
        var x = gap
        for (i, element) in order.enumerated() {
            let width = element == .canvas ? canvasWidth : widths[element] ?? 0
            let start = open[i] ? x + Self.lead(i, open: open, gap: gap) : x
            frames[element] = CGRect(x: start, y: top, width: width, height: height)
            x = start + width
        }
    }

    /// The gap a column brings before it: one when an open column comes earlier, so a closed one leaves none
    /// behind. `open` is each column's, in order.
    static func lead(_ i: Int, open: [Bool], gap: CGFloat) -> CGFloat {
        open[..<i].contains(true) ? gap : 0
    }

    subscript(_ element: LayoutElement) -> CGRect? { frames[element] }

    /// What the canvas and the inspector cover together: the composer may spread over both.
    var canvasAndInspector: CGRect? {
        guard let canvas = frames[.canvas] else { return nil }
        return frames[.inspector].map { canvas.union($0) } ?? canvas
    }

    /// A column's frame stretched over the gap to the window's edge when it's the first or the last: a click
    /// there is still on it.
    static func band(_ frame: CGRect, windowWidth: CGFloat, gap: CGFloat) -> Range<CGFloat> {
        let low = frame.minX <= gap ? 0 : frame.minX
        let high = frame.maxX >= windowWidth - gap ? windowWidth : frame.maxX
        return low..<max(low, high)
    }
}
