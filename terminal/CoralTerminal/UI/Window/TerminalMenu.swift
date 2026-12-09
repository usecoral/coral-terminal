import AppKit
import CoralKit
import CoralParts
import SwiftUI

// The terminal's right-click menu (plan P4.2 L11, docs/36 §10.13, Figma L11.1 and L11.2). Coral's own is a native menu
// at the pointer: a link's items first, then the edit items, the tab's own and the terminal's. A layout's
// `"terminal_menu"` puts a mod in its place, as herdr's layouts do: Coral frames it at the pointer, tells it the
// terminal that was clicked, and runs its buttons for that terminal alone. The menu opens first, over a program that
// takes the mouse too (the user, 2026-11-14), unless the terminal sends its right-clicks to the program.

/// What a button of a layout's menu may run with nothing granted, besides the tab's own commands (`PaneHeaderAction`)
/// and the layout's (`layout.show`, …): the terminal's, as Coral's own menu has them. Coral does each one itself: the
/// mod never sees the selection or the clipboard, and no button types words of the mod's.
enum TerminalMenuAction: String, CaseIterable, Sendable {
    case copy = "terminal.copy"
    case paste = "terminal.paste"
    case selectAll = "terminal.select_all"
    case clear = "terminal.clear"
    /// Turns "Right-clicks go to the program" for the terminal clicked (herdr's `terminal.right_click`): `to: "program"`
    /// on, `to: "menu"` off (Coral's menu again), nothing named flips it.
    case rightClick = "terminal.right_click"

    /// Everything a menu's button runs, by name: the terminal's, then the tab's.
    static let actions = allCases.map(\.rawValue) + PaneHeaderAction.actions

    @MainActor func run(on surface: SurfaceView, args: [String: JSONValue] = [:]) {
        switch self {
        case .copy: surface.copy(nil)
        case .paste: surface.paste(nil)
        case .selectAll: surface.selectAll(nil)
        case .clear: surface.clearScreen()
        case .rightClick:
            if let on = Self.rightClicksToProgram(args, now: surface.rightClicksToProgram) { surface.rightClicksToProgram = on }
        }
    }

    /// Where right-clicks go after `terminal.right_click` with herdr's `{ to }` (K3++): to the program for "program",
    /// to the menu for "menu", the other way with none. Nil for anything else, which changes nothing. herdr's
    /// `terminal` is the one clicked here already, so it is not read.
    static func rightClicksToProgram(_ args: [String: JSONValue], now: Bool) -> Bool? {
        switch args["to"] {
        case nil: !now
        case .string("program")?: true
        case .string("menu")?: false
        default: nil
        }
    }
}

/// A layout's menu while it is open: on which tab's terminal, and where the pointer was, in window points from the
/// top left.
struct TerminalMenuOpen: Equatable {
    let tab: String
    /// The tab's face when it opened: a switch to the other one leaves the terminal out of sight.
    let face: TabFace
    let at: CGPoint
    let id = UUID()
}

extension WorkspaceUI {
    /// Where a layout's menu runs in this window: one copy, told each time which terminal it opens on.
    func menuPlace(of view: LayoutView) -> PartPlace { PartPlace(id: view.part, block: "_m_\(serial)") }

    /// Where a layout's notices run in this window: one copy, told each notice.
    func noticePlace(of view: LayoutView) -> PartPlace { PartPlace(id: view.part, block: "_n_\(serial)") }

    /// The menu's and the notices' copies a layout holds in this window (L11): running while the layout is drawn, so
    /// each has drawn before a right-click or a notice needs it.
    func chromePlaces(of layout: CoralLayout) -> [PartPlace: JSONValue?] {
        var places: [PartPlace: JSONValue?] = [:]
        if let view = layout.menuView { places[menuPlace(of: view)] = .some(nil) }
        if let view = layout.noticeView { places[noticePlace(of: view)] = .some(nil) }
        return places
    }
}

