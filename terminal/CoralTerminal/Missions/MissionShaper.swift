#if MISSIONS
import Foundation

// The shaper (missions-plan.md MS2.2; orchestra-plan.md M6 "Coral decides the shape"): one agent by default; a split only
// when it clearly pays. Pure: the lead's proposed steps, the repo's files and the person's "agents at once" in; the
// shape and its reason out. Coral enforces it, not the lead's prompt: a plan the shaper won't split runs as one agent.

enum MissionShaper {
    struct Step: Equatable, Sendable {
        var key: String
        /// Folders relative to the project, "." for all of it.
        var scope: [String]
        var waitsFor: String?
    }

    enum Reason: Equatable, Sendable {
        case singleStep
        /// Two steps' folders overlap: `path` is where (the outer of the two folders).
        case overlap(String, String, path: String)
        /// The steps' folders hold only `files` files between them, and none is new.
        case small(files: Int)
        /// Every step waits for the one before: nothing would run at once.
        case sequential
        /// The person allows one agent at once.
        case oneAtOnce
        /// The person undid a split of these folders in this project `times` times (MS3.8, MissionTaste).
        case taste(folders: String, times: Int)

        /// The card's line (M1), in plain words.
        var words: String {
            switch self {
            case .singleStep: "One step: one agent"
            case let .overlap(a, b, path): "\(a) and \(b) both change \(path): one agent"
            case .small(let files): "Small work (\(files) files): one agent"
            case .sequential: "Each step waits for the one before: one agent"
            case .oneAtOnce: "1 agent at once in your settings: one agent"
            case let .taste(folders, times): "You undid the \(folders) split \(times == 2 ? "twice" : "\(times) times"): one agent"
            }
        }
    }

    enum Shape: Equatable, Sendable {
        case one(Reason)
        /// `atOnce` agents at most at a time; `waves` the steps in the order they can start (by waits-for depth, plan
        /// order inside a wave); `crowded` past `crowdedAfter` steps (the card warns).
        case split(atOnce: Int, waves: [[String]], crowded: Bool)
    }

    /// Below this many existing files in all the steps' folders (and no new folder), a split doesn't pay.
    static let minFiles = 4
    /// More steps than this is a warning on the card.
    static let crowdedAfter = 5

    /// `held`: the splits the person undid in this project (MissionTaste.rules, this project's only); a plan whose
    /// folders are one of them runs one agent at a time.
    static func shape(_ steps: [Step], files: [String], maxAgents: Int, held: [MissionTaste.Rule] = []) -> Shape {
        guard steps.count > 1 else { return .one(.singleStep) }
        let scopes = steps.map { $0.scope.map(normalized) }
        // Overlap, in plan order: the first pair that touches the same folder.
        for i in steps.indices {
            for j in steps.indices where j > i {
                for a in scopes[i] {
                    for b in scopes[j] where overlaps(a, b) {
                        return .one(.overlap(steps[i].key, steps[j].key, path: outer(a, b)))
                    }
                }
            }
        }
        // Size: files the steps' folders hold today. A step whose folders hold none starts something new, which the
        // file map can't size: then size doesn't decide.
        let counts = scopes.map { scope in files.filter { file in scope.contains { covers($0, file) } }.count }
        if !counts.contains(0), counts.reduce(0, +) < minFiles { return .one(.small(files: counts.reduce(0, +))) }
        // What can run at once: in a forest of waits-for links, the steps nothing waits for.
        let waitedOn = Set(steps.compactMap(\.waitsFor))
        let width = steps.filter { !waitedOn.contains($0.key) }.count
        if width == 1 { return .one(.sequential) }
        let set = MissionTaste.folders(steps.map(\.scope))
        if let rule = held.first(where: { $0.folders == set }) { return .one(.taste(folders: rule.words, times: rule.times)) }
        if maxAgents <= 1 { return .one(.oneAtOnce) }
        return .split(atOnce: min(width, maxAgents), waves: waves(steps), crowded: steps.count > crowdedAfter)
    }

    // MARK: Folders

    static func normalized(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p.isEmpty ? "." : p
    }

    /// The same folder, one inside the other, or the whole project.
    static func overlaps(_ a: String, _ b: String) -> Bool {
        a == "." || b == "." || a == b || b.hasPrefix(a + "/") || a.hasPrefix(b + "/")
    }

    static func outer(_ a: String, _ b: String) -> String {
        if a == "." || b == "." { return "." }
        return a.count <= b.count ? a : b
    }

    static func covers(_ scope: String, _ file: String) -> Bool {
        scope == "." || file == scope || file.hasPrefix(scope + "/")
    }

    /// Steps by waits-for depth: those that wait for nothing first.
    static func waves(_ steps: [Step]) -> [[String]] {
        let byKey = Dictionary(uniqueKeysWithValues: steps.map { ($0.key, $0) })
        func depth(_ step: Step) -> Int {
            var d = 0
            var next = step.waitsFor
            while let key = next, d <= steps.count {
                d += 1
                next = byKey[key]?.waitsFor
            }
            return d
        }
        let depths = steps.map(depth)
        return (0...(depths.max() ?? 0)).map { level in steps.indices.filter { depths[$0] == level }.map { steps[$0].key } }
            .filter { !$0.isEmpty }
    }
}
#endif
