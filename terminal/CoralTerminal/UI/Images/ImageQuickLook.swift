import AppKit
import QuickLookUI

/// Quick Look for pasted images (T5.7): the system's own panel on a list of them, so the arrows move between a
/// tab's images. One call from anywhere:
///
///     ImageQuickLook.show(images, at: 2, from: frameOnScreen)
///
/// The panel asks the responder chain who controls it. The app's delegate answers (below) for every window of
/// the app and hands it to this one object, which keeps the list.
@MainActor
final class ImageQuickLook: NSObject {
    static let shared = ImageQuickLook()

    private var items: [Item] = []
    private var start = 0
    /// Where the image the panel opened on is on screen, and which one it is: the panel zooms out of there and,
    /// closed on the same image, back into it.
    private var source: (id: String, frame: NSRect)?
    /// How many times the panel was handed its list (`take`): `show` sees from it whether the responder chain did.
    private var takes = 0

    /// Opens the panel on `images[index]`, the others a press of an arrow away. `frame`: where that image is on
    /// screen (AppKit's screen coordinates), for the zoom; nil fades in. Images whose file is gone are left out.
    /// False, with nothing opened, when the one asked for is gone itself: another image never opens in its place.
    @discardableResult
    static func show(_ images: [PastedImage], at index: Int, from frame: NSRect? = nil) -> Bool {
        guard let shown = present(images, at: index), let panel = QLPreviewPanel.shared() else { return false }
        let me = shared
        me.items = shown.images.map(Item.init)
        me.start = shown.index
        me.source = frame.map { (shown.images[shown.index].id, $0) }
        let before = me.takes
        panel.makeKeyAndOrderFront(nil)
        // Opening asks the responder chain, which hands the panel over (`beginPreviewPanelControl`). When that
        // didn't happen, the panel was up already and turns to this list, or no window of the app is key and it is
        // held directly.
        if me.takes == before { me.take(panel) }
        return true
    }

    /// Puts the panel away, when it shows.
    static func close() {
        guard let panel = visiblePanel else { return }
        panel.orderOut(nil)
    }

    /// Images were deleted (a tab's, or one taken out of the message box): a panel that shows any of them drops
    /// those, and closes when none is left. Call it wherever a list of pasted images changes on screen.
    static func prune() {
        let me = shared
        guard let panel = visiblePanel, panel.dataSource === me, !me.items.isEmpty else { return }
        let kept = me.items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard kept.count != me.items.count else { return }
        guard !kept.isEmpty else {
            me.items = []
            panel.orderOut(nil)
            return
        }
        // On the image it showed when that one is left, else the one that took its place.
        let showing = me.items.indices.contains(panel.currentPreviewItemIndex) ? me.items[panel.currentPreviewItemIndex].id : nil
        me.items = kept
        me.start = kept.firstIndex { $0.id == showing } ?? min(panel.currentPreviewItemIndex, kept.count - 1)
        panel.reloadData()
        panel.currentPreviewItemIndex = max(0, me.start)
    }

    private static var visiblePanel: QLPreviewPanel? {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return nil }
        return panel
    }

    /// The images whose file is still there, and where `images[index]` is among them. nil when that one's file
    /// is gone, or `index` names none. Pure but for `exists`.
    nonisolated static func present(_ images: [PastedImage], at index: Int,
                                    exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) })
        -> (images: [PastedImage], index: Int)? {
        guard images.indices.contains(index), exists(images[index].file) else { return nil }
        let kept = images.indices.filter { $0 == index || exists(images[$0].file) }
        guard let place = kept.firstIndex(of: index) else { return nil }
        return (kept.map { images[$0] }, place)
    }

    // MARK: The panel's controller

    /// Whether there is a list to show: the app's delegate takes the panel only then. The last list stays after
    /// the panel closes (it is asked about it while it zooms away); nothing else in the app opens the panel.
    var hasItems: Bool { !items.isEmpty }

    /// The panel reads its list from here, starting on the image asked for.
    func take(_ panel: QLPreviewPanel) {
        takes += 1
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        if items.indices.contains(start) { panel.currentPreviewItemIndex = start }
    }

    /// One image as the panel reads it, from any thread: its file, and "Image #2" for the title bar in place of
    /// the file's name.
    private final class Item: NSObject, QLPreviewItem {
        let id: String
        let url: URL
        let title: String

        init(_ image: PastedImage) {
            id = image.id
            url = image.file
            title = ImageWords.name(image)
        }

        var previewItemURL: URL! { url }
        var previewItemTitle: String! { title }
    }
}

extension ImageQuickLook: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items.indices.contains(index) ? items[index] : nil
    }

    /// The zoom's start and end: only for the image the panel opened on. Any other fades.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let source, (item as? Item)?.id == source.id else { return .zero }
        return source.frame
    }

    /// The panel's own keys are enough (arrows, Space, Esc); nothing else is handled here.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool { false }
}

/// The Quick Look panel asks the responder chain of the key window who controls it, and the app's delegate ends
/// every such chain: it answers while there are pasted images to show and hands the panel to `ImageQuickLook`.
/// AppKit declares these for any object, on no actor; the panel only ever calls them on the main thread.
extension AppDelegate {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { ImageQuickLook.shared.hasItems }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            if let panel { ImageQuickLook.shared.take(panel) }
        }
    }

    /// The panel is someone else's now, or closed: it may not be touched from here on, and nothing here does.
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}
