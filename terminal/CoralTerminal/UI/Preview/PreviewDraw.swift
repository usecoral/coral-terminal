import AppKit
import SwiftUI

// Draw on a mark (T5.21 phase 5, Figma LP5): after a mark, a small bar offers the Screenshot card's tools without
// Blur, and what is drawn on the page goes both burned into the mark's picture and as shapes in the page's pixels.
// Shapes are kept in the page's pixels; the pane shows them where the page was when the mark was made.

/// The tools on a mark: the Screenshot card's, without Blur (the page is the person's own app).
enum PreviewDrawTools {
    static let all: [ScreenshotTool] = [.rectangle, .circle, .arrow, .pen, .text]
}

/// Where a mark's page pixels show in the pane: the page as it was scrolled at the mark, at the pane's zoom.
struct PreviewDrawMapping: Equatable {
    var zoom: CGFloat
    /// How far in from the pane's left the page starts (Phone and Tablet center it).
    var x: CGFloat
    /// The page's scroll the shapes are shown and kept against.
    var scroll: CGPoint

    /// How far down the page starts (a phone's status bar and centering).
    var y: CGFloat = 0

    /// `scroll`: where the page is scrolled now when known, else where it was at the mark.
    init(zoom: CGFloat, x: CGFloat, y: CGFloat = 0, mark: PreviewMark, scroll: CGPoint? = nil) {
        self.zoom = zoom
        self.x = x
        self.y = y
        self.scroll = scroll ?? CGPoint(x: mark.page.minX - mark.rect.minX, y: mark.page.minY - mark.rect.minY)
    }

    var toPane: CGAffineTransform {
        CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: x - scroll.x * zoom, ty: y - scroll.y * zoom)
    }

    var toPage: CGAffineTransform { toPane.inverted() }
}

/// What is drawn on the asking mark, over the page; with a tool in hand it takes the pointer, else the page keeps it.
struct PreviewDrawLayer: View {
    let model: PreviewModel
    let mark: PreviewMark
    let mapping: PreviewDrawMapping

    /// The shape being dragged, in pane points.
    @State private var draft: ScreenshotShape?
    /// A shape being dragged: its index and where it was (pane points).
    @State private var moving: (index: Int, from: ScreenshotShape.Kind)?
    /// Words being typed on the page: where (pane points) and what.
    @State private var typing: (at: CGPoint, words: String)?
    @FocusState private var textFocused: Bool

    var body: some View {
        let toPane = mapping.toPane
        let shapes = mark.drawings.map { $0.kind.applying(toPane) } + (draft.map { [$0.kind] } ?? [])
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                context.withCGContext { cg in
                    let previous = NSGraphicsContext.current
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                    for kind in shapes { ScreenshotRender.draw(kind, scale: 1) }
                    NSGraphicsContext.current = previous
                }
            }
            .allowsHitTesting(false)
            if model.drawTool != nil {
                Color.clear
                    .contentShape(.rect)
                    .gesture(drawing)
                    .onContinuousHover { phase in
                        // Over something drawn: it can be dragged; elsewhere a new shape starts.
                        if case .active(let at) = phase {
                            (shapeAt(at) != nil ? NSCursor.openHand : NSCursor.crosshair).set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    }
            }
            if let typing {
                TextField("Text", text: Binding(get: { self.typing?.words ?? "" }, set: { self.typing?.words = String($0.prefix(120)) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: ScreenshotRender.fontSize(scale: 1), weight: .semibold))
                    .foregroundStyle(Color(nsColor: ScreenshotRender.ink))
                    .frame(width: 220, alignment: .leading)
                    .offset(x: typing.at.x, y: typing.at.y)
                    .focused($textFocused)
                    .onSubmit(endTyping)
                    .onExitCommand { self.typing = nil }
                    .onAppear { textFocused = true }
                    .accessibilityLabel("Words to draw on the page")
            }
        }
        .onChange(of: model.drawTool) { _, _ in endTyping() }
        .onChange(of: mark.id) { _, _ in
            typing = nil
            draft = nil
        }
        .accessibilityHidden(model.drawTool == nil && typing == nil)
    }

