import AppKit
import SwiftUI
import WebKit

/// The running app beside the agent (T5.21, Figma LP1, S1 and S2): its own header on the agent's header line, the
/// page laid out at desktop width and fit to the pane, Focus to give it the room, and a reload when the agent's turn
/// ends.
struct PreviewPane: View {
    let model: PreviewModel
    /// This project's running servers, for the address field's menu.
    let servers: [ServerItem]
    /// The tab's agent, so the page reloads when its turn ends; nil for a Terminal tab.
    let status: AgentStatus?
    /// Focus (S2): the pane has the canvas.
    let focused: Bool
    let toggleFocus: () -> Void
    let onClose: () -> Void
    /// The tab's agent ("Claude 1") Mark sends to; nil where there is none, and Mark then only copies.
    var agentName: String? = nil
    /// Mark's Send (phase 2): the drafts' words and pictures to the agent, as a message from Chat's box. False when it
    /// couldn't go (the window says why).
    var send: (([PreviewMark], URL) -> String?)? = nil
    /// A clip's Send (phase 5, LP6): the clip, the message made for the number of key frames that went with it, and
    /// what to do once it went (true) or didn't. False when it couldn't start (the window says why).
    var sendClip: ((PreviewClip, @escaping @MainActor (Int) -> String, @escaping @MainActor (String?) -> Void) -> String?)? = nil
    /// The Network and Console drawer's Copy and Send (phase 3).
    var drawerActions: PreviewDrawerActions = .inert

