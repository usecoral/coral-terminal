import SwiftUI

/// The card on a command the agent asked for (Figma AC1 to AC3): whose ask it is, the whole command as Run types it,
/// what it destroys when it does (AC2), then Run, Paste (⌘ click) and Copy. Run is never the quick way: it is a click
/// on its row, waits for an empty prompt (AC3), and on a command that throws work away comes after Paste as "Run
/// anyway".
struct AskedCommandCard: View {
    let command: AskedCommand
    let surface: SurfaceView

    static let width: CGFloat = 384

    /// How tall the card will be, for placing it before it is measured: the head, the command's lines (at most
    /// the scroll's 160), each warning, three rows and a foot.
    static func estimatedHeight(_ command: AskedCommand) -> CGFloat {
        let perLine = max(1, Int((width - 44) / 7.3))
        let lines = (command.text.count + perLine - 1) / perLine
        let text = min(160, CGFloat(lines) * 17 + 16)
        let warnings = CGFloat((command.danger != nil ? 1 : 0) + (command.hadHidden ? 1 : 0)) * 26
        return 12 + 24 + text + 4 + warnings + 3 * 28 + 26
    }

    /// Read when the card shows and once a second while it does (a turn ends, a draft is sent); Run reads it again
    /// right before it types.
    @State private var state: AskedCommandRunState
    let agent: String
    let ran: Bool

    init(command: AskedCommand, surface: SurfaceView) {
        self.command = command
        self.surface = surface
        _state = State(initialValue: surface.commandRunState)
        agent = surface.commandAgentName
        ran = surface.links.ranAt(command) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(agent) asked you to run")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            // All of it, never cut short: a long one scrolls. Isolated left to right, so letters of a right-to-left
            // script inside can't reorder what shows.
            ScrollView(.vertical) {
                Text("\u{2066}" + command.text + "\u{2069}")
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    // No selecting: a copy of the drawn text would carry the isolate marks. Copy command copies it clean.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 6))
            .padding(.bottom, 4)
            if let danger = command.danger {
                warning("\(danger) No undo.")
            }
            if command.hadHidden {
                warning("Had hidden characters. Coral took them out.")
            }
            ForEach(actions, id: \.title) { action in
                AskedCommandCardRow(action: action, lit: lit(action), off: action.kind == .runCommand && state != .ready,
                               side: action.kind == .runCommand ? reason : nil) {
                    surface.links.overCard = false
                    surface.setHovered(nil)
                    TerminalLinkActions.run(action.kind, link: .command(command), from: surface)
                }
            }
            if let foot {
                Text(foot)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
            }
        }
        .padding(6)
        .frame(width: Self.width, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
        .shadow(color: Theme.cardShadow, radius: 14, y: 6)
        .onHover { over in surface.links.overCard = over }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let now = surface.commandRunState
                if now != state { withAnimation(Motion.hover) { state = now } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }

    /// Run only where Coral can type into the agent; Paste and Copy everywhere.
    private var actions: [TerminalLinkActions.Action] {
        TerminalLinkActions.commandActions(command, agent: agent, ran: ran)
            .filter { $0.kind != .runCommand || state != .unavailable }
    }

    /// The row a glance goes to: Run when it can go and destroys nothing, else Paste.
    private func lit(_ action: TerminalLinkActions.Action) -> Bool {
        let runLit = state == .ready && command.danger == nil
        return action.kind == (runLit ? .runCommand : .pasteCommand)
    }

    /// Why Run waits, beside it.
    private var reason: String? {
        switch state {
        case .draft: "draft in the prompt"
        case .working: "\(agent) is busy"
        case .ready, .unavailable: nil
        }
    }

    private var foot: String? {
        switch state {
        case .draft: "Send or clear your draft to run it."
        case .ready where command.danger == nil: ran ? "Ran before. \(agent) sees the output." : "\(agent) sees the output."
        default: nil
        }
    }

    private func warning(_ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Icon(.alert, .caption)
        }
        .font(TypeScale.caption.weight(.medium))
        .foregroundStyle(Theme.failure)
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
    }

    /// VoiceOver reads the ask, the command and its warning before the rows.
    private var spoken: String {
        var words = "\(agent) asked you to run \(command.text)."
        if let danger = command.danger { words += " Warning: \(danger) No undo." }
        if command.hadHidden { words += " It had hidden characters, taken out." }
        return words
    }
}

private struct AskedCommandCardRow: View {
    let action: TerminalLinkActions.Action
    /// The row a glance goes to: coral words on a faint wash.
    let lit: Bool
    /// Run while the prompt isn't ready: dimmed, and a click does nothing.
    let off: Bool
    let side: String?
    let run: () -> Void
    @State private var hovering = false

    private var color: Color {
        if action.kind == .runCommand, action.title == "Run anyway" { return Theme.failure }
        return lit ? Theme.coralText : Theme.textPrimary
    }

    var body: some View {
        Button(action: run) {
            HStack(spacing: 12) {
                Text(action.title)
                    .font(TypeScale.chip)
                    .foregroundStyle(color)
                Spacer(minLength: 8)
                if let side {
                    Text(side)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                }
                if action.primary { Keycap("⌘ click") }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(hovering && !off ? Theme.overlay(lit ? 0.10 : 0.07) : lit ? Theme.overlay(0.06) : .clear,
                        in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(off)
        .opacity(off ? 0.45 : 1)
        .onHover { over in
            withAnimation(Motion.hover) { hovering = over }
            guard !off else { return }
            if over { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        // Run can turn on or off under the pointer (the prompt empties, a turn starts): the hand follows.
        .onChange(of: off) { _, off in
            guard hovering else { return }
            if off { NSCursor.pop() } else { NSCursor.pointingHand.push() }
        }
        .onDisappear { if hovering, !off { NSCursor.pop() } }
        .accessibilityHint(side ?? "")
    }
}
