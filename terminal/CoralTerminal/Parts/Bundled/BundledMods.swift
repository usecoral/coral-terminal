import CoralKit
import CoralParts
import Darwin
import Foundation

/// Coral's own mods (I3, I5; the user, 2026-11-15): integrations that ship inside the app (`Resources/Mods/<id>/`),
/// each off until the person turns it on. They are read from the signed bundle, read-only, and never copied into the
/// person's Parts folder; their provenance (`PartSource.bundled`) is set only here. Nothing about them skips consent:
/// once on, each still needs the consent card and a yes in every project, as any mod does.
///
/// The on/off switch is a seam (`setEnabled(id:on:)`, a row in the `setting` table); the UI that flips it (Settings ›
/// Integrations and a one-time hint for a project with a GitHub remote) is designed in Figma first and not built here.
/// Debug: `-EnableBundledMod github` turns one on for the run, without storing it.
enum BundledMods {
    /// The mods the app ships, by id. Each id is also one `PartFiles.coralsIDs` keeps from the person's folder.
    static let ids = ["github", "coral-servers", "coral-tab-strip"]

    /// Coral's own pieces drawn from a file (P4.6, docs/36 §20): on wherever the runner is, with no switch, and not
    /// listed among the person's mods (the way back is the piece's own right-click, D14). Running servers is the first,
    /// tabs on top's strip the second.
    static let coralsOwn: Set<String> = RunnerLimits.coralsOwn

    static func settingKey(_ id: String) -> String { "mods.bundled.\(id)" }

    /// Where the app keeps them; tests point it at a folder of their own.
    nonisolated(unsafe) static var folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("Mods", isDirectory: true)

    /// Whether the person turned it on (stored), or a Debug run did (`-EnableBundledMod`).
    @MainActor
    static func isEnabled(_ id: String) -> Bool {
        guard ids.contains(id), !coralsOwn.contains(id) else { return false }
        #if DEBUG
        if LaunchArgument.string("EnableBundledMod")?.split(separator: ",").contains(where: { $0 == id }) == true { return true }
        #endif
        if let override = enabledOverride { return override(id) }
        return ((try? TerminalSettings.shared.database?.setting(settingKey(id), as: Bool.self)) ?? nil) ?? false
    }

    /// One of Coral's own pieces, unless a Debug run said to leave it native.
    @MainActor
    static func ownIsOn(_ id: String) -> Bool {
        guard coralsOwn.contains(id) else { return false }
        #if DEBUG
        if id == "coral-servers", LaunchArgument.integer("ServersFromFile") == 0 { return false }
        if id == "coral-tab-strip", LaunchArgument.integer("TabStripFromFile") == 0 { return false }
        #endif
        return true
    }

    /// Tests say which are on here instead of the settings.
    @MainActor static var enabledOverride: ((String) -> Bool)?

    /// Turns a bundled mod on or off, stored in the settings, and has the manager load it or put it away. Off takes its
    /// marks and asks with it; the person's yes and what they answered are kept for the next time it is on.
    @MainActor
    static func setEnabled(id: String, on: Bool, manager: PartsManager = .shared) {
        guard ids.contains(id) else { return }
        try? TerminalSettings.shared.database?.setSetting(on, for: settingKey(id))
        manager.scan()
    }

    /// The bundled mods that are on, as the manager loads them. `coralsOwn`: Coral's own pieces come too (the app's
    /// manager; a test's only when it asks). Debug: `-ServersFromFile 0` leaves Running servers native for the run,
    /// `-TabStripFromFile 0` the tab strip.
    @MainActor
    static func sources(coralsOwn: Bool = false) -> [(id: String, result: Result<PartSource, PartProblem>)] {
        ids.filter { isEnabled($0) || (coralsOwn && ownIsOn($0)) }.map { id in
            do throws(PartProblem) {
                return (id, .success(try read(id)))
            } catch {
                return (id, .failure(error))
            }
        }
    }

    /// What a scan of the person's folder found, with the bundled mods that are on put in: a folder of the person's
    /// with a bundled mod's id never loads (`PartFiles.read` refuses it), and while that mod is on, the bundle's
    /// version is the one with that id.
    static func merge<T>(_ found: [(id: String, result: Result<PartSource, PartProblem>, fingerprint: T)],
                         _ bundled: [(id: String, result: Result<PartSource, PartProblem>)],
                         fingerprint: (Result<PartSource, PartProblem>) -> T) -> [(id: String, result: Result<PartSource, PartProblem>, fingerprint: T)] {
        let ours = Set(bundled.map(\.id))
        return found.filter { !ours.contains($0.id) } + bundled.map { ($0.id, $0.result, fingerprint($0.result)) }
    }

    /// Reads a bundled mod: its `mod.json` (whose id must be this one) and its code, from the app's own folder. No
    /// links, plain files only, the runner's limits; `sample/` and anything else that isn't code is left out.
    static func read(_ id: String) throws(PartProblem) -> PartSource {
        guard ids.contains(id), let base = folder?.appendingPathComponent(id, isDirectory: true) else {
            throw PartProblem("\(id) is not a mod Coral ships")
        }
        let manifestData = try file(base.appendingPathComponent(PartFiles.manifestName), limit: PartFiles.manifestBytes)
        let manifest: PartManifest
        do {
            manifest = try PartManifest.read(manifestData)
        } catch {
            throw PartProblem("\(PartFiles.manifestName) can't be read: \(error)")
        }
        guard manifest.id == id else { throw PartProblem("\(PartFiles.manifestName) says id \"\(manifest.id)\", its folder is \(id)") }
        var source = PartSource(manifest: manifest, manifestData: manifestData, files: [:])
        source.bundled = true
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        var bytes = 0
        for name in names.sorted() where PartModules.codeEndings.contains(where: name.hasSuffix) && !name.hasPrefix(".") {
            let data = try file(base.appendingPathComponent(name), limit: RunnerLimits.sourceBytes)
            bytes += data.count
            guard bytes <= RunnerLimits.sourceBytes, source.files.count < RunnerLimits.files,
                  let text = String(data: data, encoding: .utf8) else { throw PartProblem("\(name) can't be read") }
            source.files[name] = text
        }
        guard PartSource.entries.contains(where: { source.files[$0] != nil }) else { throw PartProblem("view.tsx or view.js is missing") }
        return source
    }

    private static func file(_ url: URL, limit: Int) throws(PartProblem) -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PartProblem("\(url.lastPathComponent) is missing") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else {
            throw PartProblem("\(url.lastPathComponent) is not a plain file of at most \(limit / 1024) KB")
        }
        guard let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(), data.count <= limit else {
            throw PartProblem("\(url.lastPathComponent) can't be read")
        }
        return data
    }
}
