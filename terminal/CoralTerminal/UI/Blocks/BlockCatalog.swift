import CoralParts
import Foundation

/// F.6 (docs/36 §9.2): Coral's blocks, the starting kit that new panels, and later Parts, are built from. Each one is
/// lifted from a view the window already had (not a new design) and takes plain values and view content: no model,
/// no actions, no window state, so a data source or a Part can fill it. No trust surface is drawn with one (`UI/Trust`
/// draws its own), so a block can't pass for an ask or a consent. Rule from here on: a new panel (T5.3, T5.6, T6.4) is
/// a tree of blocks fed by data sources, and a look two panels share becomes a block here first.
enum CoralBlock: String, CaseIterable, Sendable {
    case stat, listRow, agentRow, code, banner, emptyState
    // P0.4: screens 3 and 11 as trees (`BlockTree`).
    case header, note, markdown, codeFile, codeRow, keyHints
    // P4.6 (b): Running servers drawn from Coral's own file, its row, filter, buttons and groups as blocks.
    case menuRow, filterChip, smallButton, projectTitle
    // P4.6 (b): the tab strip (tabs on top) drawn from Coral's own file: its tabs and its buttons, with the live window.
    case stripTabs, stripButton
    // P3.10 (Figma B3): what the drawing test's gallery mods kept drawing by hand.
    case statusCard, headline, rankedRow

    /// The blocks a person presses: drawn from their node, never a `BlockValue` (a panel of Coral's own draws them
    /// with its own actions).
    static let controls: Set<CoralBlock> = Set(allCases.filter { CoralBlocks.pressable.contains($0.name) })
    /// The blocks drawn for mods first, from an approved Figma design (P3.10, B3), not lifted from a view the window had.
    static let drawnForMods: Set<CoralBlock> = [.statusCard, .headline, .rankedRow]
    /// Coral's own tab strip's blocks: drawn only by the strip, from its live window (`TabStrip.pieces`).
    static let strip: Set<CoralBlock> = [.stripTabs, .stripButton]

    /// The name a layout or a Part uses, in the layout's `coral/…` space.
    var name: String {
        switch self {
        case .stat: "coral/stat"
        case .listRow: "coral/list-row"
        case .agentRow: "coral/agent-row"
        case .code: "coral/code"
        case .banner: "coral/banner"
        case .emptyState: "coral/empty-state"
        case .header: "coral/header"
        case .note: "coral/note"
        case .markdown: "coral/markdown"
        case .codeFile: "coral/code-file"
        case .codeRow: "coral/code-row"
        case .keyHints: "coral/key-hints"
        case .menuRow: "coral/menu-row"
        case .filterChip: "coral/filter-chip"
        case .smallButton: "coral/small-button"
        case .projectTitle: "coral/project-title"
        case .stripTabs: "coral/strip-tabs"
        case .stripButton: "coral/strip-button"
        case .statusCard: "coral/status-card"
        case .headline: "coral/headline"
        case .rankedRow: "coral/ranked-row"
        }
    }

    /// The view that draws it, in `UI/Blocks`.
    var view: String {
        switch self {
        case .stat: "StatBlock"
        case .listRow: "ListRowBlock"
        case .agentRow: "AgentRowBlock"
        case .code: "CodeBlock"
        case .banner: "BannerBlock"
        case .emptyState: "EmptyStateBlock"
        case .header: "HeaderBlock"
        case .note: "NoteBlock"
        case .markdown: "MarkdownBlock"
        case .codeFile: "CodeFileBlock"
        case .codeRow: "CodeRowBlock"
        case .keyHints: "KeyHintsBlock"
        case .menuRow: "MenuRowBlock"
        case .filterChip: "FilterChipBlock"
        case .smallButton: "SmallButtonBlock"
        case .projectTitle: "ProjectTitleBlock"
        case .stripTabs: "StripTabsBlock"
        case .stripButton: "StripButtonBlock"
        case .statusCard: "StatusCardBlock"
        case .headline: "HeadlineBlock"
        case .rankedRow: "RankedRowBlock"
        }
    }

    /// What it shows, in one line: the shared catalog's words (`CoralBlocks`), which the guide and the iPhone read too.
    var summary: String { CoralBlocks.catalog.block(name)?.summary ?? "" }

    /// The views that draw with it: where it was taken from (Code: the Chat face's code block, used as is by a
    /// reply's list items).
    var takenFrom: [String] {
        switch self {
        case .stat: ["StatusLine"]
        case .listRow: ["ServerRow"]
        case .agentRow: ["NeedsMenu"]
        case .code: ["ReplyList"]
        case .banner: ["StartBanner"]
        case .emptyState: ["ChatEmpty", "FilePane"]
        case .header: ["NeedsMenu", "ServersMenu"]
        case .note: ["NeedsMenu", "AllCodePanel"]
        case .markdown: ["FilePane"]
        case .codeFile: ["FilePane"]
        case .codeRow: ["AllCodePanel"]
        case .keyHints: ["AllCodePanel"]
        case .menuRow: ["MenuRow"]
        case .filterChip: ["ServersMenu"]
        case .smallButton: ["ServerRow"]
        case .projectTitle: ["ServersMenu"]
        case .stripTabs, .stripButton: ["TabStrip"]
        // New, not lifted: drawn for mods first (Figma B3).
        case .statusCard, .headline, .rankedRow: []
        }
    }
}
