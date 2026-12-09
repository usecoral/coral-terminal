import Foundation

/// One value a node reads, as the guide and the types say it (docs/36 §9.1): its name, its TypeScript type and a
/// short note.
public struct PartProp: Equatable, Sendable {
    public var name: String
    public var type: String
    public var note: String

    public init(_ name: String, _ type: String, _ note: String = "") {
        self.name = name
        self.type = type
        self.note = note
    }
}

/// How one primitive is called and what it reads. The runner's `coral/primitives` module is made from `form`, and the
/// guide and `coral.d.ts` from all of it, so the three can't say different things (plan P3.1).
public struct PartPrimitiveSpec: Equatable, Sendable {
    public enum Form: Equatable, Sendable {
        /// `stack(props?, ...children)`.
        case container
        /// `shape(props?)`.
        case leaf
        /// `text(value, props?)`: the first argument is this prop.
        case leading(String)
    }

    public var form: Form
    public var summary: String
    /// Its own props; what any node may carry (`PartGuide.box`) is not repeated here.
    public var props: [PartProp]
}

extension PartPrimitive {
    public var spec: PartPrimitiveSpec {
        let label = PartProp("label", "string", "What VoiceOver calls it.")
        let groupLabel = PartProp("label", "string", "Makes it one named group for VoiceOver.")
        let disabled = PartProp("disabled", "boolean")
        let payload = PartProp("payload", "unknown", "Goes to onEvent with the event.")
        switch self {
        case .stack:
            return .init(form: .container, summary: "Children top to bottom.", props: [
                groupLabel,
                PartProp("reorder", "Handler | Action", "Rows can be dragged or moved with ⌥↑ ⌥↓. Every child needs a key. The handler gets { key, from, to }; put the row there in state and draw again."),
                PartProp("list", "string", "With reorder: rows move between this mod's named lists (a board's columns) by drag, ⌥← ⌥→ or the row's menu. The list a row lands in gets { key, fromList, toList, from, to }."),
            ])
        case .row:
            return .init(form: .container, summary: "Children side by side. align: \"start\" is the top.", props: [groupLabel])
        case .grid:
            return .init(form: .container, summary: "Children in equal columns.", props: [
                PartProp("columns", "number", "1 to 12; 2 when left out."), groupLabel,
            ])
        case .layer:
            return .init(form: .container, summary: "Children on top of each other, the last one in front.", props: [groupLabel])
        case .scroll:
            return .init(form: .container, summary: "Children in a scrolling stack.", props: [
                PartProp("axis", "\"vertical\" | \"horizontal\"", "vertical when left out."), groupLabel,
            ])
        case .text:
            return .init(form: .leading("text"), summary: "Words. A title or section style is a heading for VoiceOver.", props: [
                PartProp("style", PartGuide.union(PartGuide.textStyles), "body when left out."),
                PartProp("size", "number", "9 to 72."),
                PartProp("weight", PartGuide.union(PartGuide.weights)),
                PartProp("font", "\"mono\""),
                PartProp("color", "Color"),
                PartProp("lines", "number", "At most this many lines, 1 to 200."),
                PartProp("frames", "string[]", "Shows each in turn, run by Coral, as a spinner: at most \(PartFramesSpec.most). Stands on the text's own words under Reduce Motion."),
                PartProp("interval", "number", "ms each frame shows, \(PartFramesSpec.shortest) to 10000; 100 when left out."),
                PartProp("label", "string", "What VoiceOver says for a text with frames; its own words when left out."),
            ])
        case .image:
            return .init(form: .leading("src"), summary: "A PNG, JPEG, GIF or SVG from the folder's assets/, as \"assets/fish.gif\", or an https address on a domain under powers.net. A GIF plays by itself; an SVG is drawn sharp at any size.", props: [
                PartProp("alt", "string", "What VoiceOver says; or set decorative: true."),
                PartProp("fit", "\"contain\" | \"cover\"", "contain when left out."),
            ])
        case .shape:
            return .init(form: .leaf, summary: "A drawn shape. Give it width and height.", props: [
                PartProp("kind", "\"rect\" | \"circle\" | \"capsule\" | \"path\"", "rect when left out."),
                PartProp("d", "string", "For kind \"path\": SVG path data, in points from the top left."),
                label,
            ])
        case .gradient:
            return .init(form: .leaf, summary: "A rectangle filled with a gradient.", props: [
                PartProp("colors", "Color[]"),
                PartProp("direction", "\"down\" | \"right\" | \"diagonal\"", "down when left out."),
                label,
            ])
        case .button:
            return .init(form: .leading("label"), summary: "A button.", props: [
                PartProp("onPress", "Handler"), payload,
                PartProp("action", "Action", "A named action for Coral, in place of onPress. Only the layout's five run in this build: layout.show, layout.hide, layout.toggle ({ id }), layout.select ({ stack, child }) and layout.resize ({ id, px } or { id, weight })."),
                PartProp("style", "\"primary\" | \"accent\" | \"destructive\""),
                disabled,
            ])
        case .toggle:
            return .init(form: .leaf, summary: "A switch. It shows the value the tree gives it.", props: [
                label, PartProp("value", "boolean"),
                PartProp("onChange", "Handler", "Gets { value, payload? }; keep value in state."), payload, disabled,
            ])
        case .input:
            return .init(form: .leaf, summary: "A text field. It holds its own text while typing.", props: [
                label, PartProp("placeholder", "string"),
                PartProp("value", "string", "Set it to change the text, as \"\" after a submit."),
                PartProp("onChange", "Handler", "Gets { value, payload? } on every change."),
                PartProp("onSubmit", "Handler", "Gets { value, payload? } on Return."),
                payload, PartProp("font", "\"mono\""), disabled,
            ])
        case .select:
            return .init(form: .leaf, summary: "A menu of choices. It shows the value the tree gives it.", props: [
                label, PartProp("options", "(string | Option)[]", "At most 200."), PartProp("value", "string"),
                PartProp("onChange", "Handler", "Gets { value, payload? }."), payload, disabled,
            ])
        case .divider:
            return .init(form: .leaf, summary: "A hairline across.", props: [])
        case .spacer:
            return .init(form: .leaf, summary: "Takes the room that is left in a row or stack.", props: [
                PartProp("size", "number", "At least this many points."),
            ])
        case .sheet:
            return .init(form: .leaf, summary: "A confirm, a short form or a picker over this mod's own area, shown while the node is in the tree. Put it in the tree when state says so and take it out in the handler.", props: [
                PartProp("title", "string", "Needed."),
                PartProp("line", "string"),
                PartProp("fields", "SheetField[]", "At most 4."),
                PartProp("actions", "SheetAction[]", "Needed, at most 3. The last confirms (Return) and the first cancels (Esc) unless primary and cancel say otherwise."),
            ])
        case .canvas:
            return .init(form: .container, summary: "A surface Coral pans and zooms. Each child is placed by its x and y.", props: [groupLabel])
        case .loop:
            return .init(form: .container, summary: "Swings one property of its children there and back, run by Coral. Stands still under Reduce Motion.", props: [
                PartProp("property", PartGuide.union(PartGuide.loopProperties), "Needed. rotate turns round."),
                PartProp("from", "number"), PartProp("to", "number"),
                PartProp("period", "number", "One cycle in ms, 200 to 60000 (opacity: 400 at least); 1200 when left out."),
            ])
        case .chip:
            return .init(form: .leading("label"), summary: "What this mod's chip says while it sits in the top bar (slot \"topbar\"): a few words, at most \(PartGuide.chipLabel) characters. It takes no room in the tree and does nothing in any other place; the rest of the tree is what opens under the chip. Without one the chip says the mod's name.", props: [
                PartProp("tone", PartGuide.union(PartGuide.chipTones), "A dot before the words, in that color."),
            ])
        case .loading:
            return .init(form: .leaf, summary: "The system spinner.", props: [label])
        case .editor:
            return PartEditorSpec.spec
        case .box:
            return .init(form: .container, summary: "herdr's element, made by a herdr mod's entry (docs/36 §17.8).", props: [
                PartProp("style", "BoxStyle", "herdr's style as plain values: dir, gap, padding, margin, w, h, minW, minH, maxW, maxH, grow, shrink, items, justify, bg, border, radius, opacity, clip, absolute, color."),
                PartProp("hover", "BoxDelta", "bg, color, opacity and borderColor while the pointer is over it."),
                PartProp("active", "BoxDelta", "The same while it is pressed."),
                PartProp("onPress", "Handler"), PartProp("role", "string"), groupLabel,
            ])
        }
    }

    /// The keys inside a `box`'s `style`, `hover` and `active` (P8.9, `PartFlexBox`): values of those props, not props
    /// of a node, so the renderer reads them and no spec lists them one by one.
    public static let boxStyleKeys: Set<String> = ["dir", "gap", "padding", "margin", "w", "h", "minW", "minH", "maxW", "maxH",
        "grow", "shrink", "items", "justify", "bg", "border", "radius", "opacity", "clip", "absolute", "color", "borderColor",
        "top", "left", "right", "bottom", "width",
        // S2: herdr's flexbox, edges, scroll, motion; and the words inside its transitions, loops and shares.
        "wrap", "gapX", "gapY", "basis", "self", "shadow", "scroll", "offset", "transition", "loop", "spin",
        "duration", "delay", "easing", "property", "from", "to", "period", "fraction", "height"]

    /// `StackProps`: its interface in `coral.d.ts`.
    var propsType: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() + "Props" }
}

/// The limits of a text's `frames`, for the guide, the check and the renderer.
public enum PartFramesSpec {
    public static let most = 60
    public static let shortest = 50
}

/// One `coral-terminal mods` command, for the command's own help, the guide and the skill.
public struct PartsCommand: Equatable, Sendable {
    /// What follows `coral-terminal mods`.
    public var usage: String
    public var summary: String

    /// Its first word, which is what the command line tells it by: `check` of `check <id>`.
    public var word: String { String(usage.prefix { $0 != " " }) }
}

/// What an agent reads before it writes a Part (plan P3.1, docs/36 §13.1, §13.4): `AGENTS.md` and `coral.d.ts`, which
/// Coral Terminal writes into the config folder on every start, and the short skill `coral-terminal mods --skill`
/// prints. All three are made here from the lists the renderer, the runner and the check use, never kept by hand.
public enum PartGuide {
    public static let guideFile = "AGENTS.md"
    public static let typesFile = "coral.d.ts"
    /// What lets an agent's own `tsc` check a mod against `coral.d.ts` (plan P3.9): JSX through `coral/jsx-runtime`,
    /// no DOM and no Node, `you/<name>` found in `blocks/`.
    public static let tsconfigFile = "tsconfig.json"

    /// What only the app knows: where the folder is and the limits its runner and reader hold a Part to.
    public struct Host: Equatable, Sendable {
        /// The config folder, absolute.
        public var folder: String
        /// How the person puts one on screen in this build.
        public var show: String
        /// This build's `coral-terminal`, by its full path.
        public var command: String
        /// The folder is not the build's own, so every command line names it (`--folder`).
        public var namesFolder: Bool
        public var callMs: Int
        public var loadMs: Int
        public var memoryMB: Int
        public var files: Int
        public var sourceKB: Int
        public var stateKB: Int
        public var pictures: Int
        public var pictureMB: Int
        /// Where a mod can sit in this build's window (P4.1); nil for a build that shows one beside a tab only.
        public var places: Places?

