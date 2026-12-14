import AppKit
import SwiftUI

// The list of layouts (plan L9, docs/36 §10.6; Figma "Make it yours" Z1 to Z3): a small drawing of each layout, the
// list over the window that shows one before it is kept (⌃⇧L), and the card that asks once before a layout from
// someone else is used. The words on all three are Coral's own: a layout's are held before they get here
// (`LayoutEntry`).

/// A small drawing of a layout, made by Coral from the layout's own file: the window solved as the window solves it
/// (`LayoutFrames`), each piece a block. Coral's pieces are gray; the person's views are coral, so a layout that
/// places some reads at a glance. A layout the person kept is drawn with the colors and gradients its nodes paint
/// (L6), under the pieces; one they never kept is not, and no drawing shows a picture: what is drawn in Coral's own
/// list and card is Coral's, until the person has said yes to the layout.
struct LayoutThumb: View {
    let layout: CoralLayout
    /// Room between the pieces, in the drawing's own points.
    var gap: CGFloat = 2
    /// Whether the nodes' colors are drawn.
    var paints = false
    /// The layout's own look (L7), for one the person kept: the window's color behind the pieces, and its names for
    /// the nodes' colors. Nil: Coral's own.
    var look: ShownLook?

    /// The window the drawing is of.
    static let window = CGSize(width: 1320, height: 812)

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / Self.window.width, size.height / Self.window.height)
            let origin = CGPoint(x: (size.width - Self.window.width * scale) / 2, y: (size.height - Self.window.height * scale) / 2)
            if paints, look?.colors(dark: context.environment.colorScheme == .dark)?.slots[.chrome] != nil {
                let window = CGRect(x: origin.x, y: origin.y, width: Self.window.width * scale, height: Self.window.height * scale)
                context.fill(Path(roundedRect: window, cornerRadius: 3), with: .color(Theme.chrome))
            }
            if paints {
                for paint in Self.frames(of: layout).paints {
                    let rect = CGRect(x: origin.x + paint.rect.minX * scale, y: origin.y + paint.rect.minY * scale,
                                      width: paint.rect.width * scale, height: paint.rect.height * scale)
                    let path = Path(roundedRect: rect, cornerRadius: min(paint.radius * scale, rect.width / 2, rect.height / 2))
                    switch paint.paint.background {
                    case .color(let color)?:
                        context.fill(path, with: .color(color.color))
                    case .gradient(let colors, let angle)?:
                        let line = LayoutPaintView.line(angle: angle, in: rect.size)
                        context.fill(path, with: .linearGradient(
                            Gradient(colors: colors.map(\.color)),
                            startPoint: CGPoint(x: rect.minX + line.start.x * rect.width, y: rect.minY + line.start.y * rect.height),
                            endPoint: CGPoint(x: rect.minX + line.end.x * rect.width, y: rect.minY + line.end.y * rect.height)))
                    case .picture?, nil: break
                    }
                }
            }
            for piece in Self.pieces(of: layout) {
                let rect = CGRect(x: origin.x + piece.frame.minX * scale, y: origin.y + piece.frame.minY * scale,
                                  width: piece.frame.width * scale, height: piece.frame.height * scale)
                    .insetBy(dx: gap / 4, dy: gap / 4)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                context.fill(Path(roundedRect: rect, cornerRadius: min(2, rect.height / 2)), with: .color(piece.tone.color))
            }
        }
        .accessibilityHidden(true)
        // A look with one theme is drawn in that theme's appearance, as its window would be.
        .environment(\.colorScheme, look?.forcesDark.map { $0 ? .dark : .light } ?? scheme)
        .environment(\.look, paints ? look : nil)
    }

    @Environment(\.colorScheme) private var scheme

    enum Tone: Equatable {
        /// Coral's bar and strips.
        case bar
        /// The sidebar and the inspector.
        case side
        case canvas
        /// A view of the person's own, or a strip that holds some.
        case view

        var color: Color {
            switch self {
            case .bar: Theme.overlay(0.20)
            case .side: Theme.overlay(0.16)
            case .canvas: Theme.overlay(0.09)
            case .view: Theme.coral.opacity(0.78)
            }
        }
    }

    /// The layout solved for the drawing's window, as the window solves it.
    static func frames(of layout: CoralLayout) -> LayoutFrames {
        let measures = LayoutFrames.Measures(gap: WorkspaceView.gap, bar: TopBar.height,
                                             tabBar: layout.tabbar.isEmpty ? 0 : TabStrip.height,
                                             statusBar: layout.statusbar.isEmpty ? 0 : LayoutStrip.height(layout.statusbar),
                                             sidebar: Sidebar.width, inspector: WorkspaceView.inspectorWidth)
        return LayoutFrames(layout.root, size: window, measures: measures)
    }

    /// Every piece the window would draw for `layout`, in a window of `window`, with what it is. Pure, so it is
    /// tested.
    static func pieces(of layout: CoralLayout) -> [(frame: CGRect, tone: Tone)] {
        let frames = frames(of: layout)
        var pieces: [(frame: CGRect, tone: Tone)] = frames.blocks.map { ($0.frame, .view) }
        for (element, frame) in frames.frames.sorted(by: { ($0.key.name ?? "") < ($1.key.name ?? "") }) {
            let tone: Tone = switch element {
            case .canvas: .canvas
            case .sidebar, .inspector: .side
            case .statusBar: layout.statusbar.contains { $0.view != nil } ? .view : .bar
            default: .bar
            }
            pieces.append((frame, tone))
        }
        return pieces.filter { $0.frame.width > 0 && $0.frame.height > 0 }
    }
}

