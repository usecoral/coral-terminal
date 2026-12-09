import CoralKit
import CoralParts
import Foundation

// The seams the gallery lanes fill (docs/39 section 10.2, Lane 0): what a mod's `coral/host` asks for comes back from the
// runner as acts, and `PartsManager` hands each one to the handler its lane registered for that kind; what Coral adds
// to a copy's data comes from the providers the lanes registered. Lane 0 registers none: every act is refused and
// written to the mod's `.log` until its lane lands, and nothing is added to any copy's data.

/// One act a mod's code asked for during `onEvent` (`coral/host`, `localStorage`), as the runner handed it back.
/// Untrusted: the kind is one of `HostActs.kinds` or it is refused before any handler sees it, and `args` is the
/// mod's own plain values.
struct ModEffect: Equatable, Sendable {
    let kind: String
    let args: [String: JSONValue]

    /// A reply's `effects`, read strictly: at most `HostActs.perEvent`, each `{ kind, args }` with an object for
    /// `args`. Anything else is dropped whole, with the reason.
    static func read(_ json: String?) -> Result<[ModEffect], ModData.Failure> {
        guard let json, !json.isEmpty else { return .success([]) }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)), case .array(let list) = value else {
            return .failure(ModData.Failure("the runner's acts are not a list"))
        }
        guard list.count <= HostActs.perEvent else { return .failure(ModData.Failure("more than \(HostActs.perEvent) acts in one event")) }
        var effects: [ModEffect] = []
        for item in list {
            guard case .object(let fields) = item, let kind = fields["kind"]?.string, case .object(let args)? = fields["args"] else {
                return .failure(ModData.Failure("an act is not { kind, args }"))
            }
            effects.append(ModEffect(kind: kind, args: args))
        }
        return .success(effects)
    }
}

/// Where and why an act was asked for.
struct ModEffectContext {
    /// The mod (its folder's id) and the copy in the runner (`PartPlace.name`).
    let mod: String
    let copy: String
    /// The event `onEvent` was handling.
    let event: String
    /// The person's activation that caused it (docs/39 section 1.2), declared by the view that took it; nil for
    /// everything Coral sends on its own (a tick, an `onResult`, a data change) and for what is no activation (a
    /// pointer move, focus, a keystroke's `onChange`, a key held down, a wheel step, a sheet answered at all).
    let activation: ModActivationGrant?
    /// The project the copy's powers run in (`projectOf`), and the window that holds its surface (`window(ofCopy:)`,
    /// `ObjectIdentifier` of the window's `WorkspaceUI`). Nil when not known.
    let project: String?
    let window: AnyHashable?
    /// The version of the mod that runs.
    let manifest: PartManifest
    /// What was pressed was drawn for another project than the copy's now, or pressed on a surface of another project
    /// or window than the copy's (a copy shown in two windows): an activation from it counts for nothing.
    let stale: Bool
    /// Hands `payload` to the copy's `onEvent(event, …)` later (an `onResult`), only while the same version runs and
    /// the copy shows the same project; not an activation. False when it went nowhere.
    let answer: @MainActor (_ event: String, _ payload: JSONValue) -> Bool
    /// Whether the same version of the mod still runs and the copy still shows the same project.
    var holds: @MainActor () -> Bool = { true }
}

/// How a person caused an event (docs/39 section 1.2). Declared by the view that took it, never inferred.
enum ModActivation: String, Sendable, CaseIterable {
    /// A button, a toggle, a select, a row dropped by drag.
    case press
    /// A menu item.
    case menu
    /// A mod's key command (K5).
    case command
    /// A key typed while the mod has the keyboard (not held down), a row moved by the keyboard.
    case key
    /// Return in a field.
    case submit
    /// A pointer down on a node that asked, and the up that ends the same gesture.
    case pointerDown, pointerUp
    /// A click on a mod's own notice (K9): the person's, but on words the mod chose, so it opens, moves and powers
    /// nothing: only the mod's own state and Coral's actions that stay where they are.
    case notice
}

