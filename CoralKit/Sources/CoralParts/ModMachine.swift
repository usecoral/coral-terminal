import CoralKit
import Foundation

/// K12a · herdr's machine shape with only this Mac; `machine` is null on every project (docs/39 "As built (K12a)").
///
/// herdr names this computer `null`: `machines()` lists `{ name: null, layout: "ready" }` first, and a space on it has
/// `machine: null`. Coral gives mods the same shape so a mod written for machines runs here unchanged, with only this
/// Mac in the list. Every place a mod may name a machine (`on` on a command, a run entry, `readFile`, `writeFile` and
/// `watchFolder`, `machine` on `project.add`, `tab.new` and `agent.start`) takes this Mac and refuses any other in
/// plain words. Nothing new is reachable: the value only ever selects what already runs here.
public enum ModMachine {
    /// What a mod reads when it names another machine.
    public static let noOthers = "No other machines yet"

    /// `workspace.machines`: this Mac, as herdr's `machines()` gives this computer.
    public static let machines: JSONValue = .array([.object(["name": .null, "layout": .string("ready")])])

    /// Why `value`, given under `key`, isn't this Mac; nil when it is. Left out, `null` and `""` (herdr's "this
    /// computer") are this Mac. A name is another machine, which Coral doesn't have yet.
    public static func refusal(_ value: JSONValue?, key: String) -> String? {
        switch value {
        case nil, .null?: return nil
        case .string(let name)?:
            guard !name.isEmpty else { return nil }
            // The mod's own words, one line and without quotes, so they can't read as more of Coral's.
            let shown = PartFinding.plain(name.filter { $0 != "\"" && $0 != "'" && $0 != "`" }, limit: 40)
            return "\(noOthers): \(key) \"\(shown)\" isn't this Mac; leave it out or null"
        default: return "\(key) is a machine's name or null"
        }
    }

    /// Takes `key` out of `args` when it names this Mac; why not, when it names another.
    public static func take(_ key: String, from args: inout [String: JSONValue]) -> String? {
        if let why = refusal(args[key], key: key) { return why }
        args[key] = nil
        return nil
    }
}
