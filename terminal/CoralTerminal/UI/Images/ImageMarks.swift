import AppKit

// Pasted images on the Terminal face (T5.7): which "[Image #N]" on a surface's screen names an image, the dotted
// underlines that say so, and what a click on one does. The words are the agent's own; Coral only draws under them.

extension SurfaceView {
    /// The pasted image whose "[Image #N]" is at a point (view coordinates, AppKit's bottom-left origin), with
    /// the placeholder's rect (top-left origin). nil when the text there is no placeholder or its number names no
    /// image of this tab. A number the tab doesn't know asks once for the agent's own files (`refreshImages`,
    /// at most once a second), so an image pasted a moment ago is found.
    func imageSpot(at point: NSPoint) -> LinkHover.Spot? {
        guard let grid, let host = imageHost else { return nil }
        let x = point.x - Self.gridInset.width
        let y = bounds.height - point.y - Self.gridInset.height
        guard x >= 0, y >= 0 else { return nil }
        let column = Int(x / grid.cell.width)
        let row = Int(y / grid.cell.height)
        guard let text = rowText(row),
              let found = ImagePlaceholders.find(in: text).first(where: { $0.columns.contains(column) })
        else { return nil }
        let ui = host.window.ui
        var image = ui.pastedImage(number: found.number, in: host.tab)
        if image == nil {
            ui.refreshImages(for: host.tab)
            image = ui.pastedImage(number: found.number, in: host.tab) ?? imageWatch?.waiting[found.number]
        }
        return image.map {
            LinkHover.Spot(link: .image($0), rect: Self.rect(row: row, columns: found.columns, cell: grid.cell))
        }
    }

    /// Every "[Image #N]" on screen now, whole on one row: its number and its rect (top-left origin). One that
    /// wraps onto the next row is left out, as a link that wraps is (the screen is read row by row).
    /// `screen`: the screen's text as just read (`viewportText`). While no row above wraps, its line i is row i,
    /// so only the rows whose line holds a placeholder are read, each checked against its line; the first that
    /// differs (a row wrapped somewhere above) has every row read instead.
    func imagePlaceholders(in screen: String) -> [ImageMarkWatch.Placeholder] {
        guard let grid else { return [] }
        var found: [ImageMarkWatch.Placeholder] = []
        func take(_ text: String, row: Int) {
            for placeholder in ImagePlaceholders.find(in: text) {
                found.append(.init(number: placeholder.number,
                                   rect: Self.rect(row: row, columns: placeholder.columns, cell: grid.cell)))
            }
        }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        for (row, line) in lines.enumerated() where line.contains(ImagePlaceholders.marker) {
            guard row < grid.rows, let text = rowText(row), text == line else {
                found = []
                for row in 0..<grid.rows {
                    if let text = rowText(row) { take(text, row: row) }
                }
                return found
            }
            take(text, row: row)
        }
        return found
    }

    /// A rect of this view (top-left origin) on screen, in AppKit's screen coordinates; nil in no window.
    func onScreen(_ rect: CGRect) -> NSRect? {
        guard let window else { return nil }
        let inView = NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        return window.convertToScreen(convert(inView, to: nil))
    }

    /// Quick Look on a pasted image, with the tab's sent images an arrow away, in pasted order as the inspector
    /// lists them (this one among them even while it is still in the agent's draft). `rect`: its placeholder in this
    /// view, where the panel zooms from.
    func quickLook(_ image: PastedImage, from rect: CGRect?) {
        let all = imageHost.map { ImagesPanel.quickLook(image, among: $0.window.ui.images.images(for: image.tab)) } ?? []
        let frame = rect.flatMap(onScreen)
        let shown = all.firstIndex { $0.id == image.id }.map { ImageQuickLook.show(all, at: $0, from: frame) }
            ?? ImageQuickLook.show([image], at: 0, from: frame)
        if !shown { TerminalLinkActions.toast("That image is gone", from: self) }
    }

    /// The tab shows and has images: its placeholders are underlined from now on. `owner`: who asks (a pane).
    func watchImages(_ owner: UUID) {
        let watch = imageWatch ?? ImageMarkWatch(surface: self)
        imageWatch = watch
        watch.start(owner)
    }

    /// The pane that asked no longer shows this tab, or the tab has no images left.
    func unwatchImages(_ owner: UUID) {
        imageWatch?.stop(owner)
    }
}

