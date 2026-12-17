import AppKit
import CoralParts
import SwiftUI

/// I3.5 Settings › Integrations (Figma `1538:17775`, GitHub's page `1538:18845`, gh signed out `1538:19847`): Coral's
/// own mods, each off until turned on. Only GitHub for now. Its row pushes GitHub's page in place: the master switch,
/// a switch per project with a GitHub remote (each yes is still the consent card's), what it can do as `mod.json`
/// says, what it did this week from the power log, and Turn off everywhere.
struct IntegrationsPage: View {
    var setup: GitHubSetup = .shared
    /// GitHub's page while it shows. Debug: `-CoralTerminalIntegration github` opens it there.
    @State private var detail: Bool = {
        #if DEBUG
        return LaunchArgument.string("CoralTerminalIntegration") == GitHubSetup.mod
        #else
        return false
        #endif
    }()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsPulse) private var pulse

    init() {}

    var body: some View {
        ZStack {
            if detail {
                GitHubIntegrationPage(setup: setup) { go(false) }
                    .transition(push(front: true))
                    .zIndex(1)
            } else {
                list
                    .transition(push(front: false))
            }
        }
        .clipped()
        .onAppear {
            // The page is open: here gh may be asked (`gh auth status` reaches github.com).
            setup.refreshLogin(network: true)
            SettingsWindowController.shared.state.setGoBack(for: .integrations) {
                guard detail else { return false }
                go(false)
                return true
            }
        }
        .onDisappear { SettingsWindowController.shared.state.clearGoBack(for: .integrations) }
        .onChange(of: pulse.generation) { if pulse.ids.contains("integrations.github") { go(false) } }
    }

    private func go(_ open: Bool) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.9)) { detail = open }
    }

    private func push(front: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .move(edge: front ? .trailing : .leading).combined(with: .opacity),
                           removal: .move(edge: front ? .trailing : .leading).combined(with: .opacity))
    }

    private var list: some View {
        SettingsPageView(page: .integrations) {
            SettingsSection("Made by Coral") {
                GitHubIntegrationRow(setup: setup) { go(true) }
                #if CORAL_MEMORY
                SettingsDivider()
                MemoryIntegrationRow()
                #endif
            }
        }
    }
}

#if CORAL_MEMORY
/// Optional Extensions/Integrations card linking to `Settings -> Memory` (`MEM4.1`).
private struct MemoryIntegrationRow: View {
    @State private var hovering = false
    @State private var memoryOn = MemoryExtension.readState().enabled

