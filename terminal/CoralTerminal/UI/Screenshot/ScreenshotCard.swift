import AppKit
import Observation
import SwiftUI

/// An agent a screenshot can go to: every agent tab in every Coral window.
struct ScreenshotTarget: Identifiable, Equatable {
    let id: String
    let name: String
    let project: String
    let status: AgentStatus

    var title: String { project.isEmpty ? name : "\(name) · \(project)" }
}

/// The Screenshot card's state (T5.21 phase 4, Figma LP9): the picture, what was drawn on it, the note and where it
/// goes. What the buttons do is the flow's (`ScreenshotFlow`).
@MainActor
@Observable
final class ScreenshotCardModel {
    let taken: ScreenshotOverlay.Taken
    var tool: ScreenshotTool = .rectangle
    private(set) var shapes: [ScreenshotShape] = []
    /// The shape being dragged now, drawn but not kept yet.
    var draft: ScreenshotShape?
    /// Text being typed on the picture: where (picture pixels) and what.
    var typing: (at: CGPoint, words: String)?
    var note = ""
    var targets: [ScreenshotTarget]
    var targetID: String?
    /// The line above the buttons: why Send didn't go, or what Copy and Save did.
    var status: (words: String, problem: Bool)?
    /// The picture made unreadable, with the block size it was made at; made again when a taller Blur needs bigger
    /// blocks. The card's preview never makes it (that is done off the main actor when a Blur is kept); what goes
    /// out always does.
    @ObservationIgnored private var blurredImage: (blocks: CGFloat, image: CGImage?)?
    /// Bumped when a blurred picture is ready, so the preview draws it.
    private(set) var blurReady = 0

    @ObservationIgnored var send: (ScreenshotCardModel) -> Void = { _ in }
    @ObservationIgnored var add: (ScreenshotCardModel) -> Void = { _ in }
    @ObservationIgnored var copy: (ScreenshotCardModel) -> Void = { _ in }
    @ObservationIgnored var save: (ScreenshotCardModel) -> Void = { _ in }
    @ObservationIgnored var close: () -> Void = {}

    init(taken: ScreenshotOverlay.Taken, targets: [ScreenshotTarget], targetID: String?) {
        self.taken = taken
        self.targets = targets
        self.targetID = targetID
    }

    var target: ScreenshotTarget? { targets.first { $0.id == targetID } }

    /// "560 × 151 · from Safari", in points as the overlay showed it.
    var subtitle: String {
        let size = "\(Int(taken.rect.width.rounded())) × \(Int(taken.rect.height.rounded()))"
        guard let source = taken.source, !source.isEmpty else { return size }
        return "\(size) · from \(source)"
    }

    /// The picture made unreadable for `shapes`' Blur areas, made now if it isn't yet.
    func blurred(for shapes: [ScreenshotShape]) -> CGImage? {
        let blocks = ScreenshotRender.blockSize(shapes, scale: taken.scale)
        if blurredImage?.blocks != blocks {
            blurredImage = (blocks, ScreenshotRender.blurred(taken.image, blocks: blocks))
        }
        return blurredImage?.image
    }

    /// The preview's: the one already made for `shapes`, else nil (the area shows grey until it is ready).
    func blurPreview(for shapes: [ScreenshotShape]) -> CGImage? {
        _ = blurReady
        let blocks = ScreenshotRender.blockSize(shapes, scale: taken.scale)
        return blurredImage?.blocks == blocks ? blurredImage?.image : nil
    }

    func keep(_ shape: ScreenshotShape) {
        shapes.append(shape)
        guard case .blur = shape.kind else { return }
        let blocks = ScreenshotRender.blockSize(shapes, scale: taken.scale)
        guard blurredImage?.blocks != blocks else { return }
        let image = taken.image
        Task { @MainActor [weak self] in
            let made = await Task.detached(priority: .userInitiated) { ScreenshotRender.blurred(image, blocks: blocks) }.value
            guard let self, ScreenshotRender.blockSize(self.shapes, scale: self.taken.scale) == blocks else { return }
            self.blurredImage = (blocks, made)
            self.blurReady += 1
        }
    }

    /// ⌘Z on the card: the last shape goes.
    @discardableResult
    func undo() -> Bool {
        guard !shapes.isEmpty else { return false }
        shapes.removeLast()
        return true
    }

