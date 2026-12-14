import CoralParts
import Foundation

/// When the consent card shows (P2.5, docs/36 §12.2, §12.4; the user's decisions of 2026-11-14), and what a
/// mod with powers is in each project until the person answers it.
///
/// - The first time a mod with powers shows in a project where it has no yes, the card asks (`asking`).
/// - The same mod with the same powers in another project gets its yes there with no card (`PartBroker.extend`).
/// - A new power (an update or an edit) asks again, the new ones marked (`ModConsentAsk.fresh`).
/// - A project the person took the yes back from asks again.
/// - Don't allow: the mod stays off in that project (`Gate.off`), across launches too (`ModPowerStore.isDenied`),
///   and nothing asks again on its own; the pane's Ask again does (`askAgain`).
///
/// Nothing a mod sends reaches this: a copy being shown in a project is the only thing that starts a check, and the
/// card is built from the manifest Coral read (`mod.json`) and the programs Coral pinned. The yes is stored only
/// for the manifest the card showed: if the mod changed while the card was up, Allow asks about it as it is now.
///
/// Allow is never answered by typing: the card arms only once it is drawn in the key window and has been there
/// `armDelay`; any other key restarts that wait; a held Return never answers; Space never answers; a click counts
/// only when its press came after the card armed.
@MainActor
@Observable
final class ModConsent {
    static let shared = ModConsent(broker: .shared)

    /// What a mod with powers is in one project.
    enum Gate: Equatable {
        /// It has its yes here (or asks for nothing): it draws and its powers go to the broker.
        case open
        /// Its programs are being looked up, or the card is up or waiting its turn: it draws behind the card, and its
        /// powers are refused by the broker until the yes.
        case asking
        /// The person said Don't allow here. A plain line takes its place; nothing asks again on its own.
        case off
        /// A program it names isn't on this Mac (outside a project), so there is nothing to ask about yet.
        case cantRun(String)
    }

    /// How an answer came: Allow by a key and by a click are each held to their own rule.
    enum Source { case key, click }

    @ObservationIgnored let broker: PartBroker
    /// The manifest of the version that runs now, by the mod's id: what Allow checks the card against.
    @ObservationIgnored var currentManifest: @MainActor (_ mod: String) -> PartManifest? = { _ in nil }
    /// Whether the version of a mod that runs was read from Coral's own bundle.
    @ObservationIgnored var isBundled: @MainActor (_ mod: String) -> Bool = { PartsManager.shared.isBundled($0) }
    /// The window the card goes up in: the one in front when its turn comes (`ModConsentAsk.window`).
    @ObservationIgnored var frontWindow: @MainActor () -> ObjectIdentifier? = { nil }
    /// SW2: the projects a yes asked when a mod is added can cover, the open one first (the front window's, as Bring
    /// in from herdr lists them: never Home, the disk, a system folder or a project a mod's view added).
    @ObservationIgnored var places: @MainActor () -> [HerdrRunCard.Place] = { [] }
    /// Whether a window is the key window: the card arms only there.
    @ObservationIgnored var isKeyWindow: @MainActor (ObjectIdentifier) -> Bool = { _ in true }
    /// Brings the card's window in front of Coral's other windows (Settings), so a card raised from there is seen.
    @ObservationIgnored var bringForward: @MainActor (ObjectIdentifier) -> Void = { _ in }
    /// Told when the card comes up or goes, for VoiceOver.
    @ObservationIgnored var announce: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var now: () -> Date = { Date() }
    /// How long the card must have been drawn in the key window, with no key typed, before Allow takes a press.
    @ObservationIgnored var armDelay: TimeInterval = 0.8
    /// Cards that may wait at once for one mod, and in all: a mod whose files keep changing can't pile them up.
    @ObservationIgnored var waitingPerMod = 3
    @ObservationIgnored var waitingLimit = 16

