import AppKit
import SwiftUI

/// The sidebar's split between the project's list and the Projects list (option E): the Projects area's
/// height, dragged on the divider and kept for next time, and whether Projects is folded.
@MainActor
@Observable
final class SidebarSplitState {
    /// The height last dragged to; nil until the first drag (the list then fits, up to a third).
    var storedHeight: CGFloat?
    var folded: Bool
    @ObservationIgnored private let defaults: UserDefaults

    private static let heightKey = "CoralTerminalProjectsHeight"
    private static let foldedKey = "CoralTerminalProjectsFolded"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.double(forKey: Self.heightKey)
        storedHeight = stored > 0 ? stored : nil
        folded = defaults.bool(forKey: Self.foldedKey)
    }

    func save(height: CGFloat) {
        storedHeight = height
        defaults.set(Double(height), forKey: Self.heightKey)
    }

    func setFolded(_ folded: Bool) {
        self.folded = folded
        defaults.set(folded, forKey: Self.foldedKey)
    }
}

enum SidebarSplit {
    static let headerHeight: CGFloat = 30
    static let rowHeight: CGFloat = 28
    static let dividerHeight: CGFloat = 9
    /// The project's own list never gets less than this.
    static let minListHeight: CGFloat = 120

    /// The Projects area's height (header included): what was dragged to, or before any drag the whole list up
    /// to a third of the room; never under the header plus two rows, never taller than the whole list, and
    /// never leaving the project's list under `minListHeight`. Folded: the header only.
    /// `room` is the column's height below the pinned top (header, New agent, Overview).
    static func projectsHeight(stored: CGFloat?, folded: Bool, room: CGFloat, listHeight: CGFloat) -> CGFloat {
        if folded { return headerHeight }
        let full = headerHeight + listHeight
        let least = min(full, headerHeight + 2 * rowHeight)
        let most = max(least, room - minListHeight - dividerHeight)
        let wanted = stored ?? min(full, room / 3)
        return min(max(wanted, least), min(most, full))
    }

    /// A divider drag let go this far under the smallest height folds Projects instead.
    static let foldOvershoot: CGFloat = 24

    /// Needs-you rows wholly above and below the visible part of the list, nearest first.
    static func offscreen(_ frames: [String: CGRect], in viewport: CGRect,
                          margin: CGFloat = 6) -> (above: [String], below: [String]) {
        var above: [(String, CGFloat)] = []
        var below: [(String, CGFloat)] = []
        for (id, frame) in frames {
            if frame.maxY <= viewport.minY + margin { above.append((id, frame.maxY)) }
            else if frame.minY >= viewport.maxY - margin { below.append((id, frame.minY)) }
        }
        return (above.sorted { $0.1 > $1.1 }.map(\.0), below.sorted { $0.1 < $1.1 }.map(\.0))
    }

    /// The group whose header has scrolled above the list's top, and how far the next header pushes its pinned
    /// copy up (0 or less). `headers` are in list order, frames in the same space as `top`.
    static func sticky(headers: [(id: String, frame: CGRect)], top: CGFloat,
                       height: CGFloat) -> (id: String, offset: CGFloat)? {
        var current: Int?
        for (i, header) in headers.enumerated() where header.frame.minY < top - 1 { current = i }
        guard let i = current else { return nil }
        guard i + 1 < headers.count else { return (headers[i].id, 0) }
        return (headers[i].id, min(0, headers[i + 1].frame.minY - top - height))
    }
}
