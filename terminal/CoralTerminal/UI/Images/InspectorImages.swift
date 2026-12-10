import AppKit
import Observation
import SwiftUI

/// What a window remembers about its inspector's Images (T5.7), in memory: which tabs show every image, and the
/// ask to put the keyboard on the first one (Show Images, ⇧⌘I).
@MainActor
@Observable
final class ImagesPanel {
    /// The tabs whose section shows all of its images, not only the newest few.
    private(set) var expanded: Set<String> = []
    /// Bumped to move keyboard focus to the first thumbnail; the section watches the number, so asking twice works
    /// twice.
    private(set) var focusRequest = 0
    /// The keyboard is on one of the section's thumbnails (the section says so).
    @ObservationIgnored var hasFocus = false

    /// How many thumbnails a folded section shows: two rows of three.
    nonisolated static let folded = 6
    nonisolated static let perRow = 3

    func isExpanded(_ tab: String) -> Bool { expanded.contains(tab) }

    func toggle(_ tab: String) {
        if !expanded.insert(tab).inserted { expanded.remove(tab) }
    }

    func focusFirst() { focusRequest += 1 }

    /// A tab's images as its section and Quick Look list them: in the order they were pasted, oldest first, the
    /// way the agent counts them (#1 #2 #3).
    nonisolated static func ordered(_ images: [PastedImage]) -> [PastedImage] { images }

    /// What Quick Look moves among when it opens on `image` from the terminal's card: the tab's sent images and
    /// this one, each once, in pasted order.
    nonisolated static func quickLook(_ image: PastedImage, among all: [PastedImage]) -> [PastedImage] {
        ordered(all.filter { $0.sent || $0.id == image.id })
    }

    /// The thumbnails a section shows: the newest six, or all of them once expanded. In pasted order either way.
    nonisolated static func shown(_ images: [PastedImage], expanded: Bool) -> [PastedImage] {
        let ordered = ordered(images)
        return expanded ? ordered : Array(ordered.suffix(folded))
    }

    /// The fold button's words, or nil when everything fits without one.
    nonisolated static func foldTitle(count: Int, expanded: Bool) -> String? {
        guard count > folded else { return nil }
        return expanded ? "Show less" : "Show all \(count)"
    }

    /// Where the keyboard goes from thumbnail `index` of `count` for an arrow: a place left or right, a row up
    /// or down. nil at an edge, where it stays.
    nonisolated static func move(from index: Int, by key: KeyEquivalent, count: Int) -> Int? {
        let step = switch key {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -perRow
        case .downArrow: perRow
        default: 0
        }
        let next = index + step
        return step != 0 && (0..<count).contains(next) ? next : nil
    }
}

/// The inspector's "Images" (T5.7), between This turn and Can reach: the open tab's pasted images that were sent in
/// a message (`SentImages`; one still in the agent's draft isn't listed) as thumbnails, three to a row, in the
/// order they were pasted. The newest six show; "Show all N" opens the rest in place. A click, or Space or
/// Return on one, opens Quick Look on it with the tab's other images an arrow away. Nothing shows while the tab
/// has no sent image.
struct InspectorImages: View {
    let ui: WorkspaceUI
    let tab: String
    /// The inspector shows this tab now: the agent's own files are looked for once (`refresh`).
    var onScreen = true

    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let thumb = CGSize(width: 66, height: 88)
    static let gap: CGFloat = 8
    /// How often the agent's files are looked for again while the inspector shows the tab: a folder listing.
    static let refreshEvery: Duration = .seconds(5)

    /// How many of the tab's images were sent in a message, the ones listed here: the inspector animates its
    /// sections when this starts or stops being zero.
    var count: Int { ui.images.sentImages(for: tab).count }

    /// Changes when the inspector should ask for the agent's files again: it came on screen, or shows another tab.
    var refreshKey: String? { onScreen ? tab : nil }

    func refresh() {
        if onScreen { ui.refreshImages(for: tab) }
    }

