import AppKit
import CoralKit
import CoralParts
import Foundation
import Observation
import os
import UserNotifications

/// K9 · notices, sound and a badge from mods (docs/39 section 11, plan P4.7 and P7.5): herdr's `notify`, `playSound`,
/// `setBadge` and `setWindowTitle`, held to Coral's rules. Coral draws every notice itself, in its own style and place,
/// names the mod on it, and never lets one pass for Coral's own asks, its alerts or the notice that an agent needs
/// the person (docs/36 section 11):
///
/// 1. Text is plain: hidden characters and pictographs out, one line each, title 1 to 80 characters, body up to 240,
///    secret-looking runs masked (`SecretScrub`). Refused: an ask's or needs-you's stem anywhere ("need", "wait",
///    "approv", "allow", spaced out too), a title or body that speaks as Coral (`CoralLikeness`), a title that opens
///    with an agent's, a tab's or a project's name, a mod whose name is one of those.
/// 2. In the window of the copy that posted it, at the top trailing corner of the canvas, one at a time, 3 to 10
///    seconds and never more than 30 in all, held under the pointer. One that comes while the pointer is on the one
///    showing, or while a card of Coral's is up in that window, waits its turn. A click counts only 0.5 s after it
///    showed. The same words again add "×2" to the one showing; every one counts toward `perMinute` a mod.
/// 3. A click brings the mod's view forward and sends its `onClick` event, or runs herdr's `action` when that is one
///    of Coral's actions that opens, moves and powers nothing; either way with a notice's activation (`.notice`),
///    which `ModActivationRules` keeps from every power and everything that opens or moves.
/// 4. macOS: only with `"notify": true` on the card and the yes in the copy's project, only while Coral isn't in
///    front, only once macOS has let Coral post (a mod never asks macOS), at most `macPerMinute` a mod, silent, the
///    mod's name leading the title. Notification Center keeps the text, so the card says so; Coral takes back what
///    it posted for a mod that is muted, removed, off, paused or reloaded, and a click on an old one runs nothing.
/// 5. Muted per mod in its menu (notices and sounds apart), kept across launches; `setMuted` is the seam for
///    Settings › Mods (D3).
/// 6. A sound is one of Coral's (`NoticeNames.sounds`), never the one the person picked for "needs you", silent when
///    Coral's sound is off or macOS plays no interface sounds; rate-limited per mod and across mods.
/// 7. A badge is a few letters, digits or "+" on the copy's own chip in its project, never the Dock's count (that is
///    Coral's needs-you count).
/// 8. The window title stays Coral's: `setWindowTitle` is refused, named in `.log`.
@MainActor
@Observable
final class ModNotices {
    static let shared = ModNotices()
    private static let logger = Logger(subsystem: "app.usecoral.Terminal", category: "mod-notices")

    enum Level: String, Sendable, CaseIterable {
        case info, success, warning, error

        /// herdr's levels and a few gallery spellings; anything else is news.
        init(_ given: String?) {
            switch given?.lowercased() {
            case "success", "ok", "done": self = .success
            case "warning", "warn": self = .warning
            case "error", "failure", "failed": self = .error
            default: self = .info
            }
        }
    }

    /// What a click on a notice does, besides bringing the mod's view forward.
    enum Click: Equatable, Sendable {
        /// `onEvent(name, { id })` to the copy that posted it.
        case event(String)
        /// One of Coral's named actions that opens, moves and powers nothing, as `run(name, args)`; `title` is what
        /// the pill says it does.
        case run(String, [String: JSONValue], title: String)
    }

    /// One notice as Coral draws it.
    struct Notice: Identifiable, Equatable {
        let id: UUID
        /// The mod's own id for it (`n1`), handed back on a click.
        let modID: String
        let mod: String
        /// The mod's name as the notice says it.
        let from: String
        let copy: String
        let project: String?
        let window: AnyHashable
        /// Which load of the mod posted it: a click after a new version or a reload runs nothing.
        let generation: Int?
        let title: String
        let body: String
        let level: Level
        let seconds: Double
        let click: Click?
        /// The same notice again while it showed: "×2".
        var repeats = 1
        /// Notices of this mod not shown since the last one, past the rate.
        var heldBack = 0

        /// What VoiceOver hears, and the card's label.
        var spoken: String { "\(from): \(title)" + (body.isEmpty ? "" : ". \(body)") }
        /// The small line under the words: "from PR board", "· 4 more held back".
        var fromLine: String { "from \(from)" + (heldBack > 0 ? " · \(heldBack) more held back" : "") }
        /// What the pill says: what a click does.
        var pill: String? {
            switch click {
            case nil: nil
            case .event: "Show \(from)"
            case .run(_, _, let title): title
            }
        }
    }