        public init(folder: String, show: String, command: String, namesFolder: Bool = false, callMs: Int, loadMs: Int, memoryMB: Int, files: Int, sourceKB: Int, stateKB: Int,
                    pictures: Int, pictureMB: Int, places: Places? = nil) {
            self.places = places
            self.folder = folder
            self.show = show
            self.command = command
            self.namesFolder = namesFolder
            self.callMs = callMs
            self.loadMs = loadMs
            self.memoryMB = memoryMB
            self.files = files
            self.sourceKB = sourceKB
            self.stateKB = stateKB
            self.pictures = pictures
            self.pictureMB = pictureMB
        }
    }

    /// What the app's window holds a layout file to (docs/36 §10.1, §10.2), so the guide's numbers are the window's own.
    public struct Places: Equatable, Sendable {
        /// Coral's own layouts, as the files in `layouts/` are named, without `.json`.
        public var layouts: [String]
        /// What follows the name of one of Coral's own layouts in the file an edit to it is kept as: `-edited`.
        public var edited: String
        /// The file beside `mods/` that names the layout in use.
        public var chosen: String
        public var sidebarHeight: ClosedRange<Int>
        public var sidebarHeightUnset: Int
        public var chips: Int
        public var chipWidth: ClosedRange<Int>
        public var stripHeight: ClosedRange<Int>
        public var stripHeightUnset: Int
        public var strips: Int
        public var panelWidth: ClosedRange<Int>
        public var panelHeight: ClosedRange<Int>
        /// Coral's own pieces the window draws from a layout's tree (`"api": 2`), by the name a file says each. Empty
        /// in a window that draws no tree: the guide then doesn't speak of one.
        public var treePieces: [String] = []
        /// How far a tree nests and how many nodes it holds.
        public var treeDepth = 0
        public var treeNodes = 0
        /// How many blocks of a tree may hold a view.
        public var treeViews = 0
        /// The colors a node's paint may name (L6), how many pictures one layout paints with, and the room the
        /// window buttons take in the top-left corner, as "84 × 44".
        public var treeColors: [String] = []
        public var treePictures = 0
        public var treeButtons = ""
        /// The bar's own items a tree places as blocks of their own (L5), by the name a file says each; the forms each
        /// draws by the room its block has, as sentences with the window's own numbers; the least room one is drawn
        /// in, as "28 × 24"; the height under which one is drawn small; and the widest a column is a rail, from which
        /// what an item opens is beside it.
        public var treeItems: [String] = []
        public var treeItemForms = ""
        public var treeItemLeast = ""
        public var treeItemSmall = 0
        public var treeItemRail = 0
        /// The widths the sidebar and the inspector are held to when a layout or a drag sizes them (L4), and the least
        /// a dragged line leaves on either side.
        public var treeSideWidths = 0...0
        public var treeDragLeast = 0
        /// The largest file in `backgrounds/` that is drawn, in MB, and the most pixels it may hold, in millions.
        public var treePictureMB = 0
        public var treePictureMegapixels = 0
        /// A pane's header (L8): the actions its buttons run for the tab it sits on, and how tall it may be.
        public var headerActions: [String] = []
        public var headerHeight = 0...0
        /// The roundest corner a side of the open tab takes.
        public var paneRadius = 0
        /// The look a root says (L7): the colors it may say by name, the terminal's font sizes, the most room
        /// `terminal_padding` keeps on a side, the largest font file in MB and how many font files a look loads.
        public var lookColors: [String] = []
        public var lookFontSizes = 0...0
        public var lookPadding = 0
        public var lookFontMB = 0
        public var lookFonts = 0
        /// Mods floating over a node (L10): how many over one node, and the least and the most a drawer peeks. None
        /// in a window that doesn't float them: the guide then doesn't speak of it.
        public var floatsPerNode = 0
        public var floatPeek = 0...0
        /// A layout's menu and notices (L11): what a menu's buttons run for the terminal clicked, and what a notice's
        /// run. None in a window that has neither: the guide then doesn't speak of them.
        public var menuActions: [String] = []
        public var noticeActions: [String] = []

        public init(layouts: [String], edited: String, chosen: String, sidebarHeight: ClosedRange<Int>, sidebarHeightUnset: Int, chips: Int,
                    chipWidth: ClosedRange<Int>, stripHeight: ClosedRange<Int>, stripHeightUnset: Int, strips: Int, panelWidth: ClosedRange<Int>,
                    panelHeight: ClosedRange<Int>) {
            self.layouts = layouts
            self.edited = edited
            self.chosen = chosen
            self.sidebarHeight = sidebarHeight
            self.sidebarHeightUnset = sidebarHeightUnset
            self.chips = chips
            self.chipWidth = chipWidth
            self.stripHeight = stripHeight
            self.stripHeightUnset = stripHeightUnset
            self.strips = strips
            self.panelWidth = panelWidth
            self.panelHeight = panelHeight
        }
    }

    /// "## Where it shows": the layout file, for a build whose window has more than the pane.
    static func placesMarkdown(_ places: Places) -> String {
        func range(_ range: ClosedRange<Int>) -> String { "\(range.lowerBound) to \(range.upperBound)" }
        let own = places.layouts.map { "`layouts/\($0).json`" }.joined(separator: " and ")
        return """

        ## Where it shows

        The window's layout file says where each mod sits. The person moves one with a right-click on it, "Move to". You place one by editing the file:

        - \(own) are Coral's own, written on every start. Don't edit them: Coral puts its own back at once and your edit lands in the list as `<name>\(places.edited).json`, not in use.
        - Every other `layouts/<name>.json` is a layout in the person's list (⌃⇧L), called by its `"title"`. `<name>` is lowercase letters, digits and dashes, as a mod's id: a file named otherwise (`Pull-Requests.json`) never loads. `\(places.chosen)` names the one in use: `{ "api": 1, "layout": "<name>" }`. Edit that one. When it is Coral's own, save a copy under a new name with a `"title"` and name it there.
        - Add `{ "mod": "<id>" }` to one list. A mod sits in one place at a time. Leave every `coral/…` entry as it is unless the person asked to move it: a layout without search, needs you or a way to switch agents doesn't load.
          - `"pane"`: beside a tab, on the right. The person opens it from ⌘K, "Show a mod".
          - `"tab"`: a whole tab, first in the sidebar's tab list. Only in a layout that has `coral/tabs` in its sidebar.
          - `"sidebar"`: a section in the sidebar, as tall as what it draws up to `"height"` (\(range(places.sidebarHeight)); \(places.sidebarHeightUnset) when left out).
          - `"topbar"`: a chip in `leading` or `trailing` (never `center`), \(places.chips) at most. A click opens the mod under it, `"width"` wide (\(range(places.chipWidth))). Give the mod a `chip`.
          - `"statusbar"`: a strip along the bottom, \(places.stripHeightUnset) tall (`"height"` \(range(places.stripHeight))), \(places.strips) at most.
          - `"floating"`: a panel over the window the person can drag: `"width"` \(range(places.panelWidth)), `"height"` \(range(places.panelHeight)).
        - A size is a number of points. A key Coral doesn't know is an error, anywhere in the file.
        - A file that doesn't load leaves `layouts/<name>.error` with the reason, and the window keeps the last version that loaded. It is gone once one loads. Read it after every save of the layout.
        - `slot` in `view()`'s data says where the mod shows, and the person can move it. Draw for the place: a row squeezes its children when room is short, and words break. In `sidebar` and under a chip put one short thing on a line (a dot, a word, a note); keep one row for `statusbar`. Then look: `shot <id> --slot sidebar`.
        - A mod no list names shows nowhere in the window.
        - The person's way back is ⌃⌥⇧Esc: Coral's own layout and shortcuts again, theirs kept, with Undo. No file can take those keys. Tell them when a layout you wrote leaves them lost.
        \(treeMarkdown(places))
        """
    }

    /// The look a layout's root says (L7): its theme, colors, fonts and the terminal's room, for a window that reads
    /// one.
    static func lookMarkdown(_ places: Places) -> String {
        guard !places.lookColors.isEmpty else { return "" }
        let names = places.lookColors.map { "`\($0)`" }.joined(separator: ", ")
        return """

        - The look, on the root only, in herdr's words: `"theme"` (the name of a file in `themes/` beside `layouts/`, or one for each appearance: `{ "light": "<name>", "dark": "<name>" }`), `"colors": { "accent": "#a7b4c6" }`, `"font"` and `"font_size"` (the terminal's, \(places.lookFontSizes.lowerBound) to \(places.lookFontSizes.upperBound) points), `"ui_font"` (the font of your mods' words), `"terminal_padding": [horizontal, vertical]` (the room around the terminal's text, 0 to \(places.lookPadding)) and `"terminal_opacity"` (0 to 1: below 1, what a side's `"pane"` paints as its `"background"` shows through the terminal). A layout that says one is `"api": 2`.
        - A theme is `themes/<name>.json`: `{ "background": "#rrggbb", "foreground": "#rrggbb", "selection": "#rrggbb", "cursor": "#rrggbb", "ansi": [ 16 of "#rrggbb" ], "colors": { … } }`. It gives the terminal its colors and Coral its own: the tab's card is the theme's background, the window around it a step away, the accent its blue (`ansi[4]`). A theme is light or dark by its background. The person picks the theme every window shows (Settings › Appearance › Theme, or `look.theme`); a layout's `"theme"` becomes that pick when the layout is switched to, and they can switch it back, so a theme you name is a suggestion the person sees, never a lock. A theme file has one side and keeps the windows on it; name a light one and a dark one to follow Light and Dark. Coral's own are `coral` (Coral Light and Charcoal) and `black` (Coral Light and true black): a file can't take those names. herdr's own `graphite`, `ink`, `moss` and `paper` are not here: bring one as a file. A theme that doesn't load leaves Coral's own colors, and `themes/<name>.error` says why.
        - `"colors"`, in a layout or in a theme, says any of \(names) and `ansi0` to `ansi15` by name, as `#rrggbb` or `#rrggbbaa`, over the theme's. herdr's `background` is `canvas` here (and `terminal` for the terminal's own), `foreground` is `text`, `border` is `hairline`, `muted` and `dim` are `textMuted` and `textFaint`. The mark of what needs the person is Coral's: no look says `needsYou`, and no color but the terminal's own may be near its amber (`#ffb224`).
        - Coral holds every color a look says: a card keeps enough of Coral's own for its words to be read, words and marks move toward white or black as far as it takes, and the terminal's own colors are held against its background the same way. `hairline` and `overlay` give the color of Coral's lines and washes; how strong each is stays Coral's. So pick the theme for its look and let Coral keep it readable. With Increase Contrast on a look's colors are off. The ask cards and Coral's own sheets show no look.
        - A font is a family on the Mac by its name, or one whose `.ttf` or `.otf` file is in `fonts/` beside `layouts/` or in a mod's own `fonts/` (\(places.lookFontMB) MB a file, \(places.lookFonts) files). A file is loaded only for a layout the person picked, and only if it was there when they picked it: after you add or change a font file, tell them to pick the layout again (Settings › Appearance, or ⌃⇧L). Its family must be the one the layout names and not one the Mac already has. One that isn't there leaves Coral's own font.
        """
    }

