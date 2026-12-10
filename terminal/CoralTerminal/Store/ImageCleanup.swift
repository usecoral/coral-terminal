import Foundation
import GRDB

// When pasted images (T5.7) go: with their tab, once it is neither open nor in Recently closed. Closing a tab
// alone deletes nothing: it can still come back from there.

extension PastedImageStore {
    /// Whether `database` is the app's own file, the one whose tabs the app's images belong to. One in memory
    /// (tests, a settings file that didn't open) or another file (`-SampleDatabase`) knows none of those tabs, so
    /// nothing may be deleted by what it holds.
    nonisolated static func isAppDatabase(_ database: TerminalDatabase) -> Bool {
        guard let path = (database.writer as? DatabasePool)?.path else { return false }
        let own = TerminalDatabase.appFileURL.standardizedFileURL.path
        return URL(fileURLWithPath: path).standardizedFileURL.path == own
    }

    /// The tabs whose images stay: every one that is open or in Recently closed, by the app's own database. nil
    /// when `database` isn't that (`isAppDatabase`) or can't be read.
    nonisolated static func keptTabs(in database: TerminalDatabase) -> Set<String>? {
        guard isAppDatabase(database) else { return nil }
        return try? database.knownTabIDs()
    }

    /// Deletes the app's images of tabs that are gone for good: not in `kept` (`keptTabs`) and not open in a
    /// window now (a tab made a moment ago, a sample window's).
    static func sweepApp(keeping kept: Set<String>) {
        let open = WorkspaceWindowController.all.flatMap { $0.model.tabs.map(\.id) }
        app.sweep(keeping: kept.union(open))
        // A Quick Look panel that shows one of them drops it.
        ImageQuickLook.prune()
    }

    /// `sweepApp(keeping:)` by what `database` holds now. Nothing when it isn't the app's own.
    static func sweepApp(by database: TerminalDatabase) {
        guard let kept = keptTabs(in: database) else { return }
        sweepApp(keeping: kept)
    }
}
