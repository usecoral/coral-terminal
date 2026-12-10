import CoralKit
import CoralParts
import Foundation

/// A node of a layout's tree (`api: 2`, `docs/36` §10.1): the whole window as rows, columns and stacks of blocks, the
/// way herdr's layouts say it (per a survey of herdr's shared layouts), so what its gallery arranges can be
/// arranged here. A block is one of Coral's own pieces by name, or a view of the person's own.
///
///     { "id": "work", "type": "column", "size": { "weight": 2 }, "min": 420, "children": [
///       { "id": "title", "type": "block", "size": { "px": 48 }, "content": { "mod": "crew-board", "props": { "role": "header" } } },
///       { "id": "main", "type": "block", "content": "coral/canvas" } ] }
struct LayoutNode: Equatable, Sendable {
    /// What a command or a kept click names the node by. One node's in a layout.
    var id: String?
    var kind: Kind
    /// Its room along its parent: points, or a share of what the fixed ones leave. A share of 1 when left out.
    var size: LayoutSize?
    /// The least and the most room it takes along its parent, in points.
    var min: Double?
    var max: Double?
    /// Not shown until something shows it.
    var hidden = false
    /// A stack's child that shows, by its id; the first when left out.
    var active: String?
    /// What it paints behind whatever it holds (L6): a background, a border, corners, a shadow.
    var paint = LayoutPaint()
    /// Room inside its edges. Nil: Coral's own, which is its 8 points to the window's edge for a card that lies on it,
    /// and none anywhere else. Said, it is exactly the room, and nothing under the node keeps Coral's own.
    var padding: LayoutPadding?
    /// Room between a row's or a column's children. Nil: Coral's own 8 points between cards, none beside the bar.
    var gap: Double?
    /// How each side of the open tab is framed (L8). Only the canvas's block says it.
    var pane: LayoutPaneFrame?
    /// The layout's look (L7): its theme, colors, fonts and the terminal's room. Only the root says it.
    var look = LayoutLook()
    /// A line drawn between a row's or a column's children (L4), in the room between them: `gap` and the line's own
    /// width.
    var divider: LayoutPaint.Border?
    /// Whether the lines between a row's or a column's children drag (L4). Nil: they do, as herdr's.
    var resizable: Bool?
    /// Mods floating over the node (L10), each on one of its edges.
    var floating: [LayoutFloat] = []
    /// The mod a right-click on a terminal opens in place of Coral's own menu, and the one that draws Coral's plain
    /// notices (L11), by their folders' names, in herdr's words (`terminal_menu`, `toast`). Only the root says them.
    var menu: String?
    var notices: String?
    /// A stack's plain strip of tabs over its child that shows (K6, herdr's `"header": { "content": "tabs" }`): its
    /// height in points. Nil: no strip.
    var tabs: Double?
    /// What a stack's strip calls this child (herdr's `title`); its place, from 1, when left out.
    var title: String?
    /// herdr's `movable`: whether panes drag by a grip inside a split tab. Read and kept; Coral's split tabs swap
    /// sides from their menu and never drag by a grip, so `false` is what Coral does anyway (K6).
    var movable: Bool?
    /// Who draws the window's top and where its buttons sit (P8.11, herdr's `titlebar` and `traffic_lights`). Only the
    /// root says it; nil: Coral's own.
    var titlebar: LayoutTitlebar?
    /// herdr's `window_drag`: dragging the node moves the window, a double-click does what the system's title bar does.
    var dragsWindow = false

    enum Kind: Equatable, Sendable {
        /// Children side by side.
        case row([LayoutNode])
        /// Children one under another.
        case column([LayoutNode])
        /// One child shows at a time.
        case stack([LayoutNode])
        case block(LayoutElement)
    }

    init(id: String? = nil, _ kind: Kind, size: LayoutSize? = nil, min: Double? = nil, max: Double? = nil,
         hidden: Bool = false, active: String? = nil) {
        self.id = id
        self.kind = kind
        self.size = size
        self.min = min
        self.max = max
        self.hidden = hidden
        self.active = active
    }

    static func block(_ element: LayoutElement, id: String? = nil, size: LayoutSize? = nil) -> LayoutNode {
        LayoutNode(id: id, .block(element), size: size)
    }

    // MARK: Limits

    /// How far a tree nests and how much it holds. herdr's shared layouts reach 10 levels, 38 nodes and 22 view
    /// blocks (the survey); past these a file is a mistake or a try at filling the window.
    static let depthLimit = 12
    static let nodeLimit = 64
    static let viewLimit = 24
    /// How far a view's `props` nest.
    static let propsDepth = 8
    /// The longest a stack tab's words are.
    static let titleLimit = 40
    /// A stack's strip of tabs: herdr's 30 when left out.
    static let tabsHeight = 20.0...60.0

    // MARK: Walking

    var children: [LayoutNode] {
        switch kind {
        case .row(let children), .column(let children), .stack(let children): children
        case .block: []
        }
    }

