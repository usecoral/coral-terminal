import AppKit
import CoralKit
import CoralParts
import Foundation

/// What a copy is in its window, for the rules each kind keeps (L8, L11): a notices' copy runs only its own two, a
/// menu's changes the layout only while its menu is open and never sizes, a header's is a copy like any other here.
enum ModCopyKind: Equatable {
    case plain, header, notice
    case menu(open: Bool)
}

/// The window a view's action runs in, as `ModWindowActions` sees it: the window that holds the copy's surface, never
/// just the one in front (docs/39 section 1.3). `WorkspaceWindowController` is one; tests stand one in.
@MainActor
extension ModActionWindow {
    var sheetIsUp: Bool { false }
}

@MainActor
protocol ModActionWindow: AnyObject {
    /// What `PartsManager.window(ofCopy:)` names it by: `ObjectIdentifier` of its `WorkspaceUI`.
    var modWindowID: AnyHashable { get }
    var actions: CoralActions { get }
    /// An agent's question shows in the open tab, beside it or in a block.
    var askIsUp: Bool { get }
    /// One of Coral's own sheets is up (Send Feedback, Add project, a consent card): a view's card would go up hidden
    /// behind it and take its keys (K3+++ security review), so none is asked for.
    var sheetIsUp: Bool { get }
    /// Light, Dark or Match Mac now, for a view's change to be undone.
    var appearance: TerminalSettings.ThemeChoice { get }
    /// The theme picked now (nil: Coral's own), for the same.
    var colorTheme: LayoutLook.ThemeChoice? { get }
    func showModToast(_ toast: Toast, action: (() -> Void)?)
    /// Why these layout changes would not land as one; nil when they would. Changes and follows nothing.
    func layoutProblem(_ changes: [LayoutClicks.Change]) -> String?
    /// The changes, as one (`WorkspaceUI.changeLayout`).
    func changeLayout(_ changes: [LayoutClicks.Change]) -> Bool
    func copyKind(_ copy: String) -> ModCopyKind
    /// A group's tabs closed with no sheet of the window's own: Coral's card asked already.
    func closeGroupNow(_ group: String) -> Bool
    /// A tab closed with no ask of the window's own (a tab in its own worktree still gets its sheet): Coral's card
    /// asked already.
    func closeTabNow(_ tab: String) -> Bool
    /// Settings, just opened by a view, takes no click for a moment, so the press that opened it lands on nothing.
    func holdSettingsClicks()
    /// K3+: what runs with the mod in its words and steps (peek, `yours.open`, `layout.set`, `project.move`); nil for
    /// the rest.
    func runForMod(_ action: CoralAction, mod: String, modName: String) -> ModActionRun?
    /// A project's tabs closed and the project out of the window, with Undo: Coral's card asked already. Only while it
    /// holds what the card said (`expecting`). Why not, or nil.
    func removeProjectNow(_ id: String, expecting: RemoveSnapshot?, mod: String?) -> String?
    /// The window is on screen and Coral isn't hidden.
    var isShownForMods: Bool { get }
}

/// How a mod's action that the window runs itself went (K3+): the reason travels back to the mod's `onResult`.
enum ModActionRun: Equatable {
    case ran
    case refused(String)
}

/// K3 · window actions from views (docs/39 section 3, Lane B): a press's `action` (one, or a list of up to 8) and
/// `coral/host`'s `run(name, args)`, held to one set of rules in this order:
///
/// 1. The person's activation (`PartsManager.admit`, `ModActivationRules`), checked before anything reaches here.
/// 2. The window of the copy, never the one in front; a copy in no window runs nothing. What the copy is there
///    (`ModCopyKind`): a notices' copy runs none, a menu's sizes nothing.
/// 3. Each name and its arguments (by name only), its tier for views (`never` refused), what it names still there,
///    and the rules of its own (no agent renamed, Settings not from a pointer's down). A list holds no `url.open`,
///    nothing that asks and no `layout.use` beside the layout's own five.
/// 4. Nothing that changes the canvas while an agent's question is up.
/// 5. At most `rate` window actions per mod every `rateWindow`, a list counting each of its own; spent only on what
///    runs or asks, and a refused act gives its activation's budget back.
/// 6. A list's layout changes tried together first: one that can't land changes nothing at all.
/// 7. What asks goes to Coral's card (`ModActionAsks`) and runs only after the person's yes.
///
/// Every act is written to the mod's `.log`. `copy(text)` and `url.open` are here too (section 3.4).
@MainActor
enum ModWindowActions {
    static let rate = 30
    static let rateWindow = Duration.seconds(10)
    static let copyBytes = 64 * 1024
    /// The most `yours.open`'s props may be, as JSON: what one opened view reads, like a channel's value.
    static let propsBytes = 64 * 1024
    static let copyShown = 40
    /// How long a project's folder may take to answer once the person said Add, off the main thread.
    static var folderTimeout: TimeInterval = 2

