import AppKit
import SwiftUI

/// What the message box's model and effort show and hold while one is being changed (Figma EF1 to EF4).
@MainActor
@Observable
final class ModelDial {
    enum Panel: Equatable {
        case list
        /// Claude Code's own warning, passed on: the pick waits for a yes.
        case ask(ModelChange, name: String)
    }

    let levels: [String]
    /// The effort line is open.
    private(set) var open = false
    /// Where the word is on the line; between two levels while it is scrolled or dragged.
    private(set) var at: Double
    /// The level it was opened at: Esc goes back to it.
    private(set) var from: Int
    var panel: Panel?
    var selection = 0
    var forNewChats = false
    /// Picked and on its way into the agent.
    private(set) var pending: ModelChange?

    @ObservationIgnored var change: (ModelChange, @escaping @MainActor (ModelSwitch.Outcome) -> Void) -> Void = { _, _ in }
    @ObservationIgnored private var rolled: (from: Int, sum: Double)?
    @ObservationIgnored private var rest: Task<Void, Never>?
    /// The pointer is on the model's name.
    @ObservationIgnored var overBadge = false

    init(levels: [String], level: String?) {
        self.levels = levels
        let start = level.flatMap { levels.firstIndex(of: $0) } ?? 0
        from = start
        at = Double(start)
    }

    var last: Int { max(levels.count - 1, 0) }
    /// The level nearest to where the word is.
    var index: Int { Self.nearest(at, last: last) }
    var level: String? { levels.indices.contains(index) ? levels[index] : nil }

    nonisolated static func nearest(_ at: Double, last: Int) -> Int { min(max(Int(at.rounded()), 0), last) }

    /// A wheel's or trackpad's step on the line: up is more, a sideways swipe follows the fingers. 36 pt a level, and
    /// no single event jumps more than 14.
    nonisolated static func step(dx: Double, dy: Double, precise: Bool) -> Double {
        let raw = abs(dx) > abs(dy) ? dx : dy
        return min(max(raw * (precise ? 1 : 14), -14), 14)
    }

    /// Where a scroll that stopped comes to rest: the nearest level, or one further when it was too small for that.
    nonisolated static func settled(_ at: Double, from: Int, sum: Double, last: Int) -> Int {
        let near = nearest(at, last: last)
        guard near == from, abs(sum) > 1 else { return near }
        return min(max(near + (sum > 0 ? 1 : -1), 0), last)
    }

    // MARK: The effort line

    private func move(_ to: Double, follow: Bool = false) {
        let animation: Animation = follow ? .interactiveSpring(response: 0.18, dampingFraction: 0.86) : .spring(response: 0.34, dampingFraction: 0.74)
        withAnimation(Motion.reduce ? nil : animation) { at = to }
    }

    func start() {
        guard !open, pending == nil, levels.count > 1 else { return }
        from = index
        withAnimation(Motion.reduce ? nil : .spring(response: 0.25, dampingFraction: 0.82)) {
            panel = nil
            open = true
        }
    }

    func step(_ by: Int) { move(Double(min(max(index + by, 0), last))) }

    func drag(to place: Double) { move(min(max(place, -0.25), Double(last) + 0.25), follow: true) }