    /// "### Moving Coral's own pieces": the window as a tree, for a window that draws one.
    static func treeMarkdown(_ places: Places) -> String {
        guard !places.treePieces.isEmpty else { return "" }
        let pieces = places.treePieces.map { "`\"\($0)\"`" }.joined(separator: ", ")
        return """

        ### Moving Coral's own pieces

        Asked to rearrange the window itself ("put the sidebar on the right", "run the sidebar the window's full height", "the status strip under the terminal only"), say the window as a tree. In the layout in use set `"api": 2` and put `"root"` in place of `"columns"`. Every other list stays as it is.

        - A node is `{ "type": "row", "children": [ … ] }` (side by side), `{ "type": "column", "children": [ … ] }` (one under another), `{ "type": "stack", "active": "<a child's id>", "children": [ … ] }` (only that child shows) or `{ "type": "block", "content": … }`. A block's content is one of \(pieces) (each once at most, and `coral/canvas` always), or a mod. `coral/canvas` may repeat, sit in a stack's other face or be hidden (give each such node an id): picking a tab brings it back.
        - A mod as a block: `{ "id": "wall", "type": "block", "size": { "px": 300 }, "content": { "mod": "<folder>", "props": { "role": "wall" } } }`. It is drawn edge to edge in the block's room, with nothing of Coral's around it. One mod may fill several blocks: each block runs its own copy with its own state, gets `slot: "window"` and its block's `props` in `view()`'s data, and starts over when its `props` change. \(places.treeViews) mod blocks at most. A mod's block may not ask for more room than its row has: the `.error` says which one lies over another piece.
        - A stack may say `"header": { "content": "tabs", "height": 30 }` (or `"header": "tabs"`): Coral draws a plain strip of tabs over the child that shows, one a child, by each child's `"title"` (else its place, from 1), and a press turns it. The stack and each child need an `"id"`. A mod as a stack's header is not drawn yet.
        - `"movable"` is read and changes nothing: Coral's split sides never drag by a grip.
        - On the root, as herdr: `"titlebar": "none"` (the layout draws its own top; the close button at `"traffic_lights": [x, y]`, `[12, 7]` by default; leave `x + 64` by `y + 20`) or `"system"` (a 28-point strip). `"window_drag": true` on a node moves the window by it. A layout too big for 1000 × 600 sets the window's least size; past the screen it is refused.
        - `"columns": [a, b, c]` is this tree; start from it and move blocks:
          `{ "type": "column", "children": [ { "type": "block", "content": "coral/topbar" }, { "type": "block", "content": "coral/tabbar" }, { "type": "row", "children": [ a, b, c as blocks ] }, { "type": "block", "content": "coral/statusbar" } ] }`
        - The sidebar the window's full height, the bar over the rest: a row of the `coral/sidebar` block and a column that holds the bar, then a row of the canvas and the inspector. Swap the row's two children for the sidebar on the right.
        - `coral/topbar`, `coral/tabbar` and `coral/statusbar` show the `"topbar"`, `"tabbar"` and `"statusbar"` lists where the tree puts them. A list with entries needs its block in the tree.
        - A node may have an `"id"` (lowercase letters, digits and dashes, no two alike) and `"hidden": true`. A row, a column, a stack or a mod's block may have `"size"`: `{ "px": 300 }`, or `{ "weight": 2 }` for a share of what is left, with `"min"` and `"max"` in points. The bar and the strips keep their own heights. `coral/sidebar` and `coral/inspector` are Coral's own widths, or the points their block says in a row, held between \(places.treeSideWidths.lowerBound) and \(places.treeSideWidths.upperBound). Those points are a wish: in a window too narrow for them and for the tab's prompt beside them, the sides give way toward \(places.treeSideWidths.lowerBound), and take their width back in a wider one. A folded sidebar is its rail whatever a size says. A column of `coral/sidebar` and mods' blocks with no size is as wide as the sidebar. At most \(places.treeDepth) levels and \(places.treeNodes) nodes.
        - Paint and room, on any node, in herdr's words: `"background"` (a color; `{ "gradient": ["#2a6cbd", "#0b2a57"], "angle": 165 }`; or `{ "image": "backgrounds/sky.jpg", "fit": "cover" }`, a PNG or JPEG in `backgrounds/` beside `layouts/`, \(places.treePictureMB) MB and \(places.treePictureMegapixels) megapixels at most, or a mod's own as `"mods/<mod>/assets/<file>"`; \(places.treePictures) pictures a layout at most; one that is larger, another kind or missing is not drawn, and nothing says so), `"border": { "width": 1, "color": "hairline" }`, `"radius"`, `"shadow"` (`"sm"`, `"md"`, `"lg"`), `"padding"` (`8`, or `[vertical, horizontal]`), and on a row or a column `"gap"`. A color is \(places.treeColors.map { "`\($0)`" }.joined(separator: ", ")) or `#rrggbb[aa]`: a name follows light and dark, hex doesn't. `chrome` is the window behind its cards (herdr's `canvas`); `canvas` here is the terminal's own card.
        - Left out, a node keeps Coral's own room: 8 between cards and to the window's edge, and Coral's corners on a mod's block. Said, it is exact, 0 too: `"padding": 0` with `"gap": 0` runs edge to edge. A node that says `"padding"` also takes over the window buttons' room: nothing of Coral's but the bar may sit in the top-left \(places.treeButtons) points. `coral/topbar` stays at the window's very top: no `"padding"` and no `"border"` on the root or on anything else above it, pad the row under it.
        - Between children, on a row or a column: `"divider": { "width": 1, "color": "hairline" }` draws a line in the room between them (the gap and the line's own width), and the person drags that room to size the two beside it, unless the row or the column says `"resizable": false` (say it on a column of fixed bars). A line beside the bar or a strip, down the window, doesn't drag. A drag leaves \(places.treeDragLeast) points on each side at least, stays inside each one's `"min"` and `"max"`, and stops where the window couldn't show the result. The one before the line takes points when it has points, else the one after, else both take shares.
        - What the person dragged, showed, hid and turned is not written into your file: it lies over it, is kept in `layouts/.state/` and comes back on the next start. Never write there. An edit to your file wins for what it changes: say another `"size"` on a node and the dragged one is forgotten. A double-click on a line puts back the sizes the file says.
        - Paint is behind every piece, never over one. Where it would leave Coral's own words unread, Coral puts its own color back under them: name `chrome` or `surface` for a look that works light and dark.
        \(paneMarkdown(places))\(lookMarkdown(places))\(floatMarkdown(places))\(chromeMarkdown(places))
        - Search and needs you are in `coral/topbar`, or blocks of their own; the way to switch agents is `coral/sidebar`, `coral/tabbar` when it holds `coral/tab-strip`, or `coral/tab-strip` as a block. None of them can be hidden, and each needs room: the `.error` says which one lacks it.
        \(itemsMarkdown(places))
        - A button of a mod shows or hides a node, or turns a stack, by the node's `"id"`: `button("Logs", { action: { action: "layout.select", args: { stack: "side", child: "logs" } } })`, and `layout.show`, `layout.hide`, `layout.toggle` with `args: { id: "logs" }`. `layout.resize` gives a node its room: `args: { id: "side", px: 320 }`, or `weight: 2`. The file is not written and it is kept as a drag is; an edit to the file wins. What always shows can't be hidden this way either, nor sized to where it can't be read. While an agent's question is on screen none of these runs from a button: the person answers first.
        """
    }

    /// The bar's own items as blocks, for a look that draws its own bar (L5).
    static func itemsMarkdown(_ places: Places) -> String {
        guard !places.treeItems.isEmpty else { return "" }
        let items = places.treeItems.map { "`\"\($0)\"`" }.joined(separator: ", ")
        return """
        - A look that draws its own bar leaves `coral/topbar` out and places the bar's items as blocks of their own: \(items), each once at most and not also in the `"topbar"` or `"tabbar"` list. Say each block's `"size"` and nothing else: the item draws the form its block has room for. \(places.treeItemForms) In a block under \(places.treeItemSmall) tall an item is drawn small; under \(places.treeItemLeast) the layout is refused. With no size a button takes its own room, and search and the tab strip share what is left.
        - Give the row or the column that holds them a size and its own paint: `{ "type": "row", "size": { "px": 46 }, "padding": [0, 8], "gap": 10, "background": "chrome", "radius": 12, "children": [ { "type": "block", "size": { "px": 280 }, "content": { "mod": "<folder>", "props": { "role": "title" } } }, { "type": "block", "content": "coral/tab-strip" }, { "type": "block", "size": { "px": 36 }, "content": "coral/search" }, { "type": "block", "size": { "px": 64 }, "content": "coral/needs-you" } ] }`. In the window's top-left \(places.treeButtons) put a mod, which draws clear of the window buttons, or nothing: none of Coral's items may sit under them. What an item opens (the list of what needs you, the tabs and the projects) opens where the room is: under it, over it from a strip along the window's bottom, and beside it from a column \(places.treeItemRail) wide or less.
        """
    }

    /// A mod floating over a node, and the drawer (L10).
    static func floatMarkdown(_ places: Places) -> String {
        guard places.floatsPerNode > 0 else { return "" }
        return """
        - A mod floats over any node, in herdr's words: `"floating": [ { "id": "queue", "content": { "mod": "<folder>", "props": { … } }, "edge": "right", "align": "center", "peek": 44 } ]`, \(places.floatsPerNode) over one node at most, each one of the \(places.treeViews) mods a tree holds at most. It sits on that `"edge"` of the node (`top`, `right`, `bottom`, `left`; `right` when left out) and at the `"align"` along it (`start`, `center`, `end`; `center`), 12 points in, as large as what it draws: draw nothing to hide it. The person drags it anywhere and it springs to the nearest edge and third; the spot is kept as a dragged line is. Its `"id"` is unique among the nodes' ids, and `layout.show`, `layout.hide` and `layout.toggle` take it. Coral draws the panel around it (the card's color, a line, rounded corners, a shadow, 5 points above and below): draw only what is inside, rows may run edge to edge.
        - `"peek"` on the left or the right edge, \(places.floatPeek.lowerBound) to \(places.floatPeek.upperBound), makes it a drawer: only that many points next to the edge show until it is pointed at, then the rest slides out. Draw one layout and never change it on hover; put what should peek (a status mark, an icon) on the edge side of each row. It gets `slot: "floating"` and `placement`: \(placementFields.map { "`\($0.name)`" }.joined(separator: ", ")). Lay out down while `placement.vertical`, across otherwise; on the right edge, mirror the rows so their edge side is on the right.
        """
    }

