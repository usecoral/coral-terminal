import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// A stack whose rows a person can put in another order (P2.3, docs/36 §9.1, Figma M2 and M3): `reorder: "name"` (the
/// Part's own handler) or `reorder: { action, args }`. Coral does the drag and the keys; the Part only hears which
/// row moved and where (`{ key, from, to }`), and draws the new order itself.
///
/// By pointer: the row lifts as a card and a coral line with a ring opens where it will land. By keyboard, with a row
/// focused: ↑ ↓ walk the rows, ⌥↑ ⌥↓ move the row, ⌃↵ opens its menu, which holds Move up and Move down too. So
/// nothing is drag-only, and VoiceOver has the same two as the row's actions.
struct PartReorderList: View {
    let node: PartNode

    @Environment(\.partHost) private var host
    @Environment(\.partFieldFocus) private var innerFocus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: PartChild.ID?
    /// Each row's place in the list.
    @State private var frames: [PartChild.ID: CGRect] = [:]
    /// Where the keyboard's menu opens from, per row.
    @State private var anchors = PartAnchors<PartChild.ID>()
    @State private var drag: Drag?
    /// Esc was pressed mid-drag: the rest of this drag moves nothing.
    @State private var cancelled = false
    @Environment(\.partBoard) private var board
    /// The list in the mod area's points, for the board.
    @State private var area = CGRect.zero
    /// This list view, as the board tells which view holds a name.
    @State private var token = UUID()
    /// The name this view put on the board last, taken off when the name changes.
    @State private var registered: String?

    struct Drag: Equatable {
        var id: PartChild.ID
        var from: Int
        /// Where it would land among the other rows.
        var to: Int
        /// The rows as they stood when it was picked up: the list changes shape under the pointer.
        var frames: [CGRect]
        var offset: CGFloat
    }

    private static let space = "PartReorderList"
    /// The landing line's own height (Figma M2).
    static let lineHeight: CGFloat = 22

    /// Whether a node is such a list: a stack with `reorder` and a key on every child, so each row can be named.
    static func applies(to node: PartNode) -> Bool {
        guard node["reorder"] != nil, Set(node.children.compactMap(\.key)).count == node.children.count else { return false }
        // A board's list may be empty: an empty column still takes a card (K6).
        return !node.children.isEmpty || PartBoard.id(of: node) != nil
    }

    /// The least height of an empty board list: room to drop a row into.
    static let emptyHeight: CGFloat = 44

    /// What a move tells the host, or nil when it moves nothing.
    static func signal(for node: PartNode, key: String, from: Int, to: Int) -> PartSignal? {
        guard from != to, node.children.indices.contains(from), node.children.indices.contains(to) else { return nil }
        var moved: [String: JSONValue] = ["key": .string(key), "from": .number(Double(from)), "to": .number(Double(to))]
        // A list of a board says which it is, so one handler can serve every column (K6).
        if let list = PartBoard.id(of: node) { moved.merge(["fromList": .string(list), "toList": .string(list)]) { $1 } }
        return signal(for: node, moved: moved)
    }

    /// The list's own handler or named action, with what moved.
    static func signal(for node: PartNode, moved: [String: JSONValue]) -> PartSignal? {
        if let name = node.text("reorder"), !name.isEmpty, name.count <= 64 { return .event(name, payload: .object(moved)) }
        guard let action = PartAction(node["reorder"]) else { return nil }
        let named = PartAction(action.action, args: action.args.merging(moved) { _, new in new })
        // A move may come from a key (⌥↑, ⌥↓) or the end of a drag, not a press on something that says what it
        // does: a header's commands for its tab (L8) are never the action of one.
        // Nor the commands of a layout's menu or notices (L11).
        // Nor a power: a key never runs a command or a refresh (P2.8 review).
        let commands = Set(TerminalMenuAction.actions + NoticeAction.actions).union(PartsManager.powerActions)
        return commands.contains(named.action) ? nil : .action(named)
    }

    /// Where a row held with its middle at `middle` lands among the others: after every other row whose own middle
    /// is above it.
    static func landing(of from: Int, middle: CGFloat, frames: [CGRect]) -> Int {
        frames.indices.filter { $0 != from && frames[$0].midY < middle }.count
    }

