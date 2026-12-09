import AppKit
import SwiftUI

/// ST4 Saved prompts: every saved prompt with where it works and how often it's used; Edit and Delete on hover or
/// keyboard focus; New prompt; whether the `/` menu lists the agent's own commands; where they're kept.
struct SavedPromptsPage: View {
    @Bindable var model: SavedPromptsModel = .shared

    @State private var query = ""
    @State private var draft: SavePromptDraft?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsPageView(page: .savedPrompts) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Icon(.search, .small, .medium)
                        .foregroundStyle(Theme.textTertiary)
                    TextField("Search prompts", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .accessibilityLabel("Search prompts")
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
                CTButton("New prompt", style: .coral) { draft = SavePromptDraft(text: "") }
            }
            if !shown.isEmpty || !query.isEmpty {
                SettingsBox {
                    if shown.isEmpty {
                        SettingsRow(id: "savedPrompts.none", label: "Nothing matches", detail: nil) { EmptyView() }
                    }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, prompt in
                        if index > 0 { SettingsDivider() }
                        PromptListRow(prompt: prompt,
                                      edit: { draft = SavePromptDraft(text: prompt.text, existing: prompt) },
                                      delete: { delete(prompt) })
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : Motion.standard, value: shown.map(\.id))
            } else {
                SettingsBox {
                    SettingsRow(id: "savedPrompts.empty", label: "No saved prompts yet",
                                detail: "Hover over a message you sent and click its bookmark.") { EmptyView() }
                }
            }
            SettingsBox {
                SettingsToggleRow(id: "savedPrompts.agentCommands",
                                  isOn: settingsAnimated($model.showAgentCommands, reduceMotion: reduceMotion))
                SettingsDivider()
                SettingsRow("savedPrompts.storage") {
                    CTButton("Show in Finder") { PrivacyActions.showInFinder() }
                }
            }
            if let error = model.lastError {
                Text(error)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.failure)
                    .transition(.opacity)
            }
        }
        .trustSheet(item: $draft) { draft in
            SavePromptSheet(draft: draft, model: model) { self.draft = nil }
        }
        .onAppear { model.reload() }
    }

    private var shown: [SavedPromptRecord] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return model.prompts }
        return model.prompts.filter {
            $0.name.lowercased().contains(q) || $0.word.contains(q) || $0.text.lowercased().contains(q)
        }
    }

    private func delete(_ prompt: SavedPromptRecord) {
        withAnimation(reduceMotion ? nil : Motion.standard) { model.delete(prompt.id) }
    }
}

/// One saved prompt: bookmark, name, `/word`, where it works and its uses. Edit and Delete show on hover, and
/// whenever either has the keyboard.
private struct PromptListRow: View {
    let prompt: SavedPromptRecord
    let edit: () -> Void
    let delete: () -> Void

    @State private var hovering = false
    /// 0 Edit, 1 Delete: the one with the keyboard.
    @FocusState private var focus: Int?

    var body: some View {
        HStack(spacing: 12) {
            Icon(.bookmark, size: 16)
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                Text(prompt.name)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text("/\(prompt.word)")
                    .font(TypeScale.mono(11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(prompt.project == nil ? "Every project" : (prompt.projectName ?? "One project"))
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Text(prompt.uses == 0 ? "new" : prompt.uses == 1 ? "1 use" : "\(prompt.uses) uses")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
            HStack(spacing: 6) {
                CTButton("Edit", action: edit)
                    .focused($focus, equals: 0)
                    .accessibilityLabel("Edit \(prompt.name)")
                CTButton("Delete", style: .destructive, action: delete)
                    .focused($focus, equals: 1)
                    .accessibilityLabel("Delete \(prompt.name)")
            }
            .opacity(hovering || focus != nil ? 1 : 0)
            // Hidden buttons take no clicks; the keyboard still reaches them, and they show when it does.
            .allowsHitTesting(hovering || focus != nil)
            .animation(Motion.hover, value: hovering || focus != nil)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
        .background(Theme.overlay(hovering ? 0.03 : 0))
        .contentShape(.rect)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(prompt.name), slash \(prompt.word)")
    }
}
