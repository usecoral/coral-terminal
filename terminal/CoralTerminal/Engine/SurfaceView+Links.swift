import AppKit
import GhosttyKit

/// Links in the terminal (screen 11, MD5 and MD6): the word under the pointer is read from the screen, and when it
/// is a web address or a file that exists, it underlines and, after a short rest, the pane shows its card. ⌘ down
/// underlines every link on screen; right-click gives the same actions as a menu.
extension SurfaceView {
    /// How long the pointer rests before the link under it underlines, and then before its card shows.
    static let hoverDelay: TimeInterval = 0.08
    static let cardDelay: TimeInterval = 0.32
    /// `window-padding-x` and `-y` in engine.conf: where the grid starts inside the view.
    static let gridInset = CGSize(width: 8, height: 6)

    /// One cell in points, and the grid's columns and rows, as Ghostty sizes them now (its cell-size action
    /// doesn't come on every path, so the surface is asked).
    var grid: (cell: CGSize, columns: Int, rows: Int)? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface)
        let scale = window?.backingScaleFactor ?? 2
        guard size.cell_width_px > 0, size.cell_height_px > 0 else { return nil }
        return (CGSize(width: CGFloat(size.cell_width_px) / scale, height: CGFloat(size.cell_height_px) / scale),
                Int(size.columns), Int(size.rows))
    }

    private var cellPoints: CGSize? { grid?.cell }

    /// The folder relative paths on screen are in: the one the shell last reported, else the one it started in.
    var linkFolder: String { shellFolder ?? startFolder }

    /// The link at a point in view coordinates (AppKit's, bottom-left origin), with its rect (top-left origin): the
    /// one hovered there, else a pasted image's placeholder, else a word that resolves without searching (clicks
    /// can't wait for a search).
    func link(at point: NSPoint) -> LinkHover.Spot? {
        let topLeft = CGPoint(x: point.x, y: bounds.height - point.y)
        if let hovered = links.hovered, hovered.rect.contains(topLeft) { return hovered }
        if let image = imageSpot(at: point) { return image }
        if let command = commandSpot(at: point) { return command }
        if let rule = ruleSpot(at: point) { return rule }
        if let add = addSpot(at: point) { return add }
        if let sql = sqlSpot(at: point) { return sql }
        guard let found = word(at: point) else { return nil }
        return TerminalLinks.link(found.text, folder: linkFolder).map { LinkHover.Spot(link: $0, rect: found.rect) }
    }

    /// The word under a point and its rect (top-left origin), read from the screen.
    func word(at point: NSPoint) -> (text: String, rect: CGRect)? {
        guard let cell = cellPoints else { return nil }
        let x = point.x - Self.gridInset.width
        let y = bounds.height - point.y - Self.gridInset.height
        guard x >= 0, y >= 0 else { return nil }
        let column = Int(x / cell.width)
        let row = Int(y / cell.height)
        let text = rowText(row)
        let word = text.flatMap { TerminalLinks.word(in: $0, column: column) }
        guard let word else { return nil }
        return (word.text, Self.rect(row: row, columns: word.columns, cell: cell))
    }

    /// Where cells `columns` of `row` are in the view (top-left origin), each `cell` in size. Pure.
    static func rect(row: Int, columns: Range<Int>, cell: CGSize) -> CGRect {
        CGRect(x: gridInset.width + CGFloat(columns.lowerBound) * cell.width,
               y: gridInset.height + CGFloat(row) * cell.height,
               width: CGFloat(columns.count) * cell.width, height: cell.height)
    }

    /// One row of the screen as text, as many cells as the view is wide.
    func rowText(_ row: Int) -> String? {
        guard let surface, let grid, row >= 0, row < grid.rows else { return nil }
        let columns = max(1, grid.columns)
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: 0,
                                      y: UInt32(row)),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                                          x: UInt32(columns - 1), y: UInt32(row)),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let bytes = text.text else { return "" }
        let line = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
        // A soft-wrapped row reads without a break; a hard break would only ever end it.
        return line.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? line
    }

    // MARK: Pointer

    /// The pointer moved: off the hovered link, the card goes (unless the pointer is on the card); resting on a new
    /// spot, the link there is looked up after `hoverDelay`. Never while a button is down (a selection drag).
    func pointerMoved(to point: NSPoint) {
        hoverWork?.cancel()
        let topLeft = CGPoint(x: point.x, y: bounds.height - point.y)
        if links.overCard || links.keeps(topLeft) { return }
        setHovered(nil)
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // A pasted image's "[Image #N]" (T5.7), or a command the agent asked for (AC1), comes before any link
            // its words could be.
            if let spot = self.imageSpot(at: point) ?? self.commandSpot(at: point) ?? self.ruleSpot(at: point)
                ?? self.addSpot(at: point) ?? self.sqlSpot(at: point).flatMap({ self.hasButtons($0) ? nil : $0 }) {
                self.setHovered(spot)
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.cardDelay))
                    self?.links.revealCard(for: spot)
                }
                return
            }
            guard let found = self.word(at: point) else { return }
            let folder = self.linkFolder
            // The screen is read here; whether the word is a file (maybe a project search) is found off the main thread.
            Task { [weak self] in
                let link = await Task.detached(priority: .userInitiated) {
                    TerminalLinks.link(found.text, folder: folder, search: true)
                }.value
                guard let self, let link, self.hoverWork?.isCancelled == false else { return }
                let spot = LinkHover.Spot(link: link, rect: found.rect)
                self.setHovered(spot)
                try? await Task.sleep(for: .seconds(Self.cardDelay))
                self.links.revealCard(for: spot)
            }
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    /// The pointer left the terminal: the card goes a moment later, unless the pointer went onto it.
    func pointerLeft() {
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.links.overCard else { return }
            self.setHovered(nil)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// ⌘ held for a moment underlines every link on screen (a quick ⌘C never flashes them); up takes them away.
    func commandChanged(_ down: Bool) {
        guard down else {
            links.setAll([])
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, NSEvent.modifierFlags.contains(.command), self.window?.isKeyWindow == true else { return }
            self.underlineAll()
        }
    }

    private func underlineAll() {
        guard let cell = cellPoints else { return }
        let rows = grid?.rows ?? 0
        var spots: [LinkHover.Spot] = []
        for row in 0..<rows {
            guard let text = rowText(row), !text.isEmpty else { continue }
            for found in TerminalLinks.links(in: text, folder: linkFolder) {
                spots.append(LinkHover.Spot(link: found.link, rect: Self.rect(row: row, columns: found.columns, cell: cell)))
            }
        }
        links.setAll(spots)
    }

    /// Sets the hovered link and the pointer: a hand over a link, the terminal's own pointer elsewhere.
    func setHovered(_ spot: LinkHover.Spot?) {
        guard spot != links.hovered else { return }
        links.set(spot)
        window?.invalidateCursorRects(for: self)
        if spot != nil { NSCursor.pointingHand.set() }
    }

    /// The hovered link's rect in AppKit's coordinates (bottom-left origin), for its hand cursor.
    var hoveredLinkRect: CGRect? {
        guard let rect = links.hovered?.rect else { return nil }
        return CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Actions

    /// Open on the right: the window shows the file beside the tab's chat (`surfaceOpensFile`).
    /// A web link in Coral's own preview, beside this terminal's tab (T5.21). Only web pages; the window decides.
    func openPreview(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        NotificationCenter.default.post(name: .surfaceOpensPreview, object: self, userInfo: ["session": session, "url": url])
    }

    func openOnRight(_ link: TerminalLink) {
        switch link {
        case .file(let path):
            NotificationCenter.default.post(name: .surfaceOpensFile, object: self,
                                            userInfo: ["session": session, "path": path])
        case .web(let url):
            TerminalLinkActions.openWeb(url)
        case .image, .command, .rule, .fileAdd, .sql:
            // An image opens in Quick Look (`quickLook`), never beside the chat; a command or a rule never opens.
            break
        }
    }

    /// The right-click menu for a link: the hover card's actions.
    func linkMenu(_ link: TerminalLink) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var actions = TerminalLinkActions.actions(for: link)
        // A command's Run says whose prompt it goes into, and waits for an empty prompt (AC3).
        var runs = true
        if case .command(let command) = link {
            let state = commandRunState
            actions = TerminalLinkActions.commandActions(command, agent: commandAgentName, ran: links.ranAt(command) != nil)
                .filter { $0.kind != .runCommand || state != .unavailable }
            runs = state == .ready
            // The menu shows what Run sends, and its warning, before the rows; one too long to show whole runs only
            // from the card.
            let shown = command.text.count <= 120
            if !shown { actions.removeAll { $0.kind == .runCommand } }
            let head = NSMenuItem(title: shown ? command.typed : String(command.typed.prefix(117)) + "…",
                                  action: nil, keyEquivalent: "")
            head.isEnabled = false
            menu.addItem(head)
            if let danger = command.danger {
                let warning = NSMenuItem(title: "⚠ \(danger) No undo.", action: nil, keyEquivalent: "")
                warning.isEnabled = false
                menu.addItem(warning)
            }
            menu.addItem(.separator())
        }
        for action in actions {
            let item = NSMenuItem(title: action.title, action: #selector(runLinkAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LinkMenuAction(link: link, kind: action.kind)
            item.isEnabled = action.kind != .runCommand || runs
            menu.addItem(item)
        }
        return menu
    }

    @objc private func runLinkAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? LinkMenuAction else { return }
        TerminalLinkActions.run(action.kind, link: action.link, from: self)
    }
}

