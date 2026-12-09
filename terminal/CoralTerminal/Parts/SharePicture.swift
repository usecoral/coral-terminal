#if MAKE_IT_YOURS
import AppKit
import CoralParts
import SwiftUI

/// The `preview.png` a share of a layout or a theme puts at the repo's root (P8.2, docs/36 §17.3), drawn by Coral from
/// the private copy, as a mod's is from its view: the gallery shows what the shared files make, never a picture made
/// to look like something else.
///
/// - A layout: the window it makes, solved as the window solves it (`LayoutThumb`), with its own look's colors and
///   the theme it names, as Settings draws a layout the person kept.
/// - A theme: the Settings tile (`ThemeThumb`) at the gallery's size, a terminal in the theme's colors.
@MainActor
enum SharePicture {
    /// A layout's picture, in points, drawn at 1x: the gallery's card is a 16:10 picture.
    static let layoutSize = CGSize(width: 1280, height: 800)
    static let themeSize = CGSize(width: 1200, height: 750)
    /// Tests: what is drawn in place of the picture (nil for none), so a picture that can't be drawn is tried.
    static var drawnInstead: ((ShareDraft.Thing) -> Data?)?

    /// `layouts/<name>.json` of `folder` (the private copy), with the themes it names from the same copy. Nil when the
    /// file doesn't load.
    static func layout(_ name: String, in folder: ConfigFolder, dark: Bool) async -> Data? {
        guard let data = PartFiles.plainFile(at: folder.url.appendingPathComponent("layouts/\(name).json"), limit: PartFiles.layoutBytes),
              let layout = try? CoralLayout.load(data) else { return nil }
        // The copy's themes are read once, for this picture: none stays in the cache meant for the config folder.
        defer { LookThemes.shared.forget(folder) }
        let look = LookThemes.shared.shown(for: layout, fonts: false, in: folder)
        // A look of one theme is drawn in that theme's appearance, as its window would be.
        let scheme = look?.forcesDark ?? dark
        let terminal = look?.colors(dark: scheme)?.terminal ?? (scheme ? .dark : .light)
        let drawn = await blocks(of: layout, in: folder, dark: scheme, look: look)
        let view = ShareLayoutPicture(layout: layout, look: look, terminal: terminal, blocks: drawn)
            .padding(layoutPadding)
            .frame(width: layoutSize.width, height: layoutSize.height)
            .background(Theme.canvas)
            .environment(\.colorScheme, scheme ? .dark : .light)
        return await PartsTool.png(of: view, size: layoutSize, dark: scheme)
    }

    /// Each block of the layout's tree that holds a mod of the copy, drawn by that mod as the window would draw it
    /// there: the block's own props, at the block's size in the picture's window, with Coral's sample workspace (P8.7:
    /// before, every one was a coral box, so a layout's picture never showed what its mods draw). A mod that doesn't
    /// pass its check, or draws nothing, keeps the box.
    static func blocks(of layout: CoralLayout, in folder: ConfigFolder, dark: Bool, look: ShownLook? = nil) async -> [ShareLayoutPicture.Drawn] {
        var drawn: [ShareLayoutPicture.Drawn] = []
        // One run for each mod, props and size: a layout may show one view in several blocks alike (the window runs a
        // copy for each, and they draw the same with the sample's data). Nil: that mod didn't draw.
        struct Same: Hashable { let view: LayoutView; let width: CGFloat; let height: CGFloat }
        var ran: [Same: NSImage?] = [:]
        let scale = ShareLayoutPicture.scale(in: layoutInside)
        for block in LayoutThumb.frames(of: layout).blocks {
            // The room the picture shows: the block's frame less the inset its piece is drawn with, so the mod is drawn
            // at the shape it is shown in. Skipped where the picture skips the piece.
            let inset = ShareLayoutPicture.gap / 4 / scale
            let frame = block.frame.insetBy(dx: inset, dy: inset)
            guard frame.width * scale > 24, frame.height * scale > 24 else { continue }
            let room = CGSize(width: frame.width.rounded(), height: frame.height.rounded())
            let same = Same(view: block.view, width: room.width, height: room.height)
            if ran[same] == nil {
                let checked = await PartsTool.check(block.view.part, in: folder, dark: dark, slot: .window, props: block.view.props, room: room)
                var image: NSImage?
                if let source = checked.source, let tree = checked.trial?.tree, checked.trial?.passes == true,
                   let png = await PartsTool.picture(of: tree, source: source, dark: dark, slot: .window,
                                                     svgs: checked.trial?.svgs ?? [:], room: room, look: look) {
                    image = NSImage(data: png)
                }
                ran[same] = .some(image)
            }
            guard let image = ran[same] ?? nil else { continue }
            drawn.append(.init(frame: block.frame, image: image))
        }
        return drawn
    }

