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
    nonisolated static let learnedRow = "missions.learned"

    /// What Coral learned (MS3.8, Figma M6.1): the splits the person undid twice, each with Forget.
    @State private var rules: [MissionTaste.Rule] = []
    @State private var projectNames: [String: String] = [:]
    /// 4.0: Roles shows in place of the page while true. Debug: `-CoralTerminalMissionsRoles 1` opens it.
    @State private var showsRoles: Bool = {
        #if DEBUG
        return LaunchArgument.string("CoralTerminalMissionsRoles") != nil
        #else
        return false
        #endif
    }()
    private var stored: StoredReading { settings }

    /// The row id of one On its own choice.
    nonisolated static func modeRow(_ mode: MissionMode) -> String { "\(TerminalSettings.Key.missionMode).\(mode.rawValue)" }

    var body: some View {
        ZStack {
            if showsRoles {
                RolesPage { go(false) }
                    .transition(push(front: true))
                    .zIndex(1)
            } else {
                page
                    .transition(push(front: false))
            }
        }
        .clipped()
        .onAppear { SettingsWindowController.shared.state.setGoBack(for: .missions, backIfOpen) }
        .onDisappear { SettingsWindowController.shared.state.clearGoBack(for: .missions) }
    }

    private func go(_ roles: Bool) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard) { showsRoles = roles }
    }

    private func backIfOpen() -> Bool {
        guard showsRoles else { return false }
        go(false)
        return true
    }

    private func push(front: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(x: front ? 40 : -40))
    }

    private var page: some View {
        SettingsPageView(page: .missions) {
            SettingsSection {
                SettingsToggleRow(id: TerminalSettings.Key.missions,
                                  isOn: settingsAnimated($settings.missions, reduceMotion: reduceMotion))
            }
            Group {
                SettingsSection("On its own") { modes }
                SettingsSection("Limits") { limits }
                SettingsSection("Always asks you") { alwaysAsks }
                SettingsBox {
                    SettingsRow(RolesPage.rowID) {
                        CTButton("Open") { go(true) }
                            .accessibilityHint("Shows the rules each agent is given")
                    }
                }
                SettingsSection("What Coral learned") { learned }
            }
            .disabled(!settings.missions)
            .opacity(settings.missions ? 1 : 0.45)
            .animation(reduceMotion ? nil : Motion.standard, value: settings.missions)
        }
        .onAppear(perform: loadRules)
    }

    // MARK: What Coral learned

    private var learned: some View {
        VStack(spacing: 0) {
            if rules.isEmpty {
                SettingsRow(id: Self.learnedRow, label: "Nothing yet",
                            detail: "Undo a split twice and Coral stops making it.") { EmptyView() }
                    .accessibilityElement(children: .combine)
            }
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                if index > 0 { SettingsDivider() }
                SettingsRow(id: index == 0 ? Self.learnedRow : "\(Self.learnedRow).\(index)",
                            label: "\(projectNames[rule.project] ?? "A project") · \(rule.words)",
                            detail: "Undone \(rule.times == 2 ? "twice" : "\(rule.times) times") · one agent at a time") {
                    CTButton("Forget") { forget(rule) }
                        .accessibilityHint("Coral may split \(rule.words) again. Two more undos and it stops.")
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Motion.standard, value: rules)
    }

    private func loadRules() {
        let found = stored.missionTasteRules()
        rules = found.map(\.rule)
        projectNames = Dictionary(found.compactMap { item in item.name.map { (item.rule.project, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    private func forget(_ rule: MissionTaste.Rule) {
        PrivacyActions.forgetMissionTaste(rule, settings)
        loadRules()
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
            // The limit holds only while Coral reads usage (the person's pick, 2026-12-17): say so, never imply it.
            if !MissionLiveCard.usageAccess {
                HStack(spacing: 6) {
                    Circle().fill(AskStyle.amber).frame(width: 6, height: 6)
                    Text("Needs usage access: allow it with the Usage button in the top bar")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .accessibilityElement(children: .combine)
                .transition(.opacity)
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
