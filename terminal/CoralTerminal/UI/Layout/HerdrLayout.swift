import CoralKit
import CoralParts
import Foundation

/// P8.8 (decided 2026-11-24: a herdr layout is translated on the way in): herdr's layout file said as Coral's, so it
/// loads, and is checked, as any layout does. Coral's grammar is herdr's (docs/36 §10.1), with three differences a
/// file from herdr's gallery always meets, and this is where each is answered:
///
/// - **The file is the tree itself**, with `cloned_from` and the gallery's `preview` beside the root's own keys, not
///   Coral's `{ "name", "api", "root" }`. It becomes Coral's `api: 2` file called after its own file.
/// - **Colors go by Coral's names** (§10.7, §10.9): herdr's `canvas` (behind the cards) is `chrome`, its `border` is
///   `hairline`, its `background` is `surface` on a node and `canvas` (the tab's card) in a tab's frame and a look's
///   `colors`, and so on. A color, a line or a picture Coral can't take after that is set aside: Coral's own is drawn
///   there instead. Each is tried with the reader the file is then read by, so nothing set aside here would have loaded.
/// - **Every layout shows needs you, search and a way to switch** (§10.3), and herdr's have none of them. What is
///   missing is added as one strip over the open tab's column, where Coral's own bar sits in herdr's own arrangement.
///
/// The window's top is read as herdr reads it (P8.11): `titlebar`, `traffic_lights` and `window_drag` are Coral's
/// words too, and a root that says no `titlebar` gets herdr's default, `"system"`. What Coral doesn't draw yet (any
/// key a node can't say here) is set aside. Each change
/// is said in plain words, for the card. Anything else stays as the author said it, so a file Coral can't read still
/// says why. Only Coral's copy changes: the author's bytes are never written.
enum HerdrLayout {
    struct Translated: Equatable, Sendable {
        /// Coral's file.
        var data: Data
        /// What the window won't show of the author's, in plain words, each once.
        var setAside: [String] = []
        /// Coral's own pieces put in, in plain words.
        var added: [String] = []
    }

    /// herdr's file as Coral's, called `name`. Nil when `data` isn't herdr's shape: a file that says `api`, `name` or
    /// `root` is Coral's, and one whose top isn't a node is no layout at all.
    static func translate(_ data: Data, name: String) -> Translated? {
        guard case .object(var root)? = try? JSONDecoder().decode(JSONValue.self, from: data),
              root["api"] == nil, root["name"] == nil, root["root"] == nil, root["type"]?.string != nil else { return nil }
        var file: [String: JSONValue] = ["name": .string(name), "api": .number(2)]
        if let cloned = root.removeValue(forKey: "cloned_from") { file["cloned_from"] = cloned }
        // The picture herdr's gallery shows: Coral's list draws its own.
        root["preview"] = nil

        var notes = Notes()
        var tree = JSONValue.object(root)
        node(&tree, isRoot: true, notes: &notes)
        notes.added = requiredPieces(&tree)
        file["root"] = tree

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let out = try? encoder.encode(JSONValue.object(file)) else { return nil }
        return Translated(data: out, setAside: notes.said, added: notes.added)
    }

    /// The name a herdr file's layout takes here: its file's name in lowercase with dashes (`My_Layout.json` is
    /// `my-layout`), else `added`.
    static func name(ofFile file: String) -> String {
        let base = file.lowercased().hasSuffix(".json") ? String(file.dropLast(".json".count)) : file
        let plain = String(base.lowercased().map { $0 == "_" || $0 == "." || $0 == " " ? "-" : $0 })
        return PartFiles.isID(plain) ? plain : "added"
    }

    /// The most things set aside the card names one by one; the rest are counted.
    static let setAsideShown = 12

    private struct Notes {
        private var setAside: [String] = []
        private var seen: Set<String> = []
        var added: [String] = []
        mutating func aside(_ words: String) {
            if seen.insert(words).inserted { setAside.append(words) }
        }
        /// Each once, the first `setAsideShown`, then how many more.
        var said: [String] {
            guard setAside.count > HerdrLayout.setAsideShown else { return setAside }
            return Array(setAside.prefix(HerdrLayout.setAsideShown)) + ["and \(setAside.count - HerdrLayout.setAsideShown) more"]
        }
    }

    // MARK: Nodes

    /// What herdr says that Coral doesn't draw, in words for the card.
    static func words(for key: String, _ value: JSONValue?) -> String {
        switch key {
        case "titlebar": "the title bar"
        case "traffic_lights": "where the window buttons sit"
        case "window_drag": "dragging the window by a block"
        case "focus": "a focus line on a block"
        case "link_handlers": "link handlers"
        case "font_weight": "font weight"
        case "message_box": "the message box"
        case "terminal_line_height": "terminal line height"
        case "terminal_scroll_speed": "terminal scroll speed"
        case "window_blur": "window blur"
        case "preview": "a preview picture"
        default: "\"\(PartFinding.plain(key, limit: 40))\""
        }
    }