    func scroll(_ delta: Double) {
        guard open, delta != 0 else { return }
        var roll = rolled ?? (index, 0)
        roll.sum += delta
        rolled = roll
        drag(to: at + delta / 36)
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { return }
            self?.settle()
        }
    }

    private func settle() {
        rest?.cancel()
        rest = nil
        guard let roll = rolled else { return }
        rolled = nil
        move(Double(Self.settled(at, from: roll.from, sum: roll.sum, last: last)))
    }

    /// Esc: the line closes and the level is what it was.
    func revert() {
        rest?.cancel()
        rolled = nil
        shut(at: from)
    }

    /// Return, a click away, a drag let go: the line closes and a new level goes into the agent.
    func commit() {
        guard open else { return }
        let to = rolled.map { Self.settled(at, from: $0.from, sum: $0.sum, last: last) } ?? index
        rest?.cancel()
        rolled = nil
        shut(at: to)
        guard to != from, levels.indices.contains(to) else { return }
        send(ModelChange(to: .effort(levels[to])))
    }

    private func shut(at to: Int) {
        withAnimation(Motion.reduce ? nil : .spring(response: 0.28, dampingFraction: 0.86)) {
            open = false
            at = Double(to)
        }
    }

    // MARK: Models

    func pick(_ option: ModelOption) {
        let change = ModelChange(to: .model(option), forNewChats: forNewChats)
        closePanel()
        send(change)
    }

    /// Claude Code's question about a pick (`WorkspaceUI.modelAsks`).
    func ask(_ change: ModelChange) {
        guard case .model(let option) = change.to else { return }
        commit()
        withAnimation(Motion.reduce ? .easeOut(duration: 0.12) : Motion.standard) { panel = .ask(change, name: option.name) }
    }

    var isAsking: Bool { if case .ask = panel { true } else { false } }

    /// Something else takes over (a shortcut, talking): the level picked so far goes in, a list just closes.
    func leave() {
        commit()
        if panel != nil { closePanel() }
    }

    func confirm() {
        guard case .ask(var change, _) = panel else { return }
        change.confirmed = true
        closePanel()
        send(change)
    }

    func openList(selecting row: Int) {
        commit()
        guard pending == nil else { return }
        selection = row
        forNewChats = false
        withAnimation(Motion.reduce ? .easeOut(duration: 0.12) : Motion.standard) { panel = .list }
    }

    func closePanel() {
        withAnimation(.easeOut(duration: 0.14)) { panel = nil }
    }

    // MARK: Into the agent

    private func send(_ change: ModelChange) {
        withAnimation(Motion.hover) { pending = change }
        self.change(change) { [weak self] outcome in self?.ended(change, outcome) }
    }

    private func ended(_ change: ModelChange, _ outcome: ModelSwitch.Outcome) {
        withAnimation(Motion.reduce ? nil : Motion.standard) {
            pending = nil
            if case .done = outcome { return }
            if case .effort = change.to { at = Double(from) }
        }
    }
}

// MARK: - Views

/// "Opus 5.6 Medium" in the message box's row. The name opens the models, the word opens its line.
struct ModelBadge: View {
    let tab: TabItem
    let ui: WorkspaceUI
    let options: [ModelOption]
    let dial: ModelDial

    @State private var overName = false
    @State private var overWord = false
    @State private var dragged = false
    @State private var nudge: Task<Void, Never>?

    /// Between turns: only then does the agent's own picker open.
    private var idle: Bool { tab.status != .working && tab.status != .needsYou && dial.pending == nil }
    private var live: Bool { ModelSwitch.kinds.contains(tab.kind) }
    private var wait: String { dial.pending != nil ? "Changing…" : "Change it when \(tab.shortName) stops" }

    var body: some View {
        HStack(spacing: 2) {
            name
            if dial.levels.count > 1 { word } else if let effort = tab.effort { plain(Effort.name(effort)) }
        }
        .opacity(live && !idle ? 0.55 : 1)
        .animation(Motion.hover, value: idle)
    }

    private var shown: String {
        if case .model(let option) = dial.pending?.to { return option.name }
        return tab.model ?? ""
    }

    private func plain(_ text: String) -> some View {
        Text(text)
            .font(TypeScale.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize()
            .padding(.horizontal, 6)
            .contentTransition(.opacity)
    }

    @ViewBuilder
    private var name: some View {
        let words = Text(shown)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.textPrimary)
            .fixedSize()
            .contentTransition(.opacity)
            .animation(Motion.standard, value: shown)
            .padding(.horizontal, 7)
            .frame(height: 26)
        if live, !options.isEmpty {
            Button {
                if dial.panel == nil {
                    dial.openList(selecting: options.firstIndex { ModelSwitch.plain($0.name) == ModelSwitch.plain(shown) } ?? 0)
                } else {
                    dial.closePanel()
                }
            } label: {
                words
                    .background(Theme.overlay(dial.panel != nil ? 0.09 : overName ? 0.05 : 0), in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .disabled(!idle)
            .onHover { over in
                dial.overBadge = over
                withAnimation(Motion.hover) { overName = over && idle }
            }
            .tip(idle ? "Change the model" : wait)
            .accessibilityLabel("Model, \(shown)")
        } else {
            words.accessibilityLabel("Model, \(shown)")
        }
    }

    private var word: some View {
        EffortWord(at: dial.at, open: dial.open ? 1 : 0, names: dial.levels.map(Effort.name), still: Motion.reduce)
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(Theme.overlay(overWord && !dial.open ? 0.05 : 0), in: .rect(cornerRadius: 7))
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard idle else { return }
                    if !dragged, abs(drag.translation.width) > 4 {
                        dragged = true
                        dial.start()
                        dragFrom = Double(dial.index)
                    }
                    if dragged { dial.drag(to: dragFrom + drag.translation.width / 44) }
                }
                .onEnded { _ in
                    guard idle else { return }
                    if dragged || dial.open { dial.commit() } else { dial.start() }
                    dragged = false
                })
            .onHover { over in withAnimation(Motion.hover) { overWord = over && idle } }
            .tip(dial.open ? "" : idle ? "Change the effort" : wait)
            .background { EventReader(active: dial.open, take: taken) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Effort")
            .accessibilityValue("\(dial.level.map(Effort.name) ?? ""), \(dial.index + 1) of \(dial.levels.count)")
            .accessibilityHint(idle ? "" : wait)
            .accessibilityAdjustableAction { way in
                guard idle else { return }
                dial.start()
                dial.step(way == .increment ? 1 : -1)
                // The last of several steps goes in, not each.
                nudge?.cancel()
                nudge = Task {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { dial.commit() }
                }
            }
    }

    @State private var dragFrom = 0.0

    private func taken(_ event: NSEvent, inside: Bool) -> Bool {
        switch event.type {
        case .scrollWheel:
            guard inside else { return false }
            dial.scroll(ModelDial.step(dx: event.scrollingDeltaX, dy: Self.up(event), precise: event.hasPreciseScrollingDeltas))
            return true
        case .leftMouseDown, .rightMouseDown:
            if !inside { dial.commit() }
            return false
        default: return false
        }
    }

    /// The wheel turned away from the hand, or fingers moving up the trackpad, whatever Natural Scrolling is set to.
    private static func up(_ event: NSEvent) -> Double {
        event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
    }
}

/// The models above the box, or Claude Code's question before it changes one mid-chat.
struct ModelPanel: View {
    let tab: TabItem
    let options: [ModelOption]
    let panel: ModelDial.Panel
    let dial: ModelDial

