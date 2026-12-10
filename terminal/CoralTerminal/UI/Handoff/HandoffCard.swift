import CoralHistory
import CoralKit
import SwiftUI

/// Handoff ready (HO2): the agent's note at the end of Chat, over the message box, where ask cards live. One title,
/// the note (folded after 8 lines), one line about the history, then Continue in, Edit note (E), Not now (esc) and
/// Start new session (↩). It rises out of the bar like an ask card.
struct HandoffCard: View {
    let tab: TabItem
    let entry: TerminalHandoffs.Entry
    let handoffs: TerminalHandoffs
    /// The agents installed on this Mac that a hand off can start, the tab's own first.
    let kinds: [AgentKind]

    @State private var draft = ""
    @State private var unfolded = false
    @FocusState private var editorFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let foldedLines = 8

    var body: some View {
        let note = entry.note ?? ""
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(Theme.coral).frame(width: 7, height: 7)
                Text((entry.noteIsFallback ? "Handoff ready · no note written" : "Handoff ready")
                     + (target.map { " · to \($0.name)" } ?? ""))
                    .font(TypeScale.button)
                    .foregroundStyle(Theme.textPrimary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if entry.editing {
                TextEditor(text: $draft)
                    .font(TypeScale.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 120, maxHeight: 260)
                    .padding(8)
                    .background(Theme.overlay(0.04), in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.10), lineWidth: 1))
                    .focused($editorFocused)
                    .onAppear {
                        draft = note
                        editorFocused = true
                    }
                    .accessibilityLabel("Handoff note")
            } else {
                noteView(note)
            }

            Text("The new session also gets this whole conversation, to search when the note leaves something out.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            actions
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(Theme.card, in: .rect(cornerRadius: AskStyle.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: AskStyle.cardRadius).strokeBorder(Theme.coralHairline, lineWidth: 1))
        .shadow(color: Theme.cardShadow, radius: 18, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Handoff ready")
    }

    private func noteView(_ note: String) -> some View {
        let lines = note.split(separator: "\n", omittingEmptySubsequences: false).count
        let long = lines > Self.foldedLines
        return VStack(alignment: .leading, spacing: 6) {
            ReplyBlocks(blocks: ReplyBlock.make(note))
                .frame(maxHeight: long && !unfolded ? CGFloat(Self.foldedLines) * 22 : nil, alignment: .top)
                .clipped()
                .textSelection(.enabled)
            if long {
                Button(unfolded ? "Show less" : "Read all") {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard) { unfolded.toggle() }
                }
                .buttonStyle(.plain)
                .font(TypeScale.chip)
                .foregroundStyle(Theme.coralText)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Note: \(note)")
    }

    /// The project a drop sends the new session to; nil: under the old tab.
    private var target: Project? {
        entry.project.flatMap { id in handoffs.actions.workspace.projects.first { $0.id == id } }
    }

    @ViewBuilder
    private var actions: some View {
        let starting = entry.stage == .starting
        HStack(spacing: 8) {
            if entry.editing {
                Spacer(minLength: 0)
                CTButton("Cancel", key: "esc") { handoffs.endEdit(tab.id, note: nil) }
                CTButton("Save note", key: "⌘↵", style: .primary) { handoffs.endEdit(tab.id, note: draft) }
                    .keyboardShortcut(.return, modifiers: .command)
            } else {
                Text("Continue in")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                Menu {
                    ForEach(kinds, id: \.self) { option in
                        Button(option.displayName) { handoffs.choose(option, for: tab.id) }
                    }
                } label: {
                    Text(entry.kind.displayName)
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.textStrong)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(starting || kinds.count < 2)
                .accessibilityLabel("Continue in \(entry.kind.displayName)")
                if let target, let folder = target.folder {
                    // Dropped on another project (Figma AG5): the new session starts in its folder.
                    HStack(spacing: 5) {
                        Circle().fill(Color(rgb: target.color)).frame(width: 6, height: 6)
                        Text(Project.shownPath(folder))
                            .font(TypeScale.chip)
                            .foregroundStyle(Theme.textStrong)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.overlay(0.05), in: .rect(cornerRadius: 6))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("in \(target.name)")
                }
                Spacer(minLength: 0)
                CTButton("Not now", key: "esc") { handoffs.cancel(tab.id) }
                    .disabled(starting)
                CTButton("Edit note", key: "E") { handoffs.beginEdit(tab.id) }
                    .disabled(starting)
                CTButton(starting ? "Starting…" : target.map { "Start in \($0.name)" } ?? "Start new session", key: "↵",
                         style: .coral) {
                    Task { await handoffs.start(tab.id) }
                }
                .disabled(starting)
            }
        }
    }
}

/// Coral's note request in the old tab's Chat (HO1): one quiet line instead of the whole request text.
struct HandoffRequestLine: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.coral).frame(width: 6, height: 6)
            Text("Coral asked for a handoff note")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}

/// The new tab's first message (HO3): "Hand off · 9:40" over a short bubble, then two chips that open the note and the
/// earlier conversation on the right.
struct HandoffStartBubble: View {
    let entry: ConversationEntry
    let files: (history: String, note: String)
    @Environment(\.codeActions) private var actions

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 6,
                                           topTrailingRadius: 16)
        VStack(alignment: .trailing, spacing: 6) {
            Text(entry.at.map { "Hand off · \(PromptBubble.time($0))" } ?? "Hand off")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
            Text("Continue the work from this handoff note.")
                .font(TypeScale.prompt)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Theme.overlay(0.08), in: shape)
                .overlay(shape.strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            HStack(spacing: 6) {
                chip("Handoff note", path: files.note)
                chip("Earlier conversation", path: files.history)
            }
        }
        .padding(.leading, 64)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func chip(_ title: String, path: String) -> some View {
        let shown = actions?.isFileShown(path) ?? false
        return Button {
            actions?.showFile(path)
        } label: {
            HStack(spacing: 6) {
                Icon(.file, size: 12).foregroundStyle(Theme.textTertiary)
                Text(title)
                    .font(TypeScale.chip)
                    .foregroundStyle(shown ? Theme.coralText : Theme.textSecondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Theme.overlay(shown ? 0.09 : 0.04), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .tip(shown ? "Showing on the right" : "Show on the right")
        .accessibilityLabel("\(title), show on the right")
    }
}
