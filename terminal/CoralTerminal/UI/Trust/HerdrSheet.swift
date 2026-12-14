import AppKit
import CoralParts
import SwiftUI

/// Bring in from herdr (P8.8, Figma D17): the sheet's state, from what the person pasted to the card that answers it.
/// Nothing is fetched until Next; nothing of a herdr mod ever runs; a recipe is built only closed in a room, on the
/// person's Build it once the card has armed.
@MainActor @Observable
final class HerdrAsk: Identifiable {
    /// A row of the pick list (several things in one share).
    struct PickRow: Equatable, Identifiable {
        let id: String
        let title: String
        let detail: String
        /// "Use…", "Build…"; nil for a row that can't be chosen (a layout that didn't load, a mod with no recipe).
        let verb: String?
    }

    /// The recipe card (D17.3a).
    struct Recipe: Equatable {
        var title: String
        var line: String
        var text: String
        var credit: String
        /// The agents Coral can close in that are on this Mac, the person's own first.
        var agents: [AgentKind]
        /// A set built together (a layout's missing mods): each mod's title, in order. Empty for one mod.
        var mods: [String] = []
    }

    /// D18.2b: a herdr mod that can't run in Coral.
    struct CantRun: Equatable {
        var title: String
        var line: String
        /// Coral's words for why, one sentence.
        var why: String
        /// "Read its code" or "Show its folder"; nil when there is nowhere to read it.
        var codeWords: String?
    }

    /// The Add to Coral card (D17.3b).
    struct Adding: Equatable {
        var title: String
        var line: String
        var rows: [ModConsentRow]
        var cannot: [String]
        /// A set's mods that passed, each with its powers; empty for one mod (`rows` and `cannot` are its).
        var mods: [AddingMod] = []
        /// A set's mods that can't go in yet, each with why.
        var notReady: [NotReadyMod] = []
        /// A set's mods this tab already added: named, never added again.
        var alreadyAdded: [String] = []
    }

    struct AddingMod: Equatable, Identifiable {
        var id: String
        var title: String
        var rows: [ModConsentRow]
        var cannot: [String]
    }

    struct NotReadyMod: Equatable, Identifiable {
        /// Its folder in the room.
        var id: String
        var words: String
        var lines: [String]
    }

    enum Phase: Equatable {
        /// D17.1a: the field.
        case entry
        /// Several things: pick one.
        case pick(title: String, line: String, rows: [PickRow])
        case recipe(Recipe)
        /// Coral reads the mod's code and tries its drawing (P8.9 S5c).
        case reading(title: String, line: String)
        /// D18.1a: the mod's own code runs, held to what the card says.
        case run(HerdrRunCard)
        /// D17.3c: no agent Coral can close in is on this Mac.
        case noAgent(title: String, line: String)
        /// D18.2b (S6b): one herdr mod that can't run: why, and Build it from its recipe instead.
        case cantRun(CantRun)
        /// D17.4: nothing to bring in, or why not.
        case refused(title: String, words: String)
        /// Add to Coral: Coral copies what was made and runs its check.
        case checking(title: String, line: String)
        case adding(Adding)
        /// The check found what has to be fixed: a line each, for the agent in the tab.
        case unfixed(title: String, words: String, lines: [String], agent: String)
    }

    let id = UUID()
    var phase: Phase = .entry
    /// The field's text.
    var text: String
    /// One line under the field, after Next couldn't.
    var problem: String?
    /// Next was pressed and Coral is reading: three dots in Next, never a spinner over the card.
    var fetching = false
    /// The pick list's ringed row.
    var focus = 0
    /// The recipe card's "Read all N lines".
    var showAll = false
    var agent: AgentKind = .claudeCode
    var shown = false {
        didSet { if shown != oldValue { rearm() } }
    }
    var armedAt: Date?
    var inKeyWindow = true {
        didSet { if inKeyWindow != oldValue { rearm() } }
    }
    /// The card's coral button looks pressable (it is from `armedAt` + the arm delay).
    var armedShown = false
    /// Build it was pressed and the tab is opening: nothing answers again until it has (no second room).
    var building = false {
        didSet { if building != oldValue { rearm() } }
    }