    /// As a file and an error say what the node is.
    var typeName: String {
        switch kind {
        case .row: "row"
        case .column: "column"
        case .stack: "stack"
        case .block: "block"
        }
    }

    /// As an error names it: by its id when it has one.
    var words: String { id.map { "the \(typeName) \"\(PartFinding.plain($0, limit: 60))\"" } ?? "a \(typeName)" }

    /// How far the tree nests: 1 for a block alone. Stops counting just past the limit, so a file can't make it walk
    /// far.
    func depth(limit: Int = LayoutNode.depthLimit) -> Int {
        guard limit > 0 else { return 1 }
        return 1 + (children.map { $0.depth(limit: limit - 1) }.max() ?? 0)
    }

    /// Every node, parents before children, in the window's reading order. `always` is whether the node is on
    /// screen whatever is clicked: not hidden, under nothing hidden, and in no stack (a stack shows one child, so
    /// the others are away). What every layout must show is held to it (`docs/36` §10.3).
    func walk(always: Bool = true, _ visit: (_ node: LayoutNode, _ always: Bool) -> Void) {
        let shown = always && !hidden
        visit(self, shown)
        let stacked = if case .stack = kind { true } else { false }
        for child in children { child.walk(always: shown && !stacked, visit) }
    }

    var count: Int {
        var count = 0
        walk { _, _ in count += 1 }
        return count
    }

    /// Every block's piece, in reading order.
    var blocks: [LayoutElement] {
        var blocks: [LayoutElement] = []
        walk { node, _ in
            if case .block(let element) = node.kind { blocks.append(element) }
        }
        return blocks
    }

    /// Every block's piece that nothing hides: not hidden, under nothing hidden. A stack's faces all count.
    var shownBlocks: [LayoutElement] {
        guard !hidden else { return [] }
        if case .block(let element) = kind { return [element] }
        return children.flatMap(\.shownBlocks)
    }

    /// The pieces that are on screen whatever is clicked (`walk`).
    /// Whether a block of the open tab is on screen as the tree stands: not hidden, nor under anything hidden, and in
    /// each stack's face that shows (the child `active` names, else the first), as the solver reads it.
    var showsCanvas: Bool { shownCanvas != nil }

    /// What shows the first block of the open tab (P8.11): each hidden node on the way to it shown, each stack turned
    /// to the face that holds it. Nil when there is none, or a hidden node or a stack's face on the way has no id for a
    /// command to name.
    var canvasReveal: [LayoutClicks.Change]? {
        func reveal(_ node: LayoutNode, _ path: [Int]) -> [LayoutClicks.Change]?? {
            let key = LayoutClicks.key(id: node.id, path: path)
            if node.hidden, node.id == nil, node.kind == .block(.canvas) || node.children.contains(where: { reveal($0, []) != nil }) {
                return .some(nil)
            }
            let shown: [LayoutClicks.Change] = node.hidden ? [.show(key)] : []
            if node.kind == .block(.canvas) { return .some(shown) }
            for (index, child) in node.children.enumerated() {
                guard let found = reveal(child, path + [index]) else { continue }
                guard var changes = found else { return .some(nil) }
                // The face that shows: the child the stack's `active` names, else its first (as the solver reads it).
                let face = node.children.firstIndex { $0.id != nil && $0.id == node.active } ?? 0
                if case .stack = node.kind, index != face {
                    guard let id = child.id else { return .some(nil) }
                    changes.insert(.select(stack: key, child: id), at: 0)
                }
                return .some(shown + changes)
            }
            return nil
        }
        return reveal(self, []) ?? nil
    }

    var alwaysShown: Set<LayoutElement> {
        var shown: Set<LayoutElement> = []
        walk { node, always in
            if always, case .block(let element) = node.kind { shown.insert(element) }
        }
        return shown
    }

    // MARK: The window as lists (api 1)

    /// The window an `api: 1` file means: Coral's bar, the tab strip under it, the columns, the status strip. A
    /// strip whose list is empty takes no room.
    static func lists(_ columns: [LayoutElement]) -> LayoutNode {
        LayoutNode(id: "root", .column([
            .block(.topBar, id: "topbar"),
            .block(.tabBar, id: "tabbar"),
            LayoutNode(id: "columns", .row(columns.map { .block($0) })),
            .block(.statusBar, id: "statusbar"),
        ]))
    }

    /// The columns when the tree is the window an `api: 1` file means and nothing more: no sizes, nothing hidden.
    /// Nil for any other arrangement.
    var listColumns: [LayoutElement]? {
        guard case .column(let rows) = kind, isPlain, rows.count == 4, rows.allSatisfy(\.isPlain),
              rows[0].kind == .block(.topBar), rows[1].kind == .block(.tabBar), rows[3].kind == .block(.statusBar),
              case .row(let columns) = rows[2].kind else { return nil }
        var elements: [LayoutElement] = []
        for column in columns {
            guard case .block(let element) = column.kind else { return nil }
            // The sidebar and the inspector may have a width in points (L4: one dragged, or said by hand): the window
            // is the same window with another width.
            var plain = column
            if case .px = column.size, element == .sidebar || element == .inspector { plain.size = nil }
            guard plain.isPlain else { return nil }
            elements.append(element)
        }
        return elements
    }