    /// A layout's menu on a terminal and its notices (L11).
    static func chromeMarkdown(_ places: Places) -> String {
        guard let first = places.menuActions.first, let act = places.noticeActions.first else { return "" }
        let rest = places.menuActions.dropFirst().map { "`\($0)`" }.joined(separator: ", ")
        let close = places.noticeActions.dropFirst().map { "`\($0)`" }.joined(separator: ", ")
        return """
        - The root's `"terminal_menu": "<folder>"` puts a mod in place of Coral's menu on a terminal's right-click, in herdr's words: Coral frames it at the pointer, as large as it draws. It gets `slot: "\(menu)"` and the terminal clicked as `target`: \(targetFields.map { "`\($0.name)`" }.joined(separator: ", ")). A button runs that terminal's own commands, with no `args`: `button("Copy", { action: { action: "\(first)" } })`, and \(rest); and the layout's own (`layout.show`, …). Coral copies and pastes: the mod never sees the selection or the clipboard, and nothing it says is typed. The menu closes after a press, on Esc and on a press outside. Draw at least one button: a mod that isn't there, didn't load or draws none leaves Coral's own menu, and on a link Coral's menu always opens.
        - The root's `"toast": "<folder>"` draws Coral's plain notices with a mod, where and for as long as Coral shows them. It gets `slot: "\(notice)"` and the notice as `notice`: \(noticeFields.map { "`\($0.name)`" }.joined(separator: ", ")). Draw `title`, and a button for `action` that runs `\(act)`; \(close) puts it away. Coral frames it. Only plain notices come to it (a move, a tab opened, an undo, a switch of layout); every other stays Coral's own, and none names a path or the clipboard.
        """
    }

    /// How the open tab's sides are framed, and a mod as their header (L8).
    static func paneMarkdown(_ places: Places) -> String {
        guard let first = places.headerActions.first else { return "" }
        let rest = places.headerActions.dropFirst().map { "`\($0)`" }.joined(separator: ", ")
        return """
        - How the open tab's sides are framed, on the `coral/canvas` block, in herdr's words: `"pane": { "gap": 6, "radius": 6, "background": "surface", "border": { "width": 1, "color": "hairline" }, "focus": { "width": 1, "color": "accent" }, "lone": true, "header": { "content": { "mod": "<folder>" }, "height": 30, "position": "top", "reveal": "always" } }`. A side is each tab of a pair (⌘D), and a tab on its own only with `"lone": true`. A key left out keeps Coral's own. `"radius"` is \(places.paneRadius) at most. `"focus"` is the open side's line. Coral still dims the side that isn't open and edges one that needs the person in amber (`needsYou` is not a pane's line).
        - `"header"` draws a mod on every framed side in place of Coral's own row, one copy a side, `"height"` \(places.headerHeight.lowerBound) to \(places.headerHeight.upperBound); `"position"` may be `"bottom"`, and `"reveal": "hover"` draws it only while the pointer is on its side (its room stays). It gets `slot: "\(header)"` and its tab as `pane`: \(paneFields.map { "`\($0.name)`" }.joined(separator: ", ")). A button runs that tab's own commands, with no `args`: `button("Close", { action: { action: "\(first)" } })`, and \(rest). Coral's row is gone, so draw the Chat and Terminal switch (`agent.face`) while `pane.switches`. The right-click on a header is Coral's own menu: a `menu` on its nodes doesn't open. A mod that isn't there or didn't load leaves Coral's row.
        """
    }

    // MARK: The lists

    public static let colorTokens = ["canvas", "surface", "text", "textStrong", "textMuted", "textFaint", "accent", "needsYou",
                                     "working", "done", "error", "production", "hairline", "overlay"]
    public static let textStyles = ["title", "body", "caption", "small", "section", "chip", "mono"]
    public static let weights = ["regular", "medium", "semibold", "bold"]
    public static let loopProperties = ["opacity", "scale", "x", "y", "rotate"]
    public static let transitions = ["fade", "slide", "spring"]
    public static let pointerKinds = ["move", "down", "drag", "up", "leave"]
    /// The dot a top bar chip may carry: the status tokens.
    public static let chipTones = ["needsYou", "working", "done", "error", "production"]
    /// The longest a top bar chip's words may be.
    public static let chipLabel = 40
    /// Where a layout may put a mod (docs/36 §10.2), in the order "Move to" lists them.
    public static let slots = ["pane", "tab", "sidebar", "topbar", "statusbar", "floating"]
    /// What `slot` says to a mod that is a block of a layout's tree.
    public static let window = "window"
    /// What `slot` says to a mod drawn as the header of a side of the open tab (L8).
    public static let header = "header"
    /// What `slot` says to a layout's menu on a terminal, and to its notices (L11).
    public static let menu = "menu"
    public static let notice = "toast"

    /// What any node may carry, a block's included, in `PartCheck.boxProps`' order.
    public static let box: [PartProp] = [
        PartProp("padding", "number | Padding", "0 to 200 a side."),
        PartProp("width", "number"),
        PartProp("height", "number"),
        PartProp("grow", "boolean", "Takes the whole width it is given."),
        PartProp("fill", "Color"),
        PartProp("radius", "number"),
        PartProp("stroke", "Color"),
        PartProp("strokeWidth", "number"),
        PartProp("shadow", "number", "0 to 40. At most 16 nodes of a tree carry shadow or blur."),
        PartProp("blur", "number", "0 to 40."),
        PartProp("opacity", "number", "0 to 1."),
        PartProp("align", "\"start\" | \"center\" | \"end\"", "Where children sit across a container, or a text's lines."),
        PartProp("decorative", "boolean", "VoiceOver passes it by."),
        PartProp("pointer", "boolean", "With a key: onEvent(\"pointer\", { kind, x, y, button }) while the pointer is over it; x and y are fractions of the node."),
        PartProp("transition", union(transitions), "How it comes and goes; Coral runs it."),
        PartProp("gap", "number", "Space between a container's children; 8 when left out."),
        PartProp("menu", "MenuItem[]", "Its right-click menu, at most 20 items."),
        PartProp("x", "number", "Its place on a canvas, in points from the left."),
        PartProp("y", "number", "Its place on a canvas, in points from the top."),
        PartProp("tooltip", "string", "Coral's tip on hover, in your area, and VoiceOver's hint. One line, 200 characters."),
        PartProp("onWheel", "Handler", "The wheel over it: { dx, dy, x, y, payload? } in points, 30 a second at most; dy > 0 is up."),
        PartProp("onDrop", "Handler", "Files dropped on it from Finder: { files: [{ id, name, size }], payload? }; read each as in: \"dropped:\" + id for 10 minutes."),
        PartProp("dragFile", "string", "A file the person can drag out of it: a path in the project the mod may read, or \"data:<path>\" in its own folder."),
    ]

    public static let menuItem: [PartProp] = [
        PartProp("label", "string"), PartProp("onPress", "Handler"), PartProp("payload", "unknown"), PartProp("action", "Action"),
        PartProp("disabled", "boolean"), PartProp("destructive", "boolean"),
    ]
    public static let sheetField: [PartProp] = [
        PartProp("name", "string", "Its key in the handler's values."), PartProp("label", "string"), PartProp("value", "string"),
        PartProp("placeholder", "string"), PartProp("options", "(string | Option)[]", "Makes it a picker, at most 12."),
    ]
    public static let sheetAction: [PartProp] = [
        PartProp("label", "string"), PartProp("onPress", "Handler", "Gets { values, payload }."), PartProp("payload", "unknown"),
        PartProp("action", "Action"), PartProp("primary", "boolean"), PartProp("cancel", "boolean"), PartProp("destructive", "boolean"),
    ]
    public static let option: [PartProp] = [PartProp("value", "string"), PartProp("label", "string")]

    /// One agent in `view()`'s data. Its kinds and states are the Agent row block's own.
    public static let agentFields: [PartProp] = {
        let row = CoralBlocks.catalog.block("coral/agent-row")
        return [
            PartProp("id", "string"),
            PartProp("name", "string", "As the tab says it: \"Claude 1\"."),
            PartProp("agent", row?.inputs["agent"].map(typescript) ?? "string"),
            PartProp("status", row?.inputs["status"].map(typescript) ?? "string"),
            PartProp("title", "string", "What it is on. May hold words from the person's prompt."),
            PartProp("branch", "string"),
        ]
    }()

    /// The tab a header sits on, as `pane` in its `view()`'s data (L8): what Coral's own row showed of it.
    public static let paneFields: [PartProp] = [
        PartProp("tab", "string", "The tab's id; an agent's is its `id` in `agents`."),
        PartProp("name", "string", "\"Claude 1\", or a Terminal's title."),
        PartProp("line", "string", "The model and the branch: \"Opus · main\". May be \"\"."),
        PartProp("agent", "string"),
        PartProp("status", "string"),
        PartProp("title", "string", "What it is on. May hold words from the person's prompt."),
        PartProp("face", "\"chat\" | \"terminal\""),
        PartProp("switches", "boolean", "Whether it has both faces: draw the switch (`agent.face`) only then."),
        PartProp("focused", "boolean", "The open side, which takes the keys."),
        PartProp("side", "\"only\" | \"left\" | \"right\""),
        PartProp("zoomed", "boolean", "A pair that shows this side alone."),
        PartProp("compact", "boolean", "The side is narrow: draw less, a row squeezes its children."),
        PartProp("position", "\"top\" | \"bottom\"", "Where the layout puts the header."),
        PartProp("changes", "string | undefined", "\"+38 −12\" when its agent changed files this turn."),
    ]

    /// The terminal a layout's menu was opened on, as `target` in its `view()`'s data (L11).
    public static let targetFields: [PartProp] = [
        PartProp("open", "string", "This right-click: new each time the menu opens."),
        PartProp("tab", "string", "The tab's id; an agent's is its `id` in `agents`."),
        PartProp("name", "string", "\"Claude 1\", or a Terminal's title."),
        PartProp("agent", "string"),
        PartProp("status", "string"),
        PartProp("face", "\"chat\" | \"terminal\""),
        PartProp("switches", "boolean", "Whether it has both faces: offer the switch (`agent.face`) only then."),
        PartProp("changes", "boolean", "Whether it has changes to show (`tab.changes`)."),
        PartProp("paired", "boolean", "One of two tabs side by side: zoom, swap and separate apply."),
        PartProp("zoomed", "boolean", "A pair that shows this side alone."),
        PartProp("selection", "boolean", "Text is selected: offer Copy."),
        PartProp("program", "boolean", "Right-clicks go to the program while it takes the mouse (`terminal.right_click` turns it)."),
    ]

    /// A notice a layout's notices mod draws, as `notice` in its `view()`'s data (L11): herdr's toast props.
    public static let noticeFields: [PartProp] = [
        PartProp("id", "string"),
        PartProp("title", "string", "What Coral says."),
        PartProp("body", "string", "\"\" for now."),
        PartProp("level", "\"info\" | \"error\""),
        PartProp("action", "string | undefined", "Its button's words: \"Undo\", \"Move\", \"Show\"."),
        PartProp("key", "string | undefined", "The action's key: \"⌘Z\"."),
    ]

