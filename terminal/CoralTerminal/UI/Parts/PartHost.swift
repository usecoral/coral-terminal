import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// What a drawn Part tells its host (P2.3). The views only say what happened; whoever shows the Part (the Parts
/// manager, a test) decides what it means: an event goes to the Part's `onEvent` in the runner, an action to the
/// host's own registry, checked against the Part's powers.
enum PartSignal: Equatable {
    /// A handler the Part named on a node (`onPress: "add"`), with its payload. A person's activation only when the
    /// view that took it says so (`PartHost.activate`, docs/39 section 1.2).
    case event(String, payload: JSONValue)
    /// A named action for the host (`{ action: "url.open", args }`, docs/36 §6).
    case action(PartAction)
    /// A key typed while the Part's slot had the keyboard (§9.6).
    case key(String, modifiers: [String])
    /// The pointer over a node that asked (`pointer: true`), as fractions of that node (§9.1).
    case pointer(node: String, kind: PointerKind, x: Double, y: Double)
    /// The Part's slot took or lost the keyboard.
    case focus(Bool)

    enum PointerKind: String { case move, down, drag, up, leave }
}

/// A picture from a Part's `assets/`, read by the host: the views never open a file.
struct PartPicture {
    let image: NSImage
    /// A GIF or APNG with more than one frame: the host plays it (§9.1).
    var animated = false
    /// An SVG (V1.4): drawn by Coral's renderer off the main thread at the size it is shown, its `currentColor` the
    /// theme's ink. `image` draws the same as an `NSImage`, which only the tests draw: a layout paints with no SVG.
    var svg: PartSVGPicture?
}

/// An SVG of a mod's and what drawing it found. How long a picture takes to draw isn't bounded by its size (shapes
/// stacked on one spot cost every row they cross), so it is drawn off the main thread, and one whose draw took longer
/// than `PartSVGRaster.slowSeconds` is never drawn again.
final class PartSVGPicture: @unchecked Sendable {
    let svg: PartSVG
    /// What each pixel of a draw cost in the trial (its two draws' difference over their areas); nil when nothing
    /// measured it.
    let secondsPerPixel: Double?
    private let lock = NSLock()
    private var isSlow = false

    init(_ svg: PartSVG, secondsPerPixel: Double? = nil) {
        self.svg = svg
        self.secondsPerPixel = secondsPerPixel
    }

    /// The most pixels one draw of it may have so its pixels take about half of `PartSVGRaster.slowSeconds` (V1.6
    /// security audit: a file that passed at 256 px took 2.2 s at 4096). Larger asks are drawn this size and shown a
    /// little soft. A cheap picture, or one nothing measured, is drawn at the window's largest, 4096 px a side.
    var maxPixels: Int {
        let budget = PartSVGRaster.slowSeconds / 2
        let floor = budget / Double(4_096 * 4_096)
        return Int(budget / max(secondsPerPixel ?? 0, floor))
    }

    var slow: Bool { lock.withLock { isSlow } }
    func markSlow() { lock.withLock { isSlow = true } }
}

/// The host's side of a drawn Part, put in the environment by whoever shows it. Absent (a render, a preview):
/// nothing a person does goes anywhere and no picture is found.
@MainActor
struct PartHost {
    var send: (PartSignal) -> Void
    /// The same, for what a person did on purpose: a press, a menu item, a key, a field's Return (docs/39 section 1.2).
    /// Only the view that took it says which; anything sent through `send` is no activation.
    var activate: (PartSignal, ModActivation) -> Void = { _, _ in }
    /// A picture by its path inside the Part (`assets/logo.png`).
    var picture: (String) -> PartPicture? = { _ in nil }
    /// What the mod is in the project this copy shows (P2.5): off there, a plain line takes its place.
    var gate: () -> ModConsent.Gate = { .open }
    /// The plain line's Ask again.
    var askAgain: () -> Void = {}
    /// The id of the project the surface shows, when it knows it (P2.5).
    var project: String?
    /// The surface came on screen or its project changed: the consent card asks there if it must.
    var shown: () -> Void = {}
    /// Whether this copy's area has the keyboard: a sheet it puts up takes the keyboard only then (P2.8 review).
    var holdsFocus: () -> Bool = { false }
    /// The mod's name, for Coral's own words around its area (the drop highlight's "Drop into …", docs/39 section 6).
    var modName = ""
    /// Files the person dropped on a node with `onDrop`: handed to the file broker, which keeps them and tells the mod.
    /// False when none was taken.
    var dropFiles: (_ urls: [URL], _ handler: String, _ payload: JSONValue?) -> Bool = { _, _, _ in false }
    /// The file a node's `dragFile` names, as the file broker checked it; nil when it may not be dragged out.
    /// `starting`: the drag begins (it is logged); else it is looked up for Coral's own preview of it.
    var dragFile: (_ path: String, _ starting: Bool) -> URL? = { _, _ in nil }
    /// The tab a pane or a header sits on, for the copy's `here` (docs/39 section 2.1); nil anywhere else.
    var tab: String?
    /// The area's size changed, in points (`PartSurface`): the copy's `size`.
    var resized: (CGSize) -> Void = { _ in }
    /// How many times the mod drew this copy, so a view can tell a new draw from SwiftUI drawing the same tree again
    /// (an editor's echo rule, K13); nil where nobody counts.
    var draws: () -> Int? = { nil }
    /// What Coral says in the mod's place for a moment (`PartsManager.refusedSaid`); nil says nothing.
    var said: () -> String? = { nil }
}

