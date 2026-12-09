import SwiftUI

/// Settings › Saved commands (T2.14): every saved command with where it shows, its alias and uses; Delete on hover;
/// the offer switch; where aliases work. New and Edit live in the Commands pane (View › Commands, ⇧⌘R ⌘N).
struct SavedCommandsPage: View {
    @Bindable var store: SavedCommandsStore = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsPageView(page: .savedCommands) {
            SettingsBox {
                if store.all.isEmpty {
                    SettingsRow(id: "savedCommands.empty", label: "No saved commands yet",
                                detail: "Right-click a command in a Terminal tab, or open View › Commands.") { EmptyView() }
                }
                ForEach(Array(store.all.enumerated()), id: \.element.id) { index, command in
                    if index > 0 { SettingsDivider() }
                    CommandSettingsRow(command: command) {
                        withAnimation(reduceMotion ? nil : Motion.standard) { store.delete(command.id) }
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : Motion.standard, value: store.all.map(\.id))
            SettingsBox {
                SettingsToggleRow(id: "savedCommands.offer", isOn: settingsAnimated($store.offerOn, reduceMotion: reduceMotion))
                SettingsDivider()
                SettingsRow("savedCommands.aliases") { EmptyView() }
                SettingsDivider()
                SettingsRow("savedCommands.storage") { EmptyView() }
            }
        }
        .onAppear { store.loadIfNeeded() }
    }
}

private struct CommandSettingsRow: View {
    let command: SavedCommandRecord
    let delete: () -> Void

    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(command.name).font(TypeScale.body).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    if let alias = command.alias { AliasChip(alias: alias) }
                }
                Text(command.command).font(TypeScale.mono(11.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(command.project == nil ? "Everywhere" : (command.projectName ?? "One project"))
                .font(TypeScale.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            Text(command.uses == 0 ? "new" : command.uses == 1 ? "1 run" : "\(command.uses) runs")
                .font(TypeScale.caption).foregroundStyle(Theme.textTertiary).fixedSize()
            CTButton("Delete", style: .destructive, action: delete)
                .focused($focused)
                .accessibilityLabel("Delete \(command.name)")
                .opacity(hovering || focused ? 1 : 0)
                .allowsHitTesting(hovering || focused)
                .animation(Motion.hover, value: hovering || focused)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
        .background(Theme.overlay(hovering ? 0.03 : 0))
        .contentShape(.rect)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel([command.name, command.alias.map { "alias \($0)" }, command.command,
                             command.project == nil ? "everywhere" : command.projectName].compactMap { $0 }.joined(separator: ", "))
    }
}
