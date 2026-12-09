import CoralKit
import CoralParts
import SwiftUI

/// Tabs on top's strip as Coral's own file (P4.6 (b), docs/36 §20): the row under the bar, drawn by the runner from
/// `Resources/Mods/coral-tab-strip`, read-only and signed with the app, with no visible change. The file says what the
/// row holds and in what order; Coral draws each piece from the live window (`TabStrip.pieces`), so what changes fast
/// (the open tab, the pointer, a drag, a rename, what has scrolled out of sight) never waits on a draw. The tabs
/// themselves are one block, the strip's own: the file can't leave out a tab, nor one that needs you. Where the file
/// can't draw (Release, no runner, the file failed, a tree without the tabs) the native strip shows, exactly as it was.
@MainActor
enum TabStripPiece {
    static let id = "coral-tab-strip"

    /// Each window's strip is a copy of its own (`<id>.b._tabstrip_<n>`), held only while the strip shows: no slot,
    /// pane or floating panel of the layout shares its name, its data or its presses (`CoralsOwnPiece`).
    static let copies = CoralsOwnPiece(id: id, prefix: "_tabstrip_")

    /// The person's edited copy (P4.6 c, docs/36 §10.5): `mods/coral-tab-strip-edited/`, which an agent makes by copying
    /// Coral's own. While it loads and its tree stands for the strip, the strip is drawn from it; its buttons are
    /// Coral's own clicks, whatever it says they press. "Back to Coral's tab bar" sets it aside.
    static let editedID = id + "-edited"
    static let edited = CoralsOwnPiece(id: editedID, prefix: "_tabstrip_", bundled: false)

    /// The file runs in this build: Coral's own copy from the bundle, loaded and not stopped.
    static func runs(_ manager: PartsManager = .shared) -> Bool { copies.runs(manager) }

    // MARK: The strip's own copy

    static func place(for ui: WorkspaceUI) -> PartPlace { copies.place(for: ui) }

    static func show(_ place: PartPlace, of piece: CoralsOwnPiece = copies, window: AnyHashable, data: JSONValue = .object([:]),
                     project: String?, manager: PartsManager = .shared) {
        piece.show(place, window: window, data: data, project: project, manager: manager)
    }

    /// The strip went: the last view of it ends its copy.
    static func hide(_ place: PartPlace, of piece: CoralsOwnPiece = copies, window: AnyHashable, manager: PartsManager = .shared) {
        piece.hide(place, window: window, manager: manager)
        if piece.shown[place.name] == nil { standing[place.name] = nil }
    }

    // MARK: What the file reads

    /// What the person's edited copy is given (P4.6 c), when its `mod.json` says `reads: ["workspace"]` (docs/39
    /// section 2: the card and the Mods line name it): `tabs`, the open project's tabs, each with its id, branch, agent
    /// and project, every word scrubbed and cut as a title is; no title and nothing the terminal shows. Worked out
    /// again only when one of those changes, so a status change draws nothing anew. Coral's own file gets nothing
    /// (`ownData`): no word of the window goes to it.
    static func data(_ model: any WorkspaceReading) -> JSONValue {
        let project = model.selectedProject?.name ?? ""
        let tabs = model.shown(model.tabs.filter { $0.projectID == model.selectedProjectID })
        let key = [project] + tabs.flatMap { [$0.id, $0.branch, $0.isAgent ? $0.agentName : ""] }
        if let known = lastData, known.key == key { return known.value }
        let value = JSONValue.object(["tabs": .array(tabs.map { tab in
            .object(["id": .string(tab.id), "branch": .string(CoralsOwnPiece.clip(tab.branch)),
                     "agent": .string(CoralsOwnPiece.clip(tab.isAgent ? tab.agentName : "")), "project": .string(CoralsOwnPiece.clip(project))])
        })])
        lastData = (key, value)
        return value
    }
    private static var lastData: (key: [String], value: JSONValue)?

    /// What Coral's own file is given: nothing, as in P4.6 (b). It names the row's pieces; each is drawn from the window.
    static let ownData: JSONValue = .object([:])

    /// What a piece's copy reads: Coral's own nothing; the edited copy the tabs only when it declares it reads the
    /// workspace, else the keys it is promised, empty.
    static func data(for piece: CoralsOwnPiece, model: any WorkspaceReading, manager: PartsManager = .shared) -> JSONValue {
        guard piece === edited else { return ownData }
        guard edited.readsWorkspace(manager) else { return .object(PartsManager.promised(editedID)) }
        return data(model)
    }