    @State private var address = ""
    @State private var editing = false
    /// Where the page is drawn now and at what zoom (with a phone around it, LP11): for the ask, marks and drawings.
    @State private var layout = PreviewLayout.zero
    private var drawn: (zoom: CGFloat, x: CGFloat, y: CGFloat) { (layout.zoom, layout.web.minX, layout.web.minY) }
    @FocusState private var addressFocused: Bool
    /// The drawer's height once dragged from its top edge; before that, about 2/5 of the pane.
    @State private var drawerHeight: CGFloat?
    @State private var drawerDrag: CGFloat?
    /// The resize cursor is pushed: popped once, when the pointer leaves, a drag ends or the edge goes.
    @State private var edgeCursor = false
    /// Send is taking the drawn marks' pictures: a second press waits for it.
    @State private var sending = false
    /// Why the last Send didn't go, shown in the ask until the next try (a toast is too easy to miss).
    @State private var sendProblem: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            head
                .frame(height: MainPane.headerRowHeight + MainPane.headerPadding * 2)
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
                .overlay(alignment: .leading) { progressLine }
            GeometryReader { proxy in
                let height = clampedDrawer(drawerDrag ?? drawerHeight ?? min(420, proxy.size.height * 0.4), in: proxy.size.height)
                VStack(spacing: 0) {
                    page
                    if model.drawerOpen {
                        drawerEdge(total: proxy.size.height)
                        PreviewDrawer(model: model, actions: drawerActions)
                            .frame(height: height)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : Motion.standard, value: model.drawerOpen)
        }
        .background(Theme.canvas)
        .animation(.easeOut(duration: 0.14), value: model.agentDoing?.words)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : Motion.standard, value: model.agentActive)
        .overlay { if model.recording { RecordingRing() } }
        .animation(Motion.standard, value: model.recording)
        .onAppear {
            address = PreviewPolicy.shown(model.url)
            model.replay.keepsReplay = TerminalSettings.shared.previewReplay
            model.replay.run(model.webView)
        }
        .onDisappear { model.paneHidden() }
        .onChange(of: TerminalSettings.shared.previewReplay) { _, on in
            model.replay.keepsReplay = on
            if !on, !model.recording { model.replay.drop() }
        }
        .onChange(of: model.recording) { _, on in
            AccessibilityNotification.Announcement(on ? "Recording the preview" : "Recording stopped").post()
        }
        .onChange(of: model.url) { _, url in if !editing { address = PreviewPolicy.shown(url) } }
        // The agent's turn ended: what it changed shows without a click.
        .onChange(of: status) { old, new in
            if old == .working, new != .working {
                model.turnEnded()
                model.reload()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview, \(PreviewPolicy.shown(model.url))")
    }

    // MARK: Head

    private var head: some View {
        HStack(spacing: 6) {
            if model.canGoBack {
                GlyphButton(glyph: "‹", help: "Back") { model.goBack() }
                    .transition(.opacity)
            }
            IconButton(icon: .refresh, help: "Reload") { model.reload() }
            addressField
            zoomMenu
            drawerButton
            recordButton
            markButton
            IconButton(icon: focused ? .sidebarLeft : .dashboardSquare,
                       help: focused ? "Back to the agent" : "Give the page the room") { toggleFocus() }
                .accessibilityLabel(focused ? "Back to the agent" : "Focus the preview")
            IconButton(icon: .arrowUpRight, help: "Open in your browser") { model.openInBrowser() }
            GlyphButton(glyph: "×", help: "Close the preview", action: onClose)
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .animation(Motion.hover, value: model.canGoBack)
    }

    private var addressField: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.problem == nil ? Theme.done : Theme.textTertiary)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            TextField("localhost:3000", text: $address)
                .textFieldStyle(.plain)
                .font(TypeScale.mono(12.5))
                .foregroundStyle(Theme.textPrimary)
                .focused($addressFocused)
                .onSubmit(go)
                .onChange(of: addressFocused) { _, on in
                    editing = on
                    if !on { address = PreviewPolicy.shown(model.url) }
                }
                .accessibilityLabel("Address")
            if !servers.isEmpty {
                Menu {
                    Section("This project's servers") {
                        ForEach(servers.filter { !$0.stopped }) { server in
                            Button {
                                if let port = server.portNumber, let url = ServerWatch.url(port) { model.load(url) }
                            } label: {
                                Text("localhost\(server.port) · \(server.label)")
                            }
                        }
                    }
                } label: {
                    Icon(.arrowDown, size: 12)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(height: 20, alignment: .center)
                .tip("This project's servers")
                .accessibilityLabel("This project's servers")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(addressFocused ? Theme.coral.opacity(0.5) : Theme.hairline(0.08)))
    }

    private var zoomMenu: some View {
        let zoom = Binding(get: { model.zoom }, set: { zoom in withAnimation(reduceMotion ? nil : Motion.standard) { model.zoom = zoom } })
        return Menu {
            Picker("Zoom", selection: zoom) {
                Text("Fit · 1280 wide").tag(PreviewModel.Zoom.fit)
                Text("100%").tag(PreviewModel.Zoom.actual)
                Text("Tablet · 820 × 1180").tag(PreviewModel.Zoom.tablet)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            // LP11: phones, each with its size; the page says it is that phone's browser.
            Picker("Phones", selection: zoom) {
                ForEach(PreviewModel.Zoom.phones, id: \.self) { phone in
                    Text("\(phone.title) · \(phone.device?.size ?? "")").tag(phone)
                }
            }
            .pickerStyle(.inline)
            if model.zoom.device != nil {
                Divider()
                Button(model.rotated ? "Turn upright" : "Rotate") {
                    withAnimation(reduceMotion ? nil : Motion.standard) { model.rotated.toggle() }
                }
                .keyboardShortcut("r", modifiers: [.option, .command])
                Toggle("Show the phone", isOn: Binding(get: { model.showPhone }, set: { on in
                    withAnimation(reduceMotion ? nil : Motion.standard) { model.showPhone = on }
                }))
            }
        } label: {
            Text(zoomTitle)
                .font(TypeScale.small)
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
        .tip("How wide the page is laid out")
        .accessibilityLabel("Zoom, \(zoomTitle)")
    }

    /// Record (LP6): click to record the page, again to stop. Its menu has Instant replay, the last 30 s kept while
    /// the pane shows. While recording it says how long, in words.
    private var recordButton: some View {
        Menu {
            Button("Send the last 30 s") { model.clipLast() }
                .disabled(model.recording || model.clipping)
        } label: {
            HStack(spacing: 6) {
                if model.clipping {
                    ProgressView().controlSize(.mini)
                } else {
                    Icon(.record, size: 16)
                }
                if let since = model.replay.recordingSince {
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        Text("Recording \(PreviewClip.time(context.date.timeIntervalSince(since)))")
                            .font(TypeScale.small.weight(.medium))
                            .monospacedDigit()
                    }
                    .transition(.opacity)
                }
            }
            .foregroundStyle(model.recording ? Theme.failure : Theme.textSecondary)
        } primaryAction: {
            model.toggleRecording()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(model.recording ? Theme.failure.opacity(0.14) : .clear, in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(model.recording ? Theme.failure.opacity(0.4) : .clear))
        // An open clip's ask has Record again; Record here would throw that clip away.
        .disabled(!model.recording && (model.problem != nil || model.clip != nil))
        .tip(model.recording ? "Stop and send the clip" : "Record the page. Its menu sends the last 30 s.")
        .accessibilityLabel(model.recording ? "Stop recording" : "Record")
        .animation(Motion.hover, value: model.recording)
    }

    /// Mark (⇧⌘M): coral while it is on.
    private var markButton: some View {
        Button { model.toggleMarking() } label: {
            HStack(spacing: 6) {
                Icon(.pick, size: 14)
                Text("Mark").font(TypeScale.small.weight(.medium))
            }
            .foregroundStyle(model.marking ? Theme.coral : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(model.marking ? Theme.coral.opacity(0.16) : Theme.overlay(0.05), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(model.marking ? Theme.coral.opacity(0.4) : Theme.hairline(0.08)))
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(PressStyle())
        .disabled(model.problem != nil)
        .tip(model.marking ? "Stop marking" : "Click an element or drag an area, then say what to change", keys: "⇧⌘M")
        .accessibilityLabel(model.marking ? "Stop marking" : "Mark")
        .animation(Motion.hover, value: model.marking)
    }

    /// The code button: the Network and Console drawer, with a red dot when something failed or errored that wasn't seen.
    private var drawerButton: some View {
        Button { model.toggleDrawer() } label: {
            HStack(spacing: 6) {
                Icon(.code, size: 16)
                if model.log.unseen && !model.drawerOpen {
                    Circle().fill(Theme.failure).frame(width: 6, height: 6)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .foregroundStyle(model.drawerOpen ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(model.drawerOpen ? Theme.overlay(0.1) : Theme.overlay(0.05), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.08)))
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(PressStyle())
        .tip(model.drawerOpen ? "Hide Network and Console" : "Network and Console", keys: "⌥⌘I")
        .accessibilityLabel(model.drawerOpen ? "Hide Network and Console"
                            : model.log.unseen ? "Network and Console, something failed" : "Network and Console")
        .animation(Motion.hover, value: model.log.unseen)
        .animation(Motion.hover, value: model.drawerOpen)
    }

    /// The drawer's top edge: a line in a taller hit area that resizes it.
    private func drawerEdge(total: CGFloat) -> some View {
        Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            .frame(height: 7)
            .contentShape(.rect)
            .onHover { inside in
                if inside { showEdgeCursor(true) } else if drawerDrag == nil { showEdgeCursor(false) }
            }
            .onDisappear { showEdgeCursor(false) }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    showEdgeCursor(true)
                    let from = drawerHeight ?? min(420, total * 0.4)
                    drawerDrag = clampedDrawer(from - drag.translation.height, in: total)
                }
                .onEnded { _ in
                    if let drawerDrag { drawerHeight = drawerDrag }
                    drawerDrag = nil
                    showEdgeCursor(false)
                })
            .padding(.vertical, -3)
            .zIndex(1)
            .accessibilityHidden(true)
    }

    private func showEdgeCursor(_ on: Bool) {
        guard on != edgeCursor else { return }
        edgeCursor = on
        if on { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
    }

    /// At least 120 pt, and the page keeps at least 160.
    private func clampedDrawer(_ height: CGFloat, in total: CGFloat) -> CGFloat {
        max(120, min(height, max(120, total - 160)))
    }

    /// "Fit · 48%", "100%", "iPhone 16 Pro · 72%".
    private var zoomTitle: String {
        switch model.zoom {
        case .fit: "Fit · \(Int((layout.zoom * 100).rounded()))%"
        case .actual, .tablet: model.zoom.title
        default: "\(model.zoom.title) · \(Int((layout.scale * 100).rounded()))%"
        }
    }

    private var progressLine: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(Theme.coral)
                .frame(width: proxy.size.width * model.progress, height: 1)
                .opacity(model.loading ? 1 : 0)
                .animation(reduceMotion ? nil : Motion.hover, value: model.progress)
                .animation(Motion.standard, value: model.loading)
        }
        .frame(height: 1)
        .allowsHitTesting(false)
    }

    // MARK: Page

    private var page: some View {
        GeometryReader { proxy in
            let shape = PreviewLayout.make(model.zoom, rotated: model.rotated, showPhone: model.showPhone, area: proxy.size)
            ZStack(alignment: .topLeading) {
                if model.zoom == .tablet || model.zoom.device != nil {
                    Theme.overlay(0.04).accessibilityHidden(true)
                }
                // LP11: the phone around the page, drawn by Coral.
                if let device = model.zoom.device, let screen = shape.screen {
                    PreviewPhone(device: device, layout: shape, screen: screen, rotated: model.rotated, showsBody: model.showPhone)
                        .transition(.opacity)
                }
                // On a phone the page is cut to the screen's rounded corners (its bars are shorter than the curve).
                PreviewWebView(webView: model.webView, pageZoom: shape.zoom,
                               clip: shape.screen.map { screen in
                                   (CGRect(x: screen.minX - shape.web.minX, y: screen.minY - shape.web.minY,
                                           width: screen.width, height: screen.height),
                                    (model.zoom.device?.corner ?? 0) * shape.scale)
                               })
                    .frame(width: shape.web.width, height: shape.web.height)
                    .offset(x: shape.web.minX, y: shape.web.minY)
                    .opacity(model.problem == nil ? 1 : 0)
                if let problem = model.problem {
                    problemCard(problem)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                }
                if model.clip == nil, let id = model.asking, let mark = model.marks.first(where: { $0.id == id }) {
                    PreviewDrawLayer(model: model, mark: mark, mapping: PreviewDrawMapping(zoom: drawn.zoom, x: drawn.x, y: drawn.y, mark: mark,
                                                                                      scroll: model.drawScroll))
                        .transition(.opacity)
                    ask(mark, area: proxy.size)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    // Draw on it (LP5): the bar rises from the page's foot, only after a mark.
                    PreviewDrawBar(model: model, mark: mark)
                        .position(x: proxy.size.width / 2, y: proxy.size.height - 34)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                // LP12: the agent has the page: a glow on its edge and a pill with Stop at its foot.
                if let agent = model.agentActive {
                    PreviewAgentGlow()
                        .transition(.opacity)
                    PreviewAgentPill(agent: agent, words: model.agentDoing?.words ?? "is using the page") { model.blockAgent() }
                        .position(x: proxy.size.width / 2, y: proxy.size.height - 34)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                // LP13: the once-per-project question, over a dimmed page.
                if let ask = model.agentAsk {
                    SlotDim(opacity: 0.35) {}
                        .transition(.opacity)
                    PreviewAgentAskCard(ask: ask)
                        .frame(width: 360)
                        .position(x: proxy.size.width / 2, y: min(proxy.size.height / 2, 200))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
                if let clip = model.clip {
                    PreviewClipAsk(clip: clip, agentName: agentName, problem: sendProblem,
                                   note: Binding(get: { model.clip?.note ?? "" }, set: { model.setClipNote($0) }),
                                   events: model.logged(during: clip),
                                   send: { sendTheClip(clip) },
                                   again: { model.discardClip(); model.toggleRecording() },
                                   discard: { model.discardClip() })
                        .frame(width: 372)
                        .position(x: proxy.size.width / 2, y: min(proxy.size.height / 2, 190))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                } else if let problem = model.clipProblem {
                    Text(problem)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.onToast)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Theme.toast, in: .capsule)
                        .environment(\.colorScheme, .dark)
                        .position(x: proxy.size.width / 2, y: proxy.size.height - 34)
                        .transition(.opacity)
                        .task {
                            try? await Task.sleep(for: .seconds(4))
                            model.clearClipProblem()
                        }
                }
            }
            .animation(.easeOut(duration: 0.14), value: model.asking)
            .animation(reduceMotion ? .easeOut(duration: 0.14) : Motion.standard, value: model.clip)
            .animation(.easeOut(duration: 0.14), value: model.clipProblem)
            .animation(.easeOut(duration: 0.14), value: model.agentAsk)
            .onChange(of: model.asking) { _, _ in
                sendProblem = nil
                model.editProblem = nil
                model.drawTool = nil
                model.drawScroll = nil
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .onChange(of: shape, initial: true) { _, new in layout = new }
        }
        .animation(Motion.standard, value: model.problem)
        .animation(Motion.standard, value: model.asking)
    }

    /// The ask at its mark (LP3): below it when there is room, else above, never off the pane.
    private func ask(_ mark: PreviewMark, area: CGSize) -> some View {
        let w: CGFloat = 360, h: CGFloat = mark.textChange == nil ? 176 : 240
        let shown = CGRect(x: drawn.x + mark.rect.minX * drawn.zoom, y: drawn.y + mark.rect.minY * drawn.zoom,
                           width: mark.rect.width * drawn.zoom, height: mark.rect.height * drawn.zoom)
        let x = min(max(shown.midX, w / 2 + 8), max(w / 2 + 8, area.width - w / 2 - 8))
        let below = shown.maxY + 14 + h / 2
        let y = below + h / 2 < area.height ? below : max(h / 2 + 8, shown.minY - 14 - h / 2)
        return PreviewAsk(mark: mark, agentName: agentName, problem: sendProblem ?? model.editProblem, drafts: model.drafts.count,
                          note: Binding(get: { model.marks.first { $0.id == mark.id }?.note ?? "" },
                                        set: { model.setNote($0, of: mark.id) }),
                          send: sendDrafts, more: { model.asking = nil; model.startMarking() },
                          discard: { model.discard(mark.id) },
                          editText: mark.kind == .element ? { model.editProblem = nil; model.editText() } : nil,
                          undoEdit: { model.undoTextEdit(of: mark.id) })
            .frame(width: w)
            .position(x: x, y: y)
    }

    /// Send: every draft on the page goes in one message, in order, and their pins turn to working. A draft drawn on
    /// gets its picture taken again first, with the drawing in it.
    private func sendDrafts() {
        guard !model.drafts.isEmpty, let send, !sending else { return }
        sending = true
        sendProblem = nil
        model.drawTool = nil
        Task { @MainActor in
            defer { sending = false }
            // Words typed with Text go in as the tool is put down.
            await Task.yield()
            let drawn = await model.withDrawings(model.drafts)
            // The drafts as they are now (a note edited or a draft removed while the pictures were taken), each with
            // its new picture when its drawing is unchanged.
            let drafts = model.drafts.map { now in
                guard let made = drawn.first(where: { $0.id == now.id }), made.drawings == now.drawings else { return now }
                var out = now
                out.image = made.image
                out.drawnIn = made.drawnIn
                return out
            }
            guard !drafts.isEmpty else { return }
            if let problem = send(drafts, model.url) {
                sendProblem = problem
                return
            }
            sendProblem = nil
            model.sent(drafts.map(\.id))
        }
    }

    /// A clip's Send: the message is made once the key frames are saved, with the page's errors from that time.
    private func sendTheClip(_ clip: PreviewClip) {
        guard let sendClip else { return }
        let url = model.url
        let events = model.logged(during: clip)
        let text: @MainActor (Int) -> String = { images in
            PreviewClipMessage.text(clip, url: url, requests: events.requests, lines: events.lines, images: images)
        }
        // The ask closes only once the message went: a late problem (the agent started a turn) keeps it and its note.
        sendProblem = sendClip(clip, text) { problem in
            sendProblem = problem
            if problem == nil { model.clipSent() }
        }
    }

    private func problemCard(_ problem: String) -> some View {
        VStack(spacing: 12) {
            Text(problem)
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                CTButton("Try again") { model.reload() }
                CTButton("Open in your browser") { model.openInBrowser() }
            }
        }
        .padding(24)
        .frame(maxWidth: 360)
    }

    private func go() {
        guard let url = PreviewPolicy.url(from: address) else {
            address = PreviewPolicy.shown(model.url)
            return
        }
        model.load(url)
        addressFocused = false
    }
}

/// The page's web view, kept by its model: moving the pane between places never reloads it.
private struct PreviewWebView: NSViewRepresentable {
    let webView: WKWebView
    let pageZoom: CGFloat
    /// The phone's screen in the web view's own frame (top-left), and its corner radius: the page is cut to it.
    var clip: (screen: CGRect, radius: CGFloat)? = nil

    func makeNSView(context: Context) -> NSView {
        let box = ClipBox()
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        webView.frame = box.bounds
        box.addSubview(webView)
        return box
    }

    func updateNSView(_ box: NSView, context: Context) {
        // Taken back only from a box no longer on screen: two boxes alive at once (a transition) never trade it.
        if webView.superview !== box, webView.superview?.window == nil, box.window != nil {
            webView.removeFromSuperview()
            webView.frame = box.bounds
            box.addSubview(webView)
        }
        if abs(webView.pageZoom - pageZoom) > 0.001 { webView.pageZoom = pageZoom }
        if let box = box as? ClipBox {
            box.clip = clip
            box.needsLayout = true
        }
    }

    /// The box masks its page to the phone's rounded screen, again whenever it is laid out.
    final class ClipBox: NSView {
        var clip: (screen: CGRect, radius: CGFloat)?

        override func layout() {
            super.layout()
            guard let clip, clip.radius > 0 else {
                layer?.mask = nil
                return
            }
            wantsLayer = true
            // The layer counts from the bottom; the screen was given from the top.
            let rect = CGRect(x: clip.screen.minX, y: bounds.height - clip.screen.maxY, width: clip.screen.width, height: clip.screen.height)
            let mask = (layer?.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.frame = bounds
            mask.path = CGPath(roundedRect: rect, cornerWidth: clip.radius, cornerHeight: clip.radius, transform: nil)
            layer?.mask = mask
        }
    }
}

/// The ask at a mark (Figma LP3): what was picked, a field for what to change, what goes with it, and Send.
struct PreviewAsk: View {
    let mark: PreviewMark
    let agentName: String?
    /// Why Send didn't go.
    var problem: String? = nil
    /// Drafts on the page, this one included: Send takes them all.
    let drafts: Int
    @Binding var note: String
    let send: () -> Void
    let more: () -> Void
    let discard: () -> Void
    /// Edit text (LP14): the element's words become editable on the page; nil for an area.
    var editText: (() -> Void)? = nil
    var undoEdit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PinBadge(number: mark.number)
                Text(mark.title)
                    .font(TypeScale.small.weight(.medium))
                    .foregroundStyle(Theme.onToast)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let source = mark.source {
                    Text((source as NSString).lastPathComponent)
                        .font(TypeScale.mono(11))
                        .foregroundStyle(Theme.onToast.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(source)
                }
                GlyphButton(glyph: "×", help: "Remove this mark", action: discard)
            }
            if let change = mark.textChange {
                PreviewTextChange(change: change)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            TextField(mark.textChange == nil ? "What should change?" : "Anything else? (optional)", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(TypeScale.body)
                .foregroundStyle(Theme.onToast)
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit { if agentName != nil { send() } }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(PreviewPalette.onCard(0.06), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral.opacity(focused ? 0.5 : 0.2)))
                .accessibilityLabel("What should change in mark \(mark.number)")
            PreviewChips(chips: goesWith)
            if let problem { PreviewSendProblem(words: problem) }
            HStack(spacing: 8) {
                if mark.textChange != nil {
                    CTButton("Undo", action: undoEdit)
                } else if let editText {
                    CTButton("Edit text", action: editText)
                        .help("Type the new words on the page (or double-click the text while marking)")
                }
                CTButton("Mark more", action: more)
                Spacer(minLength: 8)
                if let agentName {
                    CTButton(drafts > 1 ? "Send \(drafts) to \(agentName)" : "Send to \(agentName)", key: "↵", style: .coral, action: send)
                }
            }
        }
        .padding(12)
        .background(Theme.toast, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(PreviewPalette.onCard(0.1)))
        .shadow(color: Theme.toastShadow, radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
        .animation(Motion.standard, value: mark.textChange)
        .onAppear { focused = true }
        // Esc: this mark goes, as × does.
        .onExitCommand(perform: discard)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mark \(mark.number), \(mark.title)")
    }

    /// ✓ Screenshot, ✓ Element, ✓ Source line, ✓ Drawing (Figma LP5).
    private var goesWith: [PreviewChips.Chip] {
        var chips = [PreviewChips.Chip(words: "Screenshot")]
        if mark.textChange != nil { chips.append(.init(words: "Text change")) }
        if mark.kind == .element { chips.append(.init(words: "Element")) }
        if mark.source != nil { chips.append(.init(words: "Source line")) }
        if !mark.drawings.isEmpty { chips.append(.init(words: "Drawing")) }
        return chips
    }
}

private struct PinBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.onToast)
            .padding(.horizontal, 6)
            .frame(minWidth: 18, minHeight: 18)
            .background(Theme.coral, in: .capsule)
            .accessibilityHidden(true)
    }
}

/// The ask for a clip (Figma LP6): its thumbnail and length, Play, a field for what went wrong, what goes with it
/// (the clip, the console's errors and failed requests from that time), Record again and Send.
struct PreviewClipAsk: View {
    let clip: PreviewClip
    let agentName: String?
    var problem: String? = nil
    @Binding var note: String
    let events: (requests: [PreviewRequest], lines: [PreviewConsoleLine])
    let send: () -> Void
    let again: () -> Void
    let discard: () -> Void

    @FocusState private var focused: Bool
    /// The thumbnail has dropped into place.
    @State private var dropped = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                thumbnail
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(clip.replay ? "Last" : "Clip") · \(PreviewClip.time(clip.duration))")
                        .font(TypeScale.small.weight(.medium))
                        .foregroundStyle(Theme.onToast)
                    Text(clip.pages == 1 ? "1 page" : "\(clip.pages) pages")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.onToast.opacity(0.6))
                }
                Spacer(minLength: 6)
                Button { NSWorkspace.shared.open(clip.file) } label: {
                    Text("▶ Play").font(.system(size: 11)).foregroundStyle(Theme.onToast.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Play the clip")
                .accessibilityLabel("Play the clip")
                GlyphButton(glyph: "×", help: "Throw the clip away", action: discard)
            }
            TextField("What went wrong?", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(TypeScale.body)
                .foregroundStyle(Theme.onToast)
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit { if agentName != nil { send() } }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(PreviewPalette.onCard(0.06), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral.opacity(focused ? 0.5 : 0.2)))
                .accessibilityLabel("What went wrong")
            PreviewChips(chips: chips)
            if let problem { PreviewSendProblem(words: problem) }
            HStack(spacing: 8) {
                CTButton("Record again", action: again)
                Spacer(minLength: 8)
                if let agentName {
                    CTButton("Send to \(agentName)", key: "↵", style: .coral, action: send)
                } else {
                    CTButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip.file]) }
                }
            }
        }
        .padding(12)
        .background(Theme.toast, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(PreviewPalette.onCard(0.1)))
        .shadow(color: Theme.toastShadow, radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
        .onAppear {
            focused = true
            withAnimation(reduceMotion ? nil : Motion.standard.delay(0.08)) { dropped = true }
        }
        .onExitCommand(perform: discard)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Clip, \(PreviewClip.time(clip.duration))")
    }

    /// The first key frame: on Stop it drops into the ask.
    private var thumbnail: some View {
        Group {
            if let jpeg = clip.keyFrames.first?.jpeg, let image = NSImage(data: jpeg) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                PreviewPalette.onCard(0.85)
            }
        }
        .frame(width: 44, height: 28)
        .clipShape(.rect(cornerRadius: 4))
        .scaleEffect(dropped || reduceMotion ? 1 : 1.6, anchor: .top)
        .offset(y: dropped || reduceMotion ? 0 : -28)
        .opacity(dropped || reduceMotion ? 1 : 0)
        .accessibilityHidden(true)
    }

    /// ✓ Clip 0:12, ✓ Console · 2 errors, ✓ Network · 1 failed.
    private var chips: [PreviewChips.Chip] {
        var chips = [PreviewChips.Chip(words: "Clip \(PreviewClip.time(clip.duration))")]
        let errors = events.lines.count, failed = events.requests.count
        if errors > 0 { chips.append(.init(words: "Console · \(errors) error\(errors == 1 ? "" : "s")", problem: true)) }
        if failed > 0 { chips.append(.init(words: "Network · \(failed) failed", problem: true)) }
        return chips
    }
}

