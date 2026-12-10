import AppKit
import Foundation

/// Everything Coral Terminal keeps on this Mac, and erasing it (Privacy, user 2026-10-28). Only the app's own
/// folder (shell-file copies in `backups` too, since they can hold secrets; user 2026-11-10), its start files in
/// ~/.coral/start and its UserDefaults: never the agents' folders (~/.claude, ~/.codex, ~/.config/opencode,
/// ~/.copilot), the rest of ~/.coral (worktrees hold the person's code) or the shell startup file.
enum EraseAll {
    /// The launch argument a run started by Erase gets.
    static let eraseArgument = "CoralTerminalAfterErase"

    /// At launch, before anything reads them: a run started by Erase clears the app's preferences again. Only
    /// the preferences: the files were erased before the restart, and nothing is running yet to need clearing.
    static func clearAfterErase(defaults: UserDefaults = .standard) {
        guard defaults.volatileDomain(forName: UserDefaults.argumentDomain)[eraseArgument] != nil,
              let domain = Bundle.main.bundleIdentifier else { return }
        defaults.removePersistentDomain(forName: domain)
    }

    /// The paths to delete inside `folder` (the app's folder): every item in it. Never follows a symlink out of
    /// the folder: a symlinked item is unlinked itself, not its target.
    static func items(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])
    }

    /// Deletes those items (not the folder itself) and the app's UserDefaults domain. Returns the paths it could
    /// not delete. A missing folder has nothing to delete.
    static func erase(folder: URL, defaults: UserDefaults, domain: String) -> [URL] {
        var failed: [URL] = []
        if FileManager.default.fileExists(atPath: folder.path) {
            do {
                for item in try items(in: folder) {
                    // removeItem unlinks a symlink itself; it never deletes what the link points at.
                    do { try FileManager.default.removeItem(at: item) } catch { failed.append(item) }
                }
            } catch {
                failed.append(folder)
            }
        }
        defaults.removePersistentDomain(forName: domain)
        return failed
    }

    /// Opens a new copy of the app half a second from now, then quits this one. Erase and Restore use it so the
    /// app starts fresh on its new files.
    @MainActor
    static func relaunch(afterErase: Bool = false) {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is an argument ($0), never part of the script. After Erase the new run clears the app's
        // preferences once more (`clearAfterErase`): this run may write some back as its windows close.
        let script = afterErase
            ? "sleep 0.5; /usr/bin/open -n \"$0\" --args -\(eraseArgument) YES"
            : "sleep 0.5; /usr/bin/open -n \"$0\""
        shell.arguments = ["-c", script, Bundle.main.bundlePath]
        do { try shell.run() } catch {
            // Can't reopen it: quitting still leaves fresh files for the next launch.
        }
        NSApp.terminate(nil)
    }
}
