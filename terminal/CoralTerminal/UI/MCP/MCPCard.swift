import CoralKit
import SwiftUI

/// What the /mcp card asks of the Mac and of its tab's agent. Tests and the sample pass their own.
struct MCPSeams {
    /// Every server and its state; nil when Claude Code couldn't say.
    var list: @MainActor () async -> [MCPServerInfo]?
    /// Opens the browser and waits; true once signed in. Cancelling the task stops waiting.
    var signIn: @MainActor (_ name: String) async -> Bool
    var signOut: @MainActor (_ name: String) async -> Bool
    /// One server's state now; nil when Claude Code couldn't say.
    var state: @MainActor (_ name: String) async -> MCPServerInfo.State?
    /// Has this chat connect the server again: an open chat doesn't notice a sign-in or a sign-out by itself (Fact, Claude
    /// Code 2.1.355, 2026-12-23). `waiting` hears whether it waits for the agent's turn to end. What the agent answered;
    /// nil when it didn't.
    var reconnect: @MainActor (_ name: String, _ waiting: @escaping @MainActor (Bool) -> Void) async -> MCPServerInfo.State?
    /// Claude Code's own /mcp screen, in Terminal.
    var openInTerminal: @MainActor () -> Void
    var announce: @MainActor (String) -> Void
}

/// The MCP servers in a tab's Chat (Figma "MC · /mcp inside Chat", MC1 to MC5): /mcp shows them here, and Claude
/// Code's own menu, which only Terminal can draw, never opens.
@MainActor
@Observable
final class MCPCard {
    enum Phase: Equatable { case checking, ready, failed }

    /// What a server's row is doing.
    enum Doing: Equatable {
        /// The once-only word before a sign-out, which reaches every chat on this Mac.
        case asking(Change)
        case signingOut, inBrowser, reconnecting
        /// The agent is mid-turn: it reconnects when it stops.
        case waitingForAgent
        /// Signed out on this Mac; this chat lets go of the old account next, once the agent stops when `waiting`.
        case leaving(waiting: Bool)
    }

    enum Change: Equatable { case signOut, switchAccount }

    let tab: String
    let agent: String
    private(set) var openedAt: Date
    private(set) var phase = Phase.checking
    private(set) var servers: [MCPServerInfo] = []
    private(set) var names: [String: String] = [:]
    private(set) var doing: [String: Doing] = [:]
    /// Why a server's last button didn't work, under its name until the next try.
    private(set) var problems: [String: String] = [:]
    /// Every server shows, not only the first few.
    private(set) var expanded = false
    /// The server just connected: the card folds to it (MC5).
    private(set) var folded: String?

    @ObservationIgnored let seams: MCPSeams
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    /// Signed out on this Mac while this chat still holds the old account's connection.
    @ObservationIgnored private var heldHere: Set<String> = []
    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults

    static let signOutToldKey = "CoralTerminalMCPSignOutTold"
    /// How many rows show before "Show 4 more".
    static let shortCount = 5

    init(tab: String, agent: String, at: Date = Date(), seams: MCPSeams, defaults: UserDefaults = .standard) {
        self.tab = tab
        self.agent = agent
        openedAt = at
        self.seams = seams
        self.defaults = defaults
    }

    func shownName(_ name: String) -> String { names[name] ?? name }

    /// The rows now: the one just connected, or what needs the person, then the first connected ones.
    var rows: [MCPServerInfo] {
        if let folded, !expanded, doing.isEmpty, let server = servers.first(where: { $0.name == folded }) { return [server] }
        guard !expanded, servers.count > Self.shortCount + 1 else { return servers }
        // Whatever needs the person, or is at work, always shows.
        let must = servers.filter { [.needsSignIn, .failed, .needsYes, .signedIn].contains($0.state) || doing[$0.name] != nil || problems[$0.name] != nil }
        let room = max(0, Self.shortCount - must.count)
        let kept = Set((must + servers.filter { !must.contains($0) }.prefix(room)).map(\.name))
        return servers.filter { kept.contains($0.name) }
    }

    /// "Show 4 more", "Show all 9"; nil with nothing hidden.
    var moreLine: String? {
        let hidden = servers.count - rows.count
        guard hidden > 0 else { return nil }
        return rows.count == 1 ? "Show all \(servers.count)" : "Show \(hidden) more"
    }

    func showAll() { expanded = true }

    /// Something the person started is still going: another /mcp brings this card down instead of dropping that.
    var isBusy: Bool {
        doing.values.contains { if case .asking = $0 { false } else { true } }
    }

    func bringForward(at date: Date = Date()) { openedAt = date }

    // MARK: Reading