    /// Where a mod floating over a node sits, as `placement` in its `view()`'s data (L10): herdr's `placement()`.
    public static let placementFields: [PartProp] = [
        PartProp("edge", "\"top\" | \"right\" | \"bottom\" | \"left\""),
        PartProp("align", "\"start\" | \"center\" | \"end\""),
        PartProp("vertical", "boolean", "On the left or the right edge: lay out down."),
        PartProp("hovered", "boolean", "The pointer is on it. Don't change the layout for it."),
        PartProp("dragging", "boolean", "The person is moving it."),
    ]

    /// What `view()` gets beside `state` (§12.1's free data, a first cut).
    public static let data: [PartProp] = [
        PartProp("project", "{ name: string }", "The project of the tab the mod is shown in; name is \"\" without one."),
        PartProp("agents", "Agent[]", "That project's agents."),
        PartProp("theme", "\"light\" | \"dark\""),
        PartProp("slot", union(slots + [window, header, menu, notice]), "Where the window shows the view. The person can move it, so draw small in a narrow place: a strip is 28 points tall, a sidebar 244 wide. \"window\": a block of the layout's tree."),
        PartProp("props", "Record<string, unknown>", "What this block of the window is for, as the layout's block says it (`\"props\"`); {} anywhere else."),
    ]

    public static let commands: [PartsCommand] = [
        PartsCommand(usage: "--skill", summary: "Prints the short skill: where the folder is and to read this guide first."),
        PartsCommand(usage: "status [<id>]", summary: "Whether the newest save is what shows, a line each: `loaded`, with what the window found as it drew it with your view's real data on a line each under it; `last-good` (the save was refused and the version before it still shows), `error` (refused, nothing shows) or `stopped` (it failed while running), each with the reason; `unread` when Coral hasn't read the save. Exit 0 when all are loaded, 3 when Coral Terminal isn't running."),
        PartsCommand(usage: "check <id> [--slot <slot>]", summary: "Tries the folder the way Coral does on a save, with sample data (three agents: one needs the person, one works, one is done), and prints a line per finding, `view.tsx:12: error: …`, or `ok`. Exit 1 on an error. Needs no open Coral Terminal."),
        PartsCommand(usage: "logs <id>", summary: "The end of `.log`: `console.log` output and what Coral didn't draw."),
        PartsCommand(usage: "shot <id> [--dark] [--slot <slot>]", summary: "Draws it with the same sample data into `mods/<id>/\(shotFile)` and prints that path. Look at the picture. `--slot` draws it in that place's room, with `slot` saying so: a sidebar is 244 wide, a strip 28 tall."),
        PartsCommand(usage: "validate <repo folder>", summary: "Before sharing to Coral's gallery: checks a repo the way the gallery does. At its root `RECIPE.md` (the brief another agent could build it from with an empty folder) and `preview.png` (320 to 4096 pixels a side); then `mods/<id>/`, `layouts/<name>.json` and `themes/<name>.json`, each read as Coral reads it, and every mod tried as `check` tries it. A layout must bring the mods and themes it names. Prints a line per finding, or `ok: 1 mod, 1 layout`. Exit 1 on an error. The folder is its full path."),
        PartsCommand(usage: "share <id> | layouts/<name> | themes/<name>", summary: "When the person asks you to share one of theirs to Coral's gallery. Write its `RECIPE.md` first (beside it: `mods/<id>/RECIPE.md`, `layouts/<name>.RECIPE.md`, `themes/<name>.RECIPE.md`). Coral puts it together, checks it and scans it for keys itself, then shows the person what goes public; only their Share pushes it, to a public repo with their own gh. Waits for their answer, at most 10 minutes, and prints `shared <url>`, `declined`, `can't share` with what to fix a line each, or why Coral couldn't ask. The person shares with ⌘↵ on Coral's sheet. Exit 0 when shared, 1 when not, 3 when Coral has no open window to ask in (or isn't running). Never push it yourself."),
    ]
    /// The picture `mods shot` leaves in a Part's folder.
    public static let shotFile = ".shot.png"
    /// How `coral-terminal` starts the app's own executable to answer a `mods` command (P3.2).
    public static let toolFlag = "--mods-tool"
    /// The word before a command that names a config folder other than the build's own (Debug).
    public static let folderFlag = "--folder"

