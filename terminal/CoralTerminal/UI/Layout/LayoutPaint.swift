import CoralKit
import CoralParts
import Foundation

/// What a node of a layout's tree paints behind whatever it holds (P4.2 step L6, `docs/36` §10.7), in herdr's own
/// words for it: `background` (a color, a gradient, a picture), `border`, `radius`, `shadow`.
///
///     { "id": "side", "type": "column", "size": { "px": 268 }, "padding": 0, "gap": 0,
///       "background": { "gradient": ["#192344", "#080e20"], "angle": 180 },
///       "border": { "width": 1, "color": "hairline" }, "radius": 14, "shadow": "sm", "children": [ … ] }
///
/// Paint is drawn by Coral, under every piece of the window and never over one: a file says colors and shapes, no
/// code. Where it would leave Coral's own words unread, Coral's own color goes back under them (`LayoutContrast`).
struct LayoutPaint: Equatable, Sendable {
    var background: Background?
    var border: Border?
    /// The corners, in points. A view's block that says none keeps the corners Coral's own cards have.
    var radius: Double?
    var shadow: Shadow?

    var isEmpty: Bool { background == nil && border == nil && radius == nil && shadow == nil }

    enum Background: Equatable, Sendable {
        case color(LayoutColor)
        /// Colors along a line. `angle` in degrees, as CSS has it: 180 runs from the top down, 90 from the leading
        /// edge across.
        case gradient([LayoutColor], angle: Double)
        case picture(LayoutPicture)
    }

    /// A line along the node's edge, inside it. It takes its width of the node's room, so nothing the node holds is
    /// under it.
    struct Border: Equatable, Sendable {
        var width: Double
        var color: LayoutColor
    }

    enum Shadow: String, CaseIterable, Sendable {
        case sm, md, lg
    }

    /// A gradient's colors: two at least.
    static let stops = 2...8
    /// The widest border, the most a `padding` or a `gap` keeps, and the roundest corner, in points. What they leave
    /// the window's pieces is the room rules' to judge (`LayoutRoom`): these only keep a number a number.
    static let borderLimit = 64.0
    static let roomLimit = 10_000.0
    /// How many pictures one layout names.
    static let pictureLimit = 4
    /// How many of a layout's nodes cast a shadow: each is a blurred layer the window's size at most.
    static let shadowLimit = 16
}

/// Room inside a node's edges, in points: `"padding": 8`, or `[vertical, horizontal]`.
struct LayoutPadding: Equatable, Sendable {
    var vertical: Double
    var horizontal: Double
}

/// A color a layout says: one of Coral's by name, which follows Light, Dark and Increase Contrast, or `#rrggbb` /
/// `#rrggbbaa`, which follows nothing.
enum LayoutColor: Equatable, Sendable {
    case named(String)
    case raw(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)

    /// The names: the window's own color behind its cards, and the colors a view names (`PartGuide.colorTokens`), so
    /// a layout and the views it places say one thing by one word. Not `production`: that mark is the trust layer's.
    static let names = ["chrome"] + PartGuide.colorTokens.filter { $0 != "production" }