// MARK: The list over the window (Z2)

/// Where the list sits: centered under the bar, over whatever layout shows behind it. A click outside it closes it
/// and puts back the layout that was on.
struct LayoutListLayer: View {
    let ui: WorkspaceUI

    static let width: CGFloat = 518
    static let top: CGFloat = TopBar.height + 54

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if let list = ui.layoutList {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { ui.closeLayoutList() }
                    .accessibilityHidden(true)
                LayoutListCard(ui: ui, list: list)
                    .frame(width: Self.width)
                    .padding(.top, Self.top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
                        .combined(with: .offset(y: -4)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The list itself: "Choose a layout", a row a layout with its drawing, who made it and whether it is on or only
/// showing, then "Build your own layout…", and the keys written out on the foot line.
struct LayoutListCard: View {
    let ui: WorkspaceUI
    let list: WorkspaceUI.LayoutList

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Choose a layout")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Keycap(ShortcutMap.shown(.chooseLayout))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            .frame(height: 46)
            Rectangle().fill(Theme.hairline(0.07)).frame(height: 1)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(list.rows.enumerated()), id: \.element.id) { index, row in
                            if case .build = row {
                                Rectangle().fill(Theme.hairline(0.07)).frame(height: 1).padding(.vertical, 4)
                            }
                            LayoutListRow(ui: ui, row: row, lit: index == list.selection, onNow: list.onNow) {
                                if index == list.selection { ui.keepLayoutList() } else { ui.selectLayoutRow(index) }
                            } keep: {
                                ui.selectLayoutRow(index)
                                ui.keepLayoutList()
                            }
                            .id(row.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
                // Six layouts show at once; the rest scroll, the lit one always in view.
                .frame(maxHeight: 6 * LayoutListRow.height + 60)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: list.selection) { _, new in
                    guard list.rows.indices.contains(new) else { return }
                    scroll.scrollTo(list.rows[new].id)
                }
            }
            Text("↑ ↓ see it   ·   return keeps it   ·   esc goes back")
                .font(TypeScale.rowSubtitle)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 14)
                .accessibilityLabel("Up and down see a layout. Return keeps it. Escape goes back.")
        }
        .floatingCard(cornerRadius: 14, hairline: Theme.popoverHairline, shadow: Theme.popoverShadow, shadowRadius: 18,
                      shadowY: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose a layout")
    }
}

private struct LayoutListRow: View {
    let ui: WorkspaceUI
    let row: WorkspaceUI.LayoutList.Row
    let lit: Bool
    let onNow: String?
    /// A click: lights the row, or keeps it when it is lit already.
    let press: () -> Void
    /// VoiceOver's and Voice Control's one action: this row, kept.
    let keep: () -> Void

    static let height: CGFloat = 49

    @State private var hovering = false

