import AppKit
import Carbon
import GhosttyKit

/// Owns this process's Secure Input. `EnableSecureEventInput` is a per-process counter, and a count left above zero
/// keeps every other app from seeing keys (password managers, text expanders, global shortcuts) until this app quits.
/// So nothing else calls it: surfaces ask here, and this enables once while any of them wants it and disables exactly
/// as many times as it enabled.
@MainActor
final class SecureInput {
    static let shared = SecureInput(enable: { _ = EnableSecureEventInput() }, disable: { _ = DisableSecureEventInput() })

    private let enable: () -> Void
    private let disable: () -> Void
    private var wanting: Set<ObjectIdentifier> = []
    private var quitObserver: NSObjectProtocol?
    /// True while this app holds one count of Secure Input.
    private(set) var isEnabled = false

    /// Tests pass a counting pair; the app never calls the system functions anywhere else.
    init(enable: @escaping () -> Void, disable: @escaping () -> Void, releaseAtQuit: Bool = true) {
        self.enable = enable
        self.disable = disable
        guard releaseAtQuit else { return }
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAll() }
        }
    }

    /// Records whether `owner` wants Secure Input on, and turns it on or off when the answer for the app changes.
    func set(_ wanted: Bool, for owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        if wanted { wanting.insert(id) } else { wanting.remove(id) }
        apply()
    }

    /// Quit, or anything else that must leave no count behind.
    func releaseAll() {
        wanting.removeAll()
        apply()
    }

    private func apply() {
        let want = !wanting.isEmpty
        guard want != isEnabled else { return }
        isEnabled = want
        if want { enable() } else { disable() }
    }
}

/// When a surface turns Secure Input on. Typing must be going to it (focused, in the key window), and its session's
/// terminal must be at a password prompt, unless Ghostty's secure-input action overrode that for the surface.
enum SecureInputPolicy {
    static func wanted(focused: Bool, windowIsKey: Bool, password: Bool, override: Bool?) -> Bool {
        focused && windowIsKey && (override ?? password)
    }

    /// The override after `GHOSTTY_ACTION_SECURE_INPUT`, given what is in effect now.
    static func override(after action: ghostty_action_secure_input_e, inEffect: Bool) -> Bool? {
        switch action {
        case GHOSTTY_SECURE_INPUT_ON: true
        case GHOSTTY_SECURE_INPUT_OFF: false
        case GHOSTTY_SECURE_INPUT_TOGGLE: !inEffect
        default: nil
        }
    }
}

/// The small lock in a surface's top-right corner while Secure Input is on for it. A sublayer: Ghostty makes the
/// surface a layer-hosting view, which takes no subviews.
@MainActor
final class SecureInputBadge {
    static let size: CGFloat = 22
    static let margin: CGFloat = 8
    static let fade: CFTimeInterval = 0.2

    let layer = CALayer()
    private let symbol = CAShapeLayer()
    private(set) var isShown = false

    init() {
        layer.opacity = 0
        layer.cornerRadius = 6
        layer.backgroundColor = Theme.secureBadgeNS.cgColor
        // Pinned to the top-right corner as the surface resizes (a layer-hosting view's layer isn't flipped).
        layer.autoresizingMask = [.layerMinXMargin, .layerMinYMargin]
        layer.zPosition = 10
        // The app's lock icon (Hugeicons), stroked white on the 12 pt square.
        let path = CGMutablePath()
        let scale = CGAffineTransform(scaleX: 12 / 24, y: 12 / 24)
        for shape in HugeIcon.lock.shapes { path.addPath(SVGPath.parse(shape.d), transform: scale) }
        symbol.path = path
        symbol.fillColor = nil
        symbol.strokeColor = Theme.onSecureBadgeNS.cgColor
        symbol.lineWidth = 1.5
        symbol.lineCap = .round
        symbol.lineJoin = .round
        // SVG's y runs down; a layer-hosting view's layer isn't flipped.
        symbol.isGeometryFlipped = true
        symbol.frame = CGRect(x: (Self.size - 12) / 2, y: (Self.size - 12) / 2, width: 12, height: 12)
        layer.addSublayer(symbol)
    }

    /// Puts the badge in `bounds`' top-right corner.
    func place(in bounds: CGRect, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = CGRect(x: bounds.maxX - Self.size - Self.margin, y: bounds.maxY - Self.size - Self.margin,
                             width: Self.size, height: Self.size)
        layer.contentsScale = scale
        symbol.contentsScale = scale
        CATransaction.commit()
    }

    /// Fades in or out over 0.2 s, from wherever a fade in progress has got to.
    func show(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        let from = layer.presentation()?.opacity ?? layer.opacity
        let to: Float = shown ? 1 : 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = Self.fade
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.opacity = to
        layer.add(fade, forKey: "opacity")
    }
}
