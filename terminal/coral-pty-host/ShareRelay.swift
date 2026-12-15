import Darwin
import Dispatch
import Foundation
import TerminalKit

/// P8.2: an agent Coral didn't start asks to share (`coral-terminal mods share NAME`). The host checked at accept that
/// the face is this bundle's `coral-terminal`; here it gives the ask its own id, says who asks from the asking process
/// (never from what the face sends), passes it to the window that follows asks, and hands the person's answer back.
/// One ask at a time; the face waits at most `ShareRequest.wait`. Pushing is the window's alone, on the person's
/// Share: nothing here can share anything.
@MainActor
final class ShareRelay {
    private struct Pending {
        let request: ShareRequest
        weak var face: Connection?
        weak var app: Connection?
        let timer: DispatchSourceTimer
    }

    private var pending: Pending?
    private let wait: TimeInterval
    /// When the person last said no to sharing each thing: the same ask is refused for `cooldown` after, so an agent
    /// can't put the sheet up again and again until a ↵ lands on it.
    private var declined: [String: Date] = [:]
    private let cooldown: TimeInterval
    /// Asks the person never answered (the agent gave up, or no answer in `wait`): the same thing waits `pause` before
    /// its sheet comes up again, so an agent can't ask, leave and ask again in a loop.
    private var unanswered: [String: Date] = [:]
    static let pause: TimeInterval = 30
    private let now: () -> Date

    init(wait: TimeInterval = ShareRequest.wait, cooldown: TimeInterval = ShareRequest.wait, now: @escaping () -> Date = Date.init) {
        self.wait = wait
        self.cooldown = cooldown
        self.now = now
    }

    /// From the face. `apps` are the connections that may show the sheet, best first.
    func ask(_ asked: ShareRequest, from face: Connection, apps: [Connection], sessionRoots: Set<pid_t>) {
        let id = UUID()
        guard asked.isWellFormed else {
            return face.send(.shareReply(ShareReply(id: id, outcome: .cantShare, detail: "That isn't a name Coral shares")))
        }
        guard pending == nil else {
            return face.send(.shareReply(ShareReply(id: id, outcome: .busy, detail: "Coral is already asking about another share")))
        }
        let at = now()
        declined = declined.filter { at.timeIntervalSince($0.value) < cooldown }
        unanswered = unanswered.filter { at.timeIntervalSince($0.value) < Self.pause }
        if unanswered[asked.thing] != nil {
            return face.send(.shareReply(ShareReply(id: id, outcome: .busy,
                                                    detail: "Coral asked about this a moment ago; ask again in a minute, or only if the person asks you")))
        }
        if let no = declined[asked.thing] {
            let minutes = max(1, Int((cooldown - at.timeIntervalSince(no)) / 60 + 0.5))
            return face.send(.shareReply(ShareReply(id: id, outcome: .busy,
                                                    detail: "The person said no to sharing this; ask again in \(minutes) minutes, or only if they ask you")))
        }
        // Only now, after the cheap refusals: a flood of asks costs no walk up the process tree.
        let request = ShareRequest(id: id, thing: asked.thing, asker: Self.asker(of: face.pid, sessionRoots: sessionRoots))
        guard let app = apps.first(where: { !$0.isClosed && $0.version >= FrameType.shareAsk.sinceVersion }) else {
            return face.send(.shareReply(ShareReply(id: request.id, outcome: .noWindow,
                                                    detail: "Open Coral Terminal, then ask again")))
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + wait)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.end(request.id, face: .noAnswer, app: .withdrawn) }
        }
        pending = Pending(request: request, face: face, app: app, timer: timer)
        timer.resume()
        app.send(.shareAsk(request))
    }

    /// From an app: the person's answer. Only the connection that was asked may answer, once.
    func reply(_ reply: ShareReply, from app: Connection) {
        guard let pending, pending.request.id == reply.id, pending.app === app, reply.outcome != .withdrawn else { return }
        self.pending = nil
        pending.timer.cancel()
        if reply.outcome == .declined {
            if declined.count >= 64 { declined.removeAll() }
            declined[pending.request.thing] = now()
        }
        pending.face?.send(.shareReply(ShareReply(id: reply.id, outcome: reply.outcome, detail: reply.detail)))
    }

    func connectionClosed(_ connection: Connection) {
        guard let pending else { return }
        if pending.face === connection || pending.face == nil {
            end(pending.request.id, face: nil, app: .withdrawn)
        } else if pending.app === connection || pending.app == nil {
            end(pending.request.id, face: .noWindow, app: nil)
        }
    }

    private func end(_ id: UUID, face: ShareReply.Outcome?, app: ShareReply.Outcome?) {
        guard let pending, pending.request.id == id else { return }
        self.pending = nil
        pending.timer.cancel()
        // Never answered: the face left, or no answer came in time (not a window that closed).
        if face == nil || face == .noAnswer {
            if unanswered.count >= 64 { unanswered.removeAll() }
            unanswered[pending.request.thing] = now()
        }
        if let face {
            // The person may have pressed Share in the last moment: the push can still land.
            let detail = face == .noAnswer
                ? "No answer in \(Int(wait / 60)) minutes. If the person pressed Share just now, check their GitHub before asking again"
                : "Coral Terminal's window closed"
            pending.face?.send(.shareReply(ShareReply(id: id, outcome: face, detail: detail)))
        }
        if let app { pending.app?.send(.shareReply(ShareReply(id: id, outcome: app))) }
    }

    // MARK: Who asks

    /// "Claude Code in Ghostty", "Codex", "A program in Ghostty", or nil: the nearest agent above the asking process
    /// and the app it runs in, from the kernel. A program can claim either by its name; the sheet shows what goes
    /// public, which the asker can't change, so this only helps the person place the ask.
    /// `pid` is Coral's own `coral-terminal` (the host checked), which lives inside Coral Terminal.app: the walk starts
    /// above it, or every ask would read "A program in Coral Terminal".
    static func asker(of pid: pid_t, sessionRoots: Set<pid_t>) -> String? {
        let chain = PeerPolicy.ancestors(of: pid, limit: 32) ?? []
        var agent: FaceAgent?
        var app: String?
        for process in chain {
            if sessionRoots.contains(process) {
                app = "Coral Terminal"
                break
            }
            let path = Describe.path(process)
            if agent == nil, let name = Describe.name(process) ?? path.map({ ($0 as NSString).lastPathComponent }) {
                let found = Describe.agent(ForegroundProcess(pid: process, name: name, path: path))
                if found != .shell { agent = found }
            }
            if let path, let bundle = appName(path) {
                app = bundle
                break
            }
        }
        let who = agent.map(words)
        switch (who, app) {
        case let (who?, app?): return "\(who) in \(app)"
        case let (who?, nil): return who
        case let (nil, app?): return "A program in \(app)"
        case (nil, nil): return nil
        }
    }

    /// The outermost `.app` in `path`, as the person knows it ("Ghostty", "Visual Studio Code"), only when its name is
    /// plain: letters, digits, spaces and a few marks, at most 40 characters, so no direction marks or controls reach
    /// the sheet.
    static func appName(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        let name = (String(path[..<range.lowerBound]) as NSString).lastPathComponent
        guard !name.isEmpty, name.count <= 40,
              name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || " .-_+".unicodeScalars.contains($0)) })
        else { return nil }
        return name
    }

    static func words(_ agent: FaceAgent) -> String {
        switch agent {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .copilot: "Copilot"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .pi: "pi"
        case .shell: "A program"
        }
    }
}
