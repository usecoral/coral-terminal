import AppKit
import CoralKit
import CoralParts
import SwiftUI
import UniformTypeIdentifiers

/// `onDrop: "name"` and `dragFile: "path"` on any node (docs/39 section 6.1, Lane E; Figma "K7 · files", K7.1).
///
/// - Drop in: while the person drags files from Finder over the node, Coral outlines it in the accent color with a
///   pill on its top edge naming the mod ("Drop into Notes inbox"), so a mod can't pass for another app's drop well.
///   Only the innermost node with `onDrop` lights up. On drop the files go to the app's file broker (`ModFiles.drop`),
///   never the runner, and the mod hears `onEvent(name, { files: [{ id, name, size }], payload? })`, as a press.
/// - Drag out: the node can be dragged to Finder or a terminal as the file it names (`src/app.ts` in the project,
///   `data:notes.md` in its own folder), as the broker checked it when the drag began.
struct PartDrop: ViewModifier {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var targeted = false
    @State private var size = CGSize.zero

    /// The handler's name, when the node names one.
    static func handler(_ node: PartNode) -> String? {
        guard let name = node.text("onDrop"), !name.isEmpty, name.utf8.count <= 64 else { return nil }
        return name
    }

    /// The file the node offers to drag out, when it names one.
    static func dragPath(_ node: PartNode) -> String? {
        guard let path = node.text("dragFile"), !path.isEmpty, path.utf8.count <= ModFileRules.pathBytes else { return nil }
        return path
    }

    /// Below this the pill doesn't fit: the outline alone, the mod's name in VoiceOver's words.
    static let pillRoom = CGSize(width: 120, height: 40)

    func body(content: Content) -> some View {
        content
            .modifier(DropIn(node: node, targeted: $targeted))
            // Only while files are over it: an overlay that is always there would make VoiceOver read the mod's area as a
            // group of its own (K6's finding).
            .overlay {
                if targeted, Self.handler(node) != nil {
                    highlight.transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                }
            }
            .animation(.easeOut(duration: targeted ? 0.12 : 0.15), value: targeted)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .modifier(DragOut(node: node))
    }

    @ViewBuilder private var highlight: some View {
        let radius = node.number("radius", in: 0...200) ?? 8
        let shape = RoundedRectangle(cornerRadius: radius)
        let high = contrast == .increased
        ZStack(alignment: .top) {
            shape.fill(Theme.dropTint)
            shape.strokeBorder(Theme.dropOutline, lineWidth: high ? 3 : 2)
            if size.width >= Self.pillRoom.width, size.height >= Self.pillRoom.height {
                Text("Drop into \(host?.modName ?? "this mod")")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.onDropPill)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Theme.dropPill))
                    .padding(.top, 8)
                    .padding(.horizontal, 8)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The drop itself: file URLs only, read from the drag's items, handed to the host.
    private struct DropIn: ViewModifier {
        let node: PartNode
        @Binding var targeted: Bool
        @Environment(\.partHost) private var host

        func body(content: Content) -> some View {
            if let name = PartDrop.handler(node), let host {
                content
                    .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                        let payload = node.props["payload"]
                        PartDrop.urls(providers) { urls in
                            if !urls.isEmpty { _ = host.dropFiles(urls, name, payload) }
                        }
                        return true
                    }
                    .accessibilityHint("Drop files into \(host.modName)")
            } else {
                content
            }
        }
    }

    /// The node as a file the person drags out, checked by the broker when the drag begins.
    /// The node as a file the person drags out, checked by the broker when the drag begins. The picture under the
    /// pointer is Coral's own, with the file's real name, never the mod's drawing of it.
    private struct DragOut: ViewModifier {
        let node: PartNode
        @Environment(\.partHost) private var host
        @State private var name: String?

        func body(content: Content) -> some View {
            if let path = PartDrop.dragPath(node), let host {
                content
                    .task(id: path) { name = host.dragFile(path, false)?.lastPathComponent }
                    .onDrag {
                        guard let url = host.dragFile(path, true), let provider = NSItemProvider(contentsOf: url) else { return NSItemProvider() }
                        provider.suggestedName = url.lastPathComponent
                        return provider
                    } preview: {
                        HStack(spacing: 6) {
                            Icon(name == nil ? .cancelCircle : .file, size: 14)
                            Text(name ?? "Not a file to drag")
                        }
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                    }
            } else {
                content
            }
        }
    }

    /// The file URLs in a drop, on the main actor, at most 32.
    static func urls(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
        let wanted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }.prefix(32)
        guard !wanted.isEmpty else { return done([]) }
        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var found: [URL] = []
        for provider in wanted {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { lock.withLock { found.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = lock.withLock { found }
            MainActor.assumeIsolated { done(urls) }
        }
    }
}