/// Keeps a surface's image underlines (`LinkHover.marks`) under the placeholders while its tab shows and has
/// images. The screen is the engine's, drawn from its own thread with no word to the app, so this looks again when
/// the screen may have changed: output arrived (the feed says so once per ask), the view was scrolled or resized,
/// the tab's images changed, and twice a second for anything else (a scroll by key, the agent's session moving on).
/// A look is one read of the screen's text; on a screen that changed and holds "[Image #", the rows that hold it
/// are read once more for their cells. With no image a placeholder could name, none of this runs.
@MainActor
final class ImageMarkWatch {
    struct Placeholder: Equatable {
        let number: Int
        let rect: CGRect
    }

    /// The least time between two looks: each one reads the whole screen, so under a stream of output that is at
    /// most six or seven reads a second, not one per chunk.
    static let gap: TimeInterval = 0.15
    /// The slow look for what no signal tells of: once a second.
    static let tick: TimeInterval = 1

    private weak var surface: SurfaceView?
    private var owners: Set<UUID> = []
    private var timer: Timer?
    private var pending: DispatchWorkItem?
    private var lastLook: TimeInterval = 0
    /// The screen as last read, with the grid it was read in, and the placeholders found then.
    private var screen: String?
    private var grid: (cell: CGSize, columns: Int, rows: Int)?
    private var found: [Placeholder] = []
    /// Which numbers on screen that name no image are still worth asking the agent's files for.
    private var asks = ImageAsks()
    /// The images pasted into Claude Code and not sent yet, by the number its box shows for each (`waiting`).
    private(set) var waiting: [Int: PastedImage] = [:]

    /// Claude Code keeps its own copy of a pasted image, which says its number, only once the message is sent.
    /// Until then the newest numbers its box shows (the bottom `SentImages.bottomRows` rows) name the newest
    /// images Coral pasted, one for one: the highest number the newest image. A number the agent had a file for
    /// before an image's paste (`Handed.present`) is never that image's. Pure, so tests pin the rule.
    nonisolated static func waiting(in placeholders: [Placeholder], rows: Int, unsent: [PastedImage],
                                    handed: (String) -> PastedImageStore.Handed?) -> [Int: PastedImage] {
        let pasted = unsent.compactMap { image in handed(image.id).map { (image, $0) } }.sorted { $0.1.at < $1.1.at }
        guard !pasted.isEmpty else { return [:] }
        let low = CGFloat(max(0, rows - SentImages.bottomRows))
        let numbers = Set(placeholders.filter { $0.rect.height > 0 && $0.rect.minY / $0.rect.height >= low }
                              .map(\.number)).sorted()
        var out: [Int: PastedImage] = [:]
        for ((image, info), number) in zip(pasted.reversed(), numbers.reversed()) where !info.present.contains(number) {
            out[number] = image
        }
        return out
    }

    init(surface: SurfaceView) {
        self.surface = surface
    }