    /// Nothing but what it is and what it's called.
    private var isPlain: Bool {
        size == nil && min == nil && max == nil && !hidden && active == nil && paint.isEmpty && padding == nil && gap == nil
            && pane?.isEmpty != false && look.isEmpty && divider == nil && resizable == nil && floating.isEmpty
            && menu == nil && notices == nil && tabs == nil && title == nil && movable == nil && titlebar == nil && !dragsWindow
    }

    // MARK: Checking

    /// What is wrong with the tree's own shape: how far it nests, how much it holds, ids, sizes, empty rows. What it
    /// places (one canvas, each of Coral's own once, what always shows) is the layout's to check.
    func checkShape() throws(CoralLayout.LoadError) {
        guard depth(limit: Self.depthLimit + 1) <= Self.depthLimit else { throw .deep(Self.depthLimit) }
        guard count <= Self.nodeLimit else { throw .large(Self.nodeLimit) }
        var ids: Set<String> = []
        var problem: CoralLayout.LoadError?
        walk { node, _ in
            guard problem == nil else { return }
            if let id = node.id {
                if !PartFiles.isID(id) {
                    problem = .node(node.words, "an id is lowercase letters, digits and dashes, 40 at most")
                } else if !ids.insert(id).inserted {
                    problem = .node(node.words, "another node has that id")
                }
            }
            problem = problem ?? node.ownProblem
            // A floating entry is named in the same space as the nodes: a command finds either by its id.
            for float in node.floating where problem == nil && !ids.insert(float.id).inserted {
                problem = .node(node.words, "another node or floating entry has the id \"\(float.id)\"")
            }
        }
        if let problem { throw problem }
        guard pictures.count <= LayoutPaint.pictureLimit else {
            throw .node("root", "a layout paints with \(LayoutPaint.pictureLimit) pictures at most")
        }
        // The look is the whole layout's (herdr reads it on any node and shows only the root's): said anywhere else
        // it would load and change nothing.
        for child in children {
            child.walk { node, _ in
                if problem == nil, !node.look.isEmpty { problem = .node(node.words, "only root says the look: \(LayoutLook.keys.joined(separator: ", "))") }
                // As herdr's: the menu and the notices are the window's, said once.
                if problem == nil, node.menu != nil || node.notices != nil {
                    problem = .node(node.words, "only root says terminal_menu and toast")
                }
                if problem == nil, node.titlebar != nil { problem = .node(node.words, "only root says titlebar and traffic_lights") }
            }
        }
        if let problem { throw problem }
        var shadows = 0
        walk { node, _ in
            if node.paint.shadow != nil { shadows += 1 }
        }
        guard shadows <= LayoutPaint.shadowLimit else {
            throw .node("root", "\(LayoutPaint.shadowLimit) nodes of a layout have a shadow at most")
        }
    }

    /// Every picture the tree paints with, each once.
    var pictures: Set<LayoutPicture> {
        var pictures: Set<LayoutPicture> = []
        walk { node, _ in
            if let picture = node.paint.background?.picture { pictures.insert(picture) }
            if let picture = node.pane?.background?.picture { pictures.insert(picture) }
        }
        return pictures
    }