    /// The card that is up, if any. Only the trust layer draws it (`ModConsentCard`, in `UI/Trust`).
    private(set) var asking: ModConsentAsk?
    private(set) var gates: [Key: Gate] = [:]
    /// Cards waiting their turn, oldest first. One per mod and project.
    @ObservationIgnored private(set) var waiting: [ModConsentAsk] = []
    @ObservationIgnored private var checking: Set<Key> = []
    /// Asks Coral raised for its own mod (`shown(…, carryOver: false)`): a yes from elsewhere never settles them.
    @ObservationIgnored private var noCarry: Set<Key> = []
    /// When the last press of the mouse in the card's window went down.
    @ObservationIgnored private var lastMouseDown = Date.distantPast

    struct Key: Hashable {
        let mod: String
        /// The project's real folder.
        let project: String
    }

    init(broker: PartBroker) {
        self.broker = broker
    }

    /// What `mod` is in the project whose real folder is `project`. A mod nothing was asked about yet draws (`open`)
    /// until it is shown there and checked.
    func gate(mod: String, realProject project: String) -> Gate {
        gates[Key(mod: mod, project: project)] ?? .open
    }

    func gate(mod: String, project folder: String) -> Gate {
        guard let real = RealPath.of(folder) else { return .open }
        return gate(mod: mod, realProject: real)
    }

    /// The card as `window` shows it: nil when there is none, or it is another window's (or no window's yet).
    func asking(in window: ObjectIdentifier) -> ModConsentAsk? {
        guard let asking, asking.window == window else { return nil }
        return asking
    }

    // MARK: When it asks

    /// A copy of `manifest`'s mod shows in the project at `folder`. Asks for nothing when it has no powers, when its
    /// yes here holds, when the person said Don't allow here (or a program wasn't found), or when it is already being
    /// asked about. Otherwise: its yes from elsewhere carries over, or the card asks.
    /// `carryOver` false (I3, an ask Coral raises itself for its own mod): no yes from another project is extended
    /// here; only this card, answered here, gives one.
    func shown(_ manifest: PartManifest, project folder: String, carryOver: Bool = true) {
        guard manifest.asksConsent, PartFiles.isID(manifest.id), let real = RealPath.of(folder) else { return }
        let key = Key(mod: manifest.id, project: real)
        if !carryOver { noCarry.insert(key) }
        // Don't allow, kept from before (another launch): off, and only Ask again looks again. First, so no yes kept
        // from an earlier version opens what the person turned off.
        if broker.store.isDenied(mod: key.mod, project: real) {
            gates[key] = .off
            return
        }
        if broker.validGrant(manifest, project: real) != nil {
            gates[key] = .open
            return
        }
        switch gates[key] {
        // A program not found: only Try again or a new version looks again, so a copy shown over and over never
        // looks up PATH over and over.
        case .off, .cantRun: return
        case .asking: if waiting.contains(where: { $0.key == key }) || asking?.key == key || checking.contains(key) { return }
        default: break
        }
        guard checking.insert(key).inserted else { return }
        gates[key] = .asking
        Task { await check(manifest, key: key) }
    }

    private func check(_ manifest: PartManifest, key: Key) async {
        let pinned = await broker.pinPrograms(for: manifest)
        checking.remove(key)
        // The mod changed (a new version loaded) while its programs were looked up: the copy that asked is checked
        // again as the mod is now, so the new version's card is never lost. Gone: nothing to ask.
        guard let current = currentManifest(manifest.id) else {
            if gates[key] == .asking { gates[key] = nil }
            return
        }
        guard current == manifest else {
            gates[key] = nil
            shown(current, project: key.project)
            return
        }
        let programs: [String: String]
        switch pinned {
        case .failure(let refusal):
            gates[key] = .cantRun(refusal.reason)
            return
        case .success(let found): programs = found
        }
        if settledWithoutCard(manifest, key: key, programs: programs) { return }
        let all = ModGrant.powerKeys(of: manifest, programs: programs)
        let new = broker.newPowers(manifest, programs: programs)
        // Some said yes to before, some new: those are marked (Figma S3). None new (a project the yes was taken back
        // from) or all new: the card lists them all, as the first time.
        let fresh = new.isEmpty || new == all ? [] : new
        var ask = ModConsentAsk(manifest: manifest, project: key.project, programs: programs, fresh: fresh)
        ask.bundled = isBundled(manifest.id)
        enqueue(ask)
    }

