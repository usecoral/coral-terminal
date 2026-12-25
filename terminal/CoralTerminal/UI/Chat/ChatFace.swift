import CoralKit
import SwiftUI

/// An agent tab's Chat face (screens 18 and 20): Coral's own view of the conversation, the same for every
/// agent. It shows the session file; on a live tab (T5.1) the message box below sends into the agent.
struct ChatFace: View {
    let tab: TabItem
    let session: ChatSession
    /// The tab's changes, for Undo turn under the last turn (docs/42 item 2); nil with none.
    var changes: ChangesState? = nil

    @State private var width: CGFloat = 660
    @State private var viewport: CGFloat = 0
    @State private var atBottom = true
    /// The column's frame in the scroll view, last measured: its top moves only when the reader (or a scroll to the
    /// end) scrolls, its height only when entries come or go.
    @State private var column: CGRect?
    /// Looks, once a glide to the end is over, whether it got there.
    @State private var settling: Task<Void, Never>?
    /// Where the entries sit, and the place kept while an edge is dragged (`ChatWidthEdges`).
    @State var entries = ChatEntryFrames()
    @State private var hold: ChatHold?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let bottomID = "chat-bottom"

    /// The column's width in this pane.
    private var columnWidth: CGFloat { ChatTranscript.columnWidth(paneWidth: width, wanted: ChatWidth.shared.column) }
    /// How close to the end still counts as being at it.
    private static let bottomSlack: CGFloat = 32

    /// What the face shows. A start task is the transcript's first message already (T5.16), so the file's own
    /// entries arrive in the same scroll view and nothing above them moves.
    private enum Shown: Equatable {
        case loading, starting, empty, transcript
    }

    private var shown: Shown {
        if session.state == .loaded || session.startTask != nil || !session.fresh.isEmpty || MCPCards.shared.cards[tab.id] != nil { return .transcript }
        if session.agentStarting { return .starting }
        return session.state == .loading ? .loading : .empty
    }

