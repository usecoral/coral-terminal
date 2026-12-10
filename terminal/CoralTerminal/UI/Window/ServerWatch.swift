import AppKit
import TerminalKit
import os

/// Running servers (T6.4, Figma `1269:12841`): which ports each real tab's processes listen on, read every
/// `interval` while the app is in front and at once when the Servers list opens or a server is stopped or started.
/// Stop signals the server's own processes (SIGTERM, SIGKILL after a wait); a stopped server stays listed with Start,
/// which puts its command at the prompt of a new Terminal right after its tab, in the folder it ran in, for Return.
@MainActor
final class ServerWatch {
    private static let log = Logger(subsystem: "app.usecoral.Terminal", category: "servers")

    private let actions: CoralActions
    private var model: any WorkspaceReading { actions.workspace }
    /// Each tab's host session (`SurfaceStore.session(of:)`).
    var session: (String) -> UUID? = { _ in nil }
    /// Each session's shell, by the hosts' word. Called off the main actor.
    var pids: @Sendable () -> [UUID: Int32] = { PTYHostClient.sessionPIDs() }
    /// Start again: a command in a new Terminal in a folder, right after `beside` or else loose in `project`, run at
    /// once or (`now` false) waiting for Return. False when no tab opened.
    var run: ((_ command: String, _ folder: String, _ beside: TabItem?, _ project: String, _ now: Bool) -> Bool)?
    /// Whether to look past the tabs at every server of this user (filed by project folder). Tests turn it off.
    var outside = true
    var interval: Duration = .seconds(10)

    /// Servers stopped from here, by tab (outside Coral's tabs: by project), until their port is heard again or Start
    /// runs them.
    private var stopped: [String: [ServerItem]] = [:]
    private var stoppedOutside: [String: [ServerItem]] = [:]
    /// Each tab's shell as last read, for Stop.
    private var roots: [String: Int32] = [:]
    private var reading = false
    /// The whole-Mac look for servers outside the tabs runs at most this often, and whenever the list opens.
    var outsideEvery: Duration = .seconds(30)
    private var outsideAt: ContinuousClock.Instant?
    private var forceOutside = false
    /// The project folders as the disk spells them, read again only when the folders change.
    private var standardFolders: (keys: [String], folders: [(String, String)]) = ([], [])
    /// Servers whose Stop is on its way, so a second click doesn't stop them twice.
    private var stopping: Set<String> = []
    private var again = false
    private var loop: Task<Void, Never>?

    init(actions: CoralActions) {
        self.actions = actions
    }

    /// Starts reading: now, then every `interval` while the app is active.
    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if NSApp?.isActive ?? true { await self?.refresh() }
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stopWatching() {
        loop?.cancel()
        loop = nil
    }

    /// Reads every real tab's ports once (one read at a time; a call during one reads again after it). `outside`: look
    /// past the tabs now too (the list just opened).
    func refresh(outside: Bool = false) async {
        if outside { forceOutside = true }
        guard !reading else {
            again = true
            return
        }
        reading = true
        defer { reading = false }
        repeat {
            again = false
            await read()
        } while again
    }

