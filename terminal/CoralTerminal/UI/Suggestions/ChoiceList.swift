import AppKit
import SwiftUI
import TerminalKit

/// T1.9 (AC3): what a surface's Tab list shows. zsh's own completion read the choices (`ShellEvent.Kind.choices`);
/// the list is only their look, and a pick goes back to zsh, which puts it in itself.
struct ShownChoices: Equatable {
    var session: UUID
    var list: UInt32
    var items: [ShellChoice]
    /// The cursor's cell in the host's screen, which the list hangs from.
    var column: UInt16
    var row: UInt16
}

/// How a choice reads in the list. Pure.
enum ChoiceText {
    static func title(_ choice: ShellChoice) -> String { title(word: choice.word, folder: choice.kind == .folder) }
    static func line(_ choice: ShellChoice) -> String? { line(choice.line) }
    static func spoken(_ choice: ShellChoice) -> String {
        spoken(word: choice.word, line: choice.line, folder: choice.kind == .folder)
    }

    /// The word without zsh's quoting (`my\ dir` reads `my dir`); a folder ends in "/".
    static func title(word: String, folder: Bool) -> String {
        var out = ""
        var escaped = false
        for c in word {
            if c == "\\" && !escaped {
                escaped = true
                continue
            }
            escaped = false
            out.append(c)
        }
        if folder, !out.hasSuffix("/") { out += "/" }
        return printable(out)
    }

    /// zsh's line after its "--", first letter capitalized; nil when it has none (a file, a bare word).
    static func line(_ zshLine: String) -> String? {
        guard let range = zshLine.range(of: " -- ") else { return nil }
        let text = printable(zshLine[range.upperBound...].trimmingCharacters(in: .whitespaces))
        guard let first = text.first else { return nil }
        return first.uppercased() + text.dropFirst()
    }

    /// What VoiceOver says for a row.
    static func spoken(word: String, line zshLine: String, folder: Bool) -> String {
        [title(word: word, folder: folder) + (folder ? ", folder" : ""), line(zshLine)].compactMap { $0 }
            .joined(separator: ", ")
    }

    /// Control and bidi characters out: the text came from the shell.
    private static func printable(_ text: some StringProtocol) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { s in
            !(s.value < 0x20 || s.value == 0x7f || (0x80..<0xa0).contains(s.value)) && !s.properties.isBidiControl
        }))
    }
}

@MainActor @Observable
final class ChoiceListState {
    var items: [ShellChoice] = []
    var selection = 0
    var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    @ObservationIgnored var pick: (Int) -> Void = { _ in }
}

/// The list (Figma AC3): the words in the terminal's font, each with its line, and the keys under them.
struct ChoiceListView: View {
    let state: ChoiceListState

    static let maxRows = 8
    static let rowHeight: CGFloat = 29
    static let rowGap: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: Self.rowGap) {
                        ForEach(state.items.indices, id: \.self) { i in
                            ChoiceRowView(choice: state.items[i], selected: i == state.selection,
                                          wordWidth: wordWidth, font: Font(state.font)) { state.pick(i) }
                                .id(i)
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .frame(height: listHeight)
                .onChange(of: state.selection) { _, now in proxy.scrollTo(now) }
            }
            footer
        }
        .padding(7)
        .frame(width: width)
        .floatingCard(cornerRadius: 12, hairline: Theme.popoverHairline, shadow: Theme.popoverShadow, shadowRadius: 18,
                      shadowY: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choices")
    }

    private var listHeight: CGFloat {
        let rows = CGFloat(min(state.items.count, Self.maxRows))
        return rows * Self.rowHeight + max(rows - 1, 0) * Self.rowGap
    }

    /// The word column: as wide as the longest word, within reason.
    private var wordWidth: CGFloat {
        let longest = state.items.map { ChoiceText.title($0).count }.max() ?? 0
        let advance = ("M" as NSString).size(withAttributes: [.font: state.font]).width
        return min(max(CGFloat(longest) * advance, 40), 240)
    }

    private var width: CGFloat {
        let hasLines = state.items.contains { ChoiceText.line($0) != nil }
        return hasLines ? min(wordWidth + 420, 640) : max(wordWidth + 40, 220)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Text("↑↓ move")
            Text("↵ fill in")
            Text("esc close")
        }
        .font(TypeScale.small)
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Arrow keys move, Return fills it in, Escape closes")
    }
}

