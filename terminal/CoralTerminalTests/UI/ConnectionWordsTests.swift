import XCTest
@testable import CoralTerminal

/// The Connections page's plain words: who can use an item, the agent list, and the banner over the list.
@MainActor
final class ConnectionWordsTests: XCTestCase {
    private func item(_ name: String, kind: ConnectionItem.Kind = .login, flag: ConnectionItem.Flag? = nil,
                      agents: Set<AgentKind> = ConnectionItem.everyAgent) -> ConnectionItem {
        ConnectionItem(id: "\(kind):\(name)", kind: kind, name: name, source: "", can: "", short: "", flag: flag,
                       agents: agents, foundIn: [])
    }

    private func tab(_ id: String, _ kind: AgentKind, _ name: String) -> TabItem {
        TabItem(id: id, projectID: "p", groupID: nil, title: name, kind: kind, agentName: name, model: nil,
                branch: "main", status: .idle, detail: "", last: "", next: nil, lastSeen: "")
    }

    // MARK: whoCanUse

    func testEveryAgentWithoutShellReadsEveryAgent() {
        XCTAssertEqual(ConnectionWords.whoCanUse(item("x"), tabs: []), "Every agent")
    }

    func testEveryAgentWithShellSaysSo() {
        let it = item("x", agents: ConnectionItem.everyAgent.union([.shell]))
        XCTAssertEqual(ConnectionWords.whoCanUse(it, tabs: []), "Every agent and terminal")
    }

    func testOpenTabsAreGroupedByKindAndSortedByNumber() {
        let it = item("x", kind: .tool, agents: [.claudeCode, .codex])
        let tabs = [tab("1", .claudeCode, "Claude 1"), tab("2", .codex, "Codex 4"), tab("3", .codex, "Codex 1"),
                    tab("4", .claudeCode, "Claude 2"), tab("5", .shell, "Terminal")]
        XCTAssertEqual(ConnectionWords.whoCanUse(it, tabs: tabs), "Claude 1, 2 · Codex 1, 4")
    }

    func testNoMatchingTabsFallsBackToKindNames() {
        let it = item("x", kind: .tool, agents: [.claudeCode, .codex])
        XCTAssertEqual(ConnectionWords.whoCanUse(it, tabs: [tab("5", .shell, "Terminal")]), "Claude Code and Codex")
    }

    // MARK: kindNames

    func testKindNamesForNoneOneTwoAndThree() {
        XCTAssertEqual(ConnectionWords.kindNames([]), "No agent")
        XCTAssertEqual(ConnectionWords.kindNames([.codex]), "Codex")
        XCTAssertEqual(ConnectionWords.kindNames([.claudeCode, .codex]), "Claude Code and Codex")
        XCTAssertEqual(ConnectionWords.kindNames([.claudeCode, .codex, .openCode]), "Claude Code, Codex and OpenCode")
    }

    // MARK: banner

    func testBannerIsNilWhenNothingIsFlagged() {
        XCTAssertNil(ConnectionWords.banner([item("GitHub"), item("linear", kind: .tool)]))
    }

    func testBannerNamesEveryProductionItemByKind() {
        let items = [item("Supabase", flag: .production), item("Vercel", flag: .production),
                     item("supabase", kind: .tool, flag: .production), item("GitHub")]
        let banner = ConnectionWords.banner(items)
        XCTAssertEqual(banner?.title, "3 can reach Production")
        XCTAssertEqual(banner?.line, "Supabase and Vercel logins, and the supabase tool.")
    }

    func testBannerFallsBackToFullAccountWhenNothingIsProduction() {
        let banner = ConnectionWords.banner([item("GitHub", flag: .fullAccount)])
        XCTAssertEqual(banner?.title, "1 can reach a whole account")
        XCTAssertEqual(banner?.line, "GitHub login.")
    }

    func testBannerWithOnlyFullAccountItemsCountsThem() {
        let banner = ConnectionWords.banner([item("A", flag: .fullAccount), item("B", flag: .fullAccount)])
        XCTAssertEqual(banner?.title, "2 can reach a whole account")
    }
}