    func load() {
        listing?.cancel()
        phase = .checking
        listing = Task { [weak self] in
            guard let found = await self?.seams.list(), !Task.isCancelled, let self else {
                if !Task.isCancelled { self?.failedToRead() }
                return
            }
            self.take(MCPServerInfo.ordered(found))
            self.phase = .ready
            self.seams.announce(found.isEmpty ? "No MCP servers" : "MCP servers: \(MCPServerInfo.summary(found))")
        }
    }

    private func failedToRead() {
        phase = .failed
        seams.announce("Couldn't read the MCP servers")
    }

    private func take(_ list: [MCPServerInfo]) {
        servers = list
        names = MCPServerInfo.shownNames(list)
    }

    /// The rows stay where they are while the person works in them: only a server's state changes.
    private func set(_ name: String, _ state: MCPServerInfo.State) { update(name) { $0.state = state } }

    private func update(_ name: String, _ change: (inout MCPServerInfo) -> Void) {
        guard let i = servers.firstIndex(where: { $0.name == name }) else { return }
        change(&servers[i])
    }

    // MARK: Buttons

    func signIn(_ name: String) {
        run(name) { card in await card.browser(name) }
    }

    /// Stops the browser wait and opens a new one: a lost tab's link only works for its own wait.
    func openAgain(_ name: String) { signIn(name) }

    func change(_ name: String, _ change: Change) {
        if doing[name] != .asking(change), !defaults.bool(forKey: Self.signOutToldKey) {
            problems[name] = nil
            doing[name] = .asking(change)
            seams.announce("Signs out every chat on this Mac. \(change == .signOut ? "Sign out" : "Switch account"), or Cancel.")
            return
        }
        defaults.set(true, forKey: Self.signOutToldKey)
        run(name) { card in
            card.doing[name] = .signingOut
            guard await card.seams.signOut(name) else {
                if !Task.isCancelled { card.fail(name, "Couldn’t sign out") }
                return
            }
            guard !Task.isCancelled else { return }
            // "Signed out" is what Claude Code says of a server that uses a key too, and that one goes on working.
            if await card.seams.state(name) == .connected {
                guard !Task.isCancelled else { return }
                card.update(name) { $0.signsOut = false }
                return card.fail(name, "Has no sign-in")
            }
            guard !Task.isCancelled else { return }
            card.set(name, .needsSignIn)
            card.heldHere.insert(name)
            if change == .switchAccount { return await card.browser(name) }
            card.seams.announce("Signed out of \(card.shownName(name))")
            await card.leave(name)
        }
    }

    func tryAgain(_ name: String) {
        run(name) { card in await card.reconnect(name) }
    }

    func cancel(_ name: String) {
        tasks[name]?.cancel()
        tasks[name] = nil
        doing[name] = nil
        // A switch stopped half way: the old account is signed out, so this chat lets go of it too.
        if heldHere.contains(name), servers.first(where: { $0.name == name })?.state == .needsSignIn {
            run(name) { card in await card.leave(name) }
        }
    }

    /// The card is gone (its tab closed, or /mcp asked for a new one): nothing it started goes on.
    func close() {
        listing?.cancel()
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
    }

    private func run(_ name: String, _ work: @escaping @MainActor (MCPCard) async -> Void) {
        tasks[name]?.cancel()
        problems[name] = nil
        folded = nil
        tasks[name] = Task { [weak self] in
            guard let self else { return }
            await work(self)
            guard !Task.isCancelled else { return }
            self.doing[name] = nil
            self.tasks[name] = nil
        }
    }

    private func browser(_ name: String) async {
        doing[name] = .inBrowser
        seams.announce("Finish signing in to \(shownName(name)) in your browser")
        let done = await seams.signIn(name)
        guard !Task.isCancelled else { return }
        guard done else {
            if heldHere.contains(name) { await leave(name) }
            guard !Task.isCancelled else { return }
            return fail(name, "Sign-in didn’t finish")
        }
        set(name, .signedIn)
        await reconnect(name)
    }

    private func reconnect(_ name: String) async {
        doing[name] = .reconnecting
        let answer = await seams.reconnect(name) { [weak self] waiting in
            guard self?.tasks[name] != nil else { return }
            self?.doing[name] = waiting ? .waitingForAgent : .reconnecting
        }
        guard !Task.isCancelled else { return }
        guard let answer else { return fail(name, "\(agent) didn’t answer") }
        heldHere.remove(name)
        set(name, answer)
        switch answer {
        case .connected:
            expanded = false
            folded = name
            seams.announce("\(shownName(name)) connected")
        case .needsSignIn:
            seams.announce("\(shownName(name)) needs sign-in")
        default:
            fail(name, "\(agent) couldn’t connect")
        }
    }