    /// The text typed on the picture is kept (empty: nothing).
    func endTyping() {
        if let typing, !typing.words.trimmingCharacters(in: .whitespaces).isEmpty {
            shapes.append(ScreenshotShape(kind: .text(at: typing.at, typing.words)))
        }
        typing = nil
    }

    /// The picture as it goes out, its shapes drawn in, as PNG.
    func png() -> Data? {
        endTyping()
        let blur = blurred(ifUsedIn: shapes)
        guard let image = ScreenshotRender.render(taken.image, blurred: blur, shapes: shapes, scale: taken.scale) else { return nil }
        return ScreenshotRender.png(image)
    }
}

/// The card (Figma LP9): header, the picture to draw on, the tools, the note, To, and Copy, Save, Add to message
/// (⌘↵) and Send (↵). Focus starts in the note; R C A P T B pick a tool while the note doesn't have the keys.
struct ScreenshotCard: View {
    @Bindable var model: ScreenshotCardModel
    /// Where the card grew from: its top when the area is above it.
    let growsFrom: UnitPoint
    @FocusState private var noteFocused: Bool
    @FocusState private var textFocused: Bool
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 460
    static let pictureMaxHeight: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            picture
            tools
            noteField
            toRow
            if let status = model.status {
                Text(status.words)
                    .font(TypeScale.caption)
                    .foregroundStyle(status.problem ? Theme.coral : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            buttons
        }
        .padding(12)
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card).shadow(color: Theme.popoverShadow, radius: 18, y: 6))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .padding(24)
        .scaleEffect(shown || reduceMotion ? 1 : 0.94, anchor: growsFrom)
        .opacity(shown ? 1 : 0)
        .animation(.easeOut(duration: 0.16), value: model.status?.words)
        .onAppear {
            noteFocused = true
            withAnimation(.easeOut(duration: 0.16)) { shown = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Screenshot")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Screenshot")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(model.subtitle)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 8)
            Button(action: model.close) {
                Icon(.cancel, .caption)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(model.typing == nil ? .cancelAction : nil)
            .help("Close (esc)")
            .accessibilityLabel("Close")
        }
    }

    // MARK: The picture

    private var pictureSize: CGSize {
        let image = model.taken.image
        let width = Self.width - 24
        let fit = min(width / CGFloat(image.width), Self.pictureMaxHeight / CGFloat(image.height))
        return CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
    }

    private var picture: some View {
        let size = pictureSize
        // Picture pixels per point on the card.
        let k = CGFloat(model.taken.image.width) / max(size.width, 1)
        return ZStack(alignment: .topLeading) {
            Canvas { context, canvas in
                let full = CGRect(origin: .zero, size: canvas)
                context.draw(Image(decorative: model.taken.image, scale: 1), in: full)
                let shapes = model.shapes + (model.draft.map { [$0] } ?? [])
                let blurred = model.blurPreview(for: model.shapes)
                for case .blur(let box) in shapes.map(\.kind) {
                    let area = CGRect(x: box.minX / k, y: box.minY / k, width: box.width / k, height: box.height / k)
                    var clipped = context
                    clipped.clip(to: Path(area))
                    if let blurred {
                        clipped.draw(Image(decorative: blurred, scale: 1), in: full)
                    } else {
                        clipped.fill(Path(area), with: .color(Color(nsColor: .systemGray)))
                    }
                }
                context.withCGContext { cg in
                    cg.scaleBy(x: 1 / k, y: 1 / k)
                    let previous = NSGraphicsContext.current
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                    for shape in shapes { ScreenshotRender.draw(shape.kind, scale: model.taken.scale) }
                    NSGraphicsContext.current = previous
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(.rect)
            .gesture(drawing(k: k, size: size))
            if let typing = model.typing {
                TextField("Text", text: Binding(get: { model.typing?.words ?? "" }, set: { model.typing?.words = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: ScreenshotRender.fontSize(scale: model.taken.scale) / k, weight: .semibold))
                    .foregroundStyle(Color(nsColor: ScreenshotRender.ink))
                    .frame(width: max(80, size.width - typing.at.x / k - 4), alignment: .leading)
                    .offset(x: typing.at.x / k, y: typing.at.y / k)
                    .focused($textFocused)
                    .onSubmit { model.endTyping() }
                    .onExitCommand { model.typing = nil }
                    .onAppear { textFocused = true }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("The screenshot, \(model.subtitle)")
        .accessibilityHint("Drag on it to draw with \(model.tool.title)")
    }

    private func drawing(k: CGFloat, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let start = clamp(value.startLocation, size) * k
                let now = clamp(value.location, size) * k
                switch model.tool {
                case .pen:
                    if case .pen(var points) = model.draft?.kind {
                        points.append(now)
                        model.draft?.kind = .pen(points)
                    } else {
                        model.draft = ScreenshotShape(kind: .pen([start, now]))
                    }
                case .text:
                    break
                default:
                    model.draft = ScreenshotShape.dragged(model.tool, from: start, to: now, minimum: 4 * model.taken.scale)
                }
            }
            .onEnded { value in
                let start = clamp(value.startLocation, size) * k
                if model.tool == .text {
                    model.endTyping()
                    model.typing = (start, "")
                } else if let draft = model.draft {
                    model.keep(draft)
                }
                model.draft = nil
            }
    }

    private func clamp(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }

    // MARK: Tools, note, To, buttons

    private var tools: some View {
        HStack(spacing: 2) {
            ForEach(ScreenshotTool.allCases, id: \.self) { tool in
                let on = model.tool == tool
                Button {
                    model.endTyping()
                    model.tool = tool
                } label: {
                    HStack(spacing: 4) {
                        Icon(tool.icon, .caption)
                        Text(tool.title).font(.system(size: 12, weight: on ? .medium : .regular))
                    }
                    .foregroundStyle(on ? Theme.coral : Theme.textSecondary)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(on ? Theme.coral.opacity(0.14) : .clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("\(tool.title) (\(String(tool.key).uppercased()))")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 4)
            if !model.shapes.isEmpty {
                Button { model.undo() } label: {
                    Icon(.undo, .caption)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Undo (⌘Z)")
                .accessibilityLabel("Undo")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.tool)
    }

    private var noteField: some View {
        TextField("Add a note", text: $model.note)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.hairline(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(noteFocused ? Theme.coral.opacity(0.6) : Theme.hairline(0.1), lineWidth: 1))
            .focused($noteFocused)
            .accessibilityLabel("Note")
    }

    private var toRow: some View {
        HStack(spacing: 8) {
            Text("To")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
            if model.targets.isEmpty {
                Text("No agent is open. Copy or Save it.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Menu {
                    ForEach(model.targets) { target in
                        Button(target.title) {
                            model.targetID = target.id
                            model.status = nil
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Self.dot(model.target?.status)).frame(width: 7, height: 7)
                        Text(model.target?.title ?? "Pick an agent")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Icon(.arrowDown, size: 10)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("To \(model.target?.title ?? "no agent")")
            }
            Spacer(minLength: 0)
        }
    }

    static func dot(_ status: AgentStatus?) -> Color {
        switch status {
        case .working: Theme.textSecondary
        case .needsYou: Color(nsColor: .systemOrange)
        default: Color(nsColor: .systemGreen)
        }
    }

    private var buttons: some View {
        let canSend = model.target != nil
        return HStack(spacing: 8) {
            SheetChoiceButton(title: "Copy", key: nil, style: .plain, focused: false) { model.copy(model) }
            SheetChoiceButton(title: "Save", key: nil, style: .plain, focused: false) { model.save(model) }
            Spacer(minLength: 8)
            SheetChoiceButton(title: "Add to message", key: "⌘↵", style: .plain, focused: false) { model.add(model) }
                .keyboardShortcut(canSend ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.45)
            SheetChoiceButton(title: "Send", key: "↵", style: .coral, focused: false) { model.send(model) }
                .keyboardShortcut(canSend && model.typing == nil ? .defaultAction : nil)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.45)
        }
    }
}

extension ScreenshotCardModel {
    /// The blurred picture, only when a Blur shape is there (it is made the first time).
    func blurred(ifUsedIn shapes: [ScreenshotShape]) -> CGImage? {
        shapes.contains { if case .blur = $0.kind { true } else { false } } ? blurred(for: shapes) : nil
    }
}

private func * (point: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: point.x * k, y: point.y * k) }
