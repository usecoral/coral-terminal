import AppKit
import CoralKit

// Commands the agent asks the person to run (Figma AC1 to AC4): which "! command" lines on a surface's screen the
// agent's own reply holds, the dotted underlines that say so, and what Run, Paste and Copy do.

extension SurfaceView {
    /// The agent command whose line is at a point (view coordinates, AppKit's bottom-left origin), with its rect
    /// (top-left origin): one the watch found and the reply vouches for, never a guess from the text alone.
    /// The row is read again here: a scroll moves the text with no output, and the watch may not have looked yet.
    func commandSpot(at point: NSPoint) -> LinkHover.Spot? {
        let topLeft = CGPoint(x: point.x, y: bounds.height - point.y)
        guard let spot = links.commands.first(where: { $0.rect.insetBy(dx: 0, dy: -1).contains(topLeft) }),
              case .command(let command) = spot.link, let grid else { return nil }
        let row = Int(((spot.rect.midY - Self.gridInset.height) / grid.cell.height).rounded(.down))
        guard let text = rowText(row), let found = AskedCommands.find(in: text),
              AskedCommands.match(found.text, next: rowText(row + 1), among: [command.text]) != nil else { return nil }
        return spot
    }

    /// The rule line at a point (AL2), as `commandSpot` does for a command: one the watch found, read again here.
    func ruleSpot(at point: NSPoint) -> LinkHover.Spot? {
        let topLeft = CGPoint(x: point.x, y: bounds.height - point.y)
        guard let spot = links.rules.first(where: { $0.rect.insetBy(dx: 0, dy: -1).contains(topLeft) }),
              case .rule(let rule, _) = spot.link, let grid else { return nil }
        let row = Int(((spot.rect.midY - Self.gridInset.height) / grid.cell.height).rounded(.down))
        guard let text = rowText(row), AllowRules.find(in: text)?.rule == rule else { return nil }
        return spot
    }

    /// The line-to-add at a point (FE1): one the watch found as part of its block, its row read again here.
    func addSpot(at point: NSPoint) -> LinkHover.Spot? {
        let topLeft = CGPoint(x: point.x, y: bounds.height - point.y)
        guard let spot = links.adds.first(where: { $0.rect.insetBy(dx: 0, dy: -1).contains(topLeft) }),
              case .fileAdd(let add) = spot.link, let grid else { return nil }
        let row = Int(((spot.rect.midY - Self.gridInset.height) / grid.cell.height).rounded(.down))
        let wanted = Set(add.lines.map { $0.trimmingCharacters(in: .whitespaces) })
        guard let text = rowText(row), wanted.contains(text.trimmingCharacters(in: .whitespaces)) else { return nil }
        return spot
    }