    /// What is wrong with this node alone.
    private var ownProblem: CoralLayout.LoadError? {
        func refuse(_ why: String) -> CoralLayout.LoadError { .node(words, why) }
        if let problem = size?.problem { return refuse("size." + problem) }
        if let min, !(min.isFinite && min >= 0 && min <= 10_000) { return refuse("min is a number of points") }
        if let max, !(max.isFinite && max >= 1 && max <= 10_000) { return refuse("max is a number of points, 1 or more") }
        if let min, let max, min > max { return refuse("min is above max") }
        if case .block(.yours(let view)) = kind, let props = view.props, props.depth(limit: Self.propsDepth + 1) > Self.propsDepth {
            return refuse("props nests more than \(Self.propsDepth) deep")
        }
        if case .gradient(let colors, _)? = paint.background, !LayoutPaint.stops.contains(colors.count) {
            return refuse("gradient is \(LayoutPaint.stops.lowerBound) to \(LayoutPaint.stops.upperBound) colors")
        }
        if let width = paint.border?.width, !(width.isFinite && width >= 0 && width <= LayoutPaint.borderLimit) {
            return refuse("a border's width is a number of points, 0 to \(Int(LayoutPaint.borderLimit))")
        }
        for (key, points) in [("radius", paint.radius), ("padding", padding?.vertical), ("padding", padding?.horizontal), ("gap", gap)] {
            if let points, !(points.isFinite && points >= 0 && points <= LayoutPaint.roomLimit) {
                return refuse("\(key) is a number of points, 0 to \(Int(LayoutPaint.roomLimit))")
            }
        }
        if let width = divider?.width, !(width.isFinite && width >= 0 && width <= LayoutPaint.borderLimit) {
            return refuse("a divider's width is a number of points, 0 to \(Int(LayoutPaint.borderLimit))")
        }
        switch kind {
        case .block, .stack:
            if gap != nil { return refuse("only a row or a column has gap: it is the room between children") }
            if divider != nil { return refuse("only a row or a column has divider: it is a line between children") }
            if resizable != nil {
                return refuse("only a row or a column has resizable: it says whether the lines between its children drag")
            }
        case .row, .column: break
        }
        if pane != nil, kind != .block(.canvas) {
            return refuse("only coral/canvas's block has pane: it frames the open tab's sides")
        }
        if tabs != nil {
            guard case .stack(let children) = kind else { return refuse("only a stack has header: its strip of tabs") }
            if id == nil { return refuse("a stack with a strip of tabs needs an id, for its tabs to turn it") }
            if children.contains(where: { $0.id == nil }) { return refuse("a stack with a strip of tabs needs an id on each child") }
        }
        if let title {
            if title.isEmpty || title.count > Self.titleLimit { return refuse("title is a tab's words, 1 to \(Self.titleLimit) characters") }
            if title.unicodeScalars.contains(where: { [.format, .control].contains($0.properties.generalCategory) }) {
                return refuse("title has characters that don't show")
            }
            if PartCheck.trustWord(in: title) != nil { return refuse("title uses the words of Coral's own asks") }
        }
        switch kind {
        case .block:
            if active != nil { return refuse("only a stack has active") }
        case .row(let children), .column(let children):
            if children.isEmpty { return refuse("it has no children") }
            if active != nil { return refuse("only a stack has active") }
        case .stack(let children):
            if children.isEmpty { return refuse("it has no children") }
            if let active, !children.contains(where: { $0.id == active }) {
                return refuse("active names none of its children")
            }
        }
        return nil
    }

    // MARK: As a file