    private static func node(_ value: inout JSONValue, isRoot: Bool, notes: inout Notes) {
        guard case .object(var object) = value else { return }
        // herdr reads a word said as `null` as not said (its optional fields).
        for key in object.keys where object[key] == .null { object[key] = nil }
        if isRoot { titlebar(&object, notes: &notes) }
        // herdr draws no air of its own: what the root says no padding for, and a row or a column no gap for, is 0
        // there. Said so here, Coral's own 8 points (to the window's edge, between cards) aren't added.
        if isRoot, object["padding"] == nil { object["padding"] = .number(0) }
        if let type = object["type"]?.string, type == "row" || type == "column", object["gap"] == nil { object["gap"] = .number(0) }
        for key in object.keys.sorted() where !LayoutNode.fileKeys.contains(key) {
            notes.aside(words(for: key, object[key]))
            object[key] = nil
        }
        if !isRoot {
            // herdr reads the look, the menu and the notices on the root only: said elsewhere they change nothing
            // there either, so they go without a word.
            for key in LayoutLook.keys + ["terminal_menu", "toast", "titlebar", "traffic_lights"] { object[key] = nil }
        }
        // Shapes herdr reads and Coral refuses, put in Coral's words where nothing shows differently: `resizable` on
        // a block (it means nothing there in herdr either), and a block sized to nothing, which is hidden here.
        if object["type"]?.string == "block" {
            object["resizable"] = nil
            // herdr reads a block's content and passes over an empty `children` beside it, as the gallery's chat
            // layouts say.
            if object["children"]?.array?.isEmpty == true { object["children"] = nil }
            if case .object(let size)? = object["size"], case .number(let points)? = size["px"], points == 0 {
                object["size"] = nil
                object["hidden"] = .bool(true)
            }
        }
        paint(&object, background: "surface", notes: &notes)
        // A tab's frame: on the block, or inside `{ "tab": "active", "pane": … }` as herdr says it.
        object["pane"] = object["pane"].map { frame($0, notes: &notes) }
        if case .object(var content)? = object["content"], let pane = content["pane"] {
            content["pane"] = frame(pane, notes: &notes)
            object["content"] = .object(content)
        }
        if let colors = object["colors"] {
            object["colors"] = lookColors(colors, notes: &notes)
        }
        if case .array(var children)? = object["children"] {
            for index in children.indices { node(&children[index], isRoot: false, notes: &notes) }
            // A row, a column or a stack with nothing in it draws nothing in herdr: it goes. One that empties its
            // parent is kept, so the reason the file can't load still names it.
            let kept = children.filter { child in
                !(child["type"]?.string != "block" && child["children"]?.array?.isEmpty == true && child["floating"] == nil)
            }
            if !kept.isEmpty, kept.count < children.count {
                object["children"] = .array(kept)
                // A stack whose face went with it shows its first face, as one that says none does.
                if let active = object["active"]?.string, !kept.contains(where: { $0["id"]?.string == active }) {
                    object["active"] = nil
                }
            } else {
                object["children"] = .array(children)
            }
        }
        value = .object(object)
    }

    /// The root's title bar as herdr reads it: `"system"` when it says none (herdr's default), `traffic_lights` only
    /// with `"none"` (herdr moves the buttons only then), and either set aside when Coral can't take what it says.
    private static func titlebar(_ root: inout [String: JSONValue], notes: inout Notes) {
        if root["titlebar"] == nil { root["titlebar"] = .string(LayoutTitlebar.Kind.system.rawValue) }
        if root["titlebar"] != .string(LayoutTitlebar.Kind.layout.rawValue) { root["traffic_lights"] = nil }
        do throws(LayoutPaintProblem) {
            _ = try LayoutTitlebar(titlebar: root["titlebar"], lights: root["traffic_lights"])
        } catch {
            if root["traffic_lights"] != nil {
                notes.aside(words(for: "traffic_lights", root["traffic_lights"]))
                root["traffic_lights"] = nil
                if (try? LayoutTitlebar(titlebar: root["titlebar"], lights: nil)) != nil { return }
            }
            // A word herdr wouldn't read either: herdr's own default.
            notes.aside(words(for: "titlebar", root["titlebar"]))
            root["titlebar"] = .string(LayoutTitlebar.Kind.system.rawValue)
            root["traffic_lights"] = nil
        }
    }

