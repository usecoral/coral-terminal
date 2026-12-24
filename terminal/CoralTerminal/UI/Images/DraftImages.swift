import AppKit
import Observation
import os
import SwiftUI

/// The images waiting in a tab's message box (T5.7): pasted with ⌘V, shown as chips above the text, sent with the
/// next message. Per tab, in the order they were pasted, kept beside the draft text (`ChatStore`) for as long as
/// the window is open, so they are still there after another tab or the Terminal face. Only which images wait is
/// kept here: the pictures are the store's (`PastedImageStore`), and a chip whose file is gone is gone too.
@MainActor
@Observable
final class DraftImages {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "images")

    /// Each tab's waiting images by id, in pasted order.
    private var ids: [String: [String]] = [:]

    /// The tab's waiting images, in pasted order: those the store still has.
    func images(for tab: String, in store: PastedImageStore) -> [PastedImage] {
        guard let waiting = ids[tab], !waiting.isEmpty else { return [] }
        let stored = store.images(for: tab)
        return waiting.compactMap { id in stored.first { $0.id == id } }
    }

    /// ⌘V put this image data in the tab's message box: saves it and adds it after the others. nil, with one line
    /// logged and nothing added, when it couldn't be saved. Here and now: for a PNG, which is kept as it is.
    @discardableResult
    func add(_ data: Data, tab: String, store: PastedImageStore, at date: Date = .now) -> PastedImage? {
        do {
            return added(try store.save(data, tab: tab, at: date), store: store)
        } catch {
            Self.log.error("Couldn't save an image pasted in the message box: \(PastedImageStore.brief(error), privacy: .public)")
            return nil
        }
    }

    /// The same for data that has to be made into a PNG first (a TIFF), off the main actor.
    @discardableResult
    func addConverted(_ data: Data, tab: String, store: PastedImageStore, at date: Date = .now) async -> PastedImage? {
        do {
            return added(try await store.saveConverted(data, tab: tab, at: date), store: store)
        } catch {
            Self.log.error("Couldn't save an image pasted in the message box: \(PastedImageStore.brief(error), privacy: .public)")
            return nil
        }
    }

    /// The same for a picture file dropped on the box. nil when it can't be kept as an image: it goes as a file then.
    func addDropped(_ file: URL, tab: String, store: PastedImageStore) async -> PastedImage? {
        await store.saveDropped(file, tab: tab).map { added($0, store: store) }
    }

    /// A saved image takes its place after the others. The store is told it waits here, so it is never dropped
    /// to make room and no Return in the terminal sends it.
    private func added(_ image: PastedImage, store: PastedImageStore) -> PastedImage {
        ids[image.tab, default: []].append(image.id)
        store.waiting.insert(image.id)
        return image
    }

    /// "Remove image": out of the message box and deleted from the store, since it was never sent.
    func remove(_ image: PastedImage, store: PastedImageStore) {
        ids[image.tab]?.removeAll { $0 == image.id }
        store.remove(image)
    }

    /// Backspace at the start of the text: removes the last image, as mail and chat apps do. nil with none there.
    @discardableResult
    func removeLast(tab: String, store: PastedImageStore) -> PastedImage? {
        guard let last = images(for: tab, in: store).last else { return nil }
        remove(last, store: store)
        return last
    }

    /// The message goes out: its images leave the box (their files stay, they are the tab's images now).
    func take(_ tab: String, store: PastedImageStore) -> [PastedImage] {
        let taken = images(for: tab, in: store)
        ids[tab] = nil
        store.waiting.subtract(taken.map(\.id))
        return taken
    }

    /// Images of a message that didn't go out come back, in front of any pasted since.
    func restore(_ images: [PastedImage], tab: String, store: PastedImageStore) {
        guard !images.isEmpty else { return }
        let back = images.map(\.id)
        ids[tab] = back + (ids[tab] ?? []).filter { !back.contains($0) }
        store.waiting.formUnion(back)
    }

    /// Whether Backspace should take the last chip: only in a box with no text at all, on a fresh press of the
    /// key, and never while an input method is composing. Held down to erase a sentence, the key stops at the
    /// start of the text and takes no image with it; with words in the box the chips are only taken by their ×.
    nonisolated static func backspaceTakesImage(empty: Bool, repeating: Bool, composing: Bool) -> Bool {
        empty && !repeating && !composing
    }
}

