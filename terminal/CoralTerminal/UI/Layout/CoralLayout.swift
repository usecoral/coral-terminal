import CoralKit
import CoralParts
import Foundation

/// A window layout (plan F.3, `docs/36` §10): which element fills which slot, in order. Coral's own is `coral`;
/// `tabsOnTop` (T2.8) trades the sidebar for a strip of tabs under the bar. An entry is one of Coral's own elements
/// by name, or a view of the person's own (`{ "mod": "deploys" }`, P4.1). A layout is checked as it loads
/// (`check()`): one canvas, each element once and in a slot it fits, and the required elements (needs you, search,
/// a way to switch agents and projects) always on screen.
///
/// The window is a tree (`root`, P4.2): rows, columns and stacks of blocks. A file says it one of two ways. `api: 1`
/// gives `columns`, a list, and means Coral's bar on top, the tab strip, those columns, the status strip
/// (`LayoutNode.lists`). `api: 2` gives `root`, the tree itself, so the bar, the sidebar and a view of the person's
/// own can sit anywhere. Both load into the same thing.
struct CoralLayout: Codable, Equatable, Sendable {
    var name: String
    /// How the file says the window: 1 as `columns`, 2 as `root`.
    var api: Int
    /// The whole window. A tree that isn't the one a `columns` list means is `api: 2`'s, whatever it was before.
    var root: LayoutNode {
        didSet {
            if root.listColumns == nil { api = 2 }
        }
    }
    /// The columns under the top bar, leading to trailing: the list an `api: 1` file gives, as it gives it, and in a
    /// tree the sidebar, the canvas and the inspector in the order they read. Setting it makes the window `api: 1`'s
    /// again.
    var columns: [LayoutElement] {
        // In a tree a hidden one is not a column the window has: ⌘0 and the bar's button go by this.
        get { listed ?? root.shownBlocks.filter { $0.slots.contains(.columns) } }
        set {
            root = .lists(newValue)
            api = 1
        }
    }

    /// An `api: 1` layout's own list, whatever is in it (the check says what doesn't belong); nil for a tree.
    private var listed: [LayoutElement]? { api == 1 ? root.listColumns : nil }
    /// The sidebar's sections, top to bottom.
    var sidebar: [LayoutElement]
    var topbar: TopBarItems
    /// A strip across the window under the top bar: tabs on top (T2.8).
    var tabbar: [LayoutElement]
    /// A strip along the window's bottom. No built-in fills it yet; Parts will.
    var statusbar: [LayoutElement]
    /// Panels above the window. No built-in fills it yet; Parts will.
    var floating: [LayoutElement]
    /// The person's views that open beside a tab, on its right (P4.1). Only theirs go here.
    var pane: [LayoutElement]
    /// The person's views that are a whole tab in the tab list (P4.1). Only theirs go here.
    var tab: [LayoutElement]
    /// What the layout says it is called (L9): shown in the list of layouts, held as a chip's words are
    /// (`LayoutEntry.title`). Nil: its file's name stands in.
    var title: String?
    /// Who made it, as a handle: `"author": "mira"` reads "@mira" in the list. Nil: made here. Nothing vouches for it
    /// until layouts are signed (docs/36 §17.2): it is what the file says.
    var author: String?
    /// The layout this one was copied from (herdr's `cloned_from`): Coral writes it into a copy it makes.
    var clonedFrom: String?

    struct TopBarItems: Codable, Equatable, Sendable {
        /// After the traffic lights.
        var leading: [LayoutElement]
        /// Centered on the window.
        var center: [LayoutElement]
        var trailing: [LayoutElement]

        var all: [LayoutElement] { leading + center + trailing }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case leading, center, trailing
        }

        init(leading: [LayoutElement] = [], center: [LayoutElement] = [], trailing: [LayoutElement] = []) {
            self.leading = leading
            self.center = center
            self.trailing = trailing
        }

