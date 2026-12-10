import CoralKit
import CoralParts
import SwiftUI

/// herdr's flexbox as taffy lays it out (P8.9 S2, docs/36 §17.8): a herdr box's children placed by the CSS flexbox
/// rules herdr's gpui uses. Their basis (said, or their content's size), growing into what is left, shrinking down to
/// their least (0 when they clip or scroll, else their content's least), wrapping onto lines, `justify_*` along the
/// axis, `items_*` and a child's own `self_*` across it (stretch by default), and absolute children placed against
/// the box's inside edge, over the rest.
///
/// Sizes are asked of a child the way SwiftUI asks them: nil for its own size, 0 for its least, a number for "you are
/// this". A herdr box inside another takes the number it is given (`FlexLayout.Mode.item`); every other child is
/// wrapped so it does the same (`PartFlexBox`). Every value comes from a mod and was held to a range by `FlexStyle`.
struct FlexItem: Equatable {
    var grow: CGFloat = 0
    var shrink: CGFloat = 1
    /// herdr's `flex_basis`: `flex_1()` says 0, so the item is its share of what is left and nothing of its content.
    var basis: FlexStyle.Length = .none
    var w: FlexStyle.Length = .none
    var h: FlexStyle.Length = .none
    var minW: CGFloat?, minH: CGFloat?, maxW: CGFloat?, maxH: CGFloat?
    var alignSelf: FlexStyle.Items?
    var absolute: FlexStyle.Absolute?
    var margin = EdgeInsets()
    /// It clips or scrolls what is inside: as in CSS, its least size is 0, not its content's.
    var clips = false

    init() {}

    /// What a child says of its place: a herdr box from its style; anything else nothing (it is its content's size).
    init(_ node: PartNode) {
        if node.type == PartPrimitive.box.rawValue { self.init(FlexStyle(node.props["style"])) } else { self.init() }
    }

    init(_ style: FlexStyle) {
        grow = style.grow
        shrink = style.shrink
        basis = style.basis
        w = style.w
        h = style.h
        minW = style.minW; minH = style.minH; maxW = style.maxW; maxH = style.maxH
        alignSelf = style.alignSelf
        absolute = style.absolute
        margin = style.margin
        clips = style.clip || style.scroll != nil
    }
}

private struct FlexItemKey: LayoutValueKey { static let defaultValue = FlexItem() }

extension View {
    /// The child's place in the herdr box around it.
    func flexItem(_ item: FlexItem) -> some View { layoutValue(key: FlexItemKey.self, value: item) }
}

/// The flexbox itself, as plain arithmetic over a way to measure each child: tested without any view.
struct FlexSolver {
    let style: FlexStyle
    let items: [FlexItem]
    /// A child's size for a proposal (nil: its own; 0: its least; a number: it is told).
    let measure: (Int, ProposedViewSize) -> CGSize

    struct Solved: Equatable {
        /// What the children take, the box's padding and edge included.
        var content: CGSize
        /// Each child's frame inside the box, in the items' order.
        var frames: [CGRect]
    }

