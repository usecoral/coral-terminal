#if MISSIONS
import AppKit
import SwiftUI
import TerminalKit

/// The live cards of every mission, by lead tab (MS3.1). The guard's sync (`AgentActs.syncGuard`) refreshes it after
/// every mission write, so the card moves with the store.
@MainActor @Observable
final class MissionCards {
    static let shared = MissionCards()

    private(set) var byLead: [String: [MissionLiveContent]] = [:]
    /// The store's mission and steps behind each card, for the edit form's draft (MS3.3).
    @ObservationIgnored private(set) var records: [String: (mission: Mission, steps: [MissionStep])] = [:]
    /// The card whose edit form is open: one at a time, and it stays open while the card refreshes.
    var editing: String?
    /// Steps whose agents an edit just restarted: their rows pulse once (Figma M1.2's motion).
    private(set) var pulsing: Set<String> = []
    /// MS3.4: a version waiting for the person's keep-or-clean on a changed step with work (the lead's, or Undo's).
    var pending: [String: Pending] = [:]
    /// Cards whose Show version N is open.
    var showingPrevious: Set<String> = []
    /// MS3.5: the plan open in the reading pane, in the window that holds its lead.
    private(set) var reading: (mission: String, lead: String)?

    func openPlan(_ mission: String) {
        guard let lead = records[mission]?.mission.record.leadTab else { return }
        reading = (mission, lead)
    }

    func closePlan() { reading = nil }

    struct Pending {
        var draft: MissionEdit.Draft
        var by: MissionChange.By
        /// The changed steps with work, by id, in the card's order.
        var asks: [String]
        var answers: [String: MissionEdit.Keep] = [:]
        /// The lead's briefs and plan, written once it applies.
        var words: (steps: [FaceMissionStep], body: String?)?
    }

    func cards(lead tab: String) -> [MissionLiveContent] { byLead[tab] ?? [] }

    /// Every mission not landed, as its lead's cards, oldest first.
    func update(missions: [Mission], steps: [MissionStep], previous: [String: MissionChange.Previous] = [:],
                meters: [String: [MissionSpend.Meter]] = [:]) {
        var next: [String: [MissionLiveContent]] = [:]
        var held: [String: (mission: Mission, steps: [MissionStep])] = [:]
        for mission in missions.sorted(by: { $0.record.created < $1.record.created }) {
            guard let lead = mission.record.leadTab, mission.state != .landed else { continue }
            next[lead, default: []].append(MissionLiveContent(mission: mission, steps: steps, previous: previous[mission.id],
                                                              meters: meters[mission.id] ?? []))
            held[mission.id] = (mission, steps.filter { $0.record.missionID == mission.id })
        }
        records = held
        if next != byLead { byLead = next }
        // A form whose mission can no longer be edited closes (stopped, landing, gone).
        if let id = editing, held[id].map({ !MissionEdit.editable.contains($0.mission.state) }) ?? true { editing = nil }
        // A held version whose plan moved on (or that can no longer apply) is dropped: Apply would refuse it.
        for (id, version) in pending {
            guard let mission = held[id]?.mission, MissionEdit.editable.contains(mission.state),
                  mission.record.planVersion == version.draft.planVersion else { pending[id] = nil; continue }
        }
    }

    func restarted(_ steps: Set<String>) {
        guard !steps.isEmpty else { return }
        pulsing.formUnion(steps)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            pulsing.subtract(steps)
        }
    }

    func clear() {
        records = [:]
        editing = nil
        pending = [:]
        reading = nil
        if !byLead.isEmpty { byLead = [:] }
    }
}

