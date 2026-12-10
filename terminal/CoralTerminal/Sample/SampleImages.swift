import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Pasted images without an agent (T5.7): three made-up phone screenshots, drawn here, saved into a tab's
/// store as images 1 to 3. `-SampleImages 1` puts them on the open tab at launch and the Sample menu's "Sample
/// images" on whichever tab is open, so the hover card, the inspector's Images and Chat's thumbnails can be
/// checked. While any tab holds them, "[Image #N]" finds them in every tab, whatever runs there.
enum SampleImages {
    /// Which tabs hold the sample images now. In memory: a new launch starts with none unless asked again.
    @MainActor @Observable
    final class State {
        static let shared = State()

        var tabs: Set<String> = []
        var on: Bool { !tabs.isEmpty }
    }

    /// A phone screenshot at half size (1170 × 2532 is the phone's own): light to keep, still a tall picture.
    static let size = CGSize(width: 585, height: 1266)

    enum Shot: Int, CaseIterable, Sendable {
        /// A light list of messages.
        case inbox = 1
        /// A dark conversation.
        case chat
        /// A light page with a chart.
        case chart
    }

    /// Saves the three screenshots into `tab` as pasted a few minutes apart, numbered 1 to 3, in place of any it
    /// held from before. False when the tab's folder can't be written.
    @MainActor
    @discardableResult
    static func fill(_ store: PastedImageStore, tab: String, now: Date = .now) -> Bool {
        clear(store, tab: tab)
        for shot in Shot.allCases {
            let ago = TimeInterval((Shot.allCases.count - shot.rawValue + 1) * 120)
            guard let data = png(shot), let image = try? store.save(data, tab: tab, at: now - ago) else { return false }
            // As an agent would number it: its own copy of the file, the same bytes. And as sent in a message, so the
            // inspector lists it.
            store.adopt(data: data, number: shot.rawValue, tab: tab, session: session)
            store.markSent([image])
            State.shared.tabs.insert(image.tab)
        }
        return true
    }

    /// Takes the sample images out of `tab` again; any other image there stays.
    @MainActor
    static func clear(_ store: PastedImageStore, tab: String) {
        for image in store.images(for: tab) where image.session == session { store.remove(image) }
        State.shared.tabs.remove(tab)
    }

    /// The made-up session the sample's numbers count in, so they never pass for an agent's own.
    static let session = "sample"

    // MARK: In Chat

    /// What the sample conversation says with them: a message sent with the first two screenshots, and its reply.
    static let chatPrompt = "Badge wraps on phones. Match this"
    static let chatReply = "It drops under the title below 400 px. I moved the badge into the title row and checked 390 and 1440 px."

    /// That message and reply as the lines of a Claude Code session file: the prompt holds images 1 and 2 the way
    /// Claude Code writes pasted ones, so Chat shows their thumbnails under its bubble with no agent.
    @MainActor
    static func chatLines(now: Date = .now) -> [[String: Any]] {
        let shots: [(number: Int, data: Data)] = [Shot.inbox, .chat].compactMap { shot in
            png(shot).map { (shot.rawValue, $0) }
        }
        guard shots.count == 2 else { return [] }
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let text = shots.map { "[Image #\($0.number)]" }.joined(separator: " ") + " " + chatPrompt
        let blocks: [[String: Any]] = [["type": "text", "text": text]] + shots.map { shot in
            ["type": "image",
             "source": ["type": "base64", "media_type": "image/png", "data": shot.data.base64EncodedString()]]
        }
        return [
            ["type": "user", "timestamp": stamp.string(from: now - 120), "imagePasteIds": shots.map(\.number),
             "message": ["role": "user", "content": blocks]],
            ["type": "assistant", "timestamp": stamp.string(from: now - 60),
             "message": ["id": "sample-images", "role": "assistant", "model": "claude-opus-4-8",
                         "content": [["type": "text", "text": chatReply]], "usage": ["output_tokens": 1]]],
        ]
    }

    /// The tab's sample conversation file (`SampleChats.file`), ending with `chatLines` while the tab holds the
    /// sample images. Written again on each call, so an open Chat picks a change up on its next look at the file.
    @MainActor
    @discardableResult
    static func chatFile(for tab: String, now: Date = .now) -> URL? {
        SampleChats.file(for: tab, now: now, extra: State.shared.tabs.contains(tab) ? chatLines(now: now) : [])
    }

    // MARK: Drawing

