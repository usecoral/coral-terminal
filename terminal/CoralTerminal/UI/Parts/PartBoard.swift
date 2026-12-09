import CoralKit
import CoralParts
import SwiftUI

/// Rows carried from one list to another (K6, a board's columns: docs/36 §9.1). A reorder list that names itself with
/// `list: "doing"` joins the mod area's board; a row of it can then be dragged into any other named list of the same
/// area, or moved there with ⌥← ⌥→, or by "Move to Doing" in its menu and VoiceOver's actions. The list it lands in
/// hears it with its own `reorder` handler: `{ key, fromList, toList, from, to }`, and the mod moves the row in its
/// state and draws again. Coral moves nothing by itself, as with `reorder` inside one list.
///
/// One board per mod area (`PartSurface`): a row never leaves the mod it belongs to, and no list of another mod hears
/// of it.
@MainActor
@Observable
final class PartBoard {
    /// A named list as it stands in the area: where it is and where its rows are, in the area's points.
    struct List: Equatable {
        var id: String
        /// What the menu and VoiceOver call it: the stack's `label`, else its `list`.
        var name: String
        var frame: CGRect
        var rows: [CGRect]
        var node: PartNode
        /// The list view that holds this name: one list a name in an area, the first to come.
        var owner: UUID = UUID()
    }

    /// A row being carried by the pointer.
    struct Carry: Equatable {
        var from: String
        var key: String
        var index: Int
        var row: PartNode
        /// Where the row stood when it was picked up. How far the pointer has gone since is `motion`'s, so a move
        /// redraws the carried card and nothing else.
        var frame: CGRect
        /// The other list it would land in, and where among that list's rows; nil while over its own.
        var target: String?
        var to = 0
    }

    @ObservationIgnored private(set) var lists: [String: List] = [:]
    /// The order lists stand in for ⌥← ⌥→: left to right, then top to bottom. Kept apart so a list's rows moving
    /// doesn't redraw every list.
    private(set) var order: [String] = []
    /// Which list view holds each name. Observed, so a list knows at once whether it is on the board.
    private(set) var owners: [String: UUID] = [:]
    /// Changes only when where the row would land changes.
    var carry: Carry?
    /// The pointer's way since the row was picked up: only the carried card reads it.
    let motion = Motion()
    /// A row just moved here from the keyboard while the area had it: the list it arrives in gives it the keyboard,
    /// in the next tree and within `arrivalWindow`, never later (a mod could otherwise draw that key any time and
    /// take the keyboard from a terminal).
    private(set) var arriving: (list: String, key: String, at: ContinuousClock.Instant)?
    static let arrivalWindow = Duration.seconds(1)
    /// The clock, for tests.
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

    @MainActor
    @Observable
    final class Motion {
        var offset = CGSize.zero
    }

    /// The most lists a board joins; past it a list is drawn as a plain reorder list.
    static let limit = 24

    static func id(of node: PartNode) -> String? {
        guard let id = node.text("list"), !id.isEmpty, id.utf8.count <= 64 else { return nil }
        return id
    }

    /// Puts the list on the board, or moves it. False when it can't join: another list of the area has its name, or
    /// the board is full; such a list is drawn as a plain reorder list.
    @discardableResult
    func set(_ list: List) -> Bool {
        if let holder = owners[list.id], holder != list.owner { return false }
        guard lists[list.id] != nil || lists.count < Self.limit else { return false }
        let moved = lists[list.id]?.frame.origin != list.frame.origin || lists[list.id] == nil
        lists[list.id] = list
        if owners[list.id] != list.owner { owners[list.id] = list.owner }
        if moved { sort() }
        return true
    }

    /// Takes the list off, when that view holds the name.
    func remove(_ id: String, owner: UUID) {
        guard owners[id] == owner else { return }
        owners[id] = nil
        lists[id] = nil
        sort()
        if carry?.from == id || carry?.target == id { carry = nil }
    }

    func holds(_ id: String, owner: UUID) -> Bool { owners[id] == owner }