    private var drawing: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard let tool = model.drawTool else { return }
                // A press on something drawn drags it.
                if moving == nil, draft == nil, let index = shapeAt(value.startLocation) {
                    moving = (index, mark.drawings[index].kind.applying(mapping.toPane))
                }
                if let moving {
                    NSCursor.closedHand.set()
                    let shift = CGAffineTransform(translationX: value.translation.width, y: value.translation.height)
                    model.moveDrawing(moving.index, of: mark.id, to: moving.from.applying(shift).applying(mapping.toPage))
                    return
                }
                switch tool {
                case .pen:
                    if case .pen(var points) = draft?.kind, let last = points.last {
                        // Smoothed as it goes: each point halfway to the pointer, and none closer than 2 points.
                        let next = CGPoint(x: (last.x + value.location.x) / 2, y: (last.y + value.location.y) / 2)
                        guard hypot(next.x - last.x, next.y - last.y) >= 2 else { return }
                        points.append(next)
                        draft?.kind = .pen(points)
                    } else {
                        draft = ScreenshotShape(kind: .pen([value.startLocation, value.location]))
                    }
                case .text:
                    break
                default:
                    draft = ScreenshotShape.dragged(tool, from: value.startLocation, to: value.location, minimum: 4)
                }
            }
            .onEnded { value in
                if moving != nil {
                    moving = nil
                    return
                }
                if model.drawTool == .text {
                    endTyping()
                    typing = (value.startLocation, "")
                } else if var kept = draft {
                    if case .pen(var points) = kept.kind {
                        points.append(value.location)
                        kept.kind = .pen(points)
                    }
                    model.addDrawing(ScreenshotShape(kind: kept.kind.applying(mapping.toPage)), to: mark.id)
                }
                draft = nil
            }
    }

    /// The topmost shape under `point` (pane points), if any.
    private func shapeAt(_ point: CGPoint) -> Int? {
        let toPane = mapping.toPane
        return mark.drawings.indices.last { mark.drawings[$0].kind.applying(toPane).hit(point, slop: 8) }
    }

    private func endTyping() {
        if let typing, !typing.words.trimmingCharacters(in: .whitespaces).isEmpty {
            model.addDrawing(ScreenshotShape(kind: .text(at: typing.at, typing.words).applying(mapping.toPage)), to: mark.id)
        }
        typing = nil
    }
}