    /// A macOS notification as Coral posts it for a mod.
    struct MacNotice: Equatable, Sendable {
        let id: String
        /// "PR board: CI failed on main": the mod's name always leads, as no alert of Coral's does.
        let title: String
        /// "PR board · core-api": whose it is and for which project.
        let subtitle: String
        let body: String
        /// One thread a mod, apart from Coral's own alerts.
        let thread: String
    }

    // MARK: Limits

    static let titleLimit = 80
    static let bodyLimit = 240
    static let badgeLimit = 4
    static let perMinute = 3
    static let macPerMinute = 1
    static let shortest = 3.0, longest = 10.0, usual = 5.0
    /// The most one notice stays, however often it repeats or is held.
    static let mostOnScreen = longest * 3
    /// A click that lands this soon after a notice showed is not counted: it was meant for what was there before.
    static let clickGuard = Duration.milliseconds(500)
    /// Sounds: one a mod every `soundGap`, at most `soundsPerMinute` a mod a minute, one of any mod every
    /// `anySoundGap` and `allSoundsPerMinute` of all mods a minute.
    static let soundGap = Duration.seconds(2)
    static let soundsPerMinute = 6
    static let anySoundGap = Duration.seconds(1)
    static let allSoundsPerMinute = 12

    /// Each of Coral's sounds a mod may play (`NoticeNames.sounds`), as a macOS sound and one to use when the person
    /// picked that one for "needs you". herdr's "done" is here; its "blocked" is the needs-you sound, Coral's own.
    static let sounds: [String: (String, String)] = [
        "done": ("Glass", "Hero"), "success": ("Hero", "Glass"), "error": ("Basso", "Funk"), "warning": ("Funk", "Basso"),
        "info": ("Pop", "Tink"), "pop": ("Pop", "Tink"), "tick": ("Tink", "Pop"),
    ]
    /// Names that mean "an agent needs you": Coral plays that sound itself.
    static let needsSounds: Set<String> = ["blocked", "attention", "needs", "needsyou", "needs-you", "alert"]

    /// The stems of what Coral's asks, its needs-you notices and its sign-ins say, matched at the start of a word and
    /// in the text with its spaces taken out ("A l l o w"): a notice that holds one is refused.
    static let askStems = ["need", "wait", "block", "input", "approv", "login", "log in", "signin", "sign in", "reply", "respond",
                           "password", "passcode", "permission", "allow", "deny", "wants to run", "turn on", "verify", "confirm"]

    // MARK: State

    /// The notice showing in each window, by `PartsManager.window(ofCopy:)`'s id.
    private(set) var shown: [AnyHashable: Notice] = [:]
    /// Each copy's badge in its project.
    private(set) var badges: [BadgeKey: Badge] = [:]
    /// The mods whose notices or sounds the person muted.
    private(set) var muted = Muted()
    /// Mods that posted or played this run, so their menu offers the mute (a muted one always does).
    private(set) var heard: Set<String> = []

    struct Muted: Codable, Equatable {
        var notices: Set<String> = []
        var sounds: Set<String> = []
    }

    struct BadgeKey: Hashable {
        let copy: String
        let project: String?
    }

    struct Badge: Equatable {
        let text: String
        let mod: String
        let generation: Int?
    }

