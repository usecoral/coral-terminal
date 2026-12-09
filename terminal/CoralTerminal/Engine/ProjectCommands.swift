import Foundation

/// Commands a project already has (T2.14 "Found in"): scripts at its root, `package.json` scripts, Makefile and
/// justfile targets. Only read, never run; the person saves one before it can run.
enum ProjectCommands {
    struct Found: Equatable, Sendable {
        var name: String
        var command: String
    }

    /// At most this many, so a huge Makefile can't flood the list.
    static let limit = 12
    /// Files bigger than this are skipped.
    static let maxBytes = 256 * 1024

    static func find(in folder: String) -> [Found] {
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        var found: [Found] = []
        found += scripts(in: root)
        if let json = read(root.appendingPathComponent("package.json")) {
            found += npmScripts(json, runner: runner(in: root))
        }
        for name in ["Makefile", "makefile", "GNUmakefile"] {
            if let text = read(root.appendingPathComponent(name)) { found += makeTargets(text); break }
        }
        for name in ["justfile", "Justfile", ".justfile"] {
            if let text = read(root.appendingPathComponent(name)) { found += justRecipes(text); break }
        }
        var seen = Set<String>()
        return Array(found.filter { seen.insert($0.command).inserted }.prefix(limit))
    }

    /// Runnable `*.sh` files at the root: `./run_bot.sh`.
    static func scripts(in root: URL) -> [Found] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasSuffix(".sh") && !$0.hasPrefix(".") && isPlain($0) }.sorted().compactMap { name in
            let path = root.appendingPathComponent(name).path
            guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
            return Found(name: name, command: "./" + name)
        }
    }

    /// `npm run X` (or pnpm, yarn, bun by the lock file) for each script in `package.json`.
    static func npmScripts(_ json: String, runner: String) -> [Found] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = object["scripts"] as? [String: Any] else { return [] }
        return scripts.keys.filter(isPlain).sorted().map { Found(name: $0, command: "\(runner) run \($0)") }
    }

    static func runner(in root: URL) -> String {
        let has = { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
        if has("pnpm-lock.yaml") { return "pnpm" }
        if has("yarn.lock") { return "yarn" }
        if has("bun.lockb") || has("bun.lock") { return "bun" }
        return "npm"
    }

    /// `make X` for each plain target (`X:` at the start of a line; no `.PHONY`, patterns or variables).
    static func makeTargets(_ text: String) -> [Found] {
        var out: [Found] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let first = line.first, first != "\t", first != " ", first != ".", first != "#",
                  let colon = line.firstIndex(of: ":") else { continue }
            let after = line[line.index(after: colon)...]
            if after.hasPrefix("=") { continue }  // `X := value`
            if line[..<colon].contains("=") { continue }  // `REGISTRY = ghcr.io:443/org`, `CFLAGS += -I a:b`
            for target in line[..<colon].split(separator: " ") where isPlain(String(target)) {
                out.append(Found(name: String(target), command: "make \(target)"))
            }
        }
        return out
    }

    /// `just X` for each recipe.
    static func justRecipes(_ text: String) -> [Found] {
        var out: [Found] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let first = line.first, first.isLetter || first == "_",
                  let colon = line.firstIndex(of: ":") else { continue }
            if line[line.index(after: colon)...].hasPrefix("=") { continue }
            guard let name = line[..<colon].split(separator: " ").first.map(String.init),
                  !line.hasPrefix("set "), !line.hasPrefix("export "), !line.hasPrefix("alias "),
                  isPlain(name) else { continue }
            out.append(Found(name: name, command: "just \(name)"))
        }
        return out
    }

    /// Letters, digits and `_ . : -` only, so a found name can never carry shell syntax into a command.
    static func isPlain(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 60 && !name.hasPrefix("-")
            && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_.:-".unicodeScalars.contains($0)) }
    }

    private static func read(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) <= maxBytes else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