    /// What a file's tabs block says after each tab's title (`extra: [{ id, text }]`), by tab id, as `StripExtra` holds
    /// it: secrets taken out, one line, a few dozen scalars, and nothing that could pass for the tab's own state or an
    /// ask (that tab shows nothing). The first text for a tab wins.
    static func extras(_ tree: PartNode?) -> [String: String] {
        guard let tabs = tree?.children.first(where: { $0.type == CoralBlock.stripTabs.name }), case .array(let items)? = tabs["extra"] else { return [:] }
        var out: [String: String] = [:]
        var seen: Set<String> = []
        for case .object(let item) in items.prefix(200) {
            guard let id = item["id"]?.string, let text = item["text"]?.string, seen.insert(id).inserted else { continue }
            out[id] = StripExtra.shown(text)
        }
        return out
    }

    /// The strip's blocks, by name.
    static let blockNames: Set<String> = Set(CoralBlock.strip.map(\.name))

    /// One of the strip's own pieces, as a child of its row.
    enum Block: Hashable {
        case tabs
        case button(Press)
    }

    /// The strip's piece a node is: one of its blocks with its inputs right (the tabs' `extra` among them) and nothing
    /// else on it but `padding` (no paint, size or effect that could hide it) and no children. Nil for anything else.
    static func block(_ node: PartNode) -> Block? {
        guard blockNames.contains(node.type), node.children.isEmpty, let descriptor = CoralBlocks.catalog.block(node.type) else { return nil }
        var inputs = node
        inputs.props["padding"] = nil
        guard Set(inputs.props.keys).isSubset(of: descriptor.inputs.keys), descriptor.problems(with: inputs).isEmpty else { return nil }
        if node.type == CoralBlock.stripTabs.name { return .tabs }
        return Press(rawValue: node.text("kind") ?? "").map(Block.button)
    }

    /// Whether a tree can stand for the strip: a row of the strip's own pieces only, each drawn as the native one
    /// is, with the tabs once and "N more" (what scrolled out of sight, with its amber dot when one of those needs
    /// you) once, and no piece twice. So switching and needs you are on screen as they are natively, and nothing in
    /// the row can squeeze, cover or hide them. Any other tree and the native strip shows.
    static func complete(_ tree: PartNode?) -> Bool {
        guard let tree, tree.type == PartPrimitive.row.rawValue else { return false }
        let blocks = tree.children.map(block)
        guard blocks.allSatisfy({ $0 != nil }) else { return false }
        let found = blocks.compactMap { $0 }
        return found.count == Set(found).count && found.contains(.tabs) && found.contains(.button(.more))
    }

    /// Whether the window's copy shows the strip now: its tree is complete. Worked out once per draw of the copy, not
    /// on every pass of the strip. A tree a draw behind new data still stands: its pieces are the live window's.
    /// `data`: what the edited copy was last given, which its tree must have been drawn from, so a tree a draw behind
    /// a new branch never stands; nil for Coral's own, whose data never changes.
    static func stands(_ place: PartPlace, data: JSONValue? = nil, manager: PartsManager = .shared) -> Bool {
        guard let tree = manager.tree(at: place) else { return false }
        let draws = manager.drawCount[place.name] ?? 0
        if let known = standing[place.name], known.draws == draws, known.data == data { return known.stands }
        let stands = complete(tree) && (data.map { manager.drew(place, with: $0) } ?? true)
        standing[place.name] = (draws, data, stands)
        return stands
    }
    private static var standing: [String: (draws: Int, data: JSONValue?, stands: Bool)] = [:]

    // MARK: Back to Coral's tab bar

    /// Whether the window's strip is drawn from the person's edited copy now: what "Back to Coral's tab bar" offers
    /// itself on, in the menu and in ⌘K alike.
    static func editedInUse(_ ui: WorkspaceUI, model: any WorkspaceReading, manager: PartsManager = .shared) -> Bool {
        ui.layout.hasTabStrip && edited.runs(manager)
            && stands(edited.place(for: ui), data: data(for: edited, model: model, manager: manager), manager: manager)
    }

    /// "Back to Coral's tab bar" (D14.4) and the way home (⌃⌥⇧Esc): the edited copy is set aside, never deleted
    /// (`mods/coral-tab-strip-edited.previous`, docs/36 §10.5), and Coral's own strip shows again. Nil when there was
    /// none; else what brings it back (the Undo), while nothing has taken its name since.
    @discardableResult
    static func setEditedAside(manager: PartsManager = .shared) -> (() -> Bool)? {
        // Whatever state it is in, loaded or broken: the way home never depends on the copy working.
        guard PartFiles.setModAside(editedID, in: manager.folder) else { return nil }
        manager.scan()
        return {
            guard PartFiles.bringModBack(editedID, in: manager.folder) else { return false }
            manager.scan()
            return true
        }
    }