/// One activation, and what it was spent on: every act it causes takes from the same budget, so one gesture (a
/// pointer down and its up share one) does at most `ModActivationRules.caps` of each.
@MainActor
final class ModActivationGrant {
    let kind: ModActivation
    private let budget: Budget

    final class Budget {
        var used: [String: Int] = [:]
    }

    init(_ kind: ModActivation) {
        self.kind = kind
        budget = Budget()
    }

    /// The same activation seen from a later event of the gesture (the up after a down).
    init(_ kind: ModActivation, sharing other: ModActivationGrant) {
        self.kind = kind
        budget = other.budget
    }

    /// Gives back one of each of `keys`: what an act took for something that was then refused (docs/39 section 1.5).
    func give(_ keys: [String]) {
        for key in keys { budget.used[key] = max(0, budget.used[key, default: 0] - 1) }
    }

    /// Takes one of each of `keys` when every one is under its cap; nil, or the key past its cap, taking nothing.
    func take(_ keys: [String]) -> String? {
        if let over = keys.first(where: { budget.used[$0, default: 0] >= ModActivationRules.caps[$0, default: .max] }) { return over }
        for key in keys { budget.used[key, default: 0] += 1 }
        return nil
    }
}

/// What needs a person, and which activations may do it (docs/39 sections 1.2, 3.4): one table, held by a test.
enum ModActivationRules {
    /// What may open, switch or move the person's focus: never a key, a field's Return or a pointer's up, so nothing
    /// typed or released lands somewhere the person didn't point.
    static let opening: Set<ModActivation> = [.press, .menu, .command, .pointerDown]
    static let any = Set(ModActivation.allCases)
    /// Every activation but a notice's click: what reaches past the mod (the clipboard, a project's files).
    static let person = any.subtracting([.notice])
    /// What may start an agent (K10): a press, a menu item or a mod's command; narrower than `opening` (no pointer
    /// down), since a start is heavier than a focus move.
    static let starting: Set<ModActivation> = [.press, .menu, .command]
    /// What may ask to send a mod's own text to an agent (K10+): a start's three and a field's Return, since nothing
    /// goes before the person's Send on Coral's own ask, which no Return answers.
    static let sending: Set<ModActivation> = starting.union([.submit])
    /// At most this many of each per activation: `run` (url.open and agent.start count as one too), `copy`, `url.open`,
    /// `folder.pick`, `agent.start` (4 starts with no message), `agent.start.offer` (one of Coral's composers),
    /// `agent.send` (one of Coral's asks).
    static let caps: [String: Int] = ["run": 8, "copy": 1, "url.open": 1, "folder.pick": 1, "agent.start": 4, "agent.start.offer": 1,
                                      "agent.send": 1, "command": 1]

    /// The activations that may do `effect`; nil when it needs none.
    static func allowed(_ effect: ModEffect) -> Set<ModActivation>? {
        switch effect.kind {
        case "run":
            let name = effect.args["name"]?.string ?? ""
            if name == "url.open" { return opening }
            if name == "agent.start" { return starting }
            if name == "agent.send" { return sending }
            return CoralAction.Name(rawValue: name)?.opensOrMoves == false ? any : opening
        case "folder.pick": return opening
        case "copy": return person
        // The mod's own data folder is its own; a project's files need the person (docs/39 section 1.2).
        case "file.write": return effect.args["in"]?.string == "data" ? nil : person
        default: return HostActs.kinds[effect.kind] == true ? opening : nil
        }
    }

