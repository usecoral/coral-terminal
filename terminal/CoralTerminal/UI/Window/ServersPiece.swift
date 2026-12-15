import CoralKit
import CoralParts
import SwiftUI

/// Running servers as Coral's own file (P4.6 (b), docs/36 §20): the list under the bar's Servers button, drawn by the
/// runner from `Resources/Mods/servers`, read-only and signed with the app, with no visible change. Coral keeps the
/// card, the keys (↑ ↓ ↵ Esc go through `TopBar.rows` and `TopBar.open` as before) and what each press does. Where the
/// file can't draw (Release, no runner, the file failed) the native list shows, exactly as it was.
@MainActor
enum ServersPiece {
    static let id = "coral-servers"

    /// Each window's open list is a copy of its own (`<id>.b._servers_<n>`), held only while the list is open: no
    /// slot, pane or floating panel of the layout shares its name, its data or its presses (`CoralsOwnPiece`).
    static let copies = CoralsOwnPiece(id: id, prefix: "_servers_")

    /// The person's edited copy (P4.6 c): `mods/coral-servers-edited/`. While it loads the list is drawn from it. Its
    /// rows and filter are Coral's own clicks; its Stop, Start and Open only bring up Coral's confirm card naming the
    /// server, and run on the person's yes there (docs/39, the server rule).
    static let editedID = id + "-edited"
    static let edited = CoralsOwnPiece(id: editedID, prefix: "_servers_", bundled: false)

    /// The file runs in this build: Coral's own copy from the bundle, loaded and not stopped.
    static func runs(_ manager: PartsManager = .shared) -> Bool { copies.runs(manager) }

    /// Which file the list is drawn from now: the person's edited copy when it runs, else Coral's own; nil for none.
    static func source(_ manager: PartsManager = .shared) -> CoralsOwnPiece? {
        edited.runs(manager) ? edited : copies.runs(manager) ? copies : nil
    }

    // MARK: The menu's own copy

    static func place(for ui: WorkspaceUI, of piece: CoralsOwnPiece = copies) -> PartPlace { piece.place(for: ui) }

    static func show(_ place: PartPlace, of piece: CoralsOwnPiece = copies, window: AnyHashable, data: JSONValue, project: String?,
                     manager: PartsManager = .shared) {
        piece.show(place, window: window, data: data, project: project, manager: manager)
    }

    /// The list closed: its copy ends, with its data.
    static func hide(_ place: PartPlace, of piece: CoralsOwnPiece = copies, window: AnyHashable, manager: PartsManager = .shared) {
        piece.hide(place, window: window, manager: manager)
    }

    /// The rows' keys in the order the tree draws them.
    static func rowKeys(_ tree: PartNode?) -> [String] {
        guard let tree else { return [] }
        if tree.type == CoralBlock.menuRow.name { return tree.key.map { [$0] } ?? [] }
        return tree.children.flatMap(rowKeys)
    }

    // MARK: What the file reads

    /// What Coral's servers piece is given: the free data any view gets, and in `servers` the list as the native one
    /// draws it. Every word in it is the process's or the project's own, scrubbed and cut as a title is.
    static func data(_ model: any WorkspaceReading, ui: WorkspaceUI, dark: Bool) -> JSONValue {
        guard case .object(var data) = PartData.snapshot(model, project: model.selectedProjectID, dark: dark, slot: .topbar) else {
            return PartData.empty
        }
        data["servers"] = .object([
            "only": .bool(ui.serversThisProjectOnly),
            "project": .string(CoralsOwnPiece.clip(model.selectedProject?.name ?? "")),
            "groups": .array(TopBar.serverGroups(model: model, ui: ui).map(group)),
        ])
        return .object(data)
    }

    /// What a piece's copy reads: Coral's own the list; the person's edited copy the list only when its `mod.json` says
    /// `reads: ["workspace"]` (docs/39 section 2), else the keys it is promised, empty.
    static func data(for piece: CoralsOwnPiece, model: any WorkspaceReading, ui: WorkspaceUI, dark: Bool, manager: PartsManager = .shared) -> JSONValue {
        guard piece === edited, !edited.readsWorkspace(manager) else { return data(model, ui: ui, dark: dark) }
        guard case .object(var empty) = PartData.empty else { return PartData.empty }
        for (key, value) in PartsManager.promised(editedID) { empty[key] = value }
        return .object(empty)
    }

