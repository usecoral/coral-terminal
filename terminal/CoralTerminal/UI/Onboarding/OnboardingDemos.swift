import SwiftUI

/// The right half of a step: a live demo on a soft panel (Figma "3 · Onboarding", "Live demo").
struct DemoPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.overlay(0.035), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
    }
}

/// A small Coral window with one agent tab: its mark in the status ring, its name and project, something on the
/// header's right, and a body.
struct DemoTab<Trailing: View, Body: View>: View {
    let kind: AgentKind
    var status: AgentStatus = .working
    let title: String
    let project: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Body

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AgentMark(kind: kind, status: status, size: 22)
                    .id(kind)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.interpolate)
                    Text(project)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 8)
                trailing
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            Rectangle().fill(Theme.cardHairline).frame(height: 1)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Theme.canvas, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
        .clipShape(.rect(cornerRadius: 10))
        .shadow(color: Theme.cardShadow.opacity(0.5), radius: 10, y: 4)
    }

    /// "Claude", "Codex": a new tab's name.
    static func tabName(_ kind: AgentKind) -> String {
        kind == .claudeCode ? "Claude" : kind.displayName
    }
}

/// A line typed a character at a time, as a shell echoes it; typed again whenever `text` changes. With Reduce
/// Motion it is simply there.
struct TypedLine: View {
    let text: String
    var font: Font = .system(size: 11, design: .monospaced)
    var color: Color = Theme.textSecondary
    /// Seconds per character.
    var pace: Double = 0.03

    @State private var shown = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(String(text.prefix(shown)))
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .accessibilityLabel(text)
            .task(id: text) {
                if reduceMotion {
                    shown = text.count
                    return
                }
                shown = 0
                for i in 1...max(text.count, 1) {
                    try? await Task.sleep(for: .seconds(pace))
                    if Task.isCancelled { return }
                    shown = i
                }
            }
    }
}

/// The terminal's prompt line with a blinking coral block cursor.
struct DemoPrompt: View {
    @State private var on = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            Text(">")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textTertiary)
            RoundedRectangle(cornerRadius: 1)
                .fill(Theme.coral)
                .frame(width: 7, height: 14)
                .opacity(on ? 1 : 0.15)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.12), lineWidth: 1))
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(0.55))
                withAnimation(.easeInOut(duration: 0.12)) { on.toggle() }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: How agents talk to you

/// The tab header's Chat | Terminal switch as it is (`FaceSwitch`), live here: the thumb slides to the pick.
struct DemoFaceSwitch: View {
    let face: TabFace
    let select: (TabFace) -> Void
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 2) {
            segment("Chat", .chat, key: nil)
            segment("Terminal", .terminal, key: "⌘E")
        }
        .padding(3)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
    }

    private func segment(_ title: String, _ value: TabFace, key: String?) -> some View {
        let on = face == value
        return Button { select(value) } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: on ? .semibold : .medium))
                    .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                if let key { Keycap(key) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background {
                if on {
                    SelectedBackground(cornerRadius: 7)
                        .matchedGeometryEffect(id: "thumb", in: thumb)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The same small task in Coral's Chat: your message, the agent's reply with its change as a card, the composer.
struct DemoChat: View {
    let kind: AgentKind

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Spacer()
                Text("Add an index to users.email")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.overlay(0.08), in: .rect(cornerRadius: 10))
            }
            HStack(spacing: 6) {
                AgentIcon(kind: kind, size: 14)
                Text(DemoTab<EmptyView, EmptyView>.tabName(kind))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
            Text("Ran 2 commands · edited 1 file")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textTertiary)
            HStack {
                Text("migrations/0015_users_email.sql")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text("+3").font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.diffAdded)
                Text("−0").font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.diffRemoved)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            Text("Done. Index added, 48 tests pass.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 0)
            HStack {
                Text("Tell \(DemoTab<EmptyView, EmptyView>.tabName(kind))\u{2026}")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Icon(.arrowUp, size: 11, lineWidth: 2.2)
                    .foregroundStyle(Theme.onCoral)
                    .frame(width: 20, height: 20)
                    .background(Theme.coral, in: .circle)
            }
            .padding(.leading, 12)
            .padding(.trailing, 5)
            .frame(height: 30)
            .background(Theme.overlay(0.05), in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        }
        .padding(12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Chat: your message, the agent's reply and its change as a card")
    }
}

/// The same task on the agent's own screen.
struct DemoTerminal: View {
    private static let lines: [(String, Kind)] = [
        ("> Add an index to users.email", .prompt),
        ("● Read(db/schema.sql)", .step),
        ("● Update(migrations/0015_users_email.sql)", .step),
        ("  + CREATE INDEX users_email_idx", .added),
        ("    ON users (email);", .added),
        ("● Bash(npm test)", .step),
        ("  ⎿ 48 passed", .ok),
    ]

    enum Kind { case prompt, step, added, ok }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(Self.lines.enumerated()), id: \.offset) { _, line in
                    lineView(line.0, line.1)
                }
            }
            Spacer(minLength: 8)
            DemoPrompt()
        }
        .padding(12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terminal: the agent's own screen")
    }

    @ViewBuilder
    private func lineView(_ text: String, _ kind: Kind) -> some View {
        let font = Font.system(size: 10.5, design: .monospaced)
        switch kind {
        case .step:
            (Text("●").foregroundStyle(Theme.coral) + Text(text.dropFirst()).foregroundStyle(Theme.textSecondary))
                .font(font)
        case .added:
            Text(text)
                .font(font)
                .foregroundStyle(Theme.diffAdded)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.diffAddedFill)
        case .ok:
            Text(text).font(font).foregroundStyle(Theme.diffAdded)
        case .prompt:
            Text(text).font(font).foregroundStyle(Theme.textPrimary)
        }
    }
}