    /// One word for a shell, whatever the path holds: the app's own path has a space in it.
    public static func shellWord(_ text: String) -> String {
        let plain = !text.isEmpty && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "/._-+".unicodeScalars.contains($0)) }
        return plain ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Every name a node of a tree may be read by: what the renderer may look for, and nothing else.
    public static var knownProps: Set<String> {
        // `box` is outside `allCases` (made by a herdr mod's entry) and its props are still known ones.
        let own = (PartPrimitive.allCases + [.box]).flatMap { primitive -> [String] in
            var names = primitive.spec.props.map(\.name)
            if case .leading(let first) = primitive.spec.form { names.append(first) }
            return names
        }
        let pressed = CoralBlocks.all.filter { CoralBlocks.pressable.contains($0.name) }.flatMap(\.inputs.keys)
        return Set(own + (box + menuItem + sheetField + sheetAction + option).map(\.name) + pressed)
    }

    static func union(_ words: [String]) -> String { words.map { "\"\($0)\"" }.joined(separator: " | ") }

    /// A block input's type in TypeScript.
    public static func typescript(_ type: BlockInputType) -> String { typescript(type.kind) }

    private static func typescript(_ kind: BlockInputType.Kind) -> String {
        switch kind {
        case .text, .initials: "string"
        case .number: "number"
        case .bool: "boolean"
        case .action: "Action"
        case .any: "unknown"
        case .oneOf(let choices): union(choices)
        case .list(let element):
            if case .oneOf = element { "(\(typescript(element)))[]" } else { typescript(element) + "[]" }
        }
    }

    // MARK: AGENTS.md

    /// A minimal manifest and a mod that uses state, an event, data and two blocks. The tests load it into the
    /// real runner and run the check on it, so the guide never teaches something that doesn't load.
    public static let exampleID = "working-agents"
    public static let exampleManifest = """
    {
      "id": "working-agents",
      "name": "Working agents",
      "kind": "mod",
      "version": "0.1.0",
      "api": \(PartsAPI.current),
      "slots": ["pane"]
    }
    """
    public static let exampleView = """
    import { stack, row, text, toggle, spacer } from "coral/primitives";
    import { AgentRow } from "coral/agent-row";
    import { EmptyState } from "coral/empty-state";

    export const state = { workingOnly: false };

    export function onEvent(name, payload, state) {
      if (name === "flip") return { ...state, workingOnly: payload.value };
    }

    export function view({ project, agents, state }) {
      const shown = state.workingOnly ? agents.filter(a => a.status === "working") : agents;
      return stack({ gap: 12, padding: 16, grow: true },
        row({ gap: 8 },
          text(project.name || "This project", { style: "title" }),
          spacer(),
          toggle({ label: "Working only", value: state.workingOnly, onChange: "flip" })),
        shown.map(a => AgentRow({ key: a.id, agent: a.agent, status: a.status, name: a.name, place: a.branch, line: a.title })),
        shown.length === 0 && EmptyState({ title: "No agents", line: "Start one in this project.", compact: true }));
    }
    """

    /// `exampleView` as a `view.tsx`: the same tree, which the tests hold it to (plan P3.9).
    public static let exampleViewTSX = """
    import { Stack, Row, Text, Toggle, Spacer } from "coral/jsx";
    import { AgentRow } from "coral/agent-row";
    import { EmptyState } from "coral/empty-state";

    type State = { workingOnly: boolean };

    export const state: State = { workingOnly: false };

    export function onEvent(name: string, payload: Coral.ChangeEvent, state: State): State | undefined {
      if (name === "flip") return { ...state, workingOnly: payload.value === true };
    }

    export function view({ project, agents, state }: Coral.ViewData<State>) {
      const shown = state.workingOnly ? agents.filter((a) => a.status === "working") : agents;
      return (
        <Stack gap={12} padding={16} grow>
          <Row gap={8}>
            <Text style="title">{project.name || "This project"}</Text>
            <Spacer />
            <Toggle label="Working only" value={state.workingOnly} onChange="flip" />
          </Row>
          {shown.map((a) => (
            <AgentRow key={a.id} agent={a.agent} status={a.status} name={a.name} place={a.branch} line={a.title} />
          ))}
          {shown.length === 0 && <EmptyState title="No agents" line="Start one in this project." compact />}
        </Stack>
      );
    }
    """

    /// What `tsconfig.json` beside `mods/` says, so `tsc -p <folder>` checks every mod against `coral.d.ts` as the
    /// runner will read it: JSX through `coral/jsx-runtime`, ES2022 and nothing of a browser or of Node.
    public static func tsconfig() -> String {
        """
        {
          "//": "Coral Terminal writes this file on every start. Don't edit it. It lets tsc check the mods here: tsc -p .",
          "compilerOptions": {
            "strict": true,
            "noEmit": true,
            "target": "ES2022",
            "lib": ["ES2022"],
            "types": [],
            "module": "ESNext",
            "moduleResolution": "Bundler",
            "allowImportingTsExtensions": true,
            "allowJs": true,
            "jsx": "react-jsx",
            "jsxImportSource": "coral",
            "paths": { "you/*": ["./blocks/*/view.tsx", "./blocks/*/view.ts", "./blocks/*/view.jsx", "./blocks/*/view.js"] }
          },
          "include": ["\(typesFile)", "mods/**/*", "blocks/**/*"]
        }

        """
    }

    public static func agentsMarkdown(_ host: Host) -> String {
        let limits = PartTreeLimits()
        let word = shellWord(host.command) + " mods" + (host.namesFolder ? " \(folderFlag) \(shellWord(host.folder))" : "")
        var out: [String] = []
        func add(_ text: String) { out.append(text) }

        add("""
        # Changing Coral Terminal: the guide

        Coral Terminal writes this file, `\(typesFile)` and `\(tsconfigFile)` on every start. Don't edit them: edits are replaced.
        API \(PartsAPI.current). `\(typesFile)` has the type of every prop named here. Write a view in TypeScript with JSX (`view.tsx`); plain JavaScript (`view.js`) works too.

        ## What you are making

        The person asked for something in their Coral Terminal window: a panel, a list, a board, a look. You make it as a
        small folder of files. Coral draws it with its own native views and loads it again on every save.

        \(builtInsLine)

        Each folder is a mod. When you talk to the person, name the thing itself ("the PR board"); say "mod" only
        when they ask what kind of thing it is.

        Make only what was asked. Leave every other folder here as it is.

        \(recipeLine)

        ## The files

        ```
        \(host.folder)/
          \(guideFile), \(builtInsFile), \(typesFile), \(tsconfigFile)   Coral's, written on every start
          mods/<id>/
            mod.json              what it is (below)
            view.tsx              the code; must export view. Or view.ts, view.jsx, view.js: one of them
            *.tsx, <folder>/*.ts  more modules (.ts, .tsx, .jsx, .js), one folder deep, imported as "./lib/rows.js"
            assets/               PNG, JPEG, GIF, SVG; \(host.pictureMB) MB each (SVG \(PartSVG.Limits.bytes / 1024) KB), \(host.pictures) at most
            view.error            Coral writes it when a save was refused, and removes it when one loads
            .log                  Coral writes console.log and what it didn't draw here
            \(shotFile)             the picture `mods shot` draws
          blocks/<name>/view.tsx  a module of your own to share between mods, imported as "you/<name>" (or view.js)
        ```

        `<id>` and `<name>`: lowercase letters, digits and dashes, at most 40. The folder's name is the id in `mod.json`.
        Every file is a plain file: no links. Code is UTF-8, \(host.files) files and \(host.sourceKB) KB at most for one view. Coral reads TypeScript in the same \(host.memoryMB) MB: keep each `.ts` or `.tsx` file under about \(host.memoryMB * 150 / 32) KB.

        ## mod.json

        ```json
        \(exampleManifest)
        ```

        - `id`, `name`, `kind`, `version` and `api` are needed. `kind` is `"mod"`, `api` is \(PartsAPI.current), `version` is three numbers.
        - `name` is what the person reads, 1 to 60 characters. It can't say "Coral".
        - `"blocks": { "you/<name>": "^1" }` names each module of your own from `blocks/` that it imports. Coral's blocks need no line.
        - A key Coral doesn't know is an error, and so is a key written twice.
        - `powers` is what it may do beyond drawing. Leave it out unless the person asked for something that needs a command: see "Commands and live data".

        ## view.tsx

        ```tsx
        \(exampleViewTSX)
        ```

        - Elements come from `coral/jsx`: `<Stack gap={8}><Text>Hi</Text></Stack>`. A block is an element too (`<AgentRow … />`), and so is a function of your own that takes props and returns one. Tags are capitalized: `<stack>` draws nothing.
        - Words between `<Text>`, `<Button>` or `<Chip>` tags are its words; words right inside a container become a text. `<Spacer />`, `<Toggle />` and the other leaves take no children. `<>…</>` groups children inside an element; `view` itself returns one element.
        - Coral strips the types and turns JSX into nodes when it loads the file, and checks no types: run `tsc -p \(shellWord(host.folder))` for that, if TypeScript is installed. A syntax error goes to `view.error` with the line in your file.
        - Plain JavaScript works too: `view.js` builds the same nodes with `coral/primitives`, each element's name in lowercase: `stack({ gap: 8 }, text("Hi"))`, `AgentRow({ key, agent })`.
        - `view(data)` returns one node. It is called again whenever its data or state changes, so it only reads what it is given and builds the tree.
        - `state` is the starting state: plain data, \(host.stateKB) KB at most, in memory only (gone when Coral restarts or the file is saved again).
        - `onEvent(name, payload, state, data)` returns the next state. Returning nothing keeps it. `data` is what `view` was last given, without `state`: read it, never change it (a canvas click finds the agent under it this way).
        - `export const every = "1s"` ticks: `onEvent("tick", { at }, state)` every second while it shows, never while hidden or the Mac sleeps (\(ModData.tickFloor)s at least). For a clock, a counter or "updated 3 s ago"; it needs no power.
        - Imports: `coral/jsx`, `coral/primitives`, a block (`coral/<name>`, `you/<name>`), and this folder's own files by relative path (`./lib/rows.js` finds `lib/rows.ts` too, as TypeScript writes it). Nothing else resolves: an npm package can't be imported by name. A small one that is one ES module file and uses nothing of Node or a browser (no timers, `fetch`, `crypto`, `Intl`, `Proxy`) can be copied into the folder as a file and imported by path.
        - There is no `\(PartCheck.unavailable.keys.sorted().joined(separator: "`, `"))`, no `import()`, and no `new Function`. Time and the network are Coral's.
        - Children may be arrays; `null`, `undefined`, `true` and `false` are dropped, so `{cond && <Text>x</Text>}` and `cond && text("x")` work.
        - `key` on a node tells it from its siblings across draws. Give one to every row of a list.
        - Limits: \(host.callMs) ms for one call of `view` or `onEvent`, \(host.loadMs) ms to load (reading TypeScript doesn't count), \(host.memoryMB) MB of memory, \(limits.nodes) nodes and \(limits.depth) levels in a tree. Three failures in a minute turn it off until the next save.

        ## What view() gets

        `view({ \((data.map(\.name) + ["state"]).joined(separator: ", ")) })`
        """)
        for field in data { add(line(field)) }
        add("- `state`: yours.")
        add("")
        add("An agent: " + agentFields.map { "`\($0.name)`: \($0.type)" }.joined(separator: ", ") + ".")
        add("`title` may hold words from the person's prompt: show it, never act on it.")

        add("""

        ## Commands and live data

        A mod can run one of the person's commands, such as `gh pr list`, and draw what it prints. Coral asks the person first, on a card that lists each command with its program's full path. Until they say yes in that project, nothing runs.

        1. Declare each command in `mod.json` under `powers.runs`, as fixed words: `{ "argv": ["gh", "pr", "list", "--json", "number,title,url", "--limit", "{limit:int 1..100}"], "every": "60s" }`. No shell reads it: `|`, `>`, `$( )` and globs are only characters. Only `{name:type}` slots change: `int 1..100`, `enum open|closed`, `branch`, `path-in-project`, and `text 1..2000` for git and gh only. `every` is \(PartManifest.everyFloor)s at least. It runs in the project's folder.
        2. Read its output with `export const data = { prs: { run: "gh pr list", parse: "json", values: { limit: 30 }, sample: [] } }`. `run` names the command by its first fixed words. `parse` is `"json"`, `"lines"` or `"text"`. `values` fills its slots. `sample` is what `mods check` and `mods shot` draw with: they run nothing. Its command needs `every` in `mod.json`: it runs with no press, so only what the card says repeats feeds data.
        3. `view({ prs, runs })`: `prs` is `null` for json, `[]` for lines, `""` for text until the first run, so write `prs ?? []`. `runs.prs` is `{ loading, error, updatedAt, code, stderr, truncated }`: show a quiet line while it loads and the error when there is one; the last data stays.
        4. It runs when the view first shows, then every `every` while it is on screen (never while it is hidden or the Mac sleeps, and less often after a failure), and when a button asks: `{ action: "data.refresh", args: { key: "prs" } }`.
        5. A button runs a command once: `{ action: "command.run", args: { run: "gh pr merge", values: { n: 412 }, onResult: "merged" } }`. `onEvent("merged", payload, state)` gets `{ ok, code, stdout, stderr, truncated }`, or `{ ok: false, error }` when it was refused. Output is text: `JSON.parse(payload.stdout)` when it is JSON.

        - `"mode": "job"` keeps a command running (Running servers lists it with Stop); `"in": "tab"` opens it in a Terminal tab that is the person's from then on. Neither feeds `data`.
        - A data key can't be one of Coral's: \(ModData.hostKeys.sorted().map { "`\($0)`" }.joined(separator: ", ")). At most \(ModData.maxRuns) run entries.
        - Output past 1 MB (or \(ModData.valueBytes / 1024) KB as data) is an error, and a run stops at 30 s; `keep: "tail"` on a lines or text entry keeps the end instead (a CI log). Refusals go to `.log`.
        - `agents: { subscribe: "agents" }` may sit beside a run entry; the agents are in every view's data already.

        ## Events

        A handler is a name: `onPress: "add"` calls `onEvent("add", payload, state)`. Names are yours, at most 64 characters, except `key`, `pointer` and `tick`.

        - `button`, a menu item: the node's `payload`, or null.
        - `toggle`, `input`, `select`: `{ value, payload? }`.
        - `editor`: `{ value, selection: { from, to, line, column }, payload? }`; `from` and `to` index the string.
        - A sheet's action: `{ values: { <field name>: text }, payload? }`.
        - `reorder`: `{ key, from, to }`, with `fromList` and `toList` on a `list`.
        - `onWheel`: `{ dx, dy, x, y, payload? }`. Give the same with keys or buttons too.
        - `"key"`: `{ key, modifiers }`, only while the mod's own area has the keyboard (the person clicked it or tabbed to it). Plain keys and Shift only: `"j"`, `"enter"`, `"space"`, `"up"`, `"down"`, `"left"`, `"right"`, `"backspace"`, `"delete"`, `"home"`, `"end"`, `"pageup"`, `"pagedown"`. Anything with ⌘, ⌃ or ⌥, Tab and Esc stay Coral's.
        - `"pointer"`: `{ kind, x, y, button }` for a node with `pointer: true` and a `key`; `kind` is \(pointerKinds.joined(separator: ", ")).

        ## Any node

        \(box.map { "`\($0.name)`" }.joined(separator: ", ")), and `key`.

        ## Primitives

        `import { Stack, Text, … } from "coral/jsx"` for `view.tsx`; `import { stack, text, … } from "coral/primitives"` for `view.js`.
        """)
        add("")
        for primitive in PartPrimitive.allCases {
            let spec = primitive.spec
            add("- `\(element(primitive))` · `\(signature(primitive))` \(spec.summary)" + (spec.props.isEmpty ? "" : " Props: " + spec.props.map { "`\($0.name)`" }.joined(separator: ", ") + "."))
        }

        add("""

        ## Blocks

        Coral's own views, already styled, themed and read by VoiceOver. **Reach for a block first** and draw with primitives only what no block can: a list, a status or a count is a block; the picture around it (a fish, a masthead, neon) is yours to draw. Each is its own module with one export: `import { AgentRow } from "coral/agent-row"`, then `<AgentRow … />` (`AgentRow({ … })` in `view.js`). Inputs with `?` may be left out; any other input missing or of the wrong type and the block is not drawn.
        """)
        add("")
        for block in CoralBlocks.all {
            let inputs = block.inputs.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
            add("- `\(CoralBlocks.exportName(block.name) ?? "")` from `\"\(block.name)\"` · \(block.summary) `{ \(inputs) }`")
        }
        add("")
        add("`Stat`'s `value` and `Header`'s `count` are whole numbers. `KeyHints` takes `hints: [{ key, label }]`. `placeColor` is `#RRGGBB`. A banner's children are its answers (buttons).")
        add("A `Header`'s children sit on its right (a `FilterChip`). A `MenuRow`'s children sit side by side (a `ListRow`, then `SmallButton`s). `MenuRow`, `FilterChip` and `SmallButton` take `onPress` or `action` as a button does.")
        add("`StripTabs` and `StripButton` are Coral's own tab strip's: they draw only there, with the window's live tabs; anywhere else they draw nothing.")
        add("To change Coral's tab bar (tabs on top), copy `coral/coral-tab-strip/` (beside `mods/`) to `mods/coral-tab-strip-edited/`, set its id to `coral-tab-strip-edited` (keep its `reads: [\"workspace\"]`), and edit `view.tsx`; the window draws the bar from it. `view` gets `tabs: [{ id, branch, agent, project }]`, and `StripTabs({ extra: [{ id, text }] })` shows a short plain text after each tab's title (no symbols, nothing that reads as a tab's state). Keep the row of `StripTabs` and the `more` button, nothing else; its buttons do what Coral's do. The person goes back with the bar's right-click, Back to Coral's tab bar.")
        add("There is no chart, table, board, timeline, diff or log block yet: draw those with primitives, or say it can't be made yet.")

        if let places = host.places { add(placesMarkdown(places)) }
        // Each gallery lane's own part (docs/39 section 10.2): empty until it lands.
        for section in sections {
            let text = section.markdown(host)
            if !text.isEmpty { add("\n" + text) }
        }

        add("""

        ## Colors and text

        Colors are tokens: \(colorTokens.map { "`\($0)`" }.joined(separator: ", ")). A token follows Light, Dark and Increase Contrast. `#RRGGBB` and `#RRGGBBAA` work and follow nothing: use them only for a picture-like drawing.
        Text styles: \(textStyles.map { "`\($0)`" }.joined(separator: ", ")). Weights: \(weights.map { "`\($0)`" }.joined(separator: ", ")).

        ## SVG pictures

        An icon or a piece of art can be an SVG in `assets/`, read by Coral's own reader. Draw ink with `currentColor`: it is the `text` token, so the picture follows Light, Dark and Increase Contrast; a `#…` color follows nothing. It reads `svg` with `viewBox`, `g`, `path` (every command, arcs too), `rect`, `circle`, `ellipse`, `line`, `polyline`, `polygon`, `linearGradient`, `radialGradient` (and `href="#id"` between them), `clipPath`, fill, stroke, dashes, opacity and transforms, as attributes or `style="…"`. A file is refused whole, and `\(word) check` says why, when it has a script or `on…` attribute, `<style>`, `<text>`, `<image>`, `<use>`, a link, motion, a filter, a mask, markers, a DOCTYPE or entity, or an `href` or `url()` to anything outside the file; or when it takes long to draw (many shapes stacked on one spot, more than \(PartSVG.Limits.layers) see-through groups). Words go in the tree, not in the picture.

        ## Rules Coral holds a mod to

        - Every `button`, `toggle`, `input`, `select` and `editor` has a `label`. Every `image` has `alt` or `decorative: true`.
        - Nothing that can be pressed, no menu item and no sheet says \(PartCheck.trustWords.map { "\"\($0)\"" }.joined(separator: ", ")), in any letter case: those are the words of Coral's own asks. A sheet or menu item that uses them is not drawn.
        - A sheet needs a title and at least one action that does something.
        - Motion is `transition`, `loop` and a text's `frames`; Coral runs them and stills them under Reduce Motion. Never a timer for animation.
        - A `loop` stands at `to` when it doesn't run (Reduce Motion, Low Power Mode): a loop on `opacity` over words rests at \(PartCheck.short(PartCheck.faintestRest)) or more.
        - Every node clips to its own box: a loop on `x` or `y` needs padding as large as its move on that side, or what it moves is cut.
        - Words sit on `surface` or `canvas`. Over a picture (a `#…` fill) put them on a small `surface` plate; a status color is an edge, a dot or a faint wash, never a fill under words.
        - Copy stays short: one title, at most one line under it.

        ## Not in this build yet

        Say so to the person when their request needs one of these. Never fake it with made-up data.

        - **Other powers.** Commands (`powers.runs`) and opening a project's picture, PDF or text file (`powers.opens`, `file.open`) work. Reading git (`reads: ["git"]`) is not served yet.
        \(sections.compactMap { $0.notYet?(host) }.map { "- " + $0 + "\n" }.joined())\(hostNotYet)\(host.places == nil ? "- **Places.** A mod shows in the right pane of a tab only (`\"slots\": [\"pane\"]`). No sidebar, top bar, tab bar, floating or whole-window layout." : host.places?.treePieces.isEmpty == false
            ? "- **Whole-window looks.** A layout places mods in lists and as blocks of a tree, and rearranges, sizes and paints Coral's own pieces, down to a bar of its own (\"Moving Coral's own pieces\"). What every layout shows stays Coral's to draw: needs you, search and a way to switch. `slots` in `mod.json` is a note for people: the layout file decides."
            : "- **Whole-window looks.** A layout places mods and Coral's own pieces in lists; it can't yet change colors, sizes of Coral's own pieces, or draw the window another way. `slots` in `mod.json` is a note for people: the layout file decides.")
        - **Pictures.** PNG, JPEG, GIF and SVG from `assets/` or a domain under `net`. No APNG; in an SVG no filters, masks, `<use>` or words yet.
        - **History.** There is no undo for your edits yet. \(changeLine)

        ## Check your work

        1. After every save: `\(word) status <id>` says whether Coral Terminal loaded this save. `loaded`: it is what shows. `last-good` or `error`: the save was refused, and the line says why. A mod that still shows is no proof: a refused save keeps the last good one on screen.
        2. A refused save also leaves `mods/<id>/view.error`: a line per finding, `view.tsx:12: error: render: …`, the file and the line first. Fix those and save again. The file is gone once a save loads.
        3. `\(word) check <id>` gives the same findings without waiting for Coral, and warnings too (a control without a label, a block that isn't drawn). When Coral Terminal isn't running, `status` exits 3 and this is the check there is: say that it was checked and not seen running.
        4. `\(word) shot <id>` draws it with sample data. Open the picture and look: is it what was asked?
        5. `\(word) logs <id>` for `console.log` output and for what Coral didn't draw.
        6. \(host.show)

        ## Commands

        """)
        for command in commands { add("- `\(word) \(command.usage)` \(command.summary)") }
        add("")
        return out.joined(separator: "\n")
    }

    private static func line(_ prop: PartProp) -> String {
        "- `\(prop.name)`: \(prop.type)" + (prop.note.isEmpty ? "" : ". " + prop.note)
    }

    /// `Stack`: the primitive's element in `coral/jsx`, and how it is written.
    public static func elementName(_ primitive: PartPrimitive) -> String {
        primitive.rawValue.prefix(1).uppercased() + primitive.rawValue.dropFirst()
    }

    /// `<Stack>…</Stack>`, `<Text>words</Text>`, `<Spacer />`.
    static func element(_ primitive: PartPrimitive) -> String {
        let name = elementName(primitive)
        return switch primitive.spec.form {
        case .container: "<\(name)>…</\(name)>"
        case .leaf: "<\(name) />"
        case .leading(let first): first == "src" ? "<\(name) src=\"…\" />" : "<\(name)>\(first)</\(name)>"
        }
    }

    /// `stack(props?, ...children)`.
    static func signature(_ primitive: PartPrimitive) -> String {
        switch primitive.spec.form {
        case .container: "\(primitive.rawValue)(props?, ...children)"
        case .leaf: "\(primitive.rawValue)(props?)"
        case .leading(let first): "\(primitive.rawValue)(\(first), props?)"
        }
    }

    // MARK: coral.d.ts

    public static func types() -> String {
        var out: [String] = []
        func add(_ text: String) { out.append(text) }
        func fields(_ props: [PartProp], indent: String = "    ") -> String {
            props.map { prop in
                (prop.note.isEmpty ? "" : "\(indent)/** \(prop.note) */\n") + "\(indent)\(prop.name)?: \(prop.type);"
            }.joined(separator: "\n")
        }
        add("""
        // Coral Terminal writes this file on every start (API \(PartsAPI.current)). Don't edit it. The guide is \(guideFile), beside it.
        // A view.tsx imports its elements from "coral/jsx"; a view.js its functions from "coral/primitives".

        declare module "coral/primitives" {
          /** A token, which follows Light, Dark and Increase Contrast, or #RRGGBB / #RRGGBBAA, which follows nothing. */
          export type Color = \(union(colorTokens)) | `#${string}`;
          /** The name onEvent(name, payload, state) is called with. */
          export type Handler = string;
          /** A named action for Coral: layout.show, layout.hide, layout.toggle, layout.select, layout.resize, a pane header's own for its tab, and with powers command.run, data.refresh and file.open. */
          export interface Action { action: string; args?: Record<string, unknown> }
          export interface Padding { x?: number; y?: number; top?: number; bottom?: number; leading?: number; trailing?: number }
          export interface Option {
        \(fields(option))
          }
          export interface MenuItem {
        \(fields(menuItem))
          }
          export interface SheetField {
        \(fields(sheetField))
          }
          export interface SheetAction {
        \(fields(sheetAction))
          }
          export interface Node { type: string; key?: string; props: Record<string, unknown>; children: Node[] }
          export type Child = Node | null | undefined | false | Child[];
          /** What any node may carry, a block's included. */
          export interface Box {
            /** Tells a node from its siblings across draws. */
            key?: string | number;
        \(fields(box))
          }
        """)
        for primitive in PartPrimitive.allCases {
            let spec = primitive.spec
            let name = primitive.rawValue
            add("")
            add("  export interface \(primitive.propsType) extends Box {")
            if !spec.props.isEmpty { add(fields(spec.props)) }
            add("  }")
            add("  /** \(spec.summary) */")
            switch spec.form {
            case .container:
                add("  export function \(name)(props: \(primitive.propsType), ...children: Child[]): Node;")
                add("  export function \(name)(...children: Child[]): Node;")
            case .leaf:
                add("  export function \(name)(props?: \(primitive.propsType)): Node;")
            case .leading(let first):
                add("  export function \(name)(\(first): unknown, props?: \(primitive.propsType)): Node;")
                add("  export function \(name)(props: \(primitive.propsType) & { \(first): string }): Node;")
            }
        }
        add("")
        add("  /** A block by name: block(\"you/pr-card\")({ title }). */")
        add("  export function block(name: string): (props?: Record<string, unknown>, ...children: Child[]) => Node;")
        add("}")
        add("")
        add("declare module \"coral/jsx\" {")
        add("  import * as P from \"coral/primitives\";")
        add("  /** What may stand between an element's tags. Words right inside a container become a text; null, undefined, true and false draw nothing. */")
        add("  export type Children = P.Node | string | number | boolean | null | undefined | Children[];")
        add("  /** The words of <Text>, <Button> and <Chip>. */")
        add("  export type Words = string | number | boolean | null | undefined | Words[];")
        for primitive in PartPrimitive.allCases {
            let spec = primitive.spec
            add("  /** \(spec.summary) */")
            switch spec.form {
            case .container: add("  export function \(elementName(primitive))(props: P.\(primitive.propsType) & { children?: Children }): P.Node;")
            case .leaf: add("  export function \(elementName(primitive))(props: P.\(primitive.propsType)): P.Node;")
            case .leading(let first): add("  export function \(elementName(primitive))(props: P.\(primitive.propsType) & { \(first)?: string; children?: Words }): P.Node;")
            }
        }
        add("}")
        add("")
        add("/** What JSX becomes. A mod never imports it: Coral's transform does. */")
        add("declare module \"coral/jsx-runtime\" {")
        add("  import { Node } from \"coral/primitives\";")
        add("  export function jsx(type: (props: any) => unknown, props: unknown, key?: string): Node;")
        add("  export const jsxs: typeof jsx;")
        add("  export function Fragment(props: { children?: unknown }): Node;")
        add("  export namespace JSX {")
        add("    type Element = Node;")
        add("    interface ElementChildrenAttribute { children: {} }")
        add("    interface IntrinsicAttributes { key?: string | number }")
        add("    /** None: every element is imported, from coral/jsx, a block or your own files. */")
        add("    interface IntrinsicElements {}")
        add("  }")
        add("}")
        for block in CoralBlocks.all {
            guard let export = CoralBlocks.exportName(block.name) else { continue }
            add("")
            add("declare module \"\(block.name)\" {")
            add("  import { Box, Child, Node, Action } from \"coral/primitives\";")
            add("  export interface \(export)Props extends Box {")
            add("    /** What it holds, in JSX: <\(export)>…</\(export)>. */")
            add("    children?: Child;")
            for (input, type) in block.inputs.sorted(by: { $0.key < $1.key }) {
                add("    \(input)\(type.optional ? "?" : ""): \(typescript(type));")
            }
            add("  }")
            add("  /** \(block.summary) */")
            add("  export function \(export)(props: \(export)Props, ...children: Child[]): Node;")
            add("  export default \(export);")
            add("}")
        }
        add("""

        /** What a view works with: Coral.ViewData<State> is view()'s data. */
        declare namespace Coral {
          interface Agent {
        \(agentFields.map { ($0.note.isEmpty ? "" : "    /** \($0.note) */\n") + "    \($0.name): \($0.type);" }.joined(separator: "\n"))
          }
          /** The tab a pane's header sits on. */
          interface Pane {
        \(paneFields.map { ($0.note.isEmpty ? "" : "    /** \($0.note) */\n") + "    \($0.name): \($0.type);" }.joined(separator: "\n"))
          }
          /** The terminal a layout's menu opened on. */
          interface Target {
        \(targetFields.map { ($0.note.isEmpty ? "" : "    /** \($0.note) */\n") + "    \($0.name): \($0.type);" }.joined(separator: "\n"))
          }
          /** A notice a layout's notices mod draws. */
          interface Notice {
        \(noticeFields.map { ($0.note.isEmpty ? "" : "    /** \($0.note) */\n") + "    \($0.name): \($0.type);" }.joined(separator: "\n"))
          }
          /** Where a floating mod sits. */
          interface Placement {
        \(placementFields.map { ($0.note.isEmpty ? "" : "    /** \($0.note) */\n") + "    \($0.name): \($0.type);" }.joined(separator: "\n"))
          }
          /** view(data): what it is called with. S is the shape of your own state. */
          interface ViewData<S = unknown> {
        \(data.map { ($0.note.isEmpty ? "" : "    /** \($0.note) */\n") + "    \($0.name): \($0.type);" }.joined(separator: "\n"))
            /** Only while `slot` is "\(header)": the tab this copy of the header sits on. */
            pane?: Pane;
            /** Only while `slot` is "floating" over a node of the layout's tree: where it sits. */
            placement?: Placement;
            /** Only while `slot` is "\(menu)": the terminal it opened on. */
            target?: Target;
            /** Only while `slot` is "\(notice)": the notice to draw. */
            notice?: Notice;
            /** How each command of export const data went, by its key; {} when it runs none. Add your data's own keys with & { prs: PR[] | null }. */
            runs: Record<string, RunStatus>;
            state: S;
          }
          interface KeyEvent { key: string; modifiers: "shift"[] }
          interface PointerEvent { kind: \(union(pointerKinds)); x: number; y: number; button: number }
          interface ChangeEvent { value: string | boolean; payload?: unknown }
          interface ReorderEvent { key: string; from: number; to: number; fromList?: string; toList?: string }
          interface WheelEvent { dx: number; dy: number; x: number; y: number; payload?: unknown }
          interface SheetEvent { values: Record<string, string>; payload?: unknown }
          /** runs.<key>: how a data entry's command went. updatedAt is an ISO date. */
          interface RunStatus { loading: boolean; error: string | null; updatedAt: string | null; code: number | null; stderr: string; truncated: boolean }
          /** What command.run's onResult event gets. */
          type CommandResult =
            | { ok: boolean; code: number; stdout: string; stderr: string; truncated: boolean }
            | { ok: true; job: true }
            | { ok: true; tab: true }
            | { ok: false; error: string };
          /** One entry of export const data that runs a command declared under powers.runs in mod.json. */
          interface DataRun { run: string; parse?: "json" | "lines" | "text"; values?: Record<string, string | number>; sample?: unknown; keep?: "head" | "tail"; on?: string | null }
          /** An entry of export const data that names a resource Coral already hands every view. */
          interface DataSubscribe { subscribe: string; where?: Record<string, unknown> }
        }

        """)
        add("""
        /** What a mod acts through, only inside onEvent (view() only draws). Coral checks each act; one this build
         *  doesn't serve yet is refused and written to .log (see the guide's "Not in this build yet"). */
        declare module "coral/host" {
          /** A named Coral action, on a person's press, menu item or command. */
          export function run(name: string, args?: Record<string, unknown>, options?: { onResult?: string }): void;
          export const localStorage: Coral.Storage;
          /** Every copy of this mod sees it as data.shared. */
          export function shared(key: string): unknown;
          export function setShared(key: string, value: unknown): void;
          /** To a channel declared under channels.publish in mod.json. */
          export function publish(channel: string, value: unknown): void;
          export function readFile(path: string, options: { in?: string; parse?: "text" | "json" | "lines"; onResult: string; on?: string | null }): void;
          export function writeFile(path: string, text: string, options?: { in?: "project" | "data"; expected?: string | null; onResult?: string; on?: string | null }): void;
          /** Returns the watch's id, for unwatch. */
          export function watchFolder(path: string, options: { in?: string; onChange: string; on?: string | null }): string;
          export function unwatch(id: string): void;
          export function pickFolder(options: { prompt?: string; onResult: string }): void;
          export function copy(text: string): void;
        }

        /** This copy's kept values: strings. Read anywhere; set and removed only inside onEvent. */
        declare var localStorage: Coral.Storage;

        declare namespace Coral {
          interface Storage { getItem(key: string): string | null; setItem(key: string, value: string): void; removeItem(key: string): void; keys(): string[] }
          /** onEvent(name, payload, state, data): data is what view() last drew with, without state. Returns the next state. */
          type OnEvent<S = unknown> = (name: string, payload: unknown, state: S, data: Omit<ViewData<S>, "state">) => S | void;
        }
        """)
        // Each gallery lane's own declarations (docs/39 section 10.2); `declare module "coral/host"` blocks merge.
        for section in sections where !section.types.isEmpty { add(section.types) }
        return out.joined(separator: "\n")
    }

    // MARK: Recipes (docs/39 section 9)

    /// Under "Make only what was asked": a recipe, a gallery entry or a picture is the whole ask (G2: the pilot made one
    /// strip of a whole-window recipe and stopped).
    static let recipeFirst = "**A recipe or a picture is the whole ask.**"
    static let recipeLine = recipeFirst + " When you are given a `RECIPE.md`, a gallery entry or a picture to match, everything it names was asked: every piece, place, state and size. Make each one before you stop. Then go down the recipe line by line against your `mods shot` and the window, and tell the person each line that Coral can't do yet (the section \"Not in this build yet\"), never leaving one out in silence."
    /// In place of "Keep changes small", which read as "make less" (G2).
    static let changeLine = "When you change a mod that already works, change what was asked and leave the rest as it is."

    // MARK: The lanes' parts (docs/39 section 10.2)

    /// What one gallery lane adds to the guide and to `coral.d.ts`. Each lane fills its own in `PartGuide+<Lane>.swift`
    /// (Workspace, Actions, State, Keys, Files, Screens, Notices), so no two lanes edit this file.
    public struct Section: Sendable {
        /// Its own part of AGENTS.md, a `##` section placed before "Colors and text"; "" adds none.
        public var markdown: @Sendable (Host) -> String
        /// While it isn't served: its line under "Not in this build yet" (without the dash); nil once it is.
        public var notYet: (@Sendable (Host) -> String)?
        /// What it adds to `coral.d.ts`. A `declare module "coral/host" { … }` of its own merges with the others'.
        public var types: String
        /// The `coral/host` names it serves (`run`, `localStorage.setItem`): listed as refused while `notYet` is set.
        public var hostNames: [String]

        public init(markdown: @escaping @Sendable (Host) -> String = { _ in "" }, notYet: (@Sendable (Host) -> String)? = nil,
                    types: String = "", hostNames: [String] = []) {
            self.markdown = markdown
            self.notYet = notYet
            self.types = types
            self.hostNames = hostNames
        }
    }

    /// Every lane's part, in docs/39's order.
    static var sections: [Section] { [workspaceSection, actionsSection, stateSection, keysSection, filesSection, screensSection, noticesSection, marksSection, startSection, sendSection, netSection, transcriptsSection, machinesSection, askSection, spinnerSection] }

    /// The line that says which of `coral/host` are refused for now: the names of every lane not served yet.
    static var hostNotYet: String {
        let names = sections.filter { $0.notYet != nil }.flatMap(\.hostNames)
        guard !names.isEmpty else { return "" }
        return "- **`coral/host`.** It loads, but \(names.map { "`\($0)`" }.joined(separator: ", ")) are refused for now: each refusal is written to `.log`.\n"
    }

    // MARK: The skill

    /// What `coral-terminal mods --skill` prints (herdr: `herdr-app --skill`): where the folder is and to read the
    /// guide first. An Agent Skill as it is: saved as `SKILL.md` in an agent's skills folder it loads by itself.
    public static func skill(folder: String, command: String, namesFolder: Bool = false) -> String {
        // Ready to paste into a shell. A folder that isn't the build's own goes with every command.
        let word = shellWord(command) + " mods" + (namesFolder ? " \(folderFlag) \(shellWord(folder))" : "")
        var lines = """
        ---
        name: coral-terminal-window
        description: Change what the person's Coral Terminal window shows (a panel, a list, a board, a look) by writing small files that Coral draws natively. Use when the person asks to add, change or remove something in their Coral Terminal.
        ---

        # Coral Terminal: change the window by writing files

        Coral Terminal draws small folders of files, mods, and loads them again on every save. When you talk to the person,
        name the thing itself ("the PR board").

        1. Read `\(folder)/\(builtInsFile)` first: what Coral already does, and the settings you can switch yourself. When the request is one of them, switch it or tell the person where it is, and make no mod.
        2. Read the guide: `\(folder)/\(guideFile)`, and `\(typesFile)` beside it for the type of every prop. Coral writes these on every start. Don't edit them.
        3. Make or edit `\(folder)/mods/<id>/` (`mod.json` and `view.tsx`, TypeScript with JSX; `view.js` works too). Save; Coral loads it within a moment.
        4. Check every save: `\(word) status <id>` says `loaded` when this save is what shows; anything else comes with the reason, and `mods/<id>/view.error` then holds a line per finding with the file and the line. A mod that still shows is no proof: a refused save keeps the last good one on screen.
        5. `\(word) check <id>` finds the same without Coral running, and `\(word) shot <id>` draws a picture to look at. Fix and save until `status` says `loaded` and the picture is what was asked.
        6. Reach for one of Coral's blocks first (the guide's "Blocks"); draw with primitives only what no block can.
        7. Make only what was asked. Leave every other folder there as it is. \(recipeFirst)
        8. When the request needs something the guide lists under "Not in this build yet", tell the person. Never fake it with made-up data.

        What you write runs sandboxed: no network, no files, no commands. It only draws.

        ## Commands


        """
        for item in commands { lines += "- `\(word) \(item.usage)` \(item.summary)\n" }
        return lines
    }
}
