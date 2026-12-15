import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Screenshot anywhere (T5.21 phase 4, Figma LP8 to LP10), end to end: the key (⌃⇧⌘S unless set otherwise, the
/// View menu, ⌘K), Coral's consent card before macOS's Screen Recording prompt, the overlay over every screen, then
/// the card at the area, and from there to any agent in any window: Send as its own message, Add to message into its
/// box or prompt, or Copy and Save.
@MainActor
enum ScreenshotFlow {
    /// The agent the last screenshot went to, picked first next time while it is still open.
    static var lastTarget: String?
    private static var panel: ScreenshotPanel?
    private static var starting = false

    static var running: Bool { starting || ScreenshotOverlay.current != nil }

    static func start() {
        guard !running else { return }
        starting = true
        // An open card would be in the picture: it goes first.
        panel?.close()
        panel = nil
        Task { @MainActor in
            defer { starting = false }
            let front = WorkspaceWindowController.all.first { $0.window.isKeyWindow == true }?.window
            guard await ScreenshotConsent.ensure(on: front) else { return }
            let frozen: [ScreenCapture.Frozen]
            do {
                frozen = try await ScreenCapture.freeze()
            } catch {
                ScreenCapture.log.error("Couldn't take the screen: \(error.localizedDescription, privacy: .public)")
                return
            }
            let spots = ScreenCapture.spots()
            ScreenshotOverlay.run(frozen: frozen, spots: spots) { taken in
                if let taken { showCard(taken) }
            }
        }
    }

    // MARK: Where it goes

    /// Every agent tab in every Coral window, the front window's first.
    static func targets() -> [ScreenshotTarget] {
        let all = WorkspaceWindowController.all
        let front = all.filter { $0.window.isMainWindow == true }
        let others = all.filter { $0.window.isMainWindow != true }
        var list: [ScreenshotTarget] = []
        for controller in front + others {
            let model = controller.model
            for tab in model.tabs where tab.isAgent && model.launches[tab.id] != nil {
                let project: String = model.projects.first { $0.id == tab.projectID }?.name ?? ""
                list.append(ScreenshotTarget(id: tab.id, name: tab.agentName, project: project, status: tab.status))
            }
        }
        return list
    }

    /// Who the card picks first: the agent used last, else the open tab of the front window, else the first one.
    static func firstPick(_ targets: [ScreenshotTarget], last: String?, open: String?) -> String? {
        let ids = targets.map(\.id)
        if let last, ids.contains(last) { return last }
        if let open, ids.contains(open) { return open }
        return ids.first
    }

    /// The window and tab of a target, as they are now.
    static func find(_ id: String) -> (WorkspaceWindowController, TabItem)? {
        for controller in WorkspaceWindowController.all {
            if let tab = controller.model.tabs.first(where: { $0.id == id }) { return (controller, tab) }
        }
        return nil
    }

    // MARK: The card

    private static func showCard(_ taken: ScreenshotOverlay.Taken) {
        let list = targets()
        let open = WorkspaceWindowController.all.first { $0.window.isMainWindow == true }?.model.selectedTabID
            ?? WorkspaceWindowController.all.first?.model.selectedTabID
        let model = ScreenshotCardModel(taken: taken, targets: list, targetID: firstPick(list, last: lastTarget, open: open))
        model.send = { deliver($0, add: false) }
        model.add = { deliver($0, add: true) }
        model.copy = copy
        model.save = save
        model.close = { closeCard() }
        let panel = ScreenshotPanel(model: model)
        self.panel = panel
        panel.show(at: taken.rect)
    }

    static func closeCard() {
        panel?.close()
        panel = nil
    }

    private static func deliver(_ model: ScreenshotCardModel, add: Bool) {
        guard let id = model.targetID, case let (controller, tab)? = find(id) else {
            model.status = ("That agent's tab is closed. Pick another.", true)
            model.targets = targets()
            return
        }
        guard let png = model.png() else {
            model.status = ("Couldn't make the picture.", true)
            return
        }
        let note = model.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let problem = add ? controller.addScreenshot(png, note: note, to: tab)
            : controller.sendScreenshot(png, note: note, source: model.taken.source, to: tab)
        if let problem {
            model.status = (problem, true)
            return
        }
        lastTarget = id
        closeCard()
    }

    private static func copy(_ model: ScreenshotCardModel) {
        guard let png = model.png() else {
            model.status = ("Couldn't make the picture.", true)
            return
        }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png, forType: .png)
        model.status = ("Copied. Paste it anywhere.", false)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Screenshot copied"])
    }

    private static func save(_ model: ScreenshotCardModel) {
        guard let png = model.png(), let window = panel else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = fileName(Date())
        savePanel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        NSApp.activate()
        TrustSheets.run(savePanel, on: window) { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = savePanel.url else { return }
                do {
                    try png.write(to: url, options: .atomic)
                    model.status = ("Saved as \(url.lastPathComponent).", false)
                } catch {
                    model.status = ("Couldn't save it there.", true)
                }
            }
        }
    }

    #if DEBUG
    /// `-SampleScreenshot` (`SampleMenu`): the card for `picture` with a few shapes and a note, drawn into `out` from a
    /// window that never comes on screen.
    static func renderSample(picture: String, to out: String) {
        guard let data = FileManager.default.contents(atPath: picture), let source = NSImage(data: data),
              let image = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let scale: CGFloat = 2
        let rect = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let taken = ScreenshotOverlay.Taken(rect: rect, image: image, scale: scale, source: "Safari", wholeWindow: false)
        // Sample tabs run nothing, so they are no targets: a sample one stands in.
        let list = targets().isEmpty ? [ScreenshotTarget(id: "sample", name: "Claude 1", project: "core-api", status: .idle)] : targets()
        let model = ScreenshotCardModel(taken: taken, targets: list, targetID: list.first?.id)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        model.keep(ScreenshotShape(kind: .rectangle(CGRect(x: w * 0.05, y: h * 0.1, width: w * 0.4, height: h * 0.35))))
        model.keep(ScreenshotShape(kind: .arrow(from: CGPoint(x: w * 0.75, y: h * 0.75), to: CGPoint(x: w * 0.5, y: h * 0.35))))
        model.keep(ScreenshotShape(kind: .blur(CGRect(x: w * 0.55, y: h * 0.6, width: w * 0.35, height: h * 0.25))))
        model.keep(ScreenshotShape(kind: .text(at: CGPoint(x: w * 0.5, y: h * 0.12), "no label")))
        model.note = LaunchArgument.string("SampleScreenshotNote") ?? "On prod the card fields have no labels. Add them like staging."
        if LaunchArgument.integer("SampleScreenshotProblem") == 1 { model.status = ("Claude 1 is working. Send when it stops. Or press Add to message.", true) }
        let host = NSHostingView(rootView: ScreenshotCard(model: model, growsFrom: .top))
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                window.close()
            }
        }
    }
    #endif

    /// "Screenshot 2026-12-15 at 14.05.09.png", as macOS names its own.
    static func fileName(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(format.string(from: date)).png"
    }
}