    @ObservationIgnored var next: () -> Void = {}
    @ObservationIgnored var cancel: () -> Void = {}
    @ObservationIgnored var chooseFile: () -> Void = {}
    @ObservationIgnored var choose: (String) -> Void = { _ in }
    @ObservationIgnored var build: () -> Void = {}
    @ObservationIgnored var add: () -> Void = {}
    /// Run it: the mod's own code, with a yes in `chosen`.
    @ObservationIgnored var run: () -> Void = {}
    /// "Or build a Coral version": its recipe card.
    @ObservationIgnored var buildInstead: () -> Void = {}
    /// D18.2a's CAN'T RUN: Build it for one of a layout's mods, by its folder in the share.
    @ObservationIgnored var buildOne: (String) -> Void = { _ in }
    @ObservationIgnored var readCode: () -> Void = {}
    /// Which read of a mod's code this sheet waits for: an earlier one's answer is nobody's.
    @ObservationIgnored var readingID = UUID()
    /// Where a layout's read is, said under READING ITS CODE so a long read never looks stuck: "Fetching herdr's own
    /// mods from GitHub", then "Reading Spaces · 3 of 9". Nil before the first step.
    var readingStep: String?
    @ObservationIgnored var copyFindings: () -> Void = {}
    @ObservationIgnored var drop: (URL) -> Void = { _ in }
    /// The window closes under it: what it holds goes, and nothing else of the window is touched (no card comes back).
    @ObservationIgnored var windowClosing: () -> Void = {}
    @ObservationIgnored private var arming: Task<Void, Never>?

    /// `inKeyWindow`: whether the window it shows in has the keys now (never assumed).
    init(text: String = "", inKeyWindow: Bool = true) {
        self.text = text
        self.inKeyWindow = inKeyWindow
    }

    /// Whether the card's coral button asks to be armed first: Build it and Add say yes to something.
    var arms: Bool {
        switch phase {
        case .recipe, .adding, .run: true
        default: false
        }
    }

    /// Build it and Add answer only once they have been pressable, on screen, in the key window, for the consent
    /// card's arm delay.
    var canPress: Bool {
        if case .cantRun = phase { return !building }
        guard arms, !building, !noneChosen, let armedAt else { return false }
        return Date().timeIntervalSince(armedAt) >= ModConsent.shared.armDelay
    }

