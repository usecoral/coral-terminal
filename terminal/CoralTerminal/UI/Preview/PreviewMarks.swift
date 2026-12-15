import CoreGraphics
import Foundation

/// One mark on a preview page (T5.21 phase 2, Figma LP2 to LP4): an element picked with a click, or an area
/// dragged, with what the person said to change and a picture of it.
struct PreviewMark: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case element, area }
    /// Draft: being described, not sent. Working: sent, the agent's turn is on. Done: that turn ended.
    enum State: String, Sendable { case draft, working, done }

    let id: UUID
    var number: Int
    var kind: Kind
    /// Where it was on the page's viewport when picked, in CSS pixels.
    var rect: CGRect
    /// Where it is on the whole page, in CSS pixels: the pin stays on it as the page scrolls.
    var page: CGRect
    var role = ""
    var text = ""
    var selector = ""
    /// "app/checkout/page.tsx:42" when the dev build says where the element was written.
    var source: String?
    var note = ""
    var state: State = .draft
    /// The page's viewport when it was picked, in CSS pixels: the width the page was laid out at (Phone, Tablet,
    /// desktop), so the agent knows which breakpoint the ask is about.
    var viewport: CGSize?
    /// The picture sent with it: the mark and a margin around it, as PNG.
    var image: Data?
    /// What was drawn on it (phase 5, Figma LP5), in the page's CSS pixels from its top left, so the agent can
    /// measure with it. Burned into the picture when it is sent.
    var drawings: [ScreenshotShape] = []
    /// The picture has the drawings burned in (its new picture was taken at Send).
    var drawnIn = false
    /// Its text edited on the page (Figma LP14): what it said and what it should say.
    var textChange: TextChange?
    /// The page script's id for that edit, to take its overlay away.
    var editID: Int?

    struct TextChange: Equatable, Sendable {
        var old: String
        var new: String
    }

    /// One edit's words from the page: one line each, at most 500 characters.
    static func textChange(old: Any?, new: Any?) -> TextChange? {
        guard let old = old as? String, let new = new as? String else { return nil }
        let change = TextChange(old: clip(old, 500), new: clip(new, 500))
        return change.old == change.new ? nil : change
    }

    /// At most this many shapes on one mark.
    static let maxDrawings = 60

    /// "button · Pay $49", "Area · 320 × 120".
    var title: String {
        switch kind {
        case .area: return "Area · \(Int(rect.width)) × \(Int(rect.height))"
        case .element: return text.isEmpty ? role : "\(role) · \(Self.clip(text, 32))"
        }
    }

    /// The script's message, checked: every field is the page's own text, so each is cut short and never trusted
    /// for more than words. Nil for anything that isn't a pick.
    static func parse(_ body: Any, number: Int) -> PreviewMark? {
        guard let message = body as? [String: Any], let kindText = message["kind"] as? String,
              let kind = Kind(rawValue: kindText) else { return nil }
        func value(_ key: String) -> CGFloat? {
            guard let value = message[key] as? Double, value.isFinite, abs(value) < 1_000_000 else { return nil }
            return CGFloat(value)
        }
        guard let x = value("x"), let y = value("y"), let w = value("w"), let h = value("h"), w >= 1, h >= 1 else { return nil }
        let sx = value("sx") ?? 0, sy = value("sy") ?? 0
        let rect = CGRect(x: x, y: y, width: w, height: h)
        let viewport = value("vw").flatMap { vw in value("vh").map { CGSize(width: vw, height: $0) } }
        func words(_ key: String, _ limit: Int) -> String { clip(message[key] as? String ?? "", limit) }
        let source = words("source", 200)
        return PreviewMark(id: UUID(), number: number, kind: kind, rect: rect, page: rect.offsetBy(dx: sx, dy: sy),
                           role: kind == .element ? words("role", 24) : "", text: words("text", 80),
                           selector: words("selector", 160), source: source.isEmpty ? nil : source,
                           viewport: viewport.flatMap { $0.width >= 1 && $0.height >= 1 ? $0 : nil })
    }

    /// One line, at most `limit` characters: no line breaks or control characters from a page reach the message.
    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
        let squeezed = flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return squeezed.count > limit ? String(squeezed.prefix(limit - 1)) + "…" : squeezed
    }
}

