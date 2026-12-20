import Foundation

extension PartGuide {
    /// K3 · window actions from views (docs/39 section 3, Lane B): `run(…)`, a press's `action` list, `copy`, links.
    /// The names and tiers are the app's (`CoralAction.Name.fromViews`), held to this text by its tests.
    static var actionsSection: Section {
        Section(markdown: { _ in actionsMarkdown }, hostNames: ["run", "copy"])
    }

    /// The names a view may run with no card, the ones Coral asks about first, and the ones it never runs.
    public static let freeActions = [
        "tab.focus {tab}", "tab.next", "tab.previous", "tab.back", "tab.forward", "tab.new {project?}", "tab.rename {tab, name?}", "tab.pin {tab}",
        "tab.move {tab, index}", "split.new", "split.zoom", "split.separate {tab}", "split.focus.left", "split.focus.right",
        "project.switch {project}", "project.jump {place}", "project.all", "project.rename {project, name?}", "agent.focus {tab}",
        "agent.next", "agent.previous", "agents.order {tabs}", "layout.use {layout}", "yours.show {view}", "window.minimize",
        "window.zoom", "window.fullscreen", "settings.open {section?}", "look.appearance {appearance}", "look.theme {theme}", "search.open",
        "project.move {project, index}", "tab.peek {tab}", "terminal.scroll {to?, pages?}", "app.hide",
        "yours.open {view, as}", "layout.set {layout}", "app.help", "app.whats_new", "overlay.close {id?}",
        "app.zoom_in", "app.zoom_out", "app.zoom_reset", "app.feedback", "terminal.search {text?}",
        "tab.settle {tab?}", "tab.unsettle {tab}", "tab.snooze {tab?, until?}", "tab.wake {tab}",
    ]
    public static let askedActions = ["tab.close {tab}", "group.close {group}", "project.add {folder}", "window.close",
                                      "project.remove {project}"]
    public static let neverActions = ["clipboard.write", "server.stop", "server.start", "server.open", "server.preview", "layout.reset", "tab.handoff",
                                      "tab.reopen", "recipe.save"]

    private static var actionsMarkdown: String {
        func list(_ names: [String]) -> String { names.map { "`\($0)`" }.joined(separator: ", ") }
        return """
        ## Coral's actions

        A button's `action: { action: "tab.focus", args: { tab } }`, a list of up to 8 (`action: [ … ]`, in order; its layout changes land together or not at all), or `run(name, args, { onResult })` from `coral/host` inside `onEvent` runs one of Coral's own actions in the window that shows the view. Only from a person's press, menu item, key, Return or mod command, never from `tick`, a data change or an `onResult`; what opens, switches or moves the keys only from a press, a menu item, a command or a pointer down. 8 a press, 30 every 10 s.
        - Free: \(list(freeActions)), and the layout's five. `tab.new` is always a Terminal; `tab.rename` names Terminals only; `look.appearance` is `"light"`, `"dark"` or `"system"`; `look.theme` is a theme's name: `coral`, `black` or a file of `themes/` that loads.
        - Coral asks the person first, every time, on its own card naming the mod: \(list(askedActions)). Never in a list. After Cancel the mod's next card waits 30 s. A project a mod added gets no mod's yes from elsewhere.
        - Never: \(list(neverActions)).
        - herdr's names: `space.move` is `project.move` (`index` is its ⌃ place from 0, ⌃1 being 0, among the projects Coral's Projects lists: `workspace.projects` without Home), `space.close` is `project.remove` (the view's own project or one with the person's yes; its tabs close, its files stay, Undo brings it back), `terminal.peek` is `tab.peek` (Coral's look-only card over the canvas, a tab of the view's own project; the view sees nothing of it), `mod.open`, `tab.new { mod }` and `pane.split { mod }` are `yours.open { view, as: "tab" | "pane" | "floating" }` (the mod's own view; `props`, an object of at most 64 KB, is what that view reads as `props` until the next open, as herdr's `openOverlay({ props })`: with the list in a block of the layout's tree (a block is its own copy), a row opens its detail with `yours.open { view: "<folder>", as: "floating", props: { detail } }`, and the mod's own view, whose `props` has `detail`, draws only the detail. Closed, it forgets them. A floating panel opened so holds the keys: Esc closes it, as its × does; any other key gives them back to the tab), `layout.set { layout }` takes a whole layout file (`api` 1 or 2), held to every layout rule (needs you, search and switching stay), written as the person's own layout, never Coral's, with Undo. `terminal.scroll { to: "top" | "bottom" }` or `{ pages: -2 }` moves the open tab's view of its history. `app.help` opens Settings › Keyboard shortcuts; `app.whats_new` opens Coral's What's new page in the browser (once a press, on its own). `overlay.close` closes the view's own floating panel, as its × does, else the peek; `{ id: "terminal-peek" }` only the peek. `tab.settle` is the person's Put away (no tab: the open one): the tab leaves the list, keeps running, and `tab.next`, `tab.previous` and the moves skip it; `tab.unsettle`, opening it or its agent needing the person brings it back. Saved with the tab. `tab.snooze { tab?, until? }` is Put away until a time (`until`: ISO 8601, or "indefinitely"; none is tomorrow 9:00): it comes back by itself then, or early when its agent needs the person or gets a message; `tab.wake` brings it back now. `app.zoom_in`, `app.zoom_out` and `app.zoom_reset` are View › Bigger, Smaller and Actual Size: the open tab's text a point at a time over Settings' size (the Chat face: the chat's text). `app.feedback` opens Coral's Send Feedback sheet, empty; only the person sends it. `terminal.search { text? }` opens the open tab's find bar (Terminal face) with that text (one line, 200 bytes); the view learns nothing of what it finds. The last two run from a press, never a pointer's down.
        - The mod's own commands: `run("<id>.<name>")` sends `onEvent("command", { name })` to the mod's copies in the window, as its ⌘K row does. Only a command listed under `keys` in `mod.json`, no args, from a press (never from a command), on its own.
        - Not here, by rule: `terminal.paste`, `terminal.copy` and `send` (a view never types into a program or fills the clipboard from one; an agent takes a mod's text through `agent.send`, after Coral's ask), `mod.clone` and `layout.clone` (they write files), `app.update`, `app.quit` and other mods' commands.
        - While an agent's question is up, nothing that moves the canvas runs.
        - `copy(text)`: once a press, up to 64 KB; Coral's toast says "Copied by" and the mod's name. `url.open { url }`: needs `"opens": ["links"]` under powers (the card asks once), http, https or mailto (a subject at most) only, never this Mac, once a press.
        - `onResult` gets `{ ok: true }` or `{ ok: false, error }`; every refusal is in `.log`.

        """
    }
}