    /// This chat drops the signed-out account's connection: asked to connect again, it finds no sign-in.
    private func leave(_ name: String) async {
        doing[name] = .leaving(waiting: false)
        let answer = await seams.reconnect(name) { [weak self] waiting in
            guard self?.tasks[name] != nil else { return }
            self?.doing[name] = .leaving(waiting: waiting)
        }
        guard !Task.isCancelled else { return }
        if answer == nil { fail(name, "This chat may still use the old account") } else { heldHere.remove(name) }
    }

    private func fail(_ name: String, _ words: String) {
        problems[name] = words
        seams.announce("\(shownName(name)): \(words)")
    }

    #if DEBUG
    /// Renders only (`-SampleMCP`): the card as it would be, nothing run.
    func sample(_ list: [MCPServerInfo], doing: [String: Doing] = [:], folded: String? = nil) {
        take(MCPServerInfo.ordered(list))
        self.doing = doing
        self.folded = folded
        phase = .ready
    }
    #endif
}

/// Every open /mcp card, one a tab, and the reconnects Coral typed for them.
@MainActor
@Observable
final class MCPCards {
    static let shared = MCPCards()

    private(set) var cards: [String: MCPCard] = [:]
    /// What Coral typed into each tab's agent for its card: not the person's words, so Chat doesn't show them as theirs.
    private var typed: [String: [(text: String, at: Date)]] = [:]

    /// The tab's card, brought down to now, while something on it is still going; false when there is none.
    func bringForward(_ tab: String) -> Bool {
        guard let card = cards[tab], card.isBusy else { return false }
        card.bringForward()
        return true
    }

    func open(_ card: MCPCard) {
        cards[card.tab]?.close()
        cards[card.tab] = card
    }

    func close(_ tab: String) {
        cards[tab]?.close()
        cards[tab] = nil
        typed[tab] = nil
    }

    func willType(_ text: String, tab: String, at: Date = Date()) {
        typed[tab, default: []].append((text, at))
    }

    func typedByCoral(_ item: ChatItem, tab: String) -> Bool {
        guard item.entry.kind == .prompt, let typed = typed[tab], let at = item.entry.at else { return false }
        return typed.contains { $0.text == item.entry.text && abs(at.timeIntervalSince($0.at)) < 30 }
    }

    static func command(reconnecting name: String) -> String { "/mcp reconnect \(name)" }

    /// The entry the card opened at `date` goes under: the last one from before it. nil: above them all.
    static func place(_ date: Date, in items: [ChatItem]) -> String? {
        items.last { ($0.entry.at ?? .distantPast) <= date }?.id
    }
}

/// The person's "/mcp" and the card under it.
struct MCPCardEntry: View {
    let card: MCPCard

    var body: some View {
        PromptBubble(entry: ConversationEntry(id: "mcp-\(card.tab)", kind: .prompt, at: card.openedAt, text: "/mcp"))
            .frame(maxWidth: .infinity, alignment: .trailing)
        MCPCardView(card: card)
            .askCardTransition()
    }
}

struct MCPCardView: View {
    let card: MCPCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let radius: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if card.phase == .failed {
                HStack(spacing: 6) {
                    Spacer()
                    CTButton("Open in Terminal") { card.seams.openInTerminal() }
                    CTButton("Try again") { card.load() }
                }
                .padding(10)
                .overlay(alignment: .top) { line }
            }
            ForEach(card.rows) { server in
                MCPServerRow(card: card, server: server)
                    .overlay(alignment: .top) { line }
                    .transition(.opacity)
            }
            if let more = card.moreLine {
                MoreRow(title: more) { card.showAll() }
                    .overlay(alignment: .top) { line }
            }
        }
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: Self.radius))
        .clipShape(.rect(cornerRadius: Self.radius))
        .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(Theme.hairline(0.10), lineWidth: 1))
        .textSelection(.disabled)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: card.rows)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: card.doing)
        .animation(Motion.standard, value: card.phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MCP servers")
    }

    private var line: some View { Theme.hairline(0.07).frame(height: 1) }

    private var header: some View {
        HStack(spacing: 8) {
            Text("MCP servers")
                .font(TypeScale.button)
                .foregroundStyle(Theme.textPrimary)
            Text(words)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.opacity)
            Spacer(minLength: 0)
            if card.phase == .checking { MCPRing(color: Theme.textTertiary) }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
    }

    private var words: String {
        switch card.phase {
        case .checking: "Checking…"
        case .failed: "Couldn’t read them"
        case .ready: card.servers.isEmpty ? "None yet" : MCPServerInfo.summary(card.servers)
        }
    }
}