    /// The tree as a person would keep it: a node a line, children indented under their parent.
    func fileText(indent: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        func json(_ value: some Encodable) -> String {
            (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
        func number(_ value: Double) -> String {
            value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(value)
        }
        var fields: [String] = []
        if let id { fields.append("\"id\": \(json(id))") }
        fields.append("\"type\": \"\(typeName)\"")
        switch size {
        case .px(let points)?: fields.append("\"size\": { \"px\": \(number(points)) }")
        case .weight(let share)?: fields.append("\"size\": { \"weight\": \(number(share)) }")
        case nil: break
        }
        if let min { fields.append("\"min\": \(number(min))") }
        if let max { fields.append("\"max\": \(number(max))") }
        if hidden { fields.append("\"hidden\": true") }
        if let active { fields.append("\"active\": \(json(active))") }
        if let padding { fields.append("\"padding\": \(json(padding.json))") }
        if let gap { fields.append("\"gap\": \(number(gap))") }
        if let divider { fields.append("\"divider\": \(json(divider.json))") }
        if let resizable { fields.append("\"resizable\": \(resizable)") }
        if let background = paint.background { fields.append("\"background\": \(json(background.json))") }
        if let border = paint.border { fields.append("\"border\": \(json(border.json))") }
        if let radius = paint.radius { fields.append("\"radius\": \(number(radius))") }
        if let shadow = paint.shadow { fields.append("\"shadow\": \"\(shadow.rawValue)\"") }
        if let pane { fields.append("\"pane\": \(json(pane.json))") }
        if !floating.isEmpty { fields.append("\"floating\": \(json(JSONValue.array(floating.map(\.json))))") }
        if let theme = look.theme { fields.append("\"theme\": \(json(theme.json))") }
        if let colors = look.colorsJSON { fields.append("\"colors\": \(json(colors))") }
        if let font = look.font { fields.append("\"font\": \(json(font))") }
        if let size = look.fontSize { fields.append("\"font_size\": \(number(size))") }
        if let font = look.uiFont { fields.append("\"ui_font\": \(json(font))") }
        if let padding = look.terminalPadding { fields.append("\"terminal_padding\": \(json(padding.json))") }
        if let opacity = look.terminalOpacity { fields.append("\"terminal_opacity\": \(number(opacity))") }
        if let menu { fields.append("\"terminal_menu\": \(json(menu))") }
        if let notices { fields.append("\"toast\": \(json(notices))") }
        if let tabs { fields.append("\"header\": { \"content\": \"tabs\", \"height\": \(number(tabs)) }") }
        if let title { fields.append("\"title\": \(json(title))") }
        if let movable { fields.append("\"movable\": \(movable)") }
        for (key, value) in titlebar?.fields ?? [] { fields.append("\"\(key)\": \(json(value))") }
        if dragsWindow { fields.append("\"window_drag\": true") }
        if case .block(let element) = kind {
            if let name = element.name {
                fields.append("\"content\": \(json(name))")
            } else if let view = element.view {
                let props = view.props.map { ", \"props\": \(json($0))" } ?? ""
                fields.append("\"content\": { \"mod\": \(json(view.part))\(props) }")
            } else if case .terminal(let title) = element {
                fields.append("\"content\": { \"terminal\": \(json(title)) }")
            } else if element == .agent {
                fields.append("\"content\": { \"agent\": \"focused\" }")
            }
            return "{ " + fields.joined(separator: ", ") + " }"
        }
        let inner = children.map { indent + "  " + $0.fileText(indent: indent + "  ") }.joined(separator: ",\n")
        return "{ " + fields.joined(separator: ", ") + ", \"children\": [\n" + inner + " ] }"
    }
}

/// A node's room along its parent (`docs/36` §10.1): `{ "px": 240 }` or `{ "weight": 2 }`.
enum LayoutSize: Hashable, Sendable {
    case px(Double)
    /// A share of what the fixed ones leave.
    case weight(Double)

    /// Why no file, command or kept click may say it; nil for one that may. A point at least, a hundredth of a
    /// share: nothing is sized away to nothing (that is `hidden`'s to say).
    var problem: String? {
        switch self {
        case .px(let points) where !(points.isFinite && points >= 1 && points <= 10_000): "px is a number of points, 1 or more"
        case .weight(let share) where !(share.isFinite && share >= 0.01 && share <= 1_000): "weight is a share, 0.01 or more"
        default: nil
        }
    }
}

// MARK: Reading a file

extension LayoutNode: Decodable {
    private enum Keys: String, CodingKey, CaseIterable {
        case id, type, children, content, size, min, max, hidden, active
        case padding, gap, background, border, radius, shadow, pane, divider, resizable, floating
        case theme, colors, font
        case fontSize = "font_size"
        case uiFont = "ui_font"
        case terminalPadding = "terminal_padding"
        case terminalOpacity = "terminal_opacity"
        case terminalMenu = "terminal_menu"
        case toast
        case header, title, movable
        case titlebar
        case trafficLights = "traffic_lights"
        case windowDrag = "window_drag"
    }

    private enum ContentKeys: String, CodingKey, CaseIterable {
        /// `part` is what a mod's block said before M1, still read.
        case mod, part, props
        /// herdr's own (L12): one agent's tab, one Terminal by its title, and the open tab with how its sides are
        /// framed (`{ "tab": "active", "pane": { … } }`, read as `coral/canvas` with the block's own `pane`).
        case agent, terminal, tab, pane
    }

    private enum SizeKeys: String, CodingKey, CaseIterable {
        case px, weight
    }

    /// Every key a node of a file may say, for a file brought over from herdr (`HerdrLayout`): what isn't one is set
    /// aside there, before the strict read here.
    static let fileKeys: Set<String> = Set(Keys.allCases.map(\.rawValue))

    /// What herdr's layouts say on a node that this Coral doesn't draw yet (the survey lists each with its step). Its
    /// own refusal, so a file from the gallery says what is missing, not that a word is misspelled.
    static let notYet: Set<String> = [
        "focus", "preview",
        "terminal_line_height", "terminal_scroll_speed", "window_blur",
    ]

    /// Read strictly, as the rest of a layout file: a key this build doesn't know is an error.
    init(from decoder: any Decoder) throws {
        func refuse(_ why: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: why))
        }
        // Two steps of the path a level (`children`, then its place), after the root's own one.
        guard decoder.codingPath.count <= 2 * Self.depthLimit else {
            throw refuse("root nests more than \(Self.depthLimit) deep")
        }
        guard let all = try? decoder.container(keyedBy: LayoutKeys.AnyKey.self),
              let container = try? decoder.container(keyedBy: Keys.self) else {
            throw refuse("a node is { \"type\": \"row\" | \"column\" | \"stack\" | \"block\", … }")
        }
        for key in all.allKeys.map(\.stringValue).sorted() where Keys(rawValue: key) == nil {
            let word = PartFinding.plain(key, limit: 60)
            throw refuse(Self.notYet.contains(key)
                ? "\"\(word)\" is not drawn by this Coral yet"
                : "\"\(word)\" is not something a node says: \(Keys.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        guard let type = try? container.decode(String.self, forKey: .type) else {
            throw refuse("a node needs \"type\": row, column, stack or block")
        }
        if container.contains(.id) {
            guard let id = try? container.decode(String.self, forKey: .id) else { throw refuse("id is a name in quotes") }
            self.id = id
        }
        if container.contains(.size) {
            guard let size = try? container.nestedContainer(keyedBy: SizeKeys.self, forKey: .size),
                  let any = try? container.nestedContainer(keyedBy: LayoutKeys.AnyKey.self, forKey: .size),
                  any.allKeys.count == 1, let key = SizeKeys(rawValue: any.allKeys[0].stringValue),
                  let value = try? size.decode(Double.self, forKey: key) else {
                // `min` and `max` are the node's own, beside its size (G2: an agent wrote { "weight": 1.22, "min": 140 }).
                let said = Set((try? container.nestedContainer(keyedBy: LayoutKeys.AnyKey.self, forKey: .size))?.allKeys.map(\.stringValue) ?? [])
                let inside = [Keys.min, .max].map(\.rawValue).filter(said.contains)
                let words = inside.isEmpty ? "" : "; \(inside.joined(separator: " and ")) \(inside.count == 1 ? "goes" : "go") beside size, not in it: "
                    + "\"size\": { \"weight\": 2 }, \"\(inside[0])\": 140"
                throw refuse("size is { \"px\": 240 } or { \"weight\": 2 }" + words)
            }
            self.size = key == .px ? .px(value) : .weight(value)
        }
        for key in [Keys.min, .max] where container.contains(key) {
            guard let value = try? container.decode(Double.self, forKey: key) else {
                throw refuse("\(key.rawValue) is a number of points")
            }
            if key == .min { min = value } else { max = value }
        }
        if container.contains(.hidden) {
            guard let hidden = try? container.decode(Bool.self, forKey: .hidden) else { throw refuse("hidden is true or false") }
            self.hidden = hidden
        }
        if container.contains(.active) {
            guard let active = try? container.decode(String.self, forKey: .active) else {
                throw refuse("active is a child's id")
            }
            self.active = active
        }
        // Paint and room (L6). Each is read as a value and held by its own words.
        do {
            func value(_ key: Keys) throws -> JSONValue? {
                container.contains(key) ? try container.decode(JSONValue.self, forKey: key) : nil
            }
            if let said = try value(.background) { paint.background = try LayoutPaint.background(said) }
            if let said = try value(.border) { paint.border = try LayoutPaint.border(said) }
            if let said = try value(.radius) { paint.radius = try LayoutPaint.points(said, of: "radius") }
            if let said = try value(.shadow) { paint.shadow = try LayoutPaint.shadow(said) }
            if let said = try value(.padding) { padding = try LayoutPadding(said) }
            if let said = try value(.gap) { gap = try LayoutPaint.points(said, of: "gap") }
            if let said = try value(.divider) { divider = try LayoutPaint.border(said, of: "divider") }
            if let said = try value(.resizable) {
                guard case .bool(let drags) = said else { throw LayoutPaintProblem(words: "resizable is true or false") }
                resizable = drags
            }
            if let said = try value(.pane) { pane = try LayoutPaneFrame(said) }
            if let said = try value(.floating) {
                guard case .array(let entries) = said else { throw LayoutPaintProblem(words: "floating is a list: [ { \"id\": …, \"content\": { \"mod\": … } } ]") }
                guard entries.count <= LayoutFloat.perNode else {
                    throw LayoutPaintProblem(words: "\(LayoutFloat.perNode) mods float over one node at most")
                }
                floating = try entries.map { entry throws(LayoutPaintProblem) in try LayoutFloat(entry) }
            }
            // The look (L7).
            if let said = try value(.theme) { look.theme = try LayoutLook.theme(said) }
            if let said = try value(.colors) { look.colors = try LayoutLook.colors(said) }
            if let said = try value(.font) { look.font = try LayoutLook.fontName(said, of: "font") }
            if let said = try value(.fontSize) { look.fontSize = try LayoutLook.fontSize(said) }
            if let said = try value(.uiFont) { look.uiFont = try LayoutLook.fontName(said, of: "ui_font") }
            if let said = try value(.terminalPadding) { look.terminalPadding = try LayoutLook.terminalPadding(said) }
            if let said = try value(.terminalOpacity) { look.terminalOpacity = try LayoutLook.terminalOpacity(said) }
            // The menu and the notices (L11): a mod's folder, as herdr names one. Not `{ "mod": … }`: herdr's file
            // says the bare name, and a gallery file is brought over as it is.
            for key in [Keys.terminalMenu, .toast] {
                guard let said = try value(key) else { continue }
                guard case .string(let name) = said, PartFiles.isID(name) else {
                    throw LayoutPaintProblem(words: "\(key.rawValue) is a mod's folder name: lowercase letters, digits and dashes")
                }
                if key == .toast { notices = name } else { menu = name }
            }
            // A stack's strip of tabs (K6): herdr's `{ "content": "tabs", "height": 30 }`, or the bare "tabs" its guide
            // says. A header mod on a stack is not drawn yet.
            if let said = try value(.header) {
                tabs = try Self.tabs(said)
            }
            if let said = try value(.title) {
                guard case .string(let words) = said else { throw LayoutPaintProblem(words: "title is a tab's words in quotes") }
                title = words
            }
            if let said = try value(.movable) {
                guard case .bool(let drags) = said else { throw LayoutPaintProblem(words: "movable is true or false") }
                movable = drags
            }
            titlebar = try LayoutTitlebar(titlebar: try value(.titlebar), lights: try value(.trafficLights))
            if let said = try value(.windowDrag) {
                guard case .bool(let drags) = said else { throw LayoutPaintProblem(words: "window_drag is true or false") }
                dragsWindow = drags
            }
        } catch let problem as LayoutPaintProblem {
            throw refuse(problem.words)
        }
        switch type {
        case "block":
            guard !container.contains(.children) else { throw refuse("a block has content, not children") }
            let (element, framing) = try Self.content(container, refuse)
            kind = .block(element)
            // herdr says how the open tab's sides are framed inside the content; Coral's file says it on the block.
            if let framing {
                guard pane == nil else { throw refuse("pane is said once: on the block or in its content, not both") }
                pane = try Self.paneFrame(framing, refuse)
            }
        case "row", "column", "stack":
            guard !container.contains(.content) else { throw refuse("a \(type) has children, not content") }
            guard container.contains(.children) else { throw refuse("a \(type) needs children") }
            // The children's own refusals pass through as they are: they say where.
            let children = try container.decode([LayoutNode].self, forKey: .children)
            kind = type == "row" ? .row(children) : type == "column" ? .column(children) : .stack(children)
        default:
            throw refuse("\"\(PartFinding.plain(type, limit: 60))\" is not a type: row, column, stack or block")
        }
    }

    /// A stack's `header`: "tabs", or `{ "content": "tabs", "height": 30 }`.
    static func tabs(_ said: JSONValue) throws(LayoutPaintProblem) -> Double {
        let shape = "header is \"tabs\" or { \"content\": \"tabs\", \"height\": 30 }"
        if said == .string("tabs") { return 30 }
        guard case .object(let fields) = said else { throw LayoutPaintProblem(words: shape) }
        if let unknown = fields.keys.sorted().first(where: { !["content", "height"].contains($0) }) {
            throw LayoutPaintProblem(words: "\"\(PartFinding.plain(unknown, limit: 60))\" is not something a stack's header says: content, height")
        }
        switch fields["content"] {
        case .string("tabs")?: break
        case .object(let content)? where content["mod"] != nil:
            throw LayoutPaintProblem(words: "a stack's header as a mod is not drawn by this Coral yet: say \"tabs\" for Coral's strip")
        default: throw LayoutPaintProblem(words: shape)
        }
        guard let height = fields["height"] else { return 30 }
        guard case .number(let points) = height, points.isFinite, LayoutNode.tabsHeight.contains(points) else {
            throw LayoutPaintProblem(words: "a stack's header height is \(Int(LayoutNode.tabsHeight.lowerBound)) to \(Int(LayoutNode.tabsHeight.upperBound)) points")
        }
        return points
    }

    /// herdr's `pane` inside `{ "tab": "active", … }`, read as the block's own.
    private static func paneFrame(_ said: JSONValue, _ refuse: (String) -> DecodingError) throws -> LayoutPaneFrame {
        let read: Result<LayoutPaneFrame, LayoutPaintProblem> = Result { () throws(LayoutPaintProblem) in try LayoutPaneFrame(said) }
        switch read {
        case .success(let frame): return frame
        case .failure(let problem): throw refuse(problem.words)
        }
    }

    /// A block's content: one of Coral's own by name (`"coral/canvas"`), a view of the person's own with what this
    /// place of it is for (`{ "mod": "crew-board", "props": { "role": "wall" } }`), or herdr's words for a tab (L12):
    /// `{ "agent": "focused" }`, `{ "terminal": "bench --watch" }`, `{ "tab": "active" }`. The second value is a
    /// `pane` said inside `{ "tab": … }`, as herdr says it.
    private static func content(_ container: KeyedDecodingContainer<Keys>,
                                _ refuse: (String) -> DecodingError) throws -> (LayoutElement, JSONValue?) {
        guard container.contains(.content) else { throw refuse("a block needs content") }
        if let named = try? container.decode(String.self, forKey: .content) {
            guard let element = LayoutElement.builtIn.first(where: { $0.name == named })?.element else {
                throw refuse("unknown element \(PartFinding.plain(named, limit: 60))")
            }
            return (element, nil)
        }
        guard let view = try? container.nestedContainer(keyedBy: ContentKeys.self, forKey: .content),
              let all = try? container.nestedContainer(keyedBy: LayoutKeys.AnyKey.self, forKey: .content) else {
            throw refuse("content is a name, as \"coral/canvas\", or a mod, as { \"mod\": \"deploys\" }")
        }
        if let unknown = all.allKeys.map(\.stringValue).sorted().first(where: { ContentKeys(rawValue: $0) == nil }) {
            throw refuse("\"\(PartFinding.plain(unknown, limit: 60))\" is not something a block's content says: mod, props, agent, terminal, tab")
        }
        // One thing a block holds: a mod, an agent, a Terminal or the open tab.
        let said = [ContentKeys.mod, .part, .agent, .terminal, .tab].filter { view.contains($0) }
        guard said.count == 1 else {
            if said.isEmpty { throw refuse("content says what the block holds: mod, agent, terminal or tab") }
            if said == [.mod, .part] { throw refuse("a block's content says \"mod\" once, not \"part\" too") }
            throw refuse("a block holds one thing: \(said.map { "\"\($0.rawValue)\"" }.joined(separator: " or "))")
        }
        if view.contains(.pane), said != [.tab] {
            throw refuse("pane frames the open tab's sides: only { \"tab\": \"active\" } says it in its content")
        }
        if view.contains(.props), !(said == [.mod] || said == [.part]) { throw refuse("props is a mod's: what this place of it is for") }
        switch said[0] {
        case .agent:
            guard (try? view.decode(String.self, forKey: .agent)) == "focused" else {
                throw refuse("agent is \"focused\": the agent picked in a list, else the open tab's, else the first")
            }
            return (.agent, nil)
        case .terminal:
            guard let title = try? view.decode(String.self, forKey: .terminal) else {
                throw refuse("terminal is a tab's title in quotes, or \"none\"")
            }
            if let problem = LayoutElement.titleProblem(title) { throw refuse(problem) }
            return (.terminal(title), nil)
        case .tab:
            guard (try? view.decode(String.self, forKey: .tab)) == "active" else {
                throw refuse("tab is \"active\": the open tab, as \"coral/canvas\" is")
            }
            let framing = view.contains(.pane) ? try? view.decode(JSONValue.self, forKey: .pane) : nil
            if view.contains(.pane), framing == nil { throw refuse("pane is { … }: how the open tab's sides are framed") }
            return (.canvas, framing)
        default:
            break
        }
        guard let part = try? view.decode(String.self, forKey: view.contains(.mod) ? .mod : .part) else {
            throw refuse("a mod's content needs \"mod\": its folder's name")
        }
        guard PartFiles.isID(part) else {
            throw refuse("\"\(PartFinding.plain(part, limit: 60))\" is not a mod's name: lowercase letters, digits and dashes")
        }
        var props: JSONValue?
        if view.contains(.props) {
            guard let value = try? view.decode(JSONValue.self, forKey: .props), case .object = value else {
                throw refuse("props is { … }: what this place of the mod is for")
            }
            props = value
        }
        return (.yours(LayoutView(part, props: props)), nil)
    }
}