    @ObservationIgnored private var rate = SlidingLimit(perMinute: perMinute)
    @ObservationIgnored private var macRate = SlidingLimit(perMinute: macPerMinute)
    @ObservationIgnored private var soundRate = SlidingLimit(perMinute: soundsPerMinute, gap: soundGap)
    @ObservationIgnored private var allSounds = SlidingLimit(perMinute: allSoundsPerMinute, gap: anySoundGap)
    @ObservationIgnored private var held: [String: Int] = [:]
    @ObservationIgnored private var ends: [AnyHashable: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var firstShown: [AnyHashable: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var appeared: [AnyHashable: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var hovered: Set<AnyHashable> = []
    @ObservationIgnored private var covered: Set<AnyHashable> = []
    /// What waits in each window: the pointer is on the one showing, or a card of Coral's is up. The newest wins.
    @ObservationIgnored private var waiting: [AnyHashable: Notice] = [:]
    /// What a click in Notification Center runs, by the notification's id; the newest 32.
    @ObservationIgnored private var macClicks: [(id: String, notice: Notice)] = []

    // MARK: Seams (tests stand each one in)

    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }
    @ObservationIgnored var isAppActive: () -> Bool = { NSApp.isActive }
    /// Posts to Notification Center. The default never asks macOS for permission: only Coral's own alerts do.
    @ObservationIgnored var macPoster: (MacNotice) -> Void = { ModNotices.postToMacOS($0) }
    /// Takes back what Coral posted to Notification Center.
    @ObservationIgnored var macRemover: ([String]) -> Void = { ids in
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }
    @ObservationIgnored var playSound: (String) -> Void = { NSSound(named: NSSound.Name($0))?.play() }
    /// A quiet Debug run (`QuietRun`, a dev build started for captures): nothing to Notification Center and no sound;
    /// the notice in the window still shows.
    @ObservationIgnored var quietRun: () -> Bool = { QuietRun.isOn }
    /// The sound the person picked for "needs you" ("None" when Coral's sounds are off).
    @ObservationIgnored var needsYouSound: () -> String = { TerminalSettings.shared.notifySound }
    /// Whether macOS plays interface sounds (System Settings › Sound › Play user interface sound effects).
    @ObservationIgnored var systemPlaysSounds: () -> Bool = {
        (UserDefaults(suiteName: "com.apple.systemsound")?.object(forKey: "com.apple.sound.uiaudio.enabled") as? Int) != 0
    }
    @ObservationIgnored var hasYes: (_ mod: String, _ project: String?) -> Bool = { PartsManager.shared.hasYes($0, project: $1) }
    @ObservationIgnored var isOff: (_ copy: String) -> Bool = { PartsManager.shared.gate(of: $0) == .off }
    @ObservationIgnored var isPaused: (_ mod: String) -> Bool = { PartBroker.shared.paused.contains($0) }
    @ObservationIgnored var generation: (_ mod: String) -> Int? = { PartsManager.shared.loadGeneration(of: $0) }
    @ObservationIgnored var projectOfCopy: (_ copy: String) -> String? = { PartsManager.shared.project(ofCopy: $0) }
    @ObservationIgnored var projectName: (_ project: String?) -> String? = { id in
        guard let id else { return nil }
        return WorkspaceWindowController.all.lazy.compactMap { $0.model.projects.first { $0.id == id }?.name }.first
    }
    /// The names a notice may not open with or a mod may not have: every agent's, agent tab's and project's.
    @ObservationIgnored var workspaceNames: () -> [String] = {
        WorkspaceWindowController.all.flatMap { controller in
            controller.model.tabs.filter(\.isAgent).flatMap { [$0.agentName, $0.title] } + controller.model.projects.map(\.name)
        }
    }
    /// Whether a card of Coral's (an ask, a consent card, a confirm) is up in the window.
    @ObservationIgnored var cardUp: (AnyHashable) -> Bool = { id in
        guard let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == id }) else { return false }
        return ModKeyCommands.gate(of: controller, typing: false).cardUp
    }
    @ObservationIgnored var log: (_ mod: String, _ line: String) -> Void = { _, _ in }
    @ObservationIgnored var loadMuted: () -> Muted = { Muted() }
    @ObservationIgnored var saveMuted: (Muted) -> Void = { _ in }
    /// Where a click goes: the copy's event, or Coral's action, each under a notice's activation.
    @ObservationIgnored var sendEvent: (_ event: String, _ id: String, _ copy: String, _ project: String?) -> Bool = {
        PartsManager.shared.sendNoticeEvent($0, id: $1, to: $2, project: $3)
    }
    @ObservationIgnored var runAction: (_ name: String, _ args: [String: JSONValue], _ copy: String, _ project: String?,
                                        _ window: AnyHashable?) -> ModEffectOutcome = {
        PartsManager.shared.runNoticeAction($0, args: $1, copy: $2, project: $3, window: $4)
    }
    /// Brings the mod's view forward in its window, Coral's own doing (⌘K's "Show …"), never the mod's.
    @ObservationIgnored var showView: (_ mod: String, _ window: AnyHashable) -> Void = { mod, id in
        guard let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == id }) else { return }
        controller.ui.showYours(mod, tab: controller.model.selectedTab)
    }
    /// Brings the window forward after a click in Notification Center.
    @ObservationIgnored var bringForward: (AnyHashable) -> Void = { id in
        guard let controller = WorkspaceWindowController.all.first(where: { AnyHashable(ObjectIdentifier($0.ui)) == id }) else { return }
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    init() {}

    static func register(_ manager: PartsManager) {
        let notices = shared
        let folder = manager.folder
        let settings = TerminalSettings.shared
        notices.log = { mod, line in PartFiles.log(line + "\n", for: mod, in: folder) }
        notices.loadMuted = { (try? settings.database?.setting(mutedKey, as: Muted.self)) ?? Muted() }
        notices.saveMuted = { try? settings.database?.setSetting($0 == Muted() ? nil : $0, for: mutedKey) }
        notices.muted = notices.loadMuted()
        manager.handle("notify") { effect, context in notices.notify(effect, context) }
        manager.handle("sound") { effect, context in notices.sound(effect, context) }
        manager.handle("badge") { effect, context in notices.badge(effect, context) }
        manager.handle("title") { _, _ in .refused("the window's title stays Coral's") }
        manager.whenUnloaded { mod in notices.forget(mod) }
        // A yes, Don't allow, a pause, a new version, a copy shown or hidden, a project switched: what no longer holds goes.
        manager.whenSynced { notices.recheck() }
        manager.whenYesTakenBack { _ in notices.recheck() }
    }

    static let mutedKey = "mods.notices.muted"

    // MARK: notify

    func notify(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let args = effect.args
        if let refusal = mayAct(context) { return .refused(refusal) }
        guard let window = context.window else { return .refused("the view is in no window now, so no notice would show") }
        let title = Self.clean(args["title"]?.string ?? "", limit: Self.titleLimit)
        guard !title.isEmpty else { return .refused("notify takes a title") }
        let body = Self.clean(args["body"]?.string ?? "", limit: Self.bodyLimit)
        if let stem = Self.askStem(in: title + " · " + body) {
            return .refused("a notice never says “\(stem)…”: Coral's own asks and needs-you notices say that")
        }
        if CoralLikeness.speaksAsCoral(title) || CoralLikeness.speaksAsCoral(body) {
            return .refused("a notice never speaks as Coral: it reads as Coral's own")
        }
        let names = workspaceNames().map(CoralLikeness.folded).filter { $0.count >= 2 }
        let folded = CoralLikeness.folded(title)
        if names.contains(where: { folded == $0 || folded.hasPrefix($0 + " ") }) {
            return .refused("a notice's title never opens with an agent's, a tab's or a project's name: it reads as Coral's alert")
        }
        let from = Self.modName(context.manifest.name)
        if names.contains(CoralLikeness.folded(from)) { return .refused("the mod's name is an agent's or a project's: its notices would read as Coral's") }
        var click: Click?
        if let event = args["onClick"]?.string {
            guard PartsManager.isEventName(event) else { return .refused("onClick names one of the mod's events, 1 to 64 characters") }
            click = .event(event)
        } else if case .object(let action)? = args["action"] {
            guard let name = action["name"]?.string, !name.isEmpty, name.utf8.count <= 64, case .object(let given)? = action["args"] ?? .object([:]) else {
                return .refused("action is { name, args } with one of Coral's actions")
            }
            switch Self.clickAction(name) {
            case .failure(let why): return .refused(why)
            case .success(let words): click = .run(name, given, title: words)
            }
        }
        let seconds: Double = if case .number(let ms)? = args["timeout"] { min(max(ms / 1000, Self.shortest), Self.longest) } else { Self.usual }
        if !heard.contains(context.mod) { heard.insert(context.mod) }
        let notice = Notice(id: UUID(), modID: args["id"]?.string ?? "", mod: context.mod, from: from, copy: context.copy,
                            project: context.project, window: window, generation: generation(context.mod), title: title, body: body,
                            level: Level(args["level"]?.string), seconds: seconds, click: click)
        if muted.notices.contains(context.mod) {
            log(context.mod, "notify was not shown: muted by the person")
            return .done
        }
        post(notice, manifest: context.manifest)
        return .done
    }

    /// Why a mod may not notify, play or badge now; nil when it may.
    private func mayAct(_ context: ModEffectContext) -> String? {
        if isPaused(context.mod) { return "the mod is paused" }
        if isOff(context.copy) { return "the mod is off in this project" }
        if context.window == nil { return "the view is in no window now" }
        return nil
    }

    /// What a notice's `action` may be, and the words its pill says: one of Coral's actions by name that opens,
    /// moves and powers nothing (`look.appearance`, a group folded), never a link, the clipboard or a power.
    enum ClickAction: Equatable {
        case success(String)
        case failure(String)
    }

    static func clickAction(_ name: String) -> ClickAction {
        let shown = PartFinding.plain(name, limit: 64)
        if PartsManager.powerActions.contains(name) || name == "url.open" || name == "clipboard.write" {
            return .failure("a notice's click runs no power: \(shown)")
        }
        guard let known = CoralAction.Name(rawValue: name), known.byName else { return .failure("\(shown) is not one of Coral's actions") }
        if known.opensOrMoves { return .failure("a notice's click never opens or moves anything: \(shown); use onClick and the view's own press") }
        return .success(CommandList.entry(for: known)?.title ?? shown)
    }

    /// Shows `notice` in its window under the rate, and hands it to macOS when Coral is away and the mod may.
    private func post(_ notice: Notice, manifest: PartManifest) {
        let at = now()
        let repeating = shown[notice.window].map { $0.mod == notice.mod && $0.title == notice.title && $0.body == notice.body } ?? false
        guard rate.take(notice.mod, at: at) else {
            held[notice.mod, default: 0] += 1
            log(notice.mod, "notify held back: more than \(Self.perMinute) a minute")
            return
        }
        // The same words again while they show: the one showing counts it and stays longer, up to its most.
        if repeating, var showing = shown[notice.window] {
            showing.repeats += 1
            shown[notice.window] = showing
            expire(showing, after: showing.seconds)
            log(notice.mod, "notify shown again (×\(showing.repeats))")
            return
        }
        var fresh = notice
        fresh.heldBack = held.removeValue(forKey: notice.mod) ?? 0
        place(fresh)
        log(notice.mod, "notify shown: \(fresh.title.count) + \(fresh.body.count) characters")
        if manifest.powers.notify { postToMac(fresh) }
    }

    /// Shows it, unless the pointer is on the one showing or a card of Coral's is up: then it waits its turn.
    private func place(_ notice: Notice) {
        let window = notice.window
        if hovered.contains(window) || covered.contains(window) || cardUp(window) {
            waiting[window] = notice
            return
        }
        hovered.remove(window)
        shown[window] = notice
        let at = now()
        appeared[window] = at
        firstShown[window] = at
        expire(notice, after: notice.seconds)
    }

    private func postToMac(_ notice: Notice) {
        guard !isAppActive(), !quietRun() else { return }
        guard hasYes(notice.mod, notice.project) else {
            log(notice.mod, "notify not sent to macOS: no yes in this project")
            return
        }
        guard macRate.take(notice.mod, at: now()) else {
            log(notice.mod, "notify not sent to macOS: more than \(Self.macPerMinute) a minute")
            return
        }
        let id = UUID().uuidString
        macClicks.append((id, notice))
        if macClicks.count > 32 { macClicks.removeFirst(macClicks.count - 32) }
        macPoster(Self.macNotice(notice, id: id, project: projectName(notice.project)))
    }

    /// What Notification Center gets: the mod's name leading its words, and whose they are in the subtitle.
    static func macNotice(_ notice: Notice, id: String, project: String?) -> MacNotice {
        let subtitle = [notice.from, project.map { PartFinding.plain($0, limit: 60) }].compactMap { $0 }.joined(separator: " · ")
        return MacNotice(id: id, title: "\(notice.from): \(notice.title)", subtitle: subtitle, body: notice.body, thread: "mod." + notice.mod)
    }

    // MARK: Showing

    /// Puts the notice away after `seconds` (never past `mostOnScreen` from when it showed), unless the pointer is
    /// over it, it was shown again or replaced.
    private func expire(_ notice: Notice, after seconds: Double) {
        let window = notice.window
        let start = now()
        let last = (firstShown[window] ?? start) + .milliseconds(Int(Self.mostOnScreen * 1000))
        let end = min(start + .milliseconds(Int(seconds * 1000)), last)
        ends[window] = end
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: end - start)
            guard let self, self.shown[window]?.id == notice.id, self.ends[window] == end else { return }
            // Held by the pointer: it goes when the pointer leaves, unless it has been up the longest a notice may.
            if self.hovered.contains(window), self.now() < last { return }
            self.dismiss(window)
        }
    }

    /// The pointer came over the notice, or left it: it stays while held, and has 2 seconds once let go.
    func hold(_ window: AnyHashable, _ isHeld: Bool) {
        guard let notice = shown[window] else { return }
        if isHeld {
            hovered.insert(window)
        } else if hovered.remove(window) != nil {
            expire(notice, after: 2)
            flush(window)
        }
    }

    /// A card of Coral's came up in the window (the notice steps back and waits) or went (what waits shows).
    func cover(_ window: AnyHashable, _ isCovered: Bool) {
        if isCovered {
            guard covered.insert(window).inserted else { return }
            if let notice = shown[window] {
                dismiss(window)
                waiting[window] = waiting[window] ?? notice
            }
        } else if covered.remove(window) != nil {
            flush(window)
        }
    }

    /// Shows what waited, once nothing holds the window.
    private func flush(_ window: AnyHashable) {
        guard !hovered.contains(window), !covered.contains(window), let next = waiting.removeValue(forKey: window) else { return }
        place(next)
    }

    func dismiss(_ window: AnyHashable) {
        shown[window] = nil
        ends[window] = nil
        firstShown[window] = nil
        hovered.remove(window)
        flush(window)
    }

    /// A press on the notice's pill, or its VoiceOver action: the mod's view forward and what it named, then put
    /// away. Not within `clickGuard` of it showing.
    func clicked(_ window: AnyHashable) {
        guard let notice = shown[window] else { return }
        if let at = appeared[window], now() - at < Self.clickGuard {
            log(notice.mod, "a notice's click came under 0.5 s after it showed and was not counted")
            return
        }
        dismiss(window)
        run(notice)
    }

    /// A click on a mod's notification in Notification Center (`AgentAlerts` hands it on).
    func clickedMac(_ id: String) {
        guard let notice = macClicks.first(where: { $0.id == id })?.notice else { return }
        guard stillHolds(notice) else {
            log(notice.mod, "a click on an old macOS notification ran nothing: the mod changed, is muted, paused or off")
            return
        }
        bringForward(notice.window)
        run(notice)
    }

    /// Whether a notice may still act: the same load of the mod, not muted, not paused, not off, the copy in its project.
    private func stillHolds(_ notice: Notice) -> Bool {
        generation(notice.mod) == notice.generation && !muted.notices.contains(notice.mod) && !isPaused(notice.mod)
            && !isOff(notice.copy) && projectOfCopy(notice.copy) == notice.project
    }

    private func run(_ notice: Notice) {
        guard let click = notice.click, stillHolds(notice) else { return }
        switch click {
        case .event(let event):
            showView(notice.mod, notice.window)
            if !sendEvent(event, notice.modID, notice.copy, notice.project) {
                log(notice.mod, "a notice's click went nowhere: the copy that posted it isn't on screen in that project")
            }
        case .run(let name, let args, _):
            if case .refused(let why) = runAction(name, args, notice.copy, notice.project, notice.window) {
                log(notice.mod, "a notice's click didn't run \(PartFinding.plain(name, limit: 64)): \(why)")
            }
        }
    }

    /// After anything that may change what a mod may do: notices, badges and macOS notifications that no longer hold go.
    func recheck() {
        for (window, notice) in shown where !stillHolds(notice) { dismiss(window) }
        for (window, notice) in waiting where !stillHolds(notice) { waiting[window] = nil }
        let stale = badges.filter { key, badge in
            generation(badge.mod) != badge.generation || isPaused(badge.mod) || isOff(key.copy) || projectOfCopy(key.copy) != key.project
        }
        if !stale.isEmpty { badges = badges.filter { stale[$0.key] == nil } }
        takeBackMac { !stillHolds($0) }
    }

    /// Takes back from Notification Center what Coral posted for notices that match.
    private func takeBackMac(_ matching: (Notice) -> Bool) {
        let gone = macClicks.filter { matching($0.notice) }.map(\.id)
        guard !gone.isEmpty else { return }
        macClicks.removeAll { gone.contains($0.id) }
        macRemover(gone)
    }

    // MARK: Mute (the mod's menu; Settings › Mods, D3, calls the same)

    func isMuted(_ mod: String, sounds: Bool = false) -> Bool { sounds ? muted.sounds.contains(mod) : muted.notices.contains(mod) }

    func setMuted(_ mod: String, sounds: Bool = false, _ on: Bool) {
        var next = muted
        if sounds {
            if on { next.sounds.insert(mod) } else { next.sounds.remove(mod) }
        } else {
            if on { next.notices.insert(mod) } else { next.notices.remove(mod) }
        }
        guard next != muted else { return }
        muted = next
        saveMuted(next)
        if !sounds, on {
            for (window, notice) in shown where notice.mod == mod { dismiss(window) }
            for (window, notice) in waiting where notice.mod == mod { waiting[window] = nil }
            takeBackMac { $0.mod == mod }
        }
    }

    /// Whether the mod's menu offers the mute: it posted or played this run, or is muted.
    func offersMute(_ mod: String) -> Bool { heard.contains(mod) || muted.notices.contains(mod) || muted.sounds.contains(mod) }

    // MARK: Sound

    func sound(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        let given = (effect.args["name"]?.string ?? "").lowercased()
        if Self.needsSounds.contains(given) { return .refused("Coral plays its own sound when an agent needs you") }
        guard let pair = Self.sounds[given] else {
            return .refused("playSound takes one of Coral's sounds: \(NoticeNames.sounds.joined(separator: ", "))")
        }
        if let refusal = mayAct(context) { return .refused(refusal) }
        if !heard.contains(context.mod) { heard.insert(context.mod) }
        if muted.sounds.contains(context.mod) { return quiet(context.mod, "muted by the person") }
        let picked = needsYouSound()
        if picked == "None" { return quiet(context.mod, "Coral's sounds are off in Settings") }
        if !systemPlaysSounds() { return quiet(context.mod, "macOS plays no interface sounds") }
        if quietRun() { return quiet(context.mod, "a quiet Debug run") }
        let at = now()
        switch soundRate.check(context.mod, at: at) {
        case .tooSoon: return .refused("one sound every \(Self.soundGap.components.seconds) s")
        case .full: return .refused("more than \(Self.soundsPerMinute) sounds a minute")
        case .room: break
        }
        switch allSounds.check("", at: at) {
        case .tooSoon: return .refused("another mod's sound just played")
        case .full: return .refused("more than \(Self.allSoundsPerMinute) sounds a minute from every mod")
        case .room: break
        }
        _ = soundRate.take(context.mod, at: at)
        _ = allSounds.take("", at: at)
        playSound(pair.0 == picked ? pair.1 : pair.0)
        log(context.mod, "playSound played \(given)")
        return .done
    }

    private func quiet(_ mod: String, _ why: String) -> ModEffectOutcome {
        log(mod, "playSound was not played: \(why)")
        return .done
    }

    // MARK: Badge

    func badge(_ effect: ModEffect, _ context: ModEffectContext) -> ModEffectOutcome {
        if let refusal = mayAct(context) { return .refused(refusal) }
        let key = BadgeKey(copy: context.copy, project: context.project)
        let text = Self.clean(effect.args["text"]?.string ?? "", limit: 64)
        if text.isEmpty {
            if badges[key] != nil { badges[key] = nil }
            return .done
        }
        guard text.count <= Self.badgeLimit, text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" }) else {
            return .refused("a badge is 1 to \(Self.badgeLimit) letters, digits or “+”, as “12” or “99+”")
        }
        if Self.askStem(in: text) != nil || CoralLikeness.namesCoral(text) { return .refused("a badge reads as one of Coral's own") }
        let badge = Badge(text: text, mod: context.mod, generation: generation(context.mod))
        if badges[key] != badge { badges[key] = badge }
        return .done
    }

    /// The badge a copy shows in a project.
    func badge(copy: String, project: String?) -> String? { badges[BadgeKey(copy: copy, project: project)]?.text }

    /// The mod's folder went: what it showed goes with it.
    func forget(_ mod: String) {
        let mine = badges.filter { $0.value.mod == mod }
        if !mine.isEmpty { badges = badges.filter { $0.value.mod != mod } }
        for (window, notice) in shown where notice.mod == mod { dismiss(window) }
        for (window, notice) in waiting where notice.mod == mod { waiting[window] = nil }
        takeBackMac { $0.mod == mod }
        rate.forget(mod)
        macRate.forget(mod)
        soundRate.forget(mod)
        held[mod] = nil
        if heard.contains(mod) { heard.remove(mod) }
    }

    // MARK: Text

    /// One plain line: controls and line breaks as spaces, hidden characters (bidi marks, zero widths) and pictographs
    /// (emoji, colored circles, warning signs) dropped, one space between words, cut to `limit` with "…", and
    /// secret-looking runs masked.
    static func clean(_ text: String, limit: Int) -> String {
        let plain = PartFinding.plain(text, limit: limit * 4)
        let kept = plain.unicodeScalars.filter { !isPictograph($0) }
        let flat = String(String.UnicodeScalarView(kept)).split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        let masked = SecretScrub.scrub(flat)
        guard masked.count > limit else { return masked }
        return String(masked.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// An emoji or a symbol drawn as a picture: what could dress a notice as an alert (🔴, ⚠️, 🔐).
    static func isPictograph(_ scalar: Unicode.Scalar) -> Bool {
        let p = scalar.properties
        if p.isEmojiPresentation || scalar.value == 0xFE0F || scalar.value == 0x20E3 { return true }
        if p.isEmoji, scalar.value >= 0x2000 { return true }
        return (0x2600...0x27BF).contains(scalar.value) || (0x1F000...0x1FAFF).contains(scalar.value)
    }

    /// The ask stem `text` holds, as a person reads it: at the start of a word, or anywhere once the spaces are out.
    static func askStem(in text: String) -> String? {
        let words = " " + CoralLikeness.folded(text)
        let squashed = CoralLikeness.squashed(text)
        return askStems.first { stem in
            words.contains(" " + stem) || squashed.contains(stem.replacingOccurrences(of: " ", with: ""))
        }
    }

    /// The mod's name as a notice says it: "a mod" when its own reads as Coral or as an ask.
    static func modName(_ name: String) -> String {
        let plain = clean(name, limit: 40)
        return plain.isEmpty || CoralLikeness.namesCoral(plain) || askStem(in: plain) != nil ? "a mod" : plain
    }

    // MARK: macOS

    /// Posts only when macOS already lets Coral post; a mod never brings up macOS's own question.
    nonisolated static func postToMacOS(_ notice: MacNotice) {
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else {
                logger.info("a mod's notification was not sent: macOS doesn't let Coral post")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.subtitle = notice.subtitle
            content.body = notice.body
            content.threadIdentifier = notice.thread
            content.userInfo = [modNoticeKey: notice.id]
            do {
                try await center.add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
            } catch {
                logger.error("a mod's notification failed: \(error.localizedDescription)")
            }
        }
    }

    /// The key a mod's notification carries in `userInfo`, so a click on it never reads as Coral's own (`tab`).
    nonisolated static let modNoticeKey = "modNotice"
}

/// One sliding minute per key, with an optional least gap between two: the rate limit notices, macOS posts and sounds
/// share.
struct SlidingLimit {
    let perMinute: Int
    var gap: Duration = .zero
    private var times: [String: [ContinuousClock.Instant]] = [:]

    init(perMinute: Int, gap: Duration = .zero) {
        self.perMinute = perMinute
        self.gap = gap
    }

    enum Check: Equatable { case room, tooSoon, full }

    mutating func check(_ key: String, at: ContinuousClock.Instant) -> Check {
        let kept = (times[key] ?? []).filter { at - $0 < .seconds(60) }
        times[key] = kept.isEmpty ? nil : kept
        if let last = kept.last, at - last < gap { return .tooSoon }
        return kept.count < perMinute ? .room : .full
    }

    /// Takes one when there is room; false, taking nothing, when not.
    mutating func take(_ key: String, at: ContinuousClock.Instant) -> Bool {
        guard check(key, at: at) == .room else { return false }
        times[key, default: []].append(at)
        return true
    }

    mutating func forget(_ key: String) { times[key] = nil }
}

/// Whether words read as Coral's own (K9 notices, K5 commands): one check, folded as a person reads it.
enum CoralLikeness {
    /// Text as a person reads it, for comparing: lookalike letters folded, lowercased, only letters, digits and single
    /// spaces ("Reset  layout…" → "reset layout").
    static func folded(_ text: String) -> String {
        let read = PartCheck.readAs(text)
        let kept = read.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Folded, "0" as "o", with no spaces: "C 0 r a l" is "coral".
    static func squashed(_ text: String) -> String {
        folded(text).replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: " ", with: "")
    }

    /// Whether a name or a badge names Coral anywhere.
    static func namesCoral(_ text: String) -> Bool { squashed(text).contains("coral") }

    /// Words that, after "Coral", make a line read as Coral's own message.
    static let coralsWords = ["update", "restart", "required", "warning", "error", "alert", "security", "notice", "says", "system",
                              "terminal", "island", "hq", "needs", "is", "will", "has"]

    /// Whether words speak as Coral: they start with "Coral" (then a space, punctuation or the end), or hold "Coral"
    /// followed by one of `coralsWords` ("your Coral update is required").
    static func speaksAsCoral(_ text: String) -> Bool {
        let words = folded(text).replacingOccurrences(of: "0", with: "o").split(separator: " ").map(String.init)
        if squashed(text).hasPrefix("fromcoral") { return true }
        if let first = words.first, first == "coral" { return true }
        // Letters spaced out read the same: "C o r a l update".
        let joined = squashed(text)
        if joined.hasPrefix("coral"), words.first.map({ $0.count == 1 }) == true { return true }
        for (index, word) in words.enumerated() where word == "coral" || word.hasSuffix("coral") {
            if index + 1 < words.count, coralsWords.contains(words[index + 1]) { return true }
        }
        return false
    }
}