    /// Where a layout's window is drawn inside its picture: the picture less its padding.
    static let layoutInside = CGSize(width: layoutSize.width - 2 * layoutPadding, height: layoutSize.height - 2 * layoutPadding)
    static let layoutPadding: CGFloat = 48

    /// `themes/<name>.json` of `folder` (the private copy). Nil when it doesn't load.
    static func theme(_ name: String, in folder: ConfigFolder) async -> Data? {
        defer { LookThemes.shared.forget(folder) }
        guard let theme = LookThemes.shared.theme(name, in: folder) else { return nil }
        let colors = LookPalette.colors(theme: theme, said: [:], dark: !theme.isLight).terminal
        let view = VStack(alignment: .leading, spacing: 0) {
            TerminalSample(colors: colors, size: 32, swatches: false)
            Spacer(minLength: 32)
            TerminalSample.swatches(colors, size: 34)
        }
            .padding(.horizontal, 72)
            .padding(.vertical, 64)
            .frame(width: themeSize.width, height: themeSize.height, alignment: .topLeading)
            .background(TerminalColors.color(colors.background))
        return await PartsTool.png(of: view, size: themeSize, dark: !theme.isLight)
    }
}

extension SharePicture {
    /// A mod that only changes Claude's working words (SW, docs/36 §6.2) has no view to draw: its picture is Claude's
    /// own line as the card's still preview shows it (`ModConsentText.preview`), on a terminal in Coral's dark colors.
    /// Only Coral's cleaned words from its file, never an ask's answer. Nil when it has none to show.
    static func words(_ id: String, in folder: ConfigFolder) async -> Data? {
        guard let data = PartFiles.plainFile(at: folder.url.appendingPathComponent("\(PartFiles.modsName)/\(id)/\(PartFiles.manifestName)"),
                                             limit: PartFiles.manifestBytes),
              let manifest = try? JSONDecoder().decode(PartManifest.self, from: data), manifest.onlyChangesWords,
              let spinner = manifest.spinner, ModConsentText.preview(manifest) != nil else { return nil }
        // The same cleaned words the card's preview starts from, three at most: Claude's line at three moments.
        let words = Array(SpinnerWords.clean(spinner.words, limit: SpinnerWords.fileMax).prefix(3))
        let colors = TerminalColors.dark
        let text = TerminalColors.color(colors.foreground)
        let view = VStack(alignment: .leading, spacing: 34) {
            Text("> claude").foregroundStyle(text.opacity(0.6))
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                (Text("\u{273B} \(word)\u{2026}").foregroundStyle(Theme.coral)
                    + Text(index == 0 ? " " + ModConsentText.previewTail : "").foregroundStyle(text.opacity(0.45)))
                    .opacity(index == 0 ? 1 : 0.55)
                    .lineLimit(2)
            }
        }
            .font(.custom(BundledFonts.terminal, size: 30))
            .padding(.horizontal, 72)
            .padding(.vertical, 64)
            .frame(width: themeSize.width, height: themeSize.height, alignment: .leading)
            .background(TerminalColors.color(colors.background))
        return await PartsTool.png(of: view, size: themeSize, dark: true)
    }
}

/// A layout as the gallery shows it: the window it makes (`LayoutThumb`, with its look's paints), and in each piece
/// what goes there: rows in the sidebar and inspector, a terminal in the layout's colors in the canvas, each mod's
/// block as that mod draws it (`SharePicture.blocks`), and in coral any view that couldn't be drawn.
struct ShareLayoutPicture: View {
    /// A block of the tree and what its mod drew there, in the window's own points.
    struct Drawn {
        let frame: CGRect
        let image: NSImage
    }

    let layout: CoralLayout
    let look: ShownLook?
    let terminal: TerminalColors
    var blocks: [Drawn] = []

    static let gap: CGFloat = 12

    /// The window's points to the picture's, for a picture of `size`.
    static func scale(in size: CGSize) -> CGFloat {
        let window = LayoutThumb.window
        return min(size.width / window.width, size.height / window.height)
    }