/// While recording, a red ring around the pane breathes slowly (Figma LP6); with Reduce Motion it holds still.
private struct RecordingRing: View {
    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .strokeBorder(Theme.failure, lineWidth: 2)
            .opacity(reduceMotion ? 0.8 : breathe ? 1 : 0.35)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathe = true }
            }
    }
}

/// Why Send didn't go, in the ask itself, red and announced.
private struct PreviewSendProblem: View {
    let words: String

    var body: some View {
        Text(words)
            .font(TypeScale.small)
            .foregroundStyle(Theme.failure)
            .fixedSize(horizontal: false, vertical: true)
            .transition(.opacity)
            .onAppear { AccessibilityNotification.Announcement(words).post() }
    }
}

/// An edit made on the page (Figma LP14): the old words struck through, the new ones under them.
private struct PreviewTextChange: View {
    let change: PreviewMark.TextChange

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("−  " + change.old)
                .strikethrough()
                .foregroundStyle(Theme.failure)
                .accessibilityLabel("Was: \(change.old)")
            Text("+  " + change.new)
                .foregroundStyle(Theme.doneText)
                .accessibilityLabel("Now: \(change.new)")
        }
        .font(TypeScale.body)
        .lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PreviewPalette.onCard(0.04), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PreviewPalette.onCard(0.08)))
        .onAppear { AccessibilityNotification.Announcement("Text changed to \(change.new)").post() }
    }
}