    func start(_ owner: UUID) {
        owners.insert(owner)
        guard timer == nil else {
            // Asked again: the tab's images changed.
            screenChanged()
            return
        }
        asks = ImageAsks()
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] timer in
            nonisolated(unsafe) let timer = timer
            MainActor.assumeIsolated {
                guard let self, self.surface != nil else {
                    timer.invalidate()
                    return
                }
                self.look()
            }
        }
        timer.tolerance = Self.tick / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    func stop(_ owner: UUID) {
        owners.remove(owner)
        guard owners.isEmpty, timer != nil else { return }
        timer?.invalidate()
        timer = nil
        pending?.cancel()
        pending = nil
        surface?.onNextOutput(nil)
        screen = nil
        grid = nil
        found = []
        surface?.links.setMarks([])
    }

    /// The screen may have changed: looks now, or once `gap` has passed since the last look.
    func screenChanged() {
        guard timer != nil, pending == nil else { return }
        let wait = max(0, Self.gap - (ProcessInfo.processInfo.systemUptime - lastLook))
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.look()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func look() {
        guard timer != nil, let surface else { return }
        lastLook = ProcessInfo.processInfo.systemUptime
        // Not while the window is hidden or behind others: the slow look picks it up when it is back.
        guard surface.window?.occlusionState.contains(.visible) == true else { return }
        // Asked before the screen is read, so output that lands in between still rings.
        surface.onNextOutput { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.screenChanged() } }
        }
        guard let text = surface.viewportText(), let now = surface.grid else {
            screen = nil
            found = []
            surface.links.setMarks([])
            return
        }
        if text != screen || grid.map({ $0 != now }) ?? true {
            screen = text
            grid = now
            found = text.contains(ImagePlaceholders.marker) ? surface.imagePlaceholders(in: text) : []
            asks.shows(found.map(\.number))
        }
        surface.links.setMarks(marks(on: surface))
    }

    /// The placeholders whose number names an image now. Asked every look, with no screen read: the agent's
    /// session can move on, or an image get its number, while the screen stays as it is.
    private func marks(on surface: SurfaceView) -> [LinkHover.Spot] {
        guard !found.isEmpty, let host = surface.imageHost else { return [] }
        let ui = host.window.ui
        var images: [Int: PastedImage] = [:]
        var missing: Set<Int> = []
        for number in Set(found.map(\.number)) {
            if let image = ui.pastedImage(number: number, in: host.tab) { images[number] = image } else { missing.insert(number) }
        }
        // A number on screen with no image may be one pasted a moment ago: the agent's files are asked, a few
        // times at most for each number, so text left from an earlier session doesn't keep the disk busy.
        let fresh = asks.due(missing, now: ProcessInfo.processInfo.systemUptime)
        if !fresh.isEmpty {
            ui.refreshImages(for: host.tab)
            for number in fresh { images[number] = ui.pastedImage(number: number, in: host.tab) }
        }
        waiting = ui.claudeSession(host.tab) == nil ? [:] : Self.waiting(
            in: found.filter { images[$0.number] == nil }, rows: grid?.rows ?? 0,
            unsent: ui.images.images(for: host.tab).filter { $0.number == nil && !$0.sent },
            handed: ui.images.handedInfo)
        images.merge(waiting) { known, _ in known }
        return found.compactMap { placeholder in
            images[placeholder.number].map { LinkHover.Spot(link: .image($0), rect: placeholder.rect) }
        }
    }
}

/// Which numbers on screen that name no image are still worth asking the agent's own files for (each ask lists a
/// folder or two): each number a few times, the asks a second apart, and again when the number shows once more
/// than it did, which may be a new paste. Past that it stays plain text until the pointer rests on it. Pure.
struct ImageAsks {
    /// How often one number is asked for.
    static let most = 3
    /// The least time between two asks: the store itself answers at most once a second.
    static let gap: TimeInterval = 1.1

    private var asked: [Int: Int] = [:]
    private var shown: [Int: Int] = [:]
    private var last: TimeInterval?

    /// The numbers of the placeholders on screen now, one entry for each placeholder. A number that left the
    /// screen is forgotten, so whatever a program prints, this holds no more than a screen's worth.
    mutating func shows(_ numbers: [Int]) {
        let counts = Dictionary(numbers.map { ($0, 1) }, uniquingKeysWith: +)
        // Kept only while the number shows no more often than it did: once more may be a new paste.
        asked = asked.filter { number, _ in
            let count = counts[number, default: 0]
            return count > 0 && count <= shown[number, default: 0]
        }
        shown = counts
    }

    /// The numbers among `missing` to ask for now; empty when none is due. Those returned count as asked.
    mutating func due(_ missing: Set<Int>, now: TimeInterval) -> Set<Int> {
        let fresh = missing.filter { asked[$0, default: 0] < Self.most }
        guard !fresh.isEmpty, last.map({ now - $0 >= Self.gap }) ?? true else { return [] }
        last = now
        for number in fresh { asked[number, default: 0] += 1 }
        return fresh
    }
}

/// "Copy image" on the terminal's card: the picture on the clipboard as a PNG, so it pastes anywhere.
@MainActor
enum ImageCopy {
    /// The image's file as PNG data: as it is when it is one, else written as one. nil when the file is gone or
    /// no longer reads as a picture.
    nonisolated static func png(of image: PastedImage) -> Data? {
        guard let data = try? Data(contentsOf: image.file) else { return nil }
        return try? PastedImageStore.png(from: data).data
    }

    /// Puts the image on the clipboard. Only ever from a person's own click. The file is read (and, when it is
    /// no PNG, written as one) off the main thread. False when there was nothing to copy.
    @discardableResult
    static func copy(_ image: PastedImage) async -> Bool {
        let data = await Task.detached(priority: .userInitiated) { png(of: image) }.value
        guard let data else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setData(data, forType: .png)
    }
}