    /// The board this list is on: a named list in a mod area that has one.
    private var joined: PartBoard? {
        guard let board, let id = PartBoard.id(of: node), board.holds(id, owner: token) else { return nil }
        return board
    }
    private var listID: String { PartBoard.id(of: node) ?? "" }
    /// This list's row is being carried over another list.
    private var away: Bool { joined?.carry.map { $0.from == listID && $0.target != nil } ?? false }
    /// Another list's row would land here, at this place.
    private var incoming: Int? {
        guard let carry = joined?.carry, carry.target == listID, carry.from != listID else { return nil }
        return carry.to
    }

    var body: some View {
        let rows = PartChild.children(of: node)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: node.horizontalAlignment, spacing: node.gap) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if let drag, !away, drag.to == index - (index > drag.from ? 1 : 0), drag.id != row.id { PartDropLine() }
                    if incoming == index { PartDropLine() }
                    // The dragged row stays in the tree, with no height and unseen: its gesture lives in it.
                    rowView(row, index: index, count: rows.count)
                        .frame(height: drag?.id == row.id ? 0 : nil, alignment: .top)
                        .opacity(drag?.id == row.id ? 0 : 1)
                        .accessibilityHidden(drag?.id == row.id)
                }
                if let drag, !away, drag.to == rows.count - 1 { PartDropLine() }
                if let incoming, incoming >= rows.count { PartDropLine() }
            }
            .coordinateSpace(.named(Self.space))
            .overlay(alignment: .topLeading) {
                // On a board the carried row is drawn over the whole area (`PartBoardLayer`), so it can cross columns.
                if joined == nil, let drag, let row = rows.first(where: { $0.id == drag.id }), drag.frames.indices.contains(drag.from) {
                    let frame = drag.frames[drag.from]
                    PartNodeView(node: row.node)
                        .frame(width: frame.width, height: frame.height, alignment: .leading)
                        .background {
                            RoundedRectangle(cornerRadius: 10).fill(Theme.liftedRow).shadow(color: Theme.cardShadow, radius: 12, y: 6)
                        }
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
                        .offset(y: frame.minY + drag.offset)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            if focused != nil { hints.transition(.opacity) }
        }
        // The list a carried row would land in: a coral edge around it, with the line where it lands.
        .overlay {
            if incoming != nil {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.coral, lineWidth: 1.5).padding(-4)
                    .allowsHitTesting(false).accessibilityHidden(true).transition(.opacity)
            }
        }
        .animation(reduceMotion ? Motion.hover : .easeOut(duration: 0.18), value: drag?.to)
        .animation(reduceMotion ? Motion.hover : .easeOut(duration: 0.18), value: incoming)
        .animation(reduceMotion ? Motion.hover : .easeOut(duration: 0.14), value: drag?.id)
        .animation(Motion.hover, value: focused != nil)
        .animation(reduceMotion ? Motion.hover : .easeOut(duration: 0.16), value: rows.map(\.id))
        .onKeyPress(phases: [.down, .repeat]) { press in key(press, rows: rows) }
        .onChange(of: focused != nil) { _, has in innerFocus?.has = has }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PartSurface.space)) } action: { area = $0; tellBoard() }
        .onChange(of: frames) { tellBoard() }
        .onChange(of: node) { tellBoard() }
        .frame(minHeight: rows.isEmpty ? Self.emptyHeight : nil, alignment: .top)
        .onChange(of: rows.map(\.id), initial: true) { arrive(rows) }
        .onDisappear { if let registered { board?.remove(registered, owner: token) } }
        .modifier(PartGroup(node: node))
    }

    /// Where this list and its rows are, for the board.
    private func tellBoard() {
        guard let board else { return }
        let id = PartBoard.id(of: node)
        // Renamed, or no longer named: the old name comes off.
        if let registered, registered != id {
            board.remove(registered, owner: token)
            self.registered = nil
        }
        guard let id, Self.applies(to: node) else { return }
        let ids = PartChild.children(of: node).map(\.id)
        // The rows' frames are in the rows' own stack's points, which starts at the list's top left.
        let rows = ids.map { (frames[$0] ?? .zero).offsetBy(dx: area.minX, dy: area.minY) }
        // What the menu and VoiceOver call it ("Move to Doing").
        let name = PartBoard.name(node.label("label"), id: id)
        if board.set(.init(id: id, name: name, frame: area, rows: rows, node: node, owner: token)) { registered = id }
    }

    /// A row moved here from the keyboard takes the keyboard when it shows: in the next tree only, within a second.
    private func arrive(_ rows: [PartChild]) {
        board?.treeChanged()
        guard let joined, let row = rows.first(where: { $0.node.key.map { joined.arrived($0, in: listID) } == true }) else { return }
        innerFocus?.has = true
        focused = row.id
    }

    private func rowView(_ row: PartChild, index: Int, count: Int) -> some View {
        PartNodeView(node: row.node)
            .environment(\.partRow, PartRow(index: index, count: count, move: { move(row, from: index, by: $0, count: count) },
                                            lists: sideways(row, index: index)))
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .focusable()
            .focusEffectDisabled()
            .focused($focused, equals: row.id)
            .overlay {
                // The ring is a shape, 2 pt of coral: about 6:1 on the pane.
                if focused == row.id {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral, lineWidth: 2).padding(.horizontal, 3).padding(.vertical, 2)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[row.id] = $0 }
            .background(alignment: .bottomLeading) { PartAnchor(id: row.id, anchors: anchors).frame(width: 0, height: 0) }
            .simultaneousGesture(TapGesture().onEnded {
                innerFocus?.has = true
                focused = row.id
            })
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    guard !cancelled else { return }
                    if drag == nil {
                        // The list takes the keyboard for the drag, so Esc is heard.
                        innerFocus?.has = true
                        focused = row.id
                    }
                    let ids = PartChild.children(of: node).map(\.id)
                    var now = drag ?? Drag(id: row.id, from: index, to: index, frames: ids.map { frames[$0] ?? .zero }, offset: 0)
                    guard now.frames.indices.contains(now.from) else { return }
                    now.offset = value.translation.height
                    now.to = Self.landing(of: now.from, middle: now.frames[now.from].midY + now.offset, frames: now.frames)
                    drag = now
                    carry(row, drag: now, value: value)
                }
                .onEnded { _ in
                    defer { cancelled = false }
                    let carried = joined?.carry
                    joined?.carry = nil
                    guard let done = drag, !cancelled else { return }
                    drag = nil
                    guard let key = row.node.key else { return }
                    if let carried, let target = carried.target, let list = joined?.lists[target] {
                        if let signal = PartBoard.signal(into: list.node, key: key, fromList: listID, from: done.from, to: carried.to) {
                            host?.activate(signal, .press)
                            announce(row.node, at: carried.to, of: list.node.children.count + 1, in: list.name)
                        }
                    } else if let signal = Self.signal(for: node, key: key, from: done.from, to: done.to) {
                        host?.activate(signal, .press)
                        announce(row.node, at: done.to, of: count)
                    }
                })
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
    }

    /// Tells the board where the carried row is, and which other list it is over.
    private func carry(_ row: PartChild, drag: Drag, value: DragGesture.Value) {
        guard let joined, let key = row.node.key, drag.frames.indices.contains(drag.from) else { return }
        let start = drag.frames[drag.from].offsetBy(dx: area.minX, dy: area.minY)
        let point = CGPoint(x: area.minX + value.location.x, y: area.minY + value.location.y)
        let over = joined.target(at: point, from: listID)
        joined.motion.offset = value.translation
        var carry = joined.carry ?? .init(from: listID, key: key, index: drag.from, row: row.node, frame: start)
        carry.target = over?.list
        carry.to = over?.to ?? 0
        // Written only when where it would land changes: every list reads it.
        if carry != joined.carry { joined.carry = carry }
    }

    /// "Move to Doing" for the lists either side, when this list is on a board.
    private func sideways(_ row: PartChild, index: Int) -> [PartRow.Elsewhere] {
        guard let joined else { return [] }
        return [-1, 1].compactMap { step in
            guard let list = joined.neighbor(of: listID, step: step) else { return nil }
            return PartRow.Elsewhere(name: list.name) { moveAcross(row, from: index, by: step) }
        }
    }

    /// The row to the list before or after this one, at the same place or that list's end.
    private func moveAcross(_ row: PartChild, from index: Int, by step: Int) {
        guard let joined, let key = row.node.key, let list = joined.neighbor(of: listID, step: step) else { return }
        let to = min(index, list.node.children.count)
        guard let signal = PartBoard.signal(into: list.node, key: key, fromList: listID, from: index, to: to) else { return }
        // The row takes the keyboard where it lands only when this list had it (a key, not VoiceOver or a menu from
        // somewhere else), and only soon.
        if focused != nil { joined.expect(key, in: list.id) }
        host?.activate(signal, .key)
        announce(row.node, at: to, of: list.node.children.count + 1, in: list.name)
    }

    /// "⌥↑ move up  ⌥↓ move down  ⌃↵ menu", only while a row has the keyboard: without it nobody finds the keys. On a
    /// board with a list beside it, "⌥← ⌥→ other list" too.
    private var hints: some View {
        HStack(spacing: 6) {
            Keycap("⌥↑")
            Text("move up").padding(.trailing, 6)
            Keycap("⌥↓")
            Text("move down").padding(.trailing, 6)
            if joined.map({ $0.order.count > 1 }) == true {
                Keycap("⌥←")
                Keycap("⌥→")
                Text("other list").padding(.trailing, 6)
            }
            Keycap("⌃↵")
            Text("menu")
        }
        .font(TypeScale.small)
        .foregroundStyle(Theme.textSecondary)
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func key(_ press: KeyPress, rows: [PartChild]) -> KeyPress.Result {
        if press.key == .escape, drag != nil {
            // Esc puts it back, and the rest of this drag moves nothing.
            cancelled = true
            drag = nil
            joined?.carry = nil
            return .handled
        }
        guard let id = focused, let index = rows.firstIndex(where: { $0.id == id }) else { return .ignored }
        let chord = press.modifiers.intersection([.command, .control, .option, .shift])
        switch (press.key, chord) {
        case (.upArrow, []), (.downArrow, []):
            let next = index + (press.key == .upArrow ? -1 : 1)
            if rows.indices.contains(next) { focused = rows[next].id }
            return .handled
        case (.upArrow, .option), (.downArrow, .option):
            move(rows[index], from: index, by: press.key == .upArrow ? -1 : 1, count: rows.count)
            return .handled
        case (.leftArrow, .option), (.rightArrow, .option):
            guard joined != nil else { return .ignored }
            moveAcross(rows[index], from: index, by: press.key == .leftArrow ? -1 : 1)
            return .handled
        case (.return, .control):
            let row = PartRow(index: index, count: rows.count, move: { move(rows[index], from: index, by: $0, count: rows.count) },
                              lists: sideways(rows[index], index: index))
            let menu = PartKeyboardMenu.menu(items: PartMenuItem.items(of: rows[index].node), row: row, host: host)
            PartKeyboardMenu.open(menu, at: anchors[id])
            return .handled
        default:
            return .ignored
        }
    }

    private func move(_ row: PartChild, from index: Int, by step: Int, count: Int) {
        guard let key = row.node.key, let signal = Self.signal(for: node, key: key, from: index, to: index + step) else { return }
        host?.activate(signal, .key)
        announce(row.node, at: index + step, of: count)
    }

    /// "Fix flaky auth test, moved to 2 of 4", or "…, moved to Doing, 2 of 4".
    private func announce(_ row: PartNode, at index: Int, of count: Int, in list: String? = nil) {
        let place = list.map { "\($0), " } ?? ""
        AccessibilityNotification.Announcement("\(Self.name(of: row)), moved to \(place)\(index + 1) of \(count)").post()
    }

    /// What a row is called: its own label, else the first words in it.
    static func name(of row: PartNode) -> String {
        let label = row.label("label")
        if !label.isEmpty { return label }
        if row.type == PartPrimitive.text.rawValue, let text = row.text("text"), !text.isEmpty { return String(text.prefix(PartLimits.label)) }
        for child in row.children {
            let name = name(of: child)
            if name != "Row" { return name }
        }
        return "Row"
    }
}

/// Where a dragged row will land: a ring and a line, a shape and not a color alone.
private struct PartDropLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle().strokeBorder(Theme.coral, lineWidth: 1.5).frame(width: 7, height: 7)
            RoundedRectangle(cornerRadius: 1).fill(Theme.coral).frame(height: 2)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: PartReorderList.lineHeight)
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}
