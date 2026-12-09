import Foundation

/// What a change to the person's layout is called in its toast (P3.7, docs/36 §14.2, Figma G4: "Deploys added to the
/// sidebar"), read off the layout before and the one after. One view added, moved or taken out is named; anything
/// else, or more than one thing, is "Layout changed". Pure, so it is tested.
enum LayoutChange {
    /// `name`: what to call a view, by its folder's name.
    static func words(from before: CoralLayout, to after: CoralLayout, name: (String) -> String) -> String {
        let was = Set(before.views.map(\.part)), now = Set(after.views.map(\.part))
        let added = now.subtracting(was), removed = was.subtracting(now)
        let moved = was.intersection(now).filter { before.slot(of: $0) != after.slot(of: $0) }
        // A view is named only when it is all that changed: a file that adds a clock and also rearranges Coral's own
        // pieces is not "Clock added".
        func same(_ a: CoralLayout, _ b: CoralLayout) -> Bool {
            var a = a, b = b
            a.name = ""
            b.name = ""
            return a == b
        }
        switch (added.count, removed.count, moved.count) {
        case (1, 0, 0):
            guard let id = added.first, let slot = after.slot(of: id), same(after.removing(id), before) else { break }
            return "\(name(id)) added to the \(slot.title.lowercased())"
        case (0, 1, 0):
            guard let id = removed.first, same(before.removing(id), after) else { break }
            return "\(name(id)) removed from the window"
        case (0, 0, 1):
            guard let id = moved.first, let slot = after.slot(of: id), same(before.removing(id), after.removing(id)) else { break }
            return "\(name(id)) moved to the \(slot.title.lowercased())"
        default:
            break
        }
        return "Layout changed"
    }
}