    var body: some View {
        ZStack {
            switch shown {
            case .loading:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            case .starting:
                // No task to show: a quiet line until the agent is ready, never "Nothing here yet" before.
                NowLine(now: nil, starting: ChatTranscript.startingLine(tab))
                    .fixedSize()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            case .empty:
                ChatEmpty(tab: tab, live: session.live)
                    .transition(.opacity)
            case .transcript:
                transcript
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard, value: shown)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Initial too: the status may have changed while another tab was open.
        .onChange(of: tab.status, initial: true) { _, status in session.setWorking(status == .working) }
        // Checks the file every 2 s while this face shows; leaving the face or the tab cancels it.
        .task(id: session.file) {
            // At once first: the agent may have written its file while this face was hidden (a message typed in
            // its Terminal face), so it never shows "Nothing here yet" for one check's wait.
            await session.refreshIfChanged()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                await session.refreshIfChanged()
            }
        }
        .task(id: session.file) { await session.followChanges() }
        .onDisappear { session.drawNewest() }
        // While the agent starts: looks every 250 ms whether it has drawn its screen (T5.16).
        .task(id: session.agentStarting) {
            // At once too: the agent may have drawn while this face was hidden.
            session.checkStarting()
            while session.agentStarting, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { break }
                session.checkStarting()
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ChatTranscript(tab: tab, session: session, changes: changes, entries: entries, hold: hold)
                        .environment(\.chatColumnWidth, columnWidth)
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                }
                .background { ChatEndKeeper(atEnd: atBottom) }
                .coordinateSpace(name: ChatTranscript.space)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("chat")) } action: { measured($0) }
            }
            .coordinateSpace(name: "chat")
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                viewport = $0
                if let column { checkBottom(column) }
            }
            .onAppear { scrollToEnd(proxy, animated: false) }
            .onChange(of: session.revision) { follow(proxy) }
            // The text wrapped again: a reader at the end stays there, and a drag keeps the line at the top.
            .onChange(of: columnWidth) { rewrapped(proxy) }
            // All code's "show in chat": the entry comes to the middle of the view.
            .onChange(of: session.revealRequest?.serial) {
                guard let id = session.revealRequest?.id else { return }
                // After this pass: an entry from before the ones drawn has just been added.
                DispatchQueue.main.async {
                    if reduceMotion {
                        proxy.scrollTo(id, anchor: .center)
                    } else {
                        withAnimation(Motion.standard) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
            // The reader's own message went in: show the end, and keep following it as the reply comes.
            .onChange(of: session.endRequests) {
                atBottom = true
                session.clearAppended()
                scrollToEnd(proxy, animated: true)
            }
            .overlay(alignment: .bottom) {
                if session.appended > 0 && !atBottom {
                    NewPill(count: session.appended) {
                        atBottom = true
                        scrollToEnd(proxy, animated: true)
                        session.clearAppended()
                    }
                    .padding(.bottom, 12)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.standard, value: session.appended > 0 && !atBottom)
            .overlay {
                if ChatWidth.adjusts(paneWidth: width) {
                    ChatWidthEdges(paneWidth: width, began: beginHold) {
                        // After the last wrap's scroll, which still looks for the mark.
                        DispatchQueue.main.async { hold = nil }
                    }
                }
            }
        }
    }

    private func beginHold() {
        guard !atBottom, let column else { return }
        hold = ChatHold.at(-column.minY, in: entries.frames)
    }

    private func rewrapped(_ proxy: ScrollViewProxy) {
        if atBottom {
            scrollToEnd(proxy, animated: false)
        } else if hold != nil {
            DispatchQueue.main.async {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { proxy.scrollTo(ChatHold.markID, anchor: .top) }
            }
        }
    }

    /// Only the reader leaves the end: their scroll moves the words down. Coral's own scrolls to the end only move them
    /// up, so one still on its way, or a column or viewport that changed meanwhile, never counts as leaving, and
    /// `follow` still sees a reader who was at the end as there.
    private func measured(_ frame: CGRect) {
        let old = column
        column = frame
        // A shorter column (a queued line or the live line left) may bring the end into view without a scroll.
        guard let old, old.minY != frame.minY || frame.height < old.height else { return }
        checkBottom(frame, movedDown: frame.minY > old.minY)
    }

    private func checkBottom(_ frame: CGRect, movedDown: Bool = false) {
        if frame.maxY <= viewport + Self.bottomSlack {
            if !atBottom { atBottom = true }
            session.clearAppended()
        } else if movedDown, atBottom {
            atBottom = false
        }
    }

    /// After a change: a new page starts at the end; older entries keep what's on screen in place; new ones
    /// follow the end only when the reader is already there.
    private func follow(_ proxy: ScrollViewProxy) {
        switch session.change {
        case .reset:
            atBottom = true
            scrollToEnd(proxy, animated: false)
        case .prepended(let anchor):
            // They asked for older entries: they read there, not at the end.
            atBottom = false
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo(anchor, anchor: .top) }
        case .updated:
            if atBottom {
                scrollToEnd(proxy, animated: true)
                session.clearAppended()
            }
        }
    }

    /// SwiftUI may drop an animated scroll while the text lays out: a reader still meant to be at the end is put there.
    /// A newer glide starts the wait over; a reader who scrolled away meanwhile is left alone.
    private func settle(_ proxy: ScrollViewProxy) {
        settling?.cancel()
        settling = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, atBottom, let column, column.maxY > viewport + 1 else { return }
            scrollToEnd(proxy, animated: false)
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        // After this pass's layout, so the end is where it will be.
        DispatchQueue.main.async {
            if animated && !reduceMotion {
                withAnimation(Motion.standard) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                settle(proxy)
            } else {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
    }
}

/// Keeps a reader at the end there while the room for the conversation changes: the message box grows with its text, or
/// an ask's card comes in under it. It follows the scroll view's own size, so the last line moves with the edge
/// through the animation; a scroll asked of SwiftUI goes by the size from before it.
private struct ChatEndKeeper: NSViewRepresentable {
    let atEnd: Bool

    func makeNSView(context: Context) -> Keeper { Keeper() }
    func updateNSView(_ view: Keeper, context: Context) { view.atEnd = atEnd }

    final class Keeper: NSView {
        var atEnd = true
        private var height: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            height = clip.frame.height
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification,
                                                   object: clip)
        }

        @objc private func resized(_ note: Notification) {
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            let clip = scroll.contentView
            let shrank = clip.frame.height < height
            height = clip.frame.height
            // A taller room shows the end by itself.
            guard atEnd, shrank else { return }
            let end = document.frame.height - clip.bounds.height
            guard end > clip.bounds.minY else { return }
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: end))
            scroll.reflectScrolledClipView(clip)
        }
    }
}

