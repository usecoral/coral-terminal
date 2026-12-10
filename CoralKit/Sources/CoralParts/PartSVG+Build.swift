import Foundation

extension PartSVG {
    /// What an element is to Coral: drawn, read for what others use, passed by, or refused with its reason.
    enum Kind {
        case svg, g, path, rect, circle, ellipse, line, polyline, polygon, defs, linear, radial, stop, clipPath, ignored

        static func of(_ raw: String) throws(Refusal) -> Kind {
            var name = raw
            if name.hasPrefix("svg:") { name.removeFirst(4) }
            // Another tool's own elements (an editor's notes, RDF): passed by, never drawn.
            if name.contains(":") { return .ignored }
            switch name {
            case "svg": return .svg
            case "g": return .g
            case "path": return .path
            case "rect": return .rect
            case "circle": return .circle
            case "ellipse": return .ellipse
            case "line": return .line
            case "polyline": return .polyline
            case "polygon": return .polygon
            case "defs": return .defs
            case "linearGradient": return .linear
            case "radialGradient": return .radial
            case "stop": return .stop
            case "clipPath": return .clipPath
            case "title", "desc", "metadata": return .ignored
            case "script", "handler", "listener":
                throw Refusal("it has a <\(name)>, and a picture runs nothing")
            case "foreignObject", "iframe", "embed", "object", "audio", "video", "canvas":
                throw Refusal("it embeds something (<\(name)>), and a picture holds only shapes")
            case "image", "feImage":
                throw Refusal("it loads another picture (<\(name)>); put that picture in assets/ and show it from the tree")
            case "a":
                throw Refusal("it has a link (<a>), and a picture opens nothing")
            case "style":
                throw Refusal("it has a <style> sheet; put fill and stroke on each shape instead")
            case "animate", "animateMotion", "animateTransform", "animateColor", "set", "discard", "mpath":
                throw Refusal("it moves (<\(name)>); a picture holds still, so move it from the tree with transition")
            case "text", "tspan", "textPath", "tref", "altGlyph", "font", "font-face":
                throw Refusal("it has words (<\(name)>); put words in the tree, where they follow the theme and VoiceOver reads them")
            case "filter":
                throw Refusal("it has a filter, which Coral doesn't draw yet")
            default:
                if name.hasPrefix("fe") { throw Refusal("it has a filter (<\(name)>), which Coral doesn't draw yet") }
                throw Refusal("it has <\(name)>, which Coral doesn't draw yet")
            }
        }
    }

    /// What a shape takes from the elements around it.
    struct Style {
        var fill: PaintSpec = .color(RGBA(0, 0, 0))
        var fillOpacity = 1.0
        var evenOdd = false
        var stroke: PaintSpec = .none
        var strokeOpacity = 1.0
        var strokeWidth = 1.0
        var cap = Cap.butt
        var join = Join.miter
        var miterLimit = 4.0
        var dashes: [Double] = []
        var dashPhase = 0.0
        /// `color`, for `currentColor`; nil is the theme's ink.
        var color: RGBA?
        var visible = true
    }

