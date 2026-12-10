import CoralParts
import Foundation

/// SW · the one key Coral adds for a mod's words (docs/36 §6.2 1): `spinnerVerbs`, `{ "mode": …, "verbs": […] }`,
/// built with `JSONSerialization` from words cleaned once more here, the third of the three points.
///
/// The shared settings files (the guard's, the hooks') never hold words (review round 1). Each Claude start Coral
/// makes with words gets its own file, `guard/agents/<id>/claude-settings.json` (`AgentGuard.writeAgentSettings`): the
/// exact bytes of the file it would have used, with this key added at the end. A `claude` typed in a Terminal tab gets
/// `hooks/claude-words-<size>-<mtime>.json` the same way (`AgentHooks.writeTypedWords`), only for the one Claude
/// binary the words were tried on (`SpinnerProbe`).
nonisolated enum ClaudeSpinner {
    static let key = "spinnerVerbs"

    /// How the key's value is turned into text; tests put a failing one here.
    typealias Serialize = @Sendable (_ object: Any) throws -> Data

    static let serialize: Serialize = { object in
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// The value of `spinnerVerbs`, cleaned again; nil for no words.
    static func object(_ setting: SpinnerSetting?) -> [String: Any]? {
        guard let setting, let cleaned = SpinnerSetting(mode: setting.mode, verbs: setting.verbs) else { return nil }
        return cleaned.jsonObject
    }

    /// `json`, an object's text, with `spinnerVerbs` added as its last key; `json` exactly as it is when there are no
    /// words, the text is no object, or the value can't be written (never `{}`, never a file without the hooks). The
    /// bytes before the key are the same bytes, so nothing else in the file changes because of words.
    static func adding(_ setting: SpinnerSetting?, to json: String, serialize: Serialize = serialize) -> String {
        guard let object = object(setting), json.hasSuffix("}"), json.count > 2,
              let data = try? serialize(object), let value = String(data: data, encoding: .utf8),
              value.hasPrefix("{"), value.hasSuffix("}") else { return json }
        let added = String(json.dropLast()) + ",\"\(key)\":" + value + "}"
        // What is written must read back as JSON, with the key and every hook of the base.
        guard let read = try? JSONSerialization.jsonObject(with: Data(added.utf8)) as? [String: Any], read[key] != nil,
              let base = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              NSDictionary(dictionary: read.filter { $0.key != key }).isEqual(to: base) else { return json }
        return added
    }
}