    var body: some View {
        Group {
            switch panel {
            case .list: list
            case .ask(_, let name): ask(name)
            }
        }
        .padding(7)
        .frame(width: 340)
        .floatingCard(cornerRadius: 12)
        .background { EventReader(active: true, take: { event, inside in
            // A press on the name itself closes the list by its own button.
            if event.type != .scrollWheel, !inside, !dial.overBadge { dial.closePanel() }
            return false
        }) }
        .accessibilityElement(children: .contain)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(options.enumerated()), id: \.element.id) { at, option in
                let current = ModelSwitch.plain(option.name) == ModelSwitch.plain(tab.model ?? "")
                Button { dial.pick(option) } label: {
                    HStack(spacing: 14) {
                        Text(option.name)
                            .font(.system(size: 13, weight: current ? .semibold : .regular))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize()
                        Spacer(minLength: 0)
                        Text(option.detail)
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 31)
                    .background(Theme.overlay(dial.selection == at ? 0.09 : 0), in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .onHover { if $0 { withAnimation(Motion.hover) { dial.selection = at } } }
                .accessibilityAddTraits(current ? .isSelected : [])
            }
            Rectangle().fill(Theme.hairline(0.08)).frame(height: 1).padding(.vertical, 5).accessibilityHidden(true)
            Button { withAnimation(Motion.standard) { dial.forNewChats.toggle() } } label: {
                HStack {
                    Text("Use for new chats too").font(TypeScale.body).foregroundStyle(Theme.textPrimary)
                    Spacer()
                    AskSwitch(on: dial.forNewChats, focused: dial.selection == options.count)
                }
                .padding(.horizontal, 10)
                .frame(height: 31)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(dial.forNewChats ? "On" : "Off")
        }
        .accessibilityLabel("Models")
    }

    private func ask(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Switch to \(name)?").font(TypeScale.button).foregroundStyle(Theme.textPrimary)
            Text("The next reply reads this whole chat again: slower, and more tokens.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Keep \(tab.model ?? "this one")") { dial.closePanel() }
                    .foregroundStyle(Theme.textSecondary)
                Button("Switch") { dial.confirm() }
                    .foregroundStyle(Theme.coralText)
            }
            .font(TypeScale.button)
            .buttonStyle(PressStyle())
            .padding(.top, 7)
        }
        .padding(9)
    }
}

/// The effort as a word whose weight is the effort; open, over a line that thickens with it. Grey warms to coral, and
/// the top level runs into hot pink with a slow glint along the line.
struct EffortWord: View, Animatable {
    var at: Double
    var open: Double
    let names: [String]
    let still: Bool