/// "● linear  Needs sign-in   [Sign in]". A connected server's buttons show under the pointer or the keyboard.
private struct MCPServerRow: View {
    let card: MCPCard
    let server: MCPServerInfo
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var doing: MCPCard.Doing? { card.doing[server.name] }
    private var problem: String? { card.problems[server.name] }
    private var name: String { card.shownName(server.name) }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if turning { MCPRing(color: Theme.working) } else { Circle().fill(dot).frame(width: 8, height: 8) }
            }
            .frame(width: 12)
            .accessibilityHidden(true)
            HStack(spacing: 8) {
                Text(name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(server.name)
                Text(words)
                    .font(TypeScale.body)
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            HStack(spacing: 6) { buttons }
                .focused($focused)
                .fixedSize()
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .frame(height: 44)
        .background(Theme.overlay(hovering ? 0.05 : 0))
        .contentShape(.rect)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }

    @ViewBuilder
    private var buttons: some View {
        switch doing {
        case .asking(let change):
            CTButton("Cancel") { card.cancel(server.name) }
            CTButton(change == .signOut ? "Sign out" : "Switch account", style: .primary) { card.change(server.name, change) }
        case .inBrowser:
            CTButton("Open again") { card.openAgain(server.name) }
            CTButton("Cancel") { card.cancel(server.name) }
        case .waitingForAgent:
            CTButton("Cancel") { card.cancel(server.name) }
        case .leaving:
            CTButton("Sign in") { card.signIn(server.name) }
                .accessibilityLabel("Sign in to \(name)")
        case .signingOut, .reconnecting:
            EmptyView()
        case nil:
            switch server.state {
            case .needsSignIn:
                CTButton("Sign in", style: .primary) { card.signIn(server.name) }
                    .accessibilityLabel("Sign in to \(name)")
            case .failed:
                CTButton("Try again") { card.tryAgain(server.name) }
                    .accessibilityLabel("Try \(name) again")
            case .needsYes:
                CTButton("Open in Terminal") { card.seams.openInTerminal() }
            case .signedIn:
                CTButton("Reconnect") { card.tryAgain(server.name) }
                    .accessibilityLabel("Reconnect \(name)")
            case .connected:
                HStack(spacing: 6) {
                    // Connected on this Mac: a chat opened before the sign-in may not be.
                    CTButton("Reconnect") { card.tryAgain(server.name) }
                        .accessibilityLabel("Reconnect \(name)")
                    if server.signsOut {
                        CTButton("Sign out") { card.change(server.name, .signOut) }
                            .accessibilityLabel("Sign out of \(name)")
                        CTButton("Switch account") { card.change(server.name, .switchAccount) }
                            .accessibilityLabel("Switch \(name) account")
                    }
                }
                .opacity(hovering || focused ? 1 : 0)
                .animation(Motion.hover, value: hovering || focused)
            case .other:
                EmptyView()
            }
        }
    }

    private var turning: Bool {
        switch doing {
        case .signingOut, .inBrowser, .reconnecting, .waitingForAgent, .leaving: true
        case .asking, nil: false
        }
    }

    private var words: String {
        switch doing {
        case .asking: "Signs out every chat on this Mac"
        case .signingOut: "Signing out…"
        case .inBrowser: "Finish in your browser"
        case .reconnecting: "Connecting…"
        case .waitingForAgent: "Connects when \(card.agent) stops"
        case .leaving(let waiting): waiting ? "Signed out. This chat follows when \(card.agent) stops" : "Signed out…"
        case nil:
            if let problem { problem } else {
                switch server.state {
                case .connected: "Connected"
                case .needsSignIn: "Needs sign-in"
                case .failed: "Didn’t start"
                case .needsYes: "Needs your OK"
                case .signedIn: "Signed in, not connected here"
                case .other: "Not connected"
                }
            }
        }
    }

    private var tint: Color {
        if doing != nil { return Theme.textSecondary }
        if problem != nil { return Theme.failure }
        return switch server.state {
        case .needsSignIn, .needsYes: Theme.needsText
        case .failed: Theme.failure
        case .connected, .other, .signedIn: Theme.textTertiary
        }
    }

    private var dot: Color {
        switch server.state {
        case .connected: Theme.done
        case .needsSignIn, .needsYes, .signedIn: Theme.needs
        case .failed: Theme.failure
        case .other: Theme.neutralDot
        }
    }
}

private struct MoreRow: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 34)
                .frame(height: 38)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// A turning ring; with Reduce Motion it stays still.
private struct MCPRing: View {
    let color: Color
    @State private var turned = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .frame(width: 11, height: 11)
            .rotationEffect(.degrees(turned ? 360 : 0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turned = true }
            }
    }
}