private final class LinkMenuAction: NSObject {
    let link: TerminalLink
    let kind: TerminalLinkActions.Kind

    init(link: TerminalLink, kind: TerminalLinkActions.Kind) {
        self.link = link
        self.kind = kind
    }
}

/// What a terminal link can do, for the hover card and the right-click menu alike.
@MainActor
enum TerminalLinkActions {
    enum Kind: Sendable {
        case openRight, openEditor, reveal, copyPath, openBrowser, openPreview, copyLink, quickLook, copyImage
        case runCommand, pasteCommand, copyCommand
    }

    struct Action {
        let kind: Kind
        let title: String
        /// The first action is ⌘-click's.
        let primary: Bool
    }

    static func actions(for link: TerminalLink) -> [Action] {
        switch link {
        case .file:
            [Action(kind: .openRight, title: "Open on the right", primary: true),
             Action(kind: .openEditor, title: "Open in editor", primary: false),
             Action(kind: .reveal, title: "Reveal in Finder", primary: false),
             Action(kind: .copyPath, title: "Copy path", primary: false)]
        case .web(let url):
            // Settings › General › Preview: a localhost link's ⌘-click opens it beside the tab.
            TerminalSettings.shared.previewOpensLinks && PreviewPolicy.isLocal(url)
                ? [Action(kind: .openPreview, title: "Open in preview", primary: true),
                   Action(kind: .openBrowser, title: "Open in browser", primary: false),
                   Action(kind: .copyLink, title: "Copy link", primary: false)]
                : [Action(kind: .openBrowser, title: "Open in browser", primary: true),
                   Action(kind: .openPreview, title: "Open in preview", primary: false),
                   Action(kind: .copyLink, title: "Copy link", primary: false)]
        case .image:
            [Action(kind: .quickLook, title: "Quick Look", primary: true),
             Action(kind: .reveal, title: "Reveal in Finder", primary: false),
             Action(kind: .copyImage, title: "Copy image", primary: false)]
        case .command(let command):
            commandActions(command, agent: "the agent", ran: false)
        case .rule:
            // Allowing is the card's, a click with every rule in view; the quick way only copies.
            [Action(kind: .copyCommand, title: "Copy rule", primary: true)]
        case .fileAdd:
            [Action(kind: .copyCommand, title: "Copy lines", primary: true)]
        case .sql:
            [Action(kind: .openRight, title: "Open in SQL editor", primary: true),
             Action(kind: .copyCommand, title: "Copy SQL", primary: false)]
        }
    }

