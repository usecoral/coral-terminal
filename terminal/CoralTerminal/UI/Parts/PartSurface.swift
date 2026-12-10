import CoralKit
import CoralParts
import SwiftUI

/// A Part's own area in its slot (P2.3, docs/36 §9): its tree drawn natively, clipped to the slot, so nothing a Part
/// draws leaves it. A new tree animates in (a fade under Reduce Motion). The area can hold the keyboard: a click in
/// it or Tab gives it focus, and only then do keys reach the Part (§9.6), and only the ones Coral doesn't keep: no
/// ⌘, ⌃ or ⌥ chord, no Tab, no Esc. A field inside it takes the keyboard for itself while it is typed in.
struct PartSurface: View {
    /// The Part's last tree; nil draws nothing.
    let tree: PartNode?
    let host: PartHost?
    /// What VoiceOver calls the area: the Part's name.
    var name = "Mod"
    /// Where the tree sits in an area larger than it: from the top in a pane, a section and a panel; centered top to
    /// bottom in a strip, which is one line tall (P4.1).
    var alignment: Alignment = .topLeading
    /// Takes the keyboard as it comes in: what opens under a chip in the top bar (P4.1), which the person just asked for.
    var takesFocus = false
    /// Whether the area takes the keyboard on a click. Not a pane's header (L8): a press on its button or on its
    /// empty room must leave the keys with the tab under it, as Coral's own row did.
    var keyboard = true

    @FocusState private var focused: Bool
    @State private var size = CGSize.zero
    @State private var fieldFocus = PartFieldFocus()
    /// The area's named lists, between which rows are carried (K6).
    @State private var board = PartBoard()
    /// The area's one tip and its one reader of the wheel (K6): both stay inside the area.
    @State private var tips = PartTips()
    @State private var wheels = PartWheelHub()
    @Environment(\.tips) private var center

