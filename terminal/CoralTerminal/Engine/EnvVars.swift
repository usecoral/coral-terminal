import Foundation

// A project's environment variables (Figma EV1 to EV9, 1770:8140): every .env file in it, the keys the code reads
// that no file sets (Needed), which file each app loads (Goes in, with the reason), and setting keys in a file.
// Pure apart from reading the project's files; nothing here writes.

/// One `KEY=value` line of a .env file.
struct EnvEntry: Equatable, Hashable, Sendable {
    var key: String
    /// The value as the app sees it: quotes taken off.
    var value: String
    /// 1-based.
    var line: Int
}

/// A .env file in the project.
struct EnvFile: Equatable, Hashable, Sendable, Identifiable {
    /// Absolute.
    var path: String
    /// From the project's folder: ".env.local", "dashboard/.env.local".
    var shown: String
    var entries: [EnvEntry]
    /// `.env.example` and friends: what the app expects, never the app's own values.
    var template: Bool
    var id: String { path }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

/// A key the code reads (or a template lists) that no .env file of its app sets.
struct EnvNeed: Equatable, Hashable, Sendable, Identifiable {
    var key: String
    /// The app's folder (absolute): where the key has to be set.
    var app: String
    /// Where it was seen: "src/pay.ts · .env.example".
    var seenIn: String
    var id: String { app + "|" + key }
}

/// A file a key can go in, and why (EV8).
struct EnvTarget: Equatable, Hashable, Sendable, Identifiable {
    var path: String
    var shown: String
    /// "Next.js loads it", "only in production builds", "another app (worker/)".
    var reason: String
    /// The app reads it (or Coral can't tell what does): false greys it out.
    var read: Bool
    var exists: Bool
    var id: String { path }
}

/// An app in the project: a folder with its own package.json, pyproject.toml, Gemfile and the like.
struct EnvApp: Equatable, Hashable, Sendable, Identifiable {
    var folder: String
    /// "" for the project's own folder, else "dashboard/".
    var shown: String
    /// What Coral found loads its files: "Next.js", "node --env-file", or nil when it can't tell.
    var loader: String?
    /// Files it reads, in the order the default is picked from, with the reason.
    var reads: [(path: String, reason: String)]
    var id: String { folder }

    static func == (a: EnvApp, b: EnvApp) -> Bool {
        a.folder == b.folder && a.shown == b.shown && a.loader == b.loader
            && a.reads.map(\.path) == b.reads.map(\.path) && a.reads.map(\.reason) == b.reads.map(\.reason)
    }

    func hash(into hasher: inout Hasher) { hasher.combine(folder) }
}

struct EnvScan: Equatable, Sendable {
    var root: String
    var files: [EnvFile]
    var needed: [EnvNeed]
    var apps: [EnvApp]
    /// The walk stopped early (a very big project): Needed may miss keys.
    var partial: Bool

    var ownFiles: [EnvFile] { files.filter { !$0.template } }
    var keyCount: Int { ownFiles.reduce(0) { $0 + $1.entries.count } }
}

enum EnvVars {
    // MARK: Limits

    nonisolated static let maxDepth = 6
    nonisolated static let maxVisited = 40_000
    nonisolated static let maxSources = 4_000
    nonisolated static let maxSourceBytes = 256 * 1024
    nonisolated static let maxEnvBytes = 256 * 1024

    nonisolated static let skippedFolders: Set<String> = [
        "node_modules", "dist", "build", "out", "target", "vendor", "venv", "env", "__pycache__", "coverage", "Pods",
        "DerivedData", "bower_components", "tmp", "temp", "logs",
    ]
    nonisolated static let sourceExtensions: Set<String> = [
        "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts", "vue", "svelte", "astro", "py", "rb", "go", "rs", "php",
        "ex", "exs",
    ]
    nonisolated static let appMarkers: Set<String> = [
        "package.json", "pyproject.toml", "requirements.txt", "Pipfile", "Gemfile", "go.mod", "Cargo.toml",
        "deno.json", "deno.jsonc", "composer.json", "mix.exs",
    ]
    nonisolated static let composeFiles: Set<String> = ["docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"]