    /// A command's rows (AC1, AC2): Paste is ⌘-click's, always, so the quick way never runs anything. One that
    /// throws work away has Paste first and Run as "Run anyway".
    static func commandActions(_ command: AskedCommand, agent: String, ran: Bool) -> [Action] {
        let run = Action(kind: .runCommand,
                         title: command.danger != nil ? "Run anyway" : ran ? "Run again" : "Run in \(agent)",
                         primary: false)
        let paste = Action(kind: .pasteCommand, title: "Paste into the prompt", primary: true)
        let copy = Action(kind: .copyCommand, title: "Copy command", primary: false)
        return command.danger != nil ? [paste, run, copy] : [run, paste, copy]
    }

    /// `rect`: where the link is in the surface (top-left origin), for what opens from it (Quick Look's zoom).
    static func run(_ kind: Kind, link: TerminalLink, from surface: SurfaceView, at rect: CGRect? = nil) {
        switch (kind, link) {
        case (.quickLook, .image(let image)): surface.quickLook(image, from: rect)
        case (.reveal, .image(let image)): NSWorkspace.shared.activateFileViewerSelecting([image.file])
        case (.copyImage, .image(let image)):
            Task { [weak surface] in
                let copied = await ImageCopy.copy(image)
                if let surface { toast(copied ? "Image copied" : "That image is gone", from: surface) }
            }
        case (.openRight, .sql(let sql)): surface.openSQL(sql)
        case (.openRight, _): surface.openOnRight(link)
        case (.openEditor, .file(let path)): TextOpener.open(path)
        case (.reveal, .file(let path)): NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
        case (.copyPath, .file(let path)):
            Clipboard.copy(path)
            toast("Path copied", from: surface)
        case (.openBrowser, .web(let url)): openWeb(url)
        case (.openPreview, .web(let url)): surface.openPreview(url)
        case (.copyLink, .web(let url)):
            Clipboard.copy(url.absoluteString)
            toast("Link copied", from: surface)
        case (.runCommand, .command(let command)): surface.runCommand(command)
        case (.pasteCommand, .command(let command)): surface.pasteCommand(command)
        case (.copyCommand, .command(let command)):
            Clipboard.copy(command.text)
            toast("Command copied", from: surface)
        case (.copyCommand, .fileAdd(let add)):
            Clipboard.copy(add.lines.joined(separator: "\n") + "\n")
            toast(add.lines.count == 1 ? "1 line copied" : "\(add.lines.count) lines copied", from: surface)
        case (.copyCommand, .sql(let sql)):
            Clipboard.copy(sql)
            toast("SQL copied", from: surface)
        case (.copyCommand, .rule(let rule, _)):
            Clipboard.copy(rule.text)
            toast("Rule copied", from: surface)
        default: break
        }
    }

    /// A note at the bottom of the surface's window (`surfaceShowsToast`).
    static func toast(_ text: String, from surface: SurfaceView) {
        NotificationCenter.default.post(name: .surfaceShowsToast, object: surface, userInfo: ["text": text])
    }

    /// Only http and https ever open.
    static func openWeb(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }
}