/// The card's own colors (Figma M1): the ask cards' text and fills, on a plain card.
enum MissionCardStyle {
    static let fill = Theme.dynamic(light: (0xFFFFFF, 1), dark: (0x1F1F23, 1))
    static let hairline = Theme.dynamic(light: (0x000000, 0.07), dark: (0xFFFFFF, 0.09), contrast: Theme.edge)
    static let table = Theme.dynamic(light: (0x000000, 0.04), dark: (0x000000, 0.28))
    static let tableHairline = Theme.dynamic(light: (0x000000, 0.07), dark: (0xFFFFFF, 0.08), contrast: Theme.edge)
    static let divider = Theme.dynamic(light: (0x000000, 0.07), dark: (0xFFFFFF, 0.06))
    static let chip = Theme.dynamic(light: (0x000000, 0.04), dark: (0xFFFFFF, 0.06))
    static let chipHairline = Theme.dynamic(light: (0x000000, 0.07), dark: (0xFFFFFF, 0.08))
    static let waitsChip = Theme.dynamic(light: (0x000000, 0.04), dark: (0xFFFFFF, 0.05))
    static let folderFont = Font.system(size: 12, design: .monospaced)
    /// M1.3's marks: blue for a change, green for a new step.
    static let changed = Theme.dynamic(light: 0x0A6FD6, dark: 0x0A84FF)
    static let added = Theme.dynamic(light: 0x1A8F3C, dark: 0x32D74B)

    static func dot(_ status: MissionLiveContent.Status) -> Color {
        switch status {
        case .working, .inReview: Theme.dynamic(light: 0x0A6FD6, dark: 0x0A84FF)
        case .needsYou: Theme.needs
        case .done: Theme.dynamic(light: 0x1A8F3C, dark: 0x32D74B)
        case .failed: Theme.failure
        case .finishing: Theme.dynamic(light: 0xB25E00, dark: 0xFFB340)
        }
    }
}

