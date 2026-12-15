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
    var send: (([PreviewMark], URL) -> Bool)? = nil
    /// The Network and Console drawer's Copy and Send (phase 3).
    var drawerActions: PreviewDrawerActions = .inert

    @State private var address = ""
    @State private var editing = false
    @State private var width: CGFloat = 0
    /// How the page is drawn now, for placing the ask by its mark: its zoom and how far in it starts.
    @State private var drawn = (zoom: CGFloat(1), x: CGFloat(0))
    @FocusState private var addressFocused: Bool
    /// The drawer's height once dragged from its top edge; before that, about 2/5 of the pane.
    @State private var drawerHeight: CGFloat?
    @State private var drawerDrag: CGFloat?
    /// The resize cursor is pushed: popped once, when the pointer leaves, a drag ends or the edge goes.
    @State private var edgeCursor = false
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
        .onAppear { address = PreviewPolicy.shown(model.url) }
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
                    Text("⌄").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .tip("This project's servers")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(addressFocused ? Theme.coral.opacity(0.5) : Theme.hairline(0.08)))
    }

    private var zoomMenu: some View {
        Menu {
            Picker("Zoom", selection: Binding(get: { model.zoom }, set: { zoom in withAnimation(Motion.standard) { model.zoom = zoom } })) {
                ForEach(PreviewModel.Zoom.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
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

    /// `{ }`: the Network and Console drawer, with a red dot when something failed or errored that wasn't seen.
    private var drawerButton: some View {
        Button { model.toggleDrawer() } label: {
            HStack(spacing: 6) {
                Text("{ }").font(TypeScale.mono(12).weight(.medium))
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

    /// "Fit · 48%", "100%", "Phone".
    private var zoomTitle: String {
        guard model.zoom == .fit else { return model.zoom.title }
        let percent = Int((PreviewPolicy.zoom(width: width, design: PreviewPolicy.desktopWidth) * 100).rounded())
        return "Fit · \(percent)%"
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
            let available = proxy.size.width
            let design = model.zoom.design
            // Phone and tablet: the page at that width, centered; Fit and 100%: the pane's width.
            let frameWidth = model.zoom == .phone || model.zoom == .tablet ? min(available, design ?? available) : available
            let zoom = design.map { PreviewPolicy.zoom(width: frameWidth, design: $0) } ?? 1
            ZStack {
                PreviewWebView(webView: model.webView, pageZoom: model.zoom == .fit || frameWidth < (design ?? 0) ? zoom : 1)
                    .frame(width: frameWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(model.zoom == .phone || model.zoom == .tablet ? Theme.overlay(0.04) : .clear)
                    .opacity(model.problem == nil ? 1 : 0)
                if let problem = model.problem {
                    problemCard(problem)
                        .transition(.opacity)
                }
                if let id = model.asking, let mark = model.marks.first(where: { $0.id == id }) {
                    ask(mark, area: proxy.size)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            .onAppear { width = available }
            .onChange(of: available) { _, new in
                width = new
                drawn = (drawn.zoom, (new - frameWidth) / 2)
            }
            .onChange(of: zoom, initial: true) { _, new in drawn = (new, (available - frameWidth) / 2) }
            .onChange(of: frameWidth) { _, new in drawn = (drawn.zoom, (available - new) / 2) }
        }
        .animation(Motion.standard, value: model.problem)
        .animation(Motion.standard, value: model.asking)
    }

    /// The ask at its mark (LP3): below it when there is room, else above, never off the pane.
    private func ask(_ mark: PreviewMark, area: CGSize) -> some View {
        let w: CGFloat = 340, h: CGFloat = 176
        let shown = CGRect(x: drawn.x + mark.rect.minX * drawn.zoom, y: mark.rect.minY * drawn.zoom,
                           width: mark.rect.width * drawn.zoom, height: mark.rect.height * drawn.zoom)
        let x = min(max(shown.midX, w / 2 + 8), max(w / 2 + 8, area.width - w / 2 - 8))
        let below = shown.maxY + 14 + h / 2
        let y = below + h / 2 < area.height ? below : max(h / 2 + 8, shown.minY - 14 - h / 2)
        return PreviewAsk(mark: mark, agentName: agentName, drafts: model.drafts.count,
                          note: Binding(get: { model.marks.first { $0.id == mark.id }?.note ?? "" },
                                        set: { model.setNote($0, of: mark.id) }),
                          send: sendDrafts, more: { model.asking = nil; model.startMarking() },
                          discard: { model.discard(mark.id) })
            .frame(width: w)
            .position(x: x, y: y)
    }

    /// Send: every draft on the page goes in one message, in order, and their pins turn to working.
    private func sendDrafts() {
        let drafts = model.drafts
        guard !drafts.isEmpty, let send, send(drafts, model.url) else { return }
        model.sent(drafts.map(\.id))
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

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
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
    }
}

/// The ask at a mark (Figma LP3): what was picked, a field for what to change, what goes with it, and Send.
private struct PreviewAsk: View {
    let mark: PreviewMark
    let agentName: String?
    /// Drafts on the page, this one included: Send takes them all.
    let drafts: Int
    @Binding var note: String
    let send: () -> Void
    let more: () -> Void
    let discard: () -> Void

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
            TextField("What should change?", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(TypeScale.body)
                .foregroundStyle(Theme.onToast)
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit { if agentName != nil { send() } }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral.opacity(focused ? 0.5 : 0.2)))
                .accessibilityLabel("What should change in mark \(mark.number)")
            Text(goesWith)
                .font(TypeScale.small)
                .foregroundStyle(Theme.onToast.opacity(0.6))
            HStack(spacing: 8) {
                CTButton("Mark more", action: more)
                Spacer(minLength: 8)
                if let agentName {
                    CTButton(drafts > 1 ? "Send \(drafts) to \(agentName)" : "Send to \(agentName)", key: "↵", style: .coral, action: send)
                }
            }
        }
        .padding(12)
        .background(Theme.toast, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: Theme.toastShadow, radius: 18, y: 8)
        .environment(\.colorScheme, .dark)
        .onAppear { focused = true }
        // Esc: this mark goes, as × does.
        .onExitCommand(perform: discard)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mark \(mark.number), \(mark.title)")
    }

    /// "Goes with it: a picture, the element, its source line".
    private var goesWith: String {
        var parts = ["a picture"]
        if mark.kind == .element { parts.append("the element") }
        if mark.source != nil { parts.append("its source line") }
        return "Goes with it: " + parts.joined(separator: ", ")
    }
}

private struct PinBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 18, minHeight: 18)
            .background(Theme.coral, in: .capsule)
            .accessibilityHidden(true)
    }
}