    init?(_ text: String) {
        if Self.names.contains(text) {
            self = .named(text)
            return
        }
        // Every digit is looked at: an integer parser would take a sign.
        let digits = Array(text.utf8.dropFirst())
        guard text.utf8.first == UInt8(ascii: "#"), digits.count == 6 || digits.count == 8 else { return nil }
        var bytes: [UInt8] = []
        for pair in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Self.hex(digits[pair]), let low = Self.hex(digits[pair + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        self = .raw(red: bytes[0], green: bytes[1], blue: bytes[2], alpha: bytes.count == 4 ? bytes[3] : 255)
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    /// As a file says it.
    var text: String {
        switch self {
        case .named(let name): return name
        case .raw(let red, let green, let blue, let alpha):
            func pair(_ byte: UInt8) -> String { (byte < 16 ? "0" : "") + String(byte, radix: 16) }
            return "#" + pair(red) + pair(green) + pair(blue) + (alpha == 255 ? "" : pair(alpha))
        }
    }

    /// What a file brought over from herdr says for a color Coral calls something else.
    static func hint(for word: String) -> String? {
        switch word {
        case "background", "surface", "raised", "popover": "Coral's cards are \"surface\""
        case "border", "input": "Coral's line is \"hairline\""
        case "foreground": "Coral's words are \"text\""
        case "muted": "Coral's quieter words are \"textMuted\""
        case "dim": "Coral's faint words are \"textFaint\""
        default: nil
        }
    }
}

/// A picture a layout paints with (`{ "image": "backgrounds/sky.jpg", "fit": "cover" }`). It names a file in one of
/// two places and nowhere else: `backgrounds/` beside `layouts/`, or the `assets/` of one of the person's views, where
/// a view's pictures already are. Never a path: each part is one plain name.
struct LayoutPicture: Hashable, Sendable {
    enum Source: Hashable, Sendable {
        /// `backgrounds/<file>`.
        case backgrounds(String)
        /// `mods/<mod>/assets/<file>` (or `parts/…`, from before M1).
        case view(part: String, file: String)
    }

    enum Fit: String, CaseIterable, Sendable {
        /// Fills the node, cut where it is wider or taller.
        case cover
        /// Shows whole, with room left beside it.
        case contain
    }

    var source: Source
    var fit = Fit.cover

    /// A picture file's name: letters, digits, dots, dashes and underscores, 64 at most, not starting with a dot.
    /// So it is one part of a path, whatever a file says.
    static func isFileName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard (1...64).contains(bytes.count), bytes[0] != UInt8(ascii: ".") else { return false }
        return bytes.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || [UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_")].contains(byte)
        }
    }

    init?(path: String, fit: Fit = .cover) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, parts[0] == PartFiles.backgroundsName, Self.isFileName(parts[1]) {
            source = .backgrounds(parts[1])
        } else if parts.count == 4, [PartFiles.modsName, PartFiles.oldModsName].contains(parts[0]), PartFiles.isID(parts[1]), parts[2] == "assets", Self.isFileName(parts[3]) {
            source = .view(part: parts[1], file: parts[3])
        } else {
            return nil
        }
        self.fit = fit
    }

    /// As a file says it (a mod's picture as `mods/…`, though `parts/…` from before M1 reads the same).
    var path: String {
        switch source {
        case .backgrounds(let file): "\(PartFiles.backgroundsName)/\(file)"
        case .view(let part, let file): "\(PartFiles.modsName)/\(part)/assets/\(file)"
        }
    }
}

// MARK: Reading a file

/// Why a paint key is not what it says, in words for the layout's `.error`.
struct LayoutPaintProblem: Error, Equatable {
    var words: String
}

extension LayoutPaint {
    /// The keys a node says paint and room by.
    static let keys = ["background", "border", "radius", "shadow"]

    private static func quoted(_ text: String) -> String { "\"\(PartFinding.plain(text, limit: 60))\"" }

    static func color(_ value: JSONValue?, of key: String) throws(LayoutPaintProblem) -> LayoutColor {
        guard let text = value?.string else {
            throw LayoutPaintProblem(words: "\(key) is a color: a name, as \"chrome\", or \"#rrggbb\"")
        }
        if let color = LayoutColor(text) { return color }
        if let hint = LayoutColor.hint(for: text) { throw LayoutPaintProblem(words: "\(quoted(text)) is not a color here: \(hint)") }
        throw LayoutPaintProblem(words: "\(quoted(text)) is not a color: \(LayoutColor.names.joined(separator: ", ")), or \"#rrggbb\"")
    }

    /// A number of points from 0 to `limit`.
    static func points(_ value: JSONValue?, of key: String, limit: Double = LayoutPaint.roomLimit) throws(LayoutPaintProblem) -> Double {
        guard case .number(let points)? = value, points.isFinite, points >= 0, points <= limit else {
            throw LayoutPaintProblem(words: "\(key) is a number of points, 0 to \(Int(limit))")
        }
        return points
    }

    /// Every key of `object` is one of `known`.
    private static func hold(_ object: [String: JSONValue], to known: [String], of what: String) throws(LayoutPaintProblem) {
        if let unknown = object.keys.sorted().first(where: { !known.contains($0) }) {
            throw LayoutPaintProblem(words: "\(quoted(unknown)) is not something \(what) says: \(known.joined(separator: ", "))")
        }
    }

