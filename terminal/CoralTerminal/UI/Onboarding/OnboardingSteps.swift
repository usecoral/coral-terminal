import AppKit
import SwiftUI

/// Section 3's shape for a step: words on the left (eyebrow, title, line, then the step's own controls), a live
/// demo on the right.
struct StepColumns<Left: View, Right: View>: View {
    let eyebrow: String
    let title: String
    let line: String
    @ViewBuilder var left: Left
    @ViewBuilder var right: Right

    var body: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 0) {
                StepWords(eyebrow: eyebrow, title: title, line: line)
                left
                    .padding(.top, 22)
                Spacer(minLength: 0)
            }
            .frame(width: 290, alignment: .leading)
            .padding(.top, 48)
            right
                .frame(width: 410)
        }
        .padding(.leading, 40)
        .padding(.trailing, 30)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The eyebrow in coral mono, the title, its one line.
struct StepWords: View {
    let eyebrow: String
    let title: String
    let line: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(eyebrow)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.coralText)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(line)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
        }
    }
}

/// A row to pick: a radio, what it is, and where it stands. The pick's radio fills coral with a pop.
struct PickRow<Leading: View, Trailing: View>: View {
    let on: Bool
    var enabled = true
    let action: () -> Void
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Radio(on: on)
                leading
                Spacer(minLength: 6)
                trailing
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(on ? Theme.overlay(0.07) : hovering && enabled ? Theme.overlay(0.035) : .clear,
                        in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(on ? Theme.hairline(0.10) : .clear, lineWidth: 1))
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A round radio: coral with a white dot when on (it pops in), a ring when off.
struct Radio: View {
    let on: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(on ? Color.clear : Theme.textTertiary.opacity(0.7), lineWidth: 1.5)
            if on {
                Circle().fill(Theme.coral)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                Circle().fill(Theme.onCoral).frame(width: 6, height: 6)
                    .transition(.scale(scale: 0.2))
            }
        }
        .frame(width: 16, height: 16)
        .animation(.spring(response: 0.3, dampingFraction: 0.55), value: on)
        .accessibilityHidden(true)
    }
}

// MARK: 1 · Welcome

struct WelcomeStep: View {
    let flow: OnboardingFlow
    /// Shared with the intro, whose icon this one takes over.
    let icon: Namespace.ID

    @State private var shown = false
    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                // The coral glow breathes behind the icon (8 s, off with Reduce Motion).
                Circle()
                    .fill(RadialGradient(colors: [Theme.coral.opacity(0.30), .clear], center: .center,
                                         startRadius: 0, endRadius: 150))
                    .frame(width: 300, height: 300)
                    .scaleEffect(breathe ? 1.08 : 0.94)
                    .opacity(breathe ? 1 : 0.75)
                TerminalIconMark(size: 96)
                    // Out of the intro, the icon flies from where the intro's ended (same place, its size).
                    .matchedGeometryEffect(id: OnboardingLayer.iconID, in: icon)
            }
            .frame(height: 130)
            .padding(.bottom, 14)
            if let name = flow.name {
                Text("Welcome, \(name).")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.coralText)
                    .padding(.bottom, 8)
                    .modifier(FadeUp(shown: shown, delay: 0.10))
            }
            Text("Juggle agents, not context.")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .modifier(FadeUp(shown: shown, delay: 0.16))
            Text("A Mac terminal for the way you work. Free & Private")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 10)
                .modifier(FadeUp(shown: shown, delay: 0.22))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -6)
        .onAppear { appear() }
    }

    private func appear() {
        guard !shown else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.25) : .spring(response: 0.7, dampingFraction: 0.8)) {
            shown = true
        }
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 4).repeatForever(autoreverses: true)) { breathe = true }
    }
}

/// Fades up 8 pt, `delay` after the others.
struct FadeUp: ViewModifier {
    let shown: Bool
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard.delay(delay), value: shown)
    }
}

// MARK: 2 · Your agent

struct AgentStep: View {
    let flow: OnboardingFlow

    private var catalog: AgentCatalog { flow.catalog }