    /// The piece a copy is of, by its place.
    static func piece(of place: PartPlace) -> CoralsOwnPiece { place.id == editedID ? edited : copies }

    static func group(_ group: ServerGroup) -> JSONValue {
        .object(["id": .string(group.project.id), "name": .string(CoralsOwnPiece.clip(group.project.name)), "color": .string(group.project.color.hexText),
                 "servers": .array(group.servers.map(server))])
    }

    static func server(_ server: ServerItem) -> JSONValue {
        var shown = server
        shown.label = CoralsOwnPiece.clip(server.label)
        shown.owner = CoralsOwnPiece.clip(server.owner)
        let kind = server.job != nil ? "job" : server.tabID.isEmpty ? "outside" : "tab"
        return .object([
            "id": .string(server.id), "port": .string(CoralsOwnPiece.clip(server.port)), "label": .string(shown.label), "owner": .string(shown.owner),
            "line": .string(ServerRow.line(shown)), "stopped": .bool(server.stopped), "kind": .string(kind),
            "controls": .bool(server.pid != nil || server.stopped),
        ])
    }


    // MARK: Presses

    /// What a press in the list asks for, by its action: `server.open`, `server.stop`, `server.start` (`{ server }`),
    /// `servers.row` (a click on a row) and `servers.filter` ("core-api only").
    enum Press: Equatable {
        case open(String), preview(String), stop(String), start(String), row(String)
        case filter

        init?(_ action: PartAction) {
            let server = action.args["server"]?.string
            switch (action.action, server) {
            case ("server.open", let id?): self = .open(id)
            case ("server.preview", let id?): self = .preview(id)
            case ("server.stop", let id?): self = .stop(id)
            case ("server.start", let id?): self = .start(id)
            case ("servers.row", let id?): self = .row(id)
            case ("servers.filter", _): self = .filter
            default: return nil
            }
        }

        /// A click on a row opens its tab: the list's own, with no card.
        var isRow: Bool { if case .row = self { true } else { false } }

        var server: String? {
            switch self {
            case .open(let id), .preview(let id), .stop(let id), .start(let id), .row(let id): id
            case .filter: nil
            }
        }

        /// Runs it as Coral's own click on the native list does. A server no longer in the list is left alone.
        @MainActor func run(actions: CoralActions, ui: WorkspaceUI) {
            let found = server.flatMap { id in TopBar.serverGroups(model: actions.workspace, ui: ui).lazy.flatMap(\.servers).first { $0.id == id } }
            switch self {
            case .open(let id):
                guard found != nil else { return }
                actions.perform(.serverOpen(id))
            case .preview(let id):
                guard found != nil else { return }
                actions.perform(.serverPreview(id))
            case .stop(let id):
                guard let found else { return }
                if let job = found.job { PartBroker.shared.stop(job) } else { actions.perform(.serverStop(id)) }
            case .start(let id):
                guard found != nil else { return }
                actions.perform(.serverStart(id))
            case .row(let id):
                guard found != nil else { return }
                TopBar.open(id, in: .servers, actions: actions, ui: ui)
            case .filter:
                withAnimation(Motion.standard) {
                    ui.serversThisProjectOnly.toggle()
                    ui.topMenuSelection = 0
                }
            }
        }
    }

    /// A press from a view, taken here only from the copy of a list that is open now and one of the list's: from Coral's
    /// own file (the bundled mod), or from the person's edited copy (`asks`). `perform` runs it in that list's window.
    /// True: taken. Anything else goes on to the rules every view's press is held to, where `server.stop`,
    /// `server.start` and `server.open` never run from a view (docs/39 section 3.2).
    static func run(_ action: PartAction, view: String, copy: String, manager: PartsManager = .shared,
                    perform: (Press, _ window: AnyHashable, _ asks: Bool) -> Void) -> Bool {
        guard let press = Press(action) else { return false }
        if let window = copies.window(view: view, copy: copy, manager: manager) {
            perform(press, window, false)
        } else if let window = edited.window(view: view, copy: copy, manager: manager) {
            perform(press, window, true)
        } else {
            return false
        }
        return true
    }