    /// True when no card is needed: the yes holds or carries over from elsewhere (`.open`), or the person said Don't
    /// allow here (`.off`). Asked again right before each waiting card comes up, since an Allow for the same mod
    /// elsewhere may have answered it.
    private func settledWithoutCard(_ manifest: PartManifest, key: Key, programs: [String: String]) -> Bool {
        if broker.store.isDenied(mod: key.mod, project: key.project) {
            gates[key] = .off
            return true
        }
        if broker.validGrant(manifest, project: key.project) != nil {
            gates[key] = .open
            return true
        }
        if !noCarry.contains(key), case .success = broker.extend(manifest, to: key.project, programs: programs) {
            gates[key] = .open
            return true
        }
        return false
    }

    private func enqueue(_ ask: ModConsentAsk) {
        waiting.removeAll { $0.key == ask.key }
        if asking?.key == ask.key { return }
        // Past the limits it waits for nothing: the gate goes back to unasked, and the next show asks again.
        guard waiting.filter({ $0.mod == ask.mod }).count < waitingPerMod, waiting.count < waitingLimit else {
            gates[ask.key] = nil
            return
        }
        waiting.append(ask)
        showNext()
    }

    private func showNext() {
        while asking == nil, !waiting.isEmpty {
            var next = waiting.removeFirst()
            // The mod may have changed or gone while it waited, or its yes come from elsewhere.
            guard currentManifest(next.mod) == next.manifest else {
                gates[next.key] = nil
                continue
            }
            if next.words != nil {
                if settledWhenAdded(next.manifest) { continue }
            } else if settledWithoutCard(next.manifest, key: next.key, programs: next.programs) { continue }
            next.window = frontWindow()
            fillPlaces(&next)
            next.armedAt = nil
            asking = next
            if let window = next.window { bringForward(window) }
            announce(ModConsentText.spoken(next))
        }
    }

    // MARK: Asked when added (SW2)

    /// Not a real path, so no project is ever called it: the key of a card asked when a mod is added.
    nonisolated static let whenAdded = "*when-added"

    /// Kept once the person answered the card for these exact powers, whichever way, under a name no mod can have
    /// (`whenAdded`), so taking the yes back everywhere doesn't bring the card back by itself; it goes with the mod.
    nonisolated static func answeredMark(_ manifest: PartManifest) -> String {
        manifest.id + "\u{0}" + ModGrant.hash(of: manifest, programs: [:])
    }

    /// Answers known settled in this run, by mark: no store read on every sync.
    @ObservationIgnored private var settledMarks: Set<String> = []

    private func markAnswered(_ manifest: PartManifest) {
        let mark = Self.answeredMark(manifest)
        broker.store.setRevoked(true, mod: Self.whenAdded, project: mark)
        settledMarks.insert(mark)
    }

    /// Whether a mod is asked about when it is added rather than where it shows (the user, 2026-12-03, Figma SW2 A): it
    /// only changes Claude's working words, so no view of it ever shows, and it names no program to pin.
    static func asksWhenAdded(_ manifest: PartManifest) -> Bool {
        manifest.onlyChangesWords && manifest.powers.runs.isEmpty && manifest.asksConsent && PartFiles.isID(manifest.id)
    }

