import Foundation

/// How a mod's modules are named and found (plan P3.9): one definition for the app that reads the folder, the runner
/// that resolves imports and the check that reads them, so the three can't find different files.
public enum PartModules {
    /// The endings of a module of code. The runner turns the typed ones into JavaScript inside its sandbox.
    public static let codeEndings = [".js", ".ts", ".tsx", ".jsx"]
    /// In TypeScript's own order for an import (`tsc` looks for `.ts`, then `.tsx`).
    public static let typedEndings = [".ts", ".tsx", ".jsx"]

    public static func isTyped(_ name: String) -> Bool { typedEndings.contains { name.hasSuffix($0) } }

    /// `lib/rows` of `lib/rows.ts`, `you/pr-card` of `you/pr-card.tsx`: the name without its code ending.
    public static func stem(_ name: String) -> String {
        for ending in codeEndings where name.hasSuffix(ending) { return String(name.dropLast(ending.count)) }
        return name
    }

    /// The files an import's full name may stand for, in order: the name itself, then, for `lib/rows.js` or a name
    /// with no code ending (a block, `you/pr-card`), the same name in TypeScript, as `tsc` resolves it.
    public static func candidates(_ name: String) -> [String] {
        if typedEndings.contains(where: { name.hasSuffix($0) }) { return [name] }
        let stem = name.hasSuffix(".js") ? String(name.dropLast(3)) : name
        return [name] + typedEndings.map { stem + $0 }
    }

    /// The file an import stands for, the first of `candidates` that `has`; nil when none is there.
    public static func resolve(_ name: String, has: (String) -> Bool) -> String? {
        candidates(name).first(where: has)
    }

    /// The modules written twice, under one name with two endings (`rows.ts` and `rows.tsx`, `rows.js` and
    /// `rows.ts`): an import would find one and `tsc` maybe the other. Each group sorted, the groups by name.
    public static func clashes(_ names: some Sequence<String>) -> [[String]] {
        let code = names.filter { name in codeEndings.contains { name.hasSuffix($0) } && !name.hasSuffix(".d.ts") }
        return Dictionary(grouping: code, by: stem).values.filter { $0.count > 1 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }
}
