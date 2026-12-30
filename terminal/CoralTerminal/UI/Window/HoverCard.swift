import CoralHistory
import SwiftUI

/// Screen 2: resting on a row (or a rail square) shows what the tab is, what a waiting agent asks, and what this turn
/// changed.
/// Floats over the canvas from the sidebar's (or the rail's) right edge.
struct HoverCard: View {
    let tab: TabItem
    let project: Project?
    /// What the agent's session file says (T4.4); nil for a shell, a sample row, or before it's read.
    var story: SessionStory?
    /// Agents start agents (Figma AS6): who started it, when, and with what task; nil for a tab no agent started.
    var started: StartedRows.Hover? = nil
    /// What a waiting agent asks, from its open ask card ("Run rm -rf build"); nil without one.
    var ask: String? = nil
    /// What this turn changed, from the changes read with git; nil before the read, or when it changed nothing.
    var changes: ChangeSet? = nil
    /// The ports Coral can stop now, and Stop and Open for what a turn left open (BG-D).
    var stoppable: Set<Int> = []
    var stop: (Int) -> Void = { _ in }
    var openLeft: (BackgroundWork.Task) -> Void = { _ in }
    let open: () -> Void
    let rename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(StoryWords.title(tab, story: story))
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.075)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if let work = tab.inBackground ?? tab.leftOpen {
                // BG-A: the turn ended and work still runs, or (BG-D) a server or an artifact is left open.
                BackgroundList(work: work, stoppable: stoppable, stop: stop, open: openLeft)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            } else {
                Text(meta)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                if let words = StoryWords.hover(tab, story: story, ask: ask) {
                    Text(words)
                        .font(TypeScale.body)
                        .lineSpacing(3)
                        .foregroundStyle(Theme.textStrong)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                if let changes, !changes.files.isEmpty {
                    facts(changes)
                        .transition(.opacity)
                }
            }
            if let started { startedLines(started).transition(.opacity) }
            HStack(spacing: 6) {
                CTButton("Open", key: "↵", action: open)
                CTButton("Rename", key: "⌘R", action: rename)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 340, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.canvas)
                .shadow(color: Theme.popoverShadow, radius: 16, y: 12)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        // The words arrive a moment after the card when the file was read late: they fade in, never jump.
        .animation(Motion.hover, value: story)
        .animation(Motion.hover, value: ask)
        .animation(Motion.hover, value: changes.map { "\($0.fileCount) \($0.counts)" })
        .animation(Motion.status, value: tab.inBackground)
        .animation(Motion.status, value: tab.leftOpen)
        .animation(Motion.status, value: started)
    }

    private func startedLines(_ started: StartedRows.Hover) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let by = started.startedBy {
                Text(by)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            if let task = started.task {
                Text(task)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textStrong)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let back = started.goesBack {
                Text(back)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// This turn's changes: "4 files  +120 −31", counts in the diff colors.
    private func facts(_ set: ChangeSet) -> some View {
        HStack(spacing: 8) {
            Text(set.fileCount)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
            CountsText(added: set.added, removed: set.removed, font: TypeScale.caption)
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This turn changed \(set.fileCount), \(set.added) lines added, \(set.removed) removed")
    }

    /// "core-api · Codex · wt/latency-badge".
    private var meta: String {
        [project?.name, tab.kind.displayName, tab.branch].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Figma BG-A's list: "Turn ended 2m ago · 3 still running", then each task with its kind and how long it has run.
private struct BackgroundList: View {
    let work: BackgroundWork
    let stoppable: Set<Int>
    let stop: (Int) -> Void
    let open: (BackgroundWork.Task) -> Void
    /// The card stays short enough to fit under its row.
    static let shown = 6

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            VStack(alignment: .leading, spacing: 8) {
                (Text("Turn ended \(ended(now)) · ").foregroundStyle(Theme.textTertiary)
                    + (work.running.isEmpty ? Text("\(work.open.count) left open").foregroundStyle(Theme.textTertiary)
                        : Text("\(work.running.count) still running").foregroundStyle(Theme.workingText)))
                    .font(TypeScale.caption)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                VStack(spacing: 2) {
                    ForEach((work.running + work.open).prefix(Self.shown)) { task in
                        row(task, now: now)
                            .transition(.opacity)
                    }
                }
                if work.tasks.count > Self.shown {
                    Text("\(work.tasks.count - Self.shown) more")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func ended(_ now: Date) -> String {
        let words = TabTime.text(.done, since: work.turnEnded, now: now)
        return words == "now" ? "just now" : words
    }

    private func row(_ task: BackgroundWork.Task, now: Date) -> some View {
        HStack(spacing: 10) {
            Text(task.link != nil ? "↗" : Self.glyph(task.kind))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 22, height: 22)
                .background(Theme.overlay(0.06), in: .rect(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.label)
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textStrong)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text([task.kindName, task.port.map { ":\($0)" }, TabTime.text(.working, since: task.since, now: now)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.chromeTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(task.kindName), \(task.label), \(TabTime.spoken(.working, since: task.since, now: now))")
            if let port = task.port {
                if stoppable.contains(port) {
                    SmallButton(title: "Stop") { stop(port) }
                        .accessibilityLabel("Stop the server on port \(port)")
                        .transition(.opacity)
                }
            } else if task.link != nil {
                SmallButton(title: "Open") { open(task) }
                    .accessibilityLabel("Open \(task.label)")
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.overlay(0.03), in: .rect(cornerRadius: 8))
    }

    /// The kind as a glyph: there is no agent, shell or monitor icon in the set.
    static func glyph(_ kind: BackgroundWork.Task.Kind) -> String {
        switch kind {
        case .agent: "✻"
        case .shell: ">_"
        case .monitor: "◎"
        case .other: "•"
        }
    }
}
