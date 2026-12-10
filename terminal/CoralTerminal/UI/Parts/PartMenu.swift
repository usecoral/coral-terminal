import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// One line of a node's menu (P2.3, docs/36 §9.1, Figma M1): `{ label, onPress, payload }` for the Part's own
/// handler, or `{ label, action, args }` for a named action of the host. The Part names the items; Coral draws the
/// menu, the system's own, so every menu looks and works the same and none can be restyled.
struct PartMenuItem: Identifiable, Equatable {
    let id: Int
    let label: String
    /// What picking it does; an item that does nothing is shown dimmed.
    let signal: PartSignal?
    var disabled = false
    var destructive = false

    /// More items than this and the rest are left out.
    static let limit = 20

    static func items(of node: PartNode) -> [PartMenuItem] {
        (node["menu"]?.array ?? []).prefix(limit).enumerated().compactMap { index, item in
            // Coral's own words (Allow, Deny) are never an item of a Part's menu (docs/36 §11.2).
            guard let label = item["label"]?.string, !label.isEmpty, PartCheck.trustWord(in: label) == nil else { return nil }
            var signal: PartSignal?
            if let name = item["onPress"]?.string, !name.isEmpty, name.count <= 64 {
                signal = .event(name, payload: item["payload"] ?? .null)
            } else if let action = PartAction(item["action"]) ?? PartAction(item) {
                // `action: { action, args }` as the guide's types say, or the action's name and args on the item.
                signal = .action(action)
            }
            return PartMenuItem(id: index, label: String(label.prefix(PartLimits.label)), signal: signal,
                                disabled: item["disabled"]?.bool == true || signal == nil, destructive: item["destructive"]?.bool == true)
        }
    }
}

/// A row of a list that can be reordered, as its own menu and keys see it (Figma M2, M3).
struct PartRow {
    let index: Int
    let count: Int
    /// Moves it one place: -1 up, 1 down.
    let move: (Int) -> Void
    /// On a board (K6): the lists beside this one it can be moved to, "Move to Doing".
    var lists: [Elsewhere] = []

    struct Elsewhere {
        let name: String
        let move: () -> Void
        var title: String { "Move to \(name)" }
    }

    var canMoveUp: Bool { index > 0 }
    var canMoveDown: Bool { index + 1 < count }
}

extension EnvironmentValues {
    /// Set by a reorder list on each of its rows, and on nothing inside them.
    @Entry var partRow: PartRow? = nil
}

/// The menu on a node: its own items, and for a row of a reorder list Move up and Move down, so nothing is
/// drag-only. One list serves right-click, the keyboard (⌃↵ on a focused row) and VoiceOver's actions.
struct PartMenu: ViewModifier {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.partRow) private var row
    @Environment(\.partMenus) private var menus

    func body(content: Content) -> some View {
        let items = PartMenuItem.items(of: node)
        if (items.isEmpty && row == nil) || !menus {
            content
        } else {
            // What is inside a row is not itself a row.
            content.environment(\.partRow, nil)
                .contextMenu { PartMenuList(items: items, row: row, host: host) }
                .accessibilityActions { PartMenuList(items: items, row: row, host: host) }
        }
    }
}

struct PartMenuList: View {
    let items: [PartMenuItem]
    let row: PartRow?
    let host: PartHost?

    var body: some View {
        ForEach(items) { item in
            Button(item.label, role: item.destructive ? .destructive : nil) {
                if let signal = item.signal { host?.activate(signal, .menu) }
            }
            .disabled(item.disabled)
        }
        if let row {
            if !items.isEmpty { Divider() }
            // On the first row Move up is dimmed, not hidden: the menu keeps its shape.
            Button("Move up") { row.move(-1) }.disabled(!row.canMoveUp)
            Button("Move down") { row.move(1) }.disabled(!row.canMoveDown)
            ForEach(Array(row.lists.enumerated()), id: \.offset) { _, list in
                Button(list.title) { list.move() }
            }
        }
    }
}

/// The same menu from the keyboard: AppKit's own, opened under the focused row.
@MainActor
enum PartKeyboardMenu {
    private final class Target: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func pick() { run() }
    }

    static func menu(items: [PartMenuItem], row: PartRow?, host: PartHost?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, enabled: Bool, _ run: @escaping () -> Void) {
            let target = Target(run)
            let item = NSMenuItem(title: title, action: #selector(Target.pick), keyEquivalent: "")
            item.target = target
            item.representedObject = target  // the menu keeps its targets alive
            item.isEnabled = enabled
            menu.addItem(item)
        }
        for item in items {
            add(item.label, enabled: !item.disabled) { if let signal = item.signal { host?.activate(signal, .menu) } }
        }
        if let row {
            if !items.isEmpty { menu.addItem(.separator()) }
            add("Move up", enabled: row.canMoveUp) { row.move(-1) }
            add("Move down", enabled: row.canMoveDown) { row.move(1) }
            for list in row.lists { add(list.title, enabled: true, list.move) }
        }
        return menu
    }

    /// Opens it at `anchor`, a view at the row's bottom left corner.
    static func open(_ menu: NSMenu, at anchor: NSView?) {
        guard let anchor, anchor.window != nil, !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: CGPoint(x: 12, y: 0), in: anchor)
    }
}

/// The views the keyboard's menu opens from, one per row, each of no size at its row's bottom left corner.
@MainActor
final class PartAnchors<ID: Hashable> {
    private final class Weak {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private var views: [ID: Weak] = [:]

    func set(_ view: NSView, for id: ID) {
        views = views.filter { $0.value.view != nil }
        views[id] = Weak(view)
    }

    subscript(id: ID) -> NSView? { views[id]?.view }
}

struct PartAnchor<ID: Hashable>: NSViewRepresentable {
    let id: ID
    let anchors: PartAnchors<ID>

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { anchors.set(view, for: id) }
}

extension EnvironmentValues {
    /// Whether a node's own `menu` opens on a right-click. Not in a pane's header (L8): there the right-click is
    /// Coral's own menu, with what Coral's row did by Coral's names, and no view's menu stands in its place.
    @Entry var partMenus = true
}