    /// Keys the system, the runtime or a host sets: never Needed.
    nonisolated static let systemKeys: Set<String> = [
        "NODE_ENV", "PATH", "HOME", "PWD", "USER", "SHELL", "TERM", "LANG", "TZ", "CI", "DEBUG", "HOSTNAME", "TMPDIR",
        "PORT", "HOST", "NEXT_RUNTIME", "NEXT_PHASE", "MODE", "DEV", "PROD", "SSR", "BASE_URL", "PYTHONPATH",
        "VIRTUAL_ENV", "RAILS_ENV", "RACK_ENV", "APP_ENV", "GOPATH", "CARGO_MANIFEST_DIR", "LOG_LEVEL", "EDITOR",
        "LC_ALL", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
    ]
    nonisolated static let systemPrefixes = ["npm_", "GITHUB_", "RUNNER_", "VERCEL_", "NETLIFY", "CF_", "AWS_LAMBDA_",
                                             "CARGO_PKG_", "VITE_USER_NODE_ENV", "__NEXT", "NEXT_PRIVATE_", "RENDER_",
                                             "RAILWAY_", "FLY_", "HEROKU_", "K_SERVICE"]

    nonisolated static func isSystemKey(_ key: String) -> Bool {
        systemKeys.contains(key) || systemPrefixes.contains { key.hasPrefix($0) } || key == "VERCEL" || key == "NETLIFY"
    }

    /// `.env.example`, `.env.sample`, `.env.template`, `.env.dist`, `example.env`.
    nonisolated static func isTemplate(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["example", "sample", "template", "dist", "defaults"].contains { lower.contains($0) }
    }

    // MARK: Reading a .env

    /// Its `KEY=value` lines, quotes taken off the values. Comments, blank lines and anything else are skipped.
    nonisolated static func entries(_ text: String) -> [EnvEntry] {
        var out: [EnvEntry] = []
        let rows = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        var i = 0
        while i < rows.count {
            let line = rows[i]
            guard let key = FileEdits.envKey(line), line.contains("=") else {
                i += 1
                continue
            }
            let end = valueEnd(rows, at: i)
            let raw = rows[i...end].joined(separator: "\n")
            let value = String(raw[raw.index(after: raw.firstIndex(of: "=")!)...])
            out.append(EnvEntry(key: key, value: unquoted(value), line: i + 1))
            i = end + 1
        }
        return out
    }

    /// The last row of the value that starts on row `at`: itself, or the row that closes a quote opened there and
    /// left open (a PEM key over many lines).
    nonisolated static func valueEnd(_ rows: [String], at: Int) -> Int {
        guard let eq = rows[at].firstIndex(of: "=") else { return at }
        let value = rows[at][rows[at].index(after: eq)...].drop(while: { $0 == " " || $0 == "\t" })
        guard let quote = value.first, quote == "\"" || quote == "'" || quote == "`" else { return at }
        if closes(value.dropFirst(), quote) { return at }
        var j = at + 1
        while j < rows.count, j - at < 200 {
            if closes(Substring(rows[j]), quote) { return j }
            j += 1
        }
        return at
    }

    /// Whether `text` holds the closing `quote` (in double quotes, not one after a backslash).
    private nonisolated static func closes(_ text: Substring, _ quote: Character) -> Bool {
        var escaped = false
        for c in text {
            if escaped { escaped = false; continue }
            if c == "\\" && quote == "\"" { escaped = true; continue }
            if c == quote { return true }
        }
        return false
    }

    /// A value as dotenv reads it: `"a b"` → `a b` (with \n and \" in double quotes), `'x'` → `x`, a trailing
    /// ` # comment` off an unquoted value.
    nonisolated static func unquoted(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard let first = value.first else { return "" }
        if first == "'" || first == "`", let end = value.dropFirst().firstIndex(of: first) {
            return String(value[value.index(after: value.startIndex)..<end])
        }
        if first == "\"" {
            // Escapes read in order, so \\" is a backslash and the end, and \" a quote.
            var out = ""
            var escaped = false
            for c in value.dropFirst() {
                if escaped {
                    out.append(c == "n" ? "\n" : c == "r" ? "\r" : c == "t" ? "\t" : c)
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    return out
                } else {
                    out.append(c)
                }
            }
            return value
        }
        if let hash = value.range(of: " #") { return String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces) }
        return value
    }

