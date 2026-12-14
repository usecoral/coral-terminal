import AppKit
import CoralKit
import CoralParts
import SwiftUI

// A view of the person's own in the window's slots (plan P4.1, docs/36 §10.2, Figma "Make it yours" P1 to P5): a
// sidebar section, a chip in the top bar with what opens under it, a strip along the bottom, a floating panel and a
// whole tab. The frame around each is Coral's; the view draws only inside its own area (`PartSurface`). Which slot a
// view sits in is the layout file's to say (`YoursLayout`), never the view's own files.

// Nothing on a view says whose it is (the user, 2026-11-12: "i don't think we need to show any 'yours' it is
// meaningless and taking ui"): no tag, no word in a label. A view a person asked for is a piece of their Coral.

/// A placed view's own area: its tree drawn, and the manager told that it shows and what it reads (the open project,
/// the theme, the slot). One per placed view; a chip's popover draws the same tree with `PartSurface` alone.
struct YoursBody: View {
    let id: String
    let slot: LayoutSlot
    let actions: CoralActions
    var alignment: Alignment = .topLeading

    private var manager: PartsManager { .shared }

    var body: some View {
        let part = manager.parts[id]
        PartSurface(tree: part?.tree, host: manager.host(for: id, project: actions.workspace.selectedProjectID), name: part?.name ?? id,
                    alignment: alignment)
            .modifier(YoursShowing(id: id, slot: slot, actions: actions))
    }
}

/// A view's own area exactly as tall as what it draws, up to `most`: a sidebar section, and what opens under a chip.
/// The area that shows is laid out at that height, so what it clips can't be pressed or pointed at either. The height
/// it asks for is read off a second copy of the same tree, laid out with all the room it wants and never seen,
/// pressed, focused or read to VoiceOver.
struct YoursFitted: View {
    let id: String
    let most: CGFloat
    var takesFocus = false

    /// What the view draws, top to bottom, as last measured.
    @State private var natural: CGFloat = 0