    /// SW2: a mod that only changes Claude's words loaded (new in the folder, or a version whose powers changed). The
    /// card asks once, for every project at once, with All projects or Some; never at a Claude start. Nothing asks when
    /// the person already answered these powers, or a yes for them holds in some project.
    func added(_ manifest: PartManifest) {
        guard Self.asksWhenAdded(manifest) else { return }
        let key = Key(mod: manifest.id, project: Self.whenAdded)
        if asking?.key == key, asking?.manifest == manifest { return }
        if waiting.contains(where: { $0.key == key && $0.manifest == manifest }) { return }
        guard !settledWhenAdded(manifest) else { return }
        let all = ModGrant.powerKeys(of: manifest, programs: [:])
        let new = broker.newPowers(manifest, programs: [:])
        var ask = ModConsentAsk(manifest: manifest, project: Self.whenAdded, programs: [:], fresh: new.isEmpty || new == all ? [] : new)
        ask.bundled = isBundled(manifest.id)
        ask.words = ModConsentAsk.Scope()
        enqueue(ask)
    }

    /// Answered for these powers (either way), or a yes for them holds somewhere (an earlier card, Settings, SW1's
    /// card at a start): then it is kept as answered.
    func settledWhenAdded(_ manifest: PartManifest) -> Bool {
        let mark = Self.answeredMark(manifest)
        if settledMarks.contains(mark) { return true }
        if broker.store.isRevoked(mod: Self.whenAdded, project: mark) {
            settledMarks.insert(mark)
            return true
        }
        guard broker.store.grantedProjects(mod: manifest.id).contains(where: { broker.validGrant(manifest, project: $0) != nil }) else { return false }
        markAnswered(manifest)
        return true
    }

    /// All projects or Some on the card; whatever changes what the yes means makes Allow wait again.
    func chooseSome(_ some: Bool) {
        guard var ask = asking, var scope = ask.words, !scope.places.isEmpty, scope.someOnly != some else { return }
        scope.someOnly = some
        ask.words = scope
        // A project's ring goes with the list: it comes back to the chooser (code review, 5).
        if !some, case .place = ask.focus { ask.focus = .where }
        asking = ask
        typed()
    }

    func tick(_ place: String) {
        guard var ask = asking, var scope = ask.words, scope.places.contains(where: { $0.id == place }) else { return }
        if scope.ticked.remove(place) == nil { scope.ticked.insert(place) }
        ask.words = scope
        asking = ask
        typed()
    }

    /// The card's projects, read again when it comes up (and when a window takes a card that had none): the open one
    /// ticked first.
    /// Never a project where the person said Don't allow for this mod, took its yes back, or that a mod's view added:
    /// this card can't give a yes there (Settings › Mods' switch per project can). A card asked again after Some starts
    /// on Some, with the projects that had the yes ticked.
    private func fillPlaces(_ ask: inout ModConsentAsk) {
        guard ask.words != nil else { return }
        let mod = ask.mod
        let places = places().filter { !refusesHere(mod, project: $0.id) }
        ask.words?.places = places
        let before = places.map(\.id).filter { broker.store.grant(mod: mod, project: $0) != nil }
        if broker.asksInEachProject(mod), !before.isEmpty {
            ask.words?.someOnly = true
            ask.words?.ticked = Set(before)
        } else {
            ask.words?.someOnly = false
            ask.words?.ticked = places.first.map { [$0.id] } ?? []
        }
        if case .place(let id) = ask.focus, !places.contains(where: { $0.id == id }) { ask.focus = .allow }
    }

    /// A project this card never gives a yes in (security review, H1): Don't allow, a yes taken back, a project a
    /// mod's view added.
    private func refusesHere(_ mod: String, project: String) -> Bool {
        broker.store.isDenied(mod: mod, project: project) || broker.store.isRevoked(mod: mod, project: project)
            || broker.isAddedByView(project)
    }

    // MARK: Arming

    /// The card is drawn (its view appeared): it arms now if its window is the key window, else when it becomes key.
    func appeared(_ id: UUID) {
        guard asking?.id == id else { return }
        asking?.drawn = true
        if let window = asking?.window, isKeyWindow(window) { asking?.armedAt = now() }
    }

