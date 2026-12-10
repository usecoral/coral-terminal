import Darwin
import Foundation

/// Where SQL runs (Figma SQ3).
nonisolated enum SQLTarget: Codable, Equatable, Sendable {
    /// `supabase start` on this Mac, at its database port.
    case local(port: Int)
    case branch(ref: String, name: String, parent: String, parentName: String)
    case project(ref: String, name: String, production: Bool)

    /// "Production · vesta-app", as the pane's head says it.
    var label: String {
        switch self {
        case .local(let port): "Local · \(String(port))"
        case .branch(_, let name, _, _): "Preview · \(name)"
        case .project(_, let name, let production): production ? "Production · \(name)" : "Project · \(name)"
        }
    }

    /// "Production", "Local": in a sentence.
    var short: String {
        switch self {
        case .local: "Local"
        case .branch: "Preview"
        case .project(_, let name, let production): production ? "Production" : "project \(name)"
        }
    }

    /// What the agent is told: the kind only. A name is someone else's text.
    var kind: String {
        switch self {
        case .local: "Local"
        case .branch: "a preview branch"
        case .project(_, _, let production): production ? "Production" : "a hosted project"
        }
    }

    var isProduction: Bool {
        if case .project(_, _, true) = self { return true }
        return false
    }

    /// The hosted project it is, or is a branch of.
    var project: (ref: String, name: String)? {
        switch self {
        case .local: nil
        case .branch(_, _, let parent, let parentName): (parent, parentName)
        case .project(let ref, let name, _): (ref, name)
        }
    }
}

nonisolated struct SQLProject: Equatable, Sendable, Identifiable {
    let ref: String
    let name: String
    var id: String { ref }
}

nonisolated struct SQLBranch: Equatable, Sendable, Identifiable {
    /// Its own database's ref.
    let ref: String
    let name: String
    let ready: Bool
    var id: String { ref }
}

nonisolated struct SQLRows: Equatable, Sendable {
    /// At most this many show.
    static let shownLimit = 1000
    let columns: [String]
    /// nil: null.
    let rows: [[String?]]
    /// How many came back, shown or not.
    let total: Int
    /// Columns of one name came back as one.
    var merged = false
}

nonisolated enum SQLProblem: Error, Equatable, Sendable {
    case notInstalled
    case notSignedIn
    /// A `supabase` this build hasn't been checked with.
    case version(String)
    /// Postgres or the command refused: its words, and the line (1-based) when it names one.
    case failed(String, line: Int?)
    /// No answer in time, or one too large: it may have run.
    case unknown(String)
}