    /// The children's places in a box of `width` by `height` (nil: as wide or tall as its children need).
    func solve(width: CGFloat?, height: CGFloat?) -> Solved {
        let row = style.dir == .row
        let ins = style.insets
        let innerW = width.map { max(0, $0 - ins.leading - ins.trailing) }
        let innerH = height.map { max(0, $0 - ins.top - ins.bottom) }
        let mainAvail = row ? innerW : innerH
        let crossAvail = row ? innerH : innerW
        let gapMain = row ? style.gapX : style.gapY
        let gapCross = row ? style.gapY : style.gapX

        func mainOf(_ s: CGSize) -> CGFloat { row ? s.width : s.height }
        func crossOf(_ s: CGSize) -> CGFloat { row ? s.height : s.width }
        func proposal(main: CGFloat?, cross: CGFloat?) -> ProposedViewSize {
            row ? ProposedViewSize(width: main, height: cross) : ProposedViewSize(width: cross, height: main)
        }
        func resolve(_ length: FlexStyle.Length, _ against: CGFloat?) -> CGFloat? {
            switch length {
            case .none: nil
            case .points(let p): p
            case .fraction(let f): against.map { min($0 * f, FlexStyle.most) }
            }
        }
        func clamp(_ v: CGFloat, _ least: CGFloat?, _ most: CGFloat?) -> CGFloat {
            max(min(v, most ?? .infinity), least ?? 0)
        }

        var frames = [CGRect](repeating: .zero, count: items.count)
        let flow = items.indices.filter { items[$0].absolute == nil }

        struct Entry {
            var i: Int
            var marginMain: CGFloat, marginCross: CGFloat, leadMain: CGFloat, leadCross: CGFloat
            var align: FlexStyle.Items
            var explicitCross: CGFloat?
            var crossForMeasure: CGFloat?
            var basis: CGFloat
            var least: CGFloat?, most: CGFloat?
            var hyp: CGFloat
            var main: CGFloat = 0
            var cross: CGFloat = 0
        }

        var entries: [Entry] = flow.map { i in
            let it = items[i]
            let m = it.margin
            let marginMain = row ? m.leading + m.trailing : m.top + m.bottom
            let marginCross = row ? m.top + m.bottom : m.leading + m.trailing
            let explicitMain = resolve(row ? it.w : it.h, mainAvail)
            let explicitCross = resolve(row ? it.h : it.w, crossAvail)
            let align = it.alignSelf ?? style.items
            let stretched = align == .stretch && explicitCross == nil && !style.wrap
                ? crossAvail.map { clamp(max(0, $0 - marginCross), row ? it.minH : it.minW, row ? it.maxH : it.maxW) } : nil
            var crossForMeasure = explicitCross ?? stretched
            if !row, crossForMeasure == nil {
                // A column's child that isn't stretched is as wide as its content, at most the column, at least its least.
                let own = measure(i, ProposedViewSize(width: nil, height: nil)).width
                let least = measure(i, ProposedViewSize(width: 0, height: nil)).width
                crossForMeasure = clamp(max(min(own, crossAvail.map { max(0, $0 - marginCross) } ?? own), least), it.minW, it.maxW)
            }
            let basis: CGFloat = {
                switch it.basis {
                case .points(let p): return p
                case .fraction(let f) where mainAvail != nil: return f * mainAvail!
                default: break
                }
                if let explicitMain { return explicitMain }
                return mainOf(measure(i, proposal(main: nil, cross: crossForMeasure)))
            }()
            let least = row ? it.minW : it.minH
            let most = row ? it.maxW : it.maxH
            return Entry(i: i, marginMain: marginMain, marginCross: marginCross, leadMain: row ? m.leading : m.top,
                         leadCross: row ? m.top : m.leading, align: align, explicitCross: explicitCross,
                         crossForMeasure: crossForMeasure, basis: basis, least: least, most: most,
                         hyp: clamp(basis, least, most))
        }

        // The least an item may be: its own `min_*`, else 0 when it clips, else its content's least (CSS's automatic
        // minimum), never more than a size it said. It holds when growing and shrinking, and against a basis of 0.
        func autoLeast(_ e: Entry) -> CGFloat {
            if let least = e.least { return least }
            if items[e.i].clips { return 0 }
            let content = mainOf(measure(e.i, proposal(main: 0, cross: e.crossForMeasure)))
            if let said = resolve(row ? items[e.i].w : items[e.i].h, mainAvail) { return min(content, said) }
            return content
        }
        for k in entries.indices where entries[k].least == nil && !items[entries[k].i].clips {
            entries[k].least = autoLeast(entries[k])
            entries[k].hyp = clamp(entries[k].basis, entries[k].least, entries[k].most)
        }

        // Lines: one, or as many as wrapping makes when the axis has a size.
        var lines: [[Int]] = []
        if style.wrap, let avail = mainAvail {
            var line: [Int] = []
            var used: CGFloat = 0
            for (k, e) in entries.enumerated() {
                let size = e.hyp + e.marginMain
                if !line.isEmpty, used + gapMain + size > avail + 0.5 {
                    lines.append(line); line = []; used = 0
                }
                used += (line.isEmpty ? 0 : gapMain) + size
                line.append(k)
            }
            if !line.isEmpty { lines.append(line) }
        } else {
            lines = entries.isEmpty ? [] : [Array(entries.indices)]
        }

        // Growing and shrinking, as CSS resolves flexible lengths: share what is left, freeze what hits a limit, again.
        for line in lines {
            for k in line { entries[k].main = entries[k].hyp }
            guard let avail = mainAvail else { continue }
            let gaps = gapMain * CGFloat(max(0, line.count - 1))
            let fixed = line.reduce(gaps) { $0 + entries[$1].marginMain }
            let growing = line.reduce(0) { $0 + entries[$1].hyp } + fixed < avail
            var frozen = Set(line.filter { growing ? items[entries[$0].i].grow == 0 : items[entries[$0].i].shrink == 0 })
            for _ in 0..<8 {
                let open = line.filter { !frozen.contains($0) }
                guard !open.isEmpty else { break }
                let taken = line.reduce(fixed) { $0 + (frozen.contains($1) ? entries[$1].main : entries[$1].basis) }
                var free = avail - taken
                var changed = false
                if growing {
                    let total = open.reduce(0) { $0 + items[entries[$1].i].grow }
                    guard total > 0, free > 0 else { break }
                    // As CSS: grow factors that sum under 1 take only that share of what is left.
                    if total < 1 { free *= total }
                    for k in open {
                        let want = entries[k].basis + free * items[entries[k].i].grow / total
                        let got = clamp(want, entries[k].least, entries[k].most)
                        entries[k].main = got
                        if got != want { frozen.insert(k); changed = true }
                    }
                } else {
                    let total = open.reduce(0) { $0 + items[entries[$1].i].shrink * entries[$1].basis }
                    guard total > 0, free < 0 else { break }
                    for k in open {
                        let scaled = items[entries[k].i].shrink * entries[k].basis
                        let want = entries[k].basis + free * scaled / total
                        let least = entries[k].least ?? 0
                        let got = max(min(want, entries[k].most ?? .infinity), least)
                        entries[k].main = got
                        if got != want { frozen.insert(k); changed = true }
                    }
                }
                if !changed { break }
            }
        }

        // Across: each item's size, each line's size, then the stretched ones.
        var lineCross: [CGFloat] = []
        for line in lines {
            var biggest: CGFloat = 0
            for k in line {
                let e = entries[k]
                let it = items[e.i]
                let least = row ? it.minH : it.minW
                let most = row ? it.maxH : it.maxW
                let content: CGFloat
                if let said = e.explicitCross {
                    content = said
                } else if row {
                    content = measure(e.i, ProposedViewSize(width: e.main, height: nil)).height
                } else {
                    content = e.crossForMeasure ?? crossOf(measure(e.i, ProposedViewSize(width: nil, height: e.main)))
                }
                entries[k].cross = clamp(content, least, most)
                biggest = max(biggest, entries[k].cross + e.marginCross)
            }
            lineCross.append(lines.count == 1 && crossAvail != nil ? crossAvail! : biggest)
        }
        // More than one line in a box with room across: the lines share what is left (CSS's `align-content: normal`).
        if lines.count > 1, let avail = crossAvail {
            let used = lineCross.reduce(0, +) + gapCross * CGFloat(lines.count - 1)
            if used < avail { lineCross = lineCross.map { $0 + (avail - used) / CGFloat(lines.count) } }
        }

        // Placing.
        var crossAt = row ? ins.top : ins.leading
        var contentMain: CGFloat = 0
        for (n, line) in lines.enumerated() {
            let size = lineCross[n]
            let used = line.reduce(gapMain * CGFloat(max(0, line.count - 1))) { $0 + entries[$1].main + entries[$1].marginMain }
            contentMain = max(contentMain, used)
            let free = (mainAvail ?? used) - used
            var start: CGFloat = 0, between = gapMain
            let count = CGFloat(line.count)
            switch style.justify {
            case .start: break
            case .end: start = free
            case .center: start = free / 2
            case .between: if free > 0, count > 1 { between += free / (count - 1) }
            case .around: if free > 0 { start = free / (2 * count); between += free / count } else { start = free / 2 }
            case .evenly: if free > 0 { start = free / (count + 1); between += free / (count + 1) } else { start = free / 2 }
            }
            var mainAt = (row ? ins.leading : ins.top) + start
            for k in line {
                let e = entries[k]
                let it = items[e.i]
                var cross = e.cross
                if e.align == .stretch, e.explicitCross == nil {
                    cross = clamp(size - e.marginCross, row ? it.minH : it.minW, row ? it.maxH : it.maxW)
                }
                let room = size - cross - e.marginCross
                let offset: CGFloat = switch e.align {
                case .start, .stretch: 0
                case .center: room / 2
                case .end: room
                }
                let x = mainAt + e.leadMain, y = crossAt + offset + e.leadCross
                frames[e.i] = row ? CGRect(x: x, y: y, width: e.main, height: cross) : CGRect(x: y, y: x, width: cross, height: e.main)
                mainAt += e.main + e.marginMain + between
            }
            crossAt += size + gapCross
        }
        let crossUsed = lineCross.reduce(0, +) + gapCross * CGFloat(max(0, lines.count - 1))
        let content = row
            ? CGSize(width: contentMain + ins.leading + ins.trailing, height: crossUsed + ins.top + ins.bottom)
            : CGSize(width: crossUsed + ins.leading + ins.trailing, height: contentMain + ins.top + ins.bottom)

        // Absolute children, against the inside of the box's edge (its padding box), over the rest.
        let outerW = width ?? content.width, outerH = height ?? content.height
        let edge = style.borderInsets
        let boxX = edge.leading, boxY = edge.top
        let boxW = max(0, outerW - edge.leading - edge.trailing), boxH = max(0, outerH - edge.top - edge.bottom)
        for i in items.indices {
            guard let at = items[i].absolute else { continue }
            let it = items[i]
            let m = it.margin
            var w = resolve(it.w, boxW)
            var h = resolve(it.h, boxH)
            if w == nil, let l = at.left, let r = at.right { w = max(0, boxW - l - r - m.leading - m.trailing) }
            if h == nil, let t = at.top, let b = at.bottom { h = max(0, boxH - t - b - m.top - m.bottom) }
            if w == nil { w = measure(i, ProposedViewSize(width: nil, height: h)).width }
            w = clamp(w!, it.minW, it.maxW)
            if h == nil { h = measure(i, ProposedViewSize(width: w, height: nil)).height }
            h = clamp(h!, it.minH, it.maxH)
            // Neither side said: where it would stand as the box's only child (CSS's static place).
            func place(_ lead: CGFloat?, _ trail: CGFloat?, size: CGFloat, start: CGFloat, room: CGFloat, mLead: CGFloat, mTrail: CGFloat,
                       inset: CGFloat, insetEnd: CGFloat, along: Bool) -> CGFloat {
                if let lead { return start + lead + mLead }
                if let trail { return start + room - trail - size - mTrail }
                let free = room - inset - insetEnd - size - mLead - mTrail
                let share: CGFloat
                if along {
                    share = switch style.justify { case .end: free; case .center, .around, .evenly: free / 2; default: 0 }
                } else {
                    share = switch it.alignSelf ?? style.items { case .end: free; case .center: free / 2; default: 0 }
                }
                return start + inset + mLead + share
            }
            let x = place(at.left, at.right, size: w!, start: boxX, room: boxW, mLead: m.leading, mTrail: m.trailing,
                          inset: ins.leading - edge.leading, insetEnd: ins.trailing - edge.trailing, along: row)
            let y = place(at.top, at.bottom, size: h!, start: boxY, room: boxH, mLead: m.top, mTrail: m.bottom,
                          inset: ins.top - edge.top, insetEnd: ins.bottom - edge.bottom, along: !row)
            frames[i] = CGRect(x: x, y: y, width: w!, height: h!)
        }
        return Solved(content: content, frames: frames)
    }
}

