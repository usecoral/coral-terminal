import CoralHistory
import CoralKit
import CryptoKit
import Observation
import SwiftUI

/// Which picture each image of a conversation is (T5.7), for the thumbnails under a sent message. A session
/// file names its images by where they sit in it (`ConversationImage`); a thumbnail needs a file of the tab's
/// own (`PastedImage`). An image whose number the tab's images already answer for costs nothing. Any other is
/// read from the session file once, off the main thread, and kept in the tab's images: under its number when the
/// file is a Claude Code session's (its numbers name one image each); else as the image that message was found to
/// be before, the one with the same bytes, or the pasted image it is a re-written copy of
/// (`PastedImageStore.adopt(_:tab:at:message:)`), so reading the same conversation again stores nothing twice
/// and one picture isn't listed twice.
@MainActor
@Observable
final class TranscriptImages {
    /// What a message shows in an image's place.
    enum Shown: Equatable {
        case image(PastedImage)
        /// Being read from the session file: a box of the thumbnail's size holds its place.
        case loading
        /// Its bytes can't be read or are no picture: nothing shows, and its "[Image #N]" stays in the text.
        case gone
    }

    private struct Key: Hashable {
        let tab: String
        let image: ConversationImage
    }

    /// The stored image each one turned out to be. In memory: after a relaunch the bytes are read once more and
    /// the store knows the picture again by them.
    private var kept: [Key: String] = [:]
    private var gone: Set<Key> = []
    @ObservationIgnored private var reading: [Key: Task<Void, Never>] = [:]
    @ObservationIgnored private let gate = Gate()
    /// Reads one image's bytes from its session file. Blocking, so it is called off the main thread. Tests give
    /// their own.
    @ObservationIgnored var read: @Sendable (ConversationImage) -> Data? = { ConversationReader.imageData($0) }

    /// What shows for `image` in `tab` now, without reading anything.
    func shown(_ image: ConversationImage, in tab: String, ui: WorkspaceUI) -> Shown {
        if let known = Self.numbered(image, in: tab, ui: ui) { return .image(known) }
        let key = Key(tab: tab, image: image)
        let found = kept[key].flatMap { id in ui.images.images(for: tab).first { $0.id == id } }
            ?? ui.images.known(message: Self.message(image), tab: tab)
        if let found {
            // As this message calls it: Codex starts its numbers over in every message, so the store keeps none.
            var named = found
            named.number = image.number
            return .image(named)
        }
        return gone.contains(key) ? .gone : .loading
    }