    static var windows: @MainActor () -> [any ModActionWindow] = { WorkspaceWindowController.all }
    static var log: @MainActor (_ mod: String, _ line: String) -> Void = { _, _ in }
    /// Puts text on the clipboard. Tests stand one in, so no test touches the person's own.
    static var pasteboard: @MainActor (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    static var broker: @MainActor () -> PartBroker = { .shared }
    static var projectFolder: @MainActor (String) -> String? = { PartsManager.shared.projectFolder?($0) }
    /// Why the mod may no longer act when its card is answered (gone, a new version, paused, turned off); nil when it may.
    static var stillMay: @MainActor (ModEffectContext) -> String? = liveStillMay
    static func liveStillMay(_ context: ModEffectContext) -> String? {
        let manager = PartsManager.shared
        guard manager.manifest(of: context.mod) == context.manifest else { return "the mod changed or went while its card was up" }
        if PartBroker.shared.paused.contains(context.mod) { return "the mod is paused" }
        if manager.gate(of: context.copy) == .off { return "the mod is off in this project" }
        return nil
    }
    static var asks: ModActionAsks { .shared }
    static var now: () -> ContinuousClock.Instant = { .now }
    static var home: String = NSHomeDirectory()
    private static var recent: [String: [ContinuousClock.Instant]] = [:]
    /// When each mod last removed a project after its card (K3+ review): its next remove card waits `removeQuiet`.
    private static var removedAt: [String: Date] = [:]
    static var removeQuiet: TimeInterval = 30
    static var clockNow: () -> Date = { Date() }
    /// Whether the mod has the person's yes in a project (`PartsManager.hasYes`), for a remove outside its own.
    static var hasYes: @MainActor (_ mod: String, _ project: String) -> Bool = { PartsManager.shared.hasYes($0, project: $1) }

    static func register(_ manager: PartsManager) {
        let folder = manager.folder
        log = { mod, line in PartFiles.log(line + "\n", for: mod, in: folder) }
        manager.handle("run") { effect, context in
            guard let name = effect.args["name"]?.string, case .object(let args)? = effect.args["args"] else { return .refused("run takes a name and args") }
            let onResult = effect.args["onResult"]?.string
            // K10: a start answers its own `onResult` (the tab, the kind, how), and later.
            if name == "agent.start" {
                let outcome = ModAgentStarts.run(args, context: context, onResult: onResult)
                if case .refused = outcome { context.activation?.give(ModActivationRules.costs(effect)) }
                return outcome
            }
            // K10+: the mod's own text, after Coral's ask; it answers its own `onResult`.
            if name == "agent.send" {
                let outcome = ModAgentSends.run(args, context: context, onResult: onResult)
                if case .refused = outcome { context.activation?.give(ModActivationRules.costs(effect)) }
                return outcome
            }
            let outcome = run([PartAction(name, args: args)], context: context, list: false) { outcome in
                guard let onResult else { return }
                let payload: JSONValue = switch outcome {
                case .done: .object(["ok": .bool(true)])
                case .refused(let why): .object(["ok": .bool(false), "error": .string(PartFinding.plain(why, limit: 300))])
                }
                _ = context.answer(onResult, payload)
            }
            if case .refused = outcome { context.activation?.give(ModActivationRules.costs(effect)) }
            return outcome
        }
        manager.handle("copy") { effect, context in
            let outcome = copy(effect.args["text"]?.string ?? "", context: context)
            if case .refused = outcome { context.activation?.give(ModActivationRules.costs(effect)) }
            return outcome
        }
    }

    /// A press's `action` that no route before it took (the window's own `runsAction`, then the powers), already
    /// admitted by `PartsManager.admit` as a `run` of that name. A list (`PartAction.listName`) runs its actions in
    /// order. True: it ran or was refused here, and the log says which.
    static func run(_ action: PartAction, context: ModEffectContext) -> Bool {
        if action.action == "agent.start" {
            let effect = ModEffect(kind: "run", args: ["name": .string(action.action), "args": .object(action.args)])
            if case .refused(let why) = ModAgentStarts.run(action.args, context: context, onResult: nil) {
                context.activation?.give(ModActivationRules.costs(effect))
                refuse(why, action.action, context)
            }
            return true
        }
        if action.action == "agent.send" {
            let effect = ModEffect(kind: "run", args: ["name": .string(action.action), "args": .object(action.args)])
            if case .refused(let why) = ModAgentSends.run(action.args, context: context, onResult: nil) {
                context.activation?.give(ModActivationRules.costs(effect))
                refuse(why, action.action, context)
            }
            return true
        }
        let admitted = ModActivationRules.costs(ModEffect(kind: "run", args: ["name": .string(action.action)]))
        if let problem = action.listProblem {
            context.activation?.give(admitted)
            refuse(problem, action.action, context)
            return true
        }
        let list = action.listed
        // The list took one run when it was admitted; each further action takes one more.
        var taken = 0
        if let list, let grant = context.activation {
            for _ in list.dropFirst() {
                guard grant.take(["run"]) == nil else {
                    grant.give(Array(repeating: "run", count: taken) + admitted)
                    refuse("one press does at most \(ModActivationRules.caps["run"] ?? 0) run", action.action, context)
                    return true
                }
                taken += 1
            }
        }
        if case .refused(let why) = run(list ?? [action], context: context, list: list != nil, finished: { _ in }) {
            context.activation?.give(Array(repeating: "run", count: taken) + admitted)
            refuse(why, list == nil ? action.action : PartAction.listName, context)
        }
        return true
    }

    // MARK: Running

    /// One parsed step: a layout change (herdr's own arguments), Coral's action, a link, or one of the mod's own key
    /// commands (K3++, herdr's `<mod>.<command>`), by its name under `keys`.
    private enum Step {
        case layout(LayoutClicks.Change, name: String)
        case action(CoralAction)
        case link(String)
        case command(String, name: String)

        var name: String {
            switch self {
            case .layout(_, let name): name
            case .action(let action): action.name.rawValue
            case .link: "url.open"
            case .command(_, let name): name
            }
        }

        /// What runs on its own press, never in a list: a link, a page in the browser, a command of the mod's.
        var alone: Bool {
            switch self {
            // K3+++: Coral's feedback sheet is a card of its own, never one step of many.
            case .link, .command, .action(.appWhatsNew), .action(.appHide), .action(.appFeedback): true
            case .layout, .action: false
            }
        }
    }

    /// Sends one of a mod's own commands to its copies in a window, as its ⌘K row does (`PartsManager.sendCommand`).
    /// Tests stand one in.
    static var sendCommand: @MainActor (_ command: String, _ mod: String, _ window: AnyHashable) -> Void = {
        PartsManager.shared.sendCommand($0, of: $1, window: $2)
    }

    private static func run(_ actions: [PartAction], context: ModEffectContext, list: Bool,
                            finished: @escaping @MainActor (ModEffectOutcome) -> Void) -> ModEffectOutcome {
        func refused(_ why: String) -> ModEffectOutcome {
            finished(.refused(why))
            return .refused(why)
        }
        guard !actions.isEmpty, actions.count <= PartAction.listLimit else { return refused("a list holds 1 to \(PartAction.listLimit) actions") }
        guard let key = context.window, let window = windows().first(where: { $0.modWindowID == key }) else {
            return refused("the view is in no window now")
        }
        guard window.isShownForMods else { return refused("the window isn't on screen, or Coral is hidden") }
        let kind = window.copyKind(context.copy)
        if kind == .notice { return refused("a notices' copy runs only its own act and close") }
        var steps: [Step] = []
        for action in actions {
            switch step(action, context: context) {
            case .success(let step): steps.append(step)
            case .failure(let failure): return refused(failure.reason)
            }
        }
        if list {
            if let alone = steps.first(where: \.alone) { return refused("\(alone.name) runs on its own, not in a list") }
            if let asking = steps.first(where: { if case .action(let action) = $0 { action.name.fromViews == .confirm } else { false } }) {
                return refused("\(asking.name) asks first, so it can't be in a list")
            }
            let clicks = steps.contains { if case .layout = $0 { true } else { false } }
            // What writes or swaps the whole layout can't land together with clicks over it: all or none couldn't hold.
            if clicks, let whole = steps.first(where: { step in
                guard case .action(let action) = step else { return false }
                return [.layoutUse, .layoutSet, .yoursOpen].contains(action.name)
            }) {
                return refused("\(whole.name) changes the layout the others name: run it on its own press")
            }
        }
        for step in steps {
            if let why = check(step, in: window, kind: kind, context: context) { return refused(why) }
        }
        if window.askIsUp, steps.contains(where: changesCanvas) {
            window.showModToast(Toast(text: "Not changed: answer the agent's question first."), action: nil)
            return refused("an agent's question is up; the person answers it first")
        }
        guard canTake(steps.count, for: context.mod) else { return refused("more than \(rate) window actions in \(rateWindow.components.seconds) s") }
        // A list's layout changes land together or not at all: tried first, so one bad id changes nothing anywhere.
        let changes = steps.compactMap { step -> LayoutClicks.Change? in if case .layout(let change, _) = step { change } else { nil } }
        if !changes.isEmpty, let problem = window.layoutProblem(changes) {
            window.showModToast(Toast(text: "Not changed: \(problem)."), action: nil)
            return refused("the layout would not change that way: \(problem)")
        }
        // What asks: one step, never in a list (above).
        if steps.count == 1, case .action(let action) = steps[0], let ask = confirm(action, in: window, context: context) {
            if let why = asks.refusal(mod: context.mod, window: window.modWindowID) { return refused(why) }
            take(1, for: context.mod)
            return asks(ask, window: window, context: context, finished: finished)
        }
        take(steps.count, for: context.mod)
        var changedLayout = false
        for step in steps {
            switch step {
            case .layout:
                guard !changedLayout else { continue }
                changedLayout = true
                guard window.changeLayout(changes) else { return refused("\(step.name) changed nothing") }
            case .action(let action):
                let before = window.appearance, theme = window.colorTheme
                let modName = PartFinding.plain(context.manifest.name, limit: 40)
                switch window.runForMod(action, mod: context.mod, modName: modName) {
                case .refused(let why)?: return refused("\(step.name): \(why)")
                case .ran?: break
                case nil:
                    guard window.actions.perform(action) else { return refused("\(step.name) did not run: what it names is gone, or the window can't now") }
                }
                after(action, in: window, context: context, appearance: before, theme: theme)
            case .link(let url):
                if case .refused(let why) = openLink(url, context: context) { return refused(why) }
            case .command(let command, _):
                // To the mod's copies in the window it was pressed in, as the person's ⌘K row or keys send it.
                sendCommand(command, context.mod, window.modWindowID)
            }
            log(context.mod, "\(PartFinding.plain(step.name, limit: 40)) ran" + (list ? " (in a list)" : ""))
        }
        finished(.done)
        return .done
    }

    /// What follows an action a view ran: Settings takes no click for a moment, a changed Appearance or theme can be
    /// undone.
    private static func after(_ action: CoralAction, in window: any ModActionWindow, context: ModEffectContext,
                              appearance before: TerminalSettings.ThemeChoice, theme: LayoutLook.ThemeChoice?) {
        switch action {
        case .settingsOpen: window.holdSettingsClicks()
        case .lookAppearance(let choice) where choice != before:
            let words = switch choice {
            case .light: "Light"
            case .dark: "Dark"
            case .matchMac: "Match Mac"
            }
            window.showModToast(Toast(text: "Mod “\(PartFinding.plain(context.manifest.name, limit: 40))” set \(words)", action: "Undo")) { [weak window] in
                window?.actions.perform(.lookAppearance(before))
            }
        case .lookTheme(let name) where window.colorTheme != theme:
            let back: String = switch theme {
            case nil: CoralTheme.coral.rawValue
            case .one(let name)?: name
            // A pair a layout named has no one name for the action: Undo puts it back as it was.
            case .pair?: ""
            }
            window.showModToast(Toast(text: "Mod “\(PartFinding.plain(context.manifest.name, limit: 40))” set the theme \(PartFinding.plain(name, limit: 40))", action: "Undo")) { [weak window] in
                if back.isEmpty { TerminalSettings.shared.colorTheme = theme } else { window?.actions.perform(.lookTheme(back)) }
            }
        default: break
        }
    }

    /// The action by name, with its arguments: herdr's own for the layout's five, `CoralAction`'s for the rest.
    private static func step(_ action: PartAction, context: ModEffectContext) -> Result<Step, ModData.Failure> {
        let name = action.action
        // K10: a start fills Coral's composer or opens a tab, one press at a time.
        if name == "agent.start" { return .failure(ModData.Failure("agent.start runs on its own, not in a list")) }
        if name == "agent.send" { return .failure(ModData.Failure("agent.send runs on its own, not in a list")) }
        if name == "url.open" {
            guard action.args.keys.allSatisfy({ $0 == "url" }), let url = action.args["url"]?.string else {
                return .failure(ModData.Failure("url.open takes { url }"))
            }
            return .success(.link(url))
        }
        if LayoutClicks.Change.actions.contains(name) {
            guard let change = LayoutClicks.Change(action) else {
                return .failure(ModData.Failure("\(name) takes herdr's arguments ({ id }, { stack, child }, { id, px } or { id, weight })"))
            }
            return .success(.layout(change, name: name))
        }
        guard let known = CoralAction.Name(rawValue: name) else {
            if let command = ownCommand(name, args: action.args, context: context) { return command }
            return .failure(ModData.Failure("\"\(PartFinding.plain(name, limit: 40))\" is not an action Coral has, nor one of this mod's commands"))
        }
        switch known.fromViews {
        case .never: return .failure(ModData.Failure("\(name) is the person's own: a view never runs it"))
        case .free, .confirm: break
        }
        // Settings opens from a press, a menu item or a command, never a pointer's down: the up would land in it. The
        // same for the feedback sheet and the find bar (K3+++), whose fields take the keys.
        if [.settingsOpen, .appHelp, .appFeedback, .terminalSearch].contains(known), context.activation?.kind == .pointerDown {
            return .failure(ModData.Failure("\(name) runs from a press, not a pointer's down"))
        }
        // herdr's `overlay.close` with no id: a block or a menu has no panel of its own, so it means the peek.
        if known == .overlayClose {
            guard action.args.keys.allSatisfy({ $0 == "id" }) else { return .failure(ModData.Failure("overlay.close takes { id? }")) }
            if let id = action.args["id"] {
                guard id.string == CoralAction.overlayPeek else {
                    return .failure(ModData.Failure("overlay.close closes this view's own floating panel, or Coral's peek (\"\(CoralAction.overlayPeek)\")"))
                }
            } else if context.copy != context.mod {
                return .success(.action(.overlayClose(CoralAction.overlayPeek)))
            }
        }
        var args = action.args
        // K12a: herdr's `space.new { machine }` and `tab.new { machine }` on this Mac; another machine is refused.
        if known == .projectAdd || known == .tabNew, let other = ModMachine.take("machine", from: &args) {
            return .failure(ModData.Failure(other))
        }
        // From a view, `project.add` names its folder, and `tab.new` makes a Terminal (section 3.2).
        if known == .projectAdd {
            guard let folder = action.args["folder"]?.string else { return .failure(ModData.Failure("project.add from a view takes { folder }")) }
            switch folderRefusal(folder) {
            case .some(let why): return .failure(ModData.Failure(why))
            case nil: args["folder"] = .string(lexical(folder) ?? folder)
            }
        }
        if known == .tabNew { args["kind"] = .string("terminal") }
        // `layout.set { layout }` takes the whole file as herdr's does: an object (or its text), at most a file's size.
        if known == .layoutSet {
            guard args.keys.allSatisfy({ $0 == "layout" }), let layout = args["layout"] else { return .failure(ModData.Failure("layout.set takes { layout }")) }
            let text: String
            switch layout {
            case .string(let given): text = given
            case .object:
                guard let data = try? JSONEncoder().encode(layout), let encoded = String(data: data, encoding: .utf8) else {
                    return .failure(ModData.Failure("layout.set's layout can't be read"))
                }
                text = encoded
            default: return .failure(ModData.Failure("layout.set's layout is a layout file's object"))
            }
            guard text.utf8.count <= PartFiles.layoutBytes else { return .failure(ModData.Failure("layout.set's layout is larger than \(PartFiles.layoutBytes / 1024) KB")) }
            return .success(.action(.layoutSet(text)))
        }
        // herdr's `props` for the opened view (`openOverlay({ props })`): an object, as a layout's `props` is, and small.
        var props: JSONValue?
        if known == .yoursOpen, let given = args.removeValue(forKey: "props") {
            guard case .object = given else { return .failure(ModData.Failure("yours.open's props is an object")) }
            guard ModChannels.bytes(given) <= Self.propsBytes else {
                return .failure(ModData.Failure("yours.open's props is at most \(Self.propsBytes / 1024) KB"))
            }
            props = given
        }
        let names = known.arguments.map { $0.hasSuffix("?") ? String($0.dropLast()) : $0 }
        if let extra = args.keys.sorted().first(where: { !names.contains($0) }) {
            return .failure(ModData.Failure("\(name) takes \(names.isEmpty ? "no arguments" : names.joined(separator: ", ")), not \(PartFinding.plain(extra, limit: 32))"))
        }
        var words: [String] = []
        for (i, argument) in names.enumerated() {
            guard let value = args[argument] else {
                // A later one given: this one is left as empty, which the action reads as "the default" (tab.new's project).
                if names[(i + 1)...].contains(where: { args[$0] != nil }) { words.append("") }
                continue
            }
            guard let word = word(value) else { return .failure(ModData.Failure("\(name)'s \(argument) is text, a whole number or a list of text")) }
            words.append(word)
        }
        do {
            let action = try CoralAction(name: name, arguments: words)
            if let props, case .yoursOpen(let id, let slot, _) = action { return .success(.action(.yoursOpen(id, as: slot, props: props))) }
            return .success(.action(action))
        } catch CoralAction.ParseError.notByName {
            return .failure(ModData.Failure("\(name) is the person's own: a view never runs it"))
        } catch {
            return .failure(ModData.Failure("\(name) takes \(known.arguments.joined(separator: ", "))"))
        }
    }

    /// `<this mod>.<command>` (K3++, herdr's way to reach a mod's `nextCommand()`): one of the commands the mod lists
    /// under `keys` in `mod.json`, which the person has in ⌘K and Settings › Keys › Mods with its title. Only the mod's
    /// own, with no arguments, and never from one of its commands (two can't bounce off each other). Nil when the name
    /// isn't the mod's at all.
    private static func ownCommand(_ name: String, args: [String: JSONValue], context: ModEffectContext) -> Result<Step, ModData.Failure>? {
        let prefix = context.mod + "."
        guard name.hasPrefix(prefix) else { return nil }
        let command = String(name.dropFirst(prefix.count))
        guard listsCommand(command, manifest: context.manifest, mod: context.mod) else {
            return .failure(ModData.Failure("\(PartFinding.plain(name, limit: 60)) is not a command listed under keys in mod.json"))
        }
        guard args.isEmpty else { return .failure(ModData.Failure("a mod's own command takes no arguments")) }
        if context.activation?.kind == .command { return .failure(ModData.Failure("a mod's command doesn't run another of its commands")) }
        // Its command may start an agent or send text, which a pointer's down never may (`ModActivationRules.starting`).
        guard let kind = context.activation?.kind, [.press, .menu].contains(kind) else {
            return .failure(ModData.Failure("a mod's own command runs from a press or a menu item"))
        }
        return .success(.command(command, name: name))
    }

    /// Whether the person has `command` in ⌘K (`ModKeyCommands.refresh`'s rules): a valid title, among the first
    /// `commandsMax` of a mod that is not a block.
    static func listsCommand(_ command: String, manifest: PartManifest, mod: String) -> Bool {
        guard manifest.kind != .block else { return false }
        let listed = manifest.keys.keys.sorted().filter { ModKeyCommands.command($0, of: manifest, id: mod) != nil }
        return listed.prefix(ModKeyCommands.commandsMax).contains(command)
    }

    /// A value as the word `CoralAction` reads: text as it is, a whole number, a list of text joined with commas.
    private static func word(_ value: JSONValue) -> String? {
        switch value {
        case .string(let text): return text
        case .number(let n) where n.isFinite && n == n.rounded() && abs(n) < 1e9: return String(Int(n))
        case .array(let items):
            let texts = items.compactMap(\.string)
            guard texts.count == items.count, !texts.contains(where: { $0.contains(",") }) else { return nil }
            return texts.joined(separator: ",")
        default: return nil
        }
    }

    /// Why a step can't run in `window` now, before anything of a list runs: what it names is there, and the rules of
    /// its own (section 3.2 and L11). Nil when it may.
    private static func check(_ step: Step, in window: any ModActionWindow, kind: ModCopyKind, context: ModEffectContext) -> String? {
        let project = context.project
        let model = window.actions.workspace
        func tab(_ id: String) -> TabItem? { model.tabs.first { $0.id == id } }
        switch step {
        case .link, .command: return nil
        case .layout(let change, let name):
            if case .menu(let open) = kind {
                if case .resize = change { return "a menu's copy sizes nothing" }
                if !open { return "a menu's copy changes the layout only while its menu is open" }
            }
            _ = name
            return nil
        case .action(let action):
            switch action {
            case .tabFocus(let id), .tabPin(let id), .tabClose(let id), .splitSwap(let id), .splitSeparate(let id), .agentFocus(let id),
                 .tabMove(let id, _), .tabUnsettle(let id?), .tabWake(let id?):
                return tab(id) == nil ? "\(action.name.rawValue): there is no tab \(PartFinding.plain(id, limit: 40))" : nil
            case .tabRename(let id), .tabRenameTo(let id, _):
                guard let named = tab(id) else { return "\(action.name.rawValue): there is no tab \(PartFinding.plain(id, limit: 40))" }
                // An agent's name is how the person knows which agent they type to: a view never changes it.
                return named.isAgent ? "a view renames only Terminals, never an agent's tab" : nil
            case .groupRename(let id), .groupToggle(let id), .groupTint(let id, _), .groupUngroup(let id, _), .groupClose(let id):
                return model.group(id) == nil ? "\(action.name.rawValue): there is no group \(PartFinding.plain(id, limit: 40))" : nil
            case .projectSwitch(let id), .projectRename(let id, _), .projectRenameTo(let id, _), .projectColor(let id, _):
                return model.projects.contains(where: { $0.id == id }) ? nil : "\(action.name.rawValue): there is no project \(PartFinding.plain(id, limit: 40))"
            case .tabNewIn(let project?, _):
                return model.projects.contains(where: { $0.id == project }) ? nil : "tab.new: there is no project \(PartFinding.plain(project, limit: 40))"
            case .projectMove(let id, _):
                return model.projects.contains(where: { $0.id == id }) ? nil : "project.move: there is no project \(PartFinding.plain(id, limit: 40))"
            case .projectRemove(let id):
                guard model.projects.contains(where: { $0.id == id }) else { return "project.remove: there is no project \(PartFinding.plain(id, limit: 40))" }
                if model.isHome(id) { return "Home stays: it holds the Terminals with no project" }
                // Its own project, or one where the person said yes to its powers (the lead's decision, K3+ review).
                guard id == project || (context.manifest.asksConsent && hasYes(context.mod, id)) else {
                    return "project.remove: a view removes only its own project or one where the person said yes to it"
                }
                if let at = removedAt[context.mod], clockNow().timeIntervalSince(at) < removeQuiet {
                    return "project.remove: this mod removed a project in the last \(Int(removeQuiet)) s"
                }
                return nil
            case .tabSettle(let id):
                // It hides a row, so like a peek only a tab of the view's own project (security review).
                guard let id = id ?? model.selectedTabID, let tab = tab(id) else { return "tab.settle: there is no such tab" }
                guard let project, tab.projectID == project else { return "tab.settle puts away only a tab of the view's own project" }
                return nil
            case .tabSnooze(let id, _):
                // Snooze is Put away with a time: the same rule.
                guard let id = id ?? model.selectedTabID, let tab = tab(id) else { return "tab.snooze: there is no such tab" }
                guard let project, tab.projectID == project else { return "tab.snooze snoozes only a tab of the view's own project" }
                return nil
            case .tabPeek(let id):
                // Coral draws the peek, the mod never sees it; still, a view peeks only its own project's tabs, and
                // never one with an ask up (an ask's words are the person's to read where the ask is).
                guard let tab = tab(id) else { return "tab.peek: there is no tab \(PartFinding.plain(id, limit: 40))" }
                guard let project, tab.projectID == project else { return "tab.peek looks only at a tab of the view's own project" }
                if model.ask(for: id) != nil { return "tab.peek: that tab has an ask up" }
                return tab.id == model.selectedTabID ? "tab.peek: that tab is the open one" : nil
            // Coral's own pieces drawn from files have places of their own: no view moves, shows or opens one (P4.6).
            case .yoursOpen(let id, _, _) where BundledMods.coralsOwn.contains(id), .yoursShow(let id) where BundledMods.coralsOwn.contains(id),
                 .yoursMove(let id, _) where BundledMods.coralsOwn.contains(id):
                return CoralLayout.coralsOwnWords(id)
            case .yoursOpen(let id, _, _):
                // A mod opens its own views only, never another mod's.
                return id == context.mod ? nil : "yours.open opens only this mod's own view"
            case .layoutSet(let text):
                return holdingRefusal(text, in: model, project: project)
            default: return nil
            }
        }
    }

    /// `layout.set` from a view (K3+ review): an agent's or a Terminal's block holds a tab, so a layout with one is
    /// set only while the window shows the view's own project (not All), and each Terminal block names a tab of it.
    /// A file that doesn't load is the window's to refuse, in its own words.
    static func holdingRefusal(_ text: String, in model: any WorkspaceReading, project: String?) -> String? {
        guard let layout = try? CoralLayout.load(Data(text.utf8)) else { return nil }
        let holders = layout.root.blocks.filter(\.holdsTab)
        guard !holders.isEmpty else { return nil }
        guard let project, !model.allShown, model.selectedProjectID == project else {
            return "layout.set: an agent or Terminal block is set only while the window shows the view's own project"
        }
        let titles = Set(model.tabs(in: project).map(\.title))
        for case .terminal(let title) in holders where title != LayoutElement.noTerminal && !titles.contains(title) {
            return "layout.set: no tab of this project is called \(PartFinding.plain(title, limit: 60))"
        }
        return nil
    }

    /// What may run while an agent's question is up: only what changes neither the canvas nor where the keys go.
    private static func changesCanvas(_ step: Step) -> Bool {
        switch step {
        case .layout: return true
        // What the mod does with its own command goes through these rules again.
        case .link, .command: return false
        case .action(let action):
            switch action {
            case .tabPin, .tabRenameTo, .projectRenameTo, .projectColor, .groupTint, .agentsOrder, .lookAppearance, .lookTheme,
                 .overlayClose, .tabUnsettle, .tabWake: return false
            default: return true
            }
        }
    }

    private static func stamps(_ mod: String) -> [ContinuousClock.Instant] {
        let time = now()
        return (recent[mod] ?? []).filter { time - $0 < rateWindow }
    }

    private static func canTake(_ count: Int, for mod: String) -> Bool { stamps(mod).count + count <= rate }

    private static func take(_ count: Int, for mod: String) {
        recent[mod] = stamps(mod) + Array(repeating: now(), count: count)
    }

    /// For tests: forgets every mod's rate and its last remove.
    static func resetRates() {
        recent = [:]
        removedAt = [:]
    }

    private static func refuse(_ why: String, _ name: String, _ context: ModEffectContext) {
        log(context.mod, "action \(PartFinding.plain(name, limit: 40)) was not run: \(why)")
    }

    // MARK: Folders (section 3.3)

    /// `path` with `.`, `..` and doubled slashes taken out by its words alone: nothing on disk is looked at, so a
    /// path the mod chose can't reach the network (`/net`, autofs) or hang Coral before the person says Add.
    nonisolated static func lexical(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Why a view may not add `folder` as a project, by its words alone; nil when it may ask. Never the whole disk,
    /// the home folder itself, its Library, nor where the network and other disks mount.
    static func folderRefusal(_ folder: String) -> String? {
        guard !folder.unicodeScalars.contains(where: { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }) else {
            return "project.add's folder has a character that doesn't show"
        }
        guard folder.utf8.count <= 1024, let path = lexical(folder) else { return "project.add takes a whole path" }
        return placeRefusal(path)
    }

    private static func placeRefusal(_ path: String) -> String? {
        func under(_ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }
        let home = lexical(Self.home) ?? Self.home
        if path == "/" || path == home { return "a view can't add the whole disk or the home folder as a project" }
        for root in ["/net", "/Network", "/home", "/Volumes", "/System/Volumes", home + "/Library"] where under(root) {
            return "a view can't add a folder under \(root == home + "/Library" ? "~/Library" : root) as a project"
        }
        // What no mod's root may be (ModFileRules.rootRefusal): a hidden folder of home, a path with a secret's name.
        if path.hasPrefix(home + "/"), path.dropFirst(home.count + 1).hasPrefix(".") {
            return "a view can't add a hidden folder of your home as a project"
        }
        if let part = path.split(separator: "/").map(String.init).first(where: { ModFileRules.secretNames.contains(ModFileRules.fold($0)) }) {
            return "a view can't add a folder under \(PartFinding.plain(part, limit: 40)) as a project"
        }
        return nil
    }

    /// "~/code/core-api", cut in the middle past 48 characters, keeping its last folder: "~/code/…/notes".
    static func shownFolder(_ path: String) -> String {
        let home = lexical(Self.home) ?? Self.home
        let shown = path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        let plain = PartFinding.plain(shown, limit: 1024)
        guard plain.count > 48 else { return plain }
        let parts = plain.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 3, let last = parts.last else { return String(plain.prefix(23)) + "…" + String(plain.suffix(24)) }
        let head = parts.prefix(plain.hasPrefix("/") ? 3 : 2).joined(separator: "/")
        let cut = head + "/…/" + last
        return cut.count <= 60 ? cut : String(cut.prefix(23)) + "…" + String(last.suffix(24))
    }

    /// The folder's real path and whether it is a folder, looked up off the main thread; nil when it takes longer than
    /// `timeout` (a network mount that doesn't answer) or isn't there.
    nonisolated static func resolve(_ path: String, timeout: TimeInterval) async -> String? {
        final class Once: @unchecked Sendable {
            let lock = NSLock()
            var continuation: CheckedContinuation<String?, Never>?
            func resume(_ value: String?) {
                lock.lock()
                let c = continuation
                continuation = nil
                lock.unlock()
                c?.resume(returning: value)
            }
        }
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            DispatchQueue.global(qos: .userInitiated).async {
                var isFolder: ObjCBool = false
                guard let real = RealPath.of(path), FileManager.default.fileExists(atPath: real, isDirectory: &isFolder), isFolder.boolValue else {
                    return once.resume(nil)
                }
                once.resume(real)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
        }
    }

    // MARK: Coral's card (section 3.3)

    private struct Confirm {
        let name: String
        let wants: String
        let line: String?
        let verb: String
        /// Runs it, once the person said yes, and says how it went.
        let run: @MainActor (_ done: @escaping @MainActor (Bool) -> Void) -> Void
    }

    /// The card an action needs in `window`: from a view, closing any tab or the window, a group's tabs, and adding a
    /// folder as a project all ask (a Terminal can hold vim, ssh or a migration).
    private static func confirm(_ action: CoralAction, in window: any ModActionWindow, context: ModEffectContext) -> Confirm? {
        let model = window.actions.workspace
        func busy(_ tabs: [TabItem]) -> [TabItem] { tabs.filter { $0.isAgent && ($0.status == .working || $0.status == .needsYou) } }
        func name(_ tab: TabItem) -> String { PartFinding.plain(tab.otherName, limit: 40) }
        switch action {
        case .tabClose(let id):
            guard let tab = model.tabs.first(where: { $0.id == id }) else { return nil }
            let servers = model.serverItems(for: id).count
            let line: String? = if tab.isAgent, tab.status == .working { "It is working." }
                else if tab.isAgent, tab.status == .needsYou { "It needs you." }
                else if servers > 0 { servers == 1 ? "A server runs in it." : "Servers run in it." }
                else if !tab.isAgent { "What runs in it stops." }
                else { nil }
            return Confirm(name: "tab.close", wants: "wants to close \(tab.isAgent ? name(tab) : "the Terminal \(PartFinding.plain(tab.title, limit: 40))")",
                           line: line, verb: "Close") { done in done(window.closeTabNow(id)) }
        case .groupClose(let id):
            guard let group = model.group(id) else { return nil }
            let tabs = model.tabs(inGroup: id), working = busy(tabs)
            let wants = tabs.count == 1 ? "wants to close the tab in \(PartFinding.plain(group.name, limit: 40))"
                : "wants to close \(tabs.count) tabs in \(PartFinding.plain(group.name, limit: 40))"
            let line: String? = working.isEmpty ? nil : working.count == 1 ? "\(name(working[0])) is working." : "\(working.count) agents are working."
            return Confirm(name: "group.close", wants: wants, line: line, verb: "Close") { done in done(window.closeGroupNow(id)) }
        case .projectRemove(let id):
            guard let project = model.projects.first(where: { $0.id == id }) else { return nil }
            let tabs = model.tabs(in: id), working = busy(tabs)
            // What the card says is what Remove may do: a tab opened, closed or started meanwhile stops it.
            let snapshot = RemoveSnapshot(id, in: model)
            let closing = tabs.isEmpty ? "No tabs are open" : tabs.count == 1 ? "Its tab closes, what runs in it stops"
                : "Its \(tabs.count) tabs close, what runs in them stops"
            var parts = [project.folder.map(shownFolder) ?? PartFinding.plain(project.path, limit: 60), closing]
            if !working.isEmpty { parts.append(working.count == 1 ? "\(name(working[0])) is working" : "\(working.count) agents are working") }
            if snapshot.servers > 0 { parts.append(snapshot.servers == 1 ? "a server runs" : "\(snapshot.servers) servers run") }
            parts.append("files stay on disk")
            let mod = context.mod
            return Confirm(name: "project.remove", wants: "wants to remove \(PartFinding.plain(project.name, limit: 40))",
                           line: parts.joined(separator: " · "), verb: "Remove") { done in
                let why = window.removeProjectNow(id, expecting: snapshot, mod: mod)
                if why == nil { removedAt[mod] = clockNow() } else { log(mod, "project.remove did not run: \(why ?? "")") }
                done(why == nil)
            }
        case .projectAddFolder(let folder):
            return Confirm(name: "project.add", wants: "wants to add a project", line: "\(shownFolder(folder)) · its powers there ask first",
                           verb: "Add") { done in addProject(folder, in: window, context: context, done: done) }
        case .windowClose:
            let working = busy(model.tabs)
            let serving = model.tabs.contains { !model.serverItems(for: $0.id).isEmpty }
            let line = !working.isEmpty ? (working.count == 1 ? "\(name(working[0])) is working." : "\(working.count) agents are working.")
                : serving ? "Servers run in it." : "Its tabs close."
            return Confirm(name: "window.close", wants: "wants to close this window", line: line, verb: "Close") { done in
                done(window.actions.perform(.windowClose))
            }
        default:
            return nil
        }
    }

    private static func asks(_ ask: Confirm, window: any ModActionWindow, context: ModEffectContext,
                             finished: @escaping @MainActor (ModEffectOutcome) -> Void) -> ModEffectOutcome {
        let mod = context.mod, name = ask.name
        let card = ModActionAsks.Ask(mod: mod, modName: PartFinding.plain(context.manifest.name, limit: 40), wants: ask.wants,
                                     line: ask.line, verb: ask.verb, window: window.modWindowID)
        if window.sheetIsUp {
            log(mod, "\(name) was not run: a sheet of Coral's is up in the window")
            return .refused("a sheet of Coral's is up")
        }
        let up = asks.ask(card, confirm: {
            // The mod may have gone, changed, paused or been turned off while the card was up.
            if let why = stillMay(context) {
                log(mod, "\(name) was not run: \(why)")
                return finished(.refused(why))
            }
            ask.run { ran in
                log(mod, ran ? "\(name) ran after the person said \(ask.verb)" : "\(name) did not run: what it names is gone")
                finished(ran ? .done : .refused("what it names is gone"))
            }
        }, cancel: {
            log(mod, "\(name) was not run: the card was cancelled")
            finished(.refused("the person said Cancel"))
        })
        guard up else { return .refused("another card is up") }
        log(mod, "\(name) asks the person first")
        return .done
    }

    /// `project.add` after the person said Add: the folder is looked up off the main thread, held to the same places
    /// once its links are followed, and added. A folder that is a project already opens, with no mark. A new one is
    /// marked as added by a view first (`PartBroker.markAddedByView`), so no mod's yes carries over to it; the mark
    /// goes again if the add fails.
    private static func addProject(_ folder: String, in window: any ModActionWindow, context: ModEffectContext,
                                   done: @escaping @MainActor (Bool) -> Void) {
        let timeout = folderTimeout
        Task { @MainActor in
            guard let real = await resolve(folder, timeout: timeout) else {
                log(context.mod, "project.add: the folder isn't there, or didn't answer in \(Int(timeout)) s")
                return done(false)
            }
            if let why = placeRefusal(real) {
                log(context.mod, "project.add: \(why)")
                return done(false)
            }
            if let existing = window.actions.workspace.projects.first(where: { $0.folder == real }) {
                return done(window.actions.perform(.projectSwitch(existing.id)))
            }
            let marked = !broker().isAddedByView(real)
            broker().markAddedByView(real)
            let added = window.actions.perform(.projectAddFolder(real))
            if !added, marked { broker().markAddedByView(real, false) }
            done(added)
        }
    }

    // MARK: Links and the clipboard (section 3.4)

    private static func openLink(_ url: String, context: ModEffectContext) -> ModEffectOutcome {
        guard let project = context.project, let folder = projectFolder(project) else { return .refused("the view shows no project with a folder") }
        switch broker().openLink(url, for: context.manifest, project: folder) {
        case .success: return .done
        case .failure(let refusal): return .refused(refusal.reason)
        }
    }

    /// `copy(text)`: only on a person's activation, at most 64 KB of plain text (lines and tabs, nothing that doesn't
    /// show), with Coral's toast naming the mod in the copy's window, so nothing swaps what the person pastes unseen.
    static func copy(_ text: String, context: ModEffectContext) -> ModEffectOutcome {
        guard !text.isEmpty, text.utf8.count <= copyBytes else { return .refused("copy takes 1 byte to \(copyBytes / 1024) KB of text") }
        if let bad = text.unicodeScalars.first(where: { scalar in
            scalar != "\n" && scalar != "\t" && [.control, .format].contains(scalar.properties.generalCategory)
        }) {
            return .refused("copy takes text that shows: U+\(String(bad.value, radix: 16, uppercase: true)) doesn't")
        }
        guard let key = context.window, let window = windows().first(where: { $0.modWindowID == key }) else {
            return .refused("the view is in no window now, so nothing would say what was copied")
        }
        guard canTake(1, for: context.mod) else { return .refused("more than \(rate) window actions in \(rateWindow.components.seconds) s") }
        take(1, for: context.mod)
        pasteboard(text)
        window.showModToast(Toast(text: copyToast(text, mod: context.manifest.name)), action: nil)
        log(context.mod, "copy ran: \(text.utf8.count) bytes")
        return .done
    }

    /// "Copied by Orrery: git checkout -b fix/login-redirect": whitespace collapsed, the first 40 characters of the
    /// first line, and "· 3 lines" when there are more.
    static func copyToast(_ text: String, mod: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        let first = (lines.first.map(String.init) ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let flat = PartFinding.plain(first, limit: copyBytes)
        let shown = flat.count > copyShown ? String(flat.prefix(copyShown)) + "…" : flat
        return "Copied by \(PartFinding.plain(mod, limit: 40)): \(shown)" + (lines.count > 1 ? " · \(lines.count) lines" : "")
    }
}

extension WorkspaceWindowController: ModActionWindow {
    var modWindowID: AnyHashable { AnyHashable(ObjectIdentifier(ui)) }
    var appearance: TerminalSettings.ThemeChoice { TerminalSettings.shared.theme }
    var colorTheme: LayoutLook.ThemeChoice? { TerminalSettings.shared.colorTheme }
    func showModToast(_ toast: Toast, action: (() -> Void)?) { ui.showToast(toast, action: action) }
    func layoutProblem(_ changes: [LayoutClicks.Change]) -> String? {
        guard PartsManager.shared.isAvailable else { return "this build changes no layout" }
        return ui.layoutProblem(changes)
    }
    func changeLayout(_ changes: [LayoutClicks.Change]) -> Bool {
        guard PartsManager.shared.isAvailable else { return false }
        return ui.changeLayout(changes)
    }
    func copyKind(_ copy: String) -> ModCopyKind {
        if ui.layout.noticeView.map(ui.noticePlace(of:))?.name == copy { return .notice }
        if ui.layout.menuView.map(ui.menuPlace(of:))?.name == copy { return .menu(open: openMenuTab(copy: copy) != nil) }
        if PaneHeader.place(ofCopy: copy) != nil { return .header }
        return .plain
    }
    func closeGroupNow(_ group: String) -> Bool {
        guard actions.workspace.group(group) != nil, window.attachedSheet == nil, starter.closing == nil else { return false }
        starter.closeAsked(actions.workspace.tabs(inGroup: group).map(\.id))
        actions.removeGroupIfEmpty(group)
        return true
    }
    func closeTabNow(_ tab: String) -> Bool {
        guard actions.workspace.tabs.contains(where: { $0.id == tab }), window.attachedSheet == nil, starter.closing == nil
        else { return false }
        starter.requestClose(tab)
        return true
    }
    func holdSettingsClicks() {
        guard let settings = SettingsWindowController.shared.settingsWindow else { return }
        settings.ignoresMouseEvents = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settings.ignoresMouseEvents = false }
    }
}