/// Runs SQL through the `supabase` command already signed in on this Mac (T5.5, T5.6). Coral never reads its token.
/// The SQL goes in a private file, not the command line, which other programs can list. Only the pane's Run gets here.
nonisolated enum SQLRunner {
    /// The majors checked against a real project (2.115.0 and 3.4.0). A later one waits for its own check.
    static let checkedMajors: Set<Int> = [2, 3]
    static let runTimeout: Duration = .seconds(300)
    static let outputCap = 16 * 1024 * 1024

    static func binary() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for dir in ConnectionsReader.defaultBinDirs(home: home) {
            let url = dir.appendingPathComponent("supabase")
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
               FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    /// The command and its major version, once that is one that was checked.
    static func ready() async throws(SQLProblem) -> (url: URL, major: Int) {
        guard let binary = binary() else { throw .notInstalled }
        guard let said = await ConnectionsReader.runCLI(binary, ["--version"], .seconds(10)) else {
            throw .failed("The supabase command didn't answer.", line: nil)
        }
        guard let version = version(in: said.out), let major = Int(version.prefix { $0 != "." }),
              checkedMajors.contains(major) else {
            throw .version(version(in: said.out) ?? "unknown")
        }
        return (binary, major)
    }

    /// A hosted project by its ref: 3 has one flag for every remote, and wants its value after "=".
    static func place(_ ref: String, major: Int) -> [String] {
        major >= 3 ? ["--remote=\(ref)"] : ["--project-ref", ref]
    }

    static func version(in text: String) -> String? {
        text.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression).map { String(text[$0]) }
    }

    /// A project's or branch's ref: twenty lowercase letters or digits. Anything else never reaches a command.
    static func isRef(_ ref: String) -> Bool {
        ref.range(of: #"^[a-z0-9]{20}\z"#, options: .regularExpression) != nil
    }

    static func isBranchName(_ name: String) -> Bool {
        name.count <= 60 && name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._/-]*\z"#, options: .regularExpression) != nil
    }

    /// A branch name from a git branch: what `isBranchName` takes.
    static func branchName(from git: String?) -> String {
        let kept = (git ?? "").map { $0.isASCII && ($0.isLetter || $0.isNumber || "._/-".contains($0)) ? $0 : "-" }
        let name = String(String(kept).drop { "._/-".contains($0) }.prefix(60))
        return isBranchName(name) && name != "main" && name != "master" ? name : "coral-preview"
    }

    /// A name from outside, for one line of text: no line breaks, nothing that draws nothing or reorders.
    static func clean(_ name: String) -> String {
        let kept = name.unicodeScalars.filter {
            ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }
        return String(String(String.UnicodeScalarView(kept)).prefix(60))
    }

    // MARK: Lists

    static func projects() async throws(SQLProblem) -> [SQLProject] {
        let result = try await ask { _ in ["projects", "list", "-o", "json"] }
        let found = objects(result.out).compactMap { item -> SQLProject? in
            guard let ref = (item["ref"] ?? item["id"]) as? String, isRef(ref) else { return nil }
            return SQLProject(ref: ref, name: clean(item["name"] as? String ?? ref))
        }
        // Two of one name are told apart by their refs.
        return found.map { project in
            found.filter { $0.name == project.name }.count > 1
                ? SQLProject(ref: project.ref, name: "\(project.name) (\(project.ref.prefix(6)))") : project
        }
    }

    /// The project's preview branches, its main one left out.
    static func branches(of ref: String) async throws(SQLProblem) -> [SQLBranch] {
        guard isRef(ref) else { return [] }
        return branches(in: try await ask { ["branches", "list", "-o", "json"] + place(ref, major: $0) }.out)
    }

    static func branches(in json: String) -> [SQLBranch] {
        objects(json).compactMap { item in
            guard item["is_default"] as? Bool != true, let ref = item["project_ref"] as? String, isRef(ref),
                  let name = item["name"] as? String else { return nil }
            let status = item["status"] as? String ?? ""
            let ready = ["FUNCTIONS_DEPLOYED", "MIGRATIONS_PASSED", "ACTIVE_HEALTHY"].contains(status)
            return SQLBranch(ref: ref, name: clean(name), ready: ready)
        }
    }

    /// A new preview branch. Supabase bills for it: only after the person said yes.
    static func makeBranch(_ name: String, of ref: String) async throws(SQLProblem) {
        guard isRef(ref), isBranchName(name) else { throw .failed("That branch name won't do.", line: nil) }
        _ = try await ask(timeout: .seconds(60)) { ["branches", "create", name, "-o", "json", "--yes"] + place(ref, major: $0) }
    }

    private static func ask(timeout: Duration = .seconds(20),
                            _ arguments: (Int) -> [String]) async throws(SQLProblem) -> CLIResult {
        let binary = try await ready()
        guard let result = await ConnectionsReader.runCLI(binary.url, arguments(binary.major), timeout) else {
            throw .unknown("Supabase didn't answer.")
        }
        guard result.status == 0 else { throw problem(result.err + "\n" + result.out) }
        return result
    }

    // MARK: Local

    /// The port `[db] port` in the folder's supabase/config.toml names, else Supabase's own.
    static func localPort(folder: String?) -> Int {
        guard let folder, let text = CodeFiles.read(folder + "/supabase/config.toml") else { return 54322 }
        return localPort(config: text)
    }

    static func localPort(config: String) -> Int {
        var section = ""
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                section = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            } else if section == "[db]", line.range(of: #"^port\s*=\s*\d+"#, options: .regularExpression) != nil,
                      let port = Int(line.drop { !$0.isNumber }.prefix { $0.isNumber }), (1024...65535).contains(port) {
                return port
            }
        }
        return 54322
    }

    /// Whether something listens there on this Mac.
    static func isListening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    // MARK: Run

    /// The command's words for a run. `--yes`: the person pressed Run on this target; the command must not wait for an
    /// answer it can't get. Nil for a target that isn't well formed.
    static func arguments(_ target: SQLTarget, file: String, major: Int) -> [String]? {
        let place: [String]
        switch target {
        case .local(let port):
            guard (1024...65535).contains(port) else { return nil }
            // Supabase's fixed local login; never a folder's own config, which could point elsewhere.
            let url = "postgresql://postgres:postgres@127.0.0.1:\(port)/postgres"
            place = major >= 3 ? ["--remote=\(url)"] : ["--db-url", url]
        case .branch(let ref, _, _, _), .project(let ref, _, _):
            guard isRef(ref) else { return nil }
            place = (major >= 3 ? [] : ["--linked"]) + Self.place(ref, major: major)
        }
        return ["db", "query", "--file", file, "-o", "json", "--yes"] + place
    }

    static func run(_ sql: String, on target: SQLTarget) async throws(SQLProblem) -> SQLRows {
        let binary = try await ready()
        let folder = FileManager.default.temporaryDirectory.appending(path: "coral-sql-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "query.sql")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: file.path, contents: Data(sql.utf8),
                                                 attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            throw .failed("Coral couldn't write the SQL to a private file.", line: nil)
        }
        guard let arguments = arguments(target, file: file.path, major: binary.major) else { throw .failed("Choose a database again.", line: nil) }
        guard let result = await ConnectionsReader.runCLI(binary.url, arguments, runTimeout, environment: [:], cap: outputCap)
        else { throw .unknown("No answer in 5 minutes. It may still be running. Check before you run it again.") }
        guard result.status == 0 else { throw problem(result.err + "\n" + result.out, ran: true) }
        guard !result.outCut else { throw .unknown("It ran, but the rows are too large to show. Add a limit.") }
        guard let rows = rows(result.out, order: SQLScan.columns(sql)) else {
            throw .unknown("It ran, but Coral couldn't read the rows.")
        }
        return rows
    }

    /// The rows: an array, or the object the command gives when it thinks an agent reads it.
    static func rows(_ json: String, order: [String]?) -> SQLRows? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        // A statement with nothing to give back.
        if trimmed.isEmpty || trimmed == "null" { return SQLRows(columns: [], rows: [], total: 0) }
        guard let value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else { return nil }
        let list: [Any]
        if let array = value as? [Any] {
            list = array
        } else if let object = value as? [String: Any], object["rows"] is NSNull || object["rows"] is [Any] {
            list = object["rows"] as? [Any] ?? []
        } else {
            return nil
        }
        let records = list.compactMap { $0 as? [String: Any] }
        guard records.count == list.count else { return nil }
        var columns = Set(records.flatMap(\.keys)).sorted()
        if let order, Set(order) == Set(columns), order.count == columns.count { columns = order }
        let rows = records.prefix(SQLRows.shownLimit).map { record in columns.map { text(record[$0]) } }
        return SQLRows(columns: columns, rows: Array(rows), total: records.count,
                       merged: order.map { Set($0).count != $0.count } ?? false)
    }

    private static func text(_ value: Any?) -> String? {
        switch value {
        case nil, is NSNull: return nil
        case let string as String: return string
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return number.stringValue
        case let other?:
            return (try? JSONSerialization.data(withJSONObject: other, options: [.sortedKeys, .withoutEscapingSlashes]))
                .map { String(decoding: $0, as: UTF8.self) }
        }
    }

    private static func objects(_ json: String) -> [[String: Any]] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []
    }

    // MARK: What went wrong

    /// Postgres' own words out of what the command printed.
    /// `ran`: SQL went out, so a failure that isn't Postgres' or a plain refusal leaves it unknown.
    static func problem(_ output: String, ran: Bool = false) -> SQLProblem {
        var text = output.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        let status = text.range(of: "unexpected status [0-9]{3}", options: .regularExpression).map { String(text[$0].suffix(3)) }
        if let brace = text.range(of: "status [0-9]+: \\{", options: .regularExpression) {
            let json = text[text.index(before: brace.upperBound)...].prefix { !$0.isNewline }
            if let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
               let message = object["message"] as? String {
                text = message
            }
        }
        text = text.replacingOccurrences(of: "Failed to run sql query: ", with: "")
        let noise = ["Target: ", "Confirmed by --yes", "Warning: --", "Initialising login role", "Connecting to ", "A new version of Supabase CLI", "We recommend updating",
                     "Try rerunning the command with --debug"]
        let lines = text.components(separatedBy: "\n").filter { line in !noise.contains { line.hasPrefix($0) } }
        let said = String(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        let postgres = said.range(of: "ERROR:|SQLSTATE", options: .regularExpression) != nil
        let lower = said.lowercased()
        // Never from a database's own words.
        if !postgres, status == "401" || lower.contains("access token not provided") || lower.contains("invalid access token")
            || lower.contains("supabase login") {
            return .notSignedIn
        }
        if ran, !postgres, !["400", "403", "404", "429"].contains(status ?? ""), !lower.contains("failed to connect") {
            return .unknown((said.isEmpty ? "The supabase command failed." : said) + "\nIt may have run. Check before you run it again.")
        }
        var line: Int?
        if let found = said.range(of: #"LINE \d+:"#, options: .regularExpression) {
            line = Int(said[found].filter(\.isNumber))
        }
        return .failed(said.isEmpty ? "The supabase command failed." : said, line: line)
    }
}
