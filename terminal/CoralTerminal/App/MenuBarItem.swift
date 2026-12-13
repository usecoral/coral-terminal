import AppKit

/// Coral's icon in the Mac's menu bar (Settings › General › Show in menu bar): the app icon's dotted prompt, and a
/// menu of the ways in that work with no window open, each with its icon as Raycast's has. Every row runs what the
/// app menu's own row runs, so the two never differ.
@MainActor
final class MenuBarItem: NSObject, NSMenuDelegate {
    static let shared = MenuBarItem()

    private var item: NSStatusItem?
    private var updatesRow: NSMenuItem?

    /// Shows or removes the icon. macOS keeps where the person dragged it (`autosaveName`).
    func set(shown: Bool) {
        if shown, item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.autosaveName = "app.usecoral.Terminal.menuBar"
            item.button?.image = Self.icon
            item.button?.setAccessibilityLabel("Coral Terminal")
            item.menu = makeMenu()
            self.item = item
        } else if !shown, let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Coral Terminal")
        menu.delegate = self
        func row(_ title: String, _ symbol: String?, _ action: Selector, _ key: String = "",
                 image: NSImage? = nil) -> NSMenuItem {
            let row = NSMenuItem(title: title, action: action, keyEquivalent: key)
            row.target = self
            row.image = image ?? symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            return row
        }
        let updates = row("Check for Updates…", "arrow.triangle.2.circlepath", #selector(checkForUpdates(_:)))
        updatesRow = updates
        [
            row("Open Coral Terminal", "macwindow", #selector(openWindow(_:))),
            .separator(),
            row("Send Feedback…", "bubble.left", #selector(sendFeedback(_:))),
            row("Coral Terminal Help", "book", #selector(openHelp(_:))),
            row("What's New", "sparkles", #selector(whatsNew(_:))),
            .separator(),
            row("Follow Us on X", nil, #selector(followOnX(_:)), image: AppDelegate.XLogo.menuImage),
            .separator(),
            row("About Coral Terminal", "info.circle", #selector(about(_:))),
            updates,
            row("Settings…", "gearshape", #selector(settings(_:)), ","),
            .separator(),
            row("Quit Coral Terminal", "power", #selector(quit(_:)), "q"),
        ].forEach(menu.addItem)
        return menu
    }

    /// Check for Updates only in a build that updates itself (T8.2), as in the app menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        updatesRow?.isHidden = !Updater.updates
    }

    // MARK: Rows

    @objc private func openWindow(_ sender: Any?) {
        _ = frontWindow()
    }

    /// The window's own Send Feedback sheet (Help › Send Feedback…), on the window in front or a new one.
    @objc private func sendFeedback(_ sender: Any?) {
        run(.appFeedback)
    }

    @objc private func whatsNew(_ sender: Any?) {
        run(.appWhatsNew)
    }

    @objc private func openHelp(_ sender: Any?) {
        if let url = URL(string: CoralAction.helpPage) { NSWorkspace.shared.open(url) }
    }

    @objc private func followOnX(_ sender: Any?) {
        if let url = URL(string: CoralAction.xPage) { NSWorkspace.shared.open(url) }
    }

    @objc private func about(_ sender: Any?) {
        SettingsWindowController.shared.show(page: .about)
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        Updater.shared.checkForUpdates(sender)
    }

    @objc private func settings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    /// The app's Quit, so Settings › When you quit and Ask before quitting apply as they do for ⌘Q.
    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(sender)
    }

    /// The workspace window in front, opening one when none is (Coral keeps running with every window closed).
    private func frontWindow() -> WorkspaceWindowController {
        let controller = WorkspaceWindowController.current ?? WorkspaceWindowController.open()
        if controller.window.isMiniaturized { controller.window.deminiaturize(nil) }
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return controller
    }

    private func run(_ name: CoralAction.Name) {
        let controller = frontWindow()
        do { try controller.actions.run(name.rawValue) } catch {
            assertionFailure("\(name.rawValue) names no action: \(error)")
        }
    }

    // MARK: Icon

    /// The app icon's glyph (AppIcon.icon: five prompt dots, the cursor, and the dimmed cursor at 45%), from its
    /// 1024 pt artboard, as a template so the menu bar tints it for light and dark.
    static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            // The glyph spans x 256...784 and y 268...756 of the artboard; centered, 16 pt wide.
            let scale = 16 / CGFloat(528), r = 44 * scale * 1.4
            let offsetX = (rect.width - 528 * scale) / 2 - 256 * scale
            let offsetY = (rect.height - 488 * scale) / 2 - 268 * scale
            func dot(_ x: CGFloat, _ y: CGFloat, _ alpha: CGFloat = 1) {
                NSColor.black.withAlphaComponent(alpha).setFill()
                let c = NSPoint(x: offsetX + x * scale, y: offsetY + y * scale)
                NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)).fill()
            }
            [(300, 312), (405, 412), (510, 512), (405, 612), (300, 712), (620, 712)].forEach { dot($0.0, $0.1) }
            dot(740, 712, 0.45)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Coral Terminal"
        return image
    }()
}
