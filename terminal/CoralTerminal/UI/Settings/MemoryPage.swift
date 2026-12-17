#if CORAL_MEMORY
import AppKit
import SwiftUI

/// `Settings -> Memory` (`MEM4.1`): separable extension controls, `0.8 s` arming trust-layer consent,
/// per-agent switches across all 6 agents, Claude Code status, past-sessions learning with `$2` cap,
/// full browser (including `USER.md`, `archive.md`, and `missions/*.md`), FTS5 search, inline edit,
/// two-choice Forget + 10 s Undo, Never-save list, per-project opt-out + Forget project, and Delete everything.
struct MemoryPage: View {
    @Bindable var model: MemoryPageModel = .shared
    @State private var hooksOn = AgentHooks.default.isOn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let enabledRow = "memory.enabled"
    nonisolated static let learnRow = "memory.learn"
    nonisolated static let injectRow = "memory.inject"
    nonisolated static let retentionRow = "memory.retention"
    nonisolated static let agentsRow = "memory.agents"
    nonisolated static let antigravityGlobalRow = "memory.antigravityGlobal"
    nonisolated static let firstRunRow = "memory.firstRun"
    nonisolated static let browserRow = "memory.browser"
    nonisolated static let neverSaveRow = "memory.neverSave"
    nonisolated static let projectsRow = "memory.projects"
    nonisolated static let deleteAllRow = "memory.deleteAll"

    private var canManageExistingNotes: Bool {
        model.binaryAvailable && (model.state.enabled || model.existsOnDisk)
    }