    /// The area's own coordinate space: a pointer event is told to a Part only while the pointer is inside it.
    static let space = "PartSurface"
    /// More animated pictures than this in one tree and none of them plays (§9.1).
    static let playingLimit = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Off in this project (P2.5): Coral's plain line in its place, and nothing of the mod's takes keys or clicks.
        let gate = host?.gate() ?? .open
        ZStack {
            switch gate {
            case .off:
                ModOffLine(name: name, askAgain: host?.askAgain ?? {})
            case .cantRun(let reason):
                ModOffLine(name: name, reason: reason, askAgain: host?.askAgain ?? {})
            case .open, .asking:
                surface.transition(.opacity)
            }
        }
        // Coral's own line over the mod's area, takes no click (P8.9 S5c): what it tried that its yes doesn't cover.
        .overlay(alignment: .bottom) {
            if gate == .open, let said = host?.said() {
                ModSaidLine(name: name, words: said)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(PartMotion.change(reduceMotion: reduceMotion), value: host?.said())
        .animation(PartMotion.change(reduceMotion: reduceMotion), value: gate)
        .onAppear { host?.shown() }
        .onChange(of: host?.project) { host?.shown() }
    }

    private var surface: some View {
        ZStack(alignment: alignment) {
            if let tree { PartNodeView(node: tree) }
            // A row carried between the lists of a board (K6), over every list and under a sheet. Nothing while none is.
            // The tip of a node that asked, inside the area. Nothing while none shows.
            if let tip = tips.shown {
                PartTipLayer(tip: tip).transition(.opacity)
            }
            // The one reader of the wheel, while the tree has a node that takes it.
            if tree.map(Self.takesWheel) == true {
                PartWheelReader(hub: wheels).frame(width: 0, height: 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityHidden(true)
            }
            if board.carry != nil {
                PartBoardLayer(board: board).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: board.carry == nil)
        .animation(Motion.hover, value: tips.shown)
        .onChange(of: tree) { board.treeChanged() }
        // The least of 0: a tree larger than the area never makes the area, and its clip, as large as itself.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: alignment)
        .animation(PartMotion.change(reduceMotion: reduceMotion), value: tree)
        // A sheet of the Part's own: over this area and no further, so the rest of the window stays lit and usable.
        .modifier(PartSheetLayer(sheet: PartSheetModel.first(in: tree), name: name, host: host))
        .clipped()
        .contentShape(.rect)
        .focusable(keyboard)
        .focusEffectDisabled()
        .focused($focused)
        // A click anywhere in the area gives it the keyboard, but not one that just put the caret in a field.
        .simultaneousGesture(TapGesture().onEnded { if keyboard, !fieldFocus.has, PartSheetModel.first(in: tree) == nil { focused = true } })
        .onKeyPress(phases: [.down, .repeat]) { press in
            // While a sheet is up, the keys are the sheet's: nothing is typed to what lies under it.
            guard PartSheetModel.first(in: tree) == nil, let key = Self.key(press.key, modifiers: press.modifiers) else { return .ignored }
            // A key held down repeats: only the first press is the person's (docs/39 section 1.2).
            if press.phase == .down {
                host?.activate(.key(key.name, modifiers: key.modifiers), .key)
            } else {
                host?.send(.key(key.name, modifiers: key.modifiers))
            }
            return .handled
        }
        .onChange(of: focused) { _, has in host?.send(.focus(has)) }
        .onAppear {
            // Next turn: the area must be in the window before it can take the keyboard.
            if takesFocus { DispatchQueue.main.async { focused = true } }
        }
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        // The copy's `size` and `here` (docs/39 section 2.1): whole points, at most ten a second (`ModWorkspaceData`).
        .onChange(of: size, initial: true) { _, now in host?.resized(now) }
        .onChange(of: host?.tab) { host?.resized(size) }
        .environment(\.partHost, host)
        .environment(\.partSurfaceSize, size)
        .environment(\.partFieldFocus, fieldFocus)
        .environment(\.partHasFields, tree.map(PartFieldGuard.holdsField) ?? false)
        .environment(\.partPlaysPictures, playing <= Self.playingLimit)
        .environment(\.partRunsLoops, tree.map(PartLoopModel.count(in:)) ?? 0 <= PartLoopModel.limit)
        .environment(\.partRunsFrames, tree.map(PartFramesModel.count(in:)) ?? 0 <= PartFramesModel.limit)
        .environment(\.partBoard, board)
        .environment(\.partTips, tips)
        .environment(\.partWheels, wheels)
        .onChange(of: size, initial: true) { _, now in wheels.surface = now }
        .onAppear { wheels.held = { [center] in center?.modsBlocked == true } }
        // What a Part draws can't act for it: a link in its Markdown opens nothing, and its code blocks get no
        // Run in shell or Open (those are the tab's own, for what its agent wrote). Opening is a power (§6).
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .environment(\.chatLinks, false)
        .environment(\.codeActions, nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    /// Whether any node of the tree takes the wheel.
    static func takesWheel(_ node: PartNode) -> Bool {
        PartWheel.handler(node) != nil || node.children.contains(where: takesWheel)
    }

    /// How many of the tree's pictures are animated ones.
    private var playing: Int {
        guard let tree, let host else { return 0 }
        func count(_ node: PartNode) -> Int {
            let own = node.type == PartPrimitive.image.rawValue && host.picture(node.text("src") ?? "")?.animated == true ? 1 : 0
            return node.children.reduce(own) { $0 + count($1) }
        }
        return count(tree)
    }

    /// The key as a Part hears it ("j", "enter", "up"), or nil for one Coral keeps.
    static func key(_ key: KeyEquivalent, modifiers: EventModifiers) -> (name: String, modifiers: [String])? {
        guard modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
        let name: String
        switch key {
        case .tab, .escape: return nil
        case .return: name = "enter"
        case .space: name = "space"
        case .upArrow: name = "up"
        case .downArrow: name = "down"
        case .leftArrow: name = "left"
        case .rightArrow: name = "right"
        case .delete: name = "backspace"
        case .deleteForward: name = "delete"
        case .home: name = "home"
        case .end: name = "end"
        case .pageUp: name = "pageup"
        case .pageDown: name = "pagedown"
        default:
            // A plain character; the private-use codes AppKit gives function keys are not for a Part.
            guard let scalar = key.character.unicodeScalars.first, !(0xF700...0xF8FF).contains(scalar.value),
                  scalar.value >= 0x20, scalar.value != 0x7F else { return nil }
            name = String(key.character)
        }
        return (name, modifiers.contains(.shift) ? ["shift"] : [])
    }
}