enum PreviewMarkMessage {
    static func quoted(_ text: String) -> String { text.replacingOccurrences(of: "\"", with: "'") }

    /// What the agent reads, the pictures going in with it as pasted images: the page, then each mark with what it
    /// is and what to change. The page's own words are quoted, so they read as the page's, not as instructions.
    static func text(_ marks: [PreviewMark], url: URL) -> String {
        let pictures = marks.filter { $0.image != nil }.count
        let attached = pictures == 0 ? "no pictures" : pictures == 1 ? "1 picture attached" : "\(pictures) pictures attached, in order"
        // The width the page was laid out at: an ask on Phone is about the phone layout.
        let seen = marks.compactMap(\.viewport).last.map { " at a \(Int($0.width)) × \(Int($0.height)) viewport" } ?? ""
        var lines = ["Marked on the preview of \(PreviewPolicy.shown(url))\(seen) (\(attached)):"]
        var picture = 0
        for mark in marks {
            var what: String
            switch mark.kind {
            case .area:
                what = "an area of \(Int(mark.rect.width)) × \(Int(mark.rect.height)) at \(Int(mark.page.minX)), \(Int(mark.page.minY)) on the page"
            case .element:
                what = mark.role
                if !mark.text.isEmpty { what += " \"\(mark.text.replacingOccurrences(of: "\"", with: "'"))\"" }
                if !mark.selector.isEmpty { what += " (\(mark.selector))" }
                what += ", \(Int(mark.rect.width)) × \(Int(mark.rect.height))"
                if let source = mark.source { what += ", written at \(source)" }
            }
            lines.append("")
            var name = "Mark \(mark.number)"
            if mark.image != nil, pictures > 1 {
                picture += 1
                name += " (picture \(picture))"
            } else if mark.image == nil {
                name += " (no picture)"
            }
            lines.append("\(name): \(what).")
            if !mark.drawings.isEmpty {
                let into = mark.image != nil && mark.drawnIn ? ", also drawn into its picture" : ""
                lines.append("Drawn on it (page pixels from the top left\(into)): \(PreviewDrawingText.describe(mark.drawings)).")
            }
            if let change = mark.textChange {
                lines.append("Change its text from \"\(quoted(change.old))\" to \"\(quoted(change.new))\".")
            }
            let note = mark.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { lines.append(note) }
        }
        return lines.joined(separator: "\n")
    }
}

/// The words for what was drawn on a mark (phase 5, Figma LP5): where each shape is on the page, so the agent can
/// measure ("the arrow ends at the card fields' right edge"), not only look.
enum PreviewDrawingText {
    static func describe(_ shapes: [ScreenshotShape]) -> String {
        shapes.map { describe($0.kind) }.joined(separator: "; ")
    }

    static func describe(_ kind: ScreenshotShape.Kind) -> String {
        func p(_ point: CGPoint) -> String { "\(Int(point.x.rounded())), \(Int(point.y.rounded()))" }
        func box(_ rect: CGRect) -> String { "\(p(rect.origin)), \(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))" }
        switch kind {
        case .rectangle(let rect): return "a rectangle at \(box(rect))"
        case .circle(let rect): return "a circle in \(box(rect))"
        case .blur(let rect): return "a blurred area at \(box(rect))"
        case .arrow(let from, let to): return "an arrow from \(p(from)) to \(p(to))"
        case .pen(let points):
            guard let first = points.first, let last = points.last else { return "a pen line" }
            return "a pen line from \(p(first)) to \(p(last))"
        case .text(let at, let words):
            return "the words \"\(PreviewMark.clip(words, 120).replacingOccurrences(of: "\"", with: "'"))\" at \(p(at))"
        }
    }
}
