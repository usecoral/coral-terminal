import Foundation

/// The blocks Coral ships (docs/36 §9.2), as every surface knows them: name, version and inputs. The Mac draws each
/// with a view in Coral Terminal's `UI/Blocks`; the iPhone brings its own. A tree that names one of these with the
/// right inputs draws the same thing anywhere.
public enum CoralBlocks {
    private static func block(_ name: String, _ summary: String, _ inputs: [String: String]) -> BlockDescriptor {
        BlockDescriptor(name: "coral/" + name, summary: summary, inputs: inputs.mapValues { BlockInputType($0)! })
    }

    public static let all: [BlockDescriptor] = [
        block("stat", "A count and what it counts, with an optional status dot: \"● 1 needs you\".",
              ["value": "number", "label": "text"]),
        block("list-row", "One line: a mono value, a label and a quiet note on the right: \":3000  api dev server  Claude 1\".",
              ["value": "text", "label": "text", "note": "text?"]),
        block("agent-row", "An agent's mark and status ring, its name and place, and what it is on.",
              ["agent": "claudeCode|codex|copilot|openCode|antigravity|pi|shell", "status": "needsYou|working|done|idle", "name": "text",
               "place": "text?", "placeColor": "text?", "line": "text"]),
        block("code", "Code in a box with Copy, in syntax colors, numbered from 2 lines.",
              ["text": "text", "info": "text?"]),
        block("banner", "A tinted wash with its dot, a title and a line, and the answers on the right.",
              ["title": "text", "line": "text?"]),
        block("empty-state", "Nothing to show: a title and one line, centered in the space.",
              ["title": "text", "line": "text?", "compact": "bool?"]),
        block("header", "A panel's title, with its count as an amber pill: \"Needs you  2\".",
              ["title": "text", "count": "number?"]),
        block("note", "One quiet line: what an empty list says, or a small hint or count under it.",
              ["text": "text", "style": "body|small", "numeric": "bool?"]),
        block("markdown", "A Markdown file as the chat draws a reply, laid out lazily; scrolls by itself.",
              ["text": "text"]),
        block("code-file", "A whole file of code with line numbers, laid out lazily; scrolls both ways.",
              ["text": "text", "language": "text?"]),
        block("code-row", "A code block in a list: its language badge, its first line and where it is.",
              ["language": "text", "line": "text", "place": "text", "strong": "bool?"]),
        block("key-hints", "Keys and what they do: \"↵ copy  ⌘O open  esc close\".",
              ["hints": "list<any>"]),
        // P4.6 (b): what Coral's own Running servers is drawn with. `onPress`, `action` and `payload` work as a
        // button's do.
        block("menu-row", "One row of a dropdown list, its children side by side, lit while selected. A press runs onPress or action.",
              ["selected": "bool?", "label": "text?", "onPress": "text?", "action": "action?", "payload": "any?"]),
        block("filter-chip", "A small chip that narrows a list: \"core-api only\", coral while on. A press runs onPress or action.",
              ["label": "text", "on": "bool?", "tip": "text?", "onPress": "text?", "action": "action?", "payload": "any?"]),
        block("small-button", "A small bordered button for a row: \"Stop\". A press runs onPress or action.",
              ["label": "text", "tip": "text?", "onPress": "text?", "action": "action?", "payload": "any?"]),
        block("project-title", "A project's color dot and name, quiet, over its rows: \"● core-api\".",
              ["name": "text", "placeColor": "text?"]),
        // P3.10 (Figma B3, approved 2026-11-18): what the drawing test's gallery mods kept drawing by hand.
        block("status-card", "One agent as a card: its status in words, its mark, name and place, and its line. A grid of them is a wall; needs you is an amber wash and edge.",
              ["agent": "claudeCode|codex|copilot|openCode|antigravity|pi|shell", "status": "needsYou|working|done|idle", "name": "text",
               "place": "text?", "line": "text"]),
        block("headline", "A kicker in capitals, a title (two lines at most) and a byline. lead: true makes the title large: one per screen. Put a divider between headlines.",
              ["title": "text", "kicker": "text?", "byline": "text?", "status": "needsYou|working|done|idle?", "lead": "bool?"]),
        block("ranked-row", "A row with its place: the rank numeral, the agent's mark, name and line, a status word and a value (a number or a short word; anything else is left out). Rank 1 gets a coral wash.",
              ["rank": "number", "name": "text", "agent": "claudeCode|codex|copilot|openCode|antigravity|pi|shell?", "line": "text?",
               "value": "any?", "status": "needsYou|working|done|idle?"]),
        // P4.6 (b): what Coral's own tab strip (tabs on top) is drawn with. Both draw in that strip only, from the
        // window's live tabs; anywhere else they draw nothing.
        block("strip-tabs", "Coral's tab strip only: a hairline, then the open project's tabs and groups, scrolling sideways. `extra: [{ id, text }]` adds a short quiet text after a tab's title.",
              ["extra": "list<any>?"]),
        block("strip-button", "Coral's tab strip only: the project switcher, Overview, \"N more\", put away or New agent. A press runs onPress or action.",
              ["kind": "project|home|more|away|new", "onPress": "text?", "action": "action?", "payload": "any?"]),
    ]