/// The conversation's column: "Show earlier", the entries 16 apart, and the "Writing" line while it works.
/// Centered, 640 wide unless the person set another width (`ChatWidth`), shrinking with the pane down to a 24pt margin each side; every word selectable.
struct ChatTranscript: View {
    let tab: TabItem
    let session: ChatSession
    var changes: ChangesState? = nil
    var entries: ChatEntryFrames? = nil
    var hold: ChatHold? = nil
    @Environment(\.chatMentions) private var mentions

    nonisolated static let margin: CGFloat = 24
    /// The column's own coordinates: an entry's frame in it changes with layout, never with a scroll.
    nonisolated static let space = "chat-column"

    nonisolated static func columnWidth(paneWidth: CGFloat, wanted: CGFloat) -> CGFloat {
        max(200, min(wanted, paneWidth - margin * 2))
    }

    /// "Starting Codex…" while the agent draws its first screen (T5.16).
    static func startingLine(_ tab: TabItem) -> String {
        // A new worktree's setup runs before the agent, for minutes (`TabStarter.poll`).
        tab.last == TabStarter.settingUp ? "Setting up the worktree…" : "Starting \(tab.kind.displayName)…"
    }

    var body: some View {
        // Until the file has entries, a just-started tab's task is the first message (T5.16).
        let mcp = MCPCards.shared
        let items = session.items.isEmpty ? session.startTask.map { [$0] } ?? [] : session.drawn
        let hasOlder = session.hasEarlier
        let mcpCard = mcp.cards[tab.id]
        let mcpPlace = mcpCard.flatMap { MCPCards.place($0.openedAt, in: items) }
        let working = tab.status == .working
        let starting = session.agentStarting
        let live = working ? Self.liveSteps(items) : nil
        let cards = MissionPlacement(tab: tab, items: items, hasOlder: hasOlder)
        let receipts = MentionPlacement(tab: tab, items: items, hasOlder: hasOlder, mentions: mentions)
        VStack(alignment: .leading, spacing: 16) {
            if hasOlder {
                ShowEarlier(loading: session.loadingOlder) { session.showEarlier() }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
            cards.view(.top)
            receipts.view(.top)
            if let mcpCard, mcpPlace == nil { MCPCardEntry(card: mcpCard) }
            ForEach(items) { item in
                ChatEntryView(item: item, live: item.id == live)
                    .overlay {
                        if let hold, hold.entry == item.id { ChatHoldMark(fraction: hold.fraction) }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                        entries?.frames[item.id] = $0
                    }
                    .onDisappear { entries?.frames[item.id] = nil }
                    .id(item.id)
                    // The start task and the file's copy of it look the same: one swaps for the other in place.
                    .transition(item.id == ChatSession.startTaskID || item.id == session.startTaskTakenBy
                        || session.freshTakenBy.contains(item.id) ? .identity : .opacity)
                cards.view(.after(item.id))
                receipts.view(.after(item.id))
                if let mcpCard, mcpPlace == item.id { MCPCardEntry(card: mcpCard) }
            }
            cards.view(.end)
            receipts.view(.end)
            // Under the last turn, once it ended and changed files: put them back as the turn found them.
            if !working, !starting, session.fresh.isEmpty, items.last?.entry.kind == .turnEnd, let changes, changes.undoTurn != nil,
               !(changes.session.sets[.thisTurn]?.files.isEmpty ?? true) {
                UndoTurnButton(state: changes)
                    .transition(.opacity)
            }
            // Just sent, and not in the file yet: the file's own copy takes its place, looking the same.
            ForEach(session.fresh) { item in
                ChatEntryView(item: item)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            // Right under the newest message, where the eye is: "Thinking" from the send until the agent writes.
            if working || session.awaiting || starting {
                NowLine(now: working ? session.now : nil, starting: starting ? Self.startingLine(tab) : nil)
                    .transition(.opacity)
            }
            // Sent while it works, not read yet: under the live line, as Claude Code and Codex show their queue.
            ForEach(session.queued) { message in
                QueuedBubble(text: message.text)
                    .transition(.opacity)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: ChatWidth.shared.column, alignment: .leading)
        .padding(.horizontal, Self.margin)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }

    /// The newest steps of a turn still going: steps with no turn end or failure after them.
    static func liveSteps(_ items: [ChatItem]) -> String? {
        for item in items.reversed() {
            switch item.entry.kind {
            case .steps: return item.id
            case .turnEnd, .failure: return nil
            default: continue
            }
        }
        return nil
    }
}

/// "Show earlier" at the top when the session has more before the first entry.
private struct ShowEarlier: View {
    let loading: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if loading {
                    ProgressView().controlSize(.mini)
                        .transition(.opacity)
                }
                Text("Show earlier")
                    .font(TypeScale.chip)
                    .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.overlay(hovering ? 0.08 : 0.05), in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .disabled(loading)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.standard, value: loading)
    }
}

/// "↓ 3 new": entries arrived while you read further up. Your place is kept until you ask.
private struct NewPill: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("↓ \(count) new")
                .font(TypeScale.chip)
                .foregroundStyle(Theme.textPrimary)
                .contentTransition(.numericText())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.card, in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.cardHairline, lineWidth: 1))
                .shadow(color: Theme.cardShadow, radius: 10, y: 4)
                .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .animation(Motion.standard, value: count)
    }
}

