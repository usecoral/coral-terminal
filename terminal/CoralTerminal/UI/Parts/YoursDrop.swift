import CoralParts
import SwiftUI

// Dragging a view of the person's own into place (plan D16, Figma "Make it yours" V1 to V4). A view is picked up by
// Coral's own frame around it (a section's header, a chip, a panel's bar, a whole tab's row or head), never by its
// inside. While it is carried every place it can go lights up with its name; the one under the pointer fills; letting
// go there writes the same layout file "Move to" writes. The lit places are the safe areas: there is none over the
// search field, Needs you or an ask.

/// The room the top bar's groups leave, in window points: where a chip can be dropped on either side of search.
struct BarRooms: Equatable {
    var leadingEnd: CGFloat = 0
    var centerStart: CGFloat = 0
    var centerEnd: CGFloat = 0
    var trailingStart: CGFloat = 0
}

/// One place a carried view can land.
struct YoursDropZone: Equatable, Identifiable {
    var slot: LayoutSlot
    /// In the top bar: the side before the search field.
    var leading = false
    var rect: CGRect
    /// The slot holds all the views a layout lets it (`CoralLayout.limits`): shown, and takes no drop.
    var full = false

    var id: String { slot.rawValue + (leading ? "-leading" : "") }

    /// The first zone that holds the point: they are listed small ones first, the canvas last.
    static func under(_ point: CGPoint, in zones: [YoursDropZone]) -> YoursDropZone? {
        zones.first { $0.rect.insetBy(dx: -4, dy: -4).contains(point) }
    }

    static let barHeight: CGFloat = 30
    static let paneWidth: CGFloat = 216
    /// What a zone on the canvas leaves clear above it: a tab's head.
    static let headRoom: CGFloat = 66

    /// The places `id` can go in this layout, from where the window's own pieces are (window points, top-left origin).
    /// `sidebar`: the sidebar's column while it shows its lists; `rows`: its tab list's frame.
    /// `barOrigin`: where the bar itself starts, since its rooms are in its own space (a tree may put it over the work
    /// area only); `strip`: the status strip's frame, empty while nothing is in it.
    static func zones(layout: CoralLayout, dragging id: String, window: CGSize, bar: BarRooms, sidebar: CGRect?, rows: CGRect,
                      canvas: CGRect, barOrigin: CGPoint = .zero, strip: CGRect? = nil) -> [YoursDropZone] {
        let offered = layout.slotsForViews
        let here = layout.slot(of: id)
        func full(_ slot: LayoutSlot) -> Bool {
            here != slot && layout.views(in: slot).count >= (CoralLayout.limits[slot] ?? .max)
        }
        var zones: [YoursDropZone] = []
        // The bar, on either side of the search field, in the room its groups leave.
        let y = barOrigin.y + (TopBar.height - barHeight) / 2
        let lead = CGRect(x: barOrigin.x + bar.leadingEnd + 8, y: y, width: bar.centerStart - bar.leadingEnd - 16, height: barHeight)
        let trail = CGRect(x: barOrigin.x + bar.centerEnd + 8, y: y, width: bar.trailingStart - bar.centerEnd - 16, height: barHeight)
        // Only where the window has Coral's bar: a tree may draw its own.
        if offered.contains(.topbar) {
            if lead.width >= 48 { zones.append(YoursDropZone(slot: .topbar, leading: true, rect: lead, full: full(.topbar))) }
            if trail.width >= 48 { zones.append(YoursDropZone(slot: .topbar, rect: trail, full: full(.topbar))) }
        }
        // The sidebar's two: a whole tab leads the tab list, a section sits under it.
        if let sidebar, sidebar.width >= 200, rows.height > 60 {
            let x = sidebar.minX + 4, width = sidebar.width - 8
            if offered.contains(.tab) {
                zones.append(YoursDropZone(slot: .tab, rect: CGRect(x: x, y: rows.minY - 9, width: width, height: 18), full: full(.tab)))
            }
            if offered.contains(.sidebar) {
                let height = min(96, rows.height - 40)
                zones.append(YoursDropZone(slot: .sidebar, rect: CGRect(x: x, y: rows.maxY - height, width: width, height: height), full: full(.sidebar)))
            }
        }
        // The strip's place: the window's foot, or where a tree puts the strip (Figma P5: under the canvas only).
        if offered.contains(.statusbar) {
            let place = strip ?? CGRect(x: 8, y: window.height - 8, width: max(window.width - 16, 0), height: 0)
            zones.append(YoursDropZone(slot: .statusbar, rect: CGRect(x: place.minX, y: place.maxY - 22, width: place.width, height: 22),
                                       full: full(.statusbar)))
        }
        // The canvas: a strip on its trailing edge is the right pane, the rest of it floats.
        let top = canvas.minY + headRoom, height = canvas.height - headRoom - 44
        if height >= 80, canvas.width >= paneWidth * 2 {
            zones.append(YoursDropZone(slot: .pane, rect: CGRect(x: canvas.maxX - paneWidth - 8, y: top, width: paneWidth, height: height), full: full(.pane)))
            zones.append(YoursDropZone(slot: .floating, rect: CGRect(x: canvas.minX + 8, y: top, width: canvas.width - paneWidth - 24, height: height),
                                       full: full(.floating)))
        }
        return zones
    }
}

extension View {
    /// Lets a view of the person's own be picked up by this piece of Coral's frame around it (D16): press, move 4 pt,
    /// and it lifts.
    func yoursDraggable(_ id: String, ui: WorkspaceUI) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { ui.dragYours(id, at: $0.location, start: $0.startLocation) }
            .onEnded { ui.dropYours(at: $0.location, tab: ui.actions?.workspace.selectedTab) })
    }
}