    var body: some View {
        let all = ui.images.sentImages(for: tab)
        let expanded = ui.imagesPanel.isExpanded(tab)
        let shown = ImagesPanel.shown(all, expanded: expanded)
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Images")
                        .font(TypeScale.section)
                        .foregroundStyle(Theme.textTertiary)
                    Spacer(minLength: 8)
                    if let title = ImagesPanel.foldTitle(count: all.count, expanded: expanded) {
                        FoldButton(title: title, expanded: expanded) {
                            withAnimation(reduceMotion ? Motion.hover : Motion.standard) { ui.imagesPanel.toggle(tab) }
                        }
                        .transition(.opacity)
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.thumb.width), spacing: Self.gap),
                                         count: ImagesPanel.perRow),
                          alignment: .leading, spacing: Self.gap) {
                    ForEach(shown) { image in
                        ImageThumbnail(image: image, size: Self.thumb, focus: $focused) { press in
                            open(image, among: ImagesPanel.ordered(all), press: press)
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .animation(reduceMotion ? Motion.hover : Motion.standard, value: shown.map(\.id))
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    guard let index = shown.firstIndex(where: { $0.id == focused }),
                          let next = ImagesPanel.move(from: index, by: press.key, count: shown.count)
                    else { return .ignored }
                    focused = shown[next].id
                    return .handled
                }
                // Esc gives the keyboard back to the tab.
                .onKeyPress(.escape) {
                    guard focused != nil else { return .ignored }
                    ui.focusTerminal()
                    return .handled
                }
            }
            .onChange(of: ui.imagesPanel.focusRequest) { focused = shown.first?.id }
            .onChange(of: focused) { _, now in ui.imagesPanel.hasFocus = now != nil }
            .onChange(of: shown.map(\.id)) { _, ids in
                // The focused thumbnail folded away or was deleted: the keyboard moves to the first one left.
                if let focused, !ids.contains(focused) { self.focused = ids.first }
                // A Quick Look panel that shows a deleted image drops it.
                ImageQuickLook.prune()
            }
            // A closed inspector keeps its sections mounted: nothing in this one takes the keyboard, is read by
            // VoiceOver or decodes a picture until it shows.
            .disabled(!onScreen)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Images")
            .accessibilityHidden(!onScreen)
            .transition(.opacity)
        }
    }

    private func open(_ image: PastedImage, among all: [PastedImage], press: ImageThumbnail.Press) {
        guard let index = all.firstIndex(where: { $0.id == image.id }) else { return }
        ImageQuickLook.show(all, at: index, from: press.frame)
        // A click leaves the keyboard where it was, in the tab, for when the panel closes.
        if !press.byKey { ui.focusTerminal() }
    }
}

/// "Show all 9" and "Show less": small and faint like the section's other header button, secondary on hover.
private struct FoldButton: View {
    let title: String
    let expanded: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TypeScale.rowSubtitle)
                .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                .contentTransition(.opacity)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityHint(expanded ? "Shows only the newest images" : "Shows every image pasted in this tab")
    }
}

extension WorkspaceUI {
    /// Whether a tab has images for its inspector: pasted ones that were sent in a message.
    func hasImages(_ tab: String?) -> Bool {
        tab.map { !images.sentImages(for: $0).isEmpty } ?? false
    }

    /// What Show Images (⇧⌘I) needs of the open tab: at least one image, in a layout that has the inspector.
    func canShowImages(_ tab: String?) -> Bool {
        layout.columns.contains(.inspector) && hasImages(tab)
    }

    /// What a pane's image underlines depend on besides the screen: the tab's images where a number can name one
    /// (only Claude Code's do, `pastedImage`), and the sample ones, which every tab finds. nil while there is
    /// none of either, and then no screen is read for placeholders.
    func imageMarksKey(for tab: String) -> Int? {
        let own = claudeSession(tab) == nil ? [] : images.images(for: tab)
        let samples = SampleImages.State.shared.tabs
        guard !own.isEmpty || !samples.isEmpty else { return nil }
        var hasher = Hasher()
        for image in own {
            hasher.combine(image.id)
            hasher.combine(image.number)
            hasher.combine(image.session)
        }
        hasher.combine(samples)
        return hasher.finalize()
    }
}

extension WorkspaceWindowController {
    /// Whether Show Images can run: the open tab is on screen with at least one image, in a window whose layout
    /// has the inspector, and no sheet is up.
    var canShowImages: Bool {
        window.attachedSheet == nil && !ui.homeShown && !ui.connectionsShown
            && ui.canShowImages(model.selectedTabID)
    }

    /// Show Images (⇧⌘I, T5.7): opens the inspector when it is closed and puts the keyboard on the first
    /// thumbnail. False when the open tab has no images.
    func showImages() -> Bool {
        guard canShowImages else { return false }
        // Run from the ⌘K box: it closes without handing the keyboard back to the tab.
        if ui.searchShown { ui.closeSearch(refocus: false) }
        let wasClosed = !ui.inspectorShown
        if wasClosed { ui.toggleInspector() }
        ui.imagesPanel.focusFirst()
        if wasClosed {
            // The pane is sliding in: asked once more when it is there, should the keyboard not have landed.
            Task { @MainActor [panel = ui.imagesPanel] in
                try? await Task.sleep(for: .milliseconds(350))
                if !panel.hasFocus { panel.focusFirst() }
            }
        }
        return true
    }

    /// View › Show Images: keyed as set in Settings, and dimmed while the open tab has no images.
    func validateShowImages(_ item: NSMenuItem) -> Bool {
        if let command = CoralAction.Name.imagesShow.shortcuts.first {
            let combo = ShortcutMap.combo(command, overrides: TerminalSettings.shared.shortcuts)
            item.keyEquivalent = ShortcutKeys.menuKey(combo)
            item.keyEquivalentModifierMask = ShortcutKeys.modifiers(combo)
        }
        return canShowImages
    }
}
