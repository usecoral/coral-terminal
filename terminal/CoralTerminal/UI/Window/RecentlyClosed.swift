import AppKit
import os
import SwiftUI

/// Recently closed (T4.3, Figma `1428:12805`, option A): the closed tabs the menus list, newest first, read from the
/// database's `closed_tab` (kept 30 days, across restarts). New agent ⌄ › Recently closed shows the open project's;
/// History › Recently Closed every project's. A window on the sample has none, so nothing is listed.
@MainActor
@Observable
final class RecentlyClosed {
    /// One menu row: the agent's icon, the title, "Claude 1 · closed 2m ago".
    struct Item: Identifiable, Equatable {
        let id: String
        let projectID: String
        let title: String
        /// `.shell` for a Terminal tab, and for an agent row of a kind this build doesn't know.
        let kind: AgentKind
        /// "Claude 1", or "Terminal".
        let name: String
        let closed: Date
    }

    /// ⇧⌘T, fixed (`ShortcutMap.reserved`), as in a browser.
    nonisolated static let key = "⇧⌘T"
    /// How many rows a menu lists.
    nonisolated static let shown = 10

    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "recently-closed")

    /// Each project's newest closed tabs (`shown` of each), all newest first.
    private(set) var items: [Item] = []
    /// When `items` was read: the rows' "closed 2m ago" counts from it.
    private(set) var readAt = Date()
    /// The saved workspace's closed tabs; nil (a sample window) lists nothing.
    @ObservationIgnored var source: (any ClosedTabs)?

    /// Reads the list again: after a save that closed tabs, after a reopen, and as the pointer comes to ⌄ (so its
    /// "closed 2m ago" is current). One query, `shown` rows per project at most.
    func refresh() {
        readAt = Date()
        guard let source else {
            if !items.isEmpty { items = [] }
            return
        }
        do {
            let read = try source.recentlyClosed(perProject: Self.shown).map(Self.item)
            if read != items { items = read }
        } catch {
            Self.log.error("Couldn't read Recently closed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Takes the closed tab `id` out of the list to open it again; nil when it is gone or there is no list.
    func take(_ id: String) -> ClosedTabRecord? {
        defer { refresh() }
        do {
            return try source?.reopen(closedID: id)
        } catch {
            Self.log.error("Couldn't reopen a closed tab: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The project's rows, newest first; nil is every project's.
    func items(in project: String?) -> [Item] {
        Array(items.lazy.filter { project == nil || $0.projectID == project }.prefix(Self.shown))
    }

    /// What ⇧⌘T reopens: the open project's newest closed tab; in All (or with no project), the newest anywhere.
    func next(in model: any WorkspaceReading) -> Item? {
        items(in: model.allShown ? nil : model.selectedProjectID).first
    }

    nonisolated static func item(_ record: ClosedTabRecord) -> Item {
        let agent = record.agent
        return Item(id: record.id, projectID: record.projectID, title: record.title, kind: agent ?? .shell,
                    name: agent.map { record.agentName ?? $0.displayName } ?? AgentKind.shell.displayName,
                    closed: record.closed)
    }

    // MARK: Words

    /// "Claude 1 · closed 2m ago".
    nonisolated static func line(_ item: Item, now: Date, calendar: Calendar = .current) -> String {
        "\(item.name) · closed \(ago(item.closed, now: now, calendar: calendar))"
    }

    /// VoiceOver: "Search p95 under 200 ms, Claude 1, closed 2 minutes ago".
    nonisolated static func spoken(_ item: Item, now: Date, calendar: Calendar = .current) -> String {
        "\(item.title), \(item.name), closed \(ago(item.closed, now: now, calendar: calendar, spoken: true))"
    }

    /// "just now", "2m ago", "3h ago" (today), "yesterday", "Monday" within the week, else "12 Nov". Spoken: "2 minutes
    /// ago", "3 hours ago".
    nonisolated static func ago(_ date: Date, now: Date, calendar: Calendar = .current, spoken: Bool = false) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 {
            return spoken ? (minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago") : "\(minutes)m ago"
        }
        if calendar.isDate(date, inSameDayAs: now) {
            let hours = minutes / 60
            return spoken ? (hours == 1 ? "1 hour ago" : "\(hours) hours ago") : "\(hours)h ago"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        if seconds < 6 * 86_400 { return date.formatted(style.weekday(.wide)) }
        return date.formatted(style.day().month(.abbreviated))
    }

    // MARK: Icons

    private struct IconKey: Hashable {
        let kind: AgentKind
        let dark: Bool
    }

    private static var icons: [IconKey: NSImage] = [:]

    /// The agent's icon at menu size (16 pt), drawn once per kind and appearance: menus take pictures, not views, and
    /// the Terminal and Codex marks are drawn in the text color.
    static func icon(_ kind: AgentKind) -> NSImage? {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let key = IconKey(kind: kind, dark: dark)
        if let icon = icons[key] { return icon }
        var image: NSImage?
        appearance.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: AgentIcon(kind: kind, size: 16)
                .environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 2
            image = renderer.nsImage
        }
        if let image { icons[key] = image }
        return image
    }
}

/// History (Chrome's menu): Back and Forward, then Recently Closed, every project's closed tabs, and Recently Visited,
/// the tabs Back goes through, filled each time it opens between Forward and Search Every Session. Each row runs
/// `tab.reopen` or `tab.focus` with its id through the window's dispatcher, like every other menu bar command.
@MainActor
final class HistoryMenu: NSObject, NSMenuDelegate {
    static let shared = HistoryMenu()

    /// How many tabs Recently Visited lists.
    nonisolated static let visitedShown = 10
    /// Marks the rows filled on opening, which the next opening replaces.
    private static let filled = 1

    /// The window in front, nil with none (Settings too).
    var window: () -> WorkspaceWindowController? = { WorkspaceStore.openWindowController }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.tag == Self.filled { menu.removeItem(item) }
        guard let window = window(),
              let forward = menu.items.firstIndex(where: { ($0.representedObject as? String) == CoralAction.Name.tabForward.rawValue })
        else { return }
        var rows: [NSMenuItem] = []
        let list = window.ui.recentlyClosed
        list.refresh()
        let closed = list.items(in: nil)
        if !closed.isEmpty {
            let now = Date()
            rows += [.separator(), .sectionHeader(title: "Recently Closed")]
            rows += closed.map { item in
                row(item.title, detail: RecentlyClosed.line(item, now: now), kind: item.kind, action: [CoralAction.Name.tabReopen.rawValue, item.id])
            }
        }
        let model = window.model
        let visited = model.recentlyVisited(limit: Self.visitedShown)
        if !visited.isEmpty {
            let names = Dictionary(model.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            rows += [.separator(), .sectionHeader(title: "Recently Visited")]
            rows += visited.map { tab in
                let project = model.isHome(tab.projectID) ? Project.homeName : names[tab.projectID] ?? ""
                return row(tab.title, detail: [tab.agentName, project].filter { !$0.isEmpty }.joined(separator: " · "), kind: tab.kind,
                           action: [CoralAction.Name.tabFocus.rawValue, tab.id])
            }
        }
        for (offset, item) in rows.enumerated() {
            item.tag = Self.filled
            menu.insertItem(item, at: forward + 1 + offset)
        }
    }

    /// A tab's row: its agent's icon, its title, and what it is below (macOS 14.4) or after it.
    private func row(_ title: String, detail: String, kind: AgentKind, action: [String]) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: #selector(WorkspaceWindowController.performCoralAction(_:)), keyEquivalent: "")
        row.representedObject = action
        if #available(macOS 14.4, *) {
            row.subtitle = detail
        } else {
            row.title = "\(title) · \(detail)"
        }
        row.image = RecentlyClosed.icon(kind)
        return row
    }
}