extension PartData {
    /// For a layout's menu (L11): the clicked terminal's project and, in `target`, the terminal itself, as Coral's own
    /// menu reads it. The guide lists the fields (`PartGuide.targetFields`); a test holds the two together.
    @MainActor static func menu(_ model: any WorkspaceReading, tab: TabItem, open: UUID, dark: Bool, face: TabFace, switches: Bool,
                                changes: Bool, selection: Bool, toProgram: Bool) -> JSONValue {
        guard case .object(var data) = snapshot(model, project: tab.projectID, dark: dark, slot: .window) else { return empty }
        data["slot"] = .string(PartGuide.menu)
        data["target"] = .object([
            "open": .string(open.uuidString), "tab": .string(tab.id), "name": .string(tab.isAgent ? tab.agentName : tab.title),
            "agent": .string(tab.kind.rawValue),
            "status": .string(tab.status.rawValue), "face": .string(face.rawValue), "switches": .bool(switches),
            "changes": .bool(changes), "paired": .bool(model.split(of: tab.id) != nil),
            "zoomed": .bool(model.split(of: tab.id)?.zoomed == true), "selection": .bool(selection), "program": .bool(toProgram),
        ])
        return .object(data)
    }
}

extension WorkspaceWindowController {
    /// A right-click on one of this window's terminals (`SurfaceView.rightClicked`): the layout's menu when it has one
    /// that draws, Coral's own otherwise. A link's items are Coral's: a mod never reads what is on the screen.
    func rightClicked(_ surface: SurfaceView, event: NSEvent, link: TerminalLink?) {
        guard let id = store.tab(of: surface), let tab = model.tabs.first(where: { $0.id == id }) else {
            // A surface this window doesn't list: a link still has its menu, as before there was any other.
            if let link { NSMenu.popUpContextMenu(surface.linkMenu(link), with: event, for: surface) }
            return
        }
        ui.hideCard()
        ui.closeTerminalMenu()
        // Not while an agent's question is up: the menu would lie over its card (L4's rule for a view's buttons).
        // The mod is told the terminal first: whether it draws a button is known once it has drawn for it.
        // A layout's block's terminal (L12) gets Coral's own: the layout's menu acts on the canvas's terminals only.
        let onCanvas = model.canvasSides.contains { $0.id == tab.id } && ui.blockHolding.lent != tab.id
        if link == nil, onCanvas, !askIsUp, canOpenTerminal, let view = ui.layout.menuView, !ui.layoutPreviewHoldsViews,
           PaneHeader.draws(ui.menuPlace(of: view)), let content = window.contentView {
            let point = content.convert(event.locationInWindow, from: nil)
            let at = CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
            let open = TerminalMenuOpen(tab: tab.id, face: ui.face(for: tab), at: at)
            PartsManager.shared.setData(menuData(tab, surface: surface, open: open.id), at: ui.menuPlace(of: view))
            ui.openTerminalMenu(open, in: window) { [weak self, weak surface] in
                // It drew no button for this terminal in time: Coral's own, where the pointer was.
                guard let self, let surface else { return }
                self.menus.terminalMenu(for: tab, surface: surface, link: nil, face: self.ui.face(for: tab))
                    .popUp(positioning: nil, at: surface.convert(event.locationInWindow, from: nil), in: surface)
            }
            return
        }
        NSMenu.popUpContextMenu(menus.terminalMenu(for: tab, surface: surface, link: link, face: ui.face(for: tab)),
                                with: event, for: surface)
    }

    #if DEBUG
    /// `-SampleMenuOpen 1`: the layout's menu on `surface`, as a right-click a third of the way into it would open it.
    func openSampleMenu(on surface: SurfaceView) {
        guard let id = store.tab(of: surface), let tab = model.tabs.first(where: { $0.id == id }),
              let view = ui.layout.menuView, let content = window.contentView else { return }
        let point = surface.convert(CGPoint(x: surface.bounds.width / 3, y: surface.bounds.height * (surface.isFlipped ? 0.25 : 0.75)), to: content)
        let at = CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
        let open = TerminalMenuOpen(tab: tab.id, face: ui.face(for: tab), at: at)
        PartsManager.shared.setData(menuData(tab, surface: surface, open: open.id), at: ui.menuPlace(of: view))
        ui.openTerminalMenu(open, in: window) {}
    }
    #endif

