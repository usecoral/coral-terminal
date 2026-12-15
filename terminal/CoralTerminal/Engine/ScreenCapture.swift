import AppKit
@preconcurrency import ScreenCaptureKit
import os

/// Screenshot anywhere (T5.21 phase 4, Figma LP8): what Coral reads of the screen, and only after the person's own
/// key. Screen Recording is macOS's to grant (`allowed`, `request`); Coral's consent card comes first
/// (`ScreenshotConsent`). Each display is taken once when the key is pressed, so the area the person drags is cut
/// from exactly what they saw; a whole window is taken on its own, as ⇧⌘4 then space does.
@MainActor
enum ScreenCapture {
    static let log = Logger(subsystem: "app.usecoral.Terminal", category: "screenshot")

    /// Whether macOS lets Coral read the screen now. Never asks.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Asks macOS for Screen Recording. Its own prompt shows once per install; after that it only says no, and the
    /// switch is in System Settings. True when it is allowed now.
    @discardableResult
    static func request() -> Bool { CGRequestScreenCaptureAccess() }

    /// System Settings › Privacy & Security › Screen & System Audio Recording.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// One display as it was when the key was pressed: its frame in AppKit's global points and its picture at
    /// the display's own pixels.
    struct Frozen {
        let screen: NSScreen
        let image: CGImage

        /// Pixels per point of the picture.
        var scale: CGFloat { CGFloat(image.width) / max(screen.frame.width, 1) }

        /// `rect` (global points, inside this screen) cut from the picture. Nil for an empty cut.
        func crop(_ rect: CGRect) -> CGImage? {
            guard let pixels = ScreenCapture.pixels(of: rect, in: screen.frame, scale: scale) else { return nil }
            return image.cropping(to: pixels)
        }
    }

    /// Where `rect` (global points) lies in a picture of the screen at `frame`, in its pixels, rows from the top.
    /// Nil when less than a point of it is on that screen.
    nonisolated static func pixels(of rect: CGRect, in frame: CGRect, scale: CGFloat) -> CGRect? {
        let local = rect.intersection(frame).offsetBy(dx: -frame.minX, dy: -frame.minY)
        guard !local.isNull, local.width >= 1, local.height >= 1 else { return nil }
        // The picture's rows run from the top; AppKit's points from the bottom.
        return CGRect(x: local.minX * scale, y: (frame.height - local.maxY) * scale,
                      width: local.width * scale, height: local.height * scale).integral
    }

    /// A window on screen when the key was pressed, front first: for space's whole-window pick.
    struct Spot: Equatable {
        let id: CGWindowID
        /// Global AppKit points.
        let frame: CGRect
        let app: String
    }

    /// Every display's picture now, without the pointer. Throws when macOS refuses (no Screen Recording).
    static func freeze() async throws -> [Frozen] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var frozen: [Frozen] = []
        for display in content.displays {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == display.displayID }) else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.width = Int(CGFloat(display.width) * scale)
            config.height = Int(CGFloat(display.height) * scale)
            config.showsCursor = false
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            frozen.append(Frozen(screen: screen, image: image))
        }
        return frozen
    }

    /// The windows on screen, front first: normal app windows only (no menu bar, Dock or overlays), none of
    /// `except`'s, at least 40 points each way.
    static func spots(except: Set<CGWindowID> = []) -> [Spot] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? Int, !except.contains(CGWindowID(number)),
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  w >= 40, h >= 40 else { return nil }
            let app = info[kCGWindowOwnerName as String] as? String ?? ""
            // CoreGraphics counts from the top of the main display; AppKit from its bottom.
            return Spot(id: CGWindowID(number), frame: CGRect(x: x, y: top - y - h, width: w, height: h), app: app)
        }
    }

    /// One window alone, at its own pixels, as ⇧⌘4 then space takes it. Nil when it is gone.
    static func window(_ id: CGWindowID) async throws -> CGImage? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

extension NSScreen {
    /// CoreGraphics' number for this display.
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
