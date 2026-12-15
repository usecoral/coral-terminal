import AppKit
import CoralParts
import Foundation

// The ways a person asks for a change to their own Coral (plan P3.3, docs/36 §13.2, Figma W1 to W7): point at
// something (pick mode) or ask for something new (⌘K), say what should change, and Coral types the one message
// (`PartRequest`) into the agent they pick. These are the pieces the window, the box and the tests share.

/// Something in the window a person can point at to change it: a view beside a tab, one in a slot of the window's
/// own (a sidebar section, a chip, a strip, a floating panel, a whole tab; P4.1), or one that is a block of the
/// window's tree (P4.2 L3), told from the view's other blocks by its key.
enum PickTarget: Hashable, Sendable {
    case part(id: String, tab: String)
    case placed(id: String)
    case block(id: String, key: String)

    /// The view's folder name.
    var id: String {
        switch self {
        case .part(let id, _), .placed(let id), .block(let id, _): id
        }
    }
}

/// The open request box.
struct PartAsk: Equatable {
    /// Which box this is: a send that comes back finds its own box, not one opened since.
    let id = UUID()
    var target: PartRequest.Target
    /// What it sits beside; nil = centered where ⌘K opens.
    var anchor: PickTarget?
    var words: String = ""
    /// The tab whose agent gets it; nil = none picked yet.
    var toTab: String?
    /// The person picked the recipient in the menu: it no longer follows the open tab.
    var chose = false
    var sending = false
}

/// How text reaches an agent kind.
enum PartAskRoute: Equatable, Sendable { case type, paste }

/// How a send went. `unconfirmed`: written to the agent's session but no answer came, so it may have gone in;
/// sending it again could type it twice.
enum PartAskSent: Equatable, Sendable { case sent, pasted, unconfirmed, failed }

@MainActor
enum PartAsks {
    /// Agent tabs of the open project, in sidebar order: who can get a request.
    static func recipients(in model: any WorkspaceReading) -> [TabItem] {
        model.sidebarOrder(model.selectedProjectID).filter(\.isAgent)
    }

    /// The open tab when it is an agent, else nil (the person picks).
    static func defaultRecipient(in model: any WorkspaceReading) -> String? {
        guard let tab = model.selectedTab, tab.isAgent else { return nil }
        return recipients(in: model).contains { $0.id == tab.id } ? tab.id : nil
    }

    /// Claude Code, Codex, agy and pi are typed into (Coral can check they are ready and in front); every other agent
    /// gets a paste with no Return, so the person sends it there.
    nonisolated static func route(for kind: AgentKind) -> PartAskRoute {
        switch kind {
        case .claudeCode, .codex, .antigravity, .pi: .type
        case .copilot, .openCode, .shell: .paste
        }
    }

    /// `<Parts folder>/AGENTS.md`: the guide the message tells the agent to read first.
    static func guidePath(_ folder: ConfigFolder) -> String {
        (PartFiles.guideHost(for: folder).folder as NSString).appendingPathComponent(PartGuide.guideFile)
    }

    /// `<config folder>/mods/<id>`, or `parts/<id>` where a mod from before M1 still is: what Show files reveals.
    static func filesPath(_ id: String, in folder: ConfigFolder) -> String {
        let mods = PartFiles.modURL(id, in: folder)?.deletingLastPathComponent().lastPathComponent ?? PartFiles.modsName
        return ((PartFiles.guideHost(for: folder).folder as NSString).appendingPathComponent(mods) as NSString).appendingPathComponent(id)
    }

    /// What Fix asks about, from what the pane shows: the newest edit refused, a stop, or nothing ever loaded.
    static func trouble(_ problem: PartShown.Problem, hasTree: Bool) -> PartRequest.Trouble {
        guard hasTree else { return .neverLoaded }
        switch problem {
        case .edit: return .edit
        case .stopped: return .stopped
        }
    }
}

/// Where the request box goes (Figma W2c, W4). Pure, so the tests pin it.
enum PartAskPlacement {
    /// Which side of its anchor the box took.
    enum Side: Equatable, Sendable {
        /// Before the anchor (left of it in a left-to-right window).
        case leading
        case trailing
        /// Neither side has room: over the anchor, centered on it.
        case over
        /// Nothing pointed at (⌘K): centered on the window.
        case centered
    }

    struct Place: Equatable, Sendable {
        var origin: CGPoint
        var width: CGFloat
        var side: Side
    }

    static let width: CGFloat = 380
    /// The box from ⌘K, with nothing beside it.
    static let wideWidth: CGFloat = 560
    static let gap: CGFloat = 12
    /// How far inside the window it stays.
    static let inset: CGFloat = 12

    /// Beside an anchor: on its leading side with a 12 pt gap, its top 30% down the anchor; the trailing side when the
    /// leading one has less than 392 pt; over the anchor when neither has. Kept 12 pt inside the window. With no
    /// anchor: 560 wide (less on a narrow window), centered, its top at `top`.
    /// - Parameter height: the box's height as last laid out, for keeping its bottom inside the window.
    static func place(anchor: CGRect?, window: CGSize, height: CGFloat, top: CGFloat) -> Place {
        guard let anchor else {
            let width = max(min(wideWidth, window.width - inset * 2), 0)
            return Place(origin: CGPoint(x: (window.width - width) / 2, y: top), width: width, side: .centered)
        }
        let width = max(min(width, window.width - inset * 2), 0)
        let side: Side
        let x: CGFloat
        if anchor.minX >= width + gap {
            side = .leading
            x = anchor.minX - gap - width
        } else if window.width - anchor.maxX >= width + gap {
            side = .trailing
            x = anchor.maxX + gap
        } else {
            side = .over
            x = anchor.midX - width / 2
        }
        let y = anchor.minY + anchor.height * 0.3
        let clampedX = min(max(x, inset), max(window.width - width - inset, inset))
        let clampedY = min(max(y, inset), max(window.height - height - inset, inset))
        return Place(origin: CGPoint(x: clampedX, y: clampedY), width: width, side: side)
    }
}

/// The order a person meets the targets in, by keys and by VoiceOver: top to bottom, then leading to trailing.
enum PickOrder {
    static func order(_ frames: [PickTarget: CGRect]) -> [PickTarget] {
        frames.sorted { a, b in
            let ay = a.value.minY.rounded(), by = b.value.minY.rounded()
            if ay != by { return ay < by }
            let ax = a.value.minX.rounded(), bx = b.value.minX.rounded()
            if ax != bx { return ax < bx }
            return String(describing: a.key) < String(describing: b.key)
        }.map(\.key)
    }
}

/// What a key does while pick mode is on. Pure, so the window's order is tested.
enum PickKeys {
    enum Action: Equatable, Sendable {
        /// Esc: the mode ends.
        case leave
        /// ← ↑ ⇧⇥ (-1), → ↓ ⇥ (+1): the next target, round.
        case move(Int)
        /// ↵: the box opens on the focused target.
        case pick
        /// Any other key without ⌘: taken and dropped, so nothing reaches the terminal behind.
        case swallow
        /// A ⌘ shortcut: it goes on as usual (⌘K ends the mode as it opens).
        case passOn
    }

    static func action(keyCode: UInt16, mods: NSEvent.ModifierFlags) -> Action {
        let mods = mods.intersection([.command, .control, .option, .shift])
        if mods.contains(.command) { return .passOn }
        switch keyCode {
        case 53: return .leave
        case 123, 126: return .move(-1)
        case 124, 125: return .move(1)
        case 48: return .move(mods.contains(.shift) ? -1 : 1)
        case 36, 76: return .pick
        default: return .swallow
        }
    }
}