    /// The app's `perform`: in the window the list is open in, and only while it is. `asks`: the edited copy's, whose
    /// Stop, Start and Open bring up Coral's own confirm card naming the server and run only on the person's yes.
    static func performInWindow(_ press: Press, window: AnyHashable, asks: Bool) {
        guard let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == window }),
              controller.ui.topMenu == .servers else { return }
        perform(press, actions: controller.actions, ui: controller.ui, window: window, asks: asks)
    }

    /// Runs a press of the list in its window: at once, or for the edited copy's Stop, Start and Open only on the
    /// person's yes on Coral's card (`asker`). False when a card was due and couldn't go up (another is up, or the
    /// person said Cancel to this mod just now): nothing runs.
    @discardableResult
    static func perform(_ press: Press, actions: CoralActions, ui: WorkspaceUI, window: AnyHashable, asks: Bool,
                        asker: ModActionAsks = .shared, manager: PartsManager = .shared) -> Bool {
        guard asks, press.server != nil, !press.isRow else {
            press.run(actions: actions, ui: ui)
            return true
        }
        guard let ask = Self.ask(press, model: actions.workspace, ui: ui, window: window, manager: manager) else { return false }
        return asker.ask(ask) { press.run(actions: actions, ui: ui) }
    }

    /// The card an edited copy's Stop, Start or Open brings up (docs/39 section 3.3): Coral's own words, the server's
    /// port and line scrubbed and cut. Nil for a press that needs no yes (a row, the filter) and for a server the list
    /// no longer has.
    static func ask(_ press: Press, model: any WorkspaceReading, ui: WorkspaceUI, window: AnyHashable,
                    manager: PartsManager = .shared) -> ModActionAsks.Ask? {
        guard let id = press.server,
              let found = TopBar.serverGroups(model: model, ui: ui).lazy.flatMap(\.servers).first(where: { $0.id == id }) else { return nil }
        let port = CoralsOwnPiece.clip(found.port), line = CoralsOwnPiece.clip(ServerRow.line(found))
        let name = ModFiles.displayName(manager.manifest(of: editedID)?.name ?? editedID)
        switch press {
        case .stop: return ModActionAsks.Ask(mod: editedID, modName: name, wants: "wants to stop \(port)", line: line, verb: "Stop", window: window)
        case .start: return ModActionAsks.Ask(mod: editedID, modName: name, wants: "wants to start \(port) again", line: line, verb: "Start",
                                              window: window)
        case .open: return ModActionAsks.Ask(mod: editedID, modName: name, wants: "wants to open localhost\(port) in your browser", line: line,
                                             verb: "Open", window: window)
        case .preview: return ModActionAsks.Ask(mod: editedID, modName: name, wants: "wants to open localhost\(port) in Coral's preview",
                                                line: line, verb: "Preview", window: window)
        case .row, .filter: return nil
        }
    }
}

/// Tells the manager a window's list shows, with what data: its copy is held, drawn and pressed only while it does.
struct ServersPieceShowing: ViewModifier {
    let place: PartPlace
    let data: JSONValue
    let project: String?
    let window: AnyHashable

    func body(content: Content) -> some View {
        content
            .onAppear { ServersPiece.show(place, of: ServersPiece.piece(of: place), window: window, data: data, project: project) }
            .onDisappear { ServersPiece.hide(place, of: ServersPiece.piece(of: place), window: window) }
            // The list's file changed while it is open (an edited copy came or went): the new copy shows, the old ends.
            .onChange(of: place) { old, new in
                ServersPiece.hide(old, of: ServersPiece.piece(of: old), window: window)
                ServersPiece.show(new, of: ServersPiece.piece(of: new), window: window, data: data, project: project)
            }
            .onChange(of: data) { _, new in PartsManager.shared.setData(new, at: place, project: project) }
    }
}
