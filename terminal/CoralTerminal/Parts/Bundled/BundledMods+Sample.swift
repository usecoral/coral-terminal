#if DEBUG
import CoralKit
import CoralParts
import Foundation

// MARK: The GitHub mod on sample data (I3, Debug, renders only)

extension BundledMods {
    /// The bundled mod's own sample files (`Resources/Mods/<id>/sample/`).
    static func sample(_ id: String, _ name: String) -> Data? {
        guard ids.contains(id), let url = folder?.appendingPathComponent("\(id)/sample/\(name)") else { return nil }
        return try? Data(contentsOf: url)
    }
}

extension WorkspaceWindowController {
    /// `-SampleGitHub failing|running|passed`: the GitHub mod's real `marks` and `sends`, run by the runner on its sample
    /// data (`sample/prs.json`, `sample/log-failed.txt`), never `gh`: the open project's agent tabs get the asked state
    /// on the first and the other states after it, and with `failing` the ask comes up on the first (only `showSample`,
    /// whose answers store nothing and send nothing). For screenshots against the Figma frames.
    func showSampleGitHub() {
        guard let kind = LaunchArgument.string("SampleGitHub"), ["failing", "running", "passed"].contains(kind),
              let prsData = BundledMods.sample("github", "prs.json"),
              case .object(let prs)? = try? JSONDecoder().decode(JSONValue.self, from: prsData),
              let source = try? BundledMods.read("github") else { return }
        let log = BundledMods.sample("github", "log-failed.txt").map { String(decoding: $0, as: UTF8.self) } ?? ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { [weak self] in
                guard let self else { return }
                let agents = self.model.tabs.filter(\.isAgent)
                let states = [kind] + ["running", "passed", "changes", "draft", "merged", "failing"].filter { $0 != kind }
                var byTab: [String: JSONValue] = [:], heads: [String: JSONValue] = [:]
                for (tab, state) in zip(agents, states) {
                    byTab[tab.id] = prs[state] ?? .array([])
                    // As Coral would read it: each sample tab is at its PR's head.
                    heads[tab.id] = .array([.string(Self.sampleHead)])
                }
                let data = JSONValue.object(["prs": .object(byTab), "heads": .object(heads), "login": .string("maya-dev")])
                Task { @MainActor in await self.deriveSample(source, data: data, log: log, agents: agents, ask: kind == "failing") }
            }
        }
    }

    /// The head commit every sample PR is at (`sample/prs.json`).
    static let sampleHead = "b0c7d60aa1f2c3d4e5f60718293a4b5c6d7e8f90"

    private func deriveSample(_ source: PartSource, data: JSONValue, log: String, agents: [TabItem], ask: Bool) async {
        let client = PartsManager.shared.client
        let name = "github-sample"
        let loaded = await client.load(part: name, entry: "\(name)/\(source.entryFile)", files: source.modules(as: name))
        guard loaded.status == .ok, let json = String(data: RunnerCoding.encode(data), encoding: .utf8) else { return }
        let reply = await client.derive(part: name, data: json)
        await client.unload(part: name)
        func value(_ text: String?) -> JSONValue? { text.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) } }
        let marks = ModMarks.marks(value(reply.marks)).byTab.compactMapValues { $0 }
        let project = agents.first?.projectID ?? "sample"
        TabMarks.shared.set(marks, mod: "github", project: project, name: ModSender.github.name, bundled: true)
        guard ask, let first = agents.first, let offer = ModMarks.sends(value(reply.sends)).byTab[first.id] ?? nil else { return }
        // Coral's excerpt of the sample log, as `ModSends` makes it from a fetched one.
        let excerpt = CILog.excerpt(log)
        let (masked, secrets) = ModSends.masked(ModMarks.log(excerpt.log))
        var ci = offer.ciFailure
        ci.step = excerpt.step
        guard case .success(let send) = AgentSendText.make(
            sender: .github, tab: first.id,
            body: .ciFailure(.init(pr: ci.pr, check: ci.check, step: ci.step, commit: ci.commit, job: ci.job, log: masked)),
            key: offer.key, label: "CI failure on PR #\(ci.pr)") else { return }
        actions.perform(.tabFocus(first.id))
        ui.setFace(.chat, for: first)
        ModSends.shared.showSample(.init(id: UUID(), mod: "github", project: project, folder: "", tab: first.id, send: send, ci: ci,
                                         offerKey: offer.key,
                                         trust: false, firstUse: LaunchArgument.string("SampleGitHubFirstUse") == "1",
                                         at: Date(), secrets: secrets, sample: true))
    }
}
#endif