/// The agent has the page (Figma LP12): a coral glow lines its edge, breathing slowly (Reduce Motion: steady).
private struct PreviewAgentGlow: View {
    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Rectangle().strokeBorder(Theme.coral.opacity(0.85), lineWidth: 2)
            Rectangle().strokeBorder(Theme.coral.opacity(0.5), lineWidth: 16).blur(radius: 14)
                .opacity(reduceMotion ? 0.8 : breathe ? 1 : 0.45)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { breathe = true }
        }
    }
}

/// The pill at the page's foot while the agent has it: what it does now, and Stop (esc).
private struct PreviewAgentPill: View {
    let agent: String
    let words: String
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.coral).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(agent + " · " + words.replacingOccurrences(of: "is ", with: "", options: .anchored))
                .font(TypeScale.small.weight(.medium))
                .foregroundStyle(Theme.onToast)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 320, alignment: .leading)
                .contentTransition(.opacity)
            CTButton("Stop", key: "esc", style: .coral, action: stop)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Theme.toast, in: .capsule)
        .overlay(Capsule().strokeBorder(PreviewPalette.onCard(0.12)))
        .shadow(color: Theme.toastShadow, radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agent) is using the preview")
    }
}

/// Asked once per project before an agent uses the preview (Figma LP13). Return allows, Esc is Not now.
private struct PreviewAgentAskCard: View {
    let ask: PreviewModel.AgentAsk

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Let \(ask.agent) use this preview?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.onToast)
                .accessibilityAddTraits(.isHeader)
            Text("It can open, read, click and type in \(ask.project)'s pages, signed in as you are here. A bar shows while it does; Stop takes it back.")
                .font(TypeScale.body)
                .foregroundStyle(Theme.onToast.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                CTButton("Not now") { ask.answer(false) }
                    .keyboardShortcut(.cancelAction)
                CTButton("Allow for \(ask.project)", key: "↵", style: .coral) { ask.answer(true) }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .background(Theme.toast, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(PreviewPalette.onCard(0.1)))
        .shadow(color: Theme.toastShadow, radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement("\(ask.agent) asks to use the preview").post() }
    }
}