    var body: some View {
        Button(action: press) {
            HStack(spacing: 14) {
                switch row {
                case .layout(let entry):
                    if let layout = ui.yoursLayout.layout(named: entry.name) {
                        LayoutThumb(layout: layout, gap: 1.5, paints: ui.yoursLayout.wasUsed(entry.name),
                                    look: ui.yoursLayout.wasUsed(entry.name) ? LookThemes.shared.shown(for: layout, fonts: false, in: ui.yoursLayout.folder) : nil)
                            .frame(width: 44, height: 28)
                            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title)
                            .font(TypeScale.body)
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Text(entry.by)
                            .font(TypeScale.rowSubtitle)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if entry.name == onNow {
                        Text("On now")
                            .font(TypeScale.rowSubtitle)
                            .foregroundStyle(Theme.textSecondary)
                    } else if lit {
                        Text("Showing")
                            .font(TypeScale.rowSubtitle)
                            .foregroundStyle(Theme.textSecondary)
                        Keycap("return")
                    }
                case .build:
                    Text("Build your own layout…")
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textPrimary)
                    Spacer(minLength: 8)
                    if lit { Keycap("return") }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: isLayout ? Self.height : 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(lit ? Theme.overlay(0.08) : hovering ? Theme.overlay(0.04) : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            // P8.2: a layout made here goes to the gallery; the list closes for the sheet, putting back what was on.
            if case .layout(let entry) = row, let name = entry.name, ui.canShare(layout: entry) {
                Button("Share\u{2026}") { ui.openShare(.layout(name), name: entry.title) }
            }
        }
        .animation(Motion.hover, value: lit)
        .animation(Motion.hover, value: hovering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(lit ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Keep", keep)
    }

    private var isLayout: Bool {
        if case .layout = row { return true }
        return false
    }

    /// "Crew Board, made here, showing, not kept yet": never by the row's fill alone.
    private var label: String {
        switch row {
        case .layout(let entry):
            let state = entry.name == onNow ? "on now" : lit ? "showing, not kept yet" : "not on"
            return "\(entry.title), \(entry.by), \(state)"
        case .build:
            return "Build your own layout"
        }
    }
}

// MARK: A layout from someone else (Z3)

/// Coral's own card, once, before a layout from someone else is used: who made it, a drawing, what it places, and
/// what no layout can do. Esc is "Not now", Return presses the ringed button.
struct LayoutAskSheet: View {
    let ui: WorkspaceUI
    let ask: WorkspaceUI.LayoutAsk
    /// The tallest the card may be in its window: the middle scrolls when it holds more (a herdr layout naming many
    /// mods), so the title and the buttons always show.
    var maxHeight: CGFloat = .infinity

    /// What holds whatever a layout says, in this build: the promise is said where trust is decided.
    static let cannot = ["Hide needs you or search", "Use the internet", "Change files"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 18) {
                LayoutThumb(layout: ask.layout, gap: 3)
                    .padding(10)
                    .frame(width: 200, height: 130)
                    .background(Theme.overlay(0.05), in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.title(ask))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(Self.byLine(ask))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                    // A herdr layout's NOT HERE YET box says what isn't here, row by row: no second count up here.
                    if !Self.listsMissing(ask) {
                        Text(Self.places(ask))
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                    // What its look brings (L7): said before it is used, the font files Coral would load with it.
                    if let brings = Self.brings(ask) {
                        Text(brings)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ViewThatFits(in: .vertical) {
                middle
                ScrollView { middle }
                    .scrollIndicators(.visible)
            }
            footer
        }
        .padding(22)
        .frame(width: 620, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        // The card hugs what it holds; the cap only bounds it (a frame with just a max grows to the room it is
        // offered, so the card's own fill goes inside it, never around it).
        .frame(maxHeight: maxHeight.isFinite ? maxHeight : nil, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Self.title(ask))
        .onDisappear { ui.layoutArm.shown = false }
        .onAppear {
            ui.layoutArm.shown = true
            let brings = Self.brings(ask).map { " " + $0 } ?? ""
            let changed = Self.changes(ask).map { " \($0)." }.joined()
            ui.announce("\(Self.title(ask)) \(Self.byLine(ask)). \(Self.places(ask))\(brings)\(changed) It can't: \(Self.cannot.joined(separator: ", ")).")
        }
    }

    /// What changed on the way in, what isn't here, and what it can't do: the part that scrolls on a short window.
    private var middle: some View {
        VStack(alignment: .leading, spacing: 14) {
            // A herdr file translated on the way in (P8.8): what Coral put in and what it left out, said before the
            // yes, never done quietly.
            let changes = Self.changes(ask)
            if !changes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("COMING OVER CHANGED")
                        .font(TypeScale.section)
                        .foregroundStyle(Theme.textSecondary)
                    ForEach(changes, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
                .accessibilityElement(children: .combine)
            }
            #if MAKE_IT_YOURS
            if case .herdr(let source) = ask.source {
                let missing = source.missing(ask.views)
                if !missing.isEmpty { notHere(missing, source: source) }
            }
            #endif
            VStack(alignment: .leading, spacing: 7) {
                Text("IT CAN'T")
                    .font(TypeScale.section)
                    .foregroundStyle(Theme.textSecondary)
                ForEach(Self.cannot, id: \.self) { line in
                    HStack(spacing: 9) {
                        // A short rule marks the list, as checks mark what a view can do: not color.
                        Capsule().fill(Theme.textTertiary).frame(width: 8, height: 1.5)
                            .accessibilityHidden(true)
                        Text(line)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.textPrimary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
            .accessibilityElement(children: .combine)
        }
    }

    private var footer: some View {
            HStack(spacing: 8) {
                Button("Show the file") { Self.showFile(ask, in: ui.yoursLayout.folder) }
                    .buttonStyle(.link)
                    .font(TypeScale.caption)
                    .padding(.horizontal, 4)
                    .overlay {
                        if ui.layoutAskStop == "file" {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5)
                        }
                    }
                Spacer(minLength: 8)
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: ask.focus == .notNow && ui.layoutAskStop == nil) {
                    ui.answerLayoutAsk(use: false)
                }
                // A herdr layout whose mods the share can run: Run is the way in, and using it without them the other.
                if let run = Self.runTitle(ask) {
                    SheetChoiceButton(title: "Use without them", key: nil, style: .plain, focused: ask.focus == .use && ui.layoutAskStop == nil) {
                        ui.pressLayoutUse()
                    }
                    .opacity(ui.layoutArm.armedShown ? 1 : 0.55)
                    #if MAKE_IT_YOURS
                    SheetChoiceButton(title: run, key: "↵", style: .coral, focused: ui.layoutAskStop == WorkspaceUI.buildAllStop) {
                        ui.runAllFromLayoutAsk()
                    }
                    .accessibilityHint("Coral reads their code first, then asks once for all of them")
                    #endif
                } else {
                    SheetChoiceButton(title: "Use it", key: "↵", style: .coral, focused: ask.focus == .use && ui.layoutAskStop == nil) {
                        ui.pressLayoutUse()
                    }
                    .opacity(ui.layoutArm.armedShown ? 1 : 0.55)
                }
            }
    }

    /// "Run the 9 it needs…" when the card's main button runs the mods a herdr layout needs; nil when it is Use it.
    static func runTitle(_ ask: WorkspaceUI.LayoutAsk) -> String? {
        #if MAKE_IT_YOURS
        if case .herdr(let source) = ask.source { return HerdrBringIn.runButton(source.runCount(ask.views)) }
        #endif
        return nil
    }

    /// Whether the NOT HERE YET box shows (a herdr layout naming mods that aren't here).
    static func listsMissing(_ ask: WorkspaceUI.LayoutAsk) -> Bool {
        #if MAKE_IT_YOURS
        if case .herdr(let source) = ask.source { return !source.missing(ask.views).isEmpty }
        #endif
        return false
    }

    /// Who made it: "@mira", or for a herdr share (D17.2a) "By @mira · from herdr · commit abc1234 · 3 views, 2 not here".
    static func byLine(_ ask: WorkspaceUI.LayoutAsk) -> String {
        #if MAKE_IT_YOURS
        if case .herdr(let source) = ask.source {
            return HerdrBringIn.subtitle(origin: source.read.origin, views: ask.views.count, missing: source.missing(ask.views).count)
        }
        #endif
        return ask.entry.by
    }

    #if MAKE_IT_YOURS
    /// A row of the share's own mods, which Run covers.
    private static func inShare(_ item: HerdrShare.Missing) -> Bool {
        switch item {
        case .buildable, .noRecipe: true
        default: false
        }
    }

    /// NOT HERE YET (D17.2a): a row per view it places that isn't here, with what the share has of it; after a build
    /// started, the agent building it, in green (D17.2b). Under the rows one button builds every mod there the share has
    /// a recipe for, in one tab (decided 2026-11-24): "Build the N it needs", "Build it" for one, none for none.
    /// With the share's code there (P8.9 S6), the button is Run instead: Coral reads them all and asks once (D18.2a), and
    /// one that can't run offers Build it on that card.
    private func notHere(_ missing: [HerdrShare.Missing], source: HerdrLayoutSource) -> some View {
        let runnable = source.runCount(ui.layoutAsk?.views ?? [])
        let buildable = runnable > 0 ? 0 : HerdrBringIn.buildable(missing, building: source.building).count
        return VStack(alignment: .leading, spacing: 7) {
            Text("NOT HERE YET · \(missing.count)")
                .font(TypeScale.section)
                .foregroundStyle(Theme.needsText)
            ForEach(missing, id: \.name) { item in
                HStack(spacing: 10) {
                    Text(item.name)
                        .font(TypeScale.mono(12.5))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    ZStack(alignment: .trailing) {
                        if let agent = source.building[item.name] {
                            Text("\(agent) is building it…")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.doneText)
                                .transition(.opacity)
                        } else {
                            Text(runnable > 0 && Self.inShare(item) ? HerdrBringIn.runnableWords : HerdrBringIn.why(item) ?? HerdrBringIn.buildableWords)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.textSecondary)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: source.building[item.name])
                }
                .accessibilityElement(children: .combine)
            }
            // Run is the card's main button (the footer's); Build stays here.
            if runnable == 0, let title = HerdrBringIn.buildButton(buildable) {
                CTButton(title) { ui.buildAllFromLayoutAsk() }
                    .fixedSize()
                    .overlay {
                        if ui.layoutAskStop == WorkspaceUI.buildAllStop {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5)
                        }
                    }
                    .accessibilityLabel(buildable == 1 ? "Build the one mod it needs" : title.replacingOccurrences(of: " it needs", with: " mods it needs"))
                    .accessibilityHint("Opens their recipe for one agent, closed in one tab")
                    .padding(.top, 2)
                    .transition(.opacity)
            }
            Text(runnable > 0 ? HerdrBringIn.runLine : HerdrBringIn.notHereLine(buildable: buildable))
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .animation(.easeOut(duration: 0.15), value: buildable)
        .animation(.easeOut(duration: 0.15), value: runnable)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Not here yet, \(missing.count)")
    }
    #endif

    /// What translating a herdr file changed (P8.8), a line each: what Coral adds, then what it doesn't do yet.
    /// Empty for a file already Coral's.
    static func changes(_ ask: WorkspaceUI.LayoutAsk) -> [String] {
        var lines: [String] = []
        if !ask.added.isEmpty { lines.append("Coral adds: \(ask.added.joined(separator: ", "))") }
        if !ask.setAside.isEmpty { lines.append("Coral doesn't do yet: \(ask.setAside.joined(separator: ", "))") }
        return lines
    }

    /// The name in quotes: it is the layout's own word inside Coral's sentence, and reads as one.
    static func title(_ ask: WorkspaceUI.LayoutAsk) -> String {
        "Use the \u{201C}\(ask.entry.title)\u{201D} layout?"
    }

    /// What the layout's look brings, in one line (L7, docs/36 §10.9); nil when it says none. A font file is a
    /// stranger's file handed to the Mac's font reader, so the card says how many Coral would load, before the yes.
    static func brings(_ ask: WorkspaceUI.LayoutAsk) -> String? {
        let look = ask.layout.root.look
        let fontFiles = ask.fontFiles
        let colors = look.theme != nil || look.colors != nil
        let fonts = [look.font, look.uiFont].contains { $0.map { !LookFont.isSystem($0) } ?? false }
        guard colors || fonts else { return nil }
        let own = colors && fonts ? "its own colors and fonts" : colors ? "its own colors" : "its own fonts"
        guard fonts, fontFiles > 0 else { return "It brings \(own)." }
        return "It brings \(own). Using it loads \(fontFiles == 1 ? "1 font file" : "\(fontFiles) font files") from your Coral folder."
    }

    /// What the layout brings to the window, in one line: a layout file places views, it carries none.
    /// `has`: whether the person has a view, by its folder's name.
    static func places(_ ask: WorkspaceUI.LayoutAsk, has: (String) -> Bool = { PartsManager.shared.parts[$0] != nil }) -> String {
        let views = ask.views
        guard !views.isEmpty else { return "It moves Coral's own pieces and places no mods." }
        let have = views.filter(has).count
        let missing = views.count - have
        let count = views.count == 1 ? "1 mod" : "\(views.count) mods"
        if missing == 0 { return "It places \(count) you have." }
        if have == 0 { return "It names \(count) you don't have. Their places stay empty." }
        return "It places \(count). \(missing) you don't have, and those places stay empty."
    }

    /// Finder, on the layout's file: the one in the folder, or the one the person picked.
    @MainActor
    static func showFile(_ ask: WorkspaceUI.LayoutAsk, in folder: ConfigFolder) {
        let url: URL
        switch ask.source {
        case .list(let name):
            guard let layouts = PartFiles.layoutsURL(in: folder) else { return }
            url = layouts.appendingPathComponent(name + ".json")
        case .file(let picked):
            url = picked
        #if MAKE_IT_YOURS
        case .herdr(let source):
            // From GitHub: the file at the commit read, on GitHub. From disk: the file itself, where the person has it.
            if let page = HerdrBringIn.fileOnGitHub(source.read.origin, path: source.path) {
                NSWorkspace.shared.open(page)
                return
            }
            guard let local = source.local else { return }
            url = local
        #endif
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