/// A herdr box's children in herdr's flexbox, and the box's own size.
struct FlexLayout: Layout {
    enum Mode {
        /// Inside another herdr box: the parent worked out this box's size and gives it as a number.
        case item
        /// Anywhere else (a mod's root, a Coral stack): its own size: the width it is offered (a block fills its line,
        /// as in CSS) or its `w`, as tall as its content or its `h`.
        case root
    }

    let style: FlexStyle
    let mode: Mode

    final class Cache {
        var sizes: [Int: [ProposalKey: CGSize]] = [:]
        var solved: [ProposalKey: FlexSolver.Solved] = [:]
    }

    struct ProposalKey: Hashable {
        var w: CGFloat?, h: CGFloat?
        init(_ p: ProposedViewSize) { w = p.width; h = p.height }
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func solver(_ subviews: Subviews, _ cache: Cache) -> FlexSolver {
        FlexSolver(style: style, items: subviews.map { $0[FlexItemKey.self] }) { i, p in
            let key = ProposalKey(p)
            if let known = cache.sizes[i]?[key] { return known }
            // A window resized live asks many widths: the answers are kept for the latest few.
            if cache.sizes[i, default: [:]].count > 48 { cache.sizes[i] = [:] }
            let said = subviews[i].sizeThatFits(p)
            // A child's answer is held as every size is: finite, at most `FlexStyle.most`.
            func held(_ v: CGFloat) -> CGFloat { v.isFinite ? min(max(v, 0), FlexStyle.most) : 0 }
            let size = CGSize(width: held(said.width), height: held(said.height))
            cache.sizes[i, default: [:]][key] = size
            return size
        }
    }