    /// `KEY=value` lines pasted at once (Paste .env, or a whole .env pasted into Key): in order, the last of a
    /// repeated key winning. Nil when the text holds none.
    nonisolated static func pasted(_ text: String) -> [(key: String, value: String)]? {
        var out: [(key: String, value: String)] = []
        for entry in entries(text) where isKeyName(entry.key) {
            if let at = out.firstIndex(where: { $0.key == entry.key }) { out.remove(at: at) }
            out.append((entry.key, entry.value))
        }
        return out.isEmpty ? nil : out
    }

    /// A key Coral writes: letters, digits and _, not starting with a digit.
    nonisolated static func isKeyName(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, key.count <= 200 else { return false }
        let letters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_")
        let rest = letters.union(CharacterSet(charactersIn: "0123456789"))
        return letters.contains(first) && key.unicodeScalars.allSatisfy { rest.contains($0) }
    }

    // MARK: Writing keys

    /// A value as it goes in the file: bare when that reads back the same, else in single quotes, else in double
    /// quotes with \\, \" and \n escaped.
    nonisolated static func formatted(_ value: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./:@+,=%~")
        if value.unicodeScalars.allSatisfy({ plain.contains($0) }) { return value }
        if !value.contains("'"), !value.contains("\n"), !value.contains("\r") { return "'\(value)'" }
        // Node's dotenv (Next.js, Vite) turns only \n back in double quotes: a value with no " or \ needs nothing else.
        if !value.contains("\""), !value.contains("\\") {
            return "\"" + value.replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\n") + "\""
        }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
        return "\"\(escaped)\""
    }

    /// `text` with each key set: a line that already sets it gets the new value in place (its `export ` kept), the
    /// others go at the end. Also which keys were new and which changed.
    nonisolated static func setting(_ pairs: [(key: String, value: String)], in text: String)
        -> (text: String, added: [String], changed: [String]) {
        // Split on "\n" alone: a "\r\n" file keeps its "\r" on each row ("\r\n" is one Character, so hasSuffix("\n")
        // would miss it).
        var rows = text.isEmpty ? [] : text.components(separatedBy: "\n")
        if rows.last == "" { rows.removeLast() }
        var added: [String] = [], changed: [String] = []
        for (key, value) in pairs {
            let line = "\(key)=\(formatted(value))"
            let clean = rows.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
            if let at = clean.lastIndex(where: { FileEdits.envKey($0) == key }) {
                // A value over several lines goes whole.
                let end = valueEnd(clean, at: at)
                if end > at { rows.removeSubrange((at + 1)...end) }
                let old = rows[at]
                let cr = old.hasSuffix("\r") ? "\r" : ""
                let exported = old.trimmingCharacters(in: .whitespaces).hasPrefix("export ")
                let new = (exported ? "export " : "") + line + cr
                if new != old {
                    rows[at] = new
                    changed.append(key)
                }
            } else {
                rows.append(line)
                added.append(key)
            }
        }
        return (rows.joined(separator: "\n") + (rows.isEmpty ? "" : "\n"), added, changed)
    }

    // MARK: The keys code reads

