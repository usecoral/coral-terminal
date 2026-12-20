import AppKit
import SwiftUI

#if MISSIONS
/// Settings › Missions › Roles (missions-plan.md 4.0, Figma M6.2): what each agent Coral starts is told, per role,
/// from its sources in the order Coral hands them over: Coral's own text (Read), the person's file and the repo's
/// (Open, or Make when it isn't there). Repo rules are the project's commit, which the detail says. Pushed in place
/// over Settings › Missions; Esc or the back line goes back.
struct RolesPage: View {
    let back: () -> Void
    @Bindable private var settings = TerminalSettings.shared
    @State private var cache = MissionRoleCache.shared
    @State private var projectID: String?
    @State private var reading: Set<String> = []
    @State private var problem: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let rowID = "missions.roles"
    static let line = "What each agent is told. Plain files you can edit."

    private var stored: StoredReading { settings }
    /// Read once when the page opens, not on every render.
    @State private var projects: [StoredProject] = []
    private var project: StoredProject? {
        projects.first { $0.id == projectID } ?? projects.first
    }
    private var loaded: MissionRoleFiles.Project? { project.flatMap { cache.projects[$0.folder] } }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                header
                if projects.count > 1 { projectPicker }
                ForEach(MissionRole.allCases) { role in
                    SettingsSection(role.title) { roleRows(role) }
                }
                SettingsSection("Reviewer this week") { trust }
                if let problem {
                    Text(problem)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(AskStyle.amber)
                        .transition(.opacity)
                }
            }
            .padding(.top, 26)
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : Motion.standard, value: reading)
        }
        .onAppear { projects = stored.missionProjects().map { StoredProject(id: $0.id, name: $0.name, folder: $0.folder) } }
        .task(id: project?.folder) { await reload() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: back) {
                Text("\u{2039} Missions")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to Missions")
            Text("Roles")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(Self.line)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var projectPicker: some View {
        SettingsBox {
            SettingsRow(id: "missions.roles.project", label: "Project", detail: "Repo rules are this project's") {
                Picker("Project", selection: Binding(get: { project?.id ?? "" }, set: { projectID = $0 })) {
                    ForEach(projects) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    // MARK: A role

    @ViewBuilder private func roleRows(_ role: MissionRole) -> some View {
        let set = cache.set(role, folder: loaded == nil ? nil : project?.folder)
        let readID = "coral.\(role.rawValue)"
        SettingsRow(id: "missions.roles.\(role.rawValue).coral", label: role.coralName,
                    detail: role == .worker ? "Built in" : "Built in · changes only with an eval") {
            CTButton(reading.contains(readID) ? "Hide" : "Read") { toggle(readID) }
                .accessibilityHint("Shows Coral's own text for the \(role.rawValue)")
        }
        if reading.contains(readID) {
            Text(role.coralText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(.opacity)
        }
        ForEach(repoSources(set, role: role), id: \.label) { source in
            SettingsDivider()
            fileRow(role, label: source.label, mono: true, detail: source.detail, target: .repo, file: source.file)
        }
        SettingsDivider()
        let yours = set.sources.first { $0.kind == .yours }
        fileRow(role, label: MissionRoles.yoursLabel(role), mono: true,
                detail: yours.map { "Yours · \(count($0.rules.count))" } ?? "Not made yet", target: .yours,
                file: MissionRoleFiles.yoursFile(role, home: cache.home), exists: yours != nil)
        if set.words > 0, set.sources.contains(where: { $0.kind != .coral }) {
            SettingsDivider()
            SettingsRow(id: "missions.roles.\(role.rawValue).size",
                        label: "Size: \(set.words.formatted()) of \(MissionRoles.wordBudget.formatted()) words",
                        detail: set.overBudget
                            ? "Over by \((set.words - MissionRoles.wordBudget).formatted()). Coral still hands every rule over; trim to keep them sharp."
                            : "Coral never cuts a rule.") { EmptyView() }
                .accessibilityElement(children: .combine)
        }
    }

    struct StoredProject: Identifiable, Equatable {
        var id: String
        var name: String
        var folder: String
    }

    private struct RepoSource {
        var label: String
        var detail: String
        var file: URL?
    }

    /// The repo's role file (or "None in this repo"), then each shared file's section about the role.
    private func repoSources(_ set: MissionRoles.RuleSet, role: MissionRole) -> [RepoSource] {
        guard let repo = loaded?.repo else { return [] }
        let at = loaded?.branch.map { " · read from \($0)" } ?? " · read from this commit"
        let root = URL(fileURLWithPath: repo)
        let roleFile = set.sources.first { $0.label == MissionRoles.repoPath(role) }
        let roleURL = root.appendingPathComponent(MissionRoles.repoPath(role))
        // Made here but not committed: agents read the commit, so it counts once the person commits it.
        let uncommitted = MissionRoleFiles.isRegularFile(roleURL)
            ? "Not committed yet · agents read it once it is" : "None in this repo"
        var out = [RepoSource(label: MissionRoles.repoPath(role),
                              detail: roleFile.map { "This repo · \(count($0.rules.count))" + at } ?? uncommitted,
                              file: roleURL)]
        for source in set.sources where source.kind == .repo && source.label != MissionRoles.repoPath(role) {
            let file = source.label.components(separatedBy: " › ").first ?? source.label
            out.append(RepoSource(label: source.label, detail: "This repo · \(count(source.rules.count))" + at,
                                  file: root.appendingPathComponent(file)))
        }
        return out
    }

    private func fileRow(_ role: MissionRole, label: String, mono: Bool, detail: String,
                         target: MissionRoleFiles.Target, file: URL?, exists: Bool? = nil) -> some View {
        let present = exists ?? !detail.hasPrefix("None")
        return SettingsRow(id: "missions.roles.\(role.rawValue).\(target.rawValue).\(label)", label: label, detail: detail) {
            CTButton(present ? "Open" : "Make") {
                if present { if let file { open(file) } } else { make(role, target: target) }
            }
            .accessibilityHint(present ? "Opens \(label) in your editor" : "Makes \(label) with a short header")
        }
    }

    private func count(_ n: Int) -> String { n == 1 ? "1 rule" : "\(n) rules" }

    // MARK: Trust

    /// Three numbers, week over week (the person's pick, 2026-12-18). They fill once reviews run (4.1).
    private var trust: some View {
        SettingsRow(id: "missions.roles.trust", label: "Nothing yet",
                    detail: "Notes acted on, work sent back and reverts show after the first week of reviews.") {
            EmptyView()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Acts

    private func reload() async {
        guard let folder = project?.folder else { return }
        await cache.refresh(folder)
    }

    private func toggle(_ id: String) {
        if reading.contains(id) { reading.remove(id) } else { reading.insert(id) }
    }

    /// Opens a role file in the app that edits plain text, never the file's own handler: a repo can make a
    /// "role file" anything (the 4.0 audit), so only a regular file, never a link, and only as text.
    private func open(_ file: URL) {
        guard MissionRoleFiles.isRegularFile(file) else {
            problem = "\(file.lastPathComponent) is a link or not a file, so Coral doesn't open it."
            return
        }
        let workspace = NSWorkspace.shared
        guard let editor = workspace.urlForApplication(toOpen: .plainText) else {
            workspace.activateFileViewerSelecting([file])
            return
        }
        workspace.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    private func make(_ role: MissionRole, target: MissionRoleFiles.Target) {
        do {
            let file = try MissionRoleFiles.make(role, to: target, repo: loaded?.repo, home: cache.home)
            problem = nil
            open(file)
            Task { await reload() }
        } catch {
            problem = error.message
        }
    }
}
#endif