    func rearm() {
        arming?.cancel()
        armedShown = false
        armedAt = shown && arms && inKeyWindow && !building ? Date() : nil
        guard armedAt != nil else { return }
        let delay = ModConsent.shared.armDelay
        arming = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.canPress else { return }
            withAnimation(.easeOut(duration: 0.15)) { self.armedShown = true }
        }
    }

    /// Moves to `phase`, armed again from now.
    func show(_ phase: Phase) {
        self.phase = phase
        focus = 0
        showAll = false
        stop = nil
        unfolded = []
        someOnly = false
        ticked = []
        if case .run(let card) = phase, let first = card.places.first { ticked = [first.id] }
        rearm()
    }

    // MARK: D18.1's chooser

    /// "Some" is picked: the yes covers `ticked` alone.
    private(set) var someOnly = false
    /// Real folders. The open project is ticked first.
    private(set) var ticked: Set<String> = []
    /// What the person unfolded: "rows", "off", "places".
    private(set) var unfolded: Set<String> = []

    /// The projects the yes covers, in the card's order.
    var chosen: [String] {
        guard case .run(let card) = phase, card.asksWhere else { return [] }
        return card.places.map(\.id).filter { !someOnly || ticked.contains($0) }
    }

    /// Some with nothing ticked: there is no yes to give.
    var noneChosen: Bool {
        guard case .run(let card) = phase else { return false }
        return card.asksWhere && chosen.isEmpty
    }

    /// Whatever changes what the yes means starts the wait over.
    func chooseSome(_ some: Bool) {
        guard case .run(let card) = phase, card.asksWhere, someOnly != some else { return }
        withAnimation(.easeOut(duration: 0.16)) { someOnly = some }
        keepRing()
        rearm()
    }

    func tick(_ place: String) {
        guard case .run(let card) = phase, card.places.contains(where: { $0.id == place }) else { return }
        if ticked.remove(place) == nil { ticked.insert(place) }
        rearm()
    }

    func unfold(_ what: String) {
        withAnimation(.easeOut(duration: 0.18)) { _ = unfolded.insert(what) }
        keepRing()
        rearm()
    }

    /// A ring on something that went is on the yes again: ↵ never acts on what isn't there.
    private func keepRing() {
        if !stops.contains(stop) { stop = nil }
    }

    func shownPlaces(_ card: HerdrRunCard) -> [HerdrRunCard.Place] {
        unfolded.contains("places") ? card.places : Array(card.places.prefix(HerdrRunCard.placesShown))
    }

    /// The keyboard's ring on the recipe and Add cards: "readAll", "agent", "notNow"; nil is the coral button.
    var stop: String?

    /// Where Tab goes on this card, in reading order; nil is the coral button.
    var stops: [String?] {
        switch phase {
        case .recipe(let recipe):
            var stops: [String?] = []
            if !showAll, HerdrBringIn.lineCount(recipe.text) > HerdrBringIn.firstLines(recipe.text).count { stops.append("readAll") }
            if recipe.agents.count > 1 { stops.append("agent") }
            return stops + ["notNow", nil]
        case .adding: return ["notNow", nil]
        case .run(let card):
            var stops: [String?] = []
            // In the order drawn: a set's groups, then OFF IN CORAL, then CAN'T RUN.
            if card.isSet {
                for group in card.groups where !group.rows.isEmpty && !card.groupsOpen && !unfolded.contains("group:" + group.id) {
                    stops.append("more:group:" + group.id)
                }
            } else if card.rows.count > HerdrRunCard.rowsShown, !unfolded.contains("rows") {
                stops.append("more:rows")
            }
            if card.off.count > HerdrRunCard.offShown, !unfolded.contains("off") { stops.append("more:off") }
            if card.canBuild, !card.off.isEmpty { stops.append("build") }
            for row in card.cantRun where row.canBuild { stops.append("build:" + row.id) }
            if card.asksWhere {
                stops.append("where")
                if someOnly {
                    stops += shownPlaces(card).map { "place:" + $0.id }
                    if card.places.count > shownPlaces(card).count { stops.append("more:places") }
                }
            }
            if card.code != nil { stops.append("readCode") }
            return stops + ["notNow", nil]
        case .cantRun(let card):
            return (card.codeWords == nil ? [] : ["readCode"]) + ["notNow", nil]
        default: return [nil]
        }
    }

    func moveStop(_ step: Int) {
        let stops = stops
        let index = stops.firstIndex(of: stop) ?? stops.count - 1
        withAnimation(Motion.hover) { stop = stops[(index + step + stops.count) % stops.count] }
        rearm()
    }

    /// ↵ on the recipe or Add card: what has the ring. The yes answers only once armed; before, the wait starts over.
    func pressStop() {
        switch stop {
        case "readAll"?:
            withAnimation(Motion.standard) { showAll = true }
            stop = nil
        case "agent"?:
            if case .recipe(let recipe) = phase, let index = recipe.agents.firstIndex(of: agent) {
                agent = recipe.agents[(index + 1) % recipe.agents.count]
            }
            rearm()
        case "notNow"?:
            cancel()
        case "build"?: buildInstead()
        case let build? where build.hasPrefix("build:"): buildOne(String(build.dropFirst("build:".count)))
        case "readCode"?:
            readCode()
            rearm()
        case "where"?: chooseSome(!someOnly)
        case let stop? where stop.hasPrefix("place:"): tick(String(stop.dropFirst("place:".count)))
        case let more? where more.hasPrefix("more:"):
            unfold(String(more.dropFirst("more:".count)))
            stop = nil
        default:
            guard canPress else { return rearm() }
            switch phase {
            case .recipe: build()
            case .run: run()
            // Build it here only opens the recipe card, which asks for its own yes.
            case .cantRun: buildInstead()
            default: add()
            }
        }
    }

    var choosable: [PickRow] {
        if case .pick(_, _, let rows) = phase { return rows.filter { $0.verb != nil } }
        return []
    }

    func moveFocus(_ step: Int) {
        let count = choosable.count
        guard count > 0 else { return }
        withAnimation(Motion.hover) { focus = (focus + step + count) % count }
    }

    /// ↵ on the pick list: the ringed row.
    func chooseFocused() {
        let rows = choosable
        guard rows.indices.contains(focus) else { return }
        choose(rows[focus].id)
    }

    var title: String {
        switch phase {
        case .entry: HerdrBringIn.title
        case .pick(let title, _, _), .noAgent(let title, _), .refused(let title, _), .checking(let title, _),
             .reading(let title, _), .unfixed(let title, _, _, _): title
        case .run(let card): card.title
        case .cantRun(let card): card.title
        case .recipe(let recipe): HerdrBringIn.recipeTitle(recipe.title, count: recipe.mods.count)
        case .adding(let adding): adding.title
        }
    }
}