    /// The card left the screen: covered by another trust card, or its window's layer went. It arms afresh.
    func disappeared(_ id: UUID) {
        guard asking?.id == id else { return }
        asking?.drawn = false
        asking?.armedAt = nil
    }

    /// A window became key: a card drawn there arms afresh; a card that had no window (none was open) takes it.
    func windowBecameKey(_ window: ObjectIdentifier) {
        guard asking != nil else { return }
        if asking?.window == nil {
            asking?.window = window
            if var ask = asking, ask.words?.places.isEmpty == true {
                fillPlaces(&ask)
                asking = ask
            }
        }
        if asking?.window == window, asking?.drawn == true { asking?.armedAt = now() }
    }

    /// The card's window stopped being key: Allow waits until it is key again and the wait has passed.
    func windowResignedKey(_ window: ObjectIdentifier) {
        if asking?.window == window { asking?.armedAt = nil }
    }

    /// The window the card was in closed: it moves to the one in front, unarmed.
    func windowClosed(_ window: ObjectIdentifier) {
        guard asking?.window == window else { return }
        asking?.window = frontWindow()
        asking?.drawn = false
        asking?.armedAt = nil
    }

    /// A key other than Esc, Tab or an arrow went down while the card was up: someone is typing, so Allow waits again.
    func typed() {
        if asking?.armedAt != nil { asking?.armedAt = now() }
    }

    /// A press of the mouse went down in `window`.
    func mouseDown(in window: ObjectIdentifier) {
        if asking?.window == window { lastMouseDown = now() }
    }

    private func armed(_ ask: ModConsentAsk, by source: Source) -> Bool {
        guard let armedAt = ask.armedAt, now().timeIntervalSince(armedAt) >= armDelay else { return false }
        // A click whose press went down before the card armed was meant for what was under it.
        return source == .key || lastMouseDown >= armedAt
    }

    // MARK: The answer

    /// The card's buttons. Allow does nothing until the card is armed (`armed`); a key that tried it early restarts
    /// the wait. Don't allow (Esc) always answers.
    func answer(allow: Bool, by source: Source) {
        guard let ask = asking else { return }
        if allow, !armed(ask, by: source) {
            if source == .key { typed() }
            return
        }
        // Some with nothing ticked gives no yes: Allow waits for a tick.
        if allow, ask.words?.noneChosen == true { return }
        asking = nil
        defer { showNext() }
        // A sample card (renders) stores nothing, whichever button.
        if ask.isSample { return }
        if let scope = ask.words { return answerWhenAdded(ask, scope: scope, allow: allow) }
        guard allow else {
            gates[ask.key] = .off
            // A yes kept from an earlier version goes too, with what runs under it: Don't allow is the person's last
            // word for this mod here (V1.6 security audit). Then kept: no yes from elsewhere carries over here, after
            // a relaunch too.
            broker.revoke(ask.mod, project: ask.project)
            broker.store.setDenied(true, mod: ask.mod, project: ask.project)
            // SW: Don't allow is stored with no new grants version; what was read of it goes (review round 2, H5, J).
            NotificationCenter.default.post(name: ModSpinner.grantsChanged, object: nil)
            return
        }
        // The yes is for what the card showed: the manifest as it is now, with the same programs.
        let current = currentManifest(ask.manifest.id)
        guard current == ask.manifest else {
            gates[ask.key] = nil
            if let current { shown(current, project: ask.project) }
            announce("The mod changed while the card was up. Here it is as it is now.")
            return
        }
        switch broker.grant(ask.manifest, project: ask.project, programs: ask.programs) {
        case .success: gates[ask.key] = .open
        case .failure(let refusal): gates[ask.key] = .cantRun(refusal.reason)
        }
    }

