import Observation
import SwiftUI

/// docs/42 item 3: the messages the person sent from Chat while the agent worked, held by Coral until it stops, one
/// a turn. Held, not typed: each can still be edited, moved, sent now or taken out. The agent's own queue (Claude
/// Code's, `ChatSession.queued`) holds what was typed straight into its terminal; this one is Coral's.
@MainActor
@Observable
final class PromptQueue {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        var text: String
        /// The agent run it was sent to (its launch and session): it never goes to another.
        var agent: String
        /// The agents mentioned in it (T5.24): allowed only once it goes, and only those its words still hold.
        var mentions: [AgentMention] = []
    }

    private(set) var items: [String: [Item]] = [:]
    /// The message open in its edit box, by tab: the queue waits for it (`popFirst` gives nothing).
    var editing: [String: UUID] = [:]

    func items(for tab: String) -> [Item] { items[tab] ?? [] }

    func add(_ text: String, agent: String, tab: String, mentions: [AgentMention] = []) {
        items[tab, default: []].append(Item(text: text, agent: agent, mentions: mentions))
    }

    /// Back at the front (one that couldn't go now), keeping its place.
    func putBack(_ item: Item, tab: String) {
        items[tab, default: []].insert(item, at: 0)
    }

    /// Everything the tab holds, taken out.
    func takeAll(_ tab: String) -> [Item] {
        defer { items[tab] = nil; editing[tab] = nil }
        return items[tab] ?? []
    }

    /// The next one to send, taken out. Nil while the first is being edited.
    func popFirst(_ tab: String) -> Item? {
        guard var list = items[tab], !list.isEmpty, editing[tab] != list[0].id else { return nil }
        let first = list.removeFirst()
        items[tab] = list.isEmpty ? nil : list
        return first
    }

    /// `id` taken out (Send now, ×).
    @discardableResult
    func take(_ id: UUID, tab: String) -> Item? {
        guard var list = items[tab], let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        let item = list.remove(at: i)
        items[tab] = list.isEmpty ? nil : list
        return item
    }

    /// New words for `id`; words that are only spaces take it out.
    func edit(_ id: UUID, text: String, tab: String) {
        guard var list = items[tab], let i = list.firstIndex(where: { $0.id == id }) else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            list.remove(at: i)
        } else {
            list[i].text = text
        }
        items[tab] = list.isEmpty ? nil : list
    }

    /// Moves `id` up (-1) or down (+1) one place; at either end, nothing.
    func move(_ id: UUID, by step: Int, tab: String) {
        guard var list = items[tab], let i = list.firstIndex(where: { $0.id == id }) else { return }
        let j = i + step
        guard list.indices.contains(j) else { return }
        list.swapAt(i, j)
        items[tab] = list
    }

    /// The tab closed, or its agent went: what it held goes.
    func clear(_ tab: String) {
        items[tab] = nil
        editing[tab] = nil
    }

    func contains(_ id: UUID, tab: String) -> Bool { items(for: tab).contains { $0.id == id } }
}

/// "Queued (2) · Sends when Claude Code stops", then each held message: its words, Send now, and a menu with Edit,
/// Move up, Move down and Remove. Edit turns the row into a box: ↵ keeps the words, ⇧↵ a new line, Esc leaves it.
struct PromptQueueStrip: View {
    let tab: TabItem
    let queue: PromptQueue
    let sendNow: (PromptQueue.Item) -> Void
    /// An edit was saved: the queue may go on (it waited while the box was open).
    let edited: () -> Void
    let announce: (String) -> Void

    @State private var editing: UUID?
    @State private var draft = ""
    @FocusState private var editFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let list = queue.items(for: tab.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Queued (\(list.count))")
                    .font(TypeScale.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
                Text("Sends when \(tab.shortName) stops")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                row(item, index: index, count: list.count)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Motion.standard, value: list)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Queued messages")
    }

    @ViewBuilder
    private func row(_ item: PromptQueue.Item, index: Int, count: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index + 1)")
                .font(TypeScale.caption.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 14, alignment: .trailing)
                .padding(.top, 2)
            if editing == item.id {
                TextField("Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(TypeScale.body)
                    .lineLimit(1...8)
                    .focused($editFocused)
                    .onKeyPress(.escape) {
                        stopEdit()
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { save(item); return .handled }
                        draft += "\n"
                        return .handled
                    }
                    .accessibilityLabel("Edit queued message \(index + 1)")
                CTButton("Save") { save(item) }
            } else {
                Text(item.mentions.isEmpty ? AttributedString(item.text) : AgentMention.shown(item.text))
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture(count: 2) { startEdit(item) }
                CTButton("Send now") {
                    announce("Sending now")
                    sendNow(item)
                }
                .tip("Send it now, while \(tab.shortName) works")
                Menu {
                    Button("Edit") { startEdit(item) }
                    Button("Move up") { queue.move(item.id, by: -1, tab: tab.id) }.disabled(index == 0)
                    Button("Move down") { queue.move(item.id, by: 1, tab: tab.id) }.disabled(index == count - 1)
                    Divider()
                    Button("Remove", role: .destructive) {
                        queue.take(item.id, tab: tab.id)
                        announce("Removed from the queue")
                    }
                } label: {
                    GlyphLabel(glyph: "⋯")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .tip("More")
                .accessibilityLabel("More for queued message \(index + 1)")
            }
        }
    }

    private func startEdit(_ item: PromptQueue.Item) {
        draft = item.text
        editing = item.id
        queue.editing[tab.id] = item.id
        editFocused = true
    }

    private func stopEdit() {
        editing = nil
        queue.editing[tab.id] = nil
        edited()
    }

    private func save(_ item: PromptQueue.Item) {
        guard queue.contains(item.id, tab: tab.id) else {
            stopEdit()
            announce("Already sent")
            return
        }
        queue.edit(item.id, text: draft, tab: tab.id)
        announce("Saved")
        stopEdit()
    }
}