/// M1: "Started 2 agents", the shape and why, the steps with status and agent, the facts, Edit, Undo split and Stop.
struct MissionLiveCard: View {
    let card: MissionLiveContent
    /// The newest card that can stop takes ⌥⌘. and ⌥⌘E (one key, one card).
    var takesKeys: Bool
    /// The lead's name ("Claude 3"), for the edit form's hint.
    var leadName: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if MissionCards.shared.editing == card.id, let held = MissionCards.shared.records[card.id] {
            MissionEditForm(mission: held.mission, original: held.steps, leadName: leadName) {
                MissionCards.shared.editing = nil
            }
            .transition(.opacity)
        } else {
            live.transition(.opacity)
        }
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            VStack(alignment: .leading, spacing: 10) {
                Text(card.shape)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AskStyle.primary)
                Text(card.reason)
                    .font(.system(size: 13))
                    .foregroundStyle(AskStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            table
            if showingPrevious, card.change != nil { previousTable.transition(.opacity.combined(with: .move(edge: .top))) }
            if let pending = MissionCards.shared.pending[card.id] { pendingAsks(pending).transition(.opacity) }
            if !card.facts.isEmpty { facts }
            buttons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: AskStyle.maxWidth, alignment: .leading)
        .background(MissionCardStyle.fill, in: .rect(cornerRadius: AskStyle.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AskStyle.cardRadius, style: .continuous)
                .strokeBorder(MissionCardStyle.hairline, lineWidth: 1)
        }
        .textSelection(.disabled)
        .animation(AskStyle.motion(reduceMotion), value: card)
        .animation(AskStyle.motion(reduceMotion), value: showingPrevious)
        .animation(AskStyle.motion(reduceMotion), value: MissionCards.shared.pending[card.id]?.asks)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.spoken)
    }

    private var header: some View {
        HStack(spacing: 8) {
            CoralMarkSmall()
            Text(headerWords)
                .font(AskStyle.headerFont)
                .foregroundStyle(AskStyle.primary)
                .lineLimit(1)
                .contentTransition(.opacity)
            Spacer(minLength: 8)
            if let change = card.change {
                HStack(spacing: 0) {
                    Text(change.applied + " · ")
                    Button(showingPrevious ? "Hide version \(change.previous)" : "Show version \(change.previous)") {
                        if showingPrevious { MissionCards.shared.showingPrevious.remove(card.id) }
                        else { MissionCards.shared.showingPrevious.insert(card.id) }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AskStyle.secondary)
                    .accessibilityHint("Shows the plan as it was before this change, under the steps.")
                }
                .font(AskStyle.hintFont)
                .foregroundStyle(AskStyle.tertiary)
                .lineLimit(1)
                .transition(.opacity)
                Text("·").font(AskStyle.hintFont).foregroundStyle(AskStyle.tertiary)
                readPlan("Read plan")
            } else {
                readPlan("Read full plan")
            }
        }
        .frame(height: 20)
    }

    /// The card's keys, except while a plan's reading pane is open over it (its Edit takes ⌥⌘E there).
    private var keys: Bool { takesKeys && MissionCards.shared.reading == nil }

    /// MS3.5: opens plan.md in the reading pane (M1.4).
    private func readPlan(_ words: String) -> some View {
        Button(words) { MissionCards.shared.openPlan(card.id) }
            .buttonStyle(.plain)
            .font(AskStyle.hintFont)
            .foregroundStyle(AskStyle.secondary)
            .accessibilityHint("Opens the plan: its goal, approach, each step's brief and its risks.")
    }

    /// M1.3: "Plan from Claude 3 · version 2" once the plan has changed; the state's words before.
    /// Whether Coral may read this Mac's plan usage, which the spend limit needs (read in body, so the card follows it).
    static var usageAccess: Bool { TerminalUsage.app.consented && !TerminalUsage.app.isSample }

    private var headerWords: String {
        guard let change = card.change, change.by != .undoSplit else { return card.header }
        return "Plan from \(leadName ?? "the lead") · version \(card.version)"
    }

    private var showingPrevious: Bool { MissionCards.shared.showingPrevious.contains(card.id) }

    private var table: some View {
        VStack(spacing: 0) {
            ForEach(Array(card.rows.enumerated()), id: \.element.id) { index, row in
                MissionCardRow(row: row, pulsing: MissionCards.shared.pulsing.contains(row.id))
                    .overlay(alignment: .top) {
                        if index > 0 { MissionCardStyle.divider.frame(height: 1) }
                    }
                    .transition(row.stopped && !reduceMotion ? .opacity.combined(with: .move(edge: .top)) : .opacity)
            }
        }
        .background(MissionCardStyle.table, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MissionCardStyle.tableHairline, lineWidth: 1)
        }
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
    }

    /// Show version N: the version before, quieter, with the steps it dropped.
    private var previousTable: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Version \(card.change!.previous)" + (card.change!.removed.isEmpty ? ""
                 : " · removed since: " + MissionLiveContent.list(card.change!.removed)))
                .font(AskStyle.hintFont)
                .foregroundStyle(AskStyle.tertiary)
            VStack(spacing: 0) {
                ForEach(Array(card.previousRows.enumerated()), id: \.element.id) { index, row in
                    MissionCardRow(row: row)
                        .overlay(alignment: .top) { if index > 0 { MissionCardStyle.divider.frame(height: 1) } }
                }
            }
            .opacity(0.7)
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(MissionCardStyle.tableHairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Version \(card.change!.previous)")
    }

    /// A held version (the lead's, or Undo's): each changed step with work asks keep or clean, as Edit does (M1.2).
    private func pendingAsks(_ pending: MissionCards.Pending) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(pending.by == .undo ? "Undo restarts a step that has work:"
                 : "\(leadName ?? "The lead")'s version \(pending.draft.planVersion + 1) restarts a step that has work:")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AskStyle.primary)
            ForEach(pending.asks, id: \.self) { id in
                let title = card.rows.first { $0.id == id }?.title ?? id
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 12.5)).foregroundStyle(AskStyle.strong).lineLimit(1)
                    Spacer(minLength: 8)
                    MissionEditChoice(title: "Keep its work", picked: pending.answers[id] == .work) { answer(id, .work) }
                    MissionEditChoice(title: "Start clean", picked: pending.answers[id] == .clean) { answer(id, .clean) }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .padding(10)
        .background(MissionCardStyle.changed.opacity(0.08), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private func answer(_ step: String, _ keep: MissionEdit.Keep) {
        let mission = card.id
        Task { @MainActor in
            if case .failed(let words) = await AgentActs.shared.answerPending(mission, step: step, keep: keep) {
                WorkspaceWindowController.current?.ui.showToast(Toast(text: words, dot: true))
            }
        }
    }

    private func undo() {
        let mission = card.id
        Task { @MainActor in
            if case .failed(let words) = await AgentActs.shared.undoMissionChange(mission) {
                WorkspaceWindowController.current?.ui.showToast(Toast(text: words, dot: true))
            }
        }
    }

    private var facts: some View {
        HStack(spacing: 16) {
            ForEach(card.facts, id: \.self) { fact in
                let needsUsage = fact == card.limitFact && !Self.usageAccess
                HStack(spacing: 5) {
                    Circle().fill(needsUsage ? AskStyle.amber : AskStyle.tertiary).frame(width: 5, height: 5)
                    Text(needsUsage ? MissionLiveContent.needsUsage : fact)
                        .font(.system(size: 12))
                        .foregroundStyle(AskStyle.strong)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if let budget = card.budget {
                budgetButtons(budget)
            } else {
                liveButtons
            }
        }
        .frame(height: 30)
    }

    /// M5: Add 5% leads; Finish with the vendor with room shows only when one has room; Stop here.
    @ViewBuilder
    private func budgetButtons(_ budget: MissionLiveContent.Budget) -> some View {
        AskButton(title: "Add 5%", key: "⌥⌘↵", role: .primary) { AgentActs.shared.budgetFromCard(card.id, .add) }
            .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: [.command, .option]) : nil)
            .accessibilityHint("Raises this mission's limit by 5% of your week. With room again, it runs on.")
        if let vendor = budget.finishWith {
            AskButton(title: "Finish with \(vendor)", key: nil) { AgentActs.shared.budgetFromCard(card.id, .finish) }
                .accessibilityHint("The paused steps restart on \(vendor) in their own worktrees, keeping their work.")
        }
        AskButton(title: "Stop here", key: "⌥⌘.") { AgentActs.shared.budgetFromCard(card.id, .stop) }
            .keyboardShortcut(keys ? KeyboardShortcut(".", modifiers: [.command, .option]) : nil)
            .accessibilityHint("Stops every agent of this mission. Their branches stay.")
        Spacer(minLength: 8)
        AskHint("Nothing new starts until you pick")
    }

    @ViewBuilder
    private var liveButtons: some View {
            if card.canStart {
                AskButton(title: "Start", key: "⌥⌘↵", role: .primary) { AgentActs.shared.startMissionFromCard(card.id) }
                    .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: [.command, .option]) : nil)
                    .accessibilityHint("Starts the plan's agents. Nothing runs until you do.")
                    .transition(.opacity)
            }
            if card.canEdit {
                AskButton(title: "Edit", key: "⌥⌘E") { MissionCards.shared.editing = card.id }
                    .keyboardShortcut(keys ? KeyboardShortcut("e", modifiers: [.command, .option]) : nil)
                    .accessibilityHint("Turns the card into a form. Steps you change restart; the rest keep going.")
            }
            if card.change != nil, card.canEdit {
                AskButton(title: "Undo changes", key: "⌥⌘Z") { undo() }
                    .keyboardShortcut(keys ? KeyboardShortcut("z", modifiers: [.command, .option]) : nil)
                    .disabled(MissionCards.shared.pending[card.id] != nil)
                    .accessibilityHint("Brings back version \(card.change!.previous). Steps it changes restart; the rest keep going.")
            } else if card.canUndoSplit {
                AskButton(title: "Undo split", key: "⌥⌘Z") { AgentActs.shared.undoSplitFromCard(card.id) }
                    .keyboardShortcut(keys ? KeyboardShortcut("z", modifiers: [.command, .option]) : nil)
                    .accessibilityHint("Stops the other steps; the first step's agent takes the whole plan and gathers their work.")
            }
            if card.canResume {
                AskButton(title: "Resume", key: nil) { AgentActs.shared.resumeMission(card.id) }
            }
            if card.canStop {
                AskButton(title: "Stop", key: "⌥⌘.") { AgentActs.shared.stopMissionFromCard(card.id) }
                    .keyboardShortcut(keys ? KeyboardShortcut(".", modifiers: [.command, .option]) : nil)
                    .accessibilityHint("Stops every agent of this mission. Their branches stay.")
            }
            Spacer(minLength: 8)
            AskHint(card.change?.outcome ?? (card.canStart ? "Ask first is on" : card.canStop ? "Coral asks you only to land" : ""))
    }
}