    private func menuData(_ tab: TabItem, surface: SurfaceView, open: UUID) -> JSONValue {
        PartData.menu(model, tab: tab, open: open, dark: window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
                      face: ui.face(for: tab), switches: tab.isAgent && !ui.isTerminalOnly(tab.id),
                      changes: tab.isAgent && model.launches[tab.id] == nil && ui.changes(for: tab) != nil,
                      selection: surface.hasSelection, toProgram: surface.rightClicksToProgram)
    }

    /// Whether a menu's copy has drawn something to press for `open`: a tree with a button in it, drawn for this
    /// right-click, from a mod that isn't stopped. Until then the menu takes nothing; one that draws no button in time
    /// leaves Coral's own.
    @MainActor static func menuDraws(_ place: PartPlace, for open: TerminalMenuOpen) -> Bool {
        guard PaneHeader.draws(place), PartsManager.shared.drawnPaneTab(ofCopy: place.name) == open.id.uuidString,
              let tree = PartsManager.shared.tree(at: place) else { return false }
        func button(_ node: PartNode) -> Bool { node.type == PartPrimitive.button.rawValue || node.children.contains(where: button) }
        return button(tree)
    }

    /// The tab the open menu was drawn for, while a press on it may run: the menu has drawn for this right-click and
    /// been on screen long enough to be seen (`WorkspaceUI.menuArmed`), its terminal still shows in the face it was
    /// opened on, and nothing of Coral's covers it or waits for an answer (as a header's button, L8).
    func openMenuTab(copy name: String) -> TabItem? {
        guard let open = ui.terminalMenu, ui.menuArmed == open.id, let view = ui.layout.menuView,
              ui.menuPlace(of: view).name == name, Self.menuDraws(ui.menuPlace(of: view), for: open),
              !askIsUp, canOpenTerminal, ui.layoutList == nil, !ui.homeShown, ui.yoursTab == nil, !ui.connectionsShown,
              window.isKeyWindow, model.canvasSides.contains(where: { $0.id == open.tab }),
              let tab = model.tabs.first(where: { $0.id == open.tab }), ui.face(for: tab) == open.face else { return nil }
        return tab
    }

    /// A press in a menu's copy, whatever it ran (a command, a layout's change, one it doesn't know): the menu closes.
    static func menuPressed(copy name: String) {
        for controller in all where controller.ui.layout.menuView.map({ controller.ui.menuPlace(of: $0).name }) == name {
            controller.ui.closeTerminalMenu()
        }
    }

    /// A named action from a button of a menu's copy (`name`: the copy in the runner). True when it was the menu's,
    /// run or not. Run only on the terminal the open menu was drawn for, in the window the copy is of, while nothing
    /// of Coral's waits for an answer; the menu closes either way.
    static func runMenuAction(_ action: PartAction, view: String, copy name: String) -> Bool {
        let terminal = TerminalMenuAction(rawValue: action.action)
        let tabAction = PaneHeaderAction(rawValue: action.action)
        guard terminal != nil || tabAction != nil,
              let controller = all.first(where: { window in window.ui.layout.menuView.map { window.ui.menuPlace(of: $0).name } == name }) else { return false }
        guard controller.ui.layout.menuView?.part == view, let tab = controller.openMenuTab(copy: name),
              let surface = controller.store.surface(for: tab.id) else {
            controller.ui.closeTerminalMenu()
            return true
        }
        let ui = controller.ui
        ui.closeTerminalMenu()
        if let terminal {
            if terminal == .rightClick, TerminalMenuAction.rightClicksToProgram(action.args, now: false) == nil {
                // Said, as every action with words it doesn't take is (K3++ review).
                PartFiles.log("action terminal.right_click was not run: to is \"program\", \"menu\" or left out\n", for: view,
                              in: PartsManager.shared.folder)
            }
            terminal.run(on: surface, args: action.args)
        } else if let tabAction {
            tabAction.run(on: tab, ui: ui, actions: controller.actions)
        }
        return true
    }
}

