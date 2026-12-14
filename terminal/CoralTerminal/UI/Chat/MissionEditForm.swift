#if MISSIONS
import SwiftUI
import TerminalKit

/// M1.2 (Figma `1911:1318`): Edit (⌥⌘E) turns the live card into a form. Rename, folders, reorder (⌥↑ ⌥↓), remove,
/// add (⌘↵), waits for, and the agent and model per step; the checks run as the person types; Apply (↵) changes only
/// the steps they changed, Cancel (esc) leaves everything as it was. Land stays locked as the last step.
struct MissionEditForm: View {
    let mission: Mission
    let original: [MissionStep]
    /// The lead's name, for "Or tell Claude 3 what to change below".
    var leadName: String?
    let close: () -> Void

    @State private var draft: MissionEdit.Draft
    @State private var asks: [String] = []
    @State private var answers: [String: MissionEdit.Keep] = [:]
    @State private var applying = false
    @State private var failure: String?
    @State private var catalog: [(kind: AgentKind, word: String, models: [String])] = []
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Field: Hashable { case title(String), folders(String) }

    /// `start` and `asks`: a draft already edited, for the Debug sample (`-SampleMissionCard 2`).
    init(mission: Mission, original: [MissionStep], leadName: String?, close: @escaping () -> Void,
         start: MissionEdit.Draft? = nil, asks: [String] = []) {
        self.mission = mission
        self.original = original
        self.leadName = leadName
        self.close = close
        _draft = State(initialValue: start ?? MissionEdit.draft(mission: mission, steps: original))
        _asks = State(initialValue: asks)
    }

