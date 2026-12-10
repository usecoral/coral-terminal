import CoralParts
import SwiftUI

/// Where the request box floats (Figma W2c, W4): beside what it was opened on, or centered where ⌘K opens with nothing
/// pointed at, and centered too once what it was beside leaves the screen. It sits over the columns and under the
/// trust layer, and it never dims anything: a click outside it doesn't close it, so a person can read the chat while
/// they type. Esc, a send, ⌘K, a dropdown or pick mode close it.
struct PartAskLayer: View {
    let ui: WorkspaceUI
    let actions: CoralActions
    let anchors: [PickTarget: PickAnchor]
    let proxy: GeometryProxy

    @State private var height: CGFloat = 140
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let ask = ui.partAsk {
                let anchor = ask.anchor.flatMap { anchors[$0] }.map { proxy[$0.bounds] }
                let place = PartAskPlacement.place(anchor: anchor, window: proxy.size, height: height, top: SearchPanel.top)
                PartAskBox(ui: ui, actions: actions, ask: ask)
                    .frame(width: place.width)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .offset(x: place.origin.x, y: place.origin.y)
                    .transition(transition(place.side))
                    .animation(Motion.standard, value: place)
            }
        }
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }

    /// From 0.96 with a fade, growing from the edge nearest what it is beside; Reduce Motion fades only.
    private func transition(_ side: PartAskPlacement.Side) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let edge: UnitPoint = switch side {
        case .leading: .trailing
        case .trailing: .leading
        case .over, .centered: .top
        }
        return .opacity.combined(with: .scale(scale: 0.96, anchor: edge))
    }
}

/// The request box (Figma W2c, W4, W5b): what it is about, the person's words, who gets them, and send. ↵ sends, ⇧↵
/// adds a line and Esc closes it (the window's keys, while its field has the keyboard).
struct PartAskBox: View {
    let ui: WorkspaceUI
    let actions: CoralActions
    let ask: PartAsk

    @FocusState private var fieldFocused: Bool
    @State private var sendHovering = false

    private var model: any WorkspaceReading { actions.workspace }

    /// The view's shown name; nil when nothing was pointed at.
    private var name: String? {
        if case .part(_, let name) = ask.target { return name }
        return nil
    }

    private var recipient: TabItem? { ask.toTab.flatMap { id in model.tabs.first { $0.id == id } } }

    private var canSend: Bool {
        !ask.sending && recipient != nil && !ask.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(name ?? "Make it yours")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.yoursText)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.yoursPill, in: Capsule())
                if name != nil {
                    Text("Change this")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 8)
                Text("esc")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
            .accessibilityHidden(true)
            TextField(name == nil ? "What do you want?" : "What should change?",
                      text: Binding(get: { ui.partAsk?.words ?? "" }, set: { ui.partAsk?.words = $0 }),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1...5)
                .focused($fieldFocused)
                .accessibilityLabel(name.map { "Change \($0)" } ?? "Make it yours")
            HStack(spacing: 8) {
                recipientMenu
                Spacer(minLength: 8)
                sendButton
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .contentShape(.rect)
        // A click on the card, off its controls, gives the field the keyboard back.
        .onTapGesture { fieldFocused = true }
        .floatingCard(cornerRadius: 16, hairline: Theme.popoverHairline, shadow: Theme.popoverShadow, shadowRadius: 18,
                      shadowY: 6)
        .accessibilityElement(children: .contain)
        .onAppear { fieldFocused = true }
        .onChange(of: ui.askFocusRequest) { fieldFocused = true }
        .onChange(of: fieldFocused, initial: true) { _, focused in ui.askFieldFocused = focused }
        .onDisappear { ui.askFieldFocused = false }
    }

    // MARK: Who gets it

    /// A native menu, so its arrows, type-ahead and VoiceOver come from the system: every agent tab of the project
    /// (the open one first named "this tab"), a check on the one picked, then New agent….
    private var recipientMenu: some View {
        let open = model.selectedTabID
        let label = recipient.map { "To \($0.agentName)" } ?? "Pick an agent"
        return Menu {
            ForEach(PartAsks.recipients(in: model)) { tab in
                Toggle(isOn: Binding(get: { ask.toTab == tab.id }, set: { _ in ui.setAskRecipient(tab.id) })) {
                    Text("\(tab.agentName)  ·  \(tab.id == open ? "this tab" : tab.title)")
                }
            }
            Divider()
            Button("New agent…") { ui.askNewAgent() }
        } label: {
            HStack(spacing: 6) {
                if let recipient { AgentGlyph(kind: recipient.kind, size: 12) }
                Text(label)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Icon(.arrowDown, .small, .medium)
                    .foregroundStyle(Theme.textTertiary)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.textStrong)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
            .contentShape(.rect(cornerRadius: 7))
            .animation(Motion.hover, value: label)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        // It went to the one shown when ↵ was pressed.
        .disabled(ask.sending)
        .accessibilityLabel(label)
    }

    // MARK: Send

    private var sendButton: some View {
        Button {
            Task { await ui.sendAsk() }
        } label: {
            ZStack {
                if ask.sending {
                    ProgressView()
                        .controlSize(.mini)
                        .transition(.opacity)
                } else {
                    Icon(.arrowUp, size: 15, lineWidth: 1.75)
                        .foregroundStyle(Theme.onYoursButton)
                        .transition(.opacity)
                }
            }
            .frame(width: 28, height: 28)
            .background(Theme.yoursButton.opacity(sendHovering && canSend ? 0.9 : 1), in: .circle)
            .contentShape(.circle)
            .animation(Motion.hover, value: ask.sending)
        }
        .buttonStyle(PressStyle())
        .disabled(!canSend)
        .opacity(canSend || ask.sending ? 1 : 0.4)
        .animation(Motion.hover, value: canSend)
        .onHover { over in withAnimation(Motion.hover) { sendHovering = over } }
        .tip(recipient == nil ? "Pick an agent first" : "Send", keys: "↵")
        .accessibilityLabel(recipient.map { "Send to \($0.agentName)" } ?? "Send")
    }
}
