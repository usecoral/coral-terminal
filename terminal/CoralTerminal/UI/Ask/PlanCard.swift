import CoralKit
import SwiftUI

/// P1 and P2: a plan to approve (Claude Code's `ExitPlanMode`). The plan reads as Markdown and folds after its
/// first section; ⌘O opens it in place. "Keep planning" folds the plan to a line and asks what should change.
struct PlanCard: View {
    let state: AskCardState
    let plan: PlanAsk
    let agent: AskAgent

    @Environment(\.askAct) private var act
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 614

    var body: some View {
        let outline = PlanOutline(plan.markdown)
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) has a plan")
            if state.keepPlanning && !state.planExpanded {
                folded(outline)
                    .transition(.opacity)
            } else {
                full(outline)
                    .transition(.opacity)
            }
            if state.keepPlanning {
                Text("What should change?")
                    .font(AskStyle.optionTitle)
                    .foregroundStyle(AskStyle.primary)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
                AskInput(text: state.planNote, placeholder: "Tell \(agent.name) what to change",
                         focused: state.field == .note) { act { state.focus(.note) } }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            actions
        }
    }

    private func full(_ outline: PlanOutline) -> some View {
        let shown = state.planExpanded ? outline.blocks : Array(outline.blocks.prefix(outline.foldAt))
        return VStack(alignment: .leading, spacing: 12) {
            ReplyBlocks(blocks: shown)
                .environment(\.chatColumnWidth, width)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            if outline.foldAt < outline.blocks.count {
                HStack(spacing: 6) {
                    if !state.planExpanded, outline.hiddenSections > 0 {
                        Text(outline.hiddenSections == 1 ? "1 more section" : "\(outline.hiddenSections) more sections")
                            .font(.system(size: 12))
                            .foregroundStyle(AskStyle.tertiary)
                    }
                    Button { act { state.togglePlan() } } label: {
                        HStack(spacing: 6) {
                            Text(state.planExpanded ? "Show less" : "Open full plan")
                                .font(AskStyle.labelFont)
                                .foregroundStyle(AskStyle.secondary)
                                .contentTransition(.opacity)
                            AskKeycap(text: "⌘O")
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(AskPressStyle())
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .askSurface()
    }

    /// P2: the plan as its title and a line, so the note has the room.
    private func folded(_ outline: PlanOutline) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            title(outline.title ?? "Plan")
            Text((outline.counts + ["Open full plan ⌘O"]).joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(AskStyle.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .askSurface()
        .contentShape(.rect)
        .onTapGesture { act { state.togglePlan() } }
    }

    /// The folded plan's title, right aligned when it reads right to left. The counts line under it stays left.
    @ViewBuilder private func title(_ text: String) -> some View {
        let rtl = TextDirection.isRightToLeft(text)
        let title = Text(rtl ? TextDirection.shown(text, in: .rightToLeft) : text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(AskStyle.primary)
        if rtl {
            title.frame(maxWidth: .infinity, alignment: .leading).environment(\.layoutDirection, .rightToLeft)
        } else {
            title
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 10) {
            if state.keepPlanning {
                AskButton(title: "Send to \(agent.name)", key: "↵", role: .primary) {
                    act { state.choosePlan(.keepPlanning) }
                }
                AskButton(title: "Back", key: "esc") { act { state.leaveKeepPlanning() } }
            } else {
                AskButton(title: plan.autoMode ? "Yes, auto mode" : "Yes, auto-accept edits", key: "1", role: .primary) {
                    act { state.choosePlan(.autoMode) }
                }
                AskButton(title: "Yes, ask before edits", key: "2") { act { state.choosePlan(.askBeforeEdits) } }
                AskButton(title: "Keep planning", key: "3") { act { state.choosePlan(.keepPlanning) } }
            }
        }
    }
}

/// A plan taken apart: its blocks, where it folds (after the first section) and what the folded line says.
struct PlanOutline {
    let blocks: [ReplyBlock]
    /// How many blocks show folded.
    let foldAt: Int
    /// Headings past the fold.
    let hiddenSections: Int
    /// The first heading, as plain text.
    let title: String?
    /// "3 steps", "2 files": the first list's items and the rows of the first table of files.
    let counts: [String]

    /// Folds plans longer than this many blocks when they have no second heading.
    static let plainFold = 5

    init(_ markdown: String) {
        let blocks = ReplyBlock.make(markdown)
        self.blocks = blocks
        let headings = blocks.indices.filter { if case .heading = blocks[$0] { true } else { false } }
        if headings.count >= 2 {
            foldAt = headings[1]
            hiddenSections = headings.count - 1
        } else {
            foldAt = blocks.count > Self.plainFold + 1 ? Self.plainFold : blocks.count
            hiddenSections = 0
        }
        var title: String?
        var counts: [String] = []
        var listSeen = false, tableSeen = false
        for block in blocks {
            switch block {
            case .heading(let s) where title == nil:
                title = AgentMarkdown.plain(s)
            case .list(let items) where !listSeen:
                listSeen = true
                let top = items.filter { $0.level == 0 }.count
                counts.append(top == 1 ? "1 step" : "\(top) steps")
            case .table(let t) where !tableSeen && (t.header.first ?? "").lowercased().contains("file"):
                tableSeen = true
                counts.append(t.rows.count == 1 ? "1 file" : "\(t.rows.count) files")
            default:
                break
            }
        }
        self.title = title
        self.counts = counts
    }
}