    /// The line of SQL at a point (SQ1): one the watch found as part of its block, its row read again here.
    func sqlSpot(at point: NSPoint) -> LinkHover.Spot? {
        let topLeft = CGPoint(x: point.x, y: bounds.height - point.y)
        guard let spot = links.sql.first(where: { $0.rect.insetBy(dx: 0, dy: -1).contains(topLeft) }),
              case .sql(let sql) = spot.link, let grid else { return nil }
        let row = Int(((spot.rect.midY - Self.gridInset.height) / grid.cell.height).rounded(.down))
        guard let text = rowText(row)?.trimmingCharacters(in: .whitespaces), !text.isEmpty,
              sql.components(separatedBy: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == text }) else { return nil }
        return spot
    }

    /// Every row on screen in a block of one of `blocks` (SQ1), as `addLines` does.
    func sqlLines(in screen: String, among blocks: [String]) -> [SQLBlockSpot] {
        guard let grid, !blocks.isEmpty else { return [] }
        // Nothing of any block on screen: the rows aren't read.
        guard blocks.contains(where: { sql in
            sql.split(separator: "\n").first.map { screen.contains($0.trimmingCharacters(in: .whitespaces)) } ?? false
        }) else { return [] }
        // Row by row: in the screen's text a line that wraps is one line, and every row under it is counted one less.
        let lines = (0..<grid.rows).map { rowText($0) ?? "" }
        var seen: [String: Int] = [:]
        return SQLScan.spots(in: lines, among: blocks).compactMap { hit in
            guard let first = hit.rows.first?.row else { return nil }
            let ordinal = seen[hit.sql, default: 0]
            seen[hit.sql] = ordinal + 1
            let above = first > 0 ? rowText(first - 1) : nil
            // A row with nothing after it, on screen: never the first lines of a longer block that is cut off.
            let next = (hit.rows.last?.row ?? 0) + 1
            let ends = next < grid.rows && (rowText(next) ?? "x").allSatisfy(\.isWhitespace)
            // A wide character takes two cells, and its line ends further than counted.
            let narrow = hit.rows.allSatisfy { lines[$0.row].unicodeScalars.allSatisfy { $0.value < 0x1100 } }
            return SQLBlockSpot(sql: hit.sql, rows: hit.rows.map { Self.rect(row: $0.row, columns: $0.columns, cell: grid.cell) },
                                firstRow: first, cell: grid.cell,
                                blankAbove: above.map { $0.allSatisfy(\.isWhitespace) } ?? false,
                                buttonsFit: ends && narrow, ordinal: ordinal)
        }
    }

    /// Whether the screen shows this SQL where it was found, every row read again now.
    func shows(_ spot: SQLBlockSpot) -> Bool {
        guard let grid, grid.cell == spot.cell else { return false }
        let rows = (0..<grid.rows).map { rowText($0) ?? "" }
        let all = imageHost.map { $0.window.ui.allowAsks.sql(in: $0.tab) } ?? []
        return SQLScan.spots(in: rows, among: all).contains { $0.sql == spot.sql && $0.rows.first?.row == spot.firstRow }
    }

    /// Whether the block a SQL spot is of has its own buttons on screen, so no card is needed.
    func hasButtons(_ spot: LinkHover.Spot) -> Bool {
        links.sqlBlocks.contains { $0.rows.contains(spot.rect) && $0.place(width: bounds.width) != nil }
    }

    /// What the buttons on this terminal's SQL do, in its tab.
    var sqlActions: SQLBlockActions? {
        guard let host = imageHost else { return nil }
        return host.window.sqlActions(for: host.tab)
    }

    /// Open in SQL editor: beside the tab, on the person's click. Nothing runs.
    func openSQL(_ sql: String) {
        guard let host = imageHost else { return }
        host.window.openSQL(sql, tab: host.tab)
    }

    /// Every row on screen in a block of one of `adds` (FE1), with its rect (top-left origin). `screen`: the screen's
    /// text as just read; a block found there is checked against the rows themselves.
    func addLines(in screen: String, among adds: [FileAdd]) -> [LinkHover.Spot] {
        guard let grid, !adds.isEmpty else { return [] }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var spots: [LinkHover.Spot] = []
        for hit in FileAdds.blocks(in: Array(lines.prefix(grid.rows)), among: adds) {
            let rows = hit.row..<(hit.row + hit.columns.count)
            guard rows.allSatisfy({ rowText($0) == lines[$0] }) else { continue }
            for (row, columns) in zip(rows, hit.columns) {
                spots.append(LinkHover.Spot(link: .fileAdd(hit.add), rect: Self.rect(row: row, columns: columns, cell: grid.cell)))
            }
        }
        return spots
    }

    /// Every rule line on screen now (AL2): the rule and its rect (top-left origin). Read as `commandLines` reads.
    func ruleLines(in screen: String) -> [(rule: AllowRule, rect: CGRect)] {
        guard let grid else { return [] }
        var found: [(AllowRule, CGRect)] = []
        func take(_ text: String, row: Int) {
            if let line = AllowRules.find(in: text) {
                found.append((line.rule, Self.rect(row: row, columns: line.columns, cell: grid.cell)))
            }
        }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        for (row, line) in lines.enumerated() where line.contains("(") || line.contains("\"") {
            guard row < grid.rows, let text = rowText(row), text == line else {
                found = []
                for row in 0..<grid.rows {
                    if let text = rowText(row) { take(text, row: row) }
                }
                return found
            }
            take(text, row: row)
        }
        return found
    }

    /// Every "! command" line on screen now: its text as shown, its rect (top-left origin) and the next row's text,
    /// which shows the rest of a command the agent wrapped.
    /// `screen`: the screen's text as just read (`viewportText`); its line i is row i while no row above wraps, so
    /// only the rows whose line could hold one are read, and the first that differs has every row read instead.
    func commandLines(in screen: String) -> [(text: String, rect: CGRect, next: String?)] {
        guard let grid else { return [] }
        var found: [(String, CGRect, String?)] = []
        func take(_ text: String, row: Int) {
            if let command = AskedCommands.find(in: text) {
                found.append((command.text, Self.rect(row: row, columns: command.columns, cell: grid.cell),
                              row + 1 < grid.rows ? rowText(row + 1) : nil))
            }
        }
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        for (row, line) in lines.enumerated() where line.contains("! ") {
            guard row < grid.rows, let text = rowText(row), text == line else {
                found = []
                for row in 0..<grid.rows {
                    if let text = rowText(row) { take(text, row: row) }
                }
                return found
            }
            take(text, row: row)
        }
        return found
    }

    /// Whether this surface's tab is an agent whose replies Coral reads (Claude Code, Codex): only there are command
    /// lines looked for.
    var readsAgentCommands: Bool {
        guard let host = imageHost, let tab = host.window.model.tabs.first(where: { $0.id == host.tab }) else { return false }
        // A plain Terminal tab never asks; a sample one has no transcript of its own.
        return tab.kind == .claudeCode || tab.kind == .codex
    }

    /// The tab shows and its agent writes a transcript Coral reads (Claude Code, Codex): its command lines are
    /// underlined from now on. `owner`: who asks (a pane).
    func watchCommands(_ owner: UUID) {
        let watch = commandWatch ?? AskedCommandWatch(surface: self)
        commandWatch = watch
        watch.start(owner)
    }

    func unwatchCommands(_ owner: UUID) {
        commandWatch?.stop(owner)
    }

    // MARK: Actions

    /// Run (AC1): "! command" typed into the tab's agent with a Return, through the window's checks.
    func runCommand(_ command: AskedCommand) {
        guard let host = imageHost else { return }
        Task { [weak self] in
            let problem = await host.window.runAgentCommand(command, tab: host.tab)
            guard let self else { return }
            if let problem {
                TerminalLinkActions.toast(problem, from: self)
            } else {
                self.links.markRan(command)
            }
        }
    }

    /// Paste (⌘-click): "! command" into the agent's prompt, no Return, as ⌘V puts text in. Not while the agent is
    /// busy: a dialog in its prompt's place could take the command's letters as answers.
    func pasteCommand(_ command: AskedCommand) {
        if commandRunState == .working {
            TerminalLinkActions.toast("\(commandAgentName) is busy. Paste when it stops.", from: self)
            return
        }
        pasteGuarded(command.typed)
    }

    /// What Run can do on this surface's tab now (AC1, AC3), for the card.
    var commandRunState: AskedCommandRunState {
        guard let host = imageHost else { return .unavailable }
        return host.window.agentCommandState(host.tab)
    }

    /// The agent's name on the card's head ("Claude 1").
    var commandAgentName: String {
        imageHost.flatMap { $0.window.agentName(of: $0.tab) } ?? "The agent"
    }
}