/// The card's own window: floating over every app, taking keys without making Coral the front app, so the app in
/// the picture stays where it was.
final class ScreenshotPanel: NSPanel {
    let model: ScreenshotCardModel
    private var host: NSHostingView<ScreenshotCard>?

    init(model: ScreenshotCardModel) {
        self.model = model
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Opens beside `area` (global points), growing from its side.
    func show(at area: CGRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(area) } ?? NSScreen.main ?? NSScreen.screens[0]
        // The card's size, without its 24-point shadow margin on each side.
        let probe = NSHostingView(rootView: ScreenshotCard(model: model, growsFrom: .top))
        let full = probe.fittingSize
        let card = CGSize(width: full.width - 48, height: full.height - 48)
        let origin = ScreenshotGeometry.cardOrigin(area: area, card: card, visible: screen.visibleFrame)
        let below = origin.y + card.height <= area.minY
        let host = NSHostingView(rootView: ScreenshotCard(model: model, growsFrom: below ? .top : .bottom))
        self.host = host
        contentView = host
        setFrame(CGRect(x: origin.x - 24, y: origin.y - 24, width: full.width, height: full.height), display: false)
        makeKeyAndOrderFront(nil)
    }

    /// R C A P T B pick a tool when no field has the keys; ⌘Z takes the last shape back.
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, !(firstResponder is NSText), let key = event.charactersIgnoringModifiers,
           let tool = ScreenshotTool.forKey(key) {
            model.endTyping()
            model.tool = tool
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods == .command, event.charactersIgnoringModifiers == "z", !(firstResponder is NSText), model.undo() { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The card grows its height when a status line comes: keep its top where it was.
    override func setContentSize(_ size: NSSize) {
        let top = frame.maxY
        super.setContentSize(size)
        setFrameTopLeftPoint(CGPoint(x: frame.minX, y: top))
    }
}
