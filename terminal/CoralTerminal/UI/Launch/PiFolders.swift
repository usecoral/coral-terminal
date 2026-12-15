import Foundation
import os

/// Where pi (pi.dev) keeps its files on this Mac, as pi 1.10 picks them (checked 2026-12-15): its folder is
/// `PI_CODING_AGENT_DIR` or `~/.pi/agent`; its sessions go in `PI_CODING_AGENT_SESSION_DIR`, else the `sessionDir` of
/// the project's `.pi/settings.json` or of its own `settings.json` (relative to the working folder), each with the
/// session files right inside, else `<its folder>/sessions`, one folder per working folder. The variables come from
/// the login shell (pi runs in one) and the app's own environment.
enum PiFolders {
    static let variables: Set<String> = ["PI_CODING_AGENT_DIR", "PI_CODING_AGENT_SESSION_DIR"]

    private static let login = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    /// The login shell's values (`InstalledAgents.loginEnvironment`), read with the agents.
    static func setLoginEnvironment(_ values: [String: String]) {
        login.withLock { $0 = values.filter { variables.contains($0.key) } }
    }

    /// pi's variables: the login shell's, else the app's own.
    static func environment(app: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        app.filter { variables.contains($0.key) }.merging(login.withLock { $0 }) { _, login in login }
    }

    /// An absolute path from a variable or a setting: "~/" (or "~") is the home folder, as pi expands it.
    static func path(_ value: String?, home: URL) -> String? {
        guard var value, !value.isEmpty, !value.contains(where: \.isNewline) else { return nil }
        if value == "~" || value.hasPrefix("~/") { value = home.path + value.dropFirst() }
        return value
    }

    /// pi's own folder.
    static func agentDirectory(environment: [String: String],
                               home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        if let dir = path(environment["PI_CODING_AGENT_DIR"], home: home), dir.hasPrefix("/") {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return home.appendingPathComponent(".pi/agent", isDirectory: true)
    }

    /// One place pi may keep sessions: `flat` when the files sit right inside, else one folder per working folder.
    struct Root: Equatable {
        var url: URL
        var flat: Bool
    }

    /// Where a session of `folder` (the working folder) may be, in the order pi picks: its override first.
    static func sessionRoots(folder: String?, environment: [String: String], home: URL) -> [Root] {
        var roots: [Root] = []
        func add(_ url: URL, flat: Bool) {
            let url = url.standardizedFileURL
            if !roots.contains(where: { $0.url == url }) { roots.append(Root(url: url, flat: flat)) }
        }
        if let dir = path(environment["PI_CODING_AGENT_SESSION_DIR"], home: home), dir.hasPrefix("/") {
            add(URL(fileURLWithPath: dir), flat: true)
        }
        let agent = agentDirectory(environment: environment, home: home)
        let settings = [folder.map { URL(fileURLWithPath: $0).appendingPathComponent(".pi/settings.json") },
                        agent.appendingPathComponent("settings.json")].compactMap { $0 }
        for file in settings {
            guard let dir = path(sessionDir(in: file), home: home) else { continue }
            if dir.hasPrefix("/") { add(URL(fileURLWithPath: dir), flat: true) }
            else if let folder, folder.hasPrefix("/") { add(URL(fileURLWithPath: folder).appendingPathComponent(dir), flat: true) }
        }
        add(agent.appendingPathComponent("sessions", isDirectory: true), flat: false)
        add(home.appendingPathComponent(".pi/agent/sessions", isDirectory: true), flat: false)
        return roots
    }

    /// A settings file's `sessionDir`. Only a small regular file is read (a repo's own `.pi/settings.json` may be a
    /// link to anything).
    static func sessionDir(in file: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? Int ?? .max) <= 64 * 1024,
              let data = FileManager.default.contents(atPath: file.path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return object["sessionDir"] as? String
    }
}