/// The sheet and its cards (Figma D17.1a, D17.3a, D17.3c, D17.4, D17.3b's Add): Coral's own card in the trust layer,
/// in the D16.8 install card's look.
struct HerdrSheet: View {
    @Bindable var ask: HerdrAsk
    @FocusState private var fieldFocused: Bool
    @State private var dropping = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            content
            footer
        }
        .padding(22)
        .frame(width: width, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(dropping ? Theme.coral.opacity(0.7) : Theme.popoverHairline,
                                                                lineWidth: dropping ? 2 : 1))
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard case .entry = ask.phase, let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in ask.drop(url) }
            }
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(ask.title)
        .onAppear {
            ask.shown = true
            fieldFocused = true
            announce()
        }
        .onDisappear { ask.shown = false }
        .onChange(of: ask.phase) {
            announce()
            if case .entry = ask.phase { fieldFocused = true }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.18), value: ask.phase)
        .animation(Motion.hover, value: dropping)
    }

    private var width: CGFloat {
        switch ask.phase {
        case .entry, .refused, .noAgent: 480
        case .run, .cantRun: 474
        default: 540
        }
    }

    private func announce() {
        let words: String = switch ask.phase {
        case .entry: "\(HerdrBringIn.title). \(HerdrBringIn.line)"
        case .pick(let title, let line, let rows): "\(title). \(line). \(rows.count) things."
        case .recipe(let recipe):
            "\(ask.title) \(recipe.line). \(recipe.mods.isEmpty ? "" : recipe.mods.joined(separator: ", ") + ". ")It works closed in its own new folder."
        case .noAgent(let title, let line), .refused(let title, let line), .checking(let title, let line),
             .reading(let title, let line): "\(title). \(line)"
        case .run(let card): card.spoken
        case .cantRun(let card): "\(card.title). \(card.line). Why: \(card.why) Instead: \(HerdrBringIn.instead). \(HerdrBringIn.insteadDetail)."
        case .adding(let adding) where !adding.mods.isEmpty:
            "\(adding.title) \(adding.line). " + adding.mods.map { "\($0.title): \($0.rows.isEmpty ? "draws its view" : $0.rows.map(\.text).joined(separator: ", "))" }
                .joined(separator: ". ") + (adding.notReady.isEmpty ? "" : ". Not added: \(adding.notReady.map(\.id).joined(separator: ", ")).")
        case .adding(let adding): "\(adding.title) \(adding.line). \(adding.rows.map(\.text).joined(separator: ", "))"
        case .unfixed(let title, let words, let lines, _): "\(title). \(words). \(lines.count) to fix."
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ask.title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let line {
                Text(line)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var line: String? {
        switch ask.phase {
        case .entry: HerdrBringIn.line
        case .pick(_, let line, _), .noAgent(_, let line), .checking(_, let line), .reading(_, let line): line
        case .run(let card): card.line
        case .cantRun(let card): card.line
        case .recipe(let recipe): recipe.line
        case .adding(let adding): adding.line
        case .refused(_, let words): words
        case .unfixed(_, let words, _, _): words
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch ask.phase {
        case .entry: entry
        case .pick(_, _, let rows): pick(rows)
        case .recipe(let recipe): recipeCard(recipe)
        case .noAgent, .refused: EmptyView()
        case .run(let card): HerdrRunBoxes(ask: ask, card: card)
        case .cantRun(let card):
            VStack(alignment: .leading, spacing: 14) {
                ShareBox(title: "WHY", tone: .plain) {
                    Text(card.why)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ShareBox(title: "INSTEAD", tone: .done) {
                    ShareCheck(text: HerdrBringIn.instead, detail: nil)
                    Text(HerdrBringIn.insteadDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.leading, 23)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .reading:
            ShareBox(title: "READING ITS CODE", tone: .plain) {
                Text("Coral lists what it would run, then tries its drawing with no powers.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text(ask.readingStep ?? "Starting\u{2026}")
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.2), value: ask.readingStep)
                }
                .padding(.top, 4)
                .accessibilityElement(children: .combine)
            }
        case .checking:
            ShareBox(title: "CHECKING", tone: .plain) {
                Text("Copying what was made and running Coral's check. Nothing of it runs here.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .adding(let adding): addingCard(adding)
        case .unfixed(_, _, let lines, _):
            ShareBox(title: "FIX FIRST", tone: .fix) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(TypeScale.mono(12))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(HerdrBringIn.placeholder, text: $ask.text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .focused($fieldFocused)
                .onSubmit { ask.next() }
                .onChange(of: ask.text) { _, _ in ask.problem = nil }
                .disabled(ask.fetching)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.overlay(0.06), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(ask.problem != nil ? Theme.failure.opacity(0.7)
                        : fieldFocused ? Theme.coral.opacity(0.7) : Theme.hairline(0.1), lineWidth: 1))
                .accessibilityLabel("GitHub link, folder or file")
            if let problem = ask.problem {
                Text(problem)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.failure)
                    .lineLimit(2)
                    .transition(.opacity)
            }
            // While Coral reads, the spinner takes the drop line's place: same height, so nothing below moves.
            ZStack(alignment: .leading) {
                if ask.fetching {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Text(readingWords)
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .transition(.opacity)
                    .accessibilityElement(children: .combine)
                } else {
                    HStack(spacing: 6) {
                        Text("or drop it here, or")
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textSecondary)
                        Button("Choose a file or folder…") { ask.chooseFile() }
                            .buttonStyle(.plain)
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.coralText)
                            .tip("⌘O")
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: ask.fetching)
            VStack(alignment: .leading, spacing: 4) {
                Text(HerdrBringIn.layoutNote)
                Text(HerdrBringIn.modNote)
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
            .accessibilityElement(children: .combine)
        }
        .animation(Motion.hover, value: ask.problem)
    }

    private func pick(_ rows: [HerdrAsk.PickRow]) -> some View {
        let choosable = ask.choosable
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(rows) { row in
                let index = choosable.firstIndex { $0.id == row.id }
                let ringed = index == ask.focus
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(row.verb == nil ? Theme.textSecondary : Theme.textPrimary)
                            .lineLimit(1)
                        Text(row.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    if let verb = row.verb {
                        CTButton(verb) { ask.choose(row.id) }
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(ringed ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 8))
                .overlay {
                    if ringed { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral.opacity(0.6), lineWidth: 1.5) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(row.title), \(row.detail)")
                .accessibilityAddTraits(row.verb == nil ? [] : .isButton)
                .accessibilityAction { if row.verb != nil { ask.choose(row.id) } }
            }
        }
        .padding(4)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
    }

    private func recipeCard(_ recipe: HerdrAsk.Recipe) -> some View {
        let lines = HerdrBringIn.firstLines(recipe.text)
        let count = HerdrBringIn.lineCount(recipe.text)
        return VStack(alignment: .leading, spacing: 10) {
            ShareBox(title: "YOUR AGENT READS", tone: .plain) {
                if ask.showAll {
                    ScrollView {
                        Text(recipe.text)
                            .font(TypeScale.mono(12))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 220)
                    .accessibilityLabel("The recipe")
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(TypeScale.mono(12))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                        }
                    }
                    if count > lines.count {
                        Button("Read all \(count) lines") { withAnimation(Motion.standard) { ask.showAll = true } }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                            .padding(.horizontal, 3)
                            .overlay { ring(ask.stop == "readAll") }
                            .help("⌘L")
                    }
                }
            }
            if !recipe.mods.isEmpty {
                ShareBox(title: "IT BUILDS · \(recipe.mods.count)", tone: .plain) {
                    ForEach(Array(recipe.mods.enumerated()), id: \.offset) { _, title in
                        Text(title)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ShareBox(title: "IT WORKS CLOSED IN", tone: .done) {
                ShareCheck(text: recipe.mods.isEmpty ? HerdrBringIn.closedIn.yes : HerdrBringIn.closedInSet)
                ForEach(HerdrBringIn.closedIn.no, id: \.self) { words in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                        Text(words).font(.system(size: 13.5)).foregroundStyle(Theme.textPrimary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Not \(words.lowercased())")
                }
            }
            HStack(spacing: 8) {
                Text("In a new tab with")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                Menu {
                    ForEach(recipe.agents, id: \.self) { kind in
                        Button(kind.displayName) {
                            ask.agent = kind
                            ask.rearm()
                        }
                    }
                } label: {
                    Text(ask.agent.displayName)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 3)
                .overlay { ring(ask.stop == "agent") }
                .accessibilityHint("Return picks the next one")
                .disabled(recipe.agents.count < 2)
                .accessibilityLabel("Agent, \(ask.agent.displayName)")
            }
        }
    }

    @ViewBuilder
    private func addingCard(_ adding: HerdrAsk.Adding) -> some View {
        if adding.mods.isEmpty {
            oneAdding(adding)
        } else {
            // A set: every mod's powers on the one card, scrolling when they don't fit, the ones not added named last.
            ViewThatFits(in: .vertical) {
                setAdding(adding)
                ScrollView { setAdding(adding) }
                    .scrollIndicators(.visible)
            }
            .frame(maxHeight: 400)
        }
    }

    private func setAdding(_ adding: HerdrAsk.Adding) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(adding.mods) { mod in
                ShareBox(title: mod.title.uppercased(), tone: .done) {
                    if mod.rows.isEmpty {
                        ShareCheck(text: "Draw its view. Nothing more.")
                    } else {
                        ForEach(mod.rows) { row in
                            ShareCheck(text: row.text, mono: row.isCommand, detail: row.detail, warning: row.warning)
                        }
                    }
                    ForEach(mod.cannot, id: \.self) { words in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                            Text(words).font(.system(size: 13.5)).foregroundStyle(Theme.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Can't: \(words)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(mod.title)
            }
            if !adding.alreadyAdded.isEmpty {
                ShareBox(title: "ALREADY ADDED · \(adding.alreadyAdded.count)", tone: .plain) {
                    Text(adding.alreadyAdded.map { "mods/\($0)" }.joined(separator: ", "))
                        .font(TypeScale.mono(12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if !adding.notReady.isEmpty {
                ShareBox(title: "NOT ADDED · \(adding.notReady.count)", tone: .fix) {
                    ForEach(adding.notReady) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("mods/\(item.id) · \(item.words)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(Array(item.lines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(TypeScale.mono(12))
                                    .foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func oneAdding(_ adding: HerdrAsk.Adding) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ShareBox(title: "IT CAN", tone: .done) {
                if adding.rows.isEmpty {
                    ShareCheck(text: "Draw its view. Nothing more.")
                } else {
                    ForEach(adding.rows) { row in
                        ShareCheck(text: row.text, mono: row.isCommand, detail: row.detail, warning: row.warning)
                    }
                }
            }
            if !adding.cannot.isEmpty {
                ShareBox(title: "IT CAN'T", tone: .plain) {
                    ForEach(adding.cannot, id: \.self) { words in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                            Text(words).font(.system(size: 13.5)).foregroundStyle(Theme.textPrimary)
                        }
                    }
                }
            }
        }
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 8) {
            if case .recipe(let recipe) = ask.phase {
                Text(recipe.credit)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            if case .cantRun(let card) = ask.phase, let words = card.codeWords {
                Button(words) { ask.readCode() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.coralText)
                    .padding(.horizontal, 3)
                    .overlay { ring(ask.stop == "readCode") }
            }
            if case .run(let card) = ask.phase, card.code != nil {
                Button(card.codeWords) { ask.readCode() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.coralText)
                    .padding(.horizontal, 3)
                    .overlay { ring(ask.stop == "readCode") }
            }
            Spacer(minLength: 8)
            switch ask.phase {
            case .entry:
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain, focused: false, action: ask.cancel)
                nextButton
            case .pick:
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain, focused: false, action: ask.cancel)
            case .recipe(let recipe):
                let verb = recipe.mods.isEmpty ? "Build it" : "Build them"
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: ask.stop == "notNow", action: ask.cancel)
                SheetChoiceButton(title: ask.building ? "\(verb) ···" : verb, key: "↵", style: .coral, focused: ask.stop == nil,
                                  action: ask.build)
                    .opacity(ask.armedShown && !ask.building ? 1 : 0.55)
            case .adding:
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: ask.stop == "notNow", action: ask.cancel)
                SheetChoiceButton(title: "Add", key: "↵", style: .coral, focused: ask.stop == nil, action: ask.add)
                    .opacity(ask.armedShown ? 1 : 0.55)
            case .run(let card):
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: ask.stop == "notNow", action: ask.cancel)
                SheetChoiceButton(title: ask.building ? "\(card.button) ···" : card.button, key: "↵", style: .coral, focused: ask.stop == nil, action: ask.run)
                    .opacity(ask.armedShown && !ask.building && !ask.noneChosen ? 1 : 0.55)
            case .cantRun:
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: ask.stop == "notNow", action: ask.cancel)
                SheetChoiceButton(title: "Build it", key: "↵", style: .coral, focused: ask.stop == nil, action: ask.buildInstead)
            case .checking, .reading:
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain, focused: false, action: ask.cancel)
            case .noAgent:
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: true, action: ask.cancel)
            case .refused:
                SheetChoiceButton(title: "OK", key: "↵", style: .coral, focused: true, action: ask.cancel)
            case .unfixed(_, _, _, let agent):
                SheetChoiceButton(title: "Close", key: "esc", style: .plain, focused: false, action: ask.cancel)
                SheetChoiceButton(title: "Copy for \(agent)", key: "↵", style: .coral, focused: true, action: ask.copyFindings)
            }
        }
    }

    @ViewBuilder
    private func ring(_ on: Bool) -> some View {
        if on { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5) }
    }

    /// The spinner's words: where Coral is reading from.
    private var readingWords: String {
        if case .github? = HerdrShare.input(ask.text) { return "Reading from GitHub…" }
        return "Reading…"
    }

    /// Next, with three dots inside while Coral reads: the card stays as it is.
    private var nextButton: some View {
        SheetChoiceButton(title: ask.fetching ? "Next ···" : "Next", key: "↵", style: .coral, focused: true) {
            if !ask.fetching { ask.next() }
        }
        .contentTransition(.opacity)
        .accessibilityLabel(ask.fetching ? "Reading" : "Next")
    }
}

/// D18.1a's three boxes: what it will do, what is off, what the yes covers. Everything but the mod's name and the
/// commands is Coral's words. The boxes scroll together when a short window can't hold them; the buttons stay.
private struct HerdrRunBoxes: View {
    @Bindable var ask: HerdrAsk
    let card: HerdrRunCard
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .vertical) {
            boxes
            ScrollViewReader { reader in
                ScrollView { boxes }
                    .scrollIndicators(.visible)
                    // What was just opened or ringed is never out of sight.
                    .onChange(of: ask.someOnly) { _, some in if some { show("covers", reader, .bottom) } }
                    .onChange(of: ask.stop) { _, stop in if let stop { show(stop, reader, nil) } }
                    .onAppear { if ask.someOnly { reader.scrollTo("covers", anchor: .bottom) } }
            }
        }
        .frame(maxHeight: 530)
    }

    private func show(_ id: String, _ reader: ScrollViewProxy, _ anchor: UnitPoint?) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { reader.scrollTo(id, anchor: anchor) }
    }

    private var boxes: some View {
        VStack(alignment: .leading, spacing: 14) {
            if card.isSet { runAsInHerdr } else { itWill }
            if !card.off.isEmpty { offBox }
            if !card.cantRun.isEmpty { cantBox }
            covers.id("covers")
        }
    }

    private var itWill: some View {
        ShareBox(title: "IT WILL", tone: .done) {
            if card.sees { ShareCheck(text: HerdrRunCard.seesText, detail: HerdrRunCard.seesDetail) }
            if card.rows.isEmpty, !card.sees { ShareCheck(text: "Draw its view. Nothing more.") }
            ForEach(ask.unfolded.contains("rows") ? card.rows : Array(card.rows.prefix(HerdrRunCard.rowsShown))) { row in
                ShareCheck(text: row.text, mono: true, detail: row.detail, warning: row.warning)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([row.spoken, row.detail, row.warning].compactMap { $0 }.joined(separator: ", "))
            }
            more("rows", card.rows.count - HerdrRunCard.rowsShown, "more commands")
            if !card.rows.isEmpty {
                quiet("In the project's own folder. Read from its code before anything runs; held to exactly this.")
            }
        }
    }

    /// D18.2a's first box: the layout's mods by what they run; › opens a group's exact commands, as D18.1a's IT WILL.
    private var runAsInHerdr: some View {
        ShareBox(title: "RUN AS IN HERDR · \(card.runCount)", tone: .done) {
            ForEach(card.groups) { group in
                let open = card.groupsOpen || ask.unfolded.contains("group:" + group.id)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        ShareCheck(text: group.names, detail: nil)
                        if !group.rows.isEmpty, !open {
                            link("›", stop: "more:group:" + group.id) { ask.unfold("group:" + group.id) }
                                .accessibilityLabel("Show the commands")
                        }
                    }
                    Text(group.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.leading, 23)
                        .fixedSize(horizontal: false, vertical: true)
                    if open {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(group.rows) { row in
                                ShareCheck(text: row.text, mono: true, detail: row.detail, warning: row.warning)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel([row.spoken, row.detail, row.warning].compactMap { $0 }.joined(separator: ", "))
                            }
                        }
                        .padding(.leading, 23)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
                .accessibilityElement(children: .contain)
            }
            if !card.rows.isEmpty {
                quiet("In each project's own folder. Read from their code before anything runs; held to exactly this.")
            }
        }
    }

    /// D18.2a's CAN'T RUN: a mod that can't work without what Coral refuses, with Build it where the share has its recipe.
    private var cantBox: some View {
        ShareBox(title: "CAN'T RUN · \(card.cantRun.count)", tone: .plain) {
            ForEach(card.cantRun) { row in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                    Text("\(HerdrRunCard.quoted(row.title)): \(row.why)")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if row.canBuild { link("Build it ›", stop: "build:" + row.id) { ask.buildOne(row.id) } }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var offBox: some View {
        ShareBox(title: "OFF IN CORAL · \(card.off.count)", tone: .plain) {
            ForEach(ask.unfolded.contains("off") ? card.off : Array(card.off.prefix(HerdrRunCard.offShown))) { row in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.what).font(.system(size: 13.5)).foregroundStyle(Theme.textPrimary)
                        Text(row.why).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            more("off", card.off.count - HerdrRunCard.offShown, "more")
            if card.canBuild { link("Or build a Coral version ›", stop: "build") { ask.buildInstead() } }
        }
    }

    private var covers: some View {
        ShareBox(title: "YOUR YES COVERS", tone: .plain) {
            Text(card.sentence)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if card.asksWhere {
                chooser
                if ask.someOnly { places.transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))) }
                quiet(ask.someOnly ? "Any other project asks once." : "A new project asks once.")
            } else if !card.rows.isEmpty {
                quiet("Each project asks once.")
            }
        }
    }

    /// A radio group of two: ← → with the keyboard, the pill slides 160 ms.
    private var chooser: some View {
        HStack(spacing: 2) {
            segment("All projects · \(card.places.count)", on: !ask.someOnly) { ask.chooseSome(false) }
            segment(ask.someOnly ? "Some · \(ask.ticked.count)" : "Some…", on: ask.someOnly) { ask.chooseSome(true) }
        }
        .padding(2)
        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 8))
        .overlay { if ask.stop == "where" { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5) } }
        .id("where")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Where it may run")
    }

    private func segment(_ title: String, on: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            Text(title)
                .font(.system(size: 12.5, weight: on ? .medium : .regular))
                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background {
            if on {
                let shape = RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.1))
                if reduceMotion { shape } else { shape.matchedGeometryEffect(id: "pill", in: pill) }
            }
        }
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ask.shownPlaces(card)) { place in
                let on = ask.ticked.contains(place.id)
                Button { ask.tick(place.id) } label: {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(on ? Theme.coral : .clear)
                            .strokeBorder(on ? .clear : Theme.textSecondary, lineWidth: 1)
                            .frame(width: 15, height: 15)
                            .overlay { if on { Text("✓").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.onCoral) } }
                        Text(place.name).font(.system(size: 13)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 3)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .overlay { ring("place:" + place.id) }
                .id("place:" + place.id)
                .help(place.id)
                .accessibilityLabel(place.name)
                .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
            }
            more("places", card.places.count - HerdrRunCard.placesShown, "more")
        }
        .padding(.top, 2)
    }

    @ViewBuilder private func more(_ what: String, _ count: Int, _ words: String) -> some View {
        if count > 0, !ask.unfolded.contains(what) {
            link("and \(count) \(words) ›", stop: "more:" + what) { ask.unfold(what) }
        }
    }

    private func link(_ words: String, stop: String, action: @escaping () -> Void) -> some View {
        Button(words, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(Theme.coralText)
            .padding(.horizontal, 3)
            .overlay { ring(stop) }
            .id(stop)
    }

    @ViewBuilder private func ring(_ stop: String) -> some View {
        if ask.stop == stop { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5) }
    }

    private func quiet(_ words: String) -> some View {
        Text(words)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
