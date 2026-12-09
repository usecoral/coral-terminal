#if DEBUG
import AppKit

/// Sample › Parts (P2.6, Debug only): shows a Part from `Parts/parts/` in the open tab's right pane, opens that
/// folder, and writes a small Part to start from. The way to play with a Part until the slot picker exists (P3.8).
/// `-SamplePart ID` opens with that Part showing.
@MainActor
final class PartsMenu: NSObject, NSMenuDelegate {
    static let shared = PartsMenu()

    static func item() -> NSMenuItem {
        let menu = NSMenu(title: "Mods")
        menu.delegate = shared
        let item = NSMenuItem(title: "Mods", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let manager = PartsManager.shared
        guard manager.isAvailable else {
            menu.addItem(NSMenuItem(title: "This build has no runner for mods", action: nil, keyEquivalent: ""))
            return
        }
        let shown = current.flatMap { $0.ui.partShown[$0.tab.id] }
        // Coral's own pieces drawn from files are not the person's mods (D14): they are not listed.
        let listed = manager.parts.filter { !BundledMods.coralsOwn.contains($0.key) }
        for (id, part) in listed.sorted(by: { $0.key < $1.key }) {
            let item = NSMenuItem(title: part.name == id ? id : "\(part.name) (\(id))", action: #selector(toggle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = shown == id ? .on : .off
            menu.addItem(item)
        }
        if listed.isEmpty { menu.addItem(NSMenuItem(title: "No mods yet", action: nil, keyEquivalent: "")) }
        menu.addItem(.separator())
        for (title, action) in [("New Sample Mod", #selector(newSample)), ("New Sample: List, Sheet and Canvas", #selector(newBoardSample)),
                                ("New Sample: Live PR Board (runs gh)", #selector(newLiveBoardSample)),
                                ("New Samples: One in Every Place", #selector(newPlacesSamples)),
                                ("New Sample: One Mod in Three Blocks", #selector(newBlocksSample)),
                                ("New Samples: Layouts in the List", #selector(newLayoutSamples)),
                                ("New Sample: A Header on Every Side", #selector(newFramedSample)),
                                ("New Sample: A Floating Drawer", #selector(newFloatingSample)),
                                ("New Samples: A Bar in Pieces", #selector(newPiecesSamples)),
                                ("New Samples: Layouts with a Look", #selector(newThemedSamples)),
                                ("History…", #selector(openHistory)),
                                ("Back to Coral's Own Layout", #selector(resetLayout)),
                                ("Open Mods Folder", #selector(openFolder))] {
            // History (V1.2) only where it runs.
            if action == #selector(openHistory), !PartHistory.shared.isRunning { continue }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
    }

    private var current: (ui: WorkspaceUI, tab: TabItem)? {
        guard let controller = WorkspaceWindowController.current, let tab = controller.model.selectedTab else { return nil }
        return (controller.ui, tab)
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let current else { return }
        current.ui.togglePart(id, for: current.tab)
    }

    @objc private func openFolder() {
        guard let url = PartFiles.modsURL(in: PartsManager.shared.folder) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Writes `parts/hello/` (or `hello-2`, …) and shows it: state, an event, the tab's agents, a field.
    @objc private func newSample() { write("hello", name: "Hello", view: Self.sampleView) }

    /// Writes `parts/open-prs/`: a list to reorder with a menu on each row, a confirm and a form in a sheet, a
    /// canvas, and a loop (the rest of P2.3).
    @objc private func newBoardSample() { write("open-prs", name: "Open PRs", view: Self.boardView) }

    /// Writes `mods/pr-board/`: Figma B1's board, live from `gh pr list` in the tab's project (P2.8). It asks for
    /// powers, so the consent card asks first.
    @objc private func newLiveBoardSample() {
        write("pr-board", name: "PR board", view: Self.liveBoardView, manifest: { Self.liveBoardManifest($0) })
    }

    /// Writes one small view for each place the window has (P4.1, Figma P1 to P5) and puts each there through "Move to",
    /// so the person's layout file is written the way a person's own move writes it. A view already there is left as
    /// it is and only placed.
    @objc private func newPlacesSamples() { placeSamples() }

    /// Writes `parts/crew-board/` and the person's layout as a tree that holds it in three blocks (P4.2 L3, Figma U2):
    /// beside the canvas, over it and under the sidebar, each with its own `props`. The file is written as an agent
    /// would write it; the window follows it.
    @objc private func newBlocksSample() { placeBlocksSample() }

    func placeBlocksSample() {
        let manager = PartsManager.shared
        if !PartFiles.exists(Self.crewID, in: manager.folder) {
            guard write(Self.crewID, name: "Crew Board", view: Self.crewView, slots: ["window"], show: false) != nil else { return }
        }
        // A layout of its own in the list, in use at once, as an agent's would be once `layout.json` names it.
        guard PartFiles.setLayout(Self.crewLayout, name: Self.crewID, in: manager.folder) else {
            NSLog("Coral Terminal: the sample layout was not written")
            return
        }
        YoursLayout.shared.readAll()
        YoursLayout.shared.choose(Self.crewID, keeping: true)
    }

    /// Writes three layouts into the list (L9, Figma Z1 and Z2): the Crew Board, made here, and two that say someone
    /// else made them, which ask with Coral's card before they are used. None is put in use.
    @objc private func newLayoutSamples() { placeLayoutSamples() }

    func placeLayoutSamples() {
        let manager = PartsManager.shared
        if !PartFiles.exists(Self.crewID, in: manager.folder) {
            guard write(Self.crewID, name: "Crew Board", view: Self.crewView, slots: ["window"], show: false) != nil else { return }
        }
        var files = [(Self.crewID, Self.crewLayout)]
        for (name, title, author, sample) in [("cockpit", "Cockpit", "mira", "cockpit"), ("reef", "Reef", "dan", "sidebar-full-height-right")] {
            guard var layout = try? CoralLayout.debug(sample) else { continue }
            layout.name = name
            layout.title = title
            layout.author = author
            files.append((name, layout.fileText))
        }
        for (name, text) in files where !PartFiles.setLayout(text, name: name, in: manager.folder) {
            NSLog("Coral Terminal: the sample layout %@ was not written", name)
        }
        YoursLayout.shared.readAll()
    }

    /// Writes `parts/pane-title/` and the Framed layout into the list, in use at once (P4.2 L8): every side of the
    /// open tab a card of the layout's own, with the view as its header in place of Coral's row.
    @objc private func newFramedSample() {
        writeFramedView()
        guard let layout = try? CoralLayout.debug(Self.framedLayout),
              PartFiles.setLayout(layout.fileText, name: Self.framedLayout, in: PartsManager.shared.folder) else {
            NSLog("Coral Terminal: the sample layout was not written")
            return
        }
        YoursLayout.shared.readAll()
        YoursLayout.shared.choose(Self.framedLayout, keeping: true)
    }

    /// Writes `parts/crew-board/` and the three layouts that draw their own bar into the list, the first in use at
    /// once (P4.2 L5, Figma Q2 to Q4): Coral's needs you, search and tab strip as blocks of a bar along the top, of a
    /// rail down the side and of a thin strip along the bottom.
    @objc private func newPiecesSamples() {
        writeCrewView()
        for name in Self.piecesLayouts {
            guard let layout = try? CoralLayout.debug(name),
                  PartFiles.setLayout(layout.fileText, name: name, in: PartsManager.shared.folder) else {
                NSLog("Coral Terminal: the sample layout %@ was not written", name)
                continue
            }
        }
        YoursLayout.shared.readAll()
        YoursLayout.shared.choose(Self.piecesLayouts[0], keeping: true)
    }

    static let piecesLayouts = ["pieces-bar", "pieces-rail", "pieces-strip"]

    /// The Crew Board view alone, for a window that starts on one of those (`-SampleLayout pieces-bar -SamplePieces 1`).
    func writeCrewView() {
        let manager = PartsManager.shared
        guard PartFiles.exists(Self.crewID, in: manager.folder) else {
            write(Self.crewID, name: "Crew Board", view: Self.crewView, slots: ["window"], show: false)
            return
        }
        // A sample written by an earlier build has no `title`, `head` or `status` role: the sample is brought up to
        // date, so these layouts' blocks don't all draw the wall.
        guard let parts = PartFiles.modsURL(in: manager.folder) else { return }
        let file = parts.appendingPathComponent(Self.crewID, isDirectory: true).appendingPathComponent(PartSource.entry)
        guard let text = try? String(contentsOf: file, encoding: .utf8), !text.contains(#"props.role === "title""#) else { return }
        do {
            try Self.crewView.write(to: file, atomically: true, encoding: .utf8)
            HistoryOwnWrites.wrote(manager.folder, "\(PartFiles.modsName)/\(Self.crewID)/\(PartSource.entry)", data: Data(Self.crewView.utf8))
            manager.scan()
        } catch {
            NSLog("Coral Terminal: the sample view was not brought up to date: %@", String(describing: error))
        }
    }

    /// Writes the two sample themes and the three layouts that have a look into the list, the dark one in use at once
    /// (P4.2 L7): the window, the terminal and every view take the theme's colors.
    @objc private func newThemedSamples() {
        placeThemedSamples()
        YoursLayout.shared.choose(Self.themedLayouts[0], keeping: true)
    }

    /// The same without choosing one (`-SampleThemed 1`, for renders), and one more that names an author and a font,
    /// so Coral's card asks about it and says what its look brings (`layout.use harbor`).
    func placeThemedSamples() {
        writeSampleThemes()
        var files: [(String, String)] = []
        for name in Self.themedLayouts {
            guard let layout = try? CoralLayout.debug(name) else { continue }
            files.append((name, layout.fileText))
        }
        if var harbor = try? CoralLayout.debug("themed-glass") {
            harbor.name = "harbor"
            harbor.title = "Harbor"
            harbor.author = "dan"
            harbor.root.look.uiFont = "Avenir Next"
            files.append((harbor.name, harbor.fileText))
        }
        for (name, text) in files where !PartFiles.setLayout(text, name: name, in: PartsManager.shared.folder) {
            NSLog("Coral Terminal: the sample layout %@ was not written", name)
        }
        YoursLayout.shared.readAll()
    }

    /// The themes alone, for a window that starts on a layout with a look (`-SampleLayout themed -SampleThemes 1`).
    func writeSampleThemes() {
        for (name, text) in CoralLayout.debugThemes where !PartFiles.setTheme(text, name: name, in: PartsManager.shared.folder) {
            NSLog("Coral Terminal: the sample theme %@ was not written", name)
        }
        LookThemes.shared.look()
    }

    static let themedLayouts = ["themed", "themed-pair", "themed-glass"]

    /// The header's view alone, for a window that starts on the layout (`-SampleLayout framed -SampleFramed 1`).
    func writeFramedView() {
        guard !PartFiles.exists(Self.framedID, in: PartsManager.shared.folder) else { return }
        write(Self.framedID, name: "Pane title", view: Self.framedView, slots: ["window"], show: false)
    }

    /// Writes `mods/queue/` and the Floating layout into the list, in use at once (P4.2 L10, Figma L10.2 and L10.3):
    /// the open project's agents as a drawer on the canvas's right edge, and a count of who needs the person at its
    /// bottom start.
    @objc private func newFloatingSample() {
        writeFloatingView()
        guard let layout = try? CoralLayout.debug(Self.floatingLayout),
              PartFiles.setLayout(layout.fileText, name: Self.floatingLayout, in: PartsManager.shared.folder) else {
            NSLog("Coral Terminal: the sample layout was not written")
            return
        }
        YoursLayout.shared.readAll()
        YoursLayout.shared.choose(Self.floatingLayout, keeping: true)
    }

    func writeFloatingView() {
        guard !PartFiles.exists(Self.floatingID, in: PartsManager.shared.folder) else { return }
        write(Self.floatingID, name: "Queue", view: Self.floatingView, slots: ["window"], show: false)
    }

    static let floatingID = "queue"
    static let floatingLayout = "floating"

    /// The queue that floats over the canvas, in two places by `props`: a drawer of the agents, its marks on the
    /// edge side of each row so the closed drawer still says who needs the person, and a count.
    static let floatingView = """
    // A mod floating over the canvas (the layout's "floating"). The queue is a drawer on a side edge: only the
    // points next to the edge show until it is pointed at, so each row puts its mark on the edge side.
    import { stack, row, text, shape, spacer } from "coral/primitives";

    const words = { needsYou: "needs you", working: "working", done: "done" };
    const tone = (a) => (words[a.status] ? a.status : "textFaint");

    function count(agents) {
      const waiting = agents.filter(a => a.status === "needsYou").length;
      const say = waiting === 0 ? "All clear" : waiting === 1 ? "1 needs you" : waiting + " need you";
      return row({ gap: 8, padding: { x: 12, y: 3 }, label: say },
        shape({ kind: "circle", fill: waiting ? "needsYou" : "done", width: 8, height: 8, decorative: true }),
        text(say, { size: 12.5, weight: "semibold", lines: 1 }));
    }

    export function view({ agents, placement, props }) {
      if (props.role === "count") return count(agents);
      // On the right edge the rows are mirrored, so the mark is next to the edge either way.
      const right = !placement || placement.edge !== "left";
      if (agents.length === 0) return text("No agents yet", { size: 12, color: "textMuted", padding: { x: 14, y: 6 } });
      return stack({ gap: 0, label: "Queue" },
        agents.map(a => {
          const mark = shape({ kind: "circle", fill: tone(a), width: 10, height: 10, decorative: true });
          const say = stack({ gap: 1, grow: true },
            row({ gap: 6 },
              text(a.name, { size: 12.5, weight: "semibold", lines: 1 }),
              text(words[a.status] || a.status, { style: "small", color: tone(a), lines: 1 })),
            text(a.title, { size: 11.5, color: "textMuted", lines: 1 }));
          return row({ key: a.id, gap: 10, padding: { x: 17, y: 7 }, width: 264, label: a.name + ", " + (words[a.status] || a.status) },
            right ? [say, mark] : [mark, say]);
        }));
    }

    """

    func writeMenuView() {
        guard !PartFiles.exists(Self.menuID, in: PartsManager.shared.folder) else { return }
        write(Self.menuID, name: "Quiet", view: Self.menuView, slots: ["window"], show: false)
    }

    static let menuID = "quiet"
    static let menuLayout = "menu"

    /// A look's own menu on a terminal and its notices (L11), in one mod by `slot`: the menu offers what Coral's own
    /// does for the terminal clicked, the notice draws Coral's words with its action.
    static let menuView = """
    // The layout's "terminal_menu" and "toast". As a menu it gets the terminal clicked as `target`, and a button runs
    // that terminal's own commands. As a notice it gets `notice`, and its button runs the notice's own action.
    import { stack, row, text, shape, spacer, button, divider } from "coral/primitives";

    const run = (action) => ({ action: { action } });

    function menu(t) {
      return stack({ gap: 2, padding: { x: 8, y: 4 }, width: 220, label: t.name + " menu" },
        text(t.name.toLowerCase(), { size: 11, color: "accent", lines: 1, padding: { x: 4, y: 2 } }),
        t.selection && button("copy", run("terminal.copy")),
        button("paste", run("terminal.paste")),
        divider(),
        button("split", run("split.new")),
        t.switches && button(t.face === "chat" ? "terminal" : "chat", run("agent.face")),
        t.changes && button("changes", run("tab.changes")),
        button(t.program ? "right-click: menu" : "right-click: program", run("terminal.right_click")),
        divider(),
        button(t.paired ? "close side" : "close", run("tab.close")));
    }

    function notice(n) {
      return row({ gap: 10, padding: { x: 12, y: 8 }, label: n.title },
        shape({ kind: "circle", fill: n.level === "error" ? "error" : "accent", width: 7, height: 7, decorative: true }),
        text(n.title, { size: 12, lines: 1 }),
        n.action && button(n.action.toLowerCase() + (n.key ? " " + n.key : ""), run("notice.act")));
    }

    export function view({ slot, target, notice: n }) {
      if (slot === "menu" && target) return menu(target);
      if (slot === "toast" && n) return notice(n);
      return row({});
    }

    """

    static let framedID = "pane-title"
    static let framedLayout = "framed"

    /// A side's title bar, as herdr's own `pane` mod draws one: the agent's state, its name and line, and the tab's
    /// own commands as buttons. Coral's row is gone on this layout, so the Chat and Terminal switch is drawn here.
    static let framedView = """
    // The header of every side of the open tab (the layout's "pane": { "header": … }). One copy runs for each side
    // and gets the tab it sits on as `pane`. A button's action is one of that tab's own commands: Coral runs it for
    // this side's tab, whatever args it is sent.
    import { row, text, shape, spacer, button } from "coral/primitives";

    const words = { needsYou: "Needs you", working: "Working", done: "Done" };
    const run = (action) => ({ action: { action } });

    export function view({ pane }) {
      if (!pane) return row({ grow: true });
      // A row squeezes what it holds when a side is narrow: there the name and the buttons are all it draws.
      const wide = !pane.compact, state = words[pane.status];
      return row({ gap: 8, padding: { x: 12 }, grow: true, fill: pane.focused ? "surface" : "canvas", label: pane.name },
        shape({ kind: "circle", fill: state ? pane.status : "textFaint", width: 7, height: 7, decorative: true }),
        text(pane.name, { size: 12.5, weight: "semibold", lines: 1 }),
        wide && text(pane.line, { size: 12, color: "textMuted", lines: 1 }),
        spacer(),
        wide && state && text(state, { style: "small", color: pane.status, lines: 1 }),
        wide && pane.changes && button(pane.changes, run("tab.changes")),
        pane.switches && button(pane.face === "chat" ? "Terminal" : "Chat", run("agent.face")),
        pane.side === "only" ? button("Split", run("split.new")) : button(pane.zoomed ? "Both" : "One", run("split.zoom")),
        button("Close", run("tab.close")));
    }

    """

    static let crewID = "crew-board"

    /// Figma T1's arrangement (the sidebar the window's full height) with one view in three places. The one beside the
    /// canvas is a stack of two faces, turned by the strip's buttons (`layout.select`); a third button shows and hides
    /// the block under the sidebar (`layout.toggle`).
    static let crewLayout = """
    {
      "name": "crew-board", "api": 2, "title": "Crew Board",
      "root": { "id": "root", "type": "row", "children": [
        { "id": "side", "type": "column", "children": [
          { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
          { "id": "today", "type": "block", "size": { "px": 132 }, "content": { "mod": "crew-board", "props": { "role": "today" } } } ] },
        { "id": "work", "type": "column", "children": [
          { "id": "bar", "type": "block", "content": "coral/topbar" },
          { "id": "body", "type": "row", "children": [
            { "id": "board", "type": "stack", "size": { "px": 300 }, "active": "wall", "children": [
              { "id": "wall", "type": "block", "content": { "mod": "crew-board", "props": { "role": "wall" } } },
              { "id": "shift", "type": "block", "content": { "mod": "crew-board", "props": { "role": "shift" } } } ] },
            { "id": "live", "type": "column", "children": [
              { "id": "strip", "type": "block", "size": { "px": 44 }, "content": { "mod": "crew-board", "props": { "role": "header" } } },
              { "id": "main", "type": "block", "content": "coral/canvas" } ] } ] } ] } ] },
      "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
      "topbar": {
        "leading": ["coral/sidebar-toggle"],
        "center": ["coral/search"],
        "trailing": ["coral/pick", "coral/needs-you", "coral/servers", "coral/connections"]
      }
    }

    """

    static let crewView = """
    // One view in several blocks of the window. The layout gives each block its own `props`, and each block runs its
    // own copy of this file: `cheers` below is one block's alone. The strip's buttons turn the stack beside the
    // terminal and show or hide the block under the sidebar: the layout's own actions, by the nodes' ids.
    import { stack, row, text, shape, spacer, button } from "coral/primitives";

    const ink = "#DDEFE8", dim = "#7FA39A", mint = "#6FE3B4", ground = "#0E1C19";
    const tone = { needsYou: "#F5B14C", working: "#619EFF", done: mint };
    const words = { needsYou: "needs you", working: "working", done: "done" };
    const label = (value) => text(value, { font: "mono", size: 11, weight: "medium", color: mint });
    const count = (agents, status) => agents.filter(a => a.status === status).length;

    export const state = { cheers: 0 };

    export function onEvent(name, payload, state) {
      if (name === "cheer") return { cheers: state.cheers + 1 };
    }

    function wall(project, agents, state) {
      return stack({ gap: 10, padding: { x: 14, y: 16 }, fill: ground, grow: true, label: "Crew" },
        row({ gap: 8 }, label("CREW"), spacer(), text(agents.length + " on shift", { font: "mono", size: 10.5, color: dim })),
        agents.map(a => stack({ key: a.id, gap: 6, padding: 12, radius: 10, fill: "#FFFFFF0D", stroke: "#6FE3B424", strokeWidth: 1,
            label: a.name + ", " + (words[a.status] || a.status) },
          row({ gap: 8 },
            shape({ kind: "circle", fill: tone[a.status] || dim, width: 7, height: 7 }),
            text(a.name, { size: 13, weight: "semibold", color: ink }),
            spacer(),
            text(words[a.status] || a.status, { font: "mono", size: 10.5, color: tone[a.status] || dim })),
          text(a.title, { size: 12, color: dim }))),
        spacer(),
        row({ gap: 8 },
          text(state.cheers + " cheers from this block", { font: "mono", size: 10.5, color: dim }),
          spacer(),
          button("Cheer", { onPress: "cheer" })));
    }

    const turn = (child) => ({ action: "layout.select", args: { stack: "board", child } });

    function header(project, agents) {
      return row({ gap: 10, padding: { x: 16, y: 8 }, fill: ground, grow: true, label: "Crew Board" },
        label("CREW BOARD"),
        text(project.name || "", { size: 12.5, color: ink }),
        spacer(),
        text(count(agents, "needsYou") + " need you", { font: "mono", size: 10.5, color: tone.needsYou }),
        button("Crew", { action: turn("wall") }),
        button("Done", { action: turn("shift") }),
        button("Today", { action: { action: "layout.toggle", args: { id: "today" } } }));
    }

    function shift(project, agents) {
      const done = agents.filter(a => a.status === "done");
      return stack({ gap: 12, padding: { x: 14, y: 16 }, fill: ground, grow: true, label: "Done" },
        row({ gap: 8 }, label("DONE"), spacer(), text(done.length + " finished", { font: "mono", size: 10.5, color: dim })),
        done.map(a => stack({ key: a.id, gap: 2, label: a.name + ", " + a.title },
          text(a.name, { size: 13, weight: "semibold", color: ink }),
          text(a.title, { size: 12, color: dim }))),
        spacer());
    }

    function today(project, agents) {
      const line = (name, value, color) => row({ key: name, gap: 8 },
        text(name, { size: 12.5, color: dim }), spacer(), text(String(value), { font: "mono", size: 12, color: color || ink }));
      return stack({ gap: 9, padding: 14, fill: ground, grow: true, label: "Today" },
        label("TODAY"),
        line("Done", count(agents, "done")),
        line("Waiting on you", count(agents, "needsYou"), tone.needsYou),
        line("Working", count(agents, "working")),
        // Takes what is left, so the ground reaches the block's foot.
        spacer());
    }

    // A row in the middle of its block's height: a row is as tall as what it holds, so a stack with a spacer on
    // either side carries it.
    const centered = (props, line) => stack({ ...props, grow: true }, spacer(), line, spacer());

    // Along the window's top, in a look that draws its own bar: the window buttons are over its first points, so it
    // starts clear of them. With `ground` it is the whole strip, and says the project and the counts too.
    function title(project, agents, props) {
      return centered({ fill: props.ground ? ground : undefined, label: "Crew Board" },
        row({ gap: 10, padding: { x: 14 }, align: "center" },
          row({ width: 62 }),
          label("CREW BOARD"),
          text(props.ground ? project.name || "" : agents.length + " on shift", { size: 12.5, color: ink, lines: 1 }),
          spacer(),
          props.ground && text(count(agents, "needsYou") + " need you", { font: "mono", size: 10.5, color: tone.needsYou }),
          props.ground && text(count(agents, "working") + " working", { font: "mono", size: 10.5, color: dim })));
    }

    // The strip over the terminal with no buttons: for a layout that has no stack to turn.
    function head(project, agents) {
      return row({ gap: 10, padding: { x: 16, y: 8 }, fill: ground, grow: true, label: "Crew Board" },
        label("CREW BOARD"),
        text(project.name || "", { size: 12.5, color: ink, lines: 1 }),
        spacer(),
        text(count(agents, "needsYou") + " need you", { font: "mono", size: 10.5, color: tone.needsYou }),
        text(count(agents, "working") + " working", { font: "mono", size: 10.5, color: dim }));
    }

    // One line of words for a thin strip along the window's bottom.
    function status(project, agents) {
      return centered({ label: "Crew status" },
        row({ gap: 8, padding: { x: 4 }, align: "center" },
          text(count(agents, "done") + " done · " + count(agents, "working") + " working", { font: "mono", size: 10.5, color: dim, lines: 1 }),
          spacer()));
    }

    export function view({ project, agents, props, state }) {
      if (props.role === "title") return title(project, agents, props);
      if (props.role === "head") return head(project, agents);
      if (props.role === "status") return status(project, agents);
      if (props.role === "header") return header(project, agents);
      if (props.role === "today") return today(project, agents);
      if (props.role === "shift") return shift(project, agents);
      return wall(project, agents, state);
    }

    """

    func placeSamples() {
        guard let controller = WorkspaceWindowController.current else { return }
        for sample in Self.placeSamples {
            if !PartFiles.exists(sample.id, in: PartsManager.shared.folder) {
                guard write(sample.id, name: sample.name, view: sample.view, slots: [sample.slot.rawValue], show: false) != nil else { continue }
            }
            controller.ui.moveYours(sample.id, to: sample.slot, tab: nil)
        }
        // Each move brought its view forward; the open tab comes back so the window shows all five at rest.
        controller.ui.hideHome()
        controller.ui.closeTopMenu()
    }

    /// The History panel over the front window (V1.2, Figma H2).
    @objc private func openHistory() {
        WorkspaceWindowController.current?.actions.perform(.historyOpen)
    }

    @objc private func resetLayout() {
        WorkspaceWindowController.current?.ui.resetLayout()
    }

    @discardableResult
    private func write(_ base: String, name: String, view: String, slots: [String] = ["pane"], show: Bool = true,
                       manifest: ((String) -> String)? = nil) -> String? {
        let manager = PartsManager.shared
        guard let parts = PartFiles.modsURL(in: manager.folder) else { return nil }
        var id = base, n = 1
        while FileManager.default.fileExists(atPath: parts.appendingPathComponent(id).path) {
            n += 1
            id = "\(base)-\(n)"
        }
        let folder = parts.appendingPathComponent(id, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            // A second "Hello" reads "Hello 2", so two samples are never told apart only by their folder.
            try (manifest?(id) ?? Self.sampleManifest(id, name: n > 1 ? "\(name) \(n)" : name, slots: slots)).write(to: folder.appendingPathComponent(PartFiles.manifestName), atomically: true, encoding: .utf8)
            try view.write(to: folder.appendingPathComponent(PartSource.entry), atomically: true, encoding: .utf8)
        } catch {
            NSLog("Coral Terminal: the sample Part was not written: %@", String(describing: error))
            return nil
        }
        // A sample from the menu is the person's own doing (History's `Who: you`), noted once it is written.
        for (path, data) in HistoryOwnWrites.files(under: "\(PartFiles.modsName)/\(id)", in: manager.folder) {
            HistoryOwnWrites.wrote(manager.folder, path, data: data)
        }
        manager.scan()
        if show, let current, current.ui.partShown[current.tab.id] != id { current.ui.togglePart(id, for: current.tab) }
        return id
    }

    static func sampleManifest(_ id: String, name: String = "Hello", slots: [String] = ["pane"]) -> String {
        """
        {
          "id": "\(id)",
          "name": "\(name)",
          "kind": "mod",
          "version": "0.1.0",
          "api": 1,
          "slots": [\(slots.map { "\"\($0)\"" }.joined(separator: ", "))]
        }

        """
    }

    /// One sample for each place (Figma P1 to P5). None asks for a power, so what they show is made up in the view
    /// itself, but the strip, which counts the open project's real agents.
    static let placeSamples: [(id: String, name: String, slot: LayoutSlot, view: String)] = [
        ("deploys", "Deploys", .sidebar, deploysView), ("ci", "CI", .topbar, ciView),
        ("api-errors", "API errors", .floating, errorsView), ("agent-counts", "Agent counts", .statusbar, countsView),
        ("pr-board", "PR board", .tab, boardView),
    ]

    static let deploysView = """
    // A section in the sidebar (P1). Right-click a row to pick the branch: the sheet shows inside the section.
    import { stack, row, text, shape, spacer, sheet } from "coral/primitives";

    const deploys = [
      { id: "production", note: "v2.4.1 · 2h", color: "done" },
      { id: "staging", note: "building", color: "working" },
      { id: "preview · pr-412", note: "ready", color: "done" },
    ];

    export const state = { branch: "All branches", asking: false };

    export function onEvent(name, payload, state) {
      if (name === "ask") return { ...state, asking: true };
      if (name === "close") return { ...state, asking: false };
      if (name === "picked") return { branch: payload.values.branch, asking: false };
    }

    export function view({ state }) {
      return stack({ gap: 0, label: "Deploys" },
        deploys.map(d => row({ key: d.id, gap: 9, padding: { x: 14, y: 7 }, label: d.id + ", " + d.note,
            menu: [{ label: "Show deploys from…", onPress: "ask" }] },
          shape({ kind: "circle", fill: d.color, width: 7, height: 7 }),
          text(d.id),
          spacer(),
          text(d.note, { style: "small", color: "textFaint" }))),
        state.asking && sheet({ title: "Show deploys from",
          fields: [{ name: "branch", label: "Branch", value: state.branch, options: ["All branches", "main", "search-p95"] }],
          actions: [{ label: "Cancel", onPress: "close" }, { label: "Show", onPress: "picked" }] }));
    }

    """

    static let ciView = """
    // A chip in the top bar (P2): `chip` is what the bar says; the rest opens under it on a click.
    import { stack, row, text, shape, spacer, button, chip, sheet } from "coral/primitives";

    const runs = [
      { id: "main", note: "passed", when: "4m", color: "done" },
      { id: "pr-405", note: "auth.spec.ts failed", when: "9m", color: "error" },
      { id: "pr-409", note: "running 3/5", when: "now", color: "working" },
      { id: "pr-412", note: "passed", when: "22m", color: "done" },
    ];

    export const state = { asking: false, said: "" };

    export function onEvent(name, payload, state) {
      if (name === "ask") return { ...state, asking: true };
      if (name === "close") return { ...state, asking: false };
      if (name === "sent") return { asking: false, said: "Sent pr-405" };
    }

    export function view({ project, agents, state }) {
      const failing = runs.filter(r => r.color === "error").length;
      const to = agents.length ? agents[0].name : "an agent";
      return stack({ gap: 4, padding: 6 },
        chip(failing ? "CI · " + failing + " failing" : "CI · passing", { tone: failing ? "error" : "done" }),
        row({ gap: 8, padding: { x: 6, bottom: 4 } },
          text("CI · " + (project.name || "this project"), { weight: "semibold" }),
          spacer(),
          text(state.said || "GitHub Actions", { style: "small", color: "textFaint" })),
        runs.map(r => row({ key: r.id, gap: 9, padding: { x: 8, y: 7 }, radius: 8, fill: r.color === "error" ? "overlay" : undefined,
            label: r.id + " " + r.note },
          shape({ kind: "circle", fill: r.color, width: 7, height: 7 }),
          text(r.id, { font: "mono", size: 12 }),
          text(r.note, { style: "caption", color: r.color === "error" ? "error" : "textMuted" }),
          spacer(),
          text(r.when, { style: "small", color: "textFaint" }))),
        row({ padding: { x: 4, top: 6 } }, button("Send failure to " + to, { onPress: "ask" })),
        state.asking && sheet({ title: "Send to " + to + "?", line: "pr-405 · auth.spec.ts failed",
          actions: [{ label: "Cancel", onPress: "close" }, { label: "Send", onPress: "sent" }] }));
    }

    """

    static let errorsView = """
    // A floating panel (P4): drag it by its bar; ⌥⌘F hides every panel.
    import { stack, row, text, spacer, button, scroll } from "coral/primitives";

    const lines = [
      ["10:19:02", "ERROR", "POST /search 500 · timeout after 2000 ms"],
      ["10:19:40", "WARN", "slow query bench_runs 812 ms"],
      ["10:20:11", "ERROR", "POST /search 500 · timeout after 2000 ms"],
      ["10:20:13", "ERROR", "auth: token expired for svc-bench"],
    ];

    export const state = { said: "" };

    export function onEvent(name, payload, state) {
      if (name === "send") return { said: "Sent" };
    }

    export function view({ state }) {
      return stack({ gap: 8, padding: { x: 10, top: 4, bottom: 8 }, grow: true },
        scroll({ gap: 5, label: "Errors" },
          lines.map((l, i) => row({ key: String(i), gap: 9, align: "start" },
            text(l[0], { font: "mono", size: 11.5, color: "textFaint" }),
            text(l[1], { font: "mono", size: 11.5, color: l[1] === "ERROR" ? "error" : "needsYou" }),
            text(l[2], { font: "mono", size: 11.5, lines: 2 })))),
        row({ gap: 8 },
          button("Send to an agent", { onPress: "send" }),
          spacer(),
          text(state.said || "3 errors · 5 min", { style: "small", color: "textFaint" })));
    }

    """

    static let countsView = """
    // The open project's agents by state. One row in a strip (P5), 28 points tall; one state a line anywhere else,
    // since the person can move it and a row squeezes its words where room is short. `slot` says which.
    import { stack, row, text, shape, spacer } from "coral/primitives";

    const states = [["needsYou", "need you"], ["working", "working"], ["done", "done"]];
    const count = (agents, status) => agents.filter(a => a.status === status).length;

    export function view({ project, agents, slot }) {
      const label = "Agents in " + (project.name || "this project");
      if (slot === "statusbar") {
        return row({ gap: 16, padding: { x: 12 }, grow: true, label },
          states.map(([status, words]) => row({ key: status, gap: 6 },
            shape({ kind: "circle", fill: status, width: 6, height: 6 }),
            text(count(agents, status) + " " + words, { font: "mono", size: 11.5, color: "textMuted" }))),
          spacer(),
          text(project.name || "", { font: "mono", size: 11.5, color: "textFaint" }));
      }
      return stack({ gap: 0, label },
        states.map(([status, words]) => row({ key: status, gap: 9, padding: { x: 14, y: 7 } },
          shape({ kind: "circle", fill: status, width: 7, height: 7 }),
          text(words),
          spacer(),
          text(String(count(agents, status)), { style: "small", color: "textFaint" }))));
    }

    """

    static let sampleView = """
    // Edit this file and save: the pane on the right follows. A mistake keeps the last good version showing.
    import { stack, row, text, button, input, divider, spacer } from "coral/primitives";
    import { Header } from "coral/header";
    import { AgentRow } from "coral/agent-row";
    import { Note } from "coral/note";

    export const state = { count: 0, filter: "" };

    export function onEvent(name, payload, state) {
      if (name === "add") return { ...state, count: state.count + 1 };
      if (name === "reset") return { ...state, count: 0 };
      if (name === "filter") return { ...state, filter: payload.value };
    }

    export function view({ project, agents, theme, state }) {
      const shown = agents.filter(a => a.name.toLowerCase().includes(state.filter.toLowerCase()));
      return stack({ gap: 12, padding: 16, grow: true },
        row({ gap: 8 },
          text("Hello from " + (project.name || "your project"), { style: "title" }),
          spacer(),
          text(theme, { style: "small" })),
        row({ gap: 8, padding: 12, fill: "surface", stroke: "hairline", radius: 10 },
          text(String(state.count), { size: 28, weight: "semibold", color: "accent" }),
          text("presses", { style: "caption" }),
          spacer(),
          button("Add one", { onPress: "add", style: "accent" }),
          button("Reset", { onPress: "reset" })),
        divider(),
        Header({ title: "Agents here", count: shown.length }),
        input({ label: "Filter agents", placeholder: "Filter", value: state.filter, onChange: "filter" }),
        shown.map(a => AgentRow({ key: a.id, agent: a.agent, status: a.status, name: a.name, place: a.branch, line: a.title })),
        shown.length === 0 && Note({ text: "No agent matches", style: "body" }));
    }

    """

    /// Figma B1's PR board (P2.8): its powers, `gh pr list` every minute while it shows and `gh pr merge` for a ready
    /// one, after a confirm.
    static func liveBoardManifest(_ id: String) -> String {
        """
        {
          "id": "\(id)",
          "name": "PR board",
          "kind": "mod",
          "version": "0.1.0",
          "api": 1,
          "slots": ["pane"],
          "powers": {
            "runs": [
              { "argv": ["gh", "pr", "list", "--json", "number,title,isDraft,reviewDecision,statusCheckRollup,author,url", "--limit", "{limit:int 1..100}"],
                "every": "60s" },
              { "argv": ["gh", "pr", "merge", "{n:int 1..999999}", "--squash"] }
            ]
          }
        }

        """
    }

    static let liveBoardView = """
    // Figma B1: open pull requests in three columns, live from `gh pr list` in this project, every minute while it
    // shows. A card turns pink when a check fails; a ready one merges after a confirm.
    import { stack, row, grid, text, shape, spacer, button, sheet } from "coral/primitives";

    const check = (conclusion, status) => ({ conclusion, status });
    const SAMPLE = [
      { number: 398, title: "Bench runs table", isDraft: true, reviewDecision: "", author: { login: "maya-dev" },
        statusCheckRollup: [check("", "QUEUED"), check("", "QUEUED"), check("", "QUEUED")] },
      { number: 409, title: "Latency badge in README", isDraft: false, reviewDecision: "REVIEW_REQUIRED", author: { login: "mkato" },
        statusCheckRollup: [check("SUCCESS", "COMPLETED"), check("SUCCESS", "COMPLETED"), check("", "IN_PROGRESS")] },
      { number: 405, title: "Fix flaky auth test", isDraft: false, reviewDecision: "REVIEW_REQUIRED", author: { login: "maya-dev" },
        statusCheckRollup: [check("SUCCESS", "COMPLETED"), check("SUCCESS", "COMPLETED"), check("FAILURE", "COMPLETED")] },
      { number: 412, title: "Search p95 under 200 ms", isDraft: false, reviewDecision: "APPROVED", author: { login: "dsmith" },
        statusCheckRollup: [check("SUCCESS", "COMPLETED"), check("SUCCESS", "COMPLETED"), check("SUCCESS", "COMPLETED")] },
    ];

    export const data = {
      prs: { run: "gh pr list", parse: "json", values: { limit: 30 }, sample: SAMPLE },
      agents: { subscribe: "agents" },
    };

    export const state = { merging: null, said: "" };

    export function onEvent(name, payload, state) {
      if (name === "ask") return { ...state, merging: payload };
      if (name === "close") return { ...state, merging: null };
      if (name === "merged") {
        const why = payload.ok ? "Merged #" + state.merging : String(payload.error || payload.stderr || "The merge failed").split("\\n")[0];
        return { merging: null, said: why };
      }
    }

    const failed = (c) => ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT"].includes(c.conclusion || c.state);
    const passed = (c) => ["SUCCESS", "NEUTRAL", "SKIPPED"].includes(c.conclusion || c.state);
    const column = (pr) => pr.isDraft ? "draft" : pr.reviewDecision === "APPROVED" ? "ready" : "review";
    const initials = (login) => String(login || "?").slice(0, 2).toUpperCase();

    const COLUMNS = [
      { id: "draft", title: "Draft", tone: "textFaint" },
      { id: "review", title: "In review", tone: "needsYou" },
      { id: "ready", title: "Ready", tone: "done" },
    ];

    function card(pr, tone) {
      const checks = pr.statusCheckRollup || [];
      const failing = checks.some(failed);
      const edge = failing ? "error" : tone;
      return stack({ key: String(pr.number), gap: 8, padding: 12, radius: 10, fill: "surface", stroke: edge,
                     strokeWidth: failing ? 2 : 1, ...(failing ? { shadow: 8 } : {}), transition: "fade", label: "#" + pr.number + ", " + pr.title + (failing ? ", a check fails" : "") },
        text("#" + pr.number, { font: "mono", style: "small", color: edge }),
        text(pr.title, { weight: "medium", lines: 3 }),
        row({ gap: 4 },
          checks.slice(0, 5).map((c, i) => shape({ key: String(i), kind: "capsule", width: 14, height: 3,
                                                    fill: failed(c) ? "error" : passed(c) ? "done" : "textFaint" })),
          spacer(),
          stack({ width: 22, height: 22, radius: 11, fill: "overlay", stroke: "accent", strokeWidth: 1.5, align: "center", label: pr.author?.login || "" },
            text(initials(pr.author?.login), { style: "small", weight: "semibold", color: "textStrong" }))),
        column(pr) === "ready" && !failing &&
          button("Merge #" + pr.number, { onPress: "ask", payload: pr.number }));
    }

    export function view({ prs, runs, state }) {
      const list = Array.isArray(prs) ? prs : [];
      const run = (runs && runs.prs) || {};
      const status = run.error ? run.error : run.loading ? "updating" : run.updatedAt ? "live" : "waiting";
      return stack({ gap: 14, padding: { x: 20, y: 18 }, grow: true },
        row({ gap: 8 },
          text("PR board", { style: "section" }),
          spacer(),
          shape({ kind: "circle", width: 7, height: 7, fill: run.error ? "error" : "working" }),
          text(status, { style: "small", font: "mono", color: run.error ? "error" : "working", lines: 1 }),
          button("Refresh", { action: { action: "data.refresh", args: { key: "prs" } } })),
        grid({ columns: 3, gap: 10, align: "start" },
          COLUMNS.map((col) => {
            const here = list.filter((pr) => column(pr) === col.id);
            return stack({ key: col.id, gap: 8, padding: 8, radius: 12, fill: "overlay", label: col.title },
              row({ gap: 6, padding: { x: 4 } },
                text(col.title.toUpperCase(), { style: "small", font: "mono", color: "textMuted" }),
                spacer(),
                text(String(here.length), { style: "small", color: "textFaint" })),
              here.map((pr) => card(pr, col.tone)));
          })),
        state.said && text(state.said, { style: "caption", color: "textMuted" }),
        state.merging && sheet({ title: "Merge #" + state.merging + "?", line: "Squash and merge on GitHub.",
          actions: [{ label: "Cancel", onPress: "close" },
                    { label: "Merge", destructive: true,
                      action: { action: "command.run", args: { run: "gh pr merge", values: { n: state.merging }, onResult: "merged" } } }] }));
    }

    """

    static let boardView = """
    // Drag a row, or click one and press ⌥↑ ⌥↓; right-click a row (or ⌃↵) for its menu.
    import { stack, row, text, button, shape, spacer, sheet, canvas, loop } from "coral/primitives";

    const start = [
      { id: "412", title: "Search p95 under 200 ms", note: "3/3 checks", color: "done" },
      { id: "409", title: "Latency badge in README", note: "Review", color: "needsYou" },
      { id: "405", title: "Fix flaky auth test", note: "1 failing", color: "error" },
      { id: "398", title: "Bench runs table", note: "Draft", color: "textFaint" },
    ];

    export const state = { prs: start, asking: null, said: "" };

    export function onEvent(name, payload, state) {
      if (name === "moved") {
        const prs = state.prs.filter(p => p.id !== payload.key);
        prs.splice(payload.to, 0, state.prs.find(p => p.id === payload.key));
        return { ...state, prs };
      }
      if (name === "merge" || name === "review") return { ...state, asking: { kind: name, id: payload } };
      if (name === "close") return { ...state, asking: null };
      if (name === "merged") return { ...state, asking: null, said: "Merged #" + payload.payload };
      if (name === "sent") return { ...state, asking: null, said: payload.values.verdict + ": " + (payload.values.comment || "no comment") };
    }

    const ask = (asking, prs) => {
      if (!asking) return null;
      const pr = prs.find(p => p.id === asking.id);
      if (asking.kind === "merge") return sheet({ title: "Merge #" + pr.id + "?", line: pr.title + " · " + pr.note,
        actions: [{ label: "Cancel", onPress: "close" }, { label: "Merge", onPress: "merged", payload: pr.id }] });
      return sheet({ title: "Review #" + pr.id,
        fields: [{ name: "comment", label: "Comment" },
                 { name: "verdict", label: "Verdict", options: ["Approve", "Request changes", "Comment"] }],
        actions: [{ label: "Cancel", onPress: "close" }, { label: "Send", onPress: "sent" }] });
    };

    export function view({ state }) {
      return stack({ gap: 12, padding: { x: 28, y: 18 }, grow: true },
        row({ gap: 8 },
          text("Open PRs", { style: "title" }),
          loop({ property: "opacity", from: 0.35, to: 1, period: 1400 },
            shape({ kind: "circle", fill: "working", width: 8, height: 8, label: "Live" })),
          spacer(),
          text(state.said, { style: "caption" })),
        stack({ reorder: "moved", gap: 0, fill: "overlay", radius: 10, label: "Open pull requests" },
          state.prs.map(p => row({ key: p.id, gap: 10, padding: { x: 14, y: 11 }, label: p.title,
              menu: [{ label: "Merge…", onPress: "merge", payload: p.id }, { label: "Review…", onPress: "review", payload: p.id }] },
            shape({ kind: "circle", fill: p.color, width: 8, height: 8 }),
            text("#" + p.id, { style: "caption" }),
            text(p.title),
            spacer(),
            text(p.note, { style: "caption", color: p.color })))),
        canvas({ label: "Branches", height: 260 },
          shape({ kind: "path", d: "M 84 126 C 110 126 100 52 128 52 M 84 126 C 110 126 100 126 128 126 M 84 126 C 110 126 100 200 128 200",
                  stroke: "textFaint", strokeWidth: 1.5, width: 300, height: 240 }),
          stack({ key: "main", x: 20, y: 108, padding: { x: 12, y: 9 }, fill: "surface", stroke: "hairline", radius: 9 }, text("main", { font: "mono" })),
          state.prs.slice(0, 3).map((p, i) => stack({ key: p.id, x: 128, y: 30 + i * 74, gap: 1, padding: { x: 12, y: 7 }, fill: "surface",
                                                      stroke: "hairline", radius: 9 },
            text("#" + p.id, { font: "mono" }), text(p.note, { style: "caption", color: p.color })))),
        ask(state.asking, state.prs));
    }

    """
}
#endif