/// The bar under a mark (Figma LP5): Rectangle, Circle, Arrow, Pen, Text, and Undo. It shows only while a mark's ask
/// is open; a tool clicked again hands the pointer back to the page. R C A P T pick a tool and Esc puts it down
/// while the bar has the keyboard.
struct PreviewDrawBar: View {
    let model: PreviewModel
    let mark: PreviewMark
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PreviewDrawTools.all, id: \.self) { tool in
                let on = model.drawTool == tool
                Button { pick(on ? nil : tool) } label: {
                    HStack(spacing: 4) {
                        Icon(tool.icon, size: 13)
                        Text(tool.title).font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(on ? Theme.coral : Theme.onToast)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(on ? Theme.coral.opacity(0.16) : .clear, in: .rect(cornerRadius: 7))
                    .contentShape(.rect(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(on ? "Back to the page (esc)" : "\(tool.title) (\(String(tool.key).uppercased()))")
                .accessibilityLabel(tool.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Rectangle().fill(PreviewPalette.onCard(0.1)).frame(width: 1, height: 18).padding(.horizontal, 2)
            Button { model.undoDrawing(of: mark.id) } label: {
                Text("Undo")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.onToast.opacity(mark.drawings.isEmpty ? 0.35 : 0.6))
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(mark.drawings.isEmpty)
            .keyboardShortcut(model.drawTool != nil && !mark.drawings.isEmpty ? KeyboardShortcut("z", modifiers: .command) : nil)
            .help("Undo the last drawing (⌘Z)")
        }
        .padding(4)
        .background(Theme.toast, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PreviewPalette.onCard(0.1)))
        .shadow(color: Theme.toastShadow, radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
        .focusable(model.drawTool != nil)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            if press.key == .escape {
                pick(nil)
                return .handled
            }
            guard let tool = ScreenshotTool.forKey(press.characters), PreviewDrawTools.all.contains(tool) else { return .ignored }
            pick(tool)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Draw on mark \(mark.number)")
    }

    private func pick(_ tool: ScreenshotTool?) {
        model.drawTool = tool
        focused = tool != nil
        // The page may have scrolled since the mark: shapes go where the page is now.
        if tool != nil { Task { await model.refreshDrawScroll() } }
    }
}

/// "✓ Screenshot", "✓ Console · 2 errors": what goes with an ask, as chips (Figma LP5 and LP6). A problem reads red.
struct PreviewChips: View {
    struct Chip: Hashable {
        var words: String
        var problem = false
    }

    let chips: [Chip]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(chips, id: \.self) { chip in
                Text("✓ " + chip.words)
                    .font(.system(size: 11))
                    .foregroundStyle(chip.problem ? Theme.failure : Theme.onToast.opacity(0.6))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(PreviewPalette.onCard(0.06), in: .capsule)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(Motion.hover, value: chips)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Goes with it: " + chips.map(\.words).joined(separator: ", "))
    }
}

#if DEBUG
/// `-SamplePreviewDraw PATH.png` (T5.21 phase 5): a mark drawn on with its ask, the draw bar with Arrow in hand, and a
/// clip's ask, on a stand-in page, drawn into a picture in a window never on screen. Renders only.
enum PreviewDrawSample {
    @MainActor static func render(to out: String) {
        let model = PreviewModel(url: URL(string: "http://localhost:3000/checkout")!, projectID: nil)
        let rect = CGRect(x: 23, y: 401, width: 258, height: 55)
        var mark = PreviewMark(id: UUID(), number: 1, kind: .element, rect: rect, page: rect, role: "button", text: "Pay $49",
                               selector: "button.pay", source: "app/checkout/page.tsx:42")
        mark.note = "As wide as the card fields. And coral."
        mark.drawings = [ScreenshotShape(kind: .arrow(from: CGPoint(x: 290, y: 428), to: CGPoint(x: 560, y: 428))),
                         ScreenshotShape(kind: .text(at: CGPoint(x: 390, y: 400), "this wide"))]
        model.setMarksForTesting([mark])
        model.drawTool = .arrow
        let start = Date()
        let jpeg = NSImage(size: CGSize(width: 88, height: 56), flipped: false) { box in
            PreviewPalette.samplePicture.setFill()
            box.fill()
            return true
        }.tiffRepresentation
        let clip = PreviewClip(file: URL(fileURLWithPath: "/tmp/clip.mp4"), from: start, to: start.addingTimeInterval(12),
                               keyFrames: [(0, jpeg ?? Data())], pages: 1, replay: false, note: "After Pay the spinner never stops.")
        let error = PreviewConsoleLine(id: 1, level: .error, text: "TypeError")
        let failed = PreviewRequest(id: 2, kind: "fetch", method: "POST", url: "http://localhost:3000/api/pay", status: 500)
        let view = HStack(alignment: .top, spacing: 24) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(PreviewPalette.samplePage).frame(width: 596, height: 613)
                RoundedRectangle(cornerRadius: 6).fill(PreviewPalette.sampleButton)
                    .frame(width: 110, height: 38).offset(x: 33, y: 409)
                RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                PreviewDrawLayer(model: model, mark: model.marks[0], mapping: PreviewDrawMapping(zoom: 1, x: 0, mark: model.marks[0]))
                    .frame(width: 596, height: 613)
                PreviewAsk(mark: model.marks[0], agentName: "Claude 1", drafts: 1, note: .constant(mark.note),
                           send: {}, more: {}, discard: {})
                    .frame(width: 360).offset(x: 150, y: 230)
                PreviewDrawBar(model: model, mark: model.marks[0])
                    .frame(width: 596).offset(y: 560)
            }
            .frame(width: 596, height: 613)
            PreviewClipAsk(clip: clip, agentName: "Claude 1", note: .constant(clip.note),
                           events: ([failed], [error]), send: {}, again: {}, discard: {})
                .frame(width: 372)
        }
        .padding(24)
        .background(Theme.canvas)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            MainActor.assumeIsolated {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                window.close()
            }
        }
    }
}
#endif