    nonisolated private static let readers: [NSRegularExpression] = [
        #"process\.env\.([A-Z_][A-Z0-9_]*)"#,
        #"process\.env\[\s*["'`]([A-Z_][A-Z0-9_]*)["'`]\s*\]"#,
        #"import\.meta\.env\.([A-Z_][A-Z0-9_]*)"#,
        #"Deno\.env\.get\(\s*["']([A-Z_][A-Z0-9_]*)["']"#,
        #"Bun\.env\.([A-Z_][A-Z0-9_]*)"#,
        #"os\.environ\[\s*["']([A-Z_][A-Z0-9_]*)["']\s*\]"#,
        #"os\.environ\.get\(\s*["']([A-Z_][A-Z0-9_]*)["']"#,
        #"(?:os\.)?getenv\(\s*["']([A-Z_][A-Z0-9_]*)["']"#,
        #"ENV\[\s*["']([A-Z_][A-Z0-9_]*)["']\s*\]"#,
        #"ENV\.fetch\(\s*["']([A-Z_][A-Z0-9_]*)["']"#,
        #"os\.Getenv\(\s*"([A-Z_][A-Z0-9_]*)""#,
        #"os\.LookupEnv\(\s*"([A-Z_][A-Z0-9_]*)""#,
        #"env::var\(\s*"([A-Z_][A-Z0-9_]*)""#,
        #"System\.(?:get_env|fetch_env!?)\(\s*"([A-Z_][A-Z0-9_]*)""#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// The keys a source file reads from the environment, in the order they first show.
    nonisolated static func keysRead(_ source: String) -> [String] {
        var out: [String] = []
        let range = NSRange(source.startIndex..., in: source)
        var found: [(Int, String)] = []
        for reader in readers {
            for match in reader.matches(in: source, range: range) where match.numberOfRanges > 1 {
                guard let r = Range(match.range(at: 1), in: source) else { continue }
                found.append((match.range.location, String(source[r])))
            }
        }
        for (_, key) in found.sorted(by: { $0.0 < $1.0 }) where !isSystemKey(key) && !out.contains(key) {
            out.append(key)
        }
        return out
    }

    // MARK: What loads an app's files (EV8)

    /// Frameworks that load `.env.local` and `.env` on their own, by a package they depend on.
    nonisolated static let frameworks: [(package: String, name: String)] = [
        ("next", "Next.js"), ("nuxt", "Nuxt"), ("astro", "Astro"), ("@remix-run/dev", "Remix"),
        ("@sveltejs/kit", "SvelteKit"), ("react-scripts", "Create React App"), ("@react-router/dev", "React Router"),
        ("vite", "Vite"), ("@redwoodjs/core", "RedwoodJS"),
    ]

    nonisolated private static let namedLoaders: [(NSRegularExpression, String)] = [
        (#"--env-file(?:-if-exists)?[= ]["']?([^\s"']+)"#, "node --env-file reads it"),
        (#"dotenv(?:x)?(?:\s+run)?\s+(?:-e|-f|--env-file)\s+["']?([^\s"']+)"#, "dotenv-cli reads it"),
        (#"(?:dotenv\.)?config\(\s*\{\s*path\s*:\s*["'`]([^"'`]+)["'`]"#, "dotenv.config reads it"),
        (#"load_dotenv\(\s*(?:dotenv_path\s*=\s*)?["']([^"']+)["']"#, "load_dotenv reads it"),
        (#"Dotenv\.load\(\s*["']([^"']+)["']"#, "Dotenv.load reads it"),
        (#"godotenv\.Load\(\s*"([^"]+)""#, "godotenv reads it"),
    ].compactMap { pair in (try? NSRegularExpression(pattern: pair.0)).map { ($0, pair.1) } }

    nonisolated private static let plainLoaders: [(NSRegularExpression, String)] = [
        (#"require\(\s*["']dotenv["']\s*\)\.config\(\s*\)|import\s+["']dotenv/config["']|from\s+["']dotenv["']|require\(\s*["']dotenv/config["']\s*\)"#, "dotenv reads it"),
        (#"load_dotenv\(\s*\)"#, "load_dotenv reads it"),
        (#"godotenv\.Load\(\s*\)"#, "godotenv reads it"),
        (#"dotenvy::dotenv\(\)|dotenv::dotenv\(\)"#, "dotenvy reads it"),
    ].compactMap { pair in (try? NSRegularExpression(pattern: pair.0)).map { ($0, pair.1) } }

    nonisolated private static let composeEnvFile = try? NSRegularExpression(
        pattern: #"env_file[ \t]*:[ \t]*(?:\[[ \t]*)?["']?([^\s"'\]\n,]+)|env_file[ \t]*:[ \t]*\n((?:[ \t]*-[ \t]*[^\n]+\n?)+)"#)

    /// What reads an app's env files, from its package.json, Gemfile, compose file and code: the loader's name and
    /// the files (relative to the app's folder) with their reasons, best default first. Empty when nothing tells.
    nonisolated static func loads(packageJSON: String?, gemfile: String?, compose: String?, sources: [String])
        -> (loader: String?, files: [(file: String, reason: String)]) {
        var files: [(file: String, reason: String)] = []
        var loader: String?
        func add(_ file: String, _ reason: String) {
            let clean = file.hasPrefix("./") ? String(file.dropFirst(2)) : file
            // A path above the app ("../.env") is fine while it stays in the project: the scan drops the rest.
            guard !clean.isEmpty, !clean.hasPrefix("/"), !EnvWrites.hasControl(clean),
                  !files.contains(where: { $0.file == clean })
            else { return }
            files.append((clean, reason))
        }
        func scan(_ text: String, _ regexes: [(NSRegularExpression, String)]) -> [(String, String)] {
            var out: [(String, String)] = []
            let range = NSRange(text.startIndex..., in: text)
            for (regex, reason) in regexes {
                for match in regex.matches(in: text, range: range) {
                    if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound,
                       let r = Range(match.range(at: 1), in: text) {
                        out.append((String(text[r]), reason))
                    } else {
                        out.append((".env", reason))
                    }
                }
            }
            return out
        }
        // A file named in a script or the code is what that app reads, whatever else does.
        if let packageJSON, !nestsDeep(packageJSON), let data = packageJSON.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let deps = ["dependencies", "devDependencies"].flatMap { (object[$0] as? [String: Any])?.keys.map { $0 } ?? [] }
            let scripts = (object["scripts"] as? [String: Any])?.values.compactMap { $0 as? String } ?? []
            for (file, reason) in scan(scripts.joined(separator: "\n"), namedLoaders) {
                add(file, reason)
                loader = loader ?? String(reason.dropLast(9))
            }
            if let framework = frameworks.first(where: { deps.contains($0.package) }) {
                loader = loader ?? framework.name
                for file in [".env.local", ".env", ".env.development.local", ".env.development"] {
                    add(file, "\(framework.name) loads it")
                }
            }
        }
        for source in sources {
            for (file, reason) in scan(source, namedLoaders) {
                add(file, reason)
                loader = loader ?? String(reason.dropLast(9))
            }
        }
        for source in sources {
            for (_, reason) in scan(source, plainLoaders) {
                add(".env", reason)
                loader = loader ?? String(reason.dropLast(9))
            }
        }
        if let gemfile, gemfile.contains("dotenv") {
            loader = loader ?? "dotenv"
            add(".env.local", "dotenv loads it")
            add(".env", "dotenv loads it")
        }
        if let compose, let composeEnvFile {
            let range = NSRange(compose.startIndex..., in: compose)
            for match in composeEnvFile.matches(in: compose, range: range) {
                if let r = Range(match.range(at: 1), in: compose) {
                    add(String(compose[r]), "docker compose reads it")
                } else if let r = Range(match.range(at: 2), in: compose) {
                    for item in compose[r].split(separator: "\n") {
                        let file = item.trimmingCharacters(in: .whitespaces).dropFirst()
                            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                        add(file, "docker compose reads it")
                    }
                }
                loader = loader ?? "docker compose"
            }
        }
        return (loader, files)
    }

    /// The files a key can go in for `app` (EV8): what it reads (gitignore-friendly local files first), the other .env
    /// files in its folder, then other apps' files greyed out. When nothing tells what loads it, its own files and a
    /// new .env, "Coral couldn't tell".
    nonisolated static func targets(for app: EnvApp, in scan: EnvScan) -> [EnvTarget] {
        let fm = FileManager.default
        var out: [EnvTarget] = []
        func shown(_ path: String) -> String { relative(path, to: scan.root) }
        func add(_ path: String, _ reason: String, read: Bool) {
            guard !out.contains(where: { $0.path == path }) else { return }
            out.append(EnvTarget(path: path, shown: shown(path), reason: reason, read: read,
                                 exists: fm.fileExists(atPath: path)))
        }
        let own = scan.ownFiles.filter { $0.folder == app.folder }
        if app.reads.isEmpty {
            for file in own.sorted(by: { rank($0.path) < rank($1.path) }) {
                add(file.path, "Coral couldn't tell what reads it", read: true)
            }
            add((app.folder as NSString).appendingPathComponent(".env"), "Coral couldn't tell what reads it", read: true)
        } else {
            // Files that exist come first among the ones it reads: setting a key where the others already are.
            let reads = app.reads.enumerated().sorted { a, b in
                let ea = fm.fileExists(atPath: a.element.path), eb = fm.fileExists(atPath: b.element.path)
                return ea != eb ? ea : rank(a.element.path) != rank(b.element.path)
                    ? rank(a.element.path) < rank(b.element.path) : a.offset < b.offset
            }.map(\.element)
            for read in reads { add(read.path, read.reason, read: true) }
            for file in own {
                let name = (file.path as NSString).lastPathComponent
                add(file.path, name.contains("production") ? "only in production builds"
                    : name.contains("test") ? "only in tests" : "\(app.shown.isEmpty ? "this app" : app.shown) doesn't read it",
                    read: false)
            }
        }
        for file in scan.ownFiles where file.folder != app.folder {
            // The deepest app holding the file is its own.
            let other = scan.apps.filter { $0.folder == file.folder || file.folder.hasPrefix($0.folder + "/") }
                .max { $0.folder.count < $1.folder.count }
            let name = other.map { $0.shown.isEmpty ? "the project's app" : "another app (\($0.shown))" } ?? "another folder"
            add(file.path, name, read: false)
        }
        return out
    }

    /// The lines that mention a loader, each with the two after it (a `config({` split over lines).
    nonisolated static func loaderLines(_ text: String) -> String {
        let rows = text.components(separatedBy: "\n")
        var keep = IndexSet()
        for (i, row) in rows.enumerated() where row.contains("dotenv") || row.contains("env_file") || row.contains("env-file") {
            keep.insert(integersIn: i..<min(i + 3, rows.count))
            if keep.count > 400 { break }
        }
        return keep.map { String(rows[$0].prefix(400)) }.joined(separator: "\n")
    }

    /// JSON nested past 64 levels: never handed to the parser (a hostile package.json).
    nonisolated static func nestsDeep(_ text: String) -> Bool {
        var depth = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "{") {
                depth += 1
                if depth > 64 { return true }
            } else if byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}") {
                depth = max(0, depth - 1)
            }
        }
        return false
    }

    /// What changes when .env files come or go or change: each one's date and size, and each folder that holds one
    /// (a new file there changes its date). Cheap enough to check every few seconds.
    nonisolated static func stamp(_ scan: EnvScan) -> [String: Date] {
        let fm = FileManager.default
        var out: [String: Date] = [:]
        let folders = Set(scan.files.map(\.folder) + scan.apps.map(\.folder) + [scan.root])
        for path in scan.files.map(\.path) + Array(folders) {
            out[path] = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast
        }
        return out
    }

    /// The default target: the first one the app reads.
    nonisolated static func defaultTarget(_ targets: [EnvTarget]) -> EnvTarget? {
        targets.first { $0.read } ?? targets.first
    }

    /// `.env.local` before `.env` before the rest (development first, production last).
    nonisolated static func rank(_ path: String) -> Int {
        let name = (path as NSString).lastPathComponent.lowercased()
        switch name {
        case ".env.local": return 0
        case ".env.development.local": return 1
        case ".env": return 2
        case ".env.development": return 3
        default: return name.contains("production") ? 9 : name.contains("test") ? 8 : 5
        }
    }

    nonisolated static func relative(_ path: String, to root: String) -> String {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : (path as NSString).lastPathComponent
    }

    // MARK: Scanning a project

    /// Walks the project (links not followed, build and dependency folders skipped) for .env files, apps and the
    /// keys their code reads. Run off the main thread.
    nonisolated static func scan(_ root: String) -> EnvScan {
        let fm = FileManager.default
        let rootURL = URL(filePath: root).resolvingSymlinksInPath().standardizedFileURL
        let base = rootURL.path
        var envPaths: [String] = []
        var appFolders: Set<String> = [base]
        var markerFiles: [String: [String: String]] = [:]
        var sources: [String] = []
        var visited = 0
        var partial = false
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        if let walker = fm.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) {
            for case let url as URL in walker {
                visited += 1
                if visited > maxVisited {
                    partial = true
                    break
                }
                let name = url.lastPathComponent
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if walker.level > maxDepth || skippedFolders.contains(name) || (name.hasPrefix(".") && name != ".config") {
                        walker.skipDescendants()
                    }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let path = url.standardizedFileURL.path
                let size = values.fileSize ?? 0
                if EnvWrites.hasControl(url.path) { continue }
                if FileEdits.isEnvFile(name), !name.hasSuffix(".vault"), size <= maxEnvBytes {
                    envPaths.append(path)
                } else if appMarkers.contains(name) || composeFiles.contains(name) {
                    let folder = (path as NSString).deletingLastPathComponent
                    if appMarkers.contains(name) { appFolders.insert(folder) }
                    if size <= maxSourceBytes, let text = try? String(contentsOfFile: path, encoding: .utf8) {
                        markerFiles[folder, default: [:]][composeFiles.contains(name) ? "compose" : name] = text
                    }
                } else if sourceExtensions.contains(url.pathExtension.lowercased()), size <= maxSourceBytes {
                    if sources.count < maxSources { sources.append(path) } else { partial = true }
                }
            }
        }
        func appOf(_ folder: String) -> String {
            var at = folder
            while at.count >= base.count {
                if appFolders.contains(at) { return at }
                let up = (at as NSString).deletingLastPathComponent
                if up == at { break }
                at = up
            }
            return base
        }

        var files: [EnvFile] = []
        for path in envPaths.sorted(by: { a, b in
            let da = a.filter { $0 == "/" }.count, db = b.filter { $0 == "/" }.count
            return da != db ? da < db : rank(a) != rank(b) ? rank(a) < rank(b) : a < b
        }) {
            guard let data = fm.contents(atPath: path), let loaded = FileEdits.load(data) else { continue }
            let name = (path as NSString).lastPathComponent
            files.append(EnvFile(path: path, shown: relative(path, to: base), entries: entries(loaded.text),
                                 template: isTemplate(name)))
        }

        // Keys read, by app, with where they were first seen; and each app's source text for its loaders.
        var read: [String: [(key: String, seen: String)]] = [:]
        var appSources: [String: [String]] = [:]
        for path in sources {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let app = appOf((path as NSString).deletingLastPathComponent)
            let found = keysRead(text)
            // Only the lines near a loader are kept, not whole files: what `loads` reads, at a small size.
            if text.contains("dotenv") || text.contains("env_file") || text.contains("--env-file") {
                appSources[app, default: []].append(loaderLines(text))
            }
            for key in found where !(read[app]?.contains { $0.key == key } ?? false) {
                read[app, default: []].append((key, relative(path, to: base)))
            }
        }
        for file in files where file.template {
            let app = appOf(file.folder)
            for entry in file.entries where !isSystemKey(entry.key) {
                if let at = read[app]?.firstIndex(where: { $0.key == entry.key }) {
                    let seen = read[app]![at].seen
                    if !seen.contains(file.shown) { read[app]![at].seen = seen + " · " + file.shown }
                } else {
                    read[app, default: []].append((entry.key, file.shown))
                }
            }
        }

        var apps: [EnvApp] = []
        for folder in appFolders.sorted() {
            let markers = markerFiles[folder] ?? [:]
            let found = loads(packageJSON: markers["package.json"], gemfile: markers["Gemfile"], compose: markers["compose"],
                              sources: appSources[folder] ?? [])
            var reads: [(path: String, reason: String)] = []
            for (file, reason) in found.files {
                let path = URL(filePath: folder).appending(path: file).standardizedFileURL.path
                guard path.hasPrefix(base + "/") else { continue }
                reads.append((path, reason))
            }
            let shown = folder == base ? "" : relative(folder, to: base) + "/"
            apps.append(EnvApp(folder: folder, shown: shown, loader: found.loader, reads: reads))
        }

        // Needed: read by an app, set by no file of its own folder or a folder above it.
        var needed: [EnvNeed] = []
        for (app, list) in read {
            let loaded = Set(apps.first { $0.folder == app }?.reads.map(\.path) ?? [])
            let set = Set(files.filter { !$0.template && (app == $0.folder || app.hasPrefix($0.folder + "/") || loaded.contains($0.path)) }
                .flatMap { $0.entries.map(\.key) })
            for (key, seen) in list where !set.contains(key) {
                needed.append(EnvNeed(key: key, app: app, seenIn: seen))
            }
        }
        needed.sort { $0.app != $1.app ? $0.app < $1.app : $0.key < $1.key }
        return EnvScan(root: base, files: files, needed: needed, apps: apps, partial: partial)
    }
}