// MARK: See which agent needs you

/// Three tabs living a turn, on a loop (Figma 3.3): Claude 1 works, Codex flips to needs you and its card rises,
/// the card is answered and Codex works again, Claude 2 finishes with a green ring. With Reduce Motion it holds the
/// moment the card shows.
struct DemoStatus: View {
    @State private var beat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Row: Identifiable {
        let id: String
        let kind: AgentKind
        let project: String
    }

    private static let rows = [
        Row(id: "Claude 1", kind: .claudeCode, project: "core-api"),
        Row(id: "Codex 1", kind: .codex, project: "web-app"),
        Row(id: "Claude 2", kind: .claudeCode, project: "data-pipeline"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.rows) { row in
                HStack(spacing: 10) {
                    AgentMark(kind: row.kind, status: status(row.id), size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(PreviewPolicy.agentWord(row.id)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                            Text(row.project).font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary)
                        }
                        Text(line(row.id))
                            .font(.system(size: 10.5))
                            .foregroundStyle(status(row.id) == .needsYou ? Theme.needsText : Theme.textSecondary)
                            .contentTransition(.opacity)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(status(row.id) == .needsYou ? Theme.needs.opacity(0.08) : Theme.overlay(0.03),
                            in: .rect(cornerRadius: 9))
            }
            Spacer(minLength: 6)
            if beat == 1 || beat == 2 {
                askCard
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(14)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.status, value: beat)
        .task {
            guard !reduceMotion else { return }
            // 0 all work · 1 Codex asks · 2 answered · 3 Claude 2 done · back to 0.
            let holds: [Double] = [1.6, 2.2, 1.0, 2.0]
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(holds[beat]))
                if Task.isCancelled { return }
                beat = (beat + 1) % holds.count
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tabs show working, done and needs you; an ask comes as a card you answer.")
    }

    private func status(_ id: String) -> AgentStatus {
        switch id {
        case "Codex 1": beat == 1 ? .needsYou : .working
        case "Claude 2": beat == 3 ? .done : .working
        default: .working
        }
    }

    private func line(_ id: String) -> String {
        switch id {
        case "Codex 1": beat == 1 ? "Wants to run a command" : beat == 2 ? "Allowed · running tests" : "Fixing the flaky test…"
        case "Claude 2": beat == 3 ? "Done · 3 files changed" : "Writing the report…"
        default: "Writing migrations…"
        }
    }

    private var askCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Codex wants to run")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("$ npm test -- --watch=false")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 6))
            HStack(spacing: 6) {
                Spacer()
                pill("Deny", coral: false)
                pill(beat == 2 ? "Allowed" : "Allow once", coral: true)
                    .scaleEffect(beat == 2 && !reduceMotion ? 0.96 : 1)
            }
        }
        .padding(12)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.needs.opacity(0.45), lineWidth: 1))
        .shadow(color: Theme.cardShadow.opacity(0.6), radius: 8, y: 3)
    }

    private func pill(_ title: String, coral: Bool) -> some View {
        HStack(spacing: 4) {
            if coral, beat == 2 {
                Icon(.tick, size: 10, lineWidth: 2.4)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            Text(title).font(.system(size: 11, weight: .semibold)).contentTransition(.interpolate)
        }
        .foregroundStyle(coral ? Theme.onCoral : Theme.textStrong)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(coral ? Theme.coral : Theme.overlay(0.06), in: .rect(cornerRadius: 7))
    }
}

// MARK: You're set

/// A key drawn big (Figma CT/Keycap), pressed down once when `pressed` turns on.
struct BigKeycap: View {
    let label: String
    var pressed = false

    var body: some View {
        Text(label)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(Theme.textPrimary)
            .frame(width: 52, height: 52)
            .background {
                RoundedRectangle(cornerRadius: 11)
                    .fill(LinearGradient(colors: [Theme.overlay(0.10), Theme.overlay(0.05)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: Theme.cardShadow.opacity(pressed ? 0.2 : 0.6), radius: pressed ? 1 : 3, y: pressed ? 0.5 : 2.5)
            }
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.hairline(0.10), lineWidth: 1))
            .scaleEffect(pressed ? 0.93 : 1)
            .offset(y: pressed ? 2 : 0)
            .accessibilityHidden(true)
    }

    /// "⌘N" → ["⌘", "N"]; "⇧⌘K" → ["⇧", "⌘", "K"].
    static func caps(_ shown: String) -> [String] {
        let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
        var out: [String] = []
        var rest = Substring(shown)
        while let first = rest.first, modifiers.contains(first) {
            out.append(String(first))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { out.append(String(rest)) }
        return out
    }
}