    private func read() async {
        // Only tabs of a project on this Mac: a sample tab has no shell to read.
        let real = Set(model.projects.filter { $0.folder != nil }.map(\.id))
        let tabs = model.tabs.filter { real.contains($0.projectID) }.compactMap { tab in session(tab.id).map { (tab.id, $0) } }
        let pids = pids
        let due = outsideAt.map { ContinuousClock.now - $0 >= outsideEvery } ?? true
        let lookOutside = outside && !real.isEmpty && (due || forceOutside)
        if lookOutside {
            outsideAt = .now
            forceOutside = false
        }
        typealias Found = (root: Int32, listeners: [ListeningPorts.Listener])
        let (found, others, heard): ([String: Found], [ListeningPorts.Outside]?, Bool) = await Task.detached(priority: .utility) {
            var out: [String: Found] = [:]
            var mine: Set<pid_t> = []
            var heard = true
            if !tabs.isEmpty {
                let roots = pids()
                // No host answered (a slow host): keep what was shown, rather than blank every tab's servers.
                heard = !roots.isEmpty
                for (tab, session) in tabs {
                    guard let root = roots[session], let listeners = ListeningPorts.scan(root: root) else { continue }
                    out[tab] = (root, listeners)
                    mine.formUnion(ListeningPorts.tree(root))
                }
            }
            return (out, lookOutside ? ListeningPorts.outside(skip: mine) : nil, heard)
        }.value
        guard heard else { return }
        roots = found.mapValues(\.root)
        // A port a tab runs now is no longer a stopped outside server of its project.
        for tab in model.tabs {
            let ports = Set((found[tab.id]?.listeners ?? []).map { ":\($0.port)" })
            if !ports.isEmpty { stoppedOutside[tab.projectID]?.removeAll { ports.contains($0.port) } }
        }
        if let others { fileOutside(others) }
        for tab in model.tabs {
            let running = (found[tab.id]?.listeners ?? []).map { listener in
                var item = Self.item(listener, tab: tab.id)
                item.inAgentTab = tab.isAgent || listener.underAgent
                return item
            }
            let ports = Set(running.map(\.port))
            let kept = (stopped[tab.id] ?? []).filter { !ports.contains($0.port) }
            stopped[tab.id] = kept.isEmpty ? nil : kept
            actions.setServers((running + kept).sorted { ($0.portNumber ?? 0) < ($1.portNumber ?? 0) }, for: tab.id)
        }
        stopped = stopped.filter { tab, _ in model.tabs.contains { $0.id == tab } }
    }

    /// Each server outside the tabs goes to the project with the longest folder holding its own; one in no project's
    /// folder (a database, another app) isn't listed.
    private func fileOutside(_ others: [ListeningPorts.Outside]) {
        let keys = model.projects.compactMap { p in p.folder.map { "\(p.id)\u{0}\($0)" } }
        if keys != standardFolders.keys {
            standardFolders = (keys, model.projects.compactMap { p in p.folder.map { (p.id, Self.standard($0)) } })
        }
        let folders = standardFolders.folders
        var byProject: [String: [ServerItem]] = [:]
        for other in others {
            let cwd = Self.standard(other.cwd)
            guard let project = folders.filter({ cwd == $0.1 || cwd.hasPrefix($0.1 + "/") })
                .max(by: { $0.1.count < $1.1.count })?.0 else { continue }
            var item = ServerItem(id: "\(Self.outsidePrefix)\(project):\(other.listener.port)", port: ":\(other.listener.port)",
                                  label: Self.name(other.listener), tabID: "", owner: other.app ?? "",
                                  pid: other.listener.pid, arguments: other.listener.arguments,
                                  folder: other.listener.folder ?? other.cwd)
            item.projectID = project
            item.inAgentTab = other.listener.underAgent
            byProject[project, default: []].append(item)
        }
        for project in Set(byProject.keys).union(stoppedOutside.keys) {
            let ports = Set((byProject[project] ?? []).map(\.port))
            let kept = (stoppedOutside[project] ?? []).filter { !ports.contains($0.port) }
            stoppedOutside[project] = kept.isEmpty ? nil : kept
            byProject[project] = ((byProject[project] ?? []) + kept).sorted { ($0.portNumber ?? 0) < ($1.portNumber ?? 0) }
        }
        actions.setOutsideServers(byProject)
    }

    /// Ids of servers outside the tabs: "outside:<project>:<port>".
    nonisolated static let outsidePrefix = "outside:"

