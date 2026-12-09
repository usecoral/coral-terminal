import AppKit
import ImageIO
import SwiftUI

/// A pasted image, small (T5.7): the picture filling the frame from its top, a hairline, and "#N" in a pill at
/// the bottom left once the agent's number is known. It acts as a button: a click, Space or Return opens it.
///
///     ImageThumbnail(image: image, size: CGSize(width: 72, height: 96)) { press in
///         ImageQuickLook.show(images, at: index, from: press.frame)
///     }
///
/// The bitmap is read off the main thread at the size it shows (`ImageBitmaps`), never the whole picture.
struct ImageThumbnail: View {
    /// How it was opened, and from where.
    struct Press {
        /// Where the thumbnail is on screen (AppKit's screen coordinates), for Quick Look's zoom.
        let frame: NSRect?
        /// By Space or Return: the keyboard stays on the thumbnail. A click's goes back to where it was.
        let byKey: Bool
    }

    let image: PastedImage
    var size = CGSize(width: 66, height: 88)
    /// A row of thumbnails that moves the keyboard among them gives its own focus, by image id.
    var focus: FocusState<String?>.Binding? = nil
    let action: (Press) -> Void

    @State private var bitmap: CGImage?
    @State private var hovering = false
    @State private var pressed = false
    @State private var anchor = ScreenAnchor.Box()
    @FocusState private var ownFocus: Bool
    @Environment(\.displayScale) private var scale
    /// Off while the thumbnail is mounted but can't be seen (a closed inspector): no picture is decoded for it.
    @Environment(\.isEnabled) private var isEnabled

    static let radius: CGFloat = 8

    private var focused: Bool { focus.map { $0.wrappedValue == image.id } ?? ownFocus }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius)
        let pixels = ImageBitmaps.pixels(for: image.pixelSize, in: size, scale: scale, fill: true)
        return focusing(
            ZStack(alignment: .bottomLeading) {
                Theme.overlay(0.06)
                if let bitmap {
                    Image(decorative: bitmap, scale: scale)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .clipped()
                        .transition(.opacity)
                }
                if let number = image.number {
                    Text("#\(number)")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.onToast)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Theme.toast.opacity(0.82), in: .rect(cornerRadius: 4))
                        .padding(5)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(focused ? Theme.coral : Theme.hairline(hovering ? 0.24 : 0.10),
                                        lineWidth: focused ? 1.5 : 1))
            .background(ScreenAnchor(box: anchor))
            .scaleEffect(pressed ? 0.97 : 1)
            .opacity(pressed ? 0.85 : 1)
            .contentShape(shape)
            .onTapGesture { run(byKey: false) }
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        )
        .onKeyPress(keys: [.return, .space]) { _ in
            run(byKey: true)
            return .handled
        }
        .animation(Motion.hover, value: focused)
        .animation(Motion.hover, value: pressed)
        .animation(Motion.hover, value: image.number)
        .task(id: ImageBitmaps.Ask(file: image.file, pixels: pixels, wanted: isEnabled)) {
            await ImageBitmaps.show(image.file, pixels: pixels, wanted: isEnabled, in: $bitmap)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ImageWords.spoken(image))
        .accessibilityHint("Opens Quick Look")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { run(byKey: true) }
    }

    /// Reached by Tab and by a row's own arrows; the coral edge is the focus ring, as on the app's other cards.
    @ViewBuilder
    private func focusing(_ content: some View) -> some View {
        if let focus {
            content.focusable().focusEffectDisabled().focused(focus, equals: image.id)
        } else {
            content.focusable().focusEffectDisabled().focused($ownFocus)
        }
    }

    /// A short dip, as a pressed button gives, for a click and a key alike.
    private func run(byKey: Bool) {
        pressed = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(110))
            pressed = false
        }
        action(Press(frame: anchor.frame, byKey: byKey))
    }
}

/// An invisible AppKit view behind a SwiftUI one, to ask where that one is on screen: Quick Look zooms out of a
/// rect in screen coordinates, which SwiftUI's own frames don't give.
struct ScreenAnchor: NSViewRepresentable {
    @MainActor
    final class Box {
        fileprivate weak var view: NSView?