/// No session to show: the agent hasn't started one, its file is gone, or it's an agent Chat can't read yet.
/// `live`: a started tab (T5.1) whose agent has no messages yet; the box below sends the first one. An empty state
/// block (`coral/empty-state`).
struct ChatEmpty: View {
    let tab: TabItem
    let live: Bool

    var body: some View {
        // Never "Send it a message" while it waits for an answer.
        EmptyStateBlock(title: live ? asks ? "\(tab.shortName) needs you" : "Nothing here yet" : "No session yet", line: line)
    }

    private var asks: Bool { tab.status == .needsYou }

    private var line: String {
        if live, asks { return "Answer it first, then send a message." }
        if live { return "Send \(tab.shortName) a message." }
        return ChatLive.kinds.contains(tab.kind)
            ? "Its messages show here once it starts."
            : "Chat for \(tab.kind.displayName) comes in a later build."
    }
}

/// MS3.1: the lead's mission cards, each after the chat entry of the turn that proposed it. Nothing without Missions.
@MainActor
struct MissionPlacement {
    #if MISSIONS
    private var placed: [MissionLiveContent.Place: [MissionLiveContent]] = [:]
    private var keyed: String?
    private var leadName: String?
    #endif

    init(tab: TabItem, items: [ChatItem], hasOlder: Bool) {
        #if MISSIONS
        guard Missions.isOn else { return }
        let cards = MissionCards.shared.cards(lead: tab.id)
        guard !cards.isEmpty else { return }
        leadName = tab.shortName
        let entries = items.map { (id: $0.id, at: $0.entry.at) }
        for card in cards {
            guard let place = MissionLiveContent.place(created: card.created, entries: entries, hasOlder: hasOlder) else { continue }
            placed[place, default: []].append(card)
        }
        keyed = cards.last { $0.canStop }?.id
        #endif
    }

    @ViewBuilder
    func view(_ place: PlaceKey) -> some View {
        #if MISSIONS
        ForEach(placed[place.missionPlace] ?? []) { card in
            MissionLiveCard(card: card, takesKeys: card.id == keyed, leadName: leadName)
                .askCardTransition()
        }
        #endif
    }

    enum PlaceKey { case top, end, after(String)
        #if MISSIONS
        var missionPlace: MissionLiveContent.Place {
            switch self {
            case .top: .top
            case .end: .end
            case .after(let id): .after(id)
            }
        }
        #endif
    }
}


/// "↶ Undo turn": puts the files back to how they were when the last turn started (docs/42 item 2). The changes
/// pane's toolbar has the same button; both run `ChangesState.undoTurn`.
struct UndoTurnButton: View {
    let state: ChangesState

    @State private var hovering = false

    var body: some View {
        Button { state.undoTurn?() } label: {
            HStack(spacing: 5) {
                if state.undoingTurn {
                    ProgressView().controlSize(.mini)
                } else {
                    Icon(.undo, size: 12)
                }
                Text(state.undoingTurn ? "Undoing…" : "Undo turn")
                    .font(TypeScale.small.weight(.medium))
            }
            .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Theme.overlay(hovering ? 0.09 : 0.05), in: .rect(cornerRadius: 6))
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(PressStyle())
        .disabled(state.undoingTurn)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.standard, value: state.undoingTurn)
        .fixedSize()
        .tip("Put the files back to how they were before this turn")
        .accessibilityLabel("Undo turn")
        .accessibilityHint("Puts the files this turn changed back to how they were before it. Redo brings them back.")
    }
}