    var body: some View {
        Button {
            SettingsWindowController.shared.state.select(.memory)
        } label: {
            SettingsRow(
                id: "integrations.memory",
                label: "Coral Memory",
                detail: "Notes and decisions carried across agent sessions\n"
                    + (memoryOn ? "\u{25CF} Enabled" : "\u{25CB} Off until you turn it on")
            ) {
                Icon(.brain, size: 16)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 28, height: 28)
                    .background(Theme.overlay(0.08), in: .rect(cornerRadius: 7))
            } trailing: {
                HStack(spacing: 10) {
                    TrailingWord(memoryOn ? "On" : "Off")
                    Icon(.arrowRight, size: 12)
                        .foregroundStyle(Theme.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .background(Theme.overlay(hovering ? 0.03 : 0))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .onAppear { memoryOn = MemoryExtension.readState().enabled }
        .onReceive(NotificationCenter.default.publisher(for: MemoryExtension.changed)) { _ in
            memoryOn = MemoryExtension.readState().enabled
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens Memory settings")
    }
}
#endif

/// GitHub's row: its mark, what it does and gh's state, the switch, and the way to its page.
private struct GitHubIntegrationRow: View {
    let setup: GitHubSetup
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        let on = Binding(get: { setup.isOn }, set: { setup.setOn($0) })
        SettingsRow(id: "integrations.github", label: "GitHub",
                    detail: "PRs and checks on each agent's tab\n" + GitHubLoginWords.words(setup.login)) {
            ModSendGlyph(sender: .github, size: 16)
                .frame(width: 28, height: 28)
                .background(Theme.overlay(0.08), in: .rect(cornerRadius: 7))
        } trailing: {
            HStack(spacing: 10) {
                GitHubLoginAction(setup: setup)
                Toggle("", isOn: on)
                    .toggleStyle(.switch)
                    .tint(Theme.coral)
                    .labelsHidden()
                    .controlSize(.small)
                    .disabled(!PartsRunnerClient.isAvailable)
                    .accessibilityLabel("GitHub")
                Icon(.arrowRight, size: 12)
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .background(Theme.overlay(hovering ? 0.03 : 0))
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .accessibilityAction(named: "Open GitHub's page", open)
    }
}

/// gh's state as the row says it.
enum GitHubLoginWords {
    /// "● Uses your gh login · signed in as maya-dev", "○ gh not signed in", "○ gh isn't installed": the words say
    /// it, the dot only repeats them.
    static func words(_ login: GitHubSetup.Login) -> String {
        switch login {
        case .signedIn(let name): "\u{25CF} Uses your gh login" + (name.map { " \u{00B7} signed in as \($0)" } ?? "")
        case .signedOut: "\u{25CB} gh not signed in"
        case .missing: "\u{25CB} gh isn't installed"
        case .unknown: "Looking for gh\u{2026}"
        }
    }
}

/// What to do when gh isn't ready: sign in in a Terminal tab, or the page that says how to install it.
struct GitHubLoginAction: View {
    let setup: GitHubSetup
    @State private var result: GitHubSetup.SignIn?

    /// Says plainly why nothing opened, on the button itself.
    private var signInTitle: String {
        switch result {
        case .noPlace?: "Open a Coral window first"
        case .noGh?: "gh can't run from here"
        default: "Open a Terminal to sign in"
        }
    }

    var body: some View {
        switch setup.login {
        case .signedOut:
            CTButton(signInTitle) {
                Task { @MainActor in
                    result = await setup.openSignIn()
                    if result == .opened { NSApp.keyWindow?.close() }
                }
            }
            .accessibilityHint("Runs gh auth login in a new Terminal tab")
        case .missing:
            CTButton("How to install") { NSWorkspace.shared.open(GitHubSetup.installURL) }
                .accessibilityHint("Opens cli.github.com")
        default:
            EmptyView()
        }
    }
}

/// GitHub's own page (I3.5b).
private struct GitHubIntegrationPage: View {
    let setup: GitHubSetup
    let back: () -> Void
    @State private var projects: [ProjectRecord] = []
    @State private var week = GitHubSetup.Week()
    @State private var version = 0

    private var manifest: PartManifest? { try? BundledMods.read(GitHubSetup.mod).manifest }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let manifest { canDo(manifest) }
                thisWeek
                HStack {
                    Spacer()
                    CTButton("Turn off everywhere", style: .destructive) {
                        setup.turnOffEverywhere()
                        version += 1
                    }
                    .accessibilityHint("Turns GitHub off and takes back every project's yes")
                }
            }
            .padding(.top, 18)
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: version) { load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: back) {
                Text("\u{2039} Integrations")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Back to Integrations")
            HStack(spacing: 12) {
                ModSendGlyph(sender: .github, size: 22)
                    .frame(width: 40, height: 40)
                    .background(Theme.overlay(0.08), in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text("GitHub")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(madeBy)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { setup.isOn }, set: { setup.setOn($0); version += 1 }))
                    .toggleStyle(.switch)
                    .tint(Theme.coral)
                    .labelsHidden()
                    .disabled(!PartsRunnerClient.isAvailable)
                    .accessibilityLabel("GitHub")
            }
        }
    }

    private var madeBy: String {
        if case .signedIn(let name?) = setup.login { return "Made by Coral \u{00B7} uses your gh login as \(name)" }
        return "Made by Coral \u{00B7} uses your gh login"
    }

    /// Every power as the card says it, the projects under the command that runs per tab.
    private func canDo(_ manifest: PartManifest) -> some View {
        let rows = ModConsentText.rows(manifest, programs: ["gh": pinnedGh])
        return SettingsSection("It can") {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(of: row, in: manifest))
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textPrimary)
                    if row.isCommand {
                        Text(row.text + (row.detail.map { " \u{00B7} \($0)" } ?? ""))
                            .font(TypeScale.mono(11))
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else if let detail = rowDetail(row) {
                        Text(detail)
                            .font(TypeScale.rowSubtitle)
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if let warning = row.warning {
                        HStack(spacing: 5) {
                            Circle().fill(Theme.needs).frame(width: 6, height: 6)
                            Text(warning).font(TypeScale.rowSubtitle).foregroundStyle(Theme.needsText)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                if index == 0 { projectRows }
                if index < rows.count - 1 { SettingsDivider() }
            }
        }
    }

    private func title(of row: ModConsentRow, in manifest: PartManifest) -> String {
        guard row.isCommand, let run = manifest.powers.runs.first(where: { ModGrant.powerKey(of: $0, programs: ["gh": pinnedGh]) == row.id })
        else { return row.text == ModConsentText.sendsToAgents ? "Send text to an agent" : row.text }
        let words = run.argv.fixedStart.prefix(3).joined(separator: " ")
        return run.cwd == "tab" ? "Run \(words) in each agent's worktree" : "Run \(words)"
    }

    private func rowDetail(_ row: ModConsentRow) -> String? {
        switch row.id {
        case "opens\u{0}links": "When you click a tab's PR mark"
        case "agents\u{0}send": "Only after you say yes, each time. Marked \u{201C}From GitHub\u{201D}."
        default: row.detail
        }
    }

    private var pinnedGh: String { "gh" }

    /// One switch per project with a GitHub remote: on is that project's yes (the card asks), off takes it back.
    @ViewBuilder private var projectRows: some View {
        ForEach(projects, id: \.id) { project in
            SettingsDivider()
            HStack(spacing: 10) {
                Text(project.name)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                Text(projectState(project))
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                if setup.remotes[project.folder] == true {
                    Toggle("", isOn: Binding(get: { setup.allowed(project.folder) != nil }, set: { setup.setAllowed($0, folder: project.folder) }))
                        .toggleStyle(.switch)
                        .tint(Theme.coral)
                        .labelsHidden()
                        .controlSize(.small)
                        .disabled(!setup.isOn)
                        .accessibilityLabel("GitHub in \(project.name)")
                }
            }
            .padding(.leading, 40)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
            // "Never for this repo" said on an ask here: undone here.
            if setup.sendsOff(project.folder) {
                HStack(spacing: 10) {
                    Text("Send asks: Off for this project")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    CTButton("Turn on") { setup.turnSendsOn(project.folder) }
                        .accessibilityLabel("Turn send asks back on in \(project.name)")
                }
                .padding(.leading, 56)
                .padding(.trailing, 12)
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
    }

    private func projectState(_ project: ProjectRecord) -> String {
        guard setup.remotes[project.folder] == true else { return "No GitHub remote" }
        guard let grant = setup.allowed(project.folder) else { return "Not allowed" }
        return "Allowed " + grant.grantedAt.formatted(.dateTime.month(.abbreviated).day())
    }

    private var thisWeek: some View {
        SettingsSection("This week") {
            weekRow("Ran gh pr list", count: week.runs, last: week.lastRun)
            SettingsDivider()
            weekRow("Sent text to an agent", count: week.sends, last: week.lastSend)
            SettingsDivider()
            weekRow("Refused", count: week.refused, last: nil)
        }
    }

    private func weekRow(_ label: String, count: Int, last: Date?) -> some View {
        HStack {
            Text(label).font(TypeScale.body).foregroundStyle(Theme.textPrimary)
            Spacer()
            Text((count == 1 ? "1 time" : "\(count.formatted()) times")
                 + (last.map { " \u{00B7} last \($0.formatted(.relative(presentation: .named)))" } ?? ""))
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func load() {
        projects = setup.knownProjects()
        setup.lookAt(all: projects.map(\.folder))
        week = GitHubSetup.week(PartBroker.shared.store.uses(mod: GitHubSetup.mod, limit: 20_000))
    }
}