/// Coral's own menu on a terminal (Figma L11.1): native, so no view draws or covers it.
extension TabMenus {
    func terminalMenu(for tab: TabItem, surface: SurfaceView, link: TerminalLink?, face: TabFace) -> NSMenu {
        let menu = link.map { surface.linkMenu($0) } ?? NSMenu()
        if link != nil { menu.addItem(.separator()) }
        // The Edit menu's own selectors, sent to the surface: they follow its rules (an image pasted as its file).
        let copy = NSMenuItem(title: "Copy", action: #selector(SurfaceView.copy(_:)), keyEquivalent: "c")
        copy.target = surface
        copy.isEnabled = surface.hasSelection
        let paste = NSMenuItem(title: "Paste", action: #selector(SurfaceView.paste(_:)), keyEquivalent: "v")
        paste.target = surface
        let all = NSMenuItem(title: "Select All", action: #selector(SurfaceView.selectAll(_:)), keyEquivalent: "a")
        all.target = surface
        menu.autoenablesItems = false
        [copy, paste, all].forEach(menu.addItem)
        // Save command… (T2.14, Figma SC4): the line run here that the clicked row shows, else the tab's last.
        if tab.kind == .shell,
           let line = SavedCommandsStore.shared.line(in: tab.id, rowText: surface.rowTextUnderPointer()) {
            menu.addItem(.separator())
            menu.addItem(item("Save Command…") { [ui] in ui.openCommands?(tab.projectID, line) })
        }
        menu.addItem(.separator())
        let model = actions.workspace
        let paired = model.split(of: tab.id) != nil
        menu.addItem(item("New Terminal beside", key: "d", mods: [.command]) { [ui, actions] in
            PaneHeaderAction.splitNew.run(on: tab, ui: ui, actions: actions)
        })
        if tab.isAgent, !ui.isTerminalOnly(tab.id) {
            menu.addItem(item(face == .chat ? "Show Terminal" : "Show Chat", key: "e", mods: [.command]) { [ui, actions] in
                PaneHeaderAction.face.run(on: tab, ui: ui, actions: actions)
            })
        }
        if tab.isAgent, model.launches[tab.id] == nil, ui.changes(for: tab) != nil {
            menu.addItem(item(ui.changesShown[tab.id] == nil ? "Show changes" : "Hide changes", key: "d", mods: [.option]) { [ui, actions] in
                PaneHeaderAction.changes.run(on: tab, ui: ui, actions: actions)
            })
        }
        menu.addItem(.separator())
        menu.addItem(item("Clear screen") { [weak surface] in surface?.clearScreen() })
        let program = item("Right-clicks go to the program") { [weak surface] in surface?.rightClicksToProgram.toggle() }
        program.state = surface.rightClicksToProgram ? .on : .off
        program.toolTip = "While a program takes the mouse. ⇧ right-click still opens this menu."
        menu.addItem(program)
        menu.addItem(.separator())
        menu.addItem(item(paired ? "Close this side" : "Close tab", key: "w", mods: [.command]) { [ui, actions] in
            PaneHeaderAction.close.run(on: tab, ui: ui, actions: actions)
        })
        return menu
    }

    private func item(_ title: String, key: String = "", mods: NSEvent.ModifierFlags = [],
                      run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, run: run)
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = mods
        return item
    }
}

/// Draws a layout's menu over the window, and closes it when `closes` changes.
struct TerminalMenuOverlay: ViewModifier {
    let ui: WorkspaceUI
    let closes: [String]

    func body(content: Content) -> some View {
        // The menu's and the notices' copies draw while the layout names them, so each has drawn before it is needed.
        let places = ui.layoutPreviewHoldsViews ? [] : ui.chromePlaces(of: ui.layout).keys.sorted { $0.name < $1.name }
        content
            .overlay { GeometryReader { proxy in TerminalMenuLayer(ui: ui, window: proxy.size) } }
            .onChange(of: closes) { _, _ in ui.closeTerminalMenu() }
            .onChange(of: places, initial: true) { old, new in
                for place in new where !old.contains(place) || old == new { PartsManager.shared.appeared(place) }
                for place in old where !new.contains(place) { PartsManager.shared.disappeared(place) }
            }
            .onDisappear { places.forEach { PartsManager.shared.disappeared($0) } }
    }
}

/// A layout's menu while it is open (Figma L11.2): the mod's drawing in a frame Coral draws at the pointer, kept in
/// the window, under Coral's asks. It shows once the copy has drawn for this terminal; until then it takes nothing.
/// Esc and a press outside close it (`WorkspaceUI.openTerminalMenu`).
struct TerminalMenuLayer: View {
    let ui: WorkspaceUI
    let window: CGSize

    @State private var natural: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The most room a menu takes, and its frame's: herdr's popup is 220 × 260 unless the mod says.
    static let largest = CGSize(width: 320, height: 480)
    static let pad: CGFloat = 5
    static let radius: CGFloat = 10

    var body: some View {
        if let open = ui.terminalMenu, let view = ui.layout.menuView {
            let place = ui.menuPlace(of: view)
            let manager = PartsManager.shared
            let name = manager.parts[view.part]?.name ?? view.part
            let fresh = WorkspaceWindowController.menuDraws(place, for: open)
            let size = CGSize(width: min(natural.width, Self.largest.width), height: min(natural.height, Self.largest.height))
            let outer = CGSize(width: size.width + 2, height: size.height + 2 * Self.pad + 2)
            let frame = Self.frame(size: outer, at: open.at, in: window)
            ZStack(alignment: .topLeading) {
                // A press anywhere else closes it, and goes no further: it was the press that closed the menu.
                Rectangle().fill(.clear).contentShape(.rect)
                    .onTapGesture { ui.closeTerminalMenu() }
                let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                PartSurface(tree: manager.tree(at: place), host: manager.host(at: place), name: name, keyboard: false)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipped()
                    .padding(.vertical, Self.pad)
                    .padding(1)
                    .background { shape.fill(Theme.card).shadow(color: Theme.popoverShadow, radius: 18, y: 6) }
                    .overlay(shape.strokeBorder(Theme.popoverHairline, lineWidth: 1))
                    .clipShape(shape)
                    .frame(width: outer.width, height: outer.height)
                    .offset(x: frame.minX, y: frame.minY)
                    // Pressed only once it has been seen (`menuArmed`), so a mod can't time its buttons under a
                    // click meant for the terminal.
                    .allowsHitTesting(fresh && ui.menuArmed == open.id)
                    .opacity(fresh ? 1 : 0)
                    .scaleEffect(fresh || reduceMotion ? 1 : 0.97, anchor: .topLeading)
                    .animation(.easeOut(duration: 0.12), value: fresh)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(name), menu")
                    .accessibilityAddTraits(.isModal)
            }
            .frame(width: window.width, height: window.height, alignment: .topLeading)
            .background(alignment: .topLeading) {
                // What the mod draws with all the room it wants, read off a copy never seen, pressed or read aloud.
                PartSurface(tree: manager.tree(at: place), host: PartHost(send: { _ in }, picture: manager.host(at: place).picture), name: name)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { natural = $0 }
                    .hidden()
                    .disabled(true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .transition(.opacity.animation(.easeOut(duration: 0.08)))
            .task(id: fresh ? open.id : nil) {
                guard fresh else { return }
                try? await Task.sleep(for: WorkspaceUI.menuArming)
                if !Task.isCancelled { ui.armMenu(open.id) }
            }
        }
    }

    /// Where the menu sits: its top left at the pointer, as a native menu's, moved in to stay inside the window, and
    /// above the pointer when there is no room under it.
    static func frame(size: CGSize, at point: CGPoint, in window: CGSize, margin: CGFloat = 8) -> CGRect {
        // A point clear of the pointer, so what the mod draws first is never under it.
        let clear: CGFloat = 2
        var x = point.x + clear, y = point.y + clear
        if x + size.width > window.width - margin { x = max(margin, point.x - clear - size.width) }
        if y + size.height > window.height - margin { y = max(margin, point.y - clear - size.height) }
        x = min(max(x, margin), max(margin, window.width - margin - size.width))
        y = min(max(y, margin), max(margin, window.height - margin - size.height))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}