    // MARK: Presses

    /// What a press on one of the strip's buttons asks for, by its action: `strip.project`, `strip.home`, `strip.more`,
    /// `strip.away`, `strip.new`. A tab's and a group's own clicks stay the strip's (with their double-click, drag and
    /// drop), so they have no action here.
    enum Press: String, CaseIterable, Equatable {
        case project, home, more, away, new

        init?(_ action: PartAction) {
            guard action.action.hasPrefix("strip."), let press = Press(rawValue: String(action.action.dropFirst(6))) else { return nil }
            self = press
        }

        var action: String { "strip.\(rawValue)" }

        /// Runs it as Coral's own click on the native strip does: one code for both. A button the strip doesn't show
        /// now (no project open, nothing out of sight or put away) does nothing.
        @MainActor func run(actions: CoralActions, ui: WorkspaceUI) {
            let model = actions.workspace
            switch self {
            case .project:
                guard model.selectedProject != nil else { return }
                ui.toggleTopMenu(.switcher, selection: TopBar.projectRow(model))
            case .home:
                ui.closeOverlays(refocus: false)
                actions.perform(.overview)
                ui.takeListKeys(.tabs)
            case .more:
                guard !ui.stripHidden.isEmpty else { return }
                ui.toggleTopMenu(.moreTabs)
            case .away:
                guard !model.putAway(in: model.selectedProjectID).isEmpty else { return }
                ui.toggleTopMenu(.putAway)
            case .new:
                ui.closeOverlays(refocus: false)
                ui.releaseListKeys()
                ui.toggleComposer(model: model)
            }
        }
    }

    /// A press from a view, taken here only when it is Coral's own file's (the bundled mod, never a person's folder or
    /// an edited copy), from the copy of a strip that shows now, and one of the strip's: `perform` runs it in that
    /// strip's window. True: taken. Anything else goes on to the rules every view's press is held to, where no
    /// `strip.*` action exists (docs/39 section 3).
    // TODO(P4.6 (c)): an edited copy (`coral-tab-strip-edited`) gets its own strip's presses the same way, from its
    // own copy only; until then they are refused, and its tabs' clicks are the strip's own.
    static func run(_ action: PartAction, view: String, copy: String, manager: PartsManager = .shared,
                    perform: (Press, _ window: AnyHashable) -> Void) -> Bool {
        guard let window = copies.window(view: view, copy: copy, manager: manager), let press = Press(action) else { return false }
        perform(press, window)
        return true
    }

    /// The app's `perform`: in the window the strip shows in, and only while it does.
    static func performInWindow(_ press: Press, window: AnyHashable) {
        guard let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == window }),
              controller.ui.layout.hasTabStrip else { return }
        press.run(actions: controller.actions, ui: controller.ui)
    }
}

/// Tells the manager a window's strip shows: the copy of the file it is drawn from now (Coral's own, or the person's
/// edited one, by the place's id) is held, drawn and pressed only while it does, and only while that file runs
/// (`active`; never in Release), with the data it reads. A change of file ends the old copy and holds the new one.
struct TabStripPieceShowing: ViewModifier {
    let active: Bool
    let place: PartPlace
    let data: JSONValue
    let project: String?
    let window: AnyHashable

    private struct Held: Equatable {
        let active: Bool
        let place: PartPlace
    }

    private static func piece(of place: PartPlace) -> CoralsOwnPiece { place.id == TabStripPiece.editedID ? TabStripPiece.edited : TabStripPiece.copies }

    func body(content: Content) -> some View {
        content
            .onAppear { if active { show(place) } }
            .onDisappear { if active { hide(place) } }
            // Which copy is held, as one change: the file starting or stopping and the file changing never hold one twice.
            .onChange(of: Held(active: active, place: place)) { old, new in
                if old.active { hide(old.place) }
                if new.active { show(new.place) }
            }
            .onChange(of: data) { _, new in if active { PartsManager.shared.setData(new, at: place, project: project) } }
            .onChange(of: project) { _, new in if active { PartsManager.shared.setData(data, at: place, project: new) } }
    }

    private func show(_ place: PartPlace) {
        TabStripPiece.show(place, of: Self.piece(of: place), window: window, data: data, project: project)
    }

    private func hide(_ place: PartPlace) { TabStripPiece.hide(place, of: Self.piece(of: place), window: window) }
}