private struct MissionCardRow: View {
    let row: MissionLiveContent.Row
    /// Its agent just restarted after an edit: the row pulses once.
    var pulsing = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            Text("\(row.number)")
                .font(MissionCardStyle.folderFont)
                .foregroundStyle(AskStyle.tertiary)
            Text(row.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AskStyle.primary)
                .lineLimit(1)
            Text(row.note)
                .font(row.noteIsFolder ? MissionCardStyle.folderFont : .system(size: 12))
                .foregroundStyle(AskStyle.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            ForEach(tags, id: \.self) { tag in
                MissionChangeTag(words: tag, new: isNew)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
            }
            Spacer(minLength: 8)
            if row.stopped {
                Text("Stopped · its branch stays")
                    .font(.system(size: 12))
                    .foregroundStyle(AskStyle.secondary)
            }
            if let status = row.status {
                HStack(spacing: 5) {
                    Circle().fill(MissionCardStyle.dot(status)).frame(width: 6, height: 6)
                    Text(status.words)
                        .font(.system(size: 12))
                        .foregroundStyle(AskStyle.secondary)
                        .contentTransition(.opacity)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            if let waits = row.waits {
                Text(waits)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AskStyle.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(MissionCardStyle.waitsChip, in: .rect(cornerRadius: 6, style: .continuous))
                    .overlay {
                        if waitsChanged {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(MissionCardStyle.changed, lineWidth: 1)
                        }
                    }
            } else if let agent = row.agent {
                ModelChip(agent: agent, model: row.model, changed: row.marks.contains { if case .agent = $0 { true } else { false } })
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, row.stopped ? 6 : 9)
        .frame(minHeight: row.stopped ? 28 : 37)
        .opacity(row.stopped ? 0.5 : 1)
        .background(MissionCardStyle.added.opacity(isNew ? 0.07 : 0))
        .background(MissionEditStyle.focusRing.opacity(pulsing ? 0.12 : 0))
        .scaleEffect(pulsing && !reduceMotion ? 1.01 : 1)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.6), value: pulsing)
        .animation(AskStyle.motion(reduceMotion), value: row.marks)
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.marks.map(\.spoken).joined(separator: ", "))
    }

    private var isNew: Bool { row.marks.contains(.new) }
    /// A changed waits-for shows on its chip, not as a tag (Figma M1.3).
    private var waitsChanged: Bool { row.marks.contains { if case .waits = $0 { true } else { false } } }
    private var tags: [String] { row.marks.filter { if case .waits = $0 { false } else { true } }.map(\.tag) }
}

