import AppKit
import os

/// Safe start (docs/36 §10.4, Figma G3): ⌥ held while Coral opens starts it with only Coral's own. No view runs and
/// the person's layout isn't read, for this launch only. Nothing on disk changes: opened again without the key, all
/// of it is back.
enum SafeStart {
    private static let on = OSAllocatedUnfairLock(initialState: false)

    /// Whether this launch is one. False until `begin` says otherwise, so only the app's own launch can be: never a
    /// command-line helper that happens to run while a key is down.
    nonisolated static var isOn: Bool { on.withLock { $0 } }

    /// Called once, first thing as the app launches, while the key is still down. Debug: `-SafeStart 1` stands in for
    /// the key, for renders. Never under the tests, which run inside the app whatever is held.
    @MainActor static func begin() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        var safe = held(NSEvent.modifierFlags)
        #if DEBUG
        if LaunchArgument.integer("SafeStart") == 1 { safe = true }
        #endif
        on.withLock { [safe] in $0 = safe }
    }

    /// ⌥ by itself. With ⌘, ⌃ or ⇧ beside it, it is some other shortcut's press that happened to open Coral.
    nonisolated static func held(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .control, .option, .shift]) == .option
    }

    /// What the first window says, once, so a start with nothing of the person's is never a puzzle.
    static let words = "Safe start: your mods and layout are off this time"

    /// True the first time it is asked in a safe start of a build that has views to turn off, false after.
    @MainActor static func saysSo() -> Bool {
        guard isOn, PartsRunnerClient.isBuiltIn, !said else { return false }
        said = true
        return true
    }

    @MainActor private static var said = false
}