    @Environment(\.colorScheme) private var scheme

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(at, open) }
        set { (at, open) = (newValue.first, newValue.second) }
    }

    static let line: CGFloat = 104
    static let size: CGFloat = 12

    private var last: Double { Double(max(names.count - 1, 1)) }
    private var place: Double { min(max(at, 0), last) }
    /// 0 until the last step to the top level, 1 on it.
    private var top: Double { min(max((at - last + 0.6) / 0.6, 0), 1) }

    /// 290 at the least effort to 860 at the most, on the font's own 100 to 900.
    static func weight(_ at: Double, last: Double) -> Double { 290 + 570 * at / last }

    static func font(_ weight: Double) -> NSFont {
        // AppKit's scale for the same axis, by its named weights.
        let stops: [(Double, Double)] = [(200, -0.6), (300, -0.4), (400, 0), (500, 0.23), (600, 0.3), (700, 0.4), (800, 0.56), (900, 0.62)]
        let i = max(0, min(stops.count - 2, (stops.firstIndex { $0.0 > weight } ?? stops.count - 1) - 1))
        let (a, b) = (stops[i], stops[i + 1])
        return .systemFont(ofSize: size, weight: .init(a.1 + (b.1 - a.1) * (weight - a.0) / (b.0 - a.0)))
    }

    private func width(_ i: Int) -> Double {
        guard names.indices.contains(i) else { return 0 }
        return ceil((names[i] as NSString).size(withAttributes: [.font: Self.font(Self.weight(Double(i), last: last))]).width)
    }

    var body: some View {
        let dark = scheme == .dark
        let warm = EffortTone.least(dark).to(EffortTone.warm(dark), min(max((place - 0.8) / 2, 0), 1))
        let end = warm.to(EffortTone.top(dark), top)
        let low = Int(place)
        let closed = width(low) + (width(min(low + 1, names.count - 1)) - width(low)) * (place - Double(low))
        let wide = closed + (Self.line - closed) * open
        ZStack {
            ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                let away = Double(i) - at
                let near = min(max(1 - abs(away) * 1.5, 0), 1)
                if near > 0 {
                    Text(name)
                        .font(Font(Self.font(Self.weight(place, last: last))))
                        .foregroundStyle(LinearGradient(colors: [warm.color, end.color], startPoint: .leading, endPoint: .trailing))
                        .fixedSize()
                        .blur(radius: still ? 0 : (1 - near) * 3)
                        .opacity(near)
                        .offset(x: away * 14, y: -4 * open)
                }
            }
        }
        .frame(width: max(wide, 1), height: 22)
        .overlay(alignment: .bottom) {
            if open > 0.01 { wedge(EffortTone.lineStart.to(EffortTone.lineTop, top).color, dark: dark, wide: wide) }
        }
    }

    private func wedge(_ end: Color, dark: Bool, wide: Double) -> some View {
        ZStack {
            Wedge(share: 1).fill(EffortTone.track(dark).color)
            Wedge(share: max(place / last, 0.001))
                .fill(LinearGradient(colors: [EffortTone.lineStart.color, end], startPoint: .leading, endPoint: .trailing))
            if top >= 1, !still {
                TimelineView(.animation) { time in
                    let turn = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.4) / 1.1
                    LinearGradient(colors: [.clear, EffortTone.glint, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 26)
                        .offset(x: (turn * 1.4 - 0.7) * wide)
                        .opacity(turn < 1 ? 1 : 0)
                        .frame(width: wide, height: 7)
                        .clipShape(Wedge(share: 1))
                }
            }
        }
        .frame(width: wide, height: 7)
        .scaleEffect(x: 0.7 + 0.3 * open)
        .opacity(open)
        .offset(y: 1)
    }
}

/// A line from 1 pt to 6.6 pt thick, up to `share` of its length.
private struct Wedge: Shape {
    var share: Double

    func path(in rect: CGRect) -> Path {
        func half(_ t: Double) -> Double { 0.5 + 2.8 * t }
        let end = rect.width * share
        return Path { p in
            p.move(to: CGPoint(x: 0, y: rect.midY - half(0)))
            p.addLine(to: CGPoint(x: end, y: rect.midY - half(share)))
            p.addLine(to: CGPoint(x: end, y: rect.midY + half(share)))
            p.addLine(to: CGPoint(x: 0, y: rect.midY + half(0)))
            p.closeSubpath()
        }
    }
}

/// Hears scrolling and presses in its window while `active`; `inside`: over this view. True takes the event.
private struct EventReader: NSViewRepresentable {
    let active: Bool
    let take: @MainActor (NSEvent, _ inside: Bool) -> Bool

    final class Reader: NSView {
        var active = false
        var take: (@MainActor (NSEvent, Bool) -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                nonisolated(unsafe) let event = event
                let used = MainActor.assumeIsolated {
                    guard let self, self.active, event.window === self.window else { return false }
                    return self.take?(event, self.bounds.contains(self.convert(event.locationInWindow, from: nil))) == true
                }
                return used ? nil : event
            }
        }
    }

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.active = active
        view.take = take
    }
}
