import Foundation

/// A Debug run that must never reach the person: `-CoralTerminalQuiet 1`, and `-CoralTerminalBackground 1` too (an
/// agent looking at a dev build, with the sample's agents that need you). While it is on the app posts no macOS
/// notification or banner, plays no sound, bounces no Dock icon, and never activates itself or orders a window to
/// the front on its own: the windows it opens at launch go under every other window. What the person does still
/// works as always: a click on the Dock icon, a menu, "Show terminal" brings the window forward. Always off in Release
/// and gate builds.
enum QuietRun {
    static let isOn: Bool = {
        #if DEBUG
        // A `-SampleHerdr` run (P8.8) is always quiet: its cards must never be in front of the person's keys.
        says(LaunchArgument.integer) || LaunchArgument.string("SampleHerdr") != nil
        #else
        false
        #endif
    }()

    /// Until launch is done: the windows opened meanwhile are Coral's own doing, never the person's.
    @MainActor static var launching = true

    /// A window opened now goes behind every other one: a quiet run's, at launch.
    @MainActor static var opensBehind: Bool { isOn && launching }

    /// Whether these launch switches ask for it: either one set to 1.
    static func says(_ integer: (String) -> Int?) -> Bool {
        integer("CoralTerminalQuiet") == 1 || integer("CoralTerminalBackground") == 1
    }
}