private struct ChoiceRowView: View {
    let choice: ShellChoice
    let selected: Bool
    let wordWidth: CGFloat
    let font: Font
    let pick: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 12) {
                Text(ChoiceText.title(choice))
                    .font(font)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: wordWidth, alignment: .leading)
                if let line = ChoiceText.line(choice) {
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: ChoiceListView.rowHeight)
            .background(Theme.overlay(selected ? 0.08 : hovering ? 0.05 : 0), in: .rect(cornerRadius: 7))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.10), lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: selected)
        .accessibilityLabel(ChoiceText.spoken(choice))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A panel that never takes the keyboard: the terminal keeps it, and sends the list its keys.
private final class ChoicePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The list's window: a child of the terminal's window, under the cursor (over it when there's no room below). It
/// rises 6 pt into place as it fades in, and fades out fast.
@MainActor
final class ChoiceListController {
    static let rise: CGFloat = 6
    /// Room around the card for its shadow; clear, so clicks there reach the terminal.
    static let shadowRoom: CGFloat = 24
    /// Between the line and the card.
    static let gap: CGFloat = 6

    let state = ChoiceListState()
    private(set) var shown: ShownChoices?
    private var panel: ChoicePanel?
    private var hosting: NSHostingView<AnyView>?
    private var closing = 0

    /// Shows `choices` under the line whose first cell is `lineStart` (screen coordinates) in `parent`, its left edge
    /// lined up with the line's (Figma AC3).
    func show(_ choices: ShownChoices, lineStart cell: CGRect, in parent: NSWindow, font: NSFont, reduceMotion: Bool,
              pick: @escaping (Int) -> Void) {
        let fresh = shown == nil
        shown = choices
        state.items = choices.items
        state.selection = 0
        state.font = font
        state.pick = pick
        closing += 1
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.appearance = parent.effectiveAppearance
        hosting?.layoutSubtreeIfNeeded()
        let size = hosting?.fittingSize ?? .zero
        let pad = Self.shadowRoom
        let visible = parent.screen?.visibleFrame ?? parent.frame
        var x = cell.minX - pad
        x = min(max(x, visible.minX - pad), visible.maxX - size.width + pad)
        let below = cell.minY - Self.gap - size.height + pad
        let fitsBelow = below + pad >= max(parent.frame.minY, visible.minY)
        let y = fitsBelow ? below : cell.maxY + Self.gap - pad
        let final = CGRect(x: x, y: y, width: size.width, height: size.height)
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
        }
        guard fresh || !panel.isVisible else {
            panel.setFrame(final, display: true)
            return
        }
        // Rises from below; over the cursor it comes down instead, toward the line it belongs to.
        let start = reduceMotion ? final : final.offsetBy(dx: 0, dy: fitsBelow ? -Self.rise : Self.rise)
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(final, display: true)
        }
    }

    func move(by step: Int) {
        guard !state.items.isEmpty else { return }
        let count = state.items.count
        state.selection = (state.selection + step + count) % count
    }

    /// Hides it with a short fade (at once with `animated` false).
    func hide(animated: Bool = true) {
        guard shown != nil, let panel else { return }
        shown = nil
        closing += 1
        let ticket = closing
        guard animated, panel.isVisible else { return takeDown(ticket) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in MainActor.assumeIsolated { self?.takeDown(ticket) } })
    }

    /// Off screen, unless it was shown again since `ticket`.
    private func takeDown(_ ticket: Int) {
        guard closing == ticket, let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func makePanel() -> ChoicePanel {
        let panel = ChoicePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                                defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.animationBehavior = .none
        let view = NSHostingView(rootView: AnyView(ChoiceListView(state: state).padding(Self.shadowRoom)))
        view.sizingOptions = [.intrinsicContentSize]
        panel.contentView = view
        hosting = view
        return panel
    }
}