    var body: some View {
        StepColumns(eyebrow: "AGENT", title: "Which agent do you run?", line: line) {
            VStack(spacing: 4) {
                ForEach(InstalledAgents.kinds, id: \.self) { kind in row(kind) }
            }
            .animation(Motion.standard, value: catalog.installed)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Agents")
        } right: {
            DemoPanel {
                VStack(alignment: .leading, spacing: 16) {
                    if let agent = flow.agent {
                        DemoTab(kind: agent, title: DemoTab<EmptyView, EmptyView>.tabName(agent), project: project) {
                            if let list = catalog.models[agent] { modelMenu(agent, list) }
                        } content: {
                            VStack(alignment: .leading, spacing: 6) {
                                TypedLine(text: "\(folder) \u{276F} \(AgentHooks.launcherName(agent) ?? "")")
                                TypedLine(text: "Starting \(agent.displayName)\u{2026}", color: Theme.textPrimary, pace: 0.018)
                                Spacer(minLength: 0)
                                DemoPrompt()
                            }
                            .padding(12)
                        }
                        .frame(height: 280)
                        .animation(Motion.standard, value: agent)
                    } else {
                        searching
                    }
                    HStack(spacing: 6) {
                        ForEach(BigKeycap.caps(ShortcutMap.shown(.newAgent)), id: \.self) { Keycap($0) }
                        Text("starts it, every time")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .opacity(flow.agent == nil ? 0 : 1)
                }
                .padding(20)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    /// The model chip: Default first, then the agent's own list, the rest under More (as the start card's).
    private func modelMenu(_ agent: AgentKind, _ list: ModelList) -> some View {
        let picked = flow.model(for: agent).flatMap { id in list.options.first { $0.id == id } }
        let label = picked?.name ?? list.defaultName ?? "Default"
        let main = list.options.filter { !$0.more }
        let more = list.options.filter(\.more)
        return Menu {
            Button { choose(nil, agent) } label: {
                Text("Default")
                if let name = list.defaultName { Text(name) }
            }
            if !list.options.isEmpty { Divider() }
            ForEach(main, id: \.id) { option in modelButton(option, agent) }
            if !more.isEmpty {
                Menu("More") { ForEach(more, id: \.id) { option in modelButton(option, agent) } }
            }
        } label: {
            HStack(spacing: 4) {
                Text(label).contentTransition(.opacity)
                Icon(.arrowDown, size: 9, lineWidth: 2)
                    .foregroundStyle(Theme.textTertiary)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.overlay(0.05), in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.hairline(0.08), lineWidth: 1))
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(PressStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .transition(.opacity)
        .id(agent)
        .tip("Model it starts with")
        .accessibilityLabel("Model, \(label)")
    }

    private func modelButton(_ option: ModelOption, _ agent: AgentKind) -> some View {
        Button { choose(option.id, agent) } label: {
            Text(option.name)
            if !option.detail.isEmpty { Text(option.detail) }
        }
    }

    private func choose(_ id: String?, _ agent: AgentKind) {
        withAnimation(Motion.standard) { flow.pickModel(id, for: agent) }
    }

    private var line: String {
        guard catalog.hasLoaded else { return "Looking for agents on this Mac\u{2026}" }
        let found = catalog.installed.count
        let all = InstalledAgents.kinds.count
        if found == 0 { return "None of the \(all) are on this Mac yet. Get one, then pick it here." }
        return "\(found) of \(all) are on this Mac. \(ShortcutMap.shown(.newAgent)) starts the one you pick."
    }

    private var searching: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(catalog.hasLoaded ? "No agent on this Mac yet" : "Looking\u{2026}")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 280)
    }

    /// The newest folder an agent worked in, else home.
    private var project: String {
        flow.folders?.first.map { ($0.path as NSString).lastPathComponent } ?? "Home"
    }

    private var folder: String {
        flow.folders?.first.map { Project.shownPath($0.path) } ?? "~"
    }

    private func row(_ kind: AgentKind) -> some View {
        let found = catalog.installed(kind) != nil
        let on = flow.agent == kind
        return PickRow(on: on, enabled: found, action: {
            if found {
                withAnimation(Motion.standard) { flow.pick(kind) }
            } else if catalog.hasLoaded {
                NSWorkspace.shared.open(InstalledAgents.installURL(kind))
            }
        }) {
            AgentIcon(kind: kind, size: 18)
                .opacity(found ? 1 : 0.45)
            Text(kind.displayName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(found ? Theme.textPrimary : Theme.textTertiary)
        } trailing: {
            if found {
                Text("On this Mac").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            } else if catalog.hasLoaded {
                HStack(spacing: 3) {
                    Text("Get it")
                    Icon(.arrowUpRight, size: 10, lineWidth: 2)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.coralText)
            }
        }
        .accessibilityLabel(found ? "\(kind.displayName), on this Mac" : "\(kind.displayName), not on this Mac, get it")
    }
}

// MARK: 3 · Projects

struct ProjectsStep: View {
    let flow: OnboardingFlow

    var body: some View {
        StepColumns(eyebrow: "PROJECTS", title: "Start where your agents already work",
                    line: "Found in your agents\u{2019} history. Paths only, read on this Mac.") {
            CTButton("Open another folder\u{2026}", key: "⇧⌘O") { flow.chooseFolder() }
        } right: {
            DemoPanel {
                if let folders = flow.folders {
                    if folders.isEmpty { empty } else { list(folders) }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 400)
        }
    }

    private func list(_ folders: [AgentFolder]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(Array(folders.enumerated()), id: \.element.path) { index, folder in
                        FolderRow(flow: flow, folder: folder, index: index)
                    }
                }
                .padding(14)
            }
            .scrollIndicators(.never)
            Text("\u{2191}\u{2193} move \u{00B7} space ticks")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folders")
    }

    private var empty: some View {
        Button { flow.chooseFolder() } label: {
            VStack(spacing: 10) {
                Icon(.folder, size: 28, lineWidth: 1.5)
                    .foregroundStyle(Theme.coral)
                Text("Open a folder\u{2026}")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("No agent history here yet. Pick where you code.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Theme.hairline(0.14), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
            .padding(16)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}

/// One folder: its tick, its letter tile in the colour the project will get, name, path and which agent used it.
private struct FolderRow: View {
    let flow: OnboardingFlow
    let folder: AgentFolder
    let index: Int

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = flow.ticked.contains(folder.path)
        let name = (folder.path as NSString).lastPathComponent
        let lit = flow.folderHighlight == folder.path
        Button { withAnimation(Motion.hover) { flow.toggle(folder.path) } } label: {
            HStack(spacing: 11) {
                Checkbox(on: on)
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.onCoral)
                    .frame(width: 24, height: 24)
                    .background(tile(on: on), in: .rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    Text(Project.shownPath(folder.path)).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(when)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(lit ? Theme.overlay(0.06) : on ? Theme.overlay(0.03) : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Rows slide in 30 ms apart.
        .opacity(shown ? 1 : 0)
        .offset(y: shown || reduceMotion ? 0 : 6)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard.delay(Double(index) * 0.03)) { shown = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(Project.shownPath(folder.path)), \(when)")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "ticked" : "not ticked")
    }

    private var when: String {
        let relative = folder.lastUsed.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        return folder.agent == .shell ? "Picked now" : "\(folder.agent.displayName) \u{00B7} \(relative)"
    }

    /// The colour it will get: ticked folders take the palette in list order, as `addProject` gives them.
    private func tile(on: Bool) -> Color {
        guard on, let rank = flow.pickedFolders.firstIndex(of: folder.path) else { return Theme.textTertiary.opacity(0.6) }
        return Color(rgb: Palette.projects[rank % Palette.projects.count])
    }
}

// MARK: 4 · How agents talk to you

struct FaceStep: View {
    let flow: OnboardingFlow

    var body: some View {
        StepColumns(eyebrow: "NEW AGENT TABS", title: "How should agents talk to you?",
                    line: "Pick one. You can switch any tab later.") {
            VStack(alignment: .leading, spacing: 6) {
                option(.chat, "Chat", "Replies and changes as cards")
                option(.terminal, "Terminal", "The agent\u{2019}s own screen")
                Text("\u{2191}\u{2193} pick \u{00B7} \(ShortcutMap.shown(.switchFace)) flips a tab too")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 10)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Open new agents in")
        } right: {
            DemoPanel {
                VStack(spacing: 10) {
                    let kind = flow.agent ?? .claudeCode
                    DemoTab(kind: kind, status: .done, title: DemoTab<EmptyView, EmptyView>.tabName(kind), project: "core-api") {
                        DemoFaceSwitch(face: flow.face) { picked in
                            withAnimation(Motion.standard) { flow.pick(picked) }
                        }
                    } content: {
                        ZStack {
                            if flow.face == .chat {
                                DemoChat(kind: kind).transition(.opacity.combined(with: .scale(scale: 0.98)))
                            } else {
                                DemoTerminal().transition(.opacity.combined(with: .scale(scale: 0.98)))
                            }
                        }
                    }
                    .frame(height: 300)
                    Text("The same switch is on every agent tab.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(20)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func option(_ face: TabFace, _ title: String, _ line: String) -> some View {
        PickRow(on: flow.face == face, action: { withAnimation(Motion.standard) { flow.pick(face) } }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text(line).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
        } trailing: {
            EmptyView()
        }
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(flow.face == face ? Theme.coral : Theme.hairline(0.08), lineWidth: flow.face == face ? 1.5 : 1))
        .accessibilityLabel("\(title): \(line)")
    }
}

// MARK: 5 · See which agent needs you

struct StatusStep: View {
    let flow: OnboardingFlow

    var body: some View {
        StepColumns(eyebrow: "STATUS", title: "See which agent needs you", line: AgentHooksSheet.line) {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 7) {
                    ForEach(AgentHooksSheet.facts, id: \.label) { fact in
                        GridRow {
                            Text(fact.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 58, alignment: .leading)
                            Text(fact.value)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
                Text(AgentHooksSheet.after)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
        } right: {
            DemoPanel { DemoStatus() }
                .frame(height: 400)
        }
    }
}

// MARK: 6 · You're set

struct ReadyStep: View {
    let flow: OnboardingFlow

    @State private var pressed: Int?
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let commands: [ShortcutCommand] = [.newAgent, .newTab, .jumpInProject]

    var body: some View {
        VStack(spacing: 0) {
            Text("You\u{2019}re set.")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .modifier(FadeUp(shown: shown, delay: 0))
            Text("Three keys to start.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 8)
                .modifier(FadeUp(shown: shown, delay: 0.06))
            HStack(alignment: .top, spacing: 44) {
                ForEach(Array(Self.commands.enumerated()), id: \.offset) { index, command in
                    VStack(spacing: 12) {
                        HStack(spacing: 6) {
                            ForEach(Array(BigKeycap.caps(ShortcutMap.shown(command)).enumerated()), id: \.offset) { _, cap in
                                BigKeycap(label: cap, pressed: pressed == index)
                            }
                        }
                        Text(command.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(command.title): \(ShortcutMap.shown(command))")
                    .modifier(FadeUp(shown: shown, delay: 0.12 + Double(index) * 0.06))
                }
            }
            .padding(.top, 40)
            if TerminalSettings.shared.whenYouQuit == .keepRunning {
                Text("Quit any time: your agents keep going and come back where they were.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 40)
                    .modifier(FadeUp(shown: shown, delay: 0.32))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Circle()
                .fill(RadialGradient(colors: [Theme.coral.opacity(0.16), .clear], center: .center, startRadius: 0, endRadius: 260))
                .frame(width: 520, height: 520)
                .opacity(shown ? 1 : 0)
                .animation(.easeOut(duration: 0.8), value: shown)
        }
        .task {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard) { shown = true }
            guard !reduceMotion else { return }
            // Each set of keys presses down once in turn, 0.25 s apart.
            try? await Task.sleep(for: .seconds(0.6))
            for index in Self.commands.indices {
                withAnimation(.spring(response: 0.18, dampingFraction: 0.6)) { pressed = index }
                try? await Task.sleep(for: .seconds(0.14))
                withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { pressed = nil }
                try? await Task.sleep(for: .seconds(0.12))
            }
        }
    }
}
