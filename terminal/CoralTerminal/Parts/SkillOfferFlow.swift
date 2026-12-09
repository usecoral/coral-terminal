import CoralParts
import Foundation
import Observation

/// The one-time offer to add Coral's skill to each agent (plan P3.3, docs/36 §13.2, Figma W7), and the keeping of
/// those files afterwards. The card comes once, after a request went out through a way in and a change loaded after
/// it; an answer of either kind ends it for good. Nothing here writes into an agent's folder but `add`, which only
/// the card's own button calls, and `refreshOnStart`, which only rewrites files that are already Coral's.
///
/// One for the app, since the answer is the person's and not a window's. Tests make their own with a temp home.
@MainActor @Observable
final class SkillOfferFlow {
    static let shared = SkillOfferFlow(home: FileManager.default.homeDirectoryForCurrentUser,
                                       data: AgentGuard.appSupportFolder,
                                       text: {
                                           let host = PartFiles.guideHost(for: PartsManager.shared.folder)
                                           return PartGuide.skill(folder: host.folder, command: host.command,
                                                                  namesFolder: host.namesFolder)
                                       },
                                       available: { PartsManager.shared.isAvailable })

    /// The agents the card lists while it shows; nil: no card.
    private(set) var offered: [AgentSkills.Place]?

    @ObservationIgnored private let home: URL
    @ObservationIgnored private let data: URL
    /// The skill as this build writes it.
    @ObservationIgnored private let text: @MainActor () -> String
    /// Whether this build shows any of it (`PartsManager.isAvailable`).
    @ObservationIgnored private let available: @MainActor () -> Bool

    init(home: URL, data: URL, text: @escaping @MainActor () -> String, available: @escaping @MainActor () -> Bool) {
        self.home = home
        self.data = data
        self.text = text
        self.available = available
    }

    private var offerURL: URL { AgentSkills.offerURL(in: data) }
    private var printsURL: URL { AgentSkills.printsURL(in: data) }

    /// Where the offer stands, read from its file once: a view loads on every save an agent makes, and none of
    /// those should cost a read.
    @ObservationIgnored private var kept: AgentSkills.Offer?
    private var offer: AgentSkills.Offer {
        get {
            if let kept { return kept }
            var read = AgentSkills.Offer.load(offerURL)
            // A note that is there but can't be read (it is only ever written with a request in it) counts as
            // answered: a damaged file must not bring the card back after a "Not now".
            if read == AgentSkills.Offer(), FileManager.default.fileExists(atPath: offerURL.path) { read.answer = .notNow }
            kept = read
            return read
        }
        set {
            kept = newValue
            try? newValue.save(offerURL)
        }
    }
    @ObservationIgnored private var refreshed = false
    /// The last look found no agent to list (all have Coral's file, or their own): not looked at again this launch,
    /// so a save an agent makes costs nothing here.
    @ObservationIgnored private var nothingToOffer = false

    /// A request went into an agent's tab (the box's send, or the pane's Fix).
    func requestSent() {
        guard available(), offer.answer == nil, !offer.requestSent else { return }
        offer.noteRequestSent()
    }

    /// A view loaded a change. Once that follows a request, the card comes, listing the agents found here whose
    /// skills folder has no file of Coral's yet (or an older one). With none to list there is nothing to ask.
    func changeLoaded() {
        guard available(), offered == nil, !nothingToOffer, offer.answer == nil, offer.requestSent else { return }
        if !offer.changeLoaded { offer.noteChangeLoaded() }
        let places = states().filter { $0.state == .missing || $0.state == .outdated }.map(\.place)
        if places.isEmpty { nothingToOffer = true } else { offered = places }
    }

    // MARK: Settings › Agents

    /// The agents found on this Mac and what is in each one's skills folder now.
    func states() -> [(place: AgentSkills.Place, state: AgentSkills.State)] {
        guard available() else { return [] }
        let prints = AgentSkills.Fingerprints.load(printsURL)
        let skill = text()
        return AgentSkills.places(home: home).map { ($0, AgentSkills.state(of: $0, text: skill, prints: prints)) }
    }

    /// A switch in Settings › Agents: on adds Coral's file, off takes away only Coral's own unedited one.
    @discardableResult
    func turn(_ on: Bool, for place: AgentSkills.Place) -> AgentSkills.Outcome {
        guard available() else { return .unchanged }
        var prints = AgentSkills.Fingerprints.load(printsURL)
        let outcome = on ? AgentSkills.add(place, text: text(), prints: &prints)
                         : AgentSkills.remove(place, text: text(), prints: &prints)
        try? prints.save(printsURL)
        // Something may be there to offer again, or nothing any more.
        nothingToOffer = false
        return outcome
    }

    /// The card's Add: the skill goes to each ticked agent, and the offer is answered. What happened where, for the
    /// line the window shows.
    @discardableResult
    func add(_ places: [AgentSkills.Place]) -> [AgentSkills.Agent: AgentSkills.Outcome] {
        guard available(), offered != nil else { return [:] }
        var prints = AgentSkills.Fingerprints.load(printsURL)
        let skill = text()
        var outcomes: [AgentSkills.Agent: AgentSkills.Outcome] = [:]
        // Only places the card listed: nothing is written where the person wasn't shown the path.
        for place in places where offered?.contains(place) == true {
            outcomes[place.agent] = AgentSkills.add(place, text: skill, prints: &prints)
        }
        try? prints.save(printsURL)
        answer(.added)
        return outcomes
    }

    /// The card's Not now: it never asks again by itself. The switches in Settings › Agents stay.
    func notNow() {
        guard offered != nil else { return }
        answer(.notNow)
    }

    private func answer(_ answer: AgentSkills.Offer.Answer) {
        offer.answer = answer
        offered = nil
    }

    /// On start: Coral's own files that name another build's command are written again. None is added, and a file
    /// the person edited is left as it is.
    func refreshOnStart() {
        // Once a launch, whichever window comes first.
        guard available(), !refreshed else { return }
        refreshed = true
        var prints = AgentSkills.Fingerprints.load(printsURL)
        guard !prints.written.isEmpty else { return }
        let before = prints
        AgentSkills.refresh(AgentSkills.places(home: home), text: text(), prints: &prints)
        if prints != before { try? prints.save(printsURL) }
    }

    /// The line the window shows after Add: who got it, and who didn't.
    static func summary(_ outcomes: [AgentSkills.Agent: AgentSkills.Outcome]) -> String {
        let order = AgentSkills.Agent.allCases.filter { outcomes[$0] != nil }
        let added = order.filter { outcomes[$0] == .written || outcomes[$0] == .unchanged }.map(\.name)
        let missed = order.filter { outcomes[$0] != .written && outcomes[$0] != .unchanged }.map(\.name)
        var line = added.isEmpty ? "" : "Added for \(list(added))."
        if !missed.isEmpty { line += (line.isEmpty ? "" : " ") + "Couldn't add for \(list(missed))." }
        return line.isEmpty ? "Nothing was added." : line
    }

    private static func list(_ names: [String]) -> String {
        ListFormatter.localizedString(byJoining: names)
    }

    #if DEBUG
    /// `-SampleSkillOffer 1`: the card with the agents found here, for renders. Its buttons work as the real ones do.
    func showSample() {
        guard available() else { return }
        let places = AgentSkills.places(home: home)
        if !places.isEmpty { offered = places }
    }
    #endif
}
