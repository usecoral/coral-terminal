import Foundation

/// S.2: the surfaces whose task isn't done yet. A Release build leaves them out, so it shows nothing fake or dead; a
/// Debug build keeps them for building and screenshots, and `-CheckpointBuild 1` shows it as Release does. When a
/// task lands, delete its case: the compiler then finds every place that hid it.
enum Unfinished: CaseIterable, Sendable {
    /// The inspector's Running and iPhone rows.
    case inspectorRows
    /// Attach in the composers.
    case attach
    /// Sessions in search (⇧⌘F).
    case sessionSearch
    /// Save as recipe (R.6).
    case recipe
    /// Settings › General › On launch: nothing remembers the last project yet.
    case onLaunch
    /// Settings › General › Ask for a name and group: new tabs never ask yet.
    case nameAndGroup

    nonisolated static func shows(_ surface: Unfinished) -> Bool { !hidden }

    /// What ⇧⌘F searches, for the top bar's field and the shortcut list.
    nonisolated static var searchTitle: String {
        shows(.sessionSearch) ? "Search every session" : "Search tabs and projects"
    }

    /// True in Release; in Debug only with `-CheckpointBuild 1`.
    nonisolated static let hidden: Bool = {
        #if DEBUG
        LaunchArgument.integer("CheckpointBuild") == 1
        #else
        true
        #endif
    }()
}
