import AppKit

/// What this quit does to running agents and shells (S.1): by default they go on in the PTY host and the next launch
/// reattaches them, as after a crash (T4.1); Settings › General › When you quit can end them instead. ⌥⌘Q quits the
/// other way, once.
@MainActor
enum QuitPlan {
    /// Set by ⌥⌘Q for the quit it starts; cleared when that quit is cancelled.
    static var flipped = false
    /// Set by an update's quit (T8.2): always keeps them, whatever the setting says.
    static var forUpdate = false

    /// Whether quitting now ends every agent and shell.
    static var endsSessions: Bool {
        if forUpdate { return false }
        let ends = TerminalSettings.shared.whenYouQuit == .endThem
        return flipped ? !ends : ends
    }

    /// The ⌥⌘Q item's title: the other way from the setting.
    static var flippedTitle: String {
        TerminalSettings.shared.whenYouQuit == .endThem ? "Quit and Keep Agents" : "Quit and End Agents"
    }
}