    /// What one act takes from its activation's budget.
    static func costs(_ effect: ModEffect) -> [String] {
        switch effect.kind {
        case "run":
            switch effect.args["name"]?.string {
            case "url.open": ["run", "url.open"]
            // A page in the browser, as a link is: one a press (K3++).
            case "app.whats_new": ["run", "url.open"]
            case "agent.send": ["run", "agent.send"]
            // One press fills one composer: a start with a message takes the composer's one.
            case "agent.start":
                if case .object(let args)? = effect.args["args"], let task = args["task"], task != .null {
                    ["run", "agent.start", "agent.start.offer"]
                } else {
                    ["run", "agent.start"]
                }
            // A mod's own command (`<mod>.<command>`, K3++) gives its copies a command's budget each: one a press, so a
            // press can't multiply its caps. Coral's own names never take this.
            case let name? where name.contains(".") && CoralAction.Name(rawValue: name) == nil:
                ["run", "command"]
            default: ["run"]
            }
        case "copy", "folder.pick": [effect.kind]
        default: []
        }
    }
}

/// The shape of each act's values, checked before any handler sees it: a kind's own keys, each of its type, nothing
/// else. The runner's module writes them this way; anything else is not from it.
enum ModEffectShape {
    enum Field { case text, optionalText, object, any, optionalNumber, optionalObject, machine }

    static let fields: [String: [String: Field]] = [
        "run": ["name": .text, "args": .object, "onResult": .optionalText],
        "copy": ["text": .text],
        "folder.pick": ["prompt": .optionalText, "onResult": .optionalText],
        "store.set": ["key": .text, "value": .text],
        "store.remove": ["key": .text],
        "shared.set": ["key": .text, "value": .any],
        "channel.publish": ["channel": .text, "value": .any],
        // `on` (K12a): herdr's machine on a read, a write or a watch; this Mac only, judged by the handler.
        "file.read": ["path": .text, "in": .text, "parse": .text, "onResult": .optionalText, "on": .machine],
        "file.write": ["path": .text, "text": .text, "in": .text, "expected": .optionalText, "onResult": .optionalText, "on": .machine],
        "file.watch": ["id": .text, "path": .text, "in": .text, "onChange": .optionalText, "on": .machine],
        "file.unwatch": ["id": .text],
        "notify": ["id": .text, "title": .text, "body": .optionalText, "level": .optionalText, "timeout": .optionalNumber,
                   "onClick": .optionalText, "action": .optionalObject],
        "sound": ["name": .text],
        "badge": ["text": .optionalText],
        "title": ["text": .optionalText],
        "net.fetch": ["url": .text, "method": .text, "headers": .object, "body": .optionalText, "parse": .text, "onResult": .optionalText],
        "sessions.list": ["limit": .optionalNumber, "onResult": .optionalText],
        "sessions.messages": ["session": .text, "before": .optionalText, "limit": .optionalNumber, "onResult": .optionalText],
        "sessions.search": ["text": .text, "limit": .optionalNumber, "onResult": .optionalText],
        "herdr.exec": ["argv": .any, "options": .object, "onResult": .text],
        "ai.ask": ["prompt": .text, "system": .optionalText, "parse": .text, "onResult": .optionalText],
    ]

    /// Why `effect`'s values are not its kind's, if they aren't. A name (`name`, an `onResult`) is 1 to 64 characters,
    /// an id 1 to 32.
    static func problem(_ effect: ModEffect) -> String? {
        guard let shape = fields[effect.kind] else { return "not something coral/host does" }
        if let extra = effect.args.keys.sorted().first(where: { shape[$0] == nil }) { return "\(PartFinding.plain(extra, limit: 32)) is not one of its values" }
        for (key, field) in shape.sorted(by: { $0.key < $1.key }) {
            let value = effect.args[key]
            switch field {
            case .text: guard value?.string != nil else { return "\(key) is text" }
            case .optionalText: guard value == nil || value == .null || value?.string != nil else { return "\(key) is text or null" }
            case .object: guard case .object? = value else { return "\(key) is an object" }
            case .any: guard value != nil else { return "\(key) is missing" }
            case .optionalNumber:
                if let value, value != .null { guard case .number(let n) = value, n.isFinite else { return "\(key) is a number or null" } }
            case .optionalObject:
                if let value, value != .null { guard case .object = value else { return "\(key) is an object or null" } }
            // K12a: herdr's machine, a name or null. Which machine is the handler's to judge, so a read or a write
            // answers its onResult with the words (`ModMachine`).
            case .machine:
                if let value, value != .null { guard value.string != nil else { return "\(key) is a machine's name or null" } }
            }
        }
        for key in ["name", "onResult", "onChange"] {
            if let text = effect.args[key]?.string, text.isEmpty || text.utf8.count > 64 { return "\(key) is 1 to 64 characters" }
        }
        if let id = effect.args["id"]?.string, id.isEmpty || id.utf8.count > 32 { return "id is 1 to 32 characters" }
        return nil
    }

