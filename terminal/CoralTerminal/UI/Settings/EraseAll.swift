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

    /// Deletes those items (not the folder itself) and the app's UserDefaults domain, skipping any paths in
    /// `excluding`. Returns the paths it could not delete. A missing folder has nothing to delete.
    static func erase(
        folder: URL,
        defaults: UserDefaults,
        domain: String,
        excluding: Set<String> = []
    ) -> [URL] {
        var failed: [URL] = []
        if FileManager.default.fileExists(atPath: folder.path) {
            do {
                for item in try items(in: folder) {
                    if !excluding.isEmpty {
                        let stdPath = item.standardizedFileURL.path
                        let symPath = item.resolvingSymlinksInPath().standardizedFileURL.path
                        if excluding.contains(stdPath) || excluding.contains(symPath) {
                            continue
                        }
                    }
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

    #if CORAL_MEMORY
    /// Deletes Coral Memory's folder (`~/Library/Application Support/Coral/Memory` or tagged dev root), stopping any
    /// active worker and removing Antigravity's `"coral-memory"` entries first (`MEM4.1`). Returns any path that could
    /// not be deleted. Never follows a symlink at `root` or its immediate parent directory.
    static func eraseMemory(
        root: URL = MemoryExtension.defaultRootURL(),
        binary: URL? = nil
    ) async -> [URL] {
        try? AgentHooks.default.removeAntigravityMemory()
        let parent = root.deletingLastPathComponent()
        let parentSafe: Bool
        do {
            parentSafe = try SecureFiles.checkFolderIfPresent(parent)
        } catch {
            return [root]
        }
        guard parentSafe else {
            _ = await MemoryExtension.reloadAndRefresh(root: root)
            return []
        }

        let me = getuid()
        var st = stat()
        guard lstat(root.path, &st) == 0 else {
            if errno == ENOENT {
                _ = await MemoryExtension.reloadAndRefresh(root: root)
                return []
            }
            return [root]
        }
        guard st.st_uid == me else { return [root] }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            let unlinked = unlink(root.path) == 0
            _ = await MemoryExtension.reloadAndRefresh(root: root)
            return unlinked ? [] : [root]
        }

        _ = await MemoryExtension.runControl(["delete-all"], root: root, binary: binary)

        if lstat(root.path, &st) == 0 {
            guard st.st_uid == me else { return [root] }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                let unlinked = unlink(root.path) == 0
                _ = await MemoryExtension.reloadAndRefresh(root: root)
                return unlinked ? [] : [root]
            }
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                return [root]
            }
        }
        _ = await MemoryExtension.reloadAndRefresh(root: root)
        return []
    }
    #endif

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