    /// A tab's frame (`LayoutPaneFrame`): what it can't say set aside, its paint renamed with herdr's `background`
    /// as the tab's own card.
    private static func frame(_ value: JSONValue, notes: inout Notes) -> JSONValue {
        guard case .object(var pane) = value else { return value }
        for key in pane.keys.sorted() where !LayoutPaneFrame.keys.contains(key) {
            notes.aside("\"\(PartFinding.plain(key, limit: 40))\" in a tab's frame")
            pane[key] = nil
        }
        // Its header the same way (herdr's `program_background`: the header in the running program's color).
        if case .object(var header)? = pane["header"] {
            for key in header.keys.sorted() where !LayoutPaneFrame.headerKeys.contains(key) {
                notes.aside(key == "program_background" ? "a tab's header in its program's color" : "\"\(PartFinding.plain(key, limit: 40))\" in a tab's header")
                header[key] = nil
            }
            pane["header"] = .object(header)
        }
        paint(&pane, background: "canvas", notes: &notes)
        return .object(pane)
    }

    // MARK: Colors

    /// herdr's name for a color Coral says by another. `background`: what herdr's `background` is here.
    static func paintName(_ word: String, background: String) -> String {
        switch word {
        case "canvas", "chrome": "chrome"
        case "background": background
        case "surface", "raised", "popover": "surface"
        case "border", "input", "ring": "hairline"
        case "foreground": "text"
        case "muted": "textMuted"
        case "dim": "textFaint"
        case "hover", "selected": "overlay"
        default: word
        }
    }

    private static func color(_ value: JSONValue, background: String) -> JSONValue {
        guard let word = value.string, !word.hasPrefix("#") else { return value }
        return .string(paintName(word, background: background))
    }

    /// A node's or a tab frame's `background`, `border`, `divider` and `focus`, renamed, each tried as the file will
    /// be read; one Coral can't take is set aside and Coral's own is drawn.
    private static func paint(_ object: inout [String: JSONValue], background: String, notes: inout Notes) {
        if var said = object["background"] {
            switch said {
            case .string: said = color(said, background: background)
            case .object(var fields):
                if case .array(let stops)? = fields["gradient"] { fields["gradient"] = .array(stops.map { color($0, background: background) }) }
                said = .object(fields)
            default: break
            }
            do throws(LayoutPaintProblem) {
                _ = try LayoutPaint.background(said)
                object["background"] = said
            } catch {
                notes.aside(said["image"] != nil ? "a background picture" : "a background color")
                object["background"] = nil
            }
        }
        for key in ["border", "divider", "focus"] {
            guard case .object(var line)? = object[key] else { continue }
            if let said = line["color"] { line["color"] = color(said, background: background) }
            do throws(LayoutPaintProblem) {
                _ = try LayoutPaint.border(.object(line), of: key)
                object[key] = .object(line)
            } catch {
                notes.aside(key == "divider" ? "a divider's color" : key == "focus" ? "the open tab's line" : "a border's color")
                object[key] = nil
            }
        }
    }

    /// herdr's name for a color of a look (`colors`), by Coral's hints (`LayoutLook.colorHint`).
    static func lookName(_ word: String) -> String {
        switch word {
        case "canvas": "chrome"
        case "background": "canvas"
        case "foreground": "text"
        case "terminal_foreground": "terminalText"
        case "popover", "raised": "surface"
        case "border", "input", "ring": "hairline"
        case "hover", "selected": "overlay"
        case "muted": "textMuted"
        case "dim": "textFaint"
        default: word
        }
    }

    /// A look's `colors`, renamed. Names Coral already says win over herdr's for the same color; a color Coral can't
    /// take (none by that name, not hex, Coral's own amber) is set aside, each tried as `LayoutLook.colors` reads it.
    private static func lookColors(_ value: JSONValue, notes: inout Notes) -> JSONValue? {
        guard case .object(let said) = value else { return value }
        var out: [String: JSONValue] = [:]
        let own = said.keys.filter { $0 != "canvas" && LayoutLook.colorNames.contains($0) }.sorted()
        let renamed = said.keys.filter { !own.contains($0) }.sorted()
        for word in own + renamed {
            let name = lookName(word)
            guard let color = said[word] else { continue }
            guard out[name] == nil else {
                notes.aside("the \"\(PartFinding.plain(word, limit: 40))\" color")
                continue
            }
            do throws(LayoutPaintProblem) {
                _ = try LayoutLook.colors(.object([name: color]))
                out[name] = color
            } catch {
                notes.aside("the \"\(PartFinding.plain(word, limit: 40))\" color")
            }
        }
        return out.isEmpty ? nil : .object(out)
    }

