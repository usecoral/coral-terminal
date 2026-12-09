import Foundation

/// Settings › Mods' switch on each of the person's mods (D3.1; the user, 2026-11-23: "go with your recommendations"):
/// off is one flag per mod, in the settings, for every project. An off mod isn't loaded, so nothing of it draws or
/// runs; its folder, its yes in each project and what it kept stay, so on again is one flip with no card. Remove… is
/// the way to forget those (`ModRemoval`). Coral's own mods have their own switch (`BundledMods`) and none here.
@MainActor
enum ModSwitch {
    static let settingKey = "mods.off"

    /// Tests keep the set here instead of in the settings.
    static var override: Set<String>?

    /// Every mod of the person's that is off.
    static var off: Set<String> {
        if let override { return override }
        let stored = (try? TerminalSettings.shared.database?.setting(settingKey, as: [String].self)) ?? nil
        return Set(stored ?? [])
    }

    static func isOn(_ id: String) -> Bool { !off.contains(id) }

    /// Turns one on or off and has the manager load it or put it away.
    static func setOn(_ id: String, _ on: Bool, manager: PartsManager = .shared) {
        var set = off
        if on { set.remove(id) } else { set.insert(id) }
        store(set)
        manager.scan()
    }

    /// A removed mod leaves no flag behind, so a new mod given its folder name later starts on.
    static func forget(_ id: String) {
        var set = off
        guard set.remove(id) != nil else { return }
        store(set)
    }

    private static func store(_ set: Set<String>) {
        if override != nil {
            override = set
            return
        }
        try? TerminalSettings.shared.database?.setSetting(set.sorted(), for: settingKey)
    }
}
