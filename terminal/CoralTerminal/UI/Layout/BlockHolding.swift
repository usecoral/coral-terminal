import Foundation

/// Which tab each agent's or Terminal's block holds (L12, docs/36 §10.14), and which tab of the canvas a block holds
/// in its place. Pure, so the rules are tested.
///
/// One tab, one place: a terminal is one live screen, and an agent's ask card lives in its tab's face, so a second
/// copy would be a second card for one question (decided 2026-11-14). When a block's tab is on the canvas the canvas
/// keeps it and the block says so, until the person moves it into the block (Show here); then the canvas says so.
struct BlockHolding: Equatable {
    enum Shows: Equatable {
        /// The tab, live.
        case tab(String)
        /// The tab is on the canvas: the block says so. `movable`: a tab on its own, which Show here brings over
        /// (a side of a pair stays with its pair).
        case onCanvas(String, movable: Bool)
        /// Nothing to hold: no agent yet, no Terminal of that title, `"none"`, or another block holds it.
        case nothing
    }

    /// What each block shows, by its key (`LayoutFrames.Holder.key`).
    private(set) var shows: [String: Shows] = [:]
    /// The canvas's tab that a block holds instead (Show here): the canvas says where it is.
    private(set) var lent: String?

    static let none = BlockHolding()

    /// A tab as the rules read it.
    struct Candidate: Equatable {
        var id: String
        var isAgent: Bool
        var title: String
    }

    /// - holders: the blocks that show, in reading order.
    /// - tabs: the tabs of the list on screen, in its order.
    /// - canvas: the tabs the canvas shows (one, or a pair's two); empty while it shows Home, Connections or a mod.
    /// - open: the canvas's open tab.
    /// - pick: the agent picked in a list (`agent.focus`, `agent.next`).
    /// - moved: the canvas's tab that Show here moved into a block.
    static func solve(holders: [(key: String, element: LayoutElement)], tabs: [Candidate], canvas: [String], open: String?,
                      pick: String?, moved: String?) -> BlockHolding {
        var holding = BlockHolding()
        var taken: Set<String> = []
        var agentHeld = false
        for holder in holders {
            let wanted: String?
            switch holder.element {
            case .agent:
                // herdr's own order: the agent picked, else the open tab's, else the first. Only the first agent block
                // on screen holds it: herdr's next ones show the same agent, a second copy here.
                if agentHeld {
                    wanted = nil
                } else {
                    agentHeld = true
                    let agents = tabs.filter(\.isAgent)
                    wanted = agents.first { $0.id == pick }?.id ?? agents.first { $0.id == open }?.id ?? agents.first?.id
                }
            case .terminal(let title) where title != LayoutElement.noTerminal:
                // By the tab's title as it shows; of two with one title, the first in the list (decided).
                wanted = tabs.first { !$0.isAgent && $0.title == title && !taken.contains($0.id) }?.id
            default:
                wanted = nil
            }
            guard let wanted, !taken.contains(wanted) else {
                holding.shows[holder.key] = .nothing
                continue
            }
            taken.insert(wanted)
            if canvas.contains(wanted) {
                let alone = canvas == [wanted]
                if alone, moved == wanted {
                    holding.shows[holder.key] = .tab(wanted)
                    holding.lent = wanted
                } else {
                    holding.shows[holder.key] = .onCanvas(wanted, movable: alone)
                }
            } else {
                holding.shows[holder.key] = .tab(wanted)
            }
        }
        return holding
    }

    /// The tabs the blocks hold live.
    var heldTabs: Set<String> {
        Set(shows.values.compactMap { if case .tab(let id) = $0 { id } else { nil } })
    }

    /// The block that holds `tab` live; nil when none does.
    func block(holding tab: String) -> String? {
        shows.first { $0.value == .tab(tab) }?.key
    }
}

extension BlockHolding.Candidate {
    init(_ tab: TabItem) {
        self.init(id: tab.id, isAgent: tab.isAgent, title: tab.title)
    }
}