    /// What a watch is known by: its copy and the id the runner made (`w1`), so two copies' watches never meet.
    static func watchKey(_ effect: ModEffect, in context: ModEffectContext) -> String? {
        effect.args["id"]?.string.map { context.copy + "\u{0}" + $0 }
    }
}

/// What a handler did with one act. A refusal is written to the mod's `.log` by the dispatcher.
enum ModEffectOutcome: Equatable {
    case done
    case refused(String)
}

typealias ModEffectHandler = @MainActor (ModEffect, ModEffectContext) -> ModEffectOutcome

/// One copy of a mod as a data provider sees it.
struct ModCopy: Equatable {
    /// `PartPlace.name`, and the mod it is a copy of.
    let name: String
    let mod: String
    /// The block's key for a block's, a header's, a menu's, a notices' or a floating copy; nil for the mod's own.
    let block: String?
    let project: String?
    let window: AnyHashable?
    /// What its `data` export asked for (`ModData.read`), and its `mod.json`.
    let read: ModData.Read
    let manifest: PartManifest
}

/// What a lane adds to each copy's data (docs/39 section 10.2). Only these keys are taken from what it gives, worked out
/// per copy by the manager: `ModData.providedKeys`, the copy's own `subscribe` keys and its lane entries' keys
/// (`ModData.Read.others`), never what the surface hands a view (the project, the agents, the slot) nor a run's key.
struct ModDataProvider {
    /// Goes up whenever what it gives a copy may have changed; read on every draw, so it must be cheap.
    let version: @MainActor (ModCopy) -> Int
    /// What it gives a copy now. A key it leaves out is not in the data at all.
    let values: @MainActor (ModCopy) -> [String: JSONValue]
}

/// Every lane's registration, in one place: each lane fills its own `register` and touches no other lane's file.
@MainActor
enum ModLanes {
    static func register(_ manager: PartsManager) {
        ModWorkspaceData.register(manager)  // Lane A · K2
        ModWindowActions.register(manager)  // Lane B · K3
        let kept = ModStore.register(manager)  // Lane C · K4
        ModChannels.register(manager, kept: kept)  // Lane C · K4
        ModKeyCommands.register(manager)  // Lane D · K5
        ModFiles.register(manager)  // Lane E · K7
        ModFileFeed.register(manager)  // Lane E · K7
        ScreenReader.register(manager)  // Lane F · screens
        ModScreenFeed.register(manager)  // Lane F · screens
        ModNotices.register(manager)  // K9 · notices
        ModDerive.register(manager)  // I3 · marks and sends
        ModAgentStarts.register(manager)  // K10 · starting agents
        ModAgentSends.register(manager)  // K10+ · a mod's own text into an agent
        ModNet.register(manager)  // K11 · the network by domain
        ModTranscripts.register(manager)  // K8 · agents' conversations and usage
        ModExec.register(manager)  // P8.9 S5b · a herdr mod's commands
        ModAsks.register(manager)  // K14 · a mod asks the person's own agent
    }
}