/// M1.3's tag on a changed row: "was Opus" in blue, "New" in green.
private struct MissionChangeTag: View {
    let words: String
    let new: Bool

    var body: some View {
        let tint = new ? MissionCardStyle.added : MissionCardStyle.changed
        Text(words)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 17)
            .background(tint.opacity(0.14), in: .rect(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The step's agent and model. Edit (⌥⌘E) changes it.
private struct ModelChip: View {
    let agent: String
    let model: String?
    /// M1.3: its agent or model changed in the newest version.
    var changed = false

    var body: some View {
        let kind = AgentTrees.kind(agent, defaultKind: nil)
        HStack(spacing: 5) {
            if let kind { AgentGlyph(kind: kind, size: 14) }
            Text(model ?? kind?.displayName ?? "Your default agent")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AskStyle.strong)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(height: 22)
        .background(MissionCardStyle.chip, in: .rect(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(changed ? MissionCardStyle.changed : MissionCardStyle.chipHairline, lineWidth: 1)
        }
        .accessibilityLabel([kind?.displayName, model].compactMap { $0 }.joined(separator: ", "))
    }
}

#endif

#if MISSIONS && DEBUG
/// `-SampleMissionCard 1`: M1's card with its own sample mission, in a Dark and a Light window, for screenshots.
/// `-SampleMissionCard 2`: the same mission's edit form (M1.2), with a changed step that has work and a folder overlap.
@MainActor
enum MissionCardSample {
    private static var windows: [NSWindow] = []

    static var mission: Mission {
        let t0 = Date()
        return try! Mission(MissionRecord(id: "SAMPLE", projectID: "P", title: "Stripe billing", state: "running",
                                          shape: "split", leadTab: "L", spendLimit: 20, maxAgents: 3,
                                          created: t0, updated: t0, atOnce: 2))
    }

    static var steps: [MissionStep] {
        let t0 = Date()
        func step(_ key: String, _ title: String, _ state: StepState, _ position: Int, _ scope: String, _ agent: String,
                  _ model: String?, _ tab: String?, waits: String? = nil) -> MissionStep {
            var record = MissionStepRecord(id: "SAMPLE-\(key)", missionID: "SAMPLE", position: position, title: title,
                                           state: state.rawValue, scope: [scope], agent: agent, model: model, tabID: tab,
                                           worktree: tab.map { "/tmp/sample/\($0)" }, created: t0, updated: t0)
            record.waitsFor = waits.map { "SAMPLE-\($0)" }
            return try! MissionStep(record)
        }
        return [
            step("web", "Checkout page", .running, 0, "web", "claude", "Opus 5.5 · high", "W1"),
            step("api", "Webhooks and plans table", .running, 1, "api", "codex", "GPT-5.5 · high", "W2"),
            step("review", "Review: each checks the other", .queued, 2, "docs", "codex", nil, nil, waits: "api"),
        ]
    }

    static var card: MissionLiveContent { MissionLiveContent(mission: mission, steps: Array(steps.prefix(2))) }

    /// M1.3: version 2 after "Use Sonnet for checkout, and add an email receipt after webhooks".
    static var changedCard: MissionLiveContent {
        var v2 = mission
        v2.record.planVersion = 2
        var now = steps
        now[0].record.model = "Sonnet 5.5 · high"
        var email = now[1]
        email.record = MissionStepRecord(id: "SAMPLE-email", missionID: "SAMPLE", position: 2, title: "Email receipt",
                                         state: StepState.queued.rawValue, scope: ["mail"], agent: "codex",
                                         model: "GPT-5.5 · high", created: Date(), updated: Date())
        email.record.waitsFor = "SAMPLE-api"
        email.state = .queued
        now[2].record.position = 3
        now[2].record.waitsFor = "SAMPLE-email"
        now.insert(email, at: 2)
        let before = MissionChange.steps(steps, mission: "SAMPLE")
        let previous = MissionChange.Previous(number: 1, steps: before, by: .lead, restarted: ["web"], kept: ["api"])
        return MissionLiveContent(mission: v2, steps: now, previous: previous)
    }

    /// M1.4's plan, as the lead would write it.
    static let planMarkdown = """
        # Stripe billing

        ## Goal

        Paid plans for core-api: a checkout page, Stripe webhooks that keep a plans table in sync, and tests for both.

        ## Approach

        Two writers, split by folder: the checkout UI in web/ and the API and SQL in api/. They share no files. Each \
        gets its own worktree. Codex and Claude review each other's step in a fresh context.

        ## Steps

        1. Checkout page in web/
        2. Webhooks and plans table in api/

        ## Risks

        Webhook secret must stay on the server. Price ids come from the plans table, never hard-coded.

        ## Not in this plan

        Invoices and tax: a later mission.
        """

    static var planDocument: MissionPlanDocument {
        MissionPlanDocument(markdown: planMarkdown, mission: mission, steps: Array(steps.prefix(2)), briefs: [
            "SAMPLE-web": "- Page at /billing with the three plans from api/plans\n- Stripe Checkout redirect; no card data on our server\n- Done when: pnpm test web passes and a test card reaches the success page",
            "SAMPLE-api": "- Webhook endpoint for checkout.session.completed and customer.subscription.*\n- A plans table kept in sync\n- Done when: pnpm test api passes",
        ], agents: ["SAMPLE-web": "Claude 1", "SAMPLE-api": "Codex 1"], lead: "Claude 3",
           path: "~/Library/Application Support/Coral Terminal/missions/SAMPLE/plan.md")
    }

    static func openPlan() {
        for (i, dark) in [true, false].enumerated() {
            let window = NSWindow(contentRect: NSRect(x: 40 + i * 880, y: 120, width: 860, height: 620),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Mission plan" + (dark ? " · Dark" : " · Light")
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MissionPlanPane(mission: "SAMPLE", sample: planDocument)
                .frame(width: 812, height: 576)
                .padding(24)
                .background(Theme.dynamic(light: (0xE8E8EC, 1), dark: (0x0E0E10, 1))))
            window.orderBack(nil)
            windows.append(window)
        }
    }

    /// M1.5: an Ask first plan before the person's Start, nothing running.
    static var waitingCard: MissionLiveContent {
        var waiting = mission
        waiting.record.state = MissionState.shaping.rawValue
        waiting.state = .shaping
        waiting.record.mode = MissionMode.askFirst.rawValue
        let queued = steps.prefix(2).map { step -> MissionStep in
            var s = step
            s.record.state = StepState.queued.rawValue
            s.state = .queued
            s.record.tabID = nil
            return s
        }
        return MissionLiveContent(mission: waiting, steps: Array(queued))
    }

    /// M5: paused at 20% of the Claude week, Codex with room.
    static var pausedCard: MissionLiveContent {
        var paused = mission
        paused.record.state = MissionState.paused.rawValue
        paused.state = .paused
        var claude = MissionSpend.Meter(vendor: "claudeCode", used: 30, resetsAt: Date().addingTimeInterval(3 * 86_400))
        claude.last = 50
        var codex = MissionSpend.Meter(vendor: "codex", used: 10, resetsAt: Date().addingTimeInterval(5 * 86_400))
        codex.last = 13
        var started = Array(steps.prefix(2))
        for i in started.indices { started[i].record.started = Date().addingTimeInterval(-31 * 60) }
        return MissionLiveContent(mission: paused, steps: started, meters: [claude, codex])
    }

    /// M1.6: right after Undo split, step 1 has the whole plan and the other step folded under it.
    static var undoneCard: MissionLiveContent {
        var v2 = mission
        v2.record.planVersion = 2
        v2.record.shapeReason = MissionUndoSplit.reason
        v2.record.atOnce = 1
        var keeper = steps[0]
        keeper.record.title = mission.record.title
        keeper.record.scope = ["api", "web"]
        let previous = MissionChange.Previous(number: 1, steps: MissionChange.steps(Array(steps.prefix(2)), mission: "SAMPLE"),
                                              by: .undoSplit, restarted: ["web"], kept: [])
        return MissionLiveContent(mission: v2, steps: [keeper], previous: previous)
    }

    static func open(edit: Bool = false, changed: Bool = false, expanded: Bool = false, waiting: Bool = false,
                     paused: Bool = false, undone: Bool = false) {
        if expanded {
            MissionCards.shared.showingPrevious.insert("SAMPLE")
            var draft = MissionEdit.draft(mission: mission, steps: steps)
            draft.steps[1].model = "gpt-5.5-codex"
            MissionCards.shared.pending["SAMPLE"] = MissionCards.Pending(draft: draft, by: .lead, asks: ["SAMPLE-api"])
        }
        for (i, dark) in [true, false].enumerated() {
            let window = NSWindow(contentRect: NSRect(x: 80 + i * 740, y: 200, width: 720, height: edit ? 520 : 400),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = (edit ? "Mission edit" : changed ? "Mission changed" : "Mission card") + (dark ? " · Dark" : " · Light")
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.isReleasedWhenClosed = false
            let content: AnyView
            if edit {
                var draft = MissionEdit.draft(mission: mission, steps: steps)
                draft.steps[0].title = "Checkout page with taxes"
                draft.steps[1].folders = "api/, web/lib"
                content = AnyView(MissionEditForm(mission: mission, original: steps, leadName: "Claude 3", close: {},
                                                  start: draft, asks: ["SAMPLE-web"]))
            } else {
                content = AnyView(MissionLiveCard(card: undone ? undoneCard : paused ? pausedCard : waiting ? waitingCard
                                                      : changed ? changedCard : card,
                                                  takesKeys: true,
                                                  leadName: "Claude 3"))
            }
            let height: CGFloat = edit ? 520 : expanded ? 680 : 400
            window.setContentSize(NSSize(width: 720, height: height))
            window.contentView = NSHostingView(rootView: content
                .padding(20)
                .frame(width: 720, height: height, alignment: .top)
                .background(Theme.dynamic(light: (0xFFFFFF, 1), dark: (0x161618, 1))))
            window.orderBack(nil)
            windows.append(window)
        }
    }
}
#endif