    private var problems: [MissionEdit.Problem] { MissionEdit.problems(draft) }
    private var changes: [String: MissionEdit.Change] { MissionEdit.changes(original: original, draft: draft) }
    private var edited: Bool { MissionEdit.isEdited(original: original, draft: draft) }
    private var canApply: Bool { edited && problems.isEmpty && !applying && asks.allSatisfy { answers[$0] != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            let live = MissionLiveContent(mission: mission, steps: original)
            VStack(alignment: .leading, spacing: 10) {
                Text(live.shape)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AskStyle.primary)
                Text(live.reason)
                    .font(.system(size: 13))
                    .foregroundStyle(AskStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            table
            if let line = failure ?? problems.first?.words {
                check(line)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            buttons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: AskStyle.maxWidth, alignment: .leading)
        .background(MissionCardStyle.fill, in: .rect(cornerRadius: AskStyle.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AskStyle.cardRadius, style: .continuous)
                .strokeBorder(MissionEditStyle.focusRing, lineWidth: 1)
        }
        .animation(AskStyle.motion(reduceMotion), value: draft)
        .animation(AskStyle.motion(reduceMotion), value: asks)
        .animation(AskStyle.motion(reduceMotion), value: failure)
        .onExitCommand(perform: close)
        .task {
            let found = await AgentActs.shared.catalog()
            catalog = FaceActParse.kinds.compactMap { word in
                guard let kind = AgentTrees.kind(word, defaultKind: nil), found.installed.contains(kind) else { return nil }
                return (kind, word, found.models[kind] ?? [])
            }
            if focus == nil, let first = draft.steps.first { focus = .title(first.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editing the mission. Steps you change pause, the rest keep going.")
    }

    private var header: some View {
        HStack(spacing: 8) {
            CoralMarkSmall()
            Text(leadName.map { "Plan from \($0)" } ?? "Plan")
                .font(AskStyle.headerFont)
                .foregroundStyle(AskStyle.primary)
            Spacer(minLength: 8)
            Text("Editing · steps you change pause, the rest keep going")
                .font(AskStyle.hintFont)
                .foregroundStyle(AskStyle.tertiary)
                .lineLimit(1)
        }
        .frame(height: 20)
    }

    // MARK: Steps

    private var table: some View {
        VStack(spacing: 0) {
            ForEach(Array(draft.steps.enumerated()), id: \.element.id) { index, step in
                VStack(spacing: 0) {
                    row(index, step)
                    if asks.contains(step.id) { keepRow(step) }
                }
                .overlay(alignment: .top) { if index > 0 { MissionCardStyle.divider.frame(height: 1) } }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            landRow.overlay(alignment: .top) { MissionCardStyle.divider.frame(height: 1) }
            addRow.overlay(alignment: .top) { MissionCardStyle.divider.frame(height: 1) }
        }
        .background(MissionCardStyle.table, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MissionCardStyle.tableHairline, lineWidth: 1)
        }
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
    }

    private func row(_ index: Int, _ step: MissionEdit.StepDraft) -> some View {
        let marked = problems.contains { $0.rows.contains(index + 1) }
        let binding = Binding(get: { draft.steps[safe: index] ?? step }, set: { if draft.steps.indices.contains(index) { draft.steps[index] = $0 } })
        return HStack(spacing: 8) {
            Text("⋮⋮")
                .font(.system(size: 11))
                .foregroundStyle(AskStyle.tertiary)
                .frame(width: 10)
                .accessibilityHidden(true)
            MissionEditField(text: binding.title, placeholder: "What this step does", mono: false, marked: marked,
                             focused: focus == .title(step.id))
                .focused($focus, equals: .title(step.id))
                .frame(width: 205)
                .onSubmit(apply)
                .accessibilityLabel("Step \(index + 1) title")
            MissionEditField(text: binding.folders, placeholder: "folder/", mono: true, marked: marked,
                             focused: focus == .folders(step.id))
                .focused($focus, equals: .folders(step.id))
                .frame(width: 90)
                .onSubmit(apply)
                .accessibilityLabel("Step \(index + 1) folders")
            if changes[step.id] == .changed || changes[step.id] == .added {
                Text(changes[step.id] == .added ? "new" : "restarts")
                    .font(.system(size: 11))
                    .foregroundStyle(AskStyle.secondary)
                    .transition(.opacity)
            }
            Spacer(minLength: 6)
            // Waits-for matters only before a step starts.
            if step.isNew || original.first(where: { $0.id == step.id })?.record.tabID == nil {
                waitsMenu(index, step)
            }
            agentMenu(binding, step)
            Button { remove(step.id) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AskStyle.tertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Remove step")
            .accessibilityLabel("Remove step \(index + 1)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 42)
        .opacity(applying && changes[step.id] == .changed ? 0.45 : 1)
        .accessibilityAction(named: "Move up") { move(step.id, by: -1) }
        .accessibilityAction(named: "Move down") { move(step.id, by: 1) }
    }

    /// Waits for: none, or one other step, by number.
    private func waitsMenu(_ index: Int, _ step: MissionEdit.StepDraft) -> some View {
        let number = draft.steps.firstIndex { $0.id == step.waitsFor }.map { $0 + 1 }
        return Menu {
            Button("Starts right away") { setWaits(step.id, nil) }
            Divider()
            ForEach(Array(draft.steps.enumerated()).filter { $0.element.id != step.id }, id: \.element.id) { i, other in
                Button("Waits for \(i + 1): \(other.title)") { setWaits(step.id, other.id) }
            }
        } label: {
            Text(number.map { "waits for \($0) ▾" } ?? "no wait ▾")
                .font(.system(size: 11.5))
                .foregroundStyle(number == nil ? AskStyle.tertiary : AskStyle.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(MissionCardStyle.waitsChip, in: .rect(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(number.map { "Step \(index + 1) waits for step \($0)" } ?? "Step \(index + 1) starts right away")
    }

    /// The agent and model, from the agents on this Mac and each one's models (Space opens it).
    private func agentMenu(_ binding: Binding<MissionEdit.StepDraft>, _ step: MissionEdit.StepDraft) -> some View {
        let kind = AgentTrees.kind(step.agent, defaultKind: nil)
        return Menu {
            ForEach(catalog, id: \.word) { entry in
                Section(entry.kind.displayName) {
                    Button(pickedLabel(entry.kind.displayName + " default", picked: step.agent == entry.word && step.model == nil)) {
                        binding.wrappedValue.agent = entry.word
                        binding.wrappedValue.model = nil
                    }
                    ForEach(entry.models, id: \.self) { model in
                        Button(pickedLabel(model, picked: step.agent == entry.word && step.model == model)) {
                            binding.wrappedValue.agent = entry.word
                            binding.wrappedValue.model = model
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                if let kind { AgentGlyph(kind: kind, size: 14) }
                Text(step.model ?? kind?.displayName ?? "Your default agent")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AskStyle.strong)
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(AskStyle.tertiary)
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(MissionCardStyle.chip, in: .rect(cornerRadius: 7, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(MissionCardStyle.chipHairline, lineWidth: 1) }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Agent: \([kind?.displayName, step.model].compactMap { $0 }.joined(separator: ", "))")
    }

    private func pickedLabel(_ text: String, picked: Bool) -> String { picked ? "✓ " + text : text }

    /// A changed step whose agent already has work: the person picks, then Apply goes on.
    private func keepRow(_ step: MissionEdit.StepDraft) -> some View {
        HStack(spacing: 8) {
            Text("It has work.")
                .font(.system(size: 12))
                .foregroundStyle(AskStyle.secondary)
            MissionEditChoice(title: "Keep its work", picked: answers[step.id] == .work) { answers[step.id] = .work }
            MissionEditChoice(title: "Start clean", picked: answers[step.id] == .clean) { answers[step.id] = .clean }
            Spacer(minLength: 0)
            Text(answers[step.id] == .clean ? "Its branch stays on disk" : "Restarts in its worktree")
                .font(.system(size: 11))
                .foregroundStyle(AskStyle.tertiary)
        }
        .padding(.leading, 28)
        .padding(.trailing, 10)
        .padding(.bottom, 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var landRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 10))
                .foregroundStyle(AskStyle.tertiary)
                .frame(width: 10)
            Text("Land")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AskStyle.primary)
            Text("always last · you press Land")
                .font(.system(size: 12))
                .foregroundStyle(AskStyle.tertiary)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 35)
        .accessibilityElement(children: .combine)
    }

    private var addRow: some View {
        Button(action: add) {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 10)
                Text("Add step").font(.system(size: 12.5))
                Spacer()
                Text("⌘↵").font(.system(size: 11)).foregroundStyle(AskStyle.tertiary)
            }
            .foregroundStyle(AskStyle.secondary)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(draft.steps.count >= FaceMission.maxSteps)
    }

    private func check(_ line: String) -> some View {
        HStack(spacing: 6) {
            Text("!").font(.system(size: 12, weight: .bold)).foregroundStyle(AskStyle.amber)
            Text(line).font(.system(size: 12)).foregroundStyle(AskStyle.strong).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(AskStyle.cardTop, in: .rect(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            AskButton(title: applying ? "Applying" : "Apply", key: "↵", role: .primary, action: apply)
                .disabled(!canApply)
                .opacity(canApply || applying ? 1 : 0.45)
            AskButton(title: "Cancel", key: "esc", action: close)
                .keyboardShortcut(.cancelAction)
            Spacer(minLength: 8)
            if let leadName { AskHint("Or tell \(leadName) what to change below") }
        }
        .frame(height: 30)
        // ⌥↑ ⌥↓ move the focused step.
        .background {
            Group {
                Button("") { moveFocused(by: -1) }.keyboardShortcut(.upArrow, modifiers: .option)
                Button("") { moveFocused(by: 1) }.keyboardShortcut(.downArrow, modifiers: .option)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    // MARK: Acts

    private func setWaits(_ id: String, _ target: String?) {
        guard let i = draft.steps.firstIndex(where: { $0.id == id }) else { return }
        draft.steps[i].waitsFor = target
    }

    private func remove(_ id: String) {
        draft.steps.removeAll { $0.id == id }
        asks.removeAll { $0 == id }
        answers[id] = nil
    }

    private func add() {
        guard draft.steps.count < FaceMission.maxSteps else { return }
        let id = "new-\(UUID().uuidString.prefix(8))"
        // Every key the plan has had, so a new step never takes a dropped step's id (and its lead's words).
        let taken = Set(draft.steps.map(\.key) + original.map { MissionTools.key(of: $0, mission: mission.id) })
        let agent = draft.steps.last?.agent ?? "default"
        draft.steps.append(.init(id: id, key: MissionEdit.newKey(title: "step", taken: taken), isNew: true, title: "",
                                 folders: "", agent: agent))
        focus = .title(id)
    }

    private func move(_ id: String, by offset: Int) {
        guard let i = draft.steps.firstIndex(where: { $0.id == id }), draft.steps.indices.contains(i + offset) else { return }
        draft.steps.swapAt(i, i + offset)
    }

    private func moveFocused(by offset: Int) {
        switch focus {
        case .title(let id), .folders(let id): move(id, by: offset)
        case nil: break
        }
    }

    private func apply() {
        guard canApply else { return }
        // A new step's key follows its title as typed.
        let taken = original.map { MissionTools.key(of: $0, mission: mission.id) }
        var keys = Set(taken + draft.steps.filter { !$0.isNew }.map(\.key))
        for i in draft.steps.indices where draft.steps[i].isNew {
            draft.steps[i].key = MissionEdit.newKey(title: draft.steps[i].title, taken: keys)
            keys.insert(draft.steps[i].key)
        }
        applying = true
        failure = nil
        let sent = draft
        let given = answers
        Task { @MainActor in
            let outcome = await AgentActs.shared.applyMissionEdit(sent, answers: given)
            applying = false
            switch outcome {
            case .applied:
                MissionCards.shared.restarted(Set(MissionEdit.changes(original: original, draft: sent)
                    .filter { $0.value == .changed }.keys))
                close()
            case .asks(let ids):
                asks = ids
                AccessibilityNotification.Announcement("\(ids.count == 1 ? "A changed step has" : "Changed steps have") work: keep it or start clean").post()
            case .failed(let words):
                failure = words
                AccessibilityNotification.Announcement(words).post()
            }
        }
    }
}

/// A text field as M1.2 draws them: a dark well, a hairline, blue while focused, amber when a check marks its row.
private struct MissionEditField: View {
    @Binding var text: String
    let placeholder: String
    let mono: Bool
    let marked: Bool
    let focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(mono ? MissionCardStyle.folderFont : .system(size: 13))
            .foregroundStyle(AskStyle.primary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(MissionEditStyle.field, in: .rect(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(focused ? MissionEditStyle.focusRing : marked ? AskStyle.amber.opacity(0.7) : MissionCardStyle.chipHairline,
                                  lineWidth: 1)
            }
    }
}

struct MissionEditChoice: View {
    let title: String
    let picked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: picked ? .semibold : .regular))
                .foregroundStyle(picked ? AskStyle.onPrimary : AskStyle.primary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(picked ? AskStyle.primaryFill : AskStyle.overlay(0.05), in: .rect(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

enum MissionEditStyle {
    static let focusRing = Theme.dynamic(light: (0x0A6FD6, 0.9), dark: (0x0A84FF, 0.9))
    static let field = Theme.dynamic(light: (0xFFFFFF, 1), dark: (0x000000, 0.35))
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
#endif