    /// SW2's answer, for every project at once. Allow: the yes is kept in the projects chosen; with All projects it
    /// carries to any other project when Claude starts there (`PartBroker.extend`, never past a Don't allow or a yes
    /// taken back there), with Some it never does. Don't allow: no yes anywhere, and nothing carries. Either way the
    /// answer is kept for these powers, so the card doesn't come again until they change.
    private func answerWhenAdded(_ ask: ModConsentAsk, scope: ModConsentAsk.Scope, allow: Bool) {
        let mod = ask.mod
        guard allow else {
            broker.revoke(mod)
            broker.markAsksInEach(mod)
            markAnswered(ask.manifest)
            NotificationCenter.default.post(name: ModSpinner.grantsChanged, object: nil)
            return
        }
        guard !scope.noneChosen else { return }
        // The yes is for what the card showed.
        guard let current = currentManifest(mod), current == ask.manifest else {
            if let current = currentManifest(mod) { added(current) }
            announce("The mod changed while the card was up. Here it is as it is now.")
            return
        }
        if scope.someOnly {
            broker.markAsksInEach(mod)
        } else {
            broker.store.setRevoked(false, mod: mod, project: PartBroker.asksInEach)
        }
        broker.store.addConsent(mod: mod, keys: ModGrant.powerKeys(of: current, programs: [:]))
        // Each folder the card named, still itself: one swapped for a link meanwhile is another project.
        for project in scope.chosen where RealPath.of(project) == project && !refusesHere(mod, project: project) {
            broker.grant(current, project: project, programs: [:])
        }
        markAnswered(current)
        NotificationCenter.default.post(name: ModSpinner.grantsChanged, object: nil)
    }

    /// Moves the keyboard ring: Don't allow and Allow, and on a card asked when added the chooser and each project
    /// shown, in reading order. `step` -1 goes back.
    func moveFocus(_ step: Int = 1) {
        guard var ask = asking else { return }
        let stops = ask.stops
        let index = stops.firstIndex(of: ask.focus) ?? stops.count - 1
        ask.focus = stops[(index + step + stops.count) % stops.count]
        asking = ask
    }

    /// ↵ on the ring: the chooser flips, a project ticks; on a button, its answer (Allow held to the arm rule).
    func press(by source: Source) {
        guard let ask = asking else { return }
        switch ask.focus {
        case .where: chooseSome(!(ask.words?.someOnly ?? false))
        case .place(let id): tick(id)
        case .dontAllow: answer(allow: false, by: source)
        case .allow: answer(allow: true, by: source)
        }
    }

    /// The pane's Ask again, after Don't allow or a program that wasn't found: the person asked, so the card comes.
    func askAgain(_ manifest: PartManifest, project folder: String) {
        guard let real = RealPath.of(folder) else { return }
        let key = Key(mod: manifest.id, project: real)
        // After Don't allow the person asked to see the card: it shows, rather than a yes from another project
        // carrying over unseen (marked as taken back, which `extend` refuses and a yes here clears).
        if broker.store.isDenied(mod: key.mod, project: real) || gates[key] == .off {
            broker.store.setDenied(false, mod: key.mod, project: real)
            broker.store.setRevoked(true, mod: key.mod, project: real)
            NotificationCenter.default.post(name: ModSpinner.grantsChanged, object: nil)
        }
        switch gates[key] {
        case .off, .cantRun: gates[key] = nil
        default: break
        }
        shown(manifest, project: real)
    }

    /// Takes the person's yes back, in one project or all (Settings › Mods, D3, calls this when it is built): its jobs
    /// there end, and the next time it shows there the card asks again.
    func takeBack(_ mod: String, project folder: String? = nil) {
        let real = folder.map { RealPath.of($0) ?? $0 }
        broker.revoke(mod, project: real)
        for key in gates.keys where key.mod == mod && (real == nil || key.project == real) { gates[key] = nil }
    }