        /// The view's frame on screen now; nil while it is in no window.
        var frame: NSRect? {
            guard let view, let window = view.window else { return nil }
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
    }

    let box: Box

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        box.view = view
    }
}

/// Small bitmaps of pasted images (T5.7), made with ImageIO at the pixel size they show: a 66 pt thumbnail of a
/// phone screenshot decodes a few thousand pixels, never the whole picture. A few are kept in memory by file and
/// size; a file's name never names another picture, so nothing here goes stale.
enum ImageBitmaps {
    /// The most pixels a bitmap made here has on its longest side, whatever the picture: a strip a few pixels
    /// wide and millions tall, filling a thumbnail by its width, would otherwise be decoded nearly whole.
    nonisolated static let most = 4096

    /// The longest side, in pixels, a picture `pixelSize` large needs to fill `box` points (or fit inside it) on
    /// a `scale` screen. Never more than the picture has, and never more than `most`.
    nonisolated static func pixels(for pixelSize: CGSize, in box: CGSize, scale: CGFloat, fill: Bool) -> Int {
        let longest = max(pixelSize.width, pixelSize.height)
        guard pixelSize.width > 0, pixelSize.height > 0, box.width > 0, box.height > 0 else { return 1 }
        let across = box.width * scale / pixelSize.width
        let down = box.height * scale / pixelSize.height
        let factor = min(fill ? max(across, down) : min(across, down), 1)
        // Rounded up, but for the dust a division leaves: 372.0000001 is 372.
        return max(1, min(most, Int((min(longest * factor, CGFloat(most)) - 1e-6).rounded(.up))))
    }

    /// The file's picture no larger than `pixels` on its longest side, turned the way it shows. Reads the disk
    /// and decodes: never on the main thread.
    nonisolated static func downsampled(_ file: URL, pixels: Int) -> CGImage? {
        guard pixels > 0, pixels <= most,
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// What a view's picture depends on: its `.task` runs again when any of it changes.
    struct Ask: Hashable {
        let file: URL
        let pixels: Int
        /// False while the view can't be seen: nothing is decoded for it then.
        var wanted = true
    }

    /// Puts the picture for `file` into a view's `bitmap`: one shown before at once, a new one faded in once it
    /// is made. Nothing while it isn't `wanted`, and what the view already shows stays.
    @MainActor
    static func show(_ file: URL, pixels: Int, wanted: Bool = true, in bitmap: Binding<CGImage?>) async {
        guard wanted else { return }
        if let known = cached(file, pixels: pixels) {
            bitmap.wrappedValue = known
            return
        }
        let loaded = await load(file, pixels: pixels)
        guard !Task.isCancelled else { return }
        withAnimation(Motion.hover) { bitmap.wrappedValue = loaded }
    }

    /// The bitmap for `file` at `pixels`, from memory or made on a background thread and kept.
    static func load(_ file: URL, pixels: Int) async -> CGImage? {
        if let known = cached(file, pixels: pixels) { return known }
        let made = await Task.detached(priority: .userInitiated) {
            downsampled(file, pixels: pixels).map(Bitmap.init)
        }.value
        guard let made else { return nil }
        cache.kept.setObject(made, forKey: key(file, pixels), cost: made.image.bytesPerRow * made.image.height)
        return made.image
    }

    nonisolated static func cached(_ file: URL, pixels: Int) -> CGImage? {
        cache.kept.object(forKey: key(file, pixels))?.image
    }

    private nonisolated static func key(_ file: URL, _ pixels: Int) -> NSString {
        "\(pixels)|\(file.path)" as NSString
    }

    /// A bitmap is never changed once made, so it can cross threads.
    private final class Bitmap: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    /// About 24 MB of thumbnails at most; the system drops them sooner when memory is short. `NSCache` locks
    /// itself, so any thread may use it.
    private final class Cache: @unchecked Sendable {
        let kept = NSCache<NSString, Bitmap>()

        init() {
            kept.countLimit = 120
            kept.totalCostLimit = 24 << 20
        }
    }

    private nonisolated static let cache = Cache()
}