    /// One screenshot as PNG data.
    @MainActor
    static func png(_ shot: Shot) -> Data? {
        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Top-left origin, as the layouts below are written.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        switch shot {
        case .inbox: drawInbox(context)
        case .chat: drawChat(context)
        case .chart: drawChart(context)
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    private struct Palette {
        var page: NSColor
        var card: NSColor
        var ink: NSColor
        var faint: NSColor
        var line: NSColor
        var accent: NSColor

        static var light: Palette {
            Palette(page: .init(white: 0.96, alpha: 1), card: .white, ink: .init(white: 0.1, alpha: 1),
                    faint: .init(white: 0.62, alpha: 1), line: .init(white: 0.88, alpha: 1),
                    accent: .init(srgbRed: 1, green: 0.42, blue: 0.36, alpha: 1))
        }
        static var dark: Palette {
            Palette(page: .init(white: 0.07, alpha: 1), card: .init(white: 0.15, alpha: 1),
                    ink: .init(white: 0.95, alpha: 1), faint: .init(white: 0.5, alpha: 1),
                    line: .init(white: 0.22, alpha: 1), accent: .init(srgbRed: 0.25, green: 0.56, blue: 1, alpha: 1))
        }
    }

    private static func box(_ context: CGContext, _ color: NSColor, _ rect: CGRect, radius: CGFloat = 0) {
        context.setFillColor(color.cgColor)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2),
                               cornerHeight: min(radius, rect.height / 2), transform: nil))
        context.fillPath()
    }

    private static func text(_ string: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular,
                             color: NSColor) {
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                        .foregroundColor: color]).draw(at: point)
    }

    /// The page, the status bar's time and battery, a large title, and the home bar at the bottom.
    private static func frame(_ context: CGContext, _ palette: Palette, title: String) {
        box(context, palette.page, CGRect(origin: .zero, size: size))
        text("9:41", at: CGPoint(x: 34, y: 20), size: 17, weight: .semibold, color: palette.ink)
        box(context, palette.ink, CGRect(x: size.width - 68, y: 24, width: 34, height: 15), radius: 4)
        text(title, at: CGPoint(x: 24, y: 76), size: 34, weight: .bold, color: palette.ink)
        box(context, palette.ink, CGRect(x: size.width / 2 - 70, y: size.height - 16, width: 140, height: 5), radius: 3)
    }

    private static func drawInbox(_ context: CGContext) {
        let palette = Palette.light
        frame(context, palette, title: "Inbox")
        let names = ["Dana", "Build bot", "Noam", "Release notes", "Maya", "Billing", "Omer", "Status page"]
        for (i, name) in names.enumerated() {
            let y = 150 + CGFloat(i) * 128
            box(context, palette.card, CGRect(x: 16, y: y, width: size.width - 32, height: 112), radius: 18)
            box(context, i == 1 ? palette.accent : palette.line, CGRect(x: 32, y: y + 26, width: 60, height: 60), radius: 30)
            text(name, at: CGPoint(x: 108, y: y + 22), size: 18, weight: .semibold, color: palette.ink)
            box(context, palette.line, CGRect(x: 108, y: y + 56, width: size.width - 190 - CGFloat(i % 3) * 40, height: 10),
                 radius: 5)
            box(context, palette.line, CGRect(x: 108, y: y + 76, width: size.width - 280 + CGFloat(i % 2) * 50, height: 10),
                 radius: 5)
            if i < 2 { box(context, palette.accent, CGRect(x: size.width - 48, y: y + 28, width: 12, height: 12), radius: 6) }
        }
    }

    private static func drawChat(_ context: CGContext) {
        let palette = Palette.dark
        frame(context, palette, title: "Noam")
        // Width, lines, and whether it is mine (right, in the accent).
        let bubbles: [(CGFloat, Int, Bool)] = [(300, 2, false), (220, 1, true), (340, 3, false), (180, 1, true),
                                                (310, 2, true), (260, 1, false), (330, 3, true)]
        var y: CGFloat = 156
        for (width, lines, mine) in bubbles {
            let height = CGFloat(lines) * 26 + 30
            let x = mine ? size.width - 20 - width : 20
            box(context, mine ? palette.accent : palette.card, CGRect(x: x, y: y, width: width, height: height), radius: 22)
            for line in 0..<lines {
                let short: CGFloat = line == lines - 1 ? 0.6 : 1
                box(context, (mine ? NSColor.white : palette.ink).withAlphaComponent(0.55),
                     CGRect(x: x + 18, y: y + 20 + CGFloat(line) * 26, width: (width - 36) * short, height: 9), radius: 5)
            }
            y += height + 22
        }
        box(context, palette.card, CGRect(x: 16, y: size.height - 96, width: size.width - 32, height: 52), radius: 26)
        text("Message", at: CGPoint(x: 38, y: size.height - 84), size: 18, color: palette.faint)
    }

    private static func drawChart(_ context: CGContext) {
        let palette = Palette.light
        frame(context, palette, title: "This week")
        box(context, palette.card, CGRect(x: 16, y: 150, width: size.width - 32, height: 430), radius: 22)
        text("Response time", at: CGPoint(x: 36, y: 172), size: 17, color: palette.faint)
        text("184 ms", at: CGPoint(x: 36, y: 198), size: 44, weight: .bold, color: palette.ink)
        let bars: [CGFloat] = [0.52, 0.71, 0.44, 0.9, 0.63, 0.38, 0.57]
        for (i, value) in bars.enumerated() {
            let height = 230 * value
            box(context, i == 3 ? palette.accent : palette.line,
                 CGRect(x: 44 + CGFloat(i) * 72, y: 540 - height, width: 44, height: height), radius: 10)
        }
        for (i, label) in ["Requests", "Errors", "Slowest route", "Cache hits"].enumerated() {
            let y = 610 + CGFloat(i) * 104
            box(context, palette.card, CGRect(x: 16, y: y, width: size.width - 32, height: 88), radius: 18)
            text(label, at: CGPoint(x: 36, y: y + 16), size: 18, weight: .medium, color: palette.ink)
            box(context, palette.line, CGRect(x: 36, y: y + 54, width: 180 + CGFloat(i) * 46, height: 10), radius: 5)
            box(context, i == 1 ? palette.accent : palette.faint, CGRect(x: size.width - 110, y: y + 34, width: 70, height: 20),
                 radius: 10)
        }
    }
}