extension LayoutNode: Encodable {
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encode(typeName, forKey: .type)
        switch size {
        case .px(let points)?:
            var size = container.nestedContainer(keyedBy: SizeKeys.self, forKey: .size)
            try size.encode(points, forKey: .px)
        case .weight(let share)?:
            var size = container.nestedContainer(keyedBy: SizeKeys.self, forKey: .size)
            try size.encode(share, forKey: .weight)
        case nil: break
        }
        try container.encodeIfPresent(min, forKey: .min)
        try container.encodeIfPresent(max, forKey: .max)
        if hidden { try container.encode(true, forKey: .hidden) }
        try container.encodeIfPresent(active, forKey: .active)
        try container.encodeIfPresent(padding?.json, forKey: .padding)
        try container.encodeIfPresent(gap, forKey: .gap)
        try container.encodeIfPresent(divider?.json, forKey: .divider)
        try container.encodeIfPresent(resizable, forKey: .resizable)
        try container.encodeIfPresent(paint.background?.json, forKey: .background)
        try container.encodeIfPresent(paint.border?.json, forKey: .border)
        try container.encodeIfPresent(paint.radius, forKey: .radius)
        try container.encodeIfPresent(paint.shadow?.rawValue, forKey: .shadow)
        try container.encodeIfPresent(pane?.json, forKey: .pane)
        if !floating.isEmpty { try container.encode(JSONValue.array(floating.map(\.json)), forKey: .floating) }
        try container.encodeIfPresent(look.theme?.json, forKey: .theme)
        try container.encodeIfPresent(look.colorsJSON, forKey: .colors)
        try container.encodeIfPresent(look.font, forKey: .font)
        try container.encodeIfPresent(look.fontSize, forKey: .fontSize)
        try container.encodeIfPresent(look.uiFont, forKey: .uiFont)
        try container.encodeIfPresent(look.terminalPadding?.json, forKey: .terminalPadding)
        try container.encodeIfPresent(look.terminalOpacity, forKey: .terminalOpacity)
        try container.encodeIfPresent(menu, forKey: .terminalMenu)
        try container.encodeIfPresent(notices, forKey: .toast)
        if let tabs { try container.encode(JSONValue.object(["content": .string("tabs"), "height": .number(tabs)]), forKey: .header) }
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(movable, forKey: .movable)
        switch kind {
        case .row(let children), .column(let children), .stack(let children):
            try container.encode(children, forKey: .children)
        case .block(let element):
            if let name = element.name {
                try container.encode(name, forKey: .content)
            } else if let view = element.view {
                var content = container.nestedContainer(keyedBy: ContentKeys.self, forKey: .content)
                try content.encode(view.part, forKey: .mod)
                try content.encodeIfPresent(view.props, forKey: .props)
            } else if element.holdsTab {
                try container.encode(element, forKey: .content)
            }
        }
    }
}

extension JSONValue {
    /// How far the value nests: 1 for a plain one. Stops counting past `limit`.
    func depth(limit: Int) -> Int {
        guard limit > 0 else { return 1 }
        switch self {
        case .array(let values): return 1 + (values.map { $0.depth(limit: limit - 1) }.max() ?? 0)
        case .object(let values): return 1 + (values.values.map { $0.depth(limit: limit - 1) }.max() ?? 0)
        default: return 1
        }
    }
}