/// The phone around the page (Figma LP11): a generic body Coral draws, its screen with the status bar and home bar,
/// and the camera (an island, a hole, or an old iPhone's home button). Decoration only: hidden from VoiceOver.
private struct PreviewPhone: View {
    let device: PreviewDevice
    let layout: PreviewLayout
    let screen: CGRect
    let rotated: Bool
    /// The body; off, only the screen's bars.
    let showsBody: Bool

    var body: some View {
        let k = layout.scale
        ZStack(alignment: .topLeading) {
            if let outer = layout.body {
                RoundedRectangle(cornerRadius: (device.corner + PreviewLayout.bezel) * k + (device.corner == 0 ? 36 * k : 0))
                    .fill(PreviewPalette.phoneBody)
                    .overlay(RoundedRectangle(cornerRadius: (device.corner + PreviewLayout.bezel) * k + (device.corner == 0 ? 36 * k : 0))
                        .strokeBorder(PreviewPalette.phoneEdge, lineWidth: 1.5))
                    .shadow(color: PreviewPalette.phoneShadow, radius: 24 * k + 6, y: 14 * k)
                    .frame(width: outer.width, height: outer.height)
                    .offset(x: outer.minX, y: outer.minY)
                if device.chin > 0 {
                    // An old iPhone: a speaker above the screen, a home button below.
                    let chin = device.chin * k
                    Capsule().fill(PreviewPalette.phoneSpeaker)
                        .frame(width: rotated ? 5 * k : 50 * k, height: rotated ? 50 * k : 5 * k)
                        .position(x: rotated ? screen.minX - chin / 2 : screen.midX, y: rotated ? screen.midY : screen.minY - chin / 2)
                    Circle().strokeBorder(PreviewPalette.phoneButton, lineWidth: 1.5)
                        .frame(width: 40 * k, height: 40 * k)
                        .position(x: rotated ? screen.maxX + chin / 2 : screen.midX, y: rotated ? screen.midY : screen.maxY + chin / 2)
                }
            }
            // The screen behind the page: the bars' white.
            RoundedRectangle(cornerRadius: device.corner * k)
                .fill(PreviewPalette.phoneScreen)
                .frame(width: screen.width, height: screen.height)
                .offset(x: screen.minX, y: screen.minY)
            if !rotated, device.statusBar > 0 {
                HStack {
                    Text("9:41").font(.system(size: max(8, 15 * k), weight: .semibold))
                    Spacer()
                    Text("●●● ▮").font(.system(size: max(6, 10 * k), weight: .semibold))
                }
                .foregroundStyle(PreviewPalette.phoneInk)
                .padding(.horizontal, max(8, (device.camera == .island ? 32 : 18) * k))
                .frame(width: screen.width, height: device.statusBar * k)
                .offset(x: screen.minX, y: screen.minY)
            }
            if device.homeBar > 0 {
                Capsule().fill(PreviewPalette.phoneHomeBar)
                    .frame(width: 134 * k, height: max(3, 5 * k))
                    .position(x: screen.midX, y: screen.maxY - device.homeBar * k / 2)
            }
            switch device.camera {
            case .island:
                Capsule().fill(PreviewPalette.phoneCamera)
                    .frame(width: (rotated ? 36 : 124) * k, height: (rotated ? 124 : 36) * k)
                    .position(x: rotated ? screen.minX + 29 * k : screen.midX, y: rotated ? screen.midY : screen.minY + 29 * k)
            case .hole:
                Circle().fill(PreviewPalette.phoneCamera)
                    .frame(width: 12 * k, height: 12 * k)
                    .position(x: rotated ? screen.minX + 16 * k : screen.midX, y: rotated ? screen.midY : screen.minY + 16 * k)
            case .none:
                EmptyView()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
