import Foundation

/// What Settings pages read about the data Coral Terminal keeps on this Mac (P0.1, `docs/36` §5), without naming
/// the database. `TerminalSettings` is the one implementation; changes go through `PrivacyActions`.
@MainActor
protocol StoredReading: AnyObject {
    /// Tabs in Recently closed, nil when the database can't be read.
    func closedTabCount() -> Int?
    /// Commands kept for suggestions (T1.9), nil when the database can't be read.
    func shellCommandCount() -> Int?
    /// When the newest daily or event snapshot of the app's file was made. Nil when there is none, or when this
    /// isn't the app's file (the in-memory stand-in, tests), so nothing reads the real folder for it.
    func newestSnapshot() -> Date?
}

extension TerminalSettings: StoredReading {
    func closedTabCount() -> Int? { try? database?.closedTabCount() }

    func shellCommandCount() -> Int? { try? database?.shellCommandCount() }

    func newestSnapshot() -> Date? {
        let file = PrivacyActions.appFile
        guard database?.writer.path == file.path else { return nil }
        return TerminalDatabase.newestSnapshot(for: file)
    }
}
