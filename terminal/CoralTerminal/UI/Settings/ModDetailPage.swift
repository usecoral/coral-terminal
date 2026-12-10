import AppKit
import CoralParts
import SwiftUI

/// One mod's page in Settings › Mods (Figma D3.2, D3.6): the header with its switch; where it came from when that was the
/// gallery (the repo, Updates, the version before with Restore); what it can do as the card says it, with a switch per
/// project; what it did this week from the power log; Show files, History, Remove….
struct ModDetailPage: View {
    let entry: ModEntry
    let back: () -> Void
    /// Something changed that the list shows (the switch, Restore).
    let changed: () -> Void
    /// The header's switch, as the list's row flips it.
    let flip: (Bool) -> Void
    let removed: () -> Void

    @State private var projects: [ProjectRecord] = []
    @State private var week: [ModWeek.Line] = []
    @State private var programs: [String: String] = [:]
    @State private var version = 0
    @State private var busy = false
    /// Projects whose switch was turned on but need the card first: it asks in the workspace window.
    @State private var asked: Set<String> = []

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                header
                #if MAKE_IT_YOURS
                if let gallery = entry.gallery { fromGallery(gallery) }
                #endif
                if let manifest = entry.manifest { canDo(manifest) }
                thisWeek
                actions
            }
            .padding(.top, 18)
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Again when the mod itself changed (Restore, a new version, its switch), not only on this page's own acts.
        .task(id: "\(version) \(entry.manifest?.version.description ?? "") \(entry.gallery?.commit ?? "") \(entry.isOn)") { await load() }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: back) {
                Text("\u{2039} Mods")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Back to Mods")
            HStack(spacing: 12) {
                ModTile(letter: entry.letter, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(entry.detailLine)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                    if let state = entry.state {
                        Text(state.words)
                            .font(TypeScale.rowSubtitle)
                            .foregroundStyle(state.tone.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(get: { entry.isOn }, set: flip))
                .toggleStyle(.switch)
                .tint(Theme.coral)
                .labelsHidden()
                .disabled(!PartsRunnerClient.isAvailable)
                .accessibilityLabel(entry.name)
                .accessibilityHint("Off everywhere. What you allowed it stays for when it is on again.")
            }
        }
    }

    // MARK: From the gallery (D3.6)

    #if MAKE_IT_YOURS
    private func fromGallery(_ gallery: ModEntry.Gallery) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("From the gallery")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    if let url = URL(string: "https://github.com/\(gallery.repo)/tree/\(gallery.commit)") { NSWorkspace.shared.open(url) }
                } label: {
                    Text("Read its code \u{2197}")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Opens this version's code on GitHub")
            }
            SettingsBox {
                line(gallery.repo, trailing: "\(gallery.version) \u{00B7} \(gallery.commit.prefix(7)) \u{00B7} added "
                     + gallery.at.formatted(.dateTime.month(.abbreviated).day()))
                SettingsDivider()
                updates(gallery)
                if let before = gallery.before {
                    SettingsDivider()
                    HStack(spacing: 12) {
                        Text(before).font(TypeScale.body).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text("The version before this one").font(TypeScale.caption).foregroundStyle(Theme.textSecondary)
                        CTButton("Restore") { restore(gallery) }
                            .disabled(busy)
                            .accessibilityLabel("Restore \(before)")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder private func updates(_ gallery: ModEntry.Gallery) -> some View {
        if gallery.changed {
            line("Updates", trailing: "Stopped \u{00B7} you changed it", tone: .plain)
        } else if let newer = gallery.keptOver {
            HStack(spacing: 12) {
                Text("Updates").font(TypeScale.body).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text("You kept \(gallery.version) over \(newer)").font(TypeScale.caption).foregroundStyle(Theme.needsText)
                CTButton("Show \(newer)\u{2026}") { showNewer(gallery) }
                    .disabled(busy || ModsPage.window == nil)
                    .accessibilityHint("Coral checks it again and shows its card in the window")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        } else {
            line("Updates", trailing: "Same powers come in on their own, new ones ask")
        }
    }

    private func restore(_ gallery: ModEntry.Gallery) {
        guard let install = GalleryRecords.app.install(repoID: gallery.repoID) else { return }
        busy = true
        let restored = GalleryInstall.restorePrevious(install, folder: PartsManager.shared.folder, records: .app,
                                                      store: PartBroker.shared.store)
        Task { @MainActor in
            PartsManager.shared.scan()
            await PartsManager.shared.settle()
            busy = false
            let words = switch restored {
            case .all: "Put back \(entry.name) \(gallery.before ?? "")"
            case .keptChanges: "Put back \(entry.name), but kept what you changed in it"
            case .nothing: "Coral couldn't put back \(entry.name) \(gallery.before ?? ""): its files changed while they waited"
            }
            ModsPage.window?.ui.showToast(Toast(text: words))
            AccessibilityNotification.Announcement(words).post()
            version += 1
            changed()
        }
    }

    private func showNewer(_ gallery: ModEntry.Gallery) {
        busy = true
        ModsPage.window?.window.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            await GalleryUpdates.shared.check(gallery.repoID)
            busy = false
            changed()
        }
    }
    #endif

    private func line(_ label: String, trailing: String, tone: ModEntry.Tone = .plain) -> some View {
        HStack(spacing: 12) {
            Text(label).font(TypeScale.body).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
            Spacer()
            Text(trailing)
                .font(TypeScale.caption)
                .foregroundStyle(tone == .plain ? Theme.textSecondary : tone.color)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    // MARK: It can (D3.2)

    private func canDo(_ manifest: PartManifest) -> some View {
        let rows = ModConsentText.rows(manifest, programs: programs)
        return SettingsSection("It can") {
            if rows.isEmpty {
                line("Draw in its place", trailing: "Nothing else, so it never asks")
            }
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
                    } else if let detail = row.detail {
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
                if index == 0, manifest.asksConsent { projectRows(manifest) }
                if index < rows.count - 1 { SettingsDivider() }
            }
        }
    }

    private func title(of row: ModConsentRow, in manifest: PartManifest) -> String {
        guard row.isCommand, let run = manifest.powers.runs.first(where: { ModGrant.powerKey(of: $0, programs: programs) == row.id })
        else { return row.text == ModConsentText.sendsToAgents ? "Send text to an agent" : row.text }
        let words = run.argv.fixedStart.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: " ")
        return run.cwd == "tab" ? "Run \(words) in each agent's worktree" : "Run \(words)"
    }

    /// One switch per project: on is that project's yes (the card asks when no yes carries over), off takes it back.
    @ViewBuilder private func projectRows(_ manifest: PartManifest) -> some View {
        ForEach(projects, id: \.id) { project in
            let grant = ModProjects.allowed(manifest, folder: project.folder)
            SettingsDivider()
            HStack(spacing: 10) {
                Text(project.name)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                Text(ModProjects.words(grant))
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.opacity)
                Spacer()
                if asked.contains(project.id), grant == nil {
                    Text("Coral asks in its window")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.needsText)
                        .transition(.opacity)
                }
                Toggle("", isOn: Binding(get: { grant != nil }, set: { on in
                    Task { @MainActor in
                        await ModProjects.setAllowed(on, manifest: manifest, folder: project.folder)
                        if on, ModProjects.allowed(manifest, folder: project.folder) == nil { asked.insert(project.id) } else { asked.remove(project.id) }
                        version += 1
                        changed()
                    }
                }))
                .toggleStyle(.switch)
                .tint(Theme.coral)
                .labelsHidden()
                .controlSize(.small)
                .disabled(!entry.isOn)
                .accessibilityLabel("\(entry.name) in \(project.name)")
            }
            .padding(.leading, 40)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: This week

    private var thisWeek: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("This week")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            SettingsBox {
                ForEach(Array(week.enumerated()), id: \.element.id) { index, line in
                    if index > 0 { SettingsDivider() }
                    HStack {
                        Text(line.label).font(TypeScale.body).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text((line.count == 1 ? "1 time" : "\(line.count.formatted()) times")
                             + (line.last.map { " \u{00B7} last \($0.formatted(.relative(presentation: .named)))" } ?? ""))
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 8) {
            CTButton("Show files") {
                if let url = PartFiles.modURL(entry.id, in: PartsManager.shared.folder) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            CTButton("History") { ModsPage.openHistory() }
                .disabled(ModsPage.window == nil)
            #if MAKE_IT_YOURS
            // The way in for a mod with no pane to right-click, as for layouts and themes (always a Settings way in).
            // Never one from the gallery: sharing someone else's again is a remix (P8.6).
            if entry.gallery == nil, WorkspaceWindowController.current?.ui.canShare(mod: entry.id) == true {
                CTButton("Share\u{2026}") { WorkspaceUI.shareFromSettings(.mod(entry.id), name: entry.name) }
                    .accessibilityHint("Checks it, then shows what would go public before anything is pushed")
            }
            #endif
            Spacer()
            CTButton("Remove\u{2026}", style: .destructive) { remove() }
                .disabled(busy)
                .accessibilityHint("Moves its files to the Trash and forgets what you allowed it")
        }
    }

    private func remove() {
        Task { @MainActor in
            guard await PrivacyActions.confirm("Remove \(entry.name)?",
                                            "Its files go to the Trash and what you allowed it is forgotten.",
                                            action: "Remove") else { return }
            busy = true
            let result = await ModRemoval.remove(entry.id)
            busy = false
            switch result {
            case .removed:
                AccessibilityNotification.Announcement("Removed \(entry.name)").post()
                removed()
            case .notFound:
                removed()
            case .failed:
                await PrivacyActions.tell("Coral couldn't move \(entry.name) to the Trash", "Its files are where they were.")
            }
        }
    }

    // MARK: Loading

    private func load() async {
        // Every project Coral holds, read where the stored data is (the view never names the database).
        projects = GitHubSetup.shared.knownProjects().filter { !$0.folder.isEmpty }
        week = ModWeek.lines(PartBroker.shared.store.uses(mod: entry.id, limit: 20_000))
        if let manifest = entry.manifest, case .success(let found) = await PartBroker.shared.pinPrograms(for: manifest) {
            programs = found
        }
    }
}
