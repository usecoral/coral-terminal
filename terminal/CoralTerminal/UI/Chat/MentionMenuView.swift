import SwiftUI

/// The `@` menu (Figma AC1, AM1, AM2): agents and files in their own sections, how many match, and the keys. A section
/// with nothing in it isn't there, so a word only files match looks as the menu always did.
struct MentionMenuView: View {
    let menu: MentionMenu
    let selection: Int
    let projectName: String?
    /// The agent of this chat, which reads the file or sends the message.
    let agentName: String
    let pick: (MentionMenu.Row) -> Void

    static let maxHeight: CGFloat = 380
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var order: [MentionMenu.Kind] { menu.sections.map(\.kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(menu.sections) { section in
                            if section.kind != order.first {
                                Rectangle()
                                    .fill(Theme.hairline(0.08))
                                    .frame(height: 1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .accessibilityHidden(true)
                            }
                            header(section)
                            rows(section)
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: Self.maxHeight)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: selection) { _, now in
                    let rows = menu.rows
                    guard rows.indices.contains(now) else { return }
                    proxy.scrollTo(rows[now].id)
                }
            }
            HStack(spacing: 16) {
                Text("↑↓ move")
                if menu.sections.count > 1 { Text("⌘↓ next section").transition(.opacity) }
                Text("↵ or Tab add")
                Text("esc close")
            }
            .font(TypeScale.small)
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Arrow keys move, Command Down goes to the next section, Return or Tab adds, Escape closes")
        }
        .padding(9)
        .floatingCard(cornerRadius: 14)
        // The sections trade places as one cross-fade, never row by row.
        .animation(reduceMotion ? Motion.hover : .easeOut(duration: 0.16), value: order)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(order == [.files] ? "Files" : order == [.agents] ? "Agents" : "Agents and files")
    }

    /// Agents found in other projects too are just "Agents": each row names its own project.
    private func title(_ section: MentionMenu.Section) -> String {
        let elsewhere = section.rows.contains { if case .agent(let row) = $0 { !row.candidate.here } else { false } }
        if elsewhere { return "Agents" }
        return "\(section.kind == .agents ? "Agents" : "Files") in \(projectName ?? "this project")"
    }

    private func header(_ section: MentionMenu.Section) -> some View {
        HStack {
            Text(title(section))
            Spacer(minLength: 8)
            if section.total > 0 {
                Text("\(section.matched) of \(section.total)")
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func rows(_ section: MentionMenu.Section) -> some View {
        if section.rows.isEmpty {
            Text("No file matches")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
        } else {
            let all = menu.rows
            let folder = section.rows.first { if case .file(let row) = $0 { row.entry.folder } else { false } }?.id
            ForEach(section.rows) { row in
                if row.id == folder {
                    Text("Folders")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                        .accessibilityAddTraits(.isHeader)
                }
                item(row, selected: all.indices.contains(selection) && all[selection].id == row.id)
                    .id(row.id)
            }
        }
    }

    @ViewBuilder
    private func item(_ row: MentionMenu.Row, selected: Bool) -> some View {
        switch row {
        case .file(let file): FileRowView(row: file, selected: selected, agentName: agentName) { pick(row) }
        case .agent(let agent): AgentRowView(row: agent, selected: selected) { pick(row) }
        case .allAgents(let count):
            MentionMenuLine(title: "Show all \(count)", selected: selected) { pick(row) }
        case .turnOn:
            MentionMenuLine(title: "Let agents message each other…", detail: "Off in Settings › Agents", selected: selected) { pick(row) }
        }
    }
}

extension MentionMenu.Row {
    /// What VoiceOver hears as the arrows reach it.
    var spoken: String {
        switch self {
        case .file(let row): row.entry.name + (row.entry.folder ? ", folder" : "") + (row.secret ? ", holds secrets" : "")
        case .agent(let row): row.spoken
        case .allAgents(let count): "Show all \(count) agents"
        case .turnOn: "Let agents message each other. Off in Settings, Agents"
        }
    }
}

extension MentionMenu.AgentRow {
    var spoken: String {
        let tab = candidate.tab
        return "\(tab.title), \(tab.shortName), \(tab.status.sectionTitle)" + (candidate.here ? "" : ", in \(candidate.project)")
    }
}

/// The look every row of the menu shares.
private struct MentionRowStyle: ViewModifier {
    let selected: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(Theme.overlay(selected ? 0.08 : hovering ? 0.05 : 0), in: .rect(cornerRadius: 8))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.10), lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 8))
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
            .animation(Motion.hover, value: selected)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct MentionMenuLine: View {
    let title: String
    var detail: String?
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textSecondary)
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textTertiary) }
            }
            .lineLimit(1)
            .modifier(MentionRowStyle(selected: selected))
        }
        .buttonStyle(.plain)
    }
}

/// An agent: its mark with the live ring, the tab's title, which agent and what it is doing, and when (Figma AM1).
private struct AgentRowView: View {
    let row: MentionMenu.AgentRow
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        let tab = row.candidate.tab
        Button(action: pick) {
            HStack(spacing: 10) {
                AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 20)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Text("\(tab.shortName) · \(tab.status.sectionTitle.lowercased())")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(row.candidate.here ? tab.time ?? "" : row.candidate.project)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .modifier(MentionRowStyle(selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.spoken)
    }

    /// The matched letters in coral.
    private var title: AttributedString {
        let hits = Set(row.hits)
        var text = AttributedString()
        for (i, c) in row.candidate.tab.title.enumerated() {
            var piece = AttributedString(String(c))
            piece.foregroundColor = hits.contains(i) ? Theme.coralText : Theme.textPrimary
            text += piece
        }
        return text
    }
}

private struct FileRowView: View {
    let row: FileMenu.Row
    let selected: Bool
    let agentName: String
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Icon(row.entry.folder ? .folder : .file, size: 15)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                    title
                    if !row.entry.parent.isEmpty {
                        Text(row.entry.parent)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer(minLength: 8)
                    if let changes = row.changes {
                        HStack(spacing: 6) {
                            Text("+\(changes.added)").foregroundStyle(AskStyle.diffAdded)
                            Text("−\(changes.removed)").foregroundStyle(AskStyle.diffRemoved)
                        }
                        .font(TypeScale.mono(11.5))
                        .fixedSize()
                    }
                }
                if row.secret {
                    Text("\(agentName) will read the secrets inside.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.coralText)
                        .padding(.leading, 26)
                }
            }
            .modifier(MentionRowStyle(selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
    }

    /// The name in the terminal's kind of type, the matched letters in coral.
    private var title: some View {
        let name = row.entry.name + (row.entry.folder ? "/" : "")
        let hits = Set(row.hits)
        var text = AttributedString()
        for (i, c) in name.enumerated() {
            var piece = AttributedString(String(c))
            piece.foregroundColor = hits.contains(i) ? Theme.coralText : Theme.textPrimary
            text += piece
        }
        return Text(text)
            .font(TypeScale.mono(13))
            .lineLimit(1)
            .fixedSize()
    }

    private var spoken: String {
        var words = row.entry.name + (row.entry.folder ? ", folder" : "")
        if !row.entry.parent.isEmpty { words += ", in \(row.entry.parent)" }
        if let changes = row.changes { words += ", \(changes.added) lines added, \(changes.removed) removed this turn" }
        if row.secret { words += ". \(agentName) will read the secrets inside" }
        return words
    }
}
