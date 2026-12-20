import AppKit
import CoralUsage

/// Snooze's choices (AS9, Figma SZ1), for the tab menu's submenu and ⌘K's second step: each preset with the time it
/// wakes, "Until usage resets" only while the tab's agent is out.
@MainActor
enum SnoozeMenu {
    /// The tools' plans, as the Usage button reads them. Tests set it, with `generation`.
    static var tools: @MainActor () -> [ToolUsage] = { TerminalUsage.app.consented ? TerminalUsage.app.tools : [] }
    /// Moves on with every new read (`TerminalUsage.toolsGeneration`); read here, so a row asking redraws on one.
    static var generation: @MainActor () -> Int = { TerminalUsage.app.toolsGeneration }
    /// Each tool's reset at 0% (nil: room left), by tool and model, for the read `resetsGeneration`: every row asks,
    /// the work is done once per tool and read.
    private static var resets: [String: Date?] = [:]
    private static var resetsGeneration: Int?

    /// When the limit that stops `tab`'s agent resets: its tool's tightest limit at 0% left, with a reset time. Only
    /// Claude Code and Codex, whose limits Coral reads; nil for the rest and while there is room.
    static func usageReset(for tab: TabItem, now: Date = Date()) -> Date? {
        guard [.claudeCode, .codex].contains(tab.kind), let kind = UsagePick.kind(tab.kind) else { return nil }
        let read = generation()
        if read != resetsGeneration {
            resets = [:]
            resetsGeneration = read
        }
        // A model-scoped week counts only for a tab on that model, so the model is part of the key.
        let key = tab.kind.rawValue + "\u{0}" + (tab.model ?? "")
        let reset: Date?
        if let cached = resets[key] {
            reset = cached
        } else {
            let limit = tools().first { $0.kind == kind }.flatMap { UsagePick.tightest($0, model: tab.model) }
            reset = limit.flatMap { $0.percentLeft <= 0 ? $0.resetsAt : nil }
            resets[key] = .some(reset)
        }
        guard let reset, reset > now else { return nil }
        return reset
    }

    /// The rows for `tab` now.
    static func choices(for tab: TabItem, now: Date) -> [(preset: SnoozePreset, date: Date?)] {
        SnoozePreset.offered(now: now, usageReset: usageReset(for: tab, now: now))
    }

    /// The time a row shows on its right: "4:12 PM", "Mon 9:00 AM"; none for Until I wake it and Custom.
    static func shownTime(_ date: Date?, now: Date) -> String? {
        guard let date, date != .distantFuture else { return nil }
        return SnoozeText.when(date, now: now)
    }

    /// The tab menu's Snooze submenu.
    static func submenu(for tab: TabItem, actions: CoralActions) -> NSMenu {
        let menu = NSMenu(title: "Snooze")
        let now = actions.workspace.clock()
        for (preset, date) in choices(for: tab, now: now) {
            let action: CoralAction = preset == .custom ? .tabSnoozeCustom(tab.id) : .tabSnooze(tab.id, until: date)
            let item = CoralActionMenuItem(title: preset.title, action: action, actions: actions)
            if let time = shownTime(date, now: now) { item.attributedTitle = titled(preset.title, time: time) }
            if preset == .custom { menu.addItem(.separator()) }
            menu.addItem(item)
        }
        return menu
    }

    /// "Tomorrow" with "Sat 9:00 AM" set against the menu's right edge, in the secondary color.
    private static func titled(_ title: String, time: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 210)]
        let font = NSFont.menuFont(ofSize: 0)
        let text = NSMutableAttributedString(string: title, attributes: [.font: font, .paragraphStyle: style])
        text.append(NSAttributedString(string: "\t" + time, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular),
            .foregroundColor: Theme.textSecondaryNS, .paragraphStyle: style,
        ]))
        return text
    }
}