/// Whether Run can type into the tab's agent now.
enum AskedCommandRunState: Equatable {
    /// The prompt is empty and the agent waits.
    case ready
    /// The person's own words are in the prompt: Return would send them too (AC3).
    case draft
    /// The agent is in the middle of a turn.
    case working
    /// Coral can't type into this agent (no live link, or an agent with no shell mode it knows).
    case unavailable
}

/// Keeps a surface's command underlines (`LinkHover.commands`) under the "! command" lines its agent's replies ask
/// for, while its tab shows. Like `ImageMarkWatch`, it looks when output arrives (at most every `gap`) and once a
/// second; a look reads the screen's text, and only when that holds a candidate line does it ask the window for the
/// commands in the agent's replies (read from the transcript Chat reads, off the main thread).
@MainActor
final class AskedCommandWatch {
    static let gap: TimeInterval = 0.15
    static let tick: TimeInterval = 1

    private weak var surface: SurfaceView?
    private var owners: Set<UUID> = []
    private var timer: Timer?
    private var pending: DispatchWorkItem?
    private var lastLook: TimeInterval = 0
    private var screen: String?
    private var grid: (cell: CGSize, columns: Int, rows: Int)?
    /// The candidate lines on screen as last read.
    private var found: [(text: String, rect: CGRect, next: String?)] = []
    /// The rule lines on screen as last read (AL2).
    private var foundRules: [(rule: AllowRule, rect: CGRect)] = []
    /// The screen when rule lines last asked for the replies again: a line no reply holds asks once per screen.
    private var ruleRefreshScreen: String?
    private var lastRefresh: TimeInterval = 0
    /// Each reply's commands, by the reply's id and length: a reply is read once, not on every look.
    private var parsed: [String: (length: Int, commands: [String])] = [:]
    /// What a look found: each reply's commands, with when the reply was written.
    private struct Asked {
        let text: String
        let at: Date?
    }

