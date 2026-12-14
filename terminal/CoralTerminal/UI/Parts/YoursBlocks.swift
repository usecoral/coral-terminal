import CoralKit
import CoralParts
import SwiftUI

// A view of the person's own as a block of the window's tree (plan P4.2 L3, docs/36 §10.1, Figma "Make it yours" U2
// and U3). Decided by the user, 2026-11-12: a person's own version of Coral feels native, not like a patch. So nothing
// of Coral's is drawn around a block: no card, no header, no tag, and no "Yours" anywhere ("it is meaningless and
// taking ui"). Coral clips the view to its cell and rounds the cell's corners. Pick mode names the block under the
// pointer, and the right-click menu opens with its name.

extension CoralLayout {
    /// Every block of the tree that holds a view of the person's own and every mod floating over it, each with what it
    /// is for. What the views' manager keeps a copy for (`PartsManager.holdBlocks`): hidden ones and a stack's other
    /// faces too.
    var blockPlaces: [PartPlace: JSONValue?] {
        var places: [PartPlace: JSONValue?] = [:]
        func walk(_ node: LayoutNode, _ path: [Int]) {
            if case .block(.yours(let view)) = node.kind {
                places[PartPlace(id: view.part, block: LayoutFrames.Block.key(id: node.id, path: path))] = view.props
            }
            for (index, child) in node.children.enumerated() { walk(child, path + [index]) }
        }
        walk(root, [])
        // A mod floating over a node (L10) runs as a block's copy does, held by its entry's id.
        for (_, float) in root.floats { places[float.place] = float.view.props }
        return places
    }
}

extension CoralLayout {
    /// The view's block at `path` as the manager knows it; nil when no view's block is there.
    func blockPlace(at path: [Int]) -> PartPlace? {
        var node = root
        for index in path {
            guard node.children.indices.contains(index) else { return nil }
            node = node.children[index]
        }
        guard case .block(.yours(let view)) = node.kind else { return nil }
        return PartPlace(id: view.part, block: LayoutFrames.Block.key(id: node.id, path: path))
    }
}

extension LayoutFrames.Block {
    var place: PartPlace { PartPlace(id: view.part, block: key) }
    var target: PickTarget { .block(id: view.part, key: key) }
}

/// One block of the window that holds a view of the person's own: the view's tree, edge to edge in the block's room.
struct YoursBlock: View {
    let block: LayoutFrames.Block
    let ui: WorkspaceUI
    let actions: CoralActions

    /// The cell's corners when its node says no `radius` (L6): the ones Coral's own cards have. The solver's own
    /// number (`LayoutFrames.Measures.corner`); a test holds the two together.
    static let radius = MainPane.radius

    var body: some View {
        let manager = PartsManager.shared
        let part = manager.parts[block.view.part]
        let name = part?.name ?? block.view.part
        let tree = manager.tree(at: block.place)
        Group {
            // The view never loaded, or this block's own copy never drew and the view says something is wrong (its
            // code may fail for this block's props alone): a line, not an empty cell.
            if part == nil {
                // Not here at all: nothing went wrong, it was never brought in.
                YoursMissing(name: name, ui: ui)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Theme.card)
            } else if part?.neverLoaded == true || (tree == nil && part?.problem != nil) {
                // Coral's own words, on Coral's own card: the block's paint (L6) is the file's and may leave them unread.
                YoursTrouble(name: name)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Theme.card)
            } else {
                PartSurface(tree: tree, host: manager.host(at: block.place, project: actions.workspace.selectedProjectID, window: ObjectIdentifier(ui)), name: name)
            }
        }
        .frame(width: block.frame.width, height: block.frame.height, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: block.radius, style: .continuous))
        .contentShape(.rect(cornerRadius: block.radius, style: .continuous))
        .contextMenu { YoursBlockMenu(block: block, name: name, ui: ui) }
        .pickTarget(block.target, name: name)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .modifier(YoursBlockShowing(block: block, actions: actions))
    }
}

/// A view's block in a layout that only shows behind the list and was never kept (L9, Figma Z2): its room, empty.
/// None of the view's code draws before the person says keep.
struct YoursBlockHeld: View {
    let block: LayoutFrames.Block

    var body: some View {
        RoundedRectangle(cornerRadius: block.radius, style: .continuous)
            .fill(Theme.overlay(0.04))
            .overlay(RoundedRectangle(cornerRadius: block.radius, style: .continuous).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
            .frame(width: block.frame.width, height: block.frame.height)
            .accessibilityElement()
            .accessibilityLabel("A mod's place, empty until the layout is kept")
    }
}

/// Tells the manager a block is on screen, and with what data: the open project, the theme and what the block is for.
private struct YoursBlockShowing: ViewModifier {
    let block: LayoutFrames.Block
    let actions: CoralActions

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let model = actions.workspace
        let place = block.place
        let data = PartData.snapshot(model, project: model.selectedProjectID, dark: colorScheme == .dark, slot: .window,
                                     props: block.view.props)
        content
            .onAppear {
                PartsManager.shared.setData(data, at: place, project: model.selectedProjectID)
                PartsManager.shared.appeared(place)
            }
            .onDisappear { PartsManager.shared.disappeared(place) }
            .onChange(of: data) { _, new in PartsManager.shared.setData(new, at: place, project: model.selectedProjectID) }
    }
}

/// What a right-click on a block offers: its name first, as the system's own menu says a section, then Change this…,
/// Move to and Remove from window. The menu is the system's, so no view draws or covers it.
struct YoursBlockMenu: View {
    let block: LayoutFrames.Block
    let name: String
    let ui: WorkspaceUI

    var body: some View {
        Section(name) {
            if PartsManager.shared.isAvailable {
                Button("Change this…") { ui.openAsk(.part(id: block.view.part, name: name), anchor: block.target) }
                if ui.canShare(mod: block.view.part) { Button("Share…") { ui.openShare(.mod(block.view.part), name: name) } }
            }
            Menu("Move to") {
                ForEach(ui.layout.slotsForViews, id: \.self) { slot in
                    Button(slot.title) { ui.removeYoursBlock(block, movingTo: slot) }
                }
            }
            Button("Remove from window") { ui.removeYoursBlock(block) }
        }
    }
}
