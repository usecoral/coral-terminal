import Foundation

/// The company's rules (F.8): what a configuration profile from the company's Mac management (Jamf, Kandji,
/// Intune, any MDM) turns off for every agent on this Mac. The profile's Managed Client payload for
/// `app.usecoral.Terminal` lands in `/Library/Managed Preferences`, and Coral takes only the values macOS marks
/// as forced there, so a person's own `defaults write` never reads as the company's.
///
/// The keys, all optional:
/// - `PermissionsVersion`: 1. A newer version this build doesn't know turns everything off.
/// - `OffTools`: tools (MCP servers) by name, `["supabase"]`.
/// - `OffActions`: actions by server, `{"supabase": ["execute_sql"]}`.
/// - `OffCLIs`: login CLIs by command, `["vercel"]`.
/// - `OffSecrets`: shell secrets by variable name, `["OPENAI_API_KEY"]`.
///
/// A rule can only turn something off. Anything Coral can't read as written fails strict: everything is off
/// until the profile is fixed, never on.
enum ManagedRules: Equatable, Sendable {
    /// No company rules.
    case none
    case rules(PermissionRules)
    /// The profile has rules Coral can't read: everything is off.
    case unreadable

    static let domain = "app.usecoral.Terminal"
    static let supportedVersion = 1

    enum Key {
        static let version = "PermissionsVersion"
        static let offTools = "OffTools"
        static let offActions = "OffActions"
        static let offCLIs = "OffCLIs"
        static let offSecrets = "OffSecrets"
        static let all = [version, offTools, offActions, offCLIs, offSecrets]
    }

    /// The layer these rules add, nil for none.
    var layer: RuleLayer? {
        switch self {
        case .none: nil
        case .rules(let rules): RuleLayer(source: .managed, rules: rules)
        case .unreadable: RuleLayer(source: .managed, rules: PermissionRules(blocksEverything: true))
        }
    }

    /// Reads rules from a profile's values (only `Key.all` are looked at). No key of Coral's: none. A key of the
    /// wrong type, a name that can't be a switch, or an unknown version: unreadable.
    static func parse(_ values: [String: Any]) -> ManagedRules {
        guard Key.all.contains(where: { values[$0] != nil }) else { return .none }
        if let version = values[Key.version] {
            guard let number = version as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.intValue == supportedVersion, number.doubleValue == Double(supportedVersion) else {
                return .unreadable
            }
        }
        var rules = PermissionRules()
        guard let tools = names(values[Key.offTools], { .tool($0) }),
              let clis = names(values[Key.offCLIs], { .cli($0) }),
              let secrets = names(values[Key.offSecrets], { .secret($0) }) else { return .unreadable }
        rules.offTools = tools
        rules.offCLIs = clis
        rules.offSecrets = secrets
        if let actions = values[Key.offActions] {
            guard let byServer = actions as? [String: Any] else { return .unreadable }
            for (server, list) in byServer {
                guard let names = names(list, { .action(server: server, name: $0) }) else { return .unreadable }
                if !names.isEmpty { rules.offActions[server] = names }
            }
        }
        return .rules(rules)
    }

    /// A list of names that each make a switch; nil when it isn't one. Missing: empty.
    private static func names(_ value: Any?, _ target: (String) -> PermissionTarget) -> Set<String>? {
        guard let value else { return [] }
        guard let list = value as? [Any] else { return nil }
        var names = Set<String>()
        for item in list {
            guard let name = item as? String, GuardNames.isSwitchable(target(name)) else { return nil }
            names.insert(name)
        }
        return names
    }

    /// The forced values for Coral's keys, through CFPreferences (it reads both the computer's and the user's
    /// managed preferences). A value that isn't forced is ignored; a forced key whose value can't be read is
    /// unreadable.
    static func readForced() -> ManagedRules {
        let domain = domain as CFString
        CFPreferencesAppSynchronize(domain)
        var values: [String: Any] = [:]
        for key in Key.all where CFPreferencesAppValueIsForced(key as CFString, domain) {
            guard let value = CFPreferencesCopyAppValue(key as CFString, domain) else { return .unreadable }
            values[key] = value
        }
        return parse(values)
    }

    /// A plist file's top-level values, as a profile would give them. A file that isn't a readable dictionary:
    /// unreadable.
    static func read(file url: URL) -> ManagedRules {
        guard let data = try? Data(contentsOf: url),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return .unreadable }
        return parse(values)
    }

    /// The rules in force now. Debug: `-SampleManagedRules PATH` reads that plist file instead of the profile,
    /// so a run can show and test a company's rules without installing one.
    static func current() -> ManagedRules {
        #if DEBUG
        if let path = LaunchArgument.string("SampleManagedRules"), path.hasPrefix("/") {
            return read(file: URL(fileURLWithPath: path))
        }
        #endif
        return readForced()
    }
}