/// The message box's images (T5.7), a row of chips above the text in pasted order: a small thumbnail, "Image" and
/// a × each, then its files (`DraftFiles`) with their icon and name. A click on a thumbnail (or Space or Return on it) opens Quick Look on the draft's images; × takes
/// the image out. Tab reaches the chips before the text.
struct DraftImageChips: View {
    let images: [PastedImage]
    let remove: (PastedImage) -> Void
    var files: [StartFile] = []
    var removeFile: (StartFile) -> Void = { _ in }
    /// Quick Look opened from a click: the keyboard goes back to the text.
    let opened: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ChipFlow(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                DraftImageChip(image: image) { press in
                    ImageQuickLook.show(images, at: index, from: press.frame)
                    if !press.byKey { opened() }
                } remove: {
                    remove(image)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            }
            ForEach(files) { file in
                StartFileChip(file: file) { removeFile(file) }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(files.isEmpty ? "Images in this message" : "Attached to this message")
    }
}

private struct DraftImageChip: View {
    let image: PastedImage
    let open: (ImageThumbnail.Press) -> Void
    let remove: () -> Void

    @State private var bitmap: CGImage?
    @State private var hoveringRemove = false
    @State private var hoveringThumb = false
    @State private var anchor = ScreenAnchor.Box()
    @FocusState private var focused: Bool
    @Environment(\.displayScale) private var scale

    static let thumb = CGSize(width: 26, height: 26)

    var body: some View {
        let pixels = ImageBitmaps.pixels(for: image.pixelSize, in: Self.thumb, scale: scale, fill: true)
        HStack(spacing: 7) {
            thumbnail
                .task(id: ImageBitmaps.Ask(file: image.file, pixels: pixels)) {
                    await ImageBitmaps.show(image.file, pixels: pixels, in: $bitmap)
                }
            Text("Image")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .accessibilityHidden(true)
            Button(action: remove) {
                Text("×")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hoveringRemove ? Theme.textSecondary : Theme.textTertiary)
                    .frame(width: 16, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .onHover { over in withAnimation(Motion.hover) { hoveringRemove = over } }
            .tip("Remove image")
            .accessibilityLabel("Remove image")
        }
        .padding(.leading, 4)
        .padding(.trailing, 5)
        .frame(height: 34)
        .background(Theme.overlay(0.07), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
    }

    /// The picture, filling its square from the top. A button to the keyboard and VoiceOver; the coral edge is
    /// its focus ring, as on the inspector's thumbnails.
    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        return ZStack {
            Theme.overlay(0.06)
            if let bitmap {
                Image(decorative: bitmap, scale: scale)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: Self.thumb.width, height: Self.thumb.height, alignment: .top)
                    .clipped()
                    .transition(.opacity)
            }
        }
        .frame(width: Self.thumb.width, height: Self.thumb.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(focused ? Theme.coral : Theme.hairline(hoveringThumb ? 0.24 : 0.10),
                                    lineWidth: focused ? 1.5 : 1))
        .background(ScreenAnchor(box: anchor))
        .contentShape(shape)
        .onTapGesture { open(.init(frame: anchor.frame, byKey: false)) }
        .onHover { over in withAnimation(Motion.hover) { hoveringThumb = over } }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.return, .space]) { _ in
            open(.init(frame: anchor.frame, byKey: true))
            return .handled
        }
        .animation(Motion.hover, value: focused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ImageWords.spoken(image))
        .accessibilityHint("Opens Quick Look")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(.init(frame: anchor.frame, byKey: true)) }
    }
}