    static func background(_ value: JSONValue) throws(LayoutPaintProblem) -> Background {
        let shapes = "background is a color, { \"gradient\": [\"#2a6cbd\", \"#0b2a57\"], \"angle\": 165 } or { \"image\": \"backgrounds/sky.jpg\", \"fit\": \"cover\" }"
        if case .string = value { return .color(try color(value, of: "background")) }
        guard case .object(let object) = value else { throw LayoutPaintProblem(words: shapes) }
        if let gradient = object["gradient"] {
            try hold(object, to: ["gradient", "angle"], of: "a gradient")
            guard case .array(let values) = gradient, LayoutPaint.stops.contains(values.count) else {
                throw LayoutPaintProblem(words: "gradient is \(LayoutPaint.stops.lowerBound) to \(LayoutPaint.stops.upperBound) colors")
            }
            var colors: [LayoutColor] = []
            for stop in values { colors.append(try color(stop, of: "a gradient's color")) }
            var angle = 180.0
            if let said = object["angle"] {
                guard case .number(let degrees) = said, degrees.isFinite, abs(degrees) <= 36_000 else {
                    throw LayoutPaintProblem(words: "angle is a number of degrees: 180 runs from the top down")
                }
                angle = degrees
            }
            return .gradient(colors, angle: angle)
        }
        if let image = object["image"] {
            try hold(object, to: ["image", "fit"], of: "a picture")
            var fit = LayoutPicture.Fit.cover
            if let said = object["fit"] {
                guard let name = said.string, let known = LayoutPicture.Fit(rawValue: name) else {
                    throw LayoutPaintProblem(words: "fit is \"cover\" or \"contain\"")
                }
                fit = known
            }
            guard let path = image.string, let picture = LayoutPicture(path: path, fit: fit) else {
                // herdr keeps a mod's pictures beside its code: said, so a file brought over is put right in one read.
                let herdr = image.string?.hasPrefix("mods/") == true ? " (a mod's pictures are in its \"assets/\")" : ""
                throw LayoutPaintProblem(words: "image is a picture in backgrounds/ or in a mod's assets, as \"backgrounds/sky.jpg\" or \"mods/<mod>/assets/wall.png\"\(herdr)")
            }
            return .picture(picture)
        }
        throw LayoutPaintProblem(words: shapes)
    }

    /// `key`: the word the line is said by: a node's `border`, or a pane's `border` and `focus` (L8).
    static func border(_ value: JSONValue, of key: String = "border") throws(LayoutPaintProblem) -> Border {
        let line = key == "border" ? "a border" : key == "divider" ? "a divider" : "a \(key) line"
        // Left out, a border and a divider (L4) are Coral's hairline and the open side's line its accent, as the
        // words below say.
        let own = key == "border" || key == "divider" ? "hairline" : "accent"
        guard case .object(let object) = value else {
            throw LayoutPaintProblem(words: "\(key) is { \"width\": 1, \"color\": \"\(own)\" }")
        }
        try hold(object, to: ["width", "color"], of: line)
        var border = Border(width: 1, color: .named(own))
        if let width = object["width"] { border.width = try points(width, of: "\(line)'s width", limit: borderLimit) }
        if let color = object["color"] { border.color = try self.color(color, of: "\(line)'s color") }
        return border
    }

    static func shadow(_ value: JSONValue) throws(LayoutPaintProblem) -> Shadow {
        guard let name = value.string, let shadow = Shadow(rawValue: name) else {
            throw LayoutPaintProblem(words: "shadow is \"sm\", \"md\" or \"lg\"")
        }
        return shadow
    }
}

extension LayoutPadding {
    init(_ value: JSONValue) throws(LayoutPaintProblem) {
        switch value {
        case .number:
            let all = try LayoutPaint.points(value, of: "padding")
            self.init(vertical: all, horizontal: all)
        case .array(let pair) where pair.count == 2:
            self.init(vertical: try LayoutPaint.points(pair[0], of: "padding"), horizontal: try LayoutPaint.points(pair[1], of: "padding"))
        default:
            throw LayoutPaintProblem(words: "padding is a number of points, or [vertical, horizontal]")
        }
    }

    var json: JSONValue {
        vertical == horizontal ? .number(vertical) : .array([.number(vertical), .number(horizontal)])
    }
}

// MARK: As a file

extension LayoutPaint.Background {
    var json: JSONValue {
        switch self {
        case .color(let color): .string(color.text)
        case .gradient(let colors, let angle): .object(["gradient": .array(colors.map { .string($0.text) }), "angle": .number(angle)])
        case .picture(let picture): .object(["image": .string(picture.path), "fit": .string(picture.fit.rawValue)])
        }
    }

    /// The picture it names, when it is one.
    var picture: LayoutPicture? {
        if case .picture(let picture) = self { picture } else { nil }
    }
}

extension LayoutPaint.Border {
    var json: JSONValue { .object(["width": .number(width), "color": .string(color.text)]) }
}