    init(surface: SurfaceView) {
        self.surface = surface
    }

    func start(_ owner: UUID) {
        owners.insert(owner)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] timer in
            nonisolated(unsafe) let timer = timer
            MainActor.assumeIsolated {
                guard let self, self.surface != nil else {
                    timer.invalidate()
                    return
                }
                self.look()
            }
        }
        timer.tolerance = Self.tick / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    func stop(_ owner: UUID) {
        owners.remove(owner)
        guard owners.isEmpty, timer != nil else { return }
        timer?.invalidate()
        timer = nil
        pending?.cancel()
        pending = nil
        surface?.onNextCommandOutput(nil)
        screen = nil
        grid = nil
        found = []
        foundRules = []
        parsed = [:]
        surface?.links.setCommands([])
        surface?.links.setRules([])
        surface?.links.setAdds([])
        addsScreen = nil
        surface?.links.setSQL([])
        sqlScreen = nil
    }

    func screenChanged() {
        guard timer != nil, pending == nil else { return }
        let wait = max(0, Self.gap - (ProcessInfo.processInfo.systemUptime - lastLook))
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.look()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func look() {
        guard timer != nil, let surface else { return }
        lastLook = ProcessInfo.processInfo.systemUptime
        guard surface.window?.occlusionState.contains(.visible) == true else { return }
        // Asked on each look, not once: the tab is known only once the surface is in its window.
        guard surface.readsAgentCommands else {
            surface.links.setCommands([])
            surface.links.setRules([])
            surface.links.setAdds([])
            surface.links.setSQL([])
            return
        }
        surface.onNextCommandOutput { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.screenChanged() } }
        }
        guard let text = surface.viewportText(), let now = surface.grid else {
            screen = nil
            found = []
            foundRules = []
            surface.links.setCommands([])
            surface.links.setRules([])
            surface.links.setAdds([])
            surface.links.setSQL([])
            return
        }
        if text != screen || grid.map({ $0 != now }) ?? true {
            screen = text
            grid = now
            // New rects for the same text when the grid changed.
            addsScreen = nil
            sqlScreen = nil
            found = text.contains("! ") ? surface.commandLines(in: text) : []
            foundRules = text.contains("(") || text.contains("\"") ? surface.ruleLines(in: text) : []
        }
        lookRules()
        lookAdds(text)
        lookSQL(text)
        guard !found.isEmpty, let host = surface.imageHost else {
            surface.links.setCommands([])
            return
        }
        // Asked every look with no screen read: the reply that vouches for a line may land in the file after it shows.
        let replies = commands(in: host.window.agentReplies(in: host.tab))
        let texts = replies.map(\.text)
        let spots = found.compactMap { line -> LinkHover.Spot? in
            guard let full = AskedCommands.match(line.text, next: line.next, among: texts),
                  let reply = replies.last(where: { $0.text == full }) else { return nil }
            return LinkHover.Spot(link: .command(AskedCommand(full, askedAt: reply.at)), rect: line.rect)
        }
        surface.links.setCommands(spots)
        // A line no reply vouches for yet: the reply may be in the file and not read. Asked at most once a second.
        let uptime = ProcessInfo.processInfo.systemUptime
        if spots.count < found.count, uptime - lastRefresh >= 1 {
            lastRefresh = uptime
            host.window.refreshAgentReplies(host.tab)
        }
    }

    /// The lines to add on screen (FE1), looked for only when a recent reply asks for some and the screen changed.
    private var addsScreen: String?
    private var addsKey: [FileAdd] = []

    private func lookAdds(_ text: String) {
        guard let surface, let host = surface.imageHost else { return }
        let adds = host.window.ui.allowAsks.adds(in: host.tab)
        guard !adds.isEmpty else {
            surface.links.setAdds([])
            return
        }
        guard text != addsScreen || adds != addsKey else { return }
        addsScreen = text
        addsKey = adds
        surface.links.setAdds(surface.addLines(in: text, among: adds))
    }

    /// SQL on screen (SQ1), looked for only when a recent reply holds some and the screen changed.
    private var sqlScreen: String?
    private var sqlKey: [String] = []

    /// The SQL is looked for again right after a scroll, once per turn.
    private var sqlFollowing = false
    /// While the program itself scrolls (it takes the mouse), the SQL waits for its screen to rest.
    private var sqlRestsAt: TimeInterval = 0
    static let rest: TimeInterval = 0.25
    private var sqlWaiting = false
    private var lastReplyRead: TimeInterval = 0

    /// The person scrolled. The terminal's own scroll has moved the rows by now, so the block moves with them in the
    /// same turn, with no fade. A program that takes the mouse redraws when it likes: its block goes once and comes
    /// back once it rests.
    func sqlScrolled(byProgram: Bool) {
        guard timer != nil, !sqlKey.isEmpty else { return }
        if byProgram {
            sqlRestsAt = ProcessInfo.processInfo.systemUptime + Self.rest
            surface?.links.setSQL([])
            sqlScreen = nil
            screenChanged()
            return
        }
        guard !sqlFollowing else { return }
        sqlFollowing = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.sqlFollowing = false
                guard self.timer != nil, let text = self.surface?.viewportText() else { return }
                self.sqlScreen = nil
                self.lookSQL(text)
            }
        }
    }

    private func lookSQL(_ text: String) {
        guard let surface, let host = surface.imageHost else { return }
        // The Terminal face has nothing else that reads the agent's replies (Chat reads them while it shows): read them
        // again when they change, at most once a second. It also brings in the files to add (FE1) and rules (AL2).
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime - lastReplyRead >= 1 {
            lastReplyRead = uptime
            host.window.refreshAgentReplies(host.tab)
        }
        let blocks = host.window.ui.allowAsks.sql(in: host.tab)
        guard !blocks.isEmpty else {
            surface.links.setSQL([])
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= sqlRestsAt else {
            // Asked again when it rests; the keys are kept so a scroll then still counts.
            sqlKey = blocks
            if !sqlWaiting {
                sqlWaiting = true
                DispatchQueue.main.asyncAfter(deadline: .now() + (sqlRestsAt - now) + 0.02) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.sqlWaiting = false
                        self?.screenChanged()
                    }
                }
            }
            return
        }
        guard text != sqlScreen || blocks != sqlKey else { return }
        sqlScreen = text
        sqlKey = blocks
        surface.links.setSQL(surface.sqlLines(in: text, among: blocks))
    }

    /// Rule lines (AL2): only those a recent reply asks to allow, matched by the rule's whole text.
    private func lookRules() {
        guard let surface else { return }
        guard !foundRules.isEmpty, let host = surface.imageHost else {
            surface.links.setRules([])
            return
        }
        let asks = host.window.ui.allowAsks.asks(in: host.tab)
        let spots = foundRules.compactMap { line -> LinkHover.Spot? in
            guard let ask = asks.last(where: { $0.rules.contains(line.rule) }) else { return nil }
            return LinkHover.Spot(link: .rule(line.rule, ask: ask.id), rect: line.rect)
        }
        surface.links.setRules(spots)
        let uptime = ProcessInfo.processInfo.systemUptime
        if spots.count < foundRules.count, uptime - lastRefresh >= 1, ruleRefreshScreen != screen {
            lastRefresh = uptime
            ruleRefreshScreen = screen
            host.window.refreshAgentReplies(host.tab)
        }
    }

    private func commands(in replies: [ChatItem]) -> [Asked] {
        var kept: [String: (length: Int, commands: [String])] = [:]
        let all = replies.map(\.entry).flatMap { reply -> [Asked] in
            let length = reply.text.utf8.count
            let commands = parsed[reply.id].flatMap { $0.length == length ? $0.commands : nil }
                ?? AskedCommands.commands(inReply: reply.text)
            kept[reply.id] = (length, commands)
            return commands.map { Asked(text: $0, at: reply.at) }
        }
        parsed = kept
        return all
    }
}