/// The lit places, the carried view and the hint, over the window while a view is carried. Under the trust layer.
struct YoursDropLayer: View {
    let ui: WorkspaceUI
    let window: CGSize
    let canvas: CGRect
    /// Where the bar starts and where the status strip is, from the layout's frames.
    var bar: CGPoint = .zero
    var strip: CGRect?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let cardSize = CGSize(width: 232, height: 104)

    var body: some View {
        let drag = ui.yoursDrag
        let zones = drag.map {
            YoursDropZone.zones(layout: ui.layout, dragging: $0.id, window: window, bar: ui.barRooms,
                                sidebar: ui.sidebarShown && ui.sidebarWide ? ui.sidebarFrame : nil, rows: ui.rowsViewport, canvas: canvas,
                                barOrigin: bar, strip: strip)
        } ?? []
        let over = drag.flatMap { YoursDropZone.under($0.point, in: zones) }
        ZStack(alignment: .topLeading) {
            // What a drop reads: the places as they are drawn now.
            Color.clear.allowsHitTesting(false)
                .onChange(of: zones, initial: true) { _, new in ui.yoursZones = new }
            if let drag {
                ForEach(zones) { zone in
                    place(zone, over: over, name: drag.name)
                        .frame(width: zone.rect.width, height: zone.rect.height)
                        .offset(x: zone.rect.minX, y: zone.rect.minY)
                }
                hint(drag, over: over)
                    .fixedSize()
                    .frame(width: canvas.width, alignment: .center)
                    .offset(x: canvas.minX, y: canvas.maxY - 150)
                if !drag.isPanel {
                    YoursCarried(id: drag.id, name: drag.name, size: Self.cardSize)
                        .offset(x: min(max(drag.point.x - 112, 4), max(window.width - Self.cardSize.width - 4, 4)), y: drag.point.y - 10)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : Motion.hover, value: over?.id)
        .accessibilityHidden(true)
        .onChange(of: over?.id) { _, id in
            // Said once for the place under the pointer, with how full it is.
            guard let id, let zone = zones.first(where: { $0.id == id }) else { return }
            let used = ui.layout.views(in: zone.slot).count, most = CoralLayout.limits[zone.slot] ?? 0
            ui.announce(zone.full ? "\(zone.slot.title), full" : "\(zone.slot.title), \(used) of \(most) used")
        }
    }

    /// One lit place: a dashed outline and its name; filled, with what the view will be there, under the pointer;
    /// faint while another one is under it; gray and "Full" when it takes no more.
    private func place(_ zone: YoursDropZone, over: YoursDropZone?, name: String) -> some View {
        let isOver = over?.id == zone.id && !zone.full
        let tint: Color = zone.full ? Theme.textTertiary : Theme.yoursText
        let radius: CGFloat = zone.rect.height < 40 ? 8 : 12
        let title = zone.full ? "Full" : zone.slot == .floating ? "Floating panel" : zone.slot.title
        return RoundedRectangle(cornerRadius: radius)
            .fill(tint.opacity(isOver ? 0.18 : 0.06))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(tint.opacity(isOver ? 1 : 0.7), style: StrokeStyle(lineWidth: 1.5, dash: isOver ? [] : [5, 4]))
            }
            .overlay(alignment: zone.rect.height > 120 ? .top : .center) {
                if isOver, zone.slot == .topbar {
                    // What it will be there: its chip, where it lands (before Coral's own counts, or after its own toggle).
                    HStack {
                        if !zone.leading { Spacer(minLength: 0) }
                        Text(YoursChipModel.label(chip: YoursChipModel.first(in: PartsManager.shared.parts[ui.yoursDrag?.id ?? ""]?.tree), name: name))
                            .font(TypeScale.chip)
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Theme.overlay(0.08), in: .rect(cornerRadius: 7))
                        if zone.leading { Spacer(minLength: 0) }
                    }
                    .padding(.horizontal, 4)
                } else {
                    Text(title)
                        .font(.system(size: zone.rect.height < 20 ? 10 : 11, weight: .semibold))
                        .foregroundStyle(Theme.onYoursButton)
                        .padding(.horizontal, 8)
                        .padding(.vertical, zone.rect.height < 20 ? 1 : 2)
                        .background(zone.full ? Theme.textTertiary : Theme.yoursButton, in: .capsule)
                        .padding(.top, zone.rect.height > 120 ? 12 : 0)
                }
            }
            .opacity(over != nil && !isOver ? 0.35 : 1)
    }

    private func hint(_ drag: WorkspaceUI.YoursDrag, over: YoursDropZone?) -> some View {
        let words: String
        if let over, over.full {
            words = "\(over.slot.title) is full"
        } else if let over, over.slot == .floating {
            words = "Let go to float \(drag.name) here"
        } else if let over {
            words = "Let go to put \(drag.name) in the \(over.slot.title.lowercased())"
        } else {
            words = "Drop it in any lit place"
        }
        return HStack(spacing: 8) {
            Circle().fill(Theme.yoursText).frame(width: 6, height: 6)
            Text(words)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .contentTransition(.opacity)
            Text("esc puts it back")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background {
            Capsule().fill(Theme.card).shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(Capsule().strokeBorder(Theme.yoursText.opacity(0.55), lineWidth: 1))
    }
}

/// The view while it is carried: a small card with its name and what it draws, under the pointer.
private struct YoursCarried: View {
    let id: String
    let name: String
    /// The card's own size: it is held to it before its ground and its clip, so a tall view never draws past the card.
    let size: CGSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(name)
                    .font(TypeScale.chip)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            // What it shows, as it is now: drawn, never pressed.
            PartSurface(tree: PartsManager.shared.parts[id]?.tree, host: nil, name: name)
                .disabled(true)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .clipShape(.rect(cornerRadius: 10))
        .opacity(0.96)
    }
}