    /// A short key for one image of a conversation, by where it sits in its file: what the store keeps beside the
    /// picture it was found to be, in place of the file's path.
    nonisolated static func message(_ image: ConversationImage) -> String {
        let place = "\(image.file)|\(image.offset)|\(image.length)|\(image.index)"
        return SHA256.hash(data: Data(place.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The tab's image the file's number names, when that is sure: the tab runs the very Claude Code session
    /// this file is the record of, so "[Image #7]" here is its image 7. (The sample images answer in every tab.)
    static func numbered(_ image: ConversationImage, in tab: String, ui: WorkspaceUI) -> PastedImage? {
        guard let number = image.number else { return nil }
        let running = ui.claudeSession(tab)
        guard running == nil || running == session(ofFile: image.file) else { return nil }
        return ui.pastedImage(number: number, in: tab)
    }

    /// The session a Claude Code file is the record of: its name. nil for any other file (a Codex rollout).
    nonisolated static func session(ofFile path: String) -> String? {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return ClaudeImageFiles.isSessionID(name) ? name : nil
    }

    /// Reads `image` from its session file and keeps it in the tab's images. Nothing when it shows already or
    /// is known to be gone; asked again while it is being read, it waits for that read. `sentAt`: when its
    /// message was sent, the time a new copy is filed under.
    func load(_ image: ConversationImage, sentAt: Date?, in tab: String, ui: WorkspaceUI) async {
        guard shown(image, in: tab, ui: ui) == .loading else { return }
        let key = Key(tab: tab, image: image)
        if let task = reading[key] { return await task.value }
        let task = Task { @MainActor [read, gate] in
            await gate.enter()
            // The tab's images as they are now: the bytes are read, looked at and compared off the main actor.
            let (have, limits) = (ui.images.images(for: tab), ui.images.limits)
            let prepared = await Task.detached(priority: .userInitiated) {
                read(image).flatMap { PastedImageStore.prepare($0, among: have, limits: limits) }
            }.value
            gate.leave()
            await self.keep(prepared, as: key, sentAt: sentAt, in: ui.images)
            self.reading[key] = nil
        }
        reading[key] = task
        await task.value
    }

    private func keep(_ prepared: PastedImageStore.Prepared?, as key: Key, sentAt: Date?,
                      in store: PastedImageStore) async {
        var stored: PastedImage?
        if let prepared {
            if let number = key.image.number, let session = Self.session(ofFile: key.image.file) {
                stored = await store.adopt(prepared, number: number, tab: key.tab, session: session, at: sentAt)
            } else {
                stored = await store.adopt(prepared, tab: key.tab, at: sentAt, message: Self.message(key.image))
            }
        }
        withAnimation(Motion.standard) {
            // It is in a sent message, so it is sent.
            if let stored { store.markSent([stored]) }
            kept[key] = stored?.id
            if stored == nil { gone.insert(key) } else { gone.remove(key) }
        }
    }

    /// Two reads at a time, the newest ask first: a long conversation asks for all its pictures at once, top to
    /// bottom, and the reader is looking at its end.
    @MainActor
    private final class Gate {
        private var free = 2
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func enter() async {
            if free > 0 {
                free -= 1
                return
            }
            await withCheckedContinuation { waiting.append($0) }
        }

        func leave() {
            if let next = waiting.popLast() { next.resume() } else { free += 1 }
        }
    }
}

/// What the Chat's messages need to show their images: the window's stores and the tab they are in. Put in the
/// environment by the canvas; absent (a render, a test), a message shows its text as the file has it.
@MainActor
struct ChatImages {
    let ui: WorkspaceUI
    let tab: String

    func shown(_ image: ConversationImage) -> TranscriptImages.Shown {
        ui.chats.transcriptImages.shown(image, in: tab, ui: ui)
    }

    func load(_ image: ConversationImage, sentAt: Date?) async {
        await ui.chats.transcriptImages.load(image, sentAt: sentAt, in: tab, ui: ui)
    }

    /// The message's words without the placeholders of the images that show under it. One whose picture is gone
    /// keeps its "[Image #N]" in the text.
    func text(of entry: ConversationEntry) -> String {
        guard !entry.images.isEmpty else { return entry.text }
        return ConversationReader.text(entry.text, without: entry.images.filter { shown($0) != .gone })
    }
}

extension EnvironmentValues {
    @Entry var chatImages: ChatImages? = nil
}

/// The images of a sent message (T5.7), under its bubble on the right: thumbnails 72 × 96, 6 pt apart, in more
/// rows when one isn't enough. A click (or Space or Return) opens Quick Look on this message's images. One
/// still being read from the session file is a box of the same size, so nothing moves when it arrives.
struct PromptImages: View {
    let entry: ConversationEntry
    let context: ChatImages

    /// The message has been on screen: only then are its pictures read.
    @State private var seen = false

    static let thumb = CGSize(width: 72, height: 96)
    static let gap: CGFloat = 6

    var body: some View {
        let shown = entry.images.map { context.shown($0) }
        let pictures = Self.pictures(shown)
        let loading = shown.filter { $0 == .loading }.count
        if !pictures.isEmpty || loading > 0 {
            ChipFlow(spacing: Self.gap, trailing: true) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, state in
                    switch state {
                    case .image(let picture):
                        ImageThumbnail(image: picture, size: Self.thumb) { press in open(picture, among: pictures, press) }
                            .transition(.opacity)
                    case .loading:
                        let shape = RoundedRectangle(cornerRadius: ImageThumbnail.radius)
                        shape.fill(Theme.overlay(0.06))
                            .overlay(shape.strokeBorder(Theme.hairline(0.10), lineWidth: 1))
                            .frame(width: Self.thumb.width, height: Self.thumb.height)
                            .accessibilityLabel("Loading image")
                            .transition(.opacity)
                    case .gone:
                        EmptyView()
                    }
                }
            }
            .animation(Motion.standard, value: shown)
            .onSeenInScroll { seen = true }
            .task(id: Ask(seen: seen, loading: loading)) {
                guard seen else { return }
                for image in entry.images where !Task.isCancelled {
                    await context.load(image, sentAt: entry.at)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(pictures.count == 1 ? "1 image" : "\(pictures.count) images")
        }
    }

    private struct Ask: Hashable {
        let seen: Bool
        let loading: Int
    }

    /// The pictures that show, in the message's order: what Quick Look moves among.
    nonisolated static func pictures(_ shown: [TranscriptImages.Shown]) -> [PastedImage] {
        shown.compactMap { if case .image(let picture) = $0 { picture } else { nil } }
    }

    private func open(_ picture: PastedImage, among pictures: [PastedImage], _ press: ImageThumbnail.Press) {
        guard let index = pictures.firstIndex(where: { $0.id == picture.id }) else { return }
        ImageQuickLook.show(pictures, at: index, from: press.frame)
        // A click leaves the keyboard where it was, in the message box, for when the panel closes.
        if !press.byKey { context.ui.focusComposer() }
    }
}

extension View {
    /// Runs `action` when the view comes into the visible part of its scroll view. Before macOS 15 a view can't
    /// ask that, so there it runs as soon as the view is made, on screen or not.
    @ViewBuilder
    func onSeenInScroll(_ action: @escaping () -> Void) -> some View {
        if #available(macOS 15.0, *) {
            onScrollVisibilityChange(threshold: 0.01) { visible in
                if visible { action() }
            }
        } else {
            onAppear(perform: action)
        }
    }
}
