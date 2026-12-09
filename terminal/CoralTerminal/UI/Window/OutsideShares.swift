import AppKit
import CoralParts
import Foundation
import TerminalKit
import UserNotifications

/// P8.2 (Figma D16.5): an agent Coral didn't start asked to share (`coral-terminal mods share NAME`), through the
/// session host. One window shows the same share sheet as the app's own Share…, with who asks on top; Coral puts the
/// share together and checks it itself, from the person's own folder, never from what the agent says. When Coral isn't
/// in front the sheet waits in its window and a notification says who wants to share what: Coral never takes focus by
/// itself (decided 2026-11-19), so a ↵ typed elsewhere can't land on Share.
@MainActor
enum OutsideShares {
    /// The notification's key in `userInfo`: the ask's id, so a click brings up the window that holds it.
    nonisolated static let noticeKey = "coral-share"

    /// From the socket host's link (`AgentLink`). Answers at once when no window can show it.
    static func asked(_ request: ShareRequest, reply: @escaping (ShareReply) -> Void) {
        func refuse(_ outcome: ShareReply.Outcome, _ words: String) {
            reply(ShareReply(id: request.id, outcome: outcome, detail: words))
        }
        guard request.isWellFormed, let thing = ShareDraft.Thing(request.thing) else {
            return refuse(.cantShare, "\(request.thing.prefix(64)) isn't a name Coral shares: a mod's id, layouts/<name> or themes/<name>")
        }
        guard let controller = window() else { return refuse(.noWindow, "Open a Coral Terminal window, then ask again") }
        let ui = controller.ui
        guard ui.shareAsk == nil else { return refuse(.busy, "Coral is already showing a share") }
        // Anything of the person's that is open (a card, a sheet, their request box, pick, search): never closed or
        // covered under them, their words would go or their keys would land on Share.
        guard !controller.sheetIsUp, ui.partAsk == nil, !ui.pickMode, !ui.overlaysOpen else {
            return refuse(.busy, "The person has something open in Coral right now; ask again in a minute")
        }
        let name: String
        switch thing {
        case .mod(let id):
            guard ui.canShare(mod: id) else {
                return refuse(.cantShare, "\(id) isn't one of the person's own mods: Coral's own aren't shared")
            }
            // The mod's own name is anyone's words: plain, at most 40 characters, or its id.
            name = PartRequest.plainName(PartsManager.shared.manifest(of: id)?.name ?? id, id: id)
        case .layout(let file):
            // As the menus: a layout made here, never Coral's own or one from someone else (that is a remix, P8.6).
            guard let entry = ui.yoursLayout.entries.first(where: { $0.name == file }), ui.canShare(layout: entry) else {
                return refuse(.cantShare, "layouts/\(file) isn't a layout made here: Coral's own and other people's aren't shared")
            }
            name = file
        case .theme(let file):
            guard ui.canShare(theme: .one(file)) else {
                return refuse(.cantShare, "themes/\(file) isn't one of the person's theme files")
            }
            name = file
        }
        let key = controller.window.isKeyWindow && NSApp.isActive
        guard ui.openShare(thing, name: name, asker: request.asker ?? "A program", outside: (request.id, reply), inKeyWindow: key) else {
            return refuse(.noWindow, "This Coral Terminal can't share yet")
        }
        if !NSApp.isActive { notify(request, name: name) }
    }

    /// The asker left or waited too long: the sheet goes, unless the person's Share is already pushing.
    static func withdrawn(_ id: UUID) {
        for controller in WorkspaceWindowController.all {
            guard let ask = controller.ui.shareAsk, ask.outside?.id == id else { continue }
            ask.outside = nil
            controller.ui.closeShare(ask, refocus: false)
        }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [noticeID(id)])
    }

    /// The link to the host ended: every share asked from outside goes (unless its push already runs), since its
    /// answer can no longer reach the agent.
    static func linkLost() {
        for controller in WorkspaceWindowController.all {
            guard let ask = controller.ui.shareAsk, let outside = ask.outside else { continue }
            withdrawn(outside.id)
        }
    }

    /// Answered: its notification goes.
    static func answered(_ id: UUID) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [noticeID(id)])
    }

    /// A click on the notification: Coral comes forward with the window that shows the sheet.
    static func clicked(_ id: String) {
        guard let controller = WorkspaceWindowController.all.first(where: { $0.ui.shareAsk?.outside?.id.uuidString == id })
            ?? window() else { return }
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The window to ask in: the main one, else one on screen, else any.
    private static func window() -> WorkspaceWindowController? {
        let all = WorkspaceWindowController.all
        return all.first { $0.window.isMainWindow }
            ?? all.first { $0.window.isVisible && !$0.window.isMiniaturized }
            ?? all.first
    }

    private static func noticeID(_ id: UUID) -> String { "coral-share-\(id.uuidString)" }

    /// "Claude Code wants to share PR board", only when macOS already lets Coral post: never macOS's own question.
    private static func notify(_ request: ShareRequest, name: String) {
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "Coral Terminal"
            content.body = "\(request.asker.map { ShareWho.agent(of: $0) } ?? "An agent") wants to share \(name)"
            content.subtitle = "See what goes public first."
            content.userInfo = [noticeKey: request.id.uuidString]
            try? await center.add(UNNotificationRequest(identifier: noticeID(request.id), content: content, trigger: nil))
        }
    }
}

/// The agent part of the host's "Claude Code in Ghostty".
enum ShareWho {
    static func agent(of asker: String) -> String {
        asker.components(separatedBy: " in ").first ?? asker
    }
}