    /// A row moved to `list` from the keyboard: it may take the keyboard when it shows there, soon.
    func expect(_ key: String, in list: String) {
        let at = now()
        arriving = (list, key, at)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.arrivalWindow)
            if let self, self.arriving?.at == at { self.arriving = nil }
        }
    }

    /// Whether the row with `key` that just showed in `list` takes the keyboard. Asked once: the answer clears it.
    func arrived(_ key: String, in list: String) -> Bool {
        guard let arriving, arriving.list == list, arriving.key == key else { return false }
        self.arriving = nil
        return now() - arriving.at <= Self.arrivalWindow
    }

    /// A new tree came: whatever was expected and isn't in it is not waited for.
    func treeChanged() {
        if let arriving, now() - arriving.at > Self.arrivalWindow { self.arriving = nil }
    }

    /// A list's name as the menu and VoiceOver say it: one plain line, never the words of Coral's own asks.
    static func name(_ said: String, id: String) -> String {
        let raw = said.isEmpty ? id : said
        let plain = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            ![.format, .control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        })).trimmingCharacters(in: .whitespaces)
        let cut = String(plain.prefix(60))
        return cut.isEmpty || PartCheck.trustWord(in: cut) != nil ? "another list" : cut
    }

    private func sort() {
        let next = lists.values.sorted {
            abs($0.frame.minX - $1.frame.minX) > 1 ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY
        }.map(\.id)
        if next != order { order = next }
    }

    /// The other list under `point` (the area's points), and where a row held there lands among its rows.
    func target(at point: CGPoint, from: String) -> (list: String, to: Int)? {
        guard let list = lists.values.first(where: { $0.id != from && $0.frame.contains(point) }) else { return nil }
        return (list.id, Self.landing(middle: point.y, rows: list.rows))
    }

    /// After every row whose middle is above it.
    static func landing(middle: CGFloat, rows: [CGRect]) -> Int {
        rows.filter { $0.midY < middle }.count
    }

    /// The list beside this one, `step` places along (-1 the one before, 1 the one after).
    func neighbor(of id: String, step: Int) -> List? {
        guard let index = order.firstIndex(of: id), order.indices.contains(index + step) else { return nil }
        return lists[order[index + step]]
    }

    /// What a move into `target` tells the host: that list's own handler, with where the row came from.
    static func signal(into target: PartNode, key: String, fromList: String, from: Int, to: Int) -> PartSignal? {
        guard let toList = id(of: target), toList != fromList, to >= 0, to <= target.children.count else { return nil }
        return PartReorderList.signal(for: target, moved: [
            "key": .string(key), "fromList": .string(fromList), "toList": .string(toList),
            "from": .number(Double(from)), "to": .number(Double(to)),
        ])
    }
}

extension EnvironmentValues {
    /// The mod area's board; nil outside one (a render of a single node).
    @Entry var partBoard: PartBoard? = nil
}

/// The carried row, drawn over the whole mod area so it can cross from one column to the next (a list clips what it
/// draws). Lifted as a card; under Reduce Motion it appears and goes with no lift.
struct PartBoardLayer: View {
    let board: PartBoard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Nothing at all while no row is carried: no element for VoiceOver to meet, no room taken.
        Group {
            if let carry = board.carry {
                PartNodeView(node: carry.row)
                    .frame(width: carry.frame.width, height: carry.frame.height, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 10).fill(Theme.liftedRow).shadow(color: Theme.cardShadow, radius: 12, y: 6)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
                    .rotationEffect(.degrees(reduceMotion || carry.target == nil ? 0 : 1.5))
                    .scaleEffect(reduceMotion ? 1 : 1.02)
                    .modifier(PartCarryOffset(motion: board.motion, origin: carry.frame.origin))
                    .transition(reduceMotion ? .identity : .scale(scale: 0.98, anchor: .center).combined(with: .opacity))
                    .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.2), value: carry.target)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: board.carry == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The carried card's place: read here alone, so a pointer move redraws the card and not the mod's tree.
private struct PartCarryOffset: ViewModifier {
    let motion: PartBoard.Motion
    let origin: CGPoint

    func body(content: Content) -> some View {
        content.offset(x: origin.x + motion.offset.width, y: origin.y + motion.offset.height)
    }
}