private struct PartHostKey: EnvironmentKey {
    static let defaultValue: PartHost? = nil
}

extension EnvironmentValues {
    var partHost: PartHost? {
        get { self[PartHostKey.self] }
        set { self[PartHostKey.self] = newValue }
    }

    /// Whether a text field inside the Part's area has the keyboard, so a click on it isn't taken for the area's.
    @Entry var partFieldFocus: PartFieldFocus? = nil
    /// The size of the Part's area (`PartSurface`), for what must stay inside it.
    @Entry var partSurfaceSize = CGSize.zero
    /// False when the tree holds more animated pictures than the host plays: then each is drawn once.
    @Entry var partPlaysPictures = true
    /// `mods shot`, in the command's own process with SVGs its trial already drew in time: each is drawn as the view is
    /// drawn, so the shot has it. The window draws them off the main thread (`PartSVGView`).
    @Entry var partDrawsSVGInPlace = false
}

/// Set by a Part's text field while it is typed in.
@MainActor
final class PartFieldFocus {
    var has = false
}

/// Pointer events for a node that carries `pointer: true` and a key: where the pointer is over that node and
/// nowhere else, as fractions of it. The host spaces them out (60 a second, §9.1).
struct PartPointer: ViewModifier {
    let node: PartNode
    @Environment(\.partHost) private var host
    @Environment(\.partSurfaceSize) private var surface
    @State private var pressed = false

    func body(content: Content) -> some View {
        if node.flag("pointer"), let key = node.key {
            content
                .contentShape(.rect)
                .overlay {
                    GeometryReader { proxy in
                        let size = proxy.size
                        // Where the node sits in the Part's area: a node larger than the area hears nothing
                        // from the part of it that is clipped away, so a Part never learns where the pointer is
                        // over the rest of the window.
                        let origin = proxy.frame(in: .named(PartSurface.space)).origin
                        // Clear, and above the node: the pointer is read here and the node under it still draws.
                        Rectangle().fill(.clear).contentShape(.rect)
                            .onContinuousHover(coordinateSpace: .local) { phase in
                                switch phase {
                                case .active(let point): if !pressed { send(key, .move, point, size, origin) }
                                case .ended:
                                    // A press whose release never came (the node was drawn anew mid-drag) ends here.
                                    pressed = false
                                    host?.send(.pointer(node: key, kind: .leave, x: 0, y: 0))
                                }
                            }
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    send(key, pressed ? .drag : .down, value.location, size, origin)
                                    pressed = true
                                }
                                .onEnded { value in
                                    pressed = false
                                    send(key, .up, value.location, size, origin)
                                })
                    }
                }
        } else {
            content
        }
    }

    private func send(_ key: String, _ kind: PartSignal.PointerKind, _ point: CGPoint, _ size: CGSize, _ origin: CGPoint) {
        guard size.width > 0, size.height > 0 else { return }
        // A release is always told, so a drag that left the area ends; anything else only from inside it.
        let inArea = CGRect(origin: .zero, size: surface).contains(CGPoint(x: origin.x + point.x, y: origin.y + point.y))
        guard inArea || kind == .up else { return }
        host?.send(.pointer(node: key, kind: kind, x: min(max(point.x / size.width, 0), 1), y: min(max(point.y / size.height, 0), 1)))
    }
}