    nonisolated static func standard(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    nonisolated static func item(_ listener: ListeningPorts.Listener, tab: String) -> ServerItem {
        ServerItem(id: "\(tab):\(listener.port)", port: ":\(listener.port)", label: name(listener),
                   tabID: tab, owner: "", pid: listener.pid, arguments: listener.arguments, folder: listener.folder)
    }

    /// The row's name: from the server's own words ("vite", "storybook"), else its job's.
    nonisolated static func name(_ listener: ListeningPorts.Listener) -> String {
        ListeningPorts.label(listener.own.isEmpty ? listener.arguments : listener.own)
    }

    private func server(_ id: String) -> ServerItem? {
        if id.hasPrefix(Self.outsidePrefix) {
            return model.outsideServers.values.lazy.flatMap { $0 }.first { $0.id == id }
        }
        // "<tab>:<port>": the tab's own list, not every project's.
        guard let colon = id.lastIndex(of: ":") else { return nil }
        return model.serverItems(for: String(id[..<colon])).first { $0.id == id }
    }

    // MARK: Stop, Start, Open

    /// Stop: the server's own processes, after checking it still holds its port under its tab's shell. False for a
    /// sample row or one already stopped.
    func stop(_ id: String) -> Bool {
        guard let item = server(id), !item.stopped, !stopping.contains(id), let pid = item.pid, let port = item.portNumber
        else { return false }
        // Outside a tab: under its own terminal session (its shell); with that shell gone (a closed window, nohup), the
        // server's own tree.
        let outside = item.tabID.isEmpty
        let session = getsid(pid)
        let outsideRoot = session > 1 && ListeningPorts.tree(session).contains(pid) ? session : pid
        guard let root = outside ? outsideRoot : roots[item.tabID] else { return false }
        let listener = ListeningPorts.Listener(port: port, pid: pid, group: 0, arguments: item.arguments, folder: item.folder)
        let agentTab = outside ? false : model.tabs.first { $0.id == item.tabID }?.isAgent ?? true
        stopping.insert(id)
        Task {
            let gone = await Task.detached(priority: .userInitiated) { () -> Bool? in
                guard let target = ListeningPorts.target(listener, root: root, agentTab: agentTab) else { return nil }
                return await ListeningPorts.stop(target, within: root)
            }.value
            stopping.remove(id)
            switch gone {
            case nil:
                Self.log.notice("Stop: \(port, privacy: .public) is no longer the same server")
                actions.showToast(Toast(text: "\(item.port) changed; nothing was stopped"))
            case false?:
                actions.showToast(Toast(text: "Couldn't stop \(item.port)"))
            case true?:
                var stoppedItem = item
                stoppedItem.stopped = true
                stoppedItem.pid = nil
                if let project = item.projectID, outside {
                    stoppedOutside[project, default: []].removeAll { $0.port == item.port }
                    stoppedOutside[project, default: []].append(stoppedItem)
                } else {
                    stopped[item.tabID, default: []].removeAll { $0.port == item.port }
                    stopped[item.tabID, default: []].append(stoppedItem)
                }
                actions.showToast(Toast(text: "Stopped \(item.port)"))
            }
            await refresh()
        }
        return true
    }

    /// Start again: its command waiting in a new Terminal right after its tab, where it ran. False with no command.
    func start(_ id: String) -> Bool {
        guard let item = server(id), item.stopped, let run else { return false }
        guard !item.arguments.isEmpty else {
            // Never a silent click: say why nothing opened.
            actions.showToast(Toast(text: "Coral can't tell how \(item.port) was started"))
            return true
        }
        let tab = model.tabs.first { $0.id == item.tabID }
        guard let project = tab?.projectID ?? item.projectID else { return false }
        let folder = item.folder ?? tab.flatMap { model.launches[$0.id]?.workingFolder }
            ?? model.projects.first { $0.id == project }?.folder ?? NSHomeDirectory()
        // A server from your own Terminal or from outside Coral already runs with your rights: its words, even rewritten,
        // gain nothing by running, so they run. One an agent started waits for Return, outside the agent's guard.
        let now = !item.inAgentTab
        guard run(Self.command(item.arguments), folder, tab, project, now) else { return false }
        stopped[item.tabID]?.removeAll { $0.id == id }
        stoppedOutside[project]?.removeAll { $0.id == id }
        actions.showToast(Toast(text: now ? "Starting \(item.port)" : "Press Return to start \(item.port)"))
        Task { await refresh() }
        return true
    }

    /// The words as one shell line: it runs exactly what ran before, and nothing more. A word of plain characters
    /// stays as it is, so the line reads as typed; any other is quoted (`=` too, which first would set a variable, and
    /// `~`, which would expand).
    nonisolated static func command(_ arguments: [String]) -> String {
        arguments.map { word in
            let plain = !word.isEmpty && word.unicodeScalars.allSatisfy { c in
                c.isASCII && (CharacterSet.alphanumerics.contains(c) || "-_./:@%+,".unicodeScalars.contains(c))
            }
            return plain ? word : Shell.quote(word)
        }.joined(separator: " ")
    }

    /// Open: http://localhost:<port> in the default browser.
    func open(_ id: String) -> Bool {
        guard let port = server(id)?.portNumber, let url = Self.url(port) else { return false }
        NSWorkspace.shared.open(url)
        return true
    }

    nonisolated static func url(_ port: Int) -> URL? {
        guard (1...65_535).contains(port) else { return nil }
        return URL(string: "http://localhost:\(port)")
    }
}