    var body: some View {
        let part = PartsManager.shared.parts[id]
        let name = part?.name ?? id
        let host = PartsManager.shared.host(for: id)
        PartSurface(tree: part?.tree, host: host, name: name, takesFocus: takesFocus)
            .frame(height: min(max(natural, 1), most))
            .background(alignment: .top) {
                PartSurface(tree: part?.tree, host: PartHost(send: { _ in }, picture: host.picture), name: name)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural = $0 }
                    .hidden()
                    .disabled(true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// Tells the manager a placed view is on screen, and with what data: it is drawn again only while something shows it.
struct YoursShowing: ViewModifier {
    let id: String
    let slot: LayoutSlot
    let actions: CoralActions

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let model = actions.workspace
        let ui = (actions.window as? WorkspaceWindowController)?.ui
        // What `yours.open` gave it, if a mod opened it so (herdr's overlay props).
        let data = PartData.snapshot(model, project: model.selectedProjectID, dark: colorScheme == .dark, slot: slot, props: ui?.yoursProps[id])
        let window = ui.map { AnyHashable(ObjectIdentifier($0)) }
        content
            .onAppear {
                PartsManager.shared.setData(data, for: id, project: model.selectedProjectID)
                // The window it is in (docs/39 section 1.3): its acts go there, never just to the one in front.
                PartsManager.shared.appeared(id, window: window)
            }
            .onDisappear { PartsManager.shared.disappeared(id, window: window) }
            .onChange(of: data) { _, new in PartsManager.shared.setData(new, for: id, project: model.selectedProjectID) }
    }
}

/// What a right-click on a placed view offers, in every slot: Change this…, Move to and Remove from window.
struct YoursMenu: View {
    let id: String
    let ui: WorkspaceUI
    let actions: CoralActions
    /// What pick mode points at for this view, so the request box opens beside it.
    let target: PickTarget

    var body: some View {
        let name = PartsManager.shared.parts[id]?.name ?? id
        if PartsManager.shared.isAvailable {
            Button("Change this…") { ui.openAsk(.part(id: id, name: name), anchor: target) }
            if ui.canShare(mod: id) { Button("Share…") { ui.openShare(.mod(id), name: name) } }
            Divider()
        }
        YoursMoveItems(id: id, ui: ui, actions: actions)
        ModMuteItems(id: id)
        Divider()
        Button("Remove from window") { ui.removeYours(id) }
    }
}

/// "Move to" in a right-click menu: a submenu of the slots.
struct YoursMoveItems: View {
    let id: String
    let ui: WorkspaceUI
    let actions: CoralActions

    var body: some View {
        Menu("Move to") { YoursSlotItems(id: id, ui: ui, actions: actions) }
    }
}

/// Every slot this layout has for a view, the one it sits in ticked.
struct YoursSlotItems: View {
    let id: String
    let ui: WorkspaceUI
    let actions: CoralActions

    var body: some View {
        let here = ui.layout.slot(of: id)
        ForEach(ui.layout.slotsForViews, id: \.self) { slot in
            Toggle(slot.title, isOn: Binding(get: { slot == here }, set: { on in
                if on { ui.moveYours(id, to: slot, tab: actions.workspace.selectedTab) }
            }))
        }
    }
}

/// A line in place of a view that never loaded, small enough for any slot. The pane says more (`PartPane`).
struct YoursTrouble: View {
    let name: String

    var body: some View {
        Text("\(name) didn't load")
            .font(TypeScale.small)
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
    }
}

/// A place whose mod isn't here at all (a herdr layout used before its mods were run): not an error, so it says
/// "not here yet", with Get it when Coral knows where the layout came from (`WorkspaceUI.getMissing`).
struct YoursMissing: View {
    let name: String
    let ui: WorkspaceUI

    var body: some View {
        HStack(spacing: 6) {
            Text("\(name) \u{00B7} not here yet")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            #if MAKE_IT_YOURS
            if ui.layoutSourceLink != nil {
                Button("Get it\u{2026}") { ui.getMissing() }
                    .buttonStyle(.plain)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.coralText)
                    .fixedSize()
                    .accessibilityHint("Reads the layout's share again, to run the mods it needs")
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

extension PartShown {
    /// Nothing of it ever drew.
    var neverLoaded: Bool { tree == nil && problem != nil }
}

// MARK: Sidebar (P1)

/// A section in the sidebar (Figma P1): a header that folds it, like a group's, with the Yours tag, and the view's
/// own area under it, as tall as what it draws up to the layout's `height`.
struct YoursSection: View {
    let view: LayoutView
    let ui: WorkspaceUI
    let actions: CoralActions

    /// The most the column gives this section, whatever the layout asks: the person's sections together never take
    /// the room the tab list and Projects need (`Sidebar.yoursShare`).
    var most: CGFloat = .infinity

    @State private var hovering = false

    static let heights: ClosedRange<CGFloat> = 40...480
    static let height: CGFloat = 220

    private var target: PickTarget { .placed(id: view.part) }

    var body: some View {
        let part = PartsManager.shared.parts[view.part]
        let name = part?.name ?? view.part
        let folded = ui.yoursFolded.contains(view.part)
        VStack(alignment: .leading, spacing: 0) {
            header(name: name, folded: folded)
            if !folded {
                Group {
                    if part?.neverLoaded == true {
                        YoursTrouble(name: name)
                    } else {
                        YoursFitted(id: view.part, most: min(view.height(Self.height, in: Self.heights), max(most, Self.heights.lowerBound)))
                            .modifier(YoursShowing(id: view.part, slot: .sidebar, actions: actions))
                    }
                }
                .transition(.opacity)
            }
        }
        .contentShape(.rect)
        .contextMenu { YoursMenu(id: view.part, ui: ui, actions: actions, target: target) }
        .pickTarget(target, name: name)
    }

    private func header(name: String, folded: Bool) -> some View {
        Button { ui.toggleYoursFold(view.part) } label: {
            HStack(spacing: 7) {
                Icon(.arrowDown, size: 13, lineWidth: 1.75)
                    .frame(width: 11, height: 11)
                    .foregroundStyle(Theme.chromeTertiary)
                    .rotationEffect(.degrees(folded ? -90 : 0))
                Text(name)
                    .font(TypeScale.rowSubtitle.weight(.medium))
                    .foregroundStyle(hovering ? AnyShapeStyle(Theme.textSecondary) : AnyShapeStyle(Theme.chromeTertiary))
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.top, 14)
            .padding(.bottom, 5)
            .padding(.horizontal, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .yoursDraggable(view.part, ui: ui)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityLabel(name)
        .accessibilityHint(folded ? "Show it" : "Hide it")
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Top bar (P2)

/// What a view's chip in the top bar says: the first `chip` node of its tree. Coral draws the chip; the words and the
/// dot are the view's. Nil for a node that isn't one, has no words, or uses the words of Coral's own asks.
struct YoursChipModel: Equatable {
    let label: String
    /// The dot before the words, one of `PartGuide.chipTones`.
    let tone: String?

    init?(_ node: PartNode) {
        guard node.type == PartPrimitive.chip.rawValue, let words = Self.words(node.label("label")) else { return nil }
        label = words
        tone = node.text("tone").flatMap { PartGuide.chipTones.contains($0) ? $0 : nil }
    }

    /// Words fit for Coral's own bar, or nil: one plain line with nothing hidden in it (no control or format
    /// character, so nothing reads right to left as another word), cut to what a chip holds, and only then checked
    /// against the words of Coral's own asks, so the check reads exactly what is drawn.
    static func words(_ text: String) -> String? {
        let line = PartFinding.plain(String(text.prefix(400)), limit: 400).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let plain = String(line.prefix(PartGuide.chipLabel)).trimmingCharacters(in: .whitespaces)
        guard !plain.isEmpty, PartCheck.trustWord(in: plain) == nil else { return nil }
        return plain
    }

    /// What a view's chip says: its own chip's words, else its name when that is fit for the bar too (a name is
    /// the view's to write as much as a chip is), else a word of Coral's.
    static func label(chip: YoursChipModel?, name: String) -> String {
        chip?.label ?? words(name) ?? "Mod"
    }

    static func first(in tree: PartNode?) -> YoursChipModel? {
        guard let tree else { return nil }
        if let chip = YoursChipModel(tree) { return chip }
        for child in tree.children {
            if let chip = first(in: child) { return chip }
        }
        return nil
    }
}

/// A view's chip in the top bar (Figma P2): a dot and a few words; a click opens the view under it. The view is
/// kept drawn while its chip shows, so the chip's words follow its data.
struct YoursChip: View {
    let view: LayoutView
    let ui: WorkspaceUI
    let actions: CoralActions

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var target: PickTarget { .placed(id: view.part) }

    /// K9: what the chip's copy set with setBadge, in the project it shows.
    private var badgeText: String? {
        let copy = PartPlace(id: view.part).name
        return ModNotices.shared.badge(copy: copy, project: PartsManager.shared.project(ofCopy: copy))
    }

    var body: some View {
        let part = PartsManager.shared.parts[view.part]
        let name = part?.name ?? view.part
        let chip = YoursChipModel.first(in: part?.tree)
        let tone = chip?.tone.flatMap { PartColor.token($0, as: .fill) }
        let pressed = ui.topMenu == .yours(view.part)
        // A chip with a tone wears it, as Coral's own counts wear theirs; one without is a plain chip.
        let wash: Color = tone.map { $0.opacity(0.14) } ?? Theme.overlay(pressed ? 0.1 : 0.06)
        let edge: Color = tone.map { $0.opacity(0.36) } ?? Theme.canvasHairline
        let words: Color = pressed || hovering ? Theme.textPrimary : Theme.textSecondary
        Button {
            ui.toggleTopMenu(.yours(view.part))
            // Closed by its own chip: the keyboard goes back where it was, as after Esc.
            if pressed { ui.focusTerminal() }
        } label: {
            HStack(spacing: 6) {
                if let tone {
                    Circle().fill(tone).frame(width: 6, height: 6).accessibilityHidden(true)
                }
                Text(YoursChipModel.label(chip: chip, name: name))
                    .font(TypeScale.chip)
                    .foregroundStyle(words)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                // K9: the count the mod set with setBadge, on its own chip only.
                if let badge = badgeText {
                    ModBadge(text: badge).transition(.opacity)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(wash, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(edge, lineWidth: 1))
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(PressStyle())
        .yoursDraggable(view.part, ui: ui)
        // No frame of its own: it is as wide as its words (40 characters at most), and they shorten when the bar
        // runs out of room. A frame with a most would take that much of the bar whatever the words.
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(reduceMotion ? nil : Motion.status, value: chip)
        .animation(reduceMotion ? nil : Motion.status, value: badgeText)
        .modifier(AnchorRecorder(menu: .yours(view.part), ui: ui))
        .modifier(YoursShowing(id: view.part, slot: .topbar, actions: actions))
        .contextMenu { YoursMenu(id: view.part, ui: ui, actions: actions, target: target) }
        .pickTarget(target, name: name)
        .tip(name)
        .accessibilityLabel((chip.map { "\(name): \($0.label)" } ?? name) + (badgeText.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(pressed ? .isSelected : [])
    }
}

/// What opens under a view's chip (Figma P2, T4): the view's own area, as tall as what it draws. A sheet of the
/// view's shows inside it. Esc and a click outside close it, like the bar's own dropdowns.
struct YoursPopover: View {
    let id: String
    let maxHeight: CGFloat

    static let widths: ClosedRange<CGFloat> = 220...560
    static let width: CGFloat = 320

    var body: some View {
        let part = PartsManager.shared.parts[id]
        let name = part?.name ?? id
        VStack(alignment: .leading, spacing: 0) {
            if part?.neverLoaded == true {
                YoursTrouble(name: name)
            } else {
                YoursFitted(id: id, most: max(maxHeight - 16, 60), takesFocus: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

// MARK: Status bar (P5)

/// A view in the strip along the window's bottom (Figma P5): its own area, the strip's height.
struct YoursStripItem: View {
    let view: LayoutView
    let ui: WorkspaceUI
    let actions: CoralActions

    private var target: PickTarget { .placed(id: view.part) }

    var body: some View {
        let part = PartsManager.shared.parts[view.part]
        let name = part?.name ?? view.part
        Group {
            if part?.neverLoaded == true {
                YoursTrouble(name: name)
            } else {
                // One line in a strip: centered top to bottom, from the leading edge.
                YoursBody(id: view.part, slot: .statusbar, actions: actions, alignment: .leading)
            }
        }
        .frame(maxWidth: view.width.map { _ in view.width(0, in: 80...2_000) } ?? .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .contextMenu { YoursMenu(id: view.part, ui: ui, actions: actions, target: target) }
        .pickTarget(target, name: name)
    }
}

// MARK: Floating (P4)

/// Where a floating panel sits (Figma P4). Pure, so the tests pin it.
enum YoursFloatingPlace {
    /// How close to an edge a panel let go snaps onto it.
    static let snap: CGFloat = 16
    /// How far inside the window a panel stays.
    static let inset: CGFloat = 8

    /// What a panel leaves clear above it where it first opens: a tab's head, with its buttons.
    static let headRoom: CGFloat = 64

    /// Where the `index`th panel opens before it was ever dragged: down the trailing edge, under a tab's head.
    static func initial(index: Int, size: CGSize, window: CGSize, top: CGFloat) -> CGPoint {
        let x = window.width - size.width - inset * 2
        return clamp(CGPoint(x: x, y: top + inset + headRoom + CGFloat(index) * 28), size: size, window: window, top: top)
    }

    /// The point kept inside the window, under the bar. A panel larger than the window keeps its top-left in.
    static func clamp(_ point: CGPoint, size: CGSize, window: CGSize, top: CGFloat) -> CGPoint {
        let maxX = max(window.width - size.width - inset, inset)
        let maxY = max(window.height - size.height - inset, top + inset)
        return CGPoint(x: min(max(point.x, inset), maxX), y: min(max(point.y, top + inset), maxY))
    }

    /// A corner of the window, inside it and under the bar.
    static func corner(_ corner: Alignment, size: CGSize, window: CGSize, top: CGFloat) -> CGPoint {
        let far = CGPoint(x: corner.horizontal == .leading ? -.greatestFiniteMagnitude : .greatestFiniteMagnitude,
                          y: corner.vertical == .top ? -.greatestFiniteMagnitude : .greatestFiniteMagnitude)
        return clamp(far, size: size, window: window, top: top)
    }

    /// Where a drag let go lands: kept inside, and onto an edge it ended within `snap` of.
    static func settle(_ point: CGPoint, size: CGSize, window: CGSize, top: CGFloat) -> CGPoint {
        var point = clamp(point, size: size, window: window, top: top)
        let maxX = max(window.width - size.width - inset, inset)
        let maxY = max(window.height - size.height - inset, top + inset)
        if point.x - inset < snap { point.x = inset } else if maxX - point.x < snap { point.x = maxX }
        if point.y - (top + inset) < snap { point.y = top + inset } else if maxY - point.y < snap { point.y = maxY }
        return point
    }
}

/// A floating panel (Figma P4): the view's name and the Yours tag on a bar that drags it, a × that puts it away, and
/// the view's own area. It stays where it was let go, snaps to the window's edges, and sits above the columns and
/// under the trust layer. ⌥⌘F hides every panel.
struct YoursPanel: View {
    let view: LayoutView
    let index: Int
    let window: CGSize
    let ui: WorkspaceUI
    let actions: CoralActions

    /// How far the bar has been dragged, while it is.
    @State private var drag: CGSize?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let widths: ClosedRange<CGFloat> = 220...720
    static let heights: ClosedRange<CGFloat> = 80...600

    /// Where the panel rests in a window: as large as the layout asks, where it opens or where it was last let go.
    static func rest(_ view: LayoutView, index: Int, window: CGSize, ui: WorkspaceUI) -> CGRect {
        let size = CGSize(width: min(view.width(width, in: widths), max(window.width - YoursFloatingPlace.inset * 2, 120)),
                          height: view.height(height, in: heights) + barHeight)
        let top = ui.columnsTop
        let origin = ui.floatingPlaces[view.part].map { YoursFloatingPlace.clamp($0, size: size, window: window, top: top) }
            ?? YoursFloatingPlace.initial(index: index, size: size, window: window, top: top)
        return CGRect(origin: origin, size: size)
    }
    static let width: CGFloat = 380
    static let height: CGFloat = 170
    static let barHeight: CGFloat = 34

    private var target: PickTarget { .placed(id: view.part) }

    var body: some View {
        let part = PartsManager.shared.parts[view.part]
        let name = part?.name ?? view.part
        let resting = Self.rest(view, index: index, window: window, ui: ui)
        let size = resting.size, rest = resting.origin
        let top = ui.columnsTop
        let origin = drag.map { YoursFloatingPlace.clamp(CGPoint(x: rest.x + $0.width, y: rest.y + $0.height), size: size, window: window, top: top) } ?? rest
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(name)
                    .font(TypeScale.chip)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                GlyphButton(glyph: "×", help: "Hide") { ui.closeFloating(view.part) }
                    .accessibilityLabel("Hide \(name)")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .frame(height: Self.barHeight)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged {
                    drag = $0.translation
                    // The panel moves itself under the pointer; the places it could go instead light up (D16).
                    ui.dragYours(view.part, at: $0.location, panel: true, start: $0.startLocation)
                }
                .onEnded { value in
                    let landed = YoursFloatingPlace.settle(CGPoint(x: rest.x + value.translation.width, y: rest.y + value.translation.height),
                                                           size: size, window: window, top: top)
                    // On the canvas it stays where it was let go; on another lit place it moves there; after esc it goes back.
                    ui.dropYours(at: value.location, tab: ui.actions?.workspace.selectedTab, panelOrigin: landed)
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8)) { drag = nil }
                })
            .contextMenu { YoursMenu(id: view.part, ui: ui, actions: actions, target: target) }
            Group {
                if part?.neverLoaded == true {
                    YoursTrouble(name: name).frame(maxHeight: .infinity, alignment: .top)
                } else {
                    YoursBody(id: view.part, slot: .floating, actions: actions)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
        }
        .frame(width: size.width, height: size.height)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .clipShape(.rect(cornerRadius: 12))
        .pickTarget(target, name: name)
        .offset(x: origin.x, y: origin.y)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), floating panel")
        // The bar moves it by pointer; without one, each corner is an action (VoiceOver, Voice Control).
        .accessibilityAction(named: "Move to top left") { ui.placeFloating(view.part, at: YoursFloatingPlace.corner(.topLeading, size: size, window: window, top: top)) }
        .accessibilityAction(named: "Move to top right") { ui.placeFloating(view.part, at: YoursFloatingPlace.corner(.topTrailing, size: size, window: window, top: top)) }
        .accessibilityAction(named: "Move to bottom left") { ui.placeFloating(view.part, at: YoursFloatingPlace.corner(.bottomLeading, size: size, window: window, top: top)) }
        .accessibilityAction(named: "Move to bottom right") { ui.placeFloating(view.part, at: YoursFloatingPlace.corner(.bottomTrailing, size: size, window: window, top: top)) }
    }
}

// MARK: Whole tab (P3)

/// A whole-tab view's row in the tab list (Figma P3): its mark in the violet that says "yours", its name, and
/// "Yours" where an agent's row says what it is doing. A click gives it the canvas.
struct YoursTabRow: View {
    let view: LayoutView
    let ui: WorkspaceUI
    let actions: CoralActions
    let selection: Namespace.ID

    @State private var hovering = false

    private var target: PickTarget { .placed(id: view.part) }

    var body: some View {
        let part = PartsManager.shared.parts[view.part]
        let name = part?.name ?? view.part
        let selected = ui.yoursTab == view.part
        Button {
            ui.hideCard()
            ui.showYoursTab(view.part)
        } label: {
            HStack(spacing: 10) {
                YoursMark(size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(TypeScale.rowTitle)
                        .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                        .lineLimit(1)
                    Text(part?.problem == nil ? "Mod" : "Didn't load")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                if selected {
                    SelectedBackground(cornerRadius: 10)
                        .matchedGeometryEffect(id: "selection", in: selection)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 10).fill(Theme.overlay(0.04)).transition(.opacity)
                }
            }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .yoursDraggable(view.part, ui: ui)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .contextMenu { YoursMenu(id: view.part, ui: ui, actions: actions, target: target) }
        // Its row is what pick mode points at while another page has the canvas; on the canvas, the page itself is.
        .modifier(PickWhen(on: !selected, target: target, name: name))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// The mark of a view of the person's own where an agent's mark would be: a small grid on the violet wash.
struct YoursMark: View {
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27)
            .fill(Theme.yoursPill)
            .frame(width: size, height: size)
            .overlay {
                Icon(.dashboardSquare, size: size * 0.6)
                    .foregroundStyle(Theme.yoursText)
            }
            .accessibilityHidden(true)
    }
}

/// A pick target only while `on`: one view never publishes the same target from two places at once.
private struct PickWhen: ViewModifier {
    let on: Bool
    let target: PickTarget
    let name: String

    func body(content: Content) -> some View {
        if on { content.pickTarget(target, name: name) } else { content }
    }
}
