import CoralKit
import Foundation

/// Who draws the window's top (P8.11, herdr's root words `"titlebar"` and `"traffic_lights"`, read as herdr reads them
/// in `src/window/titlebar.rs`). A layout that says neither is drawn Coral's own way: the window buttons on the bar's
/// row, 16 points in, and Coral's bar leaving them their corner.
///
/// - `"titlebar": "none"`: the layout draws its own top (a mod's bar in a `window_drag` block, as herdr's gallery
///   does). The window buttons sit over it where `"traffic_lights": [x, y]` says, the close button's top-left corner in
///   points from the window's (herdr's `[12, 7]` when left out). What the author put under them stays there: the author
///   left them room. Coral's own pieces still never go under them.
/// - `"titlebar": "system"`: herdr's own default, an empty strip 28 points tall across the top that holds the buttons
///   and moves the window; the layout is drawn under it.
struct LayoutTitlebar: Equatable, Sendable {
    enum Kind: String, Sendable, CaseIterable {
        /// `"none"`: the layout draws its own top (herdr's `Titlebar::Layout`). Not called `none`, which an optional
        /// would read as nothing said.
        case layout = "none"
        case system
    }

    var kind: Kind
    /// Where the close button's top-left corner sits (`layout` only). Nil: herdr's own spot.
    var lights: CGPoint?

    /// herdr's spot for the close button when a layout says none (`MAC_LIGHTS`), and in the system strip.
    static let herdrLights = CGPoint(x: 12, y: 7)
    /// The strip a system title bar takes (herdr's `MAC_STRIP`).
    static let systemStrip: CGFloat = 28
    /// The room the three buttons take from the close button's left edge, with the air after them (herdr's
    /// `TRAFFIC_LIGHT_WIDTH`), and down from its top edge.
    static let lightsRoom = CGSize(width: 64, height: 20)
    /// How far in a file may put them: a corner, not anywhere in the window.
    static let lightsRange = (x: 0.0...200.0, y: 0.0...100.0)

    /// Where the close button's top-left corner sits.
    var closeOrigin: CGPoint {
        kind == .layout ? lights ?? Self.herdrLights : Self.herdrLights
    }

    /// The room the window buttons take in the window's top-left corner: from the corner to past the zoom button.
    var buttonsRoom: CGRect {
        let at = closeOrigin
        return CGRect(x: 0, y: 0, width: at.x + Self.lightsRoom.width, height: at.y + Self.lightsRoom.height)
    }

    /// What the layout is drawn in: the whole window, or under the system strip.
    func tree(in window: CGRect) -> CGRect {
        guard kind == .system else { return window }
        let strip = min(Self.systemStrip, window.height)
        return CGRect(x: window.minX, y: window.minY + strip, width: window.width, height: window.height - strip)
    }

    /// The system strip across the top of a window of `width`; nil when the layout draws its own top.
    func strip(width: CGFloat) -> CGRect? {
        kind == .system ? CGRect(x: 0, y: 0, width: width, height: Self.systemStrip) : nil
    }

    // MARK: Reading and writing

    /// The root's two words, as a file says them. `traffic_lights` goes with `"titlebar": "none"`: it moves the
    /// buttons over a top the layout draws itself.
    init?(titlebar: JSONValue?, lights: JSONValue?) throws(LayoutPaintProblem) {
        guard let titlebar else {
            if lights != nil { throw LayoutPaintProblem(words: "traffic_lights goes with \"titlebar\": \"none\"") }
            return nil
        }
        guard case .string(let word) = titlebar, let kind = Kind(rawValue: word) else {
            throw LayoutPaintProblem(words: "titlebar is \"none\" (the layout draws its own) or \"system\"")
        }
        self.kind = kind
        guard let lights else { return }
        guard kind == .layout else { throw LayoutPaintProblem(words: "traffic_lights goes with \"titlebar\": \"none\"") }
        guard case .array(let pair) = lights, pair.count == 2, case .number(let x) = pair[0], case .number(let y) = pair[1],
              x.isFinite, y.isFinite, Self.lightsRange.x.contains(x), Self.lightsRange.y.contains(y) else {
            throw LayoutPaintProblem(words: "traffic_lights is [x, y]: where the close button's top-left corner sits, "
                + "0 to \(Int(Self.lightsRange.x.upperBound)) points in and 0 to \(Int(Self.lightsRange.y.upperBound)) down")
        }
        self.lights = CGPoint(x: x, y: y)
    }

    init(kind: Kind, lights: CGPoint? = nil) {
        self.kind = kind
        self.lights = lights
    }

    /// The words a file says it with.
    var fields: [(key: String, value: JSONValue)] {
        var said: [(key: String, value: JSONValue)] = [("titlebar", .string(kind.rawValue))]
        if let lights { said.append(("traffic_lights", .array([.number(Double(lights.x)), .number(Double(lights.y))]))) }
        return said
    }
}

/// A press held back in a place that moves the window (P8.11): what the window showed at the press, so a release lands
/// only on that.
struct LayoutDragHold {
    /// What of Coral's lies over the layout.
    struct Cover: Equatable {
        var fullScreen = false, sheet = false, modAsk = false
        /// Peek, the list of layouts, a menu, search, every tab's code (`WorkspaceUI.overlaysOpen`).
        var overlay = false
        /// Picking a block to change, or the box to ask about one.
        var picking = false
        /// The toast on screen: one that came up may sit where the press went.
        var toast: AnyHashable?
        /// An agent's ask in the open tab: beside the drag places, so it doesn't take a press from them, but one that
        /// came or went while a press was held drops it.
        var agentAsk = false

        var leavesTheLayout: Bool { !fullScreen && !sheet && !overlay && !picking && !modAsk }
    }

    /// How far the pointer moves before a press moves the window (herdr's `DRAG_START`).
    static let start: CGFloat = 4

    let at: CGPoint
    let frames: LayoutFrames
    let cover: Cover

    func moves(to point: CGPoint) -> Bool { hypot(point.x - at.x, point.y - at.y) >= Self.start }

    /// Whether the press and its release go on to the block: nothing came up, went or moved since.
    func lands(frames now: LayoutFrames?, cover nowCover: Cover) -> Bool {
        nowCover.leavesTheLayout && nowCover == cover && now == frames
    }
}
