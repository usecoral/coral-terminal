import SwiftUI

/// SP1: the `/` menu over the message box. Saved prompts first, then "Save last message as a prompt", then the
/// agent's own commands. Typing after the slash filters both lists.
enum SlashMenu {
    enum Row: Identifiable, Equatable {
        case prompt(SavedPromptRecord)
        case saveLast
        case command(AgentCommand)

        var id: String {
            switch self {
            case .prompt(let p): "p:\(p.id)"
            case .saveLast: "save-last"
            case .command(let c): "c:\(c.word)"
            }
        }

        /// What VoiceOver says for the row.
        var spoken: String {
            switch self {
            case .prompt(let p): "\(p.name), saved prompt, slash \(p.word)"
            case .saveLast: "Save last message as a prompt"
            case .command(let c): "\(c.label), slash \(c.word), \(c.trailing)"
            }
        }
    }

    /// The words typed after the slash while the menu should show: the box holds only "/" and a word, no space or
    /// new line. Nil otherwise.
    static func query(for text: String) -> String? {
        guard text.hasPrefix("/"), text.count <= 65 else { return nil }
        let rest = text.dropFirst()
        guard !rest.contains(where: { $0.isWhitespace || $0 == "/" }) else { return nil }
        return String(rest)
    }

    /// The rows for `query`, in order. Each list keeps its own order; a `/` word that starts with the query
    /// comes before a name or text that only contains it.
    static func rows(query: String, prompts: [SavedPromptRecord], commands: [AgentCommand],
                     canSaveLast: Bool) -> [Row] {
        let q = query.lowercased()
        let matchedPrompts: [SavedPromptRecord]
        let matchedCommands: [AgentCommand]
        if q.isEmpty {
            matchedPrompts = prompts
            matchedCommands = commands
        } else {
            matchedPrompts = rank(prompts, q, word: \.word, words: { [$0.name, $0.text] })
            matchedCommands = rank(commands, q, word: \.word, words: { [$0.label] })
        }
        var rows = matchedPrompts.map(Row.prompt)
        if canSaveLast, q.isEmpty || "save last message as a prompt".contains(q) { rows.append(.saveLast) }
        rows += matchedCommands.map(Row.command)
        return rows
    }

    private static func rank<T>(_ items: [T], _ q: String, word: KeyPath<T, String>,
                                words: (T) -> [String]) -> [T] {
        let starts = items.filter { $0[keyPath: word].lowercased().hasPrefix(q) }
        let contains = items.filter { item in
            !item[keyPath: word].lowercased().hasPrefix(q)
                && (item[keyPath: word].lowercased().contains(q) || words(item).contains { $0.lowercased().contains(q) })
        }
        return starts + contains
    }
}

/// The menu itself: a card the composer's width, rising out of the box. Rows are buttons; the box keeps the
/// keyboard (↑ ↓ move, ↵ puts in the box, ⌘↵ sends now, Esc closes).
struct SlashMenuView: View {
    let rows: [SlashMenu.Row]
    let selection: Int
    let agent: AgentKind
    let projectName: String?
    let pick: (SlashMenu.Row, _ send: Bool) -> Void
    let edit: () -> Void

    static let maxHeight: CGFloat = 360

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text("Nothing matches")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                    .accessibilityAddTraits(.isStaticText)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 2) {
                            sections
                        }
                    }
                    .scrollIndicators(.automatic)
                    .frame(maxHeight: Self.maxHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: selection) { _, now in
                        guard rows.indices.contains(now) else { return }
                        proxy.scrollTo(rows[now].id)
                    }
                }
            }
            footer
        }
        .padding(9)
        .floatingCard(cornerRadius: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Prompts and commands")
    }

    @ViewBuilder
    private var sections: some View {
        let promptRows = rows.filter { if case .command = $0 { false } else { true } }
        let commandRows = rows.filter { if case .command = $0 { true } else { false } }
        if !promptRows.isEmpty {
            SlashSectionHeader(title: "Saved prompts", edit: edit)
            ForEach(promptRows) { row in item(row) }
        }
        if !commandRows.isEmpty {
            if !promptRows.isEmpty {
                Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
                    .padding(.vertical, 2)
                    .accessibilityHidden(true)
            }
            SlashSectionHeader(title: "\(agent.displayName) commands", edit: nil)
            ForEach(commandRows) { row in item(row) }
        }
    }

    private func item(_ row: SlashMenu.Row) -> some View {
        let index = rows.firstIndex(of: row) ?? 0
        return SlashRowView(row: row, selected: index == selection, agent: agent, projectName: projectName,
                            pick: { send in pick(row, send) })
            .id(row.id)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Text("↑↓ move")
            Text("↵ put in the box")
            Text("⌘↵ send now")
            Text("esc close")
        }
        .font(TypeScale.small)
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Arrow keys move, Return puts it in the box, Command Return sends now, Escape closes")
    }
}

private struct SlashSectionHeader: View {
    let title: String
    let edit: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let edit {
                Button(action: edit) {
                    Text("Edit")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { over in withAnimation(Motion.hover) { hovering = over } }
                .accessibilityLabel("Edit saved prompts")
                .accessibilityHint("Opens Settings")
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

private struct SlashRowView: View {
    let row: SlashMenu.Row
    let selected: Bool
    let agent: AgentKind
    let projectName: String?
    let pick: (_ send: Bool) -> Void

    @State private var hovering = false

    var body: some View {
        Button { pick(NSEvent.modifierFlags.contains(.command)) } label: {
            HStack(alignment: .center, spacing: 10) {
                leading.frame(width: 16, height: 16)
                content
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
                if selected, case .prompt = row {
                    Keycap("↵")
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, isPrompt ? 7 : 7)
            .frame(minHeight: isPrompt ? 46 : 30)
            .background(Theme.overlay(selected ? 0.08 : hovering ? 0.05 : 0), in: .rect(cornerRadius: 8))
            .overlay {
                // The keyboard's row is outlined too, not only washed.
                if selected {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.10), lineWidth: 1)
                }
            }
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.hover, value: selected)
        .accessibilityLabel(row.spoken)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var isPrompt: Bool { if case .prompt = row { true } else { false } }

    @ViewBuilder
    private var leading: some View {
        switch row {
        case .prompt:
            Icon(.bookmark, size: 16)
                .foregroundStyle(selected ? Theme.coralText : Theme.textSecondary)
        case .saveLast:
            Icon(.plus, size: 16)
                .foregroundStyle(Theme.textSecondary)
        case .command:
            AgentGlyph(kind: agent, size: 12)
                .frame(width: 16, height: 16)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch row {
        case .prompt(let p):
            VStack(alignment: .leading, spacing: 2) {
                titleLine(p.name, word: p.word)
                Text(p.text.replacingOccurrences(of: "\n", with: " "))
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        case .saveLast:
            Text("Save last message as a prompt")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
        case .command(let c):
            titleLine(c.label, word: c.word)
        }
    }

    private func titleLine(_ title: String, word: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Text("/\(word)")
                .font(TypeScale.mono(11.5))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
    }

    private var trailing: String? {
        switch row {
        case .prompt(let p): p.project == nil ? "Every project" : (p.projectName ?? projectName ?? "This project")
        case .saveLast: nil
        case .command(let c): c.trailing
        }
    }
}