    // MARK: What every layout shows

    /// Adds what §10.3 holds every layout to and the file lacks, as one strip 28 points tall (herdr's own status
    /// strip; each piece needs 24): Coral's tab strip, search and needs you, in the order Coral's own bar reads. It
    /// goes over the open tab's branch in the nearest column that is in no stack and not hidden (herdr's own
    /// arrangement: the bar over the work area), else over the whole window. What it added, in plain words.
    private static func requiredPieces(_ tree: inout JSONValue) -> [String] {
        var contents: [String] = []
        var ids: Set<String> = []
        walk(tree) { node in
            if let content = node["content"]?.string { contents.append(content) }
            if let id = node["id"]?.string { ids.insert(id) }
            for float in node["floating"]?.array ?? [] { if let id = float["id"]?.string { ids.insert(id) } }
        }
        let missing: [(element: String, id: String, words: String)] = [
            ("coral/tab-strip", "coral-tab-strip", "tab strip"),
            ("coral/search", "coral-search", "search"),
            ("coral/needs-you", "coral-needs-you", "needs you"),
        ].filter { piece in
            if piece.element == "coral/tab-strip" { return !contents.contains(piece.element) && !contents.contains("coral/sidebar") }
            return !contents.contains(piece.element)
        }
        guard !missing.isEmpty, let path = canvasPath(tree) else { return [] }
        func free(_ id: String) -> String {
            var name = id
            var n = 2
            while ids.contains(name) { name = "\(id)-\(n)"; n += 1 }
            ids.insert(name)
            return name
        }
        // The first piece takes what is left of the strip; the others keep their own width.
        let widths = ["coral/search": 200.0, "coral/needs-you": 64.0]
        let blocks: [JSONValue] = missing.enumerated().map { index, piece in
            var block: [String: JSONValue] = ["id": .string(free(piece.id)), "type": .string("block"), "content": .string(piece.element)]
            if index > 0, let width = widths[piece.element] { block["size"] = .object(["px": .number(width)]) }
            return .object(block)
        }
        let strip = JSONValue.object(["id": .string(free("coral-bar")), "type": .string("row"),
                                      "size": .object(["px": .number(28)]), "children": .array(blocks)])

        // The deepest column on the way to the open tab with no stack over it.
        var column: [Int]?
        var stacked = false
        for depth in 0..<path.count {
            let prefix = Array(path[..<depth])
            let node = at(tree, prefix)
            let type = node?["type"]?.string
            // In a stack or under something hidden, a piece is not always on screen (§10.3).
            if type == "stack" || node?["hidden"]?.bool == true { stacked = true }
            if !stacked, type == "column" { column = prefix }
        }
        if let column {
            insert(strip, into: &tree, at: column, before: path[column.count])
        } else {
            // A new root column, the strip over the old root. The look, the menu, the notices and the title bar stay
            // the root's.
            guard case .object(var old) = tree else { return [] }
            var root: [String: JSONValue] = ["id": .string(free("coral-root")), "type": .string("column"), "padding": .number(0), "gap": .number(0)]
            for key in LayoutLook.keys + ["terminal_menu", "toast", "titlebar", "traffic_lights"] {
                if let said = old.removeValue(forKey: key) { root[key] = said }
            }
            root["children"] = .array([strip, .object(old)])
            tree = .object(root)
        }
        return missing.map(\.words)
    }

    private static func walk(_ value: JSONValue, _ body: (JSONValue) -> Void) {
        body(value)
        for child in value["children"]?.array ?? [] { walk(child, body) }
    }

    /// The indices of `children` to the first block that holds the open tab.
    private static func canvasPath(_ value: JSONValue) -> [Int]? {
        if value["type"]?.string == "block" {
            let content = value["content"]
            return content?.string == "coral/canvas" || content?["tab"] != nil ? [] : nil
        }
        for (index, child) in (value["children"]?.array ?? []).enumerated() {
            if let rest = canvasPath(child) { return [index] + rest }
        }
        return nil
    }

    private static func at(_ value: JSONValue, _ path: [Int]) -> JSONValue? {
        var node = value
        for index in path {
            guard let children = node["children"]?.array, children.indices.contains(index) else { return nil }
            node = children[index]
        }
        return node
    }

    private static func insert(_ strip: JSONValue, into value: inout JSONValue, at path: [Int], before index: Int) {
        guard case .object(var object) = value, case .array(var children)? = object["children"] else { return }
        if let first = path.first {
            insert(strip, into: &children[first], at: Array(path.dropFirst()), before: index)
        } else {
            children.insert(strip, at: index)
        }
        object["children"] = .array(children)
        value = .object(object)
    }
}