        /// A layout file leaves out the groups it doesn't fill. A group this build doesn't know is an error, so a
        /// misspelled one (`centre`) never loads as a bar without its items.
        init(from decoder: any Decoder) throws {
            try LayoutKeys.refuseUnknown(in: decoder, known: CodingKeys.allCases.map(\.stringValue), of: "the top bar")
            let container = try decoder.container(keyedBy: CodingKeys.self)
            leading = try container.decodeIfPresent([LayoutElement].self, forKey: .leading) ?? []
            center = try container.decodeIfPresent([LayoutElement].self, forKey: .center) ?? []
            trailing = try container.decodeIfPresent([LayoutElement].self, forKey: .trailing) ?? []
        }
    }

    /// Whether the sidebar comes before the canvas (true without one): what sits beside it opens toward it.
    var sidebarLeads: Bool {
        guard let sidebar = columns.firstIndex(of: .sidebar), let canvas = columns.firstIndex(of: .canvas) else {
            return true
        }
        return sidebar < canvas
    }

    /// The layout APIs this build reads: the window as lists, and as a tree.
    static let apis = 1...2

    /// Whether the window is the one an `api: 1` file means, however the file said it: Coral's bar, the tab strip,
    /// a row of nothing but the sidebar, the canvas and the inspector, the status strip. It is the one arrangement
    /// the window draws until it draws from the tree, so a tree with anything else in that row is not it.
    var isLists: Bool { root.listColumns?.allSatisfy { $0.slots.contains(.columns) } ?? false }

    /// Coral's own six big pieces, which a tree places anywhere (P4.2 L2; Figma T1, T2, P5). The bar's own items are
    /// blocks too (L5, `LayoutPiece.all`), as are the person's views and stacks (L3; Figma U2): the window draws every
    /// tree that passes the check and the room rules.
    static let bigPieces: [LayoutElement] = [.sidebar, .canvas, .inspector, .topBar, .tabBar, .statusBar]

    /// Whether the way to switch agents is the tab strip: in its list, or a block of its own that always shows (L5)
    /// in a window with no sidebar tab list. The tab list's keys then walk the strip's order; beside a sidebar's own
    /// list they walk that list, whatever small form the strip has elsewhere.
    var hasTabStrip: Bool {
        if tabbar.contains(.tabStrip) { return true }
        let always = root.alwaysShown
        return always.contains(.tabStrip) && !(always.contains(.sidebar) && sidebar.contains(.tabs))
    }

    init(name: String, columns: [LayoutElement], sidebar: [LayoutElement], topbar: TopBarItems,
         tabbar: [LayoutElement] = [], statusbar: [LayoutElement] = [], floating: [LayoutElement] = [],
         pane: [LayoutElement] = [], tab: [LayoutElement] = []) {
        self.init(name: name, root: .lists(columns), sidebar: sidebar, topbar: topbar, tabbar: tabbar,
                  statusbar: statusbar, floating: floating, pane: pane, tab: tab)
        api = 1
    }

    /// A layout that says the whole window as a tree (`api: 2`).
    init(name: String, root: LayoutNode, sidebar: [LayoutElement] = [], topbar: TopBarItems = TopBarItems(),
         tabbar: [LayoutElement] = [], statusbar: [LayoutElement] = [], floating: [LayoutElement] = [],
         pane: [LayoutElement] = [], tab: [LayoutElement] = []) {
        self.name = name
        api = 2
        self.root = root
        self.sidebar = sidebar
        self.topbar = topbar
        self.tabbar = tabbar
        self.statusbar = statusbar
        self.floating = floating
        self.pane = pane
        self.tab = tab
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case name, api, title, author
        case clonedFrom = "cloned_from"
        case columns, root, sidebar, topbar, tabbar, statusbar, floating, pane, tab

        /// What a file of this API says: `columns` in 1, `root` in 2, never both.
        static func known(api: Int) -> [String] {
            allCases.filter { $0 != (api == 1 ? .root : .columns) }.map(\.stringValue)
        }
    }

    /// A layout file leaves out the slots it doesn't fill. A key this build doesn't know is an error, so a
    /// misspelled list (`flaoting`) never loads as a layout that silently shows nothing of it.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        api = try container.decode(Int.self, forKey: .api)
        try LayoutKeys.refuseUnknown(in: decoder, known: CodingKeys.known(api: api), of: "a layout with api \(api)")
        if api == 1 {
            root = .lists(try container.decode([LayoutElement].self, forKey: .columns))
            topbar = try container.decode(TopBarItems.self, forKey: .topbar)
        } else {
            root = try container.decode(LayoutNode.self, forKey: .root)
            // A tree may draw its own bar: Coral's needs no list then.
            topbar = try container.decodeIfPresent(TopBarItems.self, forKey: .topbar) ?? TopBarItems()
        }
        sidebar = try container.decodeIfPresent([LayoutElement].self, forKey: .sidebar) ?? []
        tabbar = try container.decodeIfPresent([LayoutElement].self, forKey: .tabbar) ?? []
        statusbar = try container.decodeIfPresent([LayoutElement].self, forKey: .statusbar) ?? []
        floating = try container.decodeIfPresent([LayoutElement].self, forKey: .floating) ?? []
        pane = try container.decodeIfPresent([LayoutElement].self, forKey: .pane) ?? []
        tab = try container.decodeIfPresent([LayoutElement].self, forKey: .tab) ?? []
        title = try container.decodeIfPresent(String.self, forKey: .title)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        clonedFrom = try Self.clonedFrom(in: container)
    }

    /// Coral writes `"cloned_from": "main"`. herdr writes `{ "name": "main", "version": "0.1.10" }`: its name is
    /// kept when it is a layout's file name and dropped when it isn't, so a herdr layout loads either way. Only the
    /// string is ever written back.
    private static func clonedFrom(in container: KeyedDecodingContainer<CodingKeys>) throws -> String? {
        guard container.contains(.clonedFrom), !((try? container.decodeNil(forKey: .clonedFrom)) ?? false) else { return nil }
        if let name = try? container.decode(String.self, forKey: .clonedFrom) { return name }
        struct Herdr: Decodable { let name: String? }
        guard let herdr = try? container.decode(Herdr.self, forKey: .clonedFrom) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [CodingKeys.clonedFrom],
                                                    debugDescription: "cloned_from is a layout's name, or herdr's { \"name\", \"version\" }"))
        }
        return herdr.name.flatMap { PartFiles.isID($0) ? $0 : nil }
    }

    /// As the file says it: `columns` for the window as lists, `root` for a tree.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(fileAPI, forKey: .api)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(author, forKey: .author)
        try container.encodeIfPresent(clonedFrom, forKey: .clonedFrom)
        if fileAPI == 1 {
            try container.encode(columns, forKey: .columns)
        } else {
            try container.encode(root, forKey: .root)
        }
        try container.encode(sidebar, forKey: .sidebar)
        try container.encode(topbar, forKey: .topbar)
        try container.encode(tabbar, forKey: .tabbar)
        try container.encode(statusbar, forKey: .statusbar)
        try container.encode(floating, forKey: .floating)
        try container.encode(pane, forKey: .pane)
        try container.encode(tab, forKey: .tab)
    }

    /// The API a file of this layout is written with: 1 only while the window is the one its lists mean.
    private var fileAPI: Int { api == 1 && isLists ? 1 : 2 }

    // MARK: Built-in layouts

    /// Coral's own: the sidebar, the canvas and the inspector, with search centered on the bar.
    static let coral = CoralLayout(
        name: "coral",
        columns: [.sidebar, .canvas, .inspector],
        sidebar: [.projectHeader, .newAgent, .overview, .tabs, .projects],
        topbar: TopBarItems(leading: [.sidebarToggle], center: [.search],
                            trailing: [.pick, .updates, .usage, .needsYou, .servers, .connections, .inspectorToggle]))

    /// Tabs on top (T2.8, Figma H1): no sidebar; the strip under the bar switches agents and projects, and the
    /// bar's sidebar button lists the projects.
    static let tabsOnTop = CoralLayout(
        name: "tabs-on-top",
        columns: [.canvas, .inspector],
        sidebar: [],
        topbar: TopBarItems(leading: [.sidebarToggle], center: [.search],
                            trailing: [.pick, .updates, .usage, .needsYou, .servers, .connections, .inspectorToggle]),
        tabbar: [.tabStrip])

    static let builtIn = [coral, tabsOnTop]

    // MARK: Loading

    enum LoadError: Error, Equatable {
        case unreadable(String)
        case api(Int)
        case misplaced(LayoutElement, LayoutSlot)
        case repeated(LayoutElement)
        case noCanvas
        /// Sidebar sections with no sidebar column to show them.
        case noSidebar
        /// A sidebar column with no sections in it.
        case emptySidebar
        /// The tab list and Projects share the sidebar's room: nothing may sit between them.
        case sectionsApart
        case missing(Required)
        /// More of the person's views in a slot than it holds.
        case crowded(LayoutSlot, limit: Int)
        /// A view of the person's in the top bar's center, which is Coral's search alone.
        case centered(LayoutElement)
        /// A tree that nests further than a layout does.
        case deep(Int)
        /// A tree with more nodes than a layout holds.
        case large(Int)
        /// A node of the tree that is wrong by itself: which one, and why.
        case node(String, String)
        /// A list with items in it and no piece in the tree to show them.
        case unplaced(LayoutSlot, LayoutElement)
        /// What every layout shows is in the tree, but hidden or in a stack.
        case away(Required)
        /// One of the words a layout says of itself (`title`, `author`, `cloned_from`) that can't be what it says.
        case said(String, String)
        /// One of Coral's own pieces drawn from a file (P4.6): it has its own place, never one a layout gives it.
        case coralsOwn(String)

        /// As `<name>.error` says it beside a refused layout file, and the log.
        var words: String {
            switch self {
            case .unreadable(let why): "not a layout this Coral reads: \(why)"
            case .api(let api): "api \(api) is not one this Coral reads (\(CoralLayout.apis.map(String.init).joined(separator: ", ")))"
            case .misplaced(let element, .tab) where element.view != nil:
                "\(element.words) can't be a whole tab here: its row goes in the sidebar's tab list (coral/tabs)"
            case .misplaced(let element, .window): "\(element.words) can't be a block of root"
            case .misplaced(let element, let slot): "\(element.words) can't go in \(slot.rawValue)"
            case .repeated(let element): "\(element.words) is there twice: once is all a layout takes"
            case .noCanvas: "the window needs coral/canvas"
            case .noSidebar: "sidebar has sections but the window has no coral/sidebar"
            case .emptySidebar: "the window has coral/sidebar but sidebar is empty"
            case .sectionsApart: "coral/tabs and coral/projects share the sidebar's room: only mods may sit between them"
            case .missing(let required): "every layout shows \(required.rawValue): put \(required.element) back"
            case .crowded(let slot, let limit): "\(slot.rawValue) holds \(limit) mods at most"
            case .centered(let element): "\(element.words) can't go in the top bar's center: put it in leading or trailing"
            case .deep(let limit): "root nests more than \(limit) deep"
            case .large(let limit): "root has more than \(limit) nodes"
            case .node(let node, let why): "\(node): \(why)"
            case .unplaced(let slot, let piece): "\(slot.rawValue) has items but root has no \(piece.words) to show them"
            case .away(let required): "every layout always shows \(required.rawValue): it can't be hidden or in a stack"
            case .said(let key, let why): "\(key) \(why)"
            case .coralsOwn(let id): CoralLayout.coralsOwnWords(id)
            }
        }
    }

    /// What every layout must show somewhere (`docs/36` §10.3).
    enum Required: String, CaseIterable, Sendable {
        case needsYou = "needs you"
        case search
        case switching = "switching agents and projects"

        /// What a file names to have it.
        var element: String {
            switch self {
            case .needsYou: "coral/needs-you"
            case .search: "coral/search"
            case .switching: "coral/tab-strip, or coral/sidebar with coral/tabs and coral/projects"
            }
        }
    }

    /// A title may be this long in the file; the list shows what a chip would (`LayoutEntry.title`).
    static let titleLimit = 200
    /// Whether `text` is a handle an `author` may be: letters, digits, dashes and underscores, 39 at most, and none
    /// that holds Coral's name (`coral`, `Coral-Team`, `usecoral`, `coral_hq`): nothing vouches for an author until
    /// layouts are signed, so a name that reads as Coral's own is refused whoever it is.
    static func isHandle(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, text.utf8.count <= 39 else { return false }
        let plain = { (c: Unicode.Scalar) in ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c) }
        return plain(first) && text.unicodeScalars.allSatisfy { plain($0) || $0 == "-" || $0 == "_" }
            && !text.lowercased().filter(\.isLetter).contains("coral")
    }

    /// What a layout says of itself is held before anything shows it: the list of layouts is Coral's own.
    private func checkWords() throws {
        if let title, title.unicodeScalars.count > Self.titleLimit {
            throw LoadError.said("title", "is longer than \(Self.titleLimit) characters")
        }
        if let author, !Self.isHandle(author) {
            throw LoadError.said("author", "is a handle: letters, digits, - and _, 39 at most, and not Coral's own")
        }
        if let clonedFrom, !PartFiles.isID(clonedFrom) {
            throw LoadError.said("cloned_from", "is a layout's file name: lowercase letters, digits and dashes")
        }
    }

    /// Just the file's API version, read before the rest: a newer file may name elements this build doesn't know.
    private struct Version: Decodable {
        let api: Int
    }

    /// A layout file, checked.
    static func load(_ data: Data) throws -> CoralLayout {
        let layout: CoralLayout
        do {
            let version = try JSONDecoder().decode(Version.self, from: data)
            guard Self.apis.contains(version.api) else { throw LoadError.api(version.api) }
            layout = try JSONDecoder().decode(CoralLayout.self, from: data)
        } catch let error as LoadError {
            throw error
        } catch {
            throw LoadError.unreadable(Self.reason(error))
        }
        try layout.check()
        return layout
    }

    /// Why a file didn't decode, as one plain line: the decoder's own words may quote the file.
    private static func reason(_ error: any Error) -> String {
        PartFinding.plain(rawReason(error), limit: 300)
    }

    private static func rawReason(_ error: any Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let context): context.debugDescription
        case DecodingError.keyNotFound(let key, _): "no \(key.stringValue)"
        case DecodingError.typeMismatch(_, let context): context.debugDescription
        default: "not a layout"
        }
    }

    /// Why a layout can't place one of Coral's own pieces.
    static func coralsOwnWords(_ id: String) -> String {
        switch id {
        case "coral-tab-strip": "\(id) is Coral's own tab strip: it shows where the layout has coral/tab-strip, and no layout places it"
        default: "\(id) is Coral's own Running servers: it opens under the bar's Servers button, and no layout places it"
        }
    }

    /// Refuses a layout that can't show the window, or leaves out what every layout must have.
    func check() throws {
        guard Self.apis.contains(api) else { throw LoadError.api(api) }
        try checkWords()
        // The tree first. An `api: 1` file's columns are a list of the three columns and nothing else, said in the
        // list's own words: the tree it means is Coral's, not the file's to be told about.
        let columns = listed
        if columns == nil { try root.checkShape() }
        var seen: Set<LayoutElement> = []
        // In a list a view is one thing, whatever room it asks for: twice is twice. In the tree it may sit in
        // several places, each with what that place is for (`props`), as one herdr mod fills several blocks.
        var parts: Set<String> = []
        // Coral's own pieces drawn from files are not views a layout places, anywhere (P4.6).
        if let own = (root.blocks + placed.map(\.element)).compactMap(\.view).first(where: { BundledMods.coralsOwn.contains($0.part) }) {
            throw LoadError.coralsOwn(own.part)
        }
        for element in root.blocks {
            if let columns {
                guard !columns.contains(element) || element.slots.contains(.columns) else { throw LoadError.misplaced(element, .columns) }
            } else {
                guard element.fitsTree else { throw LoadError.misplaced(element, .window) }
            }
            // An agent's or a Terminal's block may be in several places, as herdr's are (a stack's faces each
            // with one): the first agent block on screen holds the agent, each Terminal block the next tab of its
            // title that no other holds (`BlockHolding`).
            // The open tab's block too, in a tree (P8.11, decided 2026-11-24): the tab shows in whichever one is on
            // screen. A list's columns say it once.
            let repeats = element == .canvas && columns == nil
            if element.view == nil, !element.holdsTab, !repeats, !seen.insert(element).inserted { throw LoadError.repeated(element) }
            if repeats { seen.insert(element) }
        }
        for (element, slot) in placed where slot != .window {
            guard element.slots.contains(slot) else { throw LoadError.misplaced(element, slot) }
            if let view = element.view {
                guard parts.insert(view.part).inserted else { throw LoadError.repeated(element) }
            } else {
                guard seen.insert(element).inserted else { throw LoadError.repeated(element) }
            }
        }
        for (slot, limit) in Self.limits where views(in: slot).count > limit { throw LoadError.crowded(slot, limit: limit) }
        // The bar's center is drawn over the window's middle, on top of the two groups beside it: a view there could
        // grow over Needs you. Views go before or after Coral's own, in `leading` and `trailing`.
        if let view = topbar.center.first(where: { $0.view != nil }) { throw LoadError.centered(view) }
        // A whole tab's row is in the sidebar's tab list: a layout without that list on screen has nowhere to show it.
        let always = root.alwaysShown
        if let view = tab.first, !(always.contains(.sidebar) && seen.contains(.tabs)) { throw LoadError.misplaced(view, .tab) }
        guard seen.contains(.canvas) else { throw LoadError.noCanvas }
        // Coral's own sections make a sidebar; a view of the person's alone doesn't.
        let sections = sidebar.filter { $0.view == nil }
        if !sidebar.isEmpty, !seen.contains(.sidebar) { throw LoadError.noSidebar }
        if sections.isEmpty, seen.contains(.sidebar) { throw LoadError.emptySidebar }
        if let tabs = sidebar.firstIndex(of: .tabs), let projects = sidebar.firstIndex(of: .projects) {
            let between = sidebar[min(tabs, projects) + 1..<max(tabs, projects)]
            if between.contains(where: { $0.view == nil }) { throw LoadError.sectionsApart }
        }
        // A strip's items show where the tree puts the strip: with none in it they would show nowhere.
        for (slot, piece, items) in [(LayoutSlot.topbar, LayoutElement.topBar, topbar.all), (.tabbar, .tabBar, tabbar),
                                     (.statusbar, .statusBar, statusbar)] where !items.isEmpty && !seen.contains(piece) {
            throw LoadError.unplaced(slot, piece)
        }
        for required in Required.allCases where !satisfies(required, always) {
            throw satisfies(required, seen) ? LoadError.away(required) : LoadError.missing(required)
        }
    }

    /// Every entry with the slot its list is, then the views that are blocks of the tree and float over it (L10), in
    /// `window`. The lists come first: a view in both is found where "Move to" put it.
    var placed: [(element: LayoutElement, slot: LayoutSlot)] {
        sidebar.map { ($0, .sidebar) } + topbar.all.map { ($0, .topbar) }
            + tabbar.map { ($0, .tabbar) } + statusbar.map { ($0, .statusbar) } + floating.map { ($0, .floating) }
            + pane.map { ($0, .pane) } + tab.map { ($0, .tab) }
            + root.blocks.filter { $0.view != nil }.map { ($0, .window) }
            + root.floats.map { (.yours($0.float.view), .window) }
    }

    /// How many of the person's views a slot holds: the bar has little room (Figma P2), the rest are held so a file
    /// can't fill the window with panels.
    static let limits: [LayoutSlot: Int] = [.topbar: 3, .statusbar: 4, .floating: 4, .sidebar: 6, .pane: 12, .tab: 12,
                                            .window: LayoutNode.viewLimit]

    // MARK: The person's views (P4.1)

    /// The person's views in a slot, in the file's order.
    func views(in slot: LayoutSlot) -> [LayoutView] {
        placed.filter { $0.slot == slot }.compactMap(\.element.view)
    }

    /// Every view of the person's that the layout places.
    var views: [LayoutView] { placed.compactMap(\.element.view) }

    /// Where a view sits; nil when the layout doesn't place it.
    func slot(of part: String) -> LayoutSlot? {
        placed.first { $0.element.view?.part == part }?.slot
    }

    /// The slots "Move to" offers here: every one a view fits, but a list the window has no piece to show (the
    /// sidebar in a layout without one, the bar in a tree that draws its own).
    var slotsForViews: [LayoutSlot] {
        let pieces = Set(root.blocks)
        let hasSidebar = pieces.contains(.sidebar)
        return LayoutSlot.forViews.filter { slot in
            switch slot {
            case .sidebar: hasSidebar
            // A whole tab's row is in the sidebar's tab list.
            case .tab: root.alwaysShown.contains(.sidebar) && sidebar.contains(.tabs)
            case .topbar: pieces.contains(.topBar)
            case .statusbar: pieces.contains(.statusBar)
            default: true
            }
        }
    }

    /// The layout without the block at `path` (which child of which, from the root), for a view that is a block of
    /// the tree (P4.2 L3). A row, a column or a stack left with nothing goes with it, and a stack whose face it was
    /// shows its first. Nil when no view's block is there.
    func removingBlock(at path: [Int]) -> CoralLayout? {
        func strip(_ node: LayoutNode, _ path: ArraySlice<Int>) -> LayoutNode?? {
            guard let index = path.first else {
                if case .block(.yours) = node.kind { return .some(nil) }
                return nil
            }
            var children = node.children
            guard children.indices.contains(index), let child = strip(children[index], path.dropFirst()) else { return nil }
            if let child { children[index] = child } else { children.remove(at: index) }
            guard !children.isEmpty else { return .some(nil) }
            var node = node
            switch node.kind {
            case .row: node.kind = .row(children)
            case .column: node.kind = .column(children)
            case .stack:
                node.kind = .stack(children)
                if let active = node.active, !children.contains(where: { $0.id == active }) { node.active = nil }
            case .block: return nil
            }
            return .some(node)
        }
        guard let stripped = strip(root, path[...]), let root = stripped else { return nil }
        var layout = self
        layout.root = root
        return layout
    }

    /// The view of the block at `path`.
    func block(at path: [Int]) -> LayoutView? {
        var node = root
        for index in path {
            guard node.children.indices.contains(index) else { return nil }
            node = node.children[index]
        }
        if case .block(.yours(let view)) = node.kind { return view }
        return nil
    }

    /// "Move to" for a block of the tree: the block goes, and the view lands in `slot` as any view does. A view a
    /// list already holds stays there once.
    func movingBlock(at path: [Int], to slot: LayoutSlot) throws -> CoralLayout {
        guard let view = block(at: path), let without = removingBlock(at: path) else {
            throw LoadError.node("a block", "no mod is there")
        }
        return try without.moving(view.part, to: slot)
    }

    /// The layout without the view, wherever it sat.
    func removing(_ part: String) -> CoralLayout {
        var layout = self
        func strip(_ list: inout [LayoutElement]) { list.removeAll { $0.view?.part == part } }
        strip(&layout.sidebar)
        strip(&layout.topbar.leading)
        strip(&layout.topbar.center)
        strip(&layout.topbar.trailing)
        strip(&layout.statusbar)
        strip(&layout.floating)
        strip(&layout.pane)
        strip(&layout.tab)
        // A mod floating over the tree (L10) goes too: "Move to" and "out of the window" take it from there.
        layout.root = root.mapped { node, _ in node.floating.removeAll { $0.view.part == part } }
        return layout
    }

    /// "Move to" (`docs/36` §10.2): the view in `slot`, taken from wherever it sat. Nothing of the view's own files
    /// changes. It lands where the slot's drawing shows one (Figma P1, P2): in the sidebar under the tab list, in the
    /// bar before Coral's own counts, at the end anywhere else. A size asked for in the old place is not carried: it
    /// was that place's.
    /// `leading`: in the top bar, after Coral's own on the bar's leading side instead of before its counts (a drop
    /// on that side of the search field, Figma V2).
    func moving(_ part: String, to slot: LayoutSlot, leading: Bool = false) throws -> CoralLayout {
        var layout = removing(part)
        let entry = LayoutElement.yours(LayoutView(part))
        switch slot {
        case .sidebar:
            let at = layout.sidebar.firstIndex(of: .projects)
                ?? layout.sidebar.firstIndex(of: .tabs).map { $0 + 1 } ?? layout.sidebar.count
            layout.sidebar.insert(entry, at: at)
        case .topbar:
            if leading { layout.topbar.leading.append(entry) } else { layout.topbar.trailing.insert(entry, at: 0) }
        case .statusbar: layout.statusbar.append(entry)
        case .floating: layout.floating.append(entry)
        case .pane: layout.pane.append(entry)
        case .tab: layout.tab.append(entry)
        // A block of the tree is placed by the file, not by "Move to" (its own design, L3).
        case .columns, .tabbar, .window: throw LoadError.misplaced(entry, slot)
        }
        try layout.check()
        return layout
    }

    /// The layout with none of the person's views in its lists: what a preview of a layout that was never kept
    /// shows (L9, Figma Z2). The tree's blocks stay, drawn empty, so the window keeps its shape.
    var withoutListedViews: CoralLayout {
        func own(_ list: [LayoutElement]) -> [LayoutElement] { list.filter { $0.view == nil } }
        var layout = self
        layout.sidebar = own(sidebar)
        layout.topbar = TopBarItems(leading: own(topbar.leading), center: own(topbar.center), trailing: own(topbar.trailing))
        layout.statusbar = own(statusbar)
        layout.floating = own(floating)
        layout.pane = own(pane)
        layout.tab = own(tab)
        return layout
    }

    /// The layout as a file a person would keep: one list a line, in the window's own order, the lists it doesn't
    /// fill left out. What Coral writes for its own layouts and after "Move to".
    var fileText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        func word(_ text: String) -> String {
            (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        }
        func number(_ value: Double) -> String {
            value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(value)
        }
        func entry(_ element: LayoutElement) -> String {
            if let name = element.name { return word(name) }
            guard let view = element.view else { return "null" }
            var fields = ["\"mod\": \(word(view.part))"]
            if let width = view.width { fields.append("\"width\": \(number(width))") }
            if let height = view.height { fields.append("\"height\": \(number(height))") }
            return "{ " + fields.joined(separator: ", ") + " }"
        }
        func list(_ elements: [LayoutElement]) -> String { "[" + elements.map(entry).joined(separator: ", ") + "]" }
        var lines = ["  \"name\": \(word(name)), \"api\": \(fileAPI)"]
        let said = [("title", title), ("author", author), ("cloned_from", clonedFrom)].compactMap { key, value in
            value.map { "\"\(key)\": \(word($0))" }
        }
        if !said.isEmpty { lines.append("  " + said.joined(separator: ", ")) }
        lines.append(fileAPI == 1 ? "  \"columns\": \(list(columns))" : "  \"root\": \(root.fileText(indent: "  "))")
        if !sidebar.isEmpty { lines.append("  \"sidebar\": \(list(sidebar))") }
        let groups = [("leading", topbar.leading), ("center", topbar.center), ("trailing", topbar.trailing)].filter { !$0.1.isEmpty }
        // A tree that draws its own bar has no list for Coral's; an `api: 1` file always says `topbar`.
        if fileAPI == 1 || !groups.isEmpty {
            lines.append("  \"topbar\": {\n" + groups.map { "    \"\($0.0)\": \(list($0.1))" }.joined(separator: ",\n") + "\n  }")
        }
        for (key, elements) in [("tabbar", tabbar), ("statusbar", statusbar), ("floating", floating), ("pane", pane), ("tab", tab)]
        where !elements.isEmpty {
            lines.append("  \"\(key)\": \(list(elements))")
        }
        return "{\n" + lines.joined(separator: ",\n") + "\n}\n"
    }

    /// Whether `pieces` of the tree give what every layout shows: the piece itself as a block, or the strip whose
    /// list holds it.
    private func satisfies(_ required: Required, _ pieces: Set<LayoutElement>) -> Bool {
        func has(_ element: LayoutElement, in list: [LayoutElement], of strip: LayoutElement) -> Bool {
            pieces.contains(element) || (pieces.contains(strip) && list.contains(element))
        }
        return switch required {
        case .needsYou: has(.needsYou, in: topbar.all, of: .topBar)
        case .search: has(.search, in: topbar.all, of: .topBar)
        case .switching:
            has(.tabStrip, in: tabbar, of: .tabBar)
                || (pieces.contains(.sidebar) && sidebar.contains(.tabs) && sidebar.contains(.projects))
        }
    }

    // MARK: Which one the window shows

    /// The layout a new window starts with: Settings › Appearance › Tabs picks Coral's own or tabs on top. A Debug
    /// build takes `-SampleLayout NAME` (`sidebar-right`, `tabs-on-top`, the trees `sidebar-full-height`,
    /// `sidebar-full-height-right`, `cockpit`, `sized`, whose pieces have lines between them and a width said by the
    /// file (L4), the painted ones `painted`, `painted-picture`, `framed`, which frames
    /// the open tab's sides, `pieces-bar`, `pieces-rail` and `pieces-strip`, which draw their own bar and place Coral's
    /// items as blocks (L5), and the ones with a look, `themed`, `themed-pair` and `themed-glass`) to try another
    /// without touching a view.
    static func launch(_ placement: TerminalSettings.TabsPlacement) -> CoralLayout {
        #if DEBUG
        if let name = LaunchArgument.string("SampleLayout") {
            do {
                return try debug(name)
            } catch {
                NSLog("Coral Terminal: layout %@ refused: %@", name, String(describing: error))
            }
        }
        #endif
        return self.for(placement)
    }

    /// The built-in layout for the Tabs setting.
    static func `for`(_ placement: TerminalSettings.TabsPlacement) -> CoralLayout {
        switch placement {
        case .side: coral
        case .top: tabsOnTop
        }
    }

    #if DEBUG
    /// Debug-only layouts, as files: the same path a user's layout file will take (F.7).
    static let debugFiles: [String: String] = [
        "sidebar-right": """
        {
          "name": "sidebar-right", "api": 1,
          "columns": ["coral/canvas", "coral/inspector", "coral/sidebar"],
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // Figma T1: herdr's own default arrangement. The sidebar's column runs the window's full height.
        "sidebar-full-height": """
        {
          "name": "sidebar-full-height", "api": 2,
          "root": { "id": "root", "type": "row", "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] },
              { "id": "status", "type": "block", "content": "coral/statusbar" } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // L4: lines drawn between the pieces, a sidebar wider than Coral's own by the file's word, and a column (the
        // bar over the row under it) that says its own lines don't drag.
        "sized": """
        {
          "name": "sized", "api": 2,
          "root": { "id": "root", "type": "row", "divider": { "width": 1, "color": "hairline" }, "children": [
            { "id": "sidebar", "type": "block", "size": { "px": 300 }, "content": "coral/sidebar" },
            { "id": "work", "type": "column", "resizable": false, "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "divider": { "width": 2, "color": "accent" }, "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // Figma T2: the same with the root's two children swapped.
        "sidebar-full-height-right": """
        {
          "name": "sidebar-full-height-right", "api": 2,
          "root": { "id": "root", "type": "row", "children": [
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] },
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // Figma P5, Cockpit's arrangement: the sidebar on the right, the strip under the canvas only.
        "cockpit": """
        {
          "name": "cockpit", "api": 2,
          "root": { "id": "root", "type": "column", "children": [
            { "id": "bar", "type": "block", "content": "coral/topbar" },
            { "id": "body", "type": "row", "children": [
              { "id": "work", "type": "column", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "status", "type": "block", "content": "coral/statusbar" } ] },
              { "id": "sidebar", "type": "block", "content": "coral/sidebar" } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections"]
          }
        }
        """,
        // L6, paint on a node: a look as herdr's gallery has them. A gradient behind the whole window, the sidebar
        // straight on it, the work area as a lit panel with its own line, corners and shadow.
        "painted": """
        {
          "name": "painted", "api": 2, "title": "Midnight",
          "root": { "id": "root", "type": "row", "gap": 0, "background": { "gradient": ["#1b2550", "#080e20"], "angle": 160 }, "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-air", "type": "row", "padding": [8, 12], "children": [
                { "id": "work-body", "type": "row", "padding": 10, "gap": 10, "radius": 18, "shadow": "md",
                  "background": "#ffffff12", "border": { "width": 1, "color": "#ffffff24" }, "children": [
                  { "id": "main", "type": "block", "content": "coral/canvas" },
                  { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // The same window over a picture of `backgrounds/`, edge to edge: Coral's own color goes back under the bar
        // and the sidebar, where a picture may show anything.
        "painted-picture": """
        {
          "name": "painted-picture", "api": 2, "title": "Wallpaper",
          "root": { "id": "root", "type": "row", "padding": 0, "gap": 0, "background": { "image": "backgrounds/sample.png", "fit": "cover" }, "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar", "padding": [44, 8] },
            { "id": "work", "type": "column", "gap": 0, "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "padding": [4, 12], "gap": 10, "children": [
                { "id": "main", "type": "block", "content": "coral/canvas", "shadow": "lg", "radius": 12 },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // L8, pane frames: herdr's own default arrangement with every side of the open tab a card of the layout's:
        // its gap, its corners, its line, the open side's line in the accent, and a view as every side's header
        // (`-SampleFramed 1` writes that view; without it Coral's own row shows).
        "framed": """
        {
          "name": "framed", "api": 2, "title": "Framed",
          "root": { "id": "root", "type": "row", "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas",
                  "pane": { "gap": 6, "radius": 10, "border": { "width": 1, "color": "hairline" },
                            "focus": { "width": 2, "color": "accent" }, "lone": true,
                            "header": { "content": { "mod": "pane-title" }, "height": 36, "position": "top", "reveal": "always" } } },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // L10, floating on an edge (Figma L10.2 and L10.3): a drawer of the agents on the canvas's right edge and a
        // count at its bottom start. `-SampleFloating 1` writes the mod; without it they say it didn't load.
        "floating": """
        {
          "name": "floating", "api": 2, "title": "Floating",
          "root": { "id": "root", "type": "row", "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas",
                  "floating": [
                    { "id": "queue", "content": { "mod": "queue", "props": { "role": "queue" } }, "edge": "right", "align": "center", "peek": 44 },
                    { "id": "count", "content": { "mod": "queue", "props": { "role": "count" } }, "edge": "bottom", "align": "start" } ] },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // L12, an agent's block beside the open tab (Figma L12.1 to L12.3), in herdr's own words: `{ "tab": "active" }`
        // for the canvas and `{ "agent": "focused" }`. `-SampleAgentPick N` picks the list's Nth agent for it.
        "agents": """
        {
          "name": "agents", "api": 2, "title": "Side agent",
          "root": { "id": "root", "type": "row", "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": { "tab": "active" } },
                { "id": "agent", "type": "block", "size": { "px": 360 }, "min": 200, "content": { "agent": "focused" } } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // L12, a Terminal's block under the open tab (Figma L12.4), by the sample's Terminal's title.
        "terminal-block": """
        {
          "name": "terminal-block", "api": 2, "title": "Watch strip",
          "root": { "id": "root", "type": "row", "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "watch", "type": "block", "size": { "px": 360 }, "content": { "terminal": "bench --watch" } } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // L11, a look's menu and notices (Figma L11.2 and L11.3): Coral's window with one mod for both.
        // `-SampleMenu 1` writes the mod; without it Coral's own menu and notices show.
        "menu": """
        {
          "name": "menu", "api": 2, "title": "Quiet",
          "root": { "id": "root", "type": "row", "terminal_menu": "quiet", "toast": "quiet", "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // L5, the bar in pieces (Figma Q2 to Q4): three looks that draw their own bar and place Coral's items as
        // blocks. `-SamplePieces 1` writes the view they hold; without it its blocks say it didn't load.
        // Q2: a bar of the look's own along the window's top, with the tab strip, search as a button and needs you.
        "pieces-bar": """
        {
          "name": "pieces-bar", "api": 2, "title": "Crew Bar",
          "root": { "id": "root", "type": "column", "padding": 0, "gap": 0, "resizable": false, "children": [
            { "id": "bar", "type": "row", "size": { "px": 44 }, "padding": [0, 8], "gap": 10, "background": "#0f2a22", "resizable": false, "children": [
              { "id": "title", "type": "block", "size": { "px": 250 }, "content": { "mod": "crew-board", "props": { "role": "title" } } },
              { "id": "tabs", "type": "block", "content": "coral/tab-strip" },
              { "id": "search", "type": "block", "size": { "px": 36 }, "content": "coral/search" },
              { "id": "needs", "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] },
            { "id": "body", "type": "row", "padding": 8, "gap": 8, "children": [
              { "id": "side", "type": "column", "size": { "px": 300 }, "gap": 8, "children": [
                { "id": "wall", "type": "block", "content": { "mod": "crew-board", "props": { "role": "wall" } } },
                { "id": "today", "type": "block", "size": { "px": 132 }, "content": { "mod": "crew-board", "props": { "role": "today" } } } ] },
              { "id": "live", "type": "column", "gap": 8, "resizable": false, "children": [
                { "id": "strip", "type": "block", "size": { "px": 44 }, "content": { "mod": "crew-board", "props": { "role": "head" } } },
                { "id": "main", "type": "block", "content": "coral/canvas" } ] } ] } ] }
        }
        """,
        // Q3: a rail down the side. In a narrow, tall block the tab strip is the folded sidebar's marks; what needs
        // you opens beside the bell.
        "pieces-rail": """
        {
          "name": "pieces-rail", "api": 2, "title": "Crew Rail",
          "root": { "id": "root", "type": "column", "padding": 0, "gap": 0, "resizable": false, "children": [
            { "id": "title", "type": "block", "size": { "px": 44 }, "radius": 0, "content": { "mod": "crew-board", "props": { "role": "title", "ground": true } } },
            { "id": "body", "type": "row", "padding": 8, "gap": 8, "children": [
              { "id": "rail", "type": "column", "size": { "px": 52 }, "padding": [6, 0], "gap": 6, "background": "#0f2a22", "radius": 12, "resizable": false, "children": [
                { "id": "tabs", "type": "block", "content": "coral/tab-strip" },
                { "id": "search", "type": "block", "size": { "px": 36 }, "content": "coral/search" },
                { "id": "needs", "type": "block", "size": { "px": 36 }, "content": "coral/needs-you" } ] },
              { "id": "main", "type": "block", "content": "coral/canvas" },
              { "id": "side", "type": "column", "size": { "px": 300 }, "gap": 8, "children": [
                { "id": "wall", "type": "block", "content": { "mod": "crew-board", "props": { "role": "wall" } } },
                { "id": "today", "type": "block", "size": { "px": 132 }, "content": { "mod": "crew-board", "props": { "role": "today" } } } ] } ] } ] }
        }
        """,
        // Q4: a strip 28 tall along the window's bottom. The tab strip in 200 points is a chip that lists the tabs
        // and the projects; in a row 24 tall inside its padding every item is drawn small.
        "pieces-strip": """
        {
          "name": "pieces-strip", "api": 2, "title": "Crew Strip",
          "root": { "id": "root", "type": "column", "padding": 0, "gap": 0, "resizable": false, "children": [
            { "id": "title", "type": "block", "size": { "px": 44 }, "radius": 0, "content": { "mod": "crew-board", "props": { "role": "title", "ground": true } } },
            { "id": "body", "type": "row", "padding": 8, "gap": 8, "children": [
              { "id": "side", "type": "column", "size": { "px": 300 }, "gap": 8, "children": [
                { "id": "wall", "type": "block", "content": { "mod": "crew-board", "props": { "role": "wall" } } },
                { "id": "today", "type": "block", "size": { "px": 132 }, "content": { "mod": "crew-board", "props": { "role": "today" } } } ] },
              { "id": "main", "type": "block", "content": "coral/canvas" } ] },
            { "id": "strip", "type": "row", "size": { "px": 28 }, "padding": [2, 8], "gap": 8, "background": "#0f2a22", "resizable": false, "children": [
              { "id": "tabs", "type": "block", "size": { "px": 200 }, "content": "coral/tab-strip" },
              { "id": "words", "type": "block", "radius": 0, "content": { "mod": "crew-board", "props": { "role": "status" } } },
              { "id": "search", "type": "block", "size": { "px": 28 }, "content": "coral/search" },
              { "id": "needs", "type": "block", "size": { "px": 56 }, "content": "coral/needs-you" } ] } ] }
        }
        """,
        // L7, the look: herdr's own default arrangement in a theme of its own. One dark theme, so the window is dark
        // with it whatever Settings say; the terminal has the room most of herdr's gallery gives it.
        // (`-SampleThemes 1` writes the two themes; without them the layout shows in Coral's own colors.)
        "themed": """
        {
          "name": "themed", "api": 2, "title": "Dusk",
          "root": { "id": "root", "type": "row", "theme": "sample-dusk", "font_size": 13, "terminal_padding": [14, 12], "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // A theme for each appearance, which follows Settings, and one color said over both.
        "themed-pair": """
        {
          "name": "themed-pair", "api": 2, "title": "Paper and Dusk",
          "root": { "id": "root", "type": "row", "theme": { "light": "sample-paper", "dark": "sample-dusk" }, "colors": { "accent": "#3f7fd8" },
                    "terminal_padding": [10, 8], "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas" },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        // What is behind the terminal shows through it: every side of the open tab has a gradient of its own, and
        // the terminal's background covers 45% of it, or the least that keeps its words read.
        "themed-glass": """
        {
          "name": "themed-glass", "api": 2, "title": "Dusk Glass",
          "root": { "id": "root", "type": "row", "theme": "sample-dusk", "terminal_padding": [14, 12], "terminal_opacity": 0.45, "children": [
            { "id": "sidebar", "type": "block", "content": "coral/sidebar" },
            { "id": "work", "type": "column", "children": [
              { "id": "bar", "type": "block", "content": "coral/topbar" },
              { "id": "work-body", "type": "row", "children": [
                { "id": "main", "type": "block", "content": "coral/canvas",
                  "pane": { "gap": 8, "radius": 12, "lone": true, "background": { "gradient": ["#3b2a66", "#12203f"], "angle": 150 },
                            "border": { "width": 1, "color": "hairline" }, "focus": { "width": 1, "color": "accent" } } },
                { "id": "inspector", "type": "block", "content": "coral/inspector" } ] } ] } ] },
          "sidebar": ["coral/project-header", "coral/new-agent", "coral/overview", "coral/tabs", "coral/projects"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          }
        }
        """,
        "tabs-on-top": """
        {
          "name": "tabs-on-top", "api": 1,
          "columns": ["coral/canvas", "coral/inspector"],
          "topbar": {
            "leading": ["coral/sidebar-toggle"], "center": ["coral/search"],
            "trailing": ["coral/pick", "coral/updates", "coral/usage", "coral/needs-you", "coral/servers", "coral/connections", "coral/inspector-toggle"]
          },
          "tabbar": ["coral/tab-strip"]
        }
        """,
    ]

    static func debug(_ name: String) throws -> CoralLayout {
        // A file on disk by its full path (P8.11: one of herdr's gallery, translated as Bring in does), to look at it.
        if name.hasPrefix("/") {
            let url = URL(fileURLWithPath: name)
            guard let data = PartFiles.plainFile(at: url, limit: PartFiles.layoutBytes) else { throw LoadError.unreadable("no plain file at \(name)") }
            let translated = HerdrLayout.translate(data, name: HerdrLayout.name(ofFile: url.lastPathComponent))
            return try load(translated?.data ?? data)
        }
        guard let file = debugFiles[name] else { throw LoadError.unreadable("no layout named \(name)") }
        return try load(Data(file.utf8))
    }

    /// The themes the samples with a look name (`themes/<name>.json`), written by `-SampleThemes 1` and by the
    /// Sample menu. Coral's own, made for the samples: a dark one and a light one.
    static let debugThemes: [String: String] = [
        "sample-dusk": """
        {
          "background": "#1b1d2e", "foreground": "#c9cce6", "selection": "#33365a", "cursor": "#c9cce6",
          "ansi": ["#2a2d45", "#f0788c", "#8fd6a4", "#e9c77d", "#7fa6f5", "#c19af0", "#78d0dc", "#c9cce6",
                   "#5b5f85", "#ff95a6", "#a8e6ba", "#f5d897", "#9dbcff", "#d4b4fa", "#96e0ea", "#f2f3fb"]
        }
        """,
        "sample-paper": """
        {
          "background": "#fbf7ee", "foreground": "#33302a", "selection": "#e3dcc8", "cursor": "#33302a",
          "ansi": ["#33302a", "#b5392f", "#3f7a3a", "#8a6410", "#2f62b3", "#7d48a8", "#1f7279", "#6f6a5e",
                   "#8c8678", "#cf4a3f", "#4c8f46", "#a0761a", "#3b74cc", "#9257c0", "#29868e", "#1f1d19"]
        }
        """,
    ]
    #endif
}

/// Where an element can go.
enum LayoutSlot: String, CaseIterable, Sendable {
    case columns, sidebar, topbar, tabbar, statusbar, floating, pane, tab
    /// A block of the tree (`api: 2`): anywhere in the window, with the room its node gives it.
    case window

    /// Where a view of the person's own can go, in the order "Move to" lists them (`PartGuide.slots`).
    static let forViews: [LayoutSlot] = [.pane, .tab, .sidebar, .topbar, .statusbar, .floating]

    /// As "Move to" names it.
    var title: String {
        switch self {
        case .pane: "Right pane"
        case .tab: "Whole tab"
        case .sidebar: "Sidebar"
        case .topbar: "Top bar"
        case .statusbar: "Status bar"
        case .floating: "Floating panel"
        case .columns: "Columns"
        case .tabbar: "Tab bar"
        case .window: "Window"
        }
    }
}

/// A view of the person's own in a layout (P4.1, `docs/36` §10.1): a folder of `parts/` by its name, and the room it
/// asks for where the slot has room to give. In a file: `{ "mod": "deploys", "height": 160 }`.
struct LayoutView: Hashable, Sendable {
    var part: String
    var width: Double?
    var height: Double?
    /// What this place of the view is for, when it is a block of the tree (`api: 2`): one view may fill several
    /// blocks and tell them apart by it, `{ "role": "wall" }`. Handed to the view as it is.
    var props: JSONValue?

    init(_ part: String, width: Double? = nil, height: Double? = nil, props: JSONValue? = nil) {
        self.part = part
        self.width = width
        self.height = height
        self.props = props
    }

    /// A size from the file is a wish: it is held to what the slot can give.
    func width(_ fallback: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(width.map { CGFloat($0) } ?? fallback, range.lowerBound), range.upperBound)
    }

    func height(_ fallback: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(height.map { CGFloat($0) } ?? fallback, range.lowerBound), range.upperBound)
    }
}

/// What a layout places: one of Coral's own elements, or a view of the person's own (`docs/36` §10.1).
enum LayoutElement: Hashable, Codable, Sendable {
    // Columns
    case sidebar
    case canvas
    case inspector
    // Strips: where the tree puts each, its list (`topbar`, `tabbar`, `statusbar`) shows.
    /// Coral's bar, with the `topbar` lists in it.
    case topBar
    /// The strip the `tabbar` list fills.
    case tabBar
    /// The strip the `statusbar` list fills.
    case statusBar
    // Sidebar sections
    case projectHeader
    case newAgent
    case overview
    case tabs
    case projects
    // Top bar items
    case sidebarToggle
    case search
    /// Pick mode's button (P3.3): drawn only in a build with Parts. A layout file without it shows none.
    case pick
    /// Newer versions of the agents' CLIs, shown only while one is out (Figma UP1–UP7).
    case updates
    /// What's left of each agent tool's plan (Figma US1–US8).
    case usage
    case needsYou
    case servers
    case connections
    case inspectorToggle
    // Tab bar
    /// Tabs across the window under the bar (T2.8).
    case tabStrip
    /// A view of the person's own (P4.1).
    case yours(LayoutView)
    // Blocks that hold a tab apart from the open one (L12), in herdr's words. Tree only.
    /// One agent's tab: `{ "agent": "focused" }`, the agent picked in a list, else the open tab's, else the first.
    case agent
    /// One Terminal by its tab's title: `{ "terminal": "bench --watch" }`. `"none"` holds nothing.
    case terminal(String)

    /// Coral's own, each with the name a file says it by.
    static let builtIn: [(element: LayoutElement, name: String)] = [
        (.sidebar, "coral/sidebar"), (.canvas, "coral/canvas"), (.inspector, "coral/inspector"),
        (.topBar, "coral/topbar"), (.tabBar, "coral/tabbar"), (.statusBar, "coral/statusbar"),
        (.projectHeader, "coral/project-header"), (.newAgent, "coral/new-agent"), (.overview, "coral/overview"),
        (.tabs, "coral/tabs"), (.projects, "coral/projects"),
        (.sidebarToggle, "coral/sidebar-toggle"), (.search, "coral/search"), (.pick, "coral/pick"),
        (.updates, "coral/updates"), (.usage, "coral/usage"), (.needsYou, "coral/needs-you"), (.servers, "coral/servers"), (.connections, "coral/connections"),
        (.inspectorToggle, "coral/inspector-toggle"), (.tabStrip, "coral/tab-strip"),
    ]

    /// The name a file says one of Coral's own by; nil for a view.
    var name: String? { Self.builtIn.first { $0.element == self }?.name }

    /// The person's view, when it is one.
    var view: LayoutView? {
        if case .yours(let view) = self { view } else { nil }
    }

    /// As an error says it.
    var words: String {
        switch self {
        case .agent: "the agent block"
        case .terminal(let title): "the Terminal block \"\(PartFinding.plain(title, limit: 60))\""
        default: name ?? view.map { "the mod \"\($0.part)\"" } ?? ""
        }
    }

    /// Whether it holds a tab apart from the open one (L12): an agent's or a Terminal's block.
    var holdsTab: Bool {
        switch self {
        case .agent, .terminal: true
        default: false
        }
    }

    /// What a Terminal block says to hold nothing, in herdr's words.
    static let noTerminal = "none"

    /// The longest title a Terminal block names a tab by.
    static let titleLimit = 120

    /// Why a Terminal block's title is no title; nil when it is one.
    static func titleProblem(_ title: String) -> String? {
        if title.isEmpty || title.count > titleLimit { return "terminal is a tab's title, 1 to \(titleLimit) characters, or \"none\"" }
        if title.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) {
            return "terminal is a tab's title as it shows: no control or format characters"
        }
        return nil
    }

    private enum ViewKeys: String, CodingKey, CaseIterable {
        /// `part` is what a mod's entry said before M1, still read.
        case mod, part, width, height
    }

    /// A name (`"coral/search"`), or a view of the person's own (`{ "mod": "deploys", "height": 160 }`). A view's
    /// entry is read strictly: a key this build doesn't know is an error, so a misspelled size is never silently lost.
    init(from decoder: any Decoder) throws {
        if let named = try? decoder.singleValueContainer().decode(String.self) {
            guard let element = Self.builtIn.first(where: { $0.name == named })?.element else {
                // The name is the file's own words: one plain line of it, so nothing in it reads as another finding.
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "unknown element \(PartFinding.plain(named, limit: 60))"))
            }
            self = element
            return
        }
        func refuse(_ why: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: why))
        }
        guard let container = try? decoder.container(keyedBy: ViewKeys.self),
              let all = try? decoder.container(keyedBy: AnyKey.self) else {
            throw refuse("an entry is a name, as \"coral/search\", or a mod, as { \"mod\": \"deploys\" }")
        }
        if let unknown = all.allKeys.first(where: { ViewKeys(rawValue: $0.stringValue) == nil }) {
            throw refuse("\"\(PartFinding.plain(unknown.stringValue, limit: 60))\" is not something a mod's entry says: mod, width, height")
        }
        guard !(container.contains(.mod) && container.contains(.part)) else { throw refuse("a mod's entry says \"mod\" once, not \"part\" too") }
        guard let part = try? container.decode(String.self, forKey: container.contains(.mod) ? .mod : .part) else {
            throw refuse("a mod's entry needs \"mod\": its folder's name")
        }
        guard PartFiles.isID(part) else {
            throw refuse("\"\(PartFinding.plain(part, limit: 60))\" is not a mod's name: lowercase letters, digits and dashes")
        }
        guard !BundledMods.coralsOwn.contains(part) else { throw refuse(CoralLayout.coralsOwnWords(part)) }
        var view = LayoutView(part)
        for key in [ViewKeys.width, .height] where container.contains(key) {
            guard let size = try? container.decode(Double.self, forKey: key), size.isFinite else { throw refuse("\(key.rawValue) is a number of points") }
            if key == .width { view.width = size } else { view.height = size }
        }
        self = .yours(view)
    }

    func encode(to encoder: any Encoder) throws {
        if let name {
            var container = encoder.singleValueContainer()
            try container.encode(name)
        } else if case .agent = self {
            var container = encoder.singleValueContainer()
            try container.encode(["agent": "focused"])
        } else if case .terminal(let title) = self {
            var container = encoder.singleValueContainer()
            try container.encode(["terminal": title])
        } else if let view {
            var container = encoder.container(keyedBy: ViewKeys.self)
            try container.encode(view.part, forKey: .mod)
            try container.encodeIfPresent(view.width, forKey: .width)
            try container.encodeIfPresent(view.height, forKey: .height)
        }
    }

    fileprivate typealias AnyKey = LayoutKeys.AnyKey

    /// Whether it can be a block of the tree (`api: 2`). The sidebar's sections can't: they share one scroll and
    /// fold together, so they stay the sidebar's.
    var fitsTree: Bool {
        switch self {
        case .projectHeader, .newAgent, .overview, .tabs, .projects: false
        default: true
        }
    }

    /// The lists it can go in. The three strips go in none: the tree places them.
    var slots: Set<LayoutSlot> {
        switch self {
        case .topBar, .tabBar, .statusBar: []
        case .sidebar, .canvas, .inspector: [.columns]
        case .projectHeader, .newAgent, .overview, .tabs, .projects: [.sidebar]
        case .sidebarToggle, .search, .pick, .updates, .usage, .needsYou, .servers, .connections, .inspectorToggle: [.topbar]
        case .tabStrip: [.tabbar]
        case .yours: Set(LayoutSlot.forViews)
        case .agent, .terminal: []
        }
    }
}

/// A layout file is read strictly: every key is one this build knows.
enum LayoutKeys {
    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    static func refuseUnknown(in decoder: any Decoder, known: [String], of what: String) throws {
        guard let all = try? decoder.container(keyedBy: AnyKey.self),
              let unknown = all.allKeys.first(where: { !known.contains($0.stringValue) }) else { return }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription:
            "\"\(PartFinding.plain(unknown.stringValue, limit: 60))\" is not something \(what) says: \(known.joined(separator: ", "))"))
    }
}