    /// A new version of the mod loaded: what was open is checked again where it shows (its powers may have changed);
    /// Don't allow stays. A lookup on its way checks the new version when it ends (`check`).
    func reloaded(_ mod: String) {
        for (key, gate) in gates where key.mod == mod && gate != .off && !checking.contains(key) { gates[key] = nil }
        waiting.removeAll { $0.mod == mod }
        if asking?.mod == mod { asking = nil; showNext() }
    }

    /// The mod's folder went: nothing of it is asked about any more, and a mod added again under its name asks again.
    func forget(_ mod: String) {
        for mark in broker.store.revokedProjects(mod: Self.whenAdded) where mark.hasPrefix(mod + "\u{0}") {
            broker.store.setRevoked(false, mod: Self.whenAdded, project: mark)
            settledMarks.remove(mark)
        }
        gates = gates.filter { $0.key.mod != mod }
        waiting.removeAll { $0.mod == mod }
        if asking?.mod == mod { asking = nil; showNext() }
    }

    /// For tests: returns when no program lookup is on its way.
    func idle() async {
        while !checking.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    }

    #if DEBUG
    /// `-SampleModConsent` (renders only): a card for a sample manifest, with no broker and no store behind it.
    func showSample(_ ask: ModConsentAsk) {
        var ask = ask
        ask.isSample = true
        ask.window = frontWindow()
        asking = ask
    }

    /// `-SampleModConsentAnswer`: answers a sample card only, never a real one, and stores nothing.
    func answerSample(allow: Bool) {
        guard asking?.isSample == true else { return }
        asking = nil
        showNext()
    }
    #endif
}

/// One card: the mod's manifest as Coral read it, the project, and each program's full path as pinned now.
struct ModConsentAsk: Identifiable, Equatable {
    enum Choice: Equatable, Hashable { case dontAllow, allow, `where`, place(String) }

    /// SW2: YOUR YES COVERS on a card asked when a mod is added (D18.1a's chooser): All projects, or Some ticked.
    struct Scope: Equatable {
        /// Real folders, the open project first.
        var places: [HerdrRunCard.Place] = []
        var someOnly = false
        var ticked: Set<String> = []
        /// The projects the yes covers now, in the card's order.
        var chosen: [String] { places.map(\.id).filter { !someOnly || ticked.contains($0) } }
        /// Some with nothing ticked: there is no yes to give.
        var noneChosen: Bool { someOnly && chosen.isEmpty }
    }

    let id = UUID()
    let manifest: PartManifest
    /// The project's real folder.
    let project: String
    let programs: [String: String]
    /// The powers (`ModGrant.powerKeys`) the person hasn't said yes to before, when some were: marked as new.
    /// Empty: every power is listed as the first time.
    let fresh: Set<String>
    var focus: Choice = .allow
    var window: ObjectIdentifier?
    /// Whether its view is on screen now.
    var drawn = false
    /// When it was last drawn in the key window with no key typed since; nil while it isn't. Allow waits `armDelay`
    /// from here.
    var armedAt: Date?
    /// A `-SampleModConsent` card: only `answerSample` answers it, and it answers no real one.
    var isSample = false
    /// Read from Coral's own bundle (`PartsManager.isBundled`), never from a folder of the person's: the card says
    /// "Made by Coral" only then (I3).
    var bundled = false
    /// SW2: asked when the mod was added, for every project at once; nil for a card asked where a mod shows.
    var words: Scope?

    var mod: String { manifest.id }
    /// Where the keyboard's ring goes, in reading order.
    var stops: [Choice] {
        guard let words, !words.places.isEmpty else { return [.dontAllow, .allow] }
        let places = words.someOnly ? words.places.map { Choice.place($0.id) } : []
        return [.where] + places + [.dontAllow, .allow]
    }
    var key: ModConsent.Key { ModConsent.Key(mod: manifest.id, project: project) }
    var projectName: String { URL(fileURLWithPath: project).lastPathComponent }
}