    private func solve(_ subviews: Subviews, _ cache: Cache, _ w: CGFloat?, _ h: CGFloat?) -> FlexSolver.Solved {
        let key = ProposalKey(ProposedViewSize(width: w, height: h))
        if let known = cache.solved[key] { return known }
        let solved = solver(subviews, cache).solve(width: w, height: h)
        if cache.solved.count > 32 { cache.solved = [:] }
        cache.solved[key] = solved
        return solved
    }

    /// One side of the box: said in points; else as it was told (an item) or the whole of what it is offered (`full`,
    /// a share); else its content's. Then its least and most.
    private func side(_ length: FlexStyle.Length, _ offered: CGFloat?, least: CGFloat?, most: CGFloat?, fills: Bool = false) -> (size: CGFloat?, least: Bool) {
        var size: CGFloat?
        var leastAsked = false
        if let offered, offered.isFinite {
            if offered > 0, mode == .item || fills { size = offered }
            // Asked for its least: its content's, whatever size it says (the parent takes the smaller, as CSS's
            // automatic minimum does).
            else if offered == 0, mode == .item { leastAsked = true }
            else if case .fraction(let f) = length { size = min(offered * f, FlexStyle.most) }
            else if case .points(let p) = length { size = p }
        } else if case .points(let p) = length {
            size = p
        }
        if size == nil, !leastAsked, case .points(let p) = length { size = p }
        return (size.map { max(min($0, most ?? .infinity), least ?? 0) }, leastAsked)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        // A root's width unsaid is all it is offered; its height unsaid is its content's.
        let w = side(style.w, proposal.width, least: style.minW, most: style.maxW, fills: mode == .root && style.w == .none)
        let h = side(style.h, proposal.height, least: style.minH, most: style.maxH)
        // Asked for its least: a box that clips has none; otherwise its content laid out with no room.
        var width = w.size
        if width == nil, w.least, style.clip || style.scroll != nil { width = max(style.minW ?? 0, 0) }
        var height = h.size
        if height == nil, h.least, style.clip || style.scroll != nil { height = max(style.minH ?? 0, 0) }
        if let width, let height { return CGSize(width: width, height: height) }
        // In a root, `w` unsaid is as wide as its content but never wider than what it is offered.
        let offeredW = mode == .root ? proposal.width.flatMap { $0.isFinite ? $0 : nil } : nil
        let content = solve(subviews, cache, width ?? (w.least ? 0 : nil), height ?? (h.least ? 0 : nil)).content
        var cw = width ?? max(min(content.width, style.maxW ?? .infinity), style.minW ?? 0)
        if width == nil, let offeredW, cw > offeredW {
            cw = max(offeredW, style.minW ?? 0)
            let again = solve(subviews, cache, cw, height).content
            return CGSize(width: cw, height: height ?? max(min(again.height, style.maxH ?? .infinity), style.minH ?? 0))
        }
        if width == nil, height == nil {
            // The height for the width it settled on.
            let again = solve(subviews, cache, cw, nil).content
            return CGSize(width: cw, height: max(min(again.height, style.maxH ?? .infinity), style.minH ?? 0))
        }
        return CGSize(width: cw, height: height ?? max(min(content.height, style.maxH ?? .infinity), style.minH ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let solved = solve(subviews, cache, bounds.width, bounds.height)
        for (i, frame) in solved.frames.enumerated() where i < subviews.count {
            subviews[i].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                              proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}
