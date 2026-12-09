import Foundation

/// Where a rule comes from (F.8). An agent's rules are merged from a list of sources: Coral's defaults, the
/// person's own switches, a project file in the repo (later) and the company's configuration profile. Parts'
/// powers and allowed registries (P9) join as more sources or more fields of a layer, not a rewrite.
enum RuleSource: String, Codable, Sendable, CaseIterable {
    /// Coral's own defaults. Nothing is off by default today.
    case coral
    /// The person's switches in `permissions.json`.
    case person
    /// A rules file in the project's repo. Not read yet.
    case project
    /// The company's configuration profile (`ManagedRules`).
    case managed

    /// Whether the permissions page can change what this source turned off. Only the person's own switches.
    var isLocked: Bool {
        switch self {
        case .coral, .person: false
        case .project, .managed: true
        }
    }

    /// Of several locking sources, the one a lock names: the company's before a project's.
    static func strongest(_ sources: [RuleSource]) -> RuleSource? {
        let locking = sources.filter(\.isLocked)
        return locking.contains(.managed) ? .managed : locking.first
    }
}

/// One source's rules.
struct RuleLayer: Equatable, Sendable {
    var source: RuleSource
    var rules: PermissionRules

    /// Whether this layer turns the switch off by itself. A tool's server matches ignoring case, as the guard
    /// matches it. An action counts only when its own box is unchecked: an action under a tool that is off is
    /// the tool's rule, not the action's.
    func turnsOff(_ target: PermissionTarget) -> Bool {
        if rules.blocksEverything { return true }
        switch target {
        case .tool(let server):
            return !rules.isToolOnIgnoringCase(server)
        case .action(let server, let name):
            let lower = server.lowercased()
            return rules.offActions.contains { $0.key.lowercased() == lower && $0.value.contains(name) }
        case .cli(let name):
            return !rules.isCLIOn(name)
        case .secret(let name):
            return !rules.isSecretOn(name)
        }
    }
}

/// The rules an agent gets: every source merged, each rule keeping which sources set it.
struct EffectiveRules: Equatable, Sendable {
    /// In the order they were merged.
    let layers: [RuleLayer]
    /// What is off in any layer. This is what the guard and the agent's start get.
    let rules: PermissionRules

    func allows(_ target: PermissionTarget) -> Bool {
        rules.allows(target) && !layers.contains { $0.turnsOff(target) }
    }

    /// The sources that turn this switch off, in layer order.
    func sources(of target: PermissionTarget) -> [RuleSource] {
        layers.filter { $0.turnsOff(target) }.map(\.source)
    }

    /// The source the person can't overrule that turns this switch off (the company's before a project's), or nil
    /// when the switch is theirs to flip.
    func lockedBy(_ target: PermissionTarget) -> RuleSource? {
        RuleSource.strongest(sources(of: target))
    }

    /// Whether a source the person can't change turned everything off (a company file Coral can't read).
    var blocksEverything: Bool { rules.blocksEverything }
}

/// Merges rule sources. The strictest wins: a switch any source turns off is off, and no source can turn back on
/// what another turned off. (When rules get Ask and Block, Block beats Ask beats Allow the same way.)
enum RuleSources {
    static func merge(_ layers: [RuleLayer]) -> EffectiveRules {
        var merged = PermissionRules()
        for layer in layers {
            let rules = layer.rules
            merged.offTools.formUnion(rules.offTools)
            for (server, actions) in rules.offActions where !actions.isEmpty {
                merged.offActions[server, default: []].formUnion(actions)
            }
            merged.offCLIs.formUnion(rules.offCLIs)
            merged.offSecrets.formUnion(rules.offSecrets)
            if rules.blocksEverything { merged.blocksEverything = true }
        }
        return EffectiveRules(layers: layers, rules: merged)
    }

    /// One agent's sources: Coral's defaults, the person's switches, then the company's when it has any.
    static func merge(person: PermissionRules, managed: ManagedRules) -> EffectiveRules {
        var layers = [RuleLayer(source: .coral, rules: PermissionRules()), RuleLayer(source: .person, rules: person)]
        if let company = managed.layer { layers.append(company) }
        return merge(layers)
    }
}