    var body: some View {
        ZStack(alignment: .top) {
            SettingsPageView(page: .memory) {
                extensionSection

                if let error = model.lastError, !model.askingConsent {
                    Text(error)
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.failure)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }

                Group {
                    howItWorksSection
                    agentsSection
                    pastSessionsSection
                }
                .disabled(!model.state.enabled || !model.binaryAvailable)
                .opacity(model.state.enabled && model.binaryAvailable ? 1 : 0.48)
                .animation(reduceMotion ? nil : Motion.standard, value: model.state.enabled)

                Group {
                    browserAndSearchSection
                    neverSaveSection
                    projectsSection
                }
                .disabled(!canManageExistingNotes)
                .opacity(canManageExistingNotes ? 1 : 0.48)
                .animation(reduceMotion ? nil : Motion.standard, value: canManageExistingNotes)

                storageAndDeleteSection
            }
            .disabled(model.askingConsent)
            .accessibilityHidden(model.askingConsent)

            TrustPageSheet(item: model.askingConsent ? 1 : nil, top: 18) { _ in
                MemoryConsentCard(model: model)
            }
        }
        .animation(reduceMotion ? nil : Motion.standard, value: model.askingConsent)
        .animation(reduceMotion ? nil : Motion.standard, value: model.undoBanner?.id)
        .task {
            await model.reload()
        }
        .onAppear {
            hooksOn = AgentHooks.default.isOn
            installConsentKeyInterceptor()
            model.startLiveWatch()
        }
        .onDisappear {
            model.cancelConsent()
            model.stopTasks()
            SettingsWindowController.shared.state.clearInterceptKey(for: .memory)
            SettingsWindowController.shared.state.clearGoBack(for: .memory)
        }
        .onReceive(NotificationCenter.default.publisher(for: MemoryExtension.changed)) { _ in
            guard !model.isPerformingMutation else { return }
            Task { await model.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard (note.object as? NSWindow) === SettingsWindowController.shared.settingsWindow,
                  !model.isPerformingMutation,
                  !model.isEditingFile,
                  !model.askingConsent else { return }
            Task { await model.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AgentHooks.changed)) { _ in
            hooksOn = AgentHooks.default.isOn
        }
        .onChange(of: model.undoBanner?.id) { _, next in
            guard next != nil, let banner = model.undoBanner else { return }
            let words = banner.neverSaved
                ? "Forgot note and added to Never save. Undo is available for 10 seconds."
                : "Forgot note. Undo is available for 10 seconds."
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue]
            )
        }
    }

    private func installConsentKeyInterceptor() {
        SettingsWindowController.shared.state.setGoBack(for: .memory) { [weak model] in
            guard let model, model.askingConsent else { return false }
            model.cancelConsent()
            return true
        }
        SettingsWindowController.shared.state.setInterceptKey(for: .memory) { [weak model] event in
            guard let model else { return false }
            return model.handleConsentKeyEvent(event)
        }
    }

    // MARK: - 1. Extension switch, Hooks dependency & Claude status

    private var extensionSection: some View {
        SettingsSection {
            SettingsRow(
                id: Self.enabledRow,
                label: "Coral Memory",
                detail: model.binaryAvailable
                    ? "Carries your preferences and project decisions across agent sessions. Off attaches nothing."
                    : "Coral Memory helper is not bundled in this build."
            ) {
                Toggle("", isOn: Binding(
                    get: { model.state.enabled },
                    set: { next in Task { await model.requestSetEnabled(next) } }
                ))
                .toggleStyle(.switch)
                .tint(Theme.coral)
                .labelsHidden()
                .controlSize(.small)
                .disabled(!model.binaryAvailable)
                .accessibilityLabel("Coral Memory")
                .accessibilityHint("Turns Coral Memory on or off across picked agents")
            }

            if model.state.enabled, !hooksOn {
                SettingsDivider()
                SettingsRow(
                    id: "memory.hooksOff",
                    label: "Agent hooks are off",
                    detail: "Turn on Show agents' state so Coral can attach Memory hooks and search tools at session start."
                ) {
                    HStack(spacing: 10) {
                        StatusWord(word: "Agent hooks off", color: Theme.needs)
                        CTButton("Turn on") {
                            try? AgentHooks.default.setOn(true)
                            hooksOn = AgentHooks.default.isOn
                            Task { await AgentHooks.refreshForThisMac() }
                        }
                        .accessibilityLabel("Turn on agent hooks")
                    }
                }
                .detailColor(Theme.needsText)
            }

            if model.loaded, !model.claudeAvailable, (model.state.enabled || model.state.consentAnswered) {
                SettingsDivider()
                SettingsRow(
                    id: "memory.claudeStatus",
                    label: "Needs Claude Code signed in",
                    detail: "Background learning runs claude -p on your login. Existing notes and search still work."
                ) {
                    HStack(spacing: 10) {
                        StatusWord(word: "Claude Code missing", color: Theme.needs)
                        CTButton("How to install") {
                            NSWorkspace.shared.open(InstalledAgents.installURL(.claudeCode))
                        }
                        .accessibilityLabel("How to install Claude Code")
                    }
                }
                .detailColor(Theme.needsText)
            } else if model.loaded, model.state.enabled, model.claudeAvailable {
                SettingsDivider()
                SettingsRow(
                    id: "memory.claudeReady",
                    label: "Learning model",
                    detail: "Uses Claude Code (Haiku, low effort, up to 40 runs a day) on your login."
                ) {
                    StatusWord(
                        word: model.workerRunning ? "Learning now" : "Ready",
                        color: Theme.done
                    )
                }
            }
        }
    }

    // MARK: - 2. How Memory works

    private var howItWorksSection: some View {
        SettingsSection("How it works") {
            SettingsToggleRow(
                id: Self.learnRow,
                isOn: Binding(
                    get: { model.state.wantsLearn },
                    set: { next in Task { await model.setLearn(next) } }
                )
            )
            SettingsDivider()
            SettingsToggleRow(
                id: Self.injectRow,
                isOn: Binding(
                    get: { model.state.wantsInject },
                    set: { next in Task { await model.setInject(next) } }
                )
            )
            SettingsDivider()
            SettingsMenuRow(
                id: Self.retentionRow,
                selection: Binding(
                    get: { model.state.retentionDays },
                    set: { days in Task { await model.setRetentionDays(days) } }
                )
            ) {
                Text("30 days").tag(30)
                Text("90 days").tag(90)
                Text("180 days").tag(180)
                Text("365 days").tag(365)
            }
        }
    }

    // MARK: - 3. Agents (all 6 + Antigravity global opt-in)

    private var agentsSection: some View {
        SettingsSection("Agents") {
            ForEach(Array(MemoryExtension.offeredAgents.enumerated()), id: \.element) { idx, kind in
                if idx > 0 { SettingsDivider() }
                let picked = model.state.pickedAgents.contains(kind)
                SettingsRow(
                    id: idx == 0 ? Self.agentsRow : "memory.agent.\(kind.rawValue)",
                    label: kind.displayName,
                    detail: MemoryVendorInfo.sharingLine(for: kind)
                ) {
                    AgentIcon(kind: kind, size: 22)
                } trailing: {
                    Toggle("", isOn: Binding(
                        get: { picked },
                        set: { next in Task { await model.setAgentPicked(kind, on: next) } }
                    ))
                    .toggleStyle(.switch)
                    .tint(Theme.coral)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Memory in \(kind.displayName)")
                    .accessibilityHint(MemoryVendorInfo.sharingLine(for: kind))
                }
                .alsoPulses(Self.agentsRow)
                .alsoPulses(kind == .antigravity && !picked ? Self.antigravityGlobalRow : Self.agentsRow)

                if kind == .antigravity, picked {
                    SettingsDivider()
                    SettingsToggleRow(
                        id: Self.antigravityGlobalRow,
                        isOn: Binding(
                            get: { model.state.antigravityGlobal },
                            set: { next in Task { await model.setAntigravityGlobal(next) } }
                        )
                    )
                }
            }
        }
    }

    // MARK: - 4. Past sessions (First-run learning with $2 cap)

    private var pastSessionsSection: some View {
        SettingsSection("Past sessions") {
            SettingsRow(
                id: Self.firstRunRow,
                label: "Learn from past sessions",
                detail: firstRunDetailLine
            ) {
                HStack(spacing: 8) {
                    if model.isFirstRunActive {
                        CTButton("Stop") {
                            Task { await model.stopFirstRun() }
                        }
                        .accessibilityLabel("Stop learning from past sessions")
                    } else {
                        CTButton(model.estimatingFirstRun ? "Counting\u{2026}" : "Estimate") {
                            Task { await model.estimateFirstRun() }
                        }
                        .disabled(model.estimatingFirstRun)
                        .accessibilityLabel("Estimate past sessions learning cost")

                        CTButton(model.startingFirstRun ? "Starting\u{2026}" : "Start", style: .coral) {
                            Task { await model.startFirstRun() }
                        }
                        .disabled(!model.claudeAvailable || !model.state.wantsLearn || model.startingFirstRun)
                        .accessibilityLabel("Start learning from past sessions")
                    }
                }
            }
        }
    }

    private var firstRunDetailLine: String {
        if model.isFirstRunActive, let fr = model.firstRun {
            return "Running: \(fr.runs) runs completed, \(fr.learned) notes saved across \(fr.sessions) sessions (capped at $2.00)."
        }
        if let est = model.firstRunEstimate {
            if est.sessions == 0 {
                return "No unlearned past sessions in the last \(model.state.retentionDays) days."
            }
            let cost = String(format: "$%.2f", min(est.dollars, est.capDollars))
            let cap = String(format: "$%.2f", est.capDollars)
            return "\(est.sessions) \(est.sessions == 1 ? "session" : "sessions") across \(est.projects) \(est.projects == 1 ? "project" : "projects") \u{00B7} about \(cost) (hard cap \(cap), ~\(est.minutes) min)."
        }
        if let fr = model.firstRun {
            switch fr.status {
            case "done":
                return "Completed: learned \(fr.learned) \(fr.learned == 1 ? "note" : "notes") from \(fr.sessions) past \(fr.sessions == 1 ? "session" : "sessions")."
            case "capped":
                return "Reached the $2.00 cost cap after saving \(fr.learned) \(fr.learned == 1 ? "note" : "notes") across \(fr.sessions) \(fr.sessions == 1 ? "session" : "sessions")."
            case "stopped":
                return "Stopped after saving \(fr.learned) \(fr.learned == 1 ? "note" : "notes") across \(fr.sessions) \(fr.sessions == 1 ? "session" : "sessions")."
            case "failed":
                return "Stopped early because Claude Code couldn't finish a batch. Saved \(fr.learned) \(fr.learned == 1 ? "note" : "notes")."
            default:
                break
            }
        }
        return "Scans recent transcripts on this Mac with a hard $2.00 cost cap."
    }

    // MARK: - 5. Browser (including USER.md, archive.md, missions/*.md), Search, Inline Edit, Forget + 10 s Undo

    private var browserAndSearchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notes and search")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityAddTraits(.isHeader)

            if let banner = model.undoBanner {
                undoBannerView(banner)
            }

            searchBar

            if !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResultsBox
            }

            browserSplitBox
        }
    }

    private func undoBannerView(_ banner: MemoryPageModel.UndoBanner) -> some View {
        HStack(spacing: 10) {
            Icon(.undo, size: 14)
                .foregroundStyle(Theme.coral)
                .accessibilityHidden(true)
            Text(banner.neverSaved ? "Forgot note and added to Never save." : "Forgot note.")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 8)
            CTButton("Undo", style: .coral) {
                Task { await model.undoForget() }
            }
            .accessibilityLabel("Undo forgetting note")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.coral.opacity(0.10), in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.coralHairline, lineWidth: 1))
        .transition(.opacity)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Icon(.search, .small, .medium)
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            TextField(
                "Search notes and past sessions",
                text: Binding(
                    get: { model.searchQuery },
                    set: { model.updateSearchQuery($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.textPrimary)
            .accessibilityLabel("Search notes and past sessions")

            if !model.searchQuery.isEmpty {
                Button {
                    model.updateSearchQuery("")
                } label: {
                    Icon(.cancelCircle, .regular)
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear memory search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
    }

    private var searchResultsBox: some View {
        SettingsBox {
            if model.searching {
                SettingsRow(id: "memory.search.loading", label: "Searching\u{2026}", detail: nil) {
                    EmptyView()
                }
            } else if model.noteHits.isEmpty && model.sessionHits.isEmpty {
                SettingsRow(id: "memory.search.empty", label: "Nothing matches", detail: nil) {
                    EmptyView()
                }
            } else {
                ForEach(model.noteHits) { hit in
                    if hit.index > 0 { SettingsDivider() }
                    SettingsRow(
                        id: "memory.hit.\(hit.index)",
                        label: hit.cleanLine,
                        detail: hit.path
                    ) {
                        HStack(spacing: 6) {
                            CTButton("Open") {
                                Task {
                                    model.updateSearchQuery("")
                                    await model.selectFile(hit.path)
                                }
                            }
                            .accessibilityLabel("Open \(hit.path)")
                            CTButton("Forget") {
                                Task {
                                    await model.forget(
                                        line: hit.line,
                                        shownLine: hit.cleanLine,
                                        in: hit.path,
                                        neverSave: false
                                    )
                                }
                            }
                            .accessibilityLabel("Forget note from \(hit.path)")
                            CTButton("Never save") {
                                Task {
                                    await model.forget(
                                        line: hit.line,
                                        shownLine: hit.cleanLine,
                                        in: hit.path,
                                        neverSave: true
                                    )
                                }
                            }
                            .accessibilityLabel("Forget and never save note from \(hit.path)")
                        }
                    }
                }
                if !model.noteHits.isEmpty && !model.sessionHits.isEmpty {
                    SettingsDivider()
                }
                ForEach(Array(model.sessionHits.enumerated()), id: \.element.id) { idx, session in
                    if idx > 0 { SettingsDivider() }
                    let sessionTitle = session.title ?? session.goal ?? session.now ?? "Session \(session.id.prefix(8))"
                    let projectLabel = session.folder.isEmpty ? "Unknown folder" : URL(fileURLWithPath: session.folder).lastPathComponent
                    SettingsRow(
                        id: "memory.sessionHit.\(session.id)",
                        label: sessionTitle,
                        detail: "\(session.agent) \u{00B7} \(projectLabel) \u{00B7} \(session.lastActiveAt.formatted(.dateTime.month(.abbreviated).day()))"
                    ) {
                        TrailingWord("Past session")
                    }
                }
            }
        }
    }

    private var browserSplitBox: some View {
        SettingsBox {
            SettingsRow(
                id: Self.browserRow,
                label: "Files in Memory",
                detail: "Includes USER.md, project INDEX.md and decisions.md, mission summaries, and archive.md."
            ) {
                TrailingWord("\(model.files.filter(\.exists).count) on disk")
            }
            SettingsDivider()
            HStack(alignment: .top, spacing: 0) {
                MemoryCappedHeight(height: 360) {
                    ViewThatFits(in: .vertical) {
                        fileSidebar
                        ScrollView {
                            fileSidebar
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                .frame(width: 196)
                Rectangle()
                    .fill(Theme.hairline(0.06))
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                    .accessibilityHidden(true)
                selectedFilePane
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minHeight: 240)
        }
    }

    private var fileSidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.files) { entry in
                let selected = entry.path == model.selectedPath
                Button {
                    Task { await model.selectFile(entry.path) }
                } label: {
                    HStack(spacing: 8) {
                        Icon(entry.path == "USER.md" ? .sparkles : .file, size: 14)
                            .foregroundStyle(selected ? Theme.coral : Theme.textTertiary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.path == "USER.md" ? "USER.md" : "\(entry.groupTitle) / \(entry.title)")
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                                .lineLimit(1)
                            Text(entry.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(selected ? Theme.overlay(0.09) : .clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entry.groupTitle) \(entry.title), \(entry.subtitle)")
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(8)
    }

    @ViewBuilder
    private var selectedFilePane: some View {
        if let file = model.currentFile {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(file.path)
                        .font(TypeScale.mono(11.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if model.isEditingFile {
                        CTButton("Cancel") {
                            model.cancelEditing()
                        }
                        CTButton(model.savingEdit ? "Saving\u{2026}" : "Save", style: .coral) {
                            Task { await model.saveEdit() }
                        }
                        .disabled(model.savingEdit)
                    } else {
                        CTButton(file.exists ? "Edit" : "Create") {
                            model.beginEditing()
                        }
                        .accessibilityLabel(file.exists ? "Edit \(file.path)" : "Create \(file.path)")
                    }
                }

                if model.isEditingFile {
                    TextEditor(text: $model.editDraft)
                        .font(TypeScale.mono(12))
                        .foregroundStyle(Theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 170)
                        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                        .accessibilityLabel("Edit \(file.path)")
                } else if !file.exists || file.displayRows.isEmpty {
                    Text(file.path == "USER.md"
                         ? "No global directives saved yet. Click Create to add preferences that apply across every project."
                         : "This file is empty.")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.top, 6)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(file.displayRows) { row in
                            switch row {
                            case .heading(_, let level, let text):
                                Text(text)
                                    .font(.system(size: level == 1 ? 13.5 : 12, weight: .semibold))
                                    .foregroundStyle(Theme.textSecondary)
                                    .padding(.top, level == 1 ? 2 : 6)
                                    .accessibilityAddTraits(.isHeader)
                            case .prose(_, let text):
                                Text(text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            case .bullet(let item):
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\u{2022} " + item.shownLine)
                                        .font(.system(size: 12.5))
                                        .strikethrough(item.isSuperseded, color: Theme.textTertiary)
                                        .foregroundStyle(item.isSuperseded ? Theme.textTertiary : Theme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    HStack(spacing: 5) {
                                        CTButton("Forget") {
                                            Task {
                                                await model.forget(
                                                    line: item.rawLine,
                                                    shownLine: item.shownLine,
                                                    in: file.path,
                                                    neverSave: false
                                                )
                                            }
                                        }
                                        .accessibilityLabel("Forget \(item.shownLine)")
                                        CTButton("Never save") {
                                            Task {
                                                await model.forget(
                                                    line: item.rawLine,
                                                    shownLine: item.shownLine,
                                                    in: file.path,
                                                    neverSave: true
                                                )
                                            }
                                        }
                                        .accessibilityLabel("Forget and never save \(item.shownLine)")
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
            }
            .padding(12)
        } else {
            Text("Select a file on the left.")
                .font(TypeScale.rowSubtitle)
                .foregroundStyle(Theme.textTertiary)
                .padding(12)
        }
    }

    // MARK: - 6. Never-save list

    private var neverSaveSection: some View {
        SettingsSection("Never save") {
            SettingsRow(
                id: Self.neverSaveRow,
                label: "Rules Coral will never learn again",
                detail: "Add a topic or phrase to block future learning across sessions."
            ) {
                HStack(spacing: 6) {
                    TextField("Never save\u{2026}", text: $model.newNeverSaveText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 8)
                        .frame(width: 180, height: 26)
                        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                        .onSubmit {
                            Task { await model.addNeverSave() }
                        }
                        .accessibilityLabel("Rule never to save")
                    CTButton("Add") {
                        Task { await model.addNeverSave() }
                    }
                    .disabled(model.newNeverSaveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Add never-save rule")
                }
            }

            ForEach(model.neverSaveItems) { item in
                SettingsDivider()
                SettingsRow(
                    id: "memory.neverSave.\(item.id)",
                    label: item.text,
                    detail: item.folder.isEmpty ? "Every project" : item.folder
                ) {
                    CTButton("Remove") {
                        Task { await model.removeNeverSave(item.id) }
                    }
                    .accessibilityLabel("Remove never-save rule \(item.text)")
                }
            }
        }
    }

    // MARK: - 7. Per-project opt-out & Forget this project

    private var projectsSection: some View {
        SettingsSection("Projects") {
            SettingsRow(
                id: Self.projectsRow,
                label: "Per-project Memory",
                detail: "Turn Memory off for a repo, or scrub every saved note and git revision for a project."
            ) {
                if model.projects.isEmpty {
                    TrailingWord("None yet")
                }
            }

            ForEach(model.projects) { project in
                SettingsDivider()
                SettingsRow(
                    id: "memory.project.\(project.id)",
                    label: project.name,
                    detail: project.root.isEmpty
                        ? (project.folder ?? "")
                        : MemoryVendorInfo.shownPath(for: URL(fileURLWithPath: project.root))
                ) {
                    HStack(spacing: 10) {
                        if !project.root.isEmpty {
                            Toggle("", isOn: Binding(
                                get: { !project.excluded },
                                set: { included in
                                    Task { await model.setProjectIncluded(project, included: included) }
                                }
                            ))
                            .toggleStyle(.switch)
                            .tint(Theme.coral)
                            .labelsHidden()
                            .controlSize(.small)
                            .accessibilityLabel("Memory in \(project.name)")
                        }
                        if project.hasStoredNotes {
                            CTButton("Forget project\u{2026}", style: .destructive) {
                                confirmForgetProject(project)
                            }
                            .accessibilityLabel("Forget all saved memory for \(project.name)")
                        }
                    }
                }
            }
        }
    }

    private func confirmForgetProject(_ project: MemoryPageModel.ProjectItem) {
        Task { @MainActor in
            let yes = await PrivacyActions.confirm(
                "Forget everything Coral learned in \(project.name)?",
                "Deletes this project's notes, decisions, archive, git history and session index summaries. Your repository files are untouched.",
                action: "Forget Project"
            )
            guard yes else { return }
            await model.forgetProject(project, excludeFuture: project.excluded)
        }
    }

    // MARK: - 8. Storage & Delete everything

    private var storageAndDeleteSection: some View {
        SettingsBox {
            SettingsRow(
                id: "memory.storage",
                label: "Stored on this Mac",
                detail: "\(model.shownRootPath) \u{00B7} \(model.existsOnDisk ? "owner-only 0700" : "not created yet")"
            ) {
                CTButton("Show in Finder") {
                    model.showInFinder()
                }
                .accessibilityLabel("Show Memory folder in Finder")
            }
            SettingsDivider()
            SettingsRow(
                id: Self.deleteAllRow,
                label: "Delete all Memory data",
                detail: "Deletes every note, archive, git history and session index, and turns Coral Memory off."
            ) {
                CTButton("Delete everything\u{2026}", style: .destructive) {
                    confirmDeleteEverything()
                }
                .disabled(!model.existsOnDisk && !model.state.enabled)
                .opacity(model.existsOnDisk || model.state.enabled ? 1 : 0.5)
                .accessibilityLabel("Delete all Coral Memory data")
            }
        }
    }

    private func confirmDeleteEverything() {
        Task { @MainActor in
            let yes = await PrivacyActions.confirm(
                "Delete all Coral Memory data?",
                "Deletes \(model.shownRootPath), including USER.md, every project's notes and archive, git history, never-save rules, and session index, and turns Coral Memory off. This can't be undone.",
                action: "Delete Everything"
            )
            guard yes else { return }
            await model.deleteEverything()
        }
    }
}
#endif
