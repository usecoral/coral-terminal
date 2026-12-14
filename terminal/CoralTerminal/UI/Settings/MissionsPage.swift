import SwiftUI

#if MISSIONS
/// Settings › Missions (missions-plan.md MS3.6, Figma M6): the switch first, then how much Coral does on its own, its
/// limits, and what always asks you (read-only). With the switch off, the sections below dim and don't take input.
/// Every choice here reaches missions proposed after it; a running mission keeps what it started with.
struct MissionsPage: View {
    @Bindable private var settings = TerminalSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var modesFocused: Bool

    nonisolated static let landRow = "missions.always.land"
    nonisolated static let vendorRow = "missions.always.secondVendor"
    nonisolated static let destructiveRow = "missions.always.destructive"

    /// The row id of one On its own choice.
    nonisolated static func modeRow(_ mode: MissionMode) -> String { "\(TerminalSettings.Key.missionMode).\(mode.rawValue)" }

    var body: some View {
        SettingsPageView(page: .missions) {
            SettingsSection {
                SettingsToggleRow(id: TerminalSettings.Key.missions,
                                  isOn: settingsAnimated($settings.missions, reduceMotion: reduceMotion))
            }
            Group {
                SettingsSection("On its own") { modes }
                SettingsSection("Limits") { limits }
                SettingsSection("Always asks you") { alwaysAsks }
            }
            .disabled(!settings.missions)
            .opacity(settings.missions ? 1 : 0.45)
            .animation(reduceMotion ? nil : Motion.standard, value: settings.missions)
        }
    }

    // MARK: On its own

    /// A radio group: click a row, or ↑ ↓ when it has focus; VoiceOver reads each row's title and line.
    private var modes: some View {
        VStack(spacing: 0) {
            ForEach(MissionMode.allCases, id: \.self) { mode in
                modeRow(mode)
                if mode != MissionMode.allCases.last { SettingsDivider() }
            }
        }
        .focusable()
        .focused($modesFocused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("On its own")
    }

    private func modeRow(_ mode: MissionMode) -> some View {
        let picked = settings.missionMode == mode
        return Button {
            pick(mode)
        } label: {
            SettingsRow(id: Self.modeRow(mode), label: mode.title, detail: mode.line) {
                RadioDot(on: picked, focused: modesFocused && picked)
            } trailing: {
                if mode == .smart {
                    Text("Default")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.coral)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.coral.opacity(0.16), in: .capsule)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode == .smart ? "\(mode.title), default" : mode.title)
        .accessibilityHint(mode.line)
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
    }

    private func pick(_ mode: MissionMode) {
        settingsAnimated($settings.missionMode, reduceMotion: reduceMotion).wrappedValue = mode
    }

    private func step(_ by: Int) -> KeyPress.Result {
        let all = MissionMode.allCases
        guard let at = all.firstIndex(of: settings.missionMode) else { return .ignored }
        let next = min(max(at + by, 0), all.count - 1)
        if next != at { pick(all[next]) }
        return .handled
    }

    // MARK: Limits

    private var limits: some View {
        VStack(spacing: 0) {
            SettingsMenuRow(id: TerminalSettings.Key.missionSpend,
                            selection: settingsAnimated($settings.missionSpend, reduceMotion: reduceMotion)) {
                ForEach(MissionLimits.spendChoices, id: \.self) { Text("\($0)% of your week").tag($0) }
            }
            SettingsDivider()
            SettingsMenuRow(id: TerminalSettings.Key.missionAgents,
                            selection: settingsAnimated($settings.missionAgents, reduceMotion: reduceMotion)) {
                ForEach(MissionLimits.agentChoices, id: \.self) { Text("\($0)").tag($0) }
            }
        }
    }

    // MARK: Always asks you

    private var alwaysAsks: some View {
        VStack(spacing: 0) {
            ForEach([Self.landRow, Self.vendorRow, Self.destructiveRow], id: \.self) { id in
                SettingsRow(id) {
                    Text("Always asks")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textTertiary)
                }
                .accessibilityElement(children: .combine)
                if id != Self.destructiveRow { SettingsDivider() }
            }
        }
    }
}

/// A radio circle: a thin ring when off, a thick coral ring when on.
private struct RadioDot: View {
    let on: Bool
    let focused: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.textTertiary, lineWidth: 1.2).opacity(on ? 0 : 1)
            Circle().strokeBorder(Theme.coral, lineWidth: 5).opacity(on ? 1 : 0)
            Circle().strokeBorder(Theme.coral.opacity(0.5), lineWidth: 2).padding(-3).opacity(focused ? 1 : 0)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}
#endif