    /// Attributes whose value would point outside the file, run something or draw what isn't drawn yet.
    static func checkAttributes(_ element: Element) throws(Refusal) {
        for (key, value) in element.attributes {
            let lower = key.lowercased()
            let local = lower.split(separator: ":").last.map(String.init) ?? lower
            if local.hasPrefix("on") { throw Refusal("it has a script (\(key)), and a picture runs nothing") }
            if local == "href" {
                guard value.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#") else {
                    throw Refusal("it points outside its file (\(key)=\"\(value.prefix(40))\")")
                }
            }
            try checkURLs(value)
            if lower == "style" {
                for (property, propertyValue) in declarations(value) { try checkProperty(property, propertyValue) }
            } else {
                try checkProperty(lower, value)
            }
        }
    }

    static func checkProperty(_ name: String, _ value: String) throws(Refusal) {
        let off = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "none"
        switch name {
        case "filter" where !off: throw Refusal("it uses a filter, which Coral doesn't draw yet")
        case "mask" where !off: throw Refusal("it uses a mask, which Coral doesn't draw yet")
        case "marker", "marker-start", "marker-mid", "marker-end":
            if !off { throw Refusal("it uses markers, which Coral doesn't draw yet") }
        default: break
        }
    }

    /// Every `url(` names something in the file. One pass over the bytes, however many there are.
    static func checkURLs(_ value: String) throws(Refusal) {
        let b = Array(value.utf8)
        var i = 0
        while i + 4 <= b.count {
            guard b[i] | 0x20 == UInt8(ascii: "u"), b[i + 1] | 0x20 == UInt8(ascii: "r"), b[i + 2] | 0x20 == UInt8(ascii: "l"),
                  b[i + 3] == UInt8(ascii: "(") else { i += 1; continue }
            var at = i + 4
            while at < b.count, XML.isSpace(b[at]) || b[at] == UInt8(ascii: "\"") || b[at] == UInt8(ascii: "'") { at += 1 }
            guard at < b.count, b[at] == UInt8(ascii: "#") else {
                throw Refusal("it points outside its file (\(String(decoding: b[i..<min(b.count, i + 40)], as: UTF8.self)))")
            }
            i = at
        }
    }

    /// `style="fill: red; stroke: none"` as pairs, names lowercased.
    static func declarations(_ style: String) -> [(String, String)] {
        style.split(separator: ";").compactMap { part in
            guard let colon = part.firstIndex(of: ":") else { return nil }
            let name = part[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = part[part.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : (name, value)
        }
    }

    struct Builder {
        let root: Element
        var viewBox = Box(x: 0, y: 0, width: 300, height: 150)
        var gradientElements: [String: Element] = [:]
        var clipElements: [String: Element] = [:]
        var gradients: [Gradient] = []
        var gradientIndex: [String: Paint?] = [:]
        var clips: [[ClipShape]] = []
        var clipIndex: [String: Int?] = [:]
        var clipCommands: [Int] = []
        /// Path commands so far, a clip's counted again each time it is used: each use draws it again.
        var commands = 0
        /// Groups drawn through one opacity, each a layer the size of what it is drawn into.
        var layers = 0
        /// How many of them the group being read sits inside.
        var layerDepth = 0
        /// Dashes along every dashed shape so far.
        var dashes = 0.0
        var followsTheme = false

        mutating func layer() throws(Refusal) {
            layers += 1
            guard layers <= Limits.layers else { throw Refusal("it has more than \(Limits.layers) see-through groups or shapes") }
            guard layerDepth < Limits.layerDepth else { throw Refusal("its see-through groups sit more than \(Limits.layerDepth) deep inside one another") }
        }

        mutating func charge(_ count: Int) throws(Refusal) {
            commands += count
            guard commands <= Limits.commands else { throw Refusal("it has more than \(Limits.commands) path commands (a clip counts each time it is used)") }
        }

        init(root: Element) throws(Refusal) {
            guard (try? Kind.of(root.name)) == .svg else { throw Refusal("it isn't an SVG (its root is <\(root.name.prefix(40))>)") }
            self.root = root
            try survey(root, nested: false)
        }

        /// Every element checked against what Coral reads, before anything is built, and the gradients and clips
        /// found by their `id`.
        mutating func survey(_ element: Element, nested: Bool) throws(Refusal) {
            let kind = try Kind.of(element.name)
            if kind == .ignored { return }
            if kind == .svg, nested { throw Refusal("it has an <svg> inside an <svg>, which Coral doesn't draw yet") }
            try PartSVG.checkAttributes(element)
            if let id = element["id"] {
                switch kind {
                case .linear, .radial: gradientElements[id] = gradientElements[id] ?? element
                case .clipPath: clipElements[id] = clipElements[id] ?? element
                default: break
                }
            }
            for child in element.children { try survey(child, nested: true) }
        }

        mutating func build() throws(Refusal) -> PartSVG {
            let width = try PartSVG.length(root["width"], reference: 0), height = try PartSVG.length(root["height"], reference: 0)
            let box = try PartSVG.numbers(root["viewBox"])
            if box.count == 4 {
                guard box[2] > 0, box[3] > 0 else { throw Refusal("its viewBox has no area") }
                viewBox = Box(x: box[0], y: box[1], width: box[2], height: box[3])
            } else {
                // A percentage of nothing is no size: a browser's own 300 by 150 then.
                let percentWidth = root["width"]?.contains("%") == true, percentHeight = root["height"]?.contains("%") == true
                viewBox = Box(x: 0, y: 0, width: percentWidth ? 300 : width ?? 300, height: percentHeight ? 150 : height ?? 150)
            }
            // A percentage is no size of its own: the viewBox's is.
            let percent = { (text: String?) in text?.contains("%") == true }
            var w = percent(root["width"]) ? nil : width, h = percent(root["height"]) ? nil : height
            switch (w, h) {
            case (nil, nil): w = viewBox.width; h = viewBox.height
            case (let given?, nil): h = given * viewBox.height / viewBox.width
            case (nil, let given?): w = given * viewBox.width / viewBox.height
            default: break
            }
            guard let w, let h, w > 0, h > 0 else { throw Refusal("it has no size (its width or height is 0)") }
            guard w <= Limits.side, h <= Limits.side else { throw Refusal("it is larger than \(Int(Limits.side)) points") }
            var picture = PartSVG(width: w, height: h, viewBox: viewBox, items: [], gradients: [], clips: [], followsTheme: false)
            let ratio = (root["preserveAspectRatio"] ?? "").split(separator: " ").map(String.init)
            if let align = ratio.first {
                if align == "none" {
                    picture.stretch = true
                } else if align.count == 8, align.hasPrefix("x") {
                    let x = align.dropFirst().prefix(3), y = align.dropFirst(5).prefix(3)
                    picture.alignX = x == "Min" ? 0 : x == "Max" ? 1 : 0.5
                    picture.alignY = y == "Min" ? 0 : y == "Max" ? 1 : 0.5
                }
                picture.slice = ratio.count > 1 && ratio[1] == "slice"
            }
            picture.items = try items(of: root, kind: .svg, parent: Style(), ctm: .identity)
            picture.gradients = gradients
            picture.clips = clips
            picture.followsTheme = followsTheme
            return picture
        }

        /// What an element draws, in the `viewBox`'s numbers.
        mutating func items(of element: Element, kind: Kind, parent: Style, ctm: Affine) throws(Refusal) -> [Item] {
            switch kind {
            // Read where they are used, or never drawn: their style is no shape's.
            case .defs, .linear, .radial, .stop, .clipPath, .ignored: return []
            default: break
            }
            let props = PartSVG.properties(element)
            if props["display"]?.lowercased() == "none" { return [] }
            let style = try PartSVG.style(props, parent: parent, viewBox: viewBox)
            let local = kind == .svg ? Affine.identity : try PartSVG.transform(element["transform"])
            let here = local.concatenating(ctm)
            try PartSVG.bounded(here)
            let opacity = try PartSVG.opacity(props["opacity"]) ?? 1
            let clip = try clipRef(props["clip-path"], ctm: here)
            switch kind {
            case .svg, .g:
                // Its layer counts before its children are read, so they know how deep they sit.
                if opacity < 1 { try layer() }
                if opacity < 1 { layerDepth += 1 }
                defer { if opacity < 1 { layerDepth -= 1 } }
                var children: [Item] = []
                for child in element.children {
                    let childKind = try Kind.of(child.name)
                    children += try items(of: child, kind: childKind, parent: style, ctm: here)
                }
                if opacity < 1 || clip != nil { return [.group(Group(opacity: opacity, clip: clip, items: children))] }
                return children
            case .path, .rect, .circle, .ellipse, .line, .polyline, .polygon:
                let segments = try geometry(element, kind: kind)
                guard !segments.isEmpty, style.visible else { return [] }
                let fill = try kind == .line ? nil : paint(style.fill, style)
                let stroke = try style.strokeWidth > 0 ? paint(style.stroke, style) : nil
                var shape = Shape(segments: segments, transform: here, fill: fill,
                                  fillOpacity: style.fillOpacity, evenOdd: style.evenOdd, stroke: stroke,
                                  strokeOpacity: style.strokeOpacity, strokeWidth: style.strokeWidth, cap: style.cap,
                                  join: style.join, miterLimit: style.miterLimit, dashes: style.dashes, dashPhase: style.dashPhase,
                                  opacity: 1)
                // The dashes of the whole file are held to one count: past it, a dashed shape is drawn as a line.
                if !shape.dashes.isEmpty {
                    let count = PartSVG.roughLength(segments) / shape.dashes.reduce(0, +)
                    if dashes + count > Limits.dashCount { shape.dashes = [] } else { dashes += count }
                }
                if shape.fill == nil && shape.stroke == nil { return [] }
                // Fill and stroke seen through one opacity overlap as one: that takes a group.
                if opacity < 1, shape.fill != nil, shape.stroke != nil || clip != nil {
                    try layer()
                    return [.group(Group(opacity: opacity, clip: clip, items: [.shape(shape)]))]
                }
                shape.opacity = opacity
                if let clip { return [.group(Group(opacity: 1, clip: clip, items: [.shape(shape)]))] }
                return [.shape(shape)]
            default:
                return []
            }
        }

        /// A shape element's outline in its own numbers.
        mutating func geometry(_ element: Element, kind: Kind) throws(Refusal) -> [Segment] {
            let w = viewBox.width, h = viewBox.height, diagonal = (w * w + h * h).squareRoot() / 2.squareRoot()
            func x(_ name: String) throws(Refusal) -> Double { try PartSVG.length(element[name], reference: w) ?? 0 }
            func y(_ name: String) throws(Refusal) -> Double { try PartSVG.length(element[name], reference: h) ?? 0 }
            var out: [Segment]
            switch kind {
            case .path:
                return try PartSVG.path(element["d"] ?? "", commands: &commands)
            case .rect:
                let rx0 = try PartSVG.length(element["rx"], reference: w), ry0 = try PartSVG.length(element["ry"], reference: h)
                let left = try x("x"), top = try y("y"), width = try x("width"), height = try y("height")
                guard width > 0, height > 0 else { return [] }
                let rx = min(max(rx0 ?? ry0 ?? 0, 0), width / 2), ry = min(max(ry0 ?? rx0 ?? 0, 0), height / 2)
                if rx == 0 || ry == 0 {
                    out = [.move(left, top), .line(left + width, top), .line(left + width, top + height), .line(left, top + height), .close]
                } else {
                    let k = 0.5522847498, right = left + width, bottom = top + height
                    out = [.move(left + rx, top), .line(right - rx, top),
                           .cubic(right - rx + k * rx, top, right, top + ry - k * ry, right, top + ry), .line(right, bottom - ry),
                           .cubic(right, bottom - ry + k * ry, right - rx + k * rx, bottom, right - rx, bottom), .line(left + rx, bottom),
                           .cubic(left + rx - k * rx, bottom, left, bottom - ry + k * ry, left, bottom - ry), .line(left, top + ry),
                           .cubic(left, top + ry - k * ry, left + rx - k * rx, top, left + rx, top), .close]
                }
            case .circle, .ellipse:
                let cx = try x("cx"), cy = try y("cy")
                let rx: Double, ry: Double
                if kind == .circle {
                    rx = try PartSVG.length(element["r"], reference: diagonal) ?? 0
                    ry = rx
                } else {
                    rx = try x("rx")
                    ry = try y("ry")
                }
                guard rx > 0, ry > 0 else { return [] }
                let k = 0.5522847498
                out = [.move(cx + rx, cy),
                       .cubic(cx + rx, cy + k * ry, cx + k * rx, cy + ry, cx, cy + ry),
                       .cubic(cx - k * rx, cy + ry, cx - rx, cy + k * ry, cx - rx, cy),
                       .cubic(cx - rx, cy - k * ry, cx - k * rx, cy - ry, cx, cy - ry),
                       .cubic(cx + k * rx, cy - ry, cx + rx, cy - k * ry, cx + rx, cy), .close]
            case .line:
                out = [.move(try x("x1"), try y("y1")), .line(try x("x2"), try y("y2"))]
            case .polyline, .polygon:
                let numbers = try PartSVG.numbers(element["points"])
                guard numbers.count >= 4 else { return [] }
                out = [.move(numbers[0], numbers[1])]
                for k in stride(from: 2, to: numbers.count - 1, by: 2) { out.append(.line(numbers[k], numbers[k + 1])) }
                if kind == .polygon { out.append(.close) }
            default:
                return []
            }
            try charge(out.count)
            return out
        }

        mutating func paint(_ spec: PaintSpec, _ style: Style) throws(Refusal) -> Paint? {
            switch spec {
            case .none: return nil
            case .color(let color): return .color(color)
            case .current:
                if let color = style.color { return .color(color) }
                followsTheme = true
                return .current
            case let .reference(id, fallback):
                if let found = try gradient(id) { return found }
                guard let fallback else { return nil }
                return try paint(fallback, style)
            }
        }

        /// A gradient by its id, with what it takes from those it names through `href`. A solid color when it has one
        /// stop, nothing when it has none.
        mutating func gradient(_ id: String) throws(Refusal) -> Paint? {
            if let known = gradientIndex[id] { return known }
            guard let first = gradientElements[id] else { return nil }
            var chain = [first]
            var seen: Set<String> = [id]
            while chain.count < Limits.references, let href = chain.last?["href"] ?? chain.last?["xlink:href"] {
                let next = String(href.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst())
                guard !seen.contains(next), let element = gradientElements[next] else { break }
                seen.insert(next)
                chain.append(element)
            }
            func value(_ name: String) -> String? { chain.lazy.compactMap { $0[name] }.first }
            let objectBox = value("gradientUnits") != "userSpaceOnUse"
            let w = objectBox ? 1 : viewBox.width, h = objectBox ? 1 : viewBox.height
            let diagonal = objectBox ? 1 : (viewBox.width * viewBox.width + viewBox.height * viewBox.height).squareRoot() / 2.squareRoot()
            func length(_ name: String, _ reference: Double, _ otherwise: Double) throws(Refusal) -> Double {
                guard let text = value(name) else { return otherwise }
                if objectBox, !text.contains("%") { return try PartSVG.fraction(text) ?? otherwise }
                return try PartSVG.length(text, reference: reference) ?? otherwise
            }
            let kind: Gradient.Kind
            if (try? Kind.of(first.name)) == .linear {
                kind = .linear(x1: try length("x1", w, 0), y1: try length("y1", h, 0), x2: try length("x2", w, w), y2: try length("y2", h, 0))
            } else {
                let cx = try length("cx", w, w / 2), cy = try length("cy", h, h / 2)
                kind = .radial(cx: cx, cy: cy, r: try length("r", diagonal, diagonal / 2), fx: try length("fx", w, cx), fy: try length("fy", h, cy))
            }
            let stopElements = chain.first { element in element.children.contains { (try? Kind.of($0.name)) == .stop } }?
                .children.filter { (try? Kind.of($0.name)) == .stop } ?? []
            guard stopElements.count <= Limits.stops else { throw Refusal("a gradient has more than \(Limits.stops) stops") }
            var stops: [Stop] = []
            for element in stopElements {
                let props = PartSVG.properties(element)
                let offset = min(max(try PartSVG.fraction(element["offset"]) ?? 0, stops.last?.offset ?? 0), 1)
                let alpha = try PartSVG.opacity(props["stop-opacity"]) ?? 1
                var stop = Stop(offset: offset, color: RGBA(0, 0, 0, alpha), current: false)
                // Left out, empty or inherited (a stop inherits from no shape): black, as a browser draws it.
                let given = props["stop-color"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                switch try PartSVG.paint(given.isEmpty || given.lowercased() == "inherit" ? "black" : given) {
                case .color(let color): stop.color = RGBA(color.r, color.g, color.b, color.a * alpha)
                case .current:
                    if let text = props["color"], text.lowercased() != "currentcolor" {
                        let color = try PartSVG.color(text)
                        stop.color = RGBA(color.r, color.g, color.b, color.a * alpha)
                    } else {
                        stop.current = true
                        followsTheme = true
                    }
                default: break
                }
                stops.append(stop)
            }
            let paint: Paint?
            switch stops.count {
            case 0: paint = nil
            case 1: paint = stops[0].current ? .current : .color(stops[0].color)
            default:
                let transform = try PartSVG.transform(value("gradientTransform"))
                try PartSVG.bounded(transform)
                gradients.append(Gradient(kind: kind, objectBox: objectBox, transform: transform, stops: stops))
                paint = .gradient(gradients.count - 1)
            }
            gradientIndex[id] = .some(paint)
            return paint
        }

        /// `clip-path="url(#id)"` as the clip's shapes, read once, and the map from the element's numbers.
        mutating func clipRef(_ text: String?, ctm: Affine) throws(Refusal) -> ClipRef? {
            guard let text, case let .reference(id, _) = try PartSVG.paint(text) else { return nil }
            if let known = clipIndex[id] {
                guard let index = known else { return nil }
                try charge(clipCommands[index])
                return ClipRef(index: index, transform: ctm)
            }
            guard let element = clipElements[id] else { return nil }
            guard element["clipPathUnits"] != "objectBoundingBox" else {
                throw Refusal("its clipPath uses objectBoundingBox, which Coral doesn't draw yet")
            }
            let own = try PartSVG.transform(element["transform"])
            try PartSVG.bounded(own)
            var shapes: [ClipShape] = []
            for child in element.children {
                let kind = try Kind.of(child.name)
                let props = PartSVG.properties(child)
                guard props["display"]?.lowercased() != "none" else { continue }
                let segments = try geometry(child, kind: kind)
                guard !segments.isEmpty else { continue }
                let transform = try PartSVG.transform(child["transform"]).concatenating(own)
                try PartSVG.bounded(transform)
                shapes.append(ClipShape(segments: segments, transform: transform,
                                        evenOdd: (props["clip-rule"] ?? "").lowercased() == "evenodd"))
            }
            clips.append(shapes)
            // Counted once by `geometry` as it was read: that is its first use.
            clipCommands.append(shapes.reduce(0) { $0 + $1.segments.count })
            clipIndex[id] = .some(clips.count - 1)
            return ClipRef(index: clips.count - 1, transform: ctm)
        }
    }

    /// Transforms stacked 32 deep, 16 steps each, multiply past any number a picture means: a map whose numbers grow
    /// past 10^12, or past what a Double holds, is refused before anything is drawn with it.
    static func bounded(_ t: Affine) throws(Refusal) {
        for value in [t.a, t.b, t.c, t.d, t.tx, t.ty] where !value.isFinite || abs(value) > 1e12 {
            throw Refusal("its transforms grow larger than can be drawn")
        }
    }

    /// An element's presentation attributes, with its `style` over them.
    static func properties(_ element: Element) -> [String: String] {
        var props = element.attributes
        if let style = element["style"] {
            for (name, value) in declarations(style) { props[name] = value.replacingOccurrences(of: "!important", with: "") }
        }
        return props
    }

    /// The style an element gives what it draws: its own properties over what it inherits. A value of the wrong kind is
    /// left out, as a browser does, except a color Coral can't read, which is refused so it can be fixed.
    static func style(_ props: [String: String], parent: Style, viewBox: Box) throws(Refusal) -> Style {
        var style = parent
        func given(_ name: String) -> String? {
            guard let value = props[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, value != "inherit" else { return nil }
            return value
        }
        let diagonal = (viewBox.width * viewBox.width + viewBox.height * viewBox.height).squareRoot() / 2.squareRoot()
        if let value = given("color") {
            if value.lowercased() != "currentcolor" { style.color = try color(value) }
        }
        if let value = given("fill") { style.fill = try paint(value) }
        if let value = given("stroke") { style.stroke = try paint(value) }
        if let value = try opacity(given("fill-opacity")) { style.fillOpacity = value }
        if let value = try opacity(given("stroke-opacity")) { style.strokeOpacity = value }
        if let value = given("fill-rule") { style.evenOdd = value.lowercased() == "evenodd" }
        if let value = try length(given("stroke-width"), reference: diagonal), value >= 0 { style.strokeWidth = value }
        switch given("stroke-linecap")?.lowercased() {
        case "round": style.cap = .round
        case "square": style.cap = .square
        case "butt": style.cap = .butt
        default: break
        }
        switch given("stroke-linejoin")?.lowercased() {
        case "round": style.join = .round
        case "bevel": style.join = .bevel
        case "miter", "miter-clip", "arcs": style.join = .miter
        default: break
        }
        if let value = try fraction(given("stroke-miterlimit")), value >= 1 { style.miterLimit = value }
        if let value = given("stroke-dasharray") {
            if value.lowercased() == "none" {
                style.dashes = []
            } else {
                let dashes = try numbers(value)
                if dashes.count <= Limits.dashes, dashes.allSatisfy({ $0 >= 0 }), dashes.reduce(0, +) > 0 {
                    style.dashes = dashes.count % 2 == 1 ? dashes + dashes : dashes
                } else {
                    style.dashes = []
                }
            }
        }
        if let value = try length(given("stroke-dashoffset"), reference: diagonal) { style.dashPhase = value }
        if let value = given("visibility")?.lowercased() { style.visible = value == "visible" }
        return style
    }
}