    var body: some View {
        GeometryReader { proxy in
            let window = LayoutThumb.window
            let scale = Self.scale(in: proxy.size)
            let origin = CGPoint(x: (proxy.size.width - window.width * scale) / 2, y: (proxy.size.height - window.height * scale) / 2)
            ZStack(alignment: .topLeading) {
                LayoutThumb(layout: layout, gap: Self.gap, paints: true, look: look)
                ForEach(Array(LayoutThumb.pieces(of: layout).enumerated()), id: \.offset) { _, piece in
                    let rect = CGRect(x: origin.x + piece.frame.minX * scale, y: origin.y + piece.frame.minY * scale,
                                      width: piece.frame.width * scale, height: piece.frame.height * scale)
                        .insetBy(dx: Self.gap / 4, dy: Self.gap / 4)
                    if rect.width > 24, rect.height > 24 {
                        inside(piece.tone, size: rect.size)
                            .frame(width: rect.width, height: rect.height)
                            .clipShape(.rect(cornerRadius: 2))
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
                // Over the block's coral, at the same place: the window's own points, scaled as the pieces are.
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    let rect = CGRect(x: origin.x + block.frame.minX * scale, y: origin.y + block.frame.minY * scale,
                                      width: block.frame.width * scale, height: block.frame.height * scale)
                        .insetBy(dx: Self.gap / 4, dy: Self.gap / 4)
                    Image(nsImage: block.image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: rect.width, height: rect.height)
                        .clipShape(.rect(cornerRadius: 2))
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func inside(_ tone: LayoutThumb.Tone, size: CGSize) -> some View {
        switch tone {
        case .canvas:
            TerminalSample(colors: terminal, size: min(15, max(9, size.width / 48)), swatches: false)
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(TerminalColors.color(terminal.background))
        case .side:
            VStack(alignment: .leading, spacing: 12) {
                ForEach(0..<min(8, Int(size.height / 40)), id: \.self) { row in
                    HStack(spacing: 8) {
                        Circle().fill(row == 1 ? Theme.coral : Theme.overlay(0.22)).frame(width: 8, height: 8)
                        Capsule().fill(Theme.overlay(row == 1 ? 0.30 : 0.16))
                            .frame(width: max(20, size.width * [0.62, 0.48, 0.70, 0.40, 0.56, 0.66, 0.44, 0.52][row]), height: 8)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .view:
            Theme.coral.opacity(0.85)
        case .bar:
            EmptyView()
        }
    }
}

/// A few lines of a terminal in `colors`: a prompt, git and a test run in the theme's own ANSI colors, a selected
/// word, the cursor, and (for a theme's picture) its sixteen colors as a row of swatches.
struct TerminalSample: View {
    let colors: TerminalColors
    let size: CGFloat
    let swatches: Bool

    var body: some View {
        func c(_ index: Int) -> Color { TerminalColors.color(colors.palette[index]) }
        let text = TerminalColors.color(colors.foreground)
        let dim = text.opacity(0.6)
        return VStack(alignment: .leading, spacing: size * 0.45) {
            prompt("git status")
            Text("On branch main").foregroundStyle(text)
            (Text("  modified:   ").foregroundStyle(dim) + Text("src/app.ts").foregroundStyle(c(1)))
            (Text("  new file:   ").foregroundStyle(dim) + Text("src/theme.ts").foregroundStyle(c(2)))
            prompt("npm test")
            (Text("\u{2713} 42 passed").foregroundStyle(c(2)) + Text("  ") + Text("\u{2717} 1 failed").foregroundStyle(c(1))
                + Text("  ") + Text("2 skipped").foregroundStyle(c(3)))
            HStack(spacing: size * 0.4) {
                Text("~/coral").foregroundStyle(c(4))
                Text("\u{276F}").foregroundStyle(c(5))
                Text("ship it")
                    .foregroundStyle(text)
                    .background(TerminalColors.color(colors.selection))
                Rectangle().fill(TerminalColors.color(colors.cursor)).frame(width: size * 0.55, height: size * 1.1)
            }
            if swatches { Self.swatches(colors, size: size).padding(.top, size) }
        }
        .font(.custom(BundledFonts.terminal, size: size))
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The theme's sixteen colors, a swatch each, in their order.
    static func swatches(_ colors: TerminalColors, size: CGFloat) -> some View {
        let edge = TerminalColors.color(colors.foreground).opacity(0.12)
        return HStack(spacing: size * 0.3) {
            ForEach(0..<16, id: \.self) { index in
                RoundedRectangle(cornerRadius: size * 0.22).fill(TerminalColors.color(colors.palette[index]))
                    .frame(width: size * 1.45, height: size * 1.45)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.22).strokeBorder(edge, lineWidth: 1))
            }
        }
    }

    private func prompt(_ command: String) -> some View {
        HStack(spacing: size * 0.4) {
            Text("~/coral").foregroundStyle(TerminalColors.color(colors.palette[4]))
            Text("\u{276F}").foregroundStyle(TerminalColors.color(colors.palette[5]))
            Text(command).foregroundStyle(TerminalColors.color(colors.foreground))
        }
    }
}
#endif