    public static let catalog = BlockCatalogIndex(all)

    /// The blocks a person presses (P4.6): each is drawn from its node with the inputs a button has, so the renderer
    /// reads them as it reads a primitive's props, and the guide knows them.
    public static let pressable: Set<String> = ["coral/menu-row", "coral/filter-chip", "coral/small-button", "coral/strip-button"]

    /// What the module of a Coral block exports: `coral/list-row` exports `ListRow`. Nil when `name` is not
    /// `coral/<name>` in plain lowercase words. The runner makes the module with it and the guide names it.
    public static func exportName(_ name: String) -> String? {
        guard name.hasPrefix("coral/"), name != "coral/primitives" else { return nil }
        let words = name.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard !words.isEmpty, words.count <= 4,
              words.allSatisfy({ !$0.isEmpty && $0.count <= 24 && $0.first!.isLetter && $0.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) } })
        else { return nil }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    /// Values any node may carry beside its block's inputs; the host reads them, the block never sees them.
    /// `pickable`: a row the panel lets you pick and open.
    public static let hostProps: Set<String> = ["pickable"]
}

extension BlockDescriptor {
    /// `problems(with:)` for a node in a panel: the host's own values on the node are not the block's to judge.
    public func problems(withPanelNode node: PartNode) -> [String] {
        var plain = node
        for prop in CoralBlocks.hostProps { plain.props[prop] = nil }
        return problems(with: plain)
    }
}

/// What Coral's tab strip shows after a tab's title from a file (`coral/strip-tabs`' `extra`, P4.6 c): a short quiet
/// text, a branch say, never something that reads as Coral's own state of the tab or as one of its asks. One rule for
/// the window that draws it and the check that reports it.
public enum StripExtra {
    /// Unicode scalars at most.
    public static let limit = 48

    /// Coral's own pieces drawn from files and the person's edited copies of them: the window gives each its words as
    /// data (`tabs`, `servers`) when it declares `reads: ["workspace"]`.
    public static let windowFed: Set<String> = ["coral-tab-strip", "coral-servers", "coral-tab-strip-edited", "coral-servers-edited"]
    /// Combining marks kept after each character.
    public static let marks = 2

    /// Words that are Coral's to say of a tab (its states, as the window titles them) or of an ask (`PartCheck`'s
    /// trust words): a text that says one is not shown. The window's own test holds the states to its titles.
    public static let words = ["needs you", "needs your", "waiting", "working", "done", "idle", "error", "failed", "stopped",
                               "approve", "approved", "permission", "answer"] + PartCheck.trustWords

    /// Why `text` is not shown after a tab's title; nil when it may be.
    public static func refusal(_ text: String) -> String? {
        if text.unicodeScalars.contains(where: pictographic) { return "it holds a symbol or emoji, which could pass for a tab's state" }
        let plain = PartCheck.words(.string(text))
        if let word = words.first(where: { PartCheck.says(plain, $0) }) { return "it says \"\(word)\", which is Coral's to say of a tab" }
        return nil
    }

    /// The text as the strip shows it, secrets taken out, on one line, combining marks held to `marks` a character and
    /// `limit` scalars at most; nil for one that is refused or empty.
    public static func shown(_ text: String) -> String? {
        let line = SecretScrub.scrub(text).components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, refusal(line) == nil else { return nil }
        var kept = String.UnicodeScalarView()
        var run = 0
        for scalar in line.unicodeScalars {
            let mark = [.nonspacingMark, .enclosingMark, .spacingMark].contains(scalar.properties.generalCategory)
            run = mark ? run + 1 : 0
            if mark, run > marks { continue }
            guard kept.count < limit else { break }
            kept.append(scalar)
        }
        return String(kept)
    }

    /// A symbol that could stand for a state: emoji, pictographs, and the "other symbol" category (✓, ●, ⚠).
    static func pictographic(_ scalar: Unicode.Scalar) -> Bool {
        let p = scalar.properties
        return p.isEmojiPresentation || p.generalCategory == .otherSymbol || (p.isEmoji && scalar.value > 0x7F)
    }
}
