import AppKit
import TerminalKit

// The preview's tools for the tab's own agent (T5.21, Figma LP12 and LP13). Only the tab's agent reaches its own
// preview; the first use in a project waits for the person's yes, kept like starting agents (`agent_grant`); Stop and
// Take over on the bar refuse it until its turn ends. Clicks and typing are DOM events in the page, never real input.
extension AgentActs {
    static let previewPower = "preview.use"
    /// How long the yes card waits for the person.
    static let previewAskDeadline: TimeInterval = 120

    func previewAct(_ act: Act, controller: WorkspaceWindowController, caller: TabItem) {
        let args = act.relay.args
        guard caller.isAgent else { return act.answer(.notFromTab, ["Only an agent's tab has a preview to use"]) }
        let op = args["op"] ?? ""
        let project = caller.projectID ?? "tab:" + caller.id
        let projectName = controller.model.projects.first { $0.id == caller.projectID }?.name ?? "this project"
        let agent = PreviewPolicy.agentWord(caller.agentName)

        // The page to act on: `open` makes it, every other op needs it open.
        var model = controller.ui.previewShown[caller.id]
        if op == "open" {
            guard let raw = args["url"], let url = PreviewPolicy.url(from: raw), PreviewPolicy.allowed(url) else {
                return act.answer(.usage, ["preview open: only http(s) pages, such as localhost:3000"])
            }
            // Opened beside its own tab, where the person sees it.
            if model == nil || model?.url != url {
                controller.ui.showPreview(url, project: caller.projectID, for: caller)
                model = controller.ui.previewShown[caller.id]
            }
        }
        guard let model else { return act.answer(.no, ["No preview is open in this tab. Call preview_open first."]) }
        if let blocked = model.agentBlocked { return act.answer(.no, [blocked]) }

        let run = { @MainActor [weak self] in
            guard let self else { return act.answer(.no, ["Coral closed"]) }
            await self.previewRun(op, args: args, model: model, act: act, agent: agent, controller: controller, caller: caller)
        }
        if database()?.isGranted(project: project, power: Self.previewPower) == true {
            Task { @MainActor in await run() }
            return
        }
        // LP13: one plain question per project, in the pane. Another already up: this one waits its turn by refusing.
        guard model.agentAsk == nil else { return act.answer(.limit, ["The person is being asked already; try again in a moment"]) }
        let arrived = Date.now
        model.agentAsk = PreviewModel.AgentAsk(agent: agent, project: projectName) { [weak self, weak model] allowed in
            model?.agentAsk = nil
            guard let self else { return act.answer(.no, ["Coral closed"]) }
            guard Date.now.timeIntervalSince(arrived) < Self.previewAskDeadline else { return act.answer(.no, ["The question timed out"]) }
            guard allowed else { return act.answer(.no, ["The person said not now. Don't use the preview unless they ask."]) }
            self.database()?.grant(project: project, power: Self.previewPower)
            Task { @MainActor in await run() }
        }
        let asked = model.agentAsk?.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewAskDeadline) { [weak model] in
            MainActor.assumeIsolated {
                guard let model, model.agentAsk?.id == asked else { return }
                model.agentAsk = nil
                act.answer(.no, ["The person didn't answer; try again later"])
            }
        }
    }

    private func previewRun(_ op: String, args: [String: String], model: PreviewModel, act: Act, agent: String,
                            controller: WorkspaceWindowController, caller: TabItem) async {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func page() -> String { PreviewPolicy.shown(model.url) }
        switch op {
        case "open":
            model.agentActs(agent, "is opening \(page())")
            await model.settle()
            if let problem = model.problem { return act.answer(.no, [problem]) }
            _ = await model.agentCall("tell", [("word", "Opening a page")])
            act.answer(.ok, ["opened \(page()) · \"\(PreviewMark.clip(model.title, 80))\""])
        case "look":
            model.agentActs(agent, "is reading the page")
            guard let lines = await model.agentCall("look", [("from", args["from"] ?? NSNull()), ("max", FacePreview.lookMax)]) else {
                return act.answer(.no, [model.problem ?? model.agentError ?? "The page didn't answer"])
            }
            act.answer(.ok, Array(lines.prefix(FaceActCaps.lines)))
        case "click":
            let what = args["text"].map { "\"\(PreviewMark.clip($0, 40))\"" } ?? args["ref"] ?? ""
            model.agentActs(agent, "is clicking \(what)")
            guard let lines = await model.agentCall("click", [("ref", args["ref"] ?? NSNull()), ("text", args["text"] ?? NSNull()),
                                                              ("who", agent), ("quiet", reduce)]) else {
                return act.answer(.no, [model.problem ?? model.agentError ?? "The page didn't answer"])
            }
            let before = model.url
            await model.settle(4)
            var out = lines
            if model.url != before { out.append("now at \(page())") }
            if let problem = model.problem { out.append(problem) }
            act.answer(lines.first?.hasPrefix("clicked") == true ? .ok : .no, out)
        case "type":
            model.agentActs(agent, "is typing in \(args["ref"] ?? "")")
            guard let lines = await model.agentCall("type", [("ref", args["ref"] ?? ""), ("text", args["text"] ?? ""),
                                                             ("enter", args["enter"] == "1"), ("who", agent), ("quiet", reduce)]) else {
                return act.answer(.no, [model.problem ?? model.agentError ?? "The page didn't answer"])
            }
            if args["enter"] == "1" { await model.settle(4) }
            act.answer(lines.first?.hasPrefix("typed") == true ? .ok : .no, lines + (args["enter"] == "1" ? ["at \(page())"] : []))
        case "scroll":
            model.agentActs(agent, "is scrolling")
            guard let lines = await model.agentCall("scroll", [("ref", args["ref"] ?? NSNull()), ("by", Int(args["by"] ?? "") ?? 0), ("quiet", reduce)]) else {
                return act.answer(.no, [model.problem ?? model.agentError ?? "The page didn't answer"])
            }
            act.answer(lines.first?.hasPrefix("scrolled") == true ? .ok : .no, lines)
        case "size":
            let zoom: PreviewModel.Zoom = switch args["size"] {
            case "100": .actual
            case "tablet": .tablet
            case "phone": .iPhone16Pro
            default: .fit
            }
            model.zoom = zoom
            model.agentActs(agent, "set the page to \(zoom.title)")
            try? await Task.sleep(for: .milliseconds(400))
            act.answer(.ok, ["size \(zoom.title)"])
        case "log":
            model.agentActs(agent, "is reading the page's log")
            let env = await PreviewSecrets.shared.values(controller.previewEnvRoots(caller))
            let lines = PreviewAgentLog.lines(requests: model.log.requests, console: model.log.lines, page: model.url)
                .map { PreviewScrub.scrub($0, env: env) }
            act.answer(.ok, Array(lines.prefix(FaceActCaps.lines)))
        case "shot":
            model.agentActs(agent, "took a screenshot")
            guard let png = await model.picture(), let file = try? PreviewAgentShots.save(png) else {
                return act.answer(.no, ["Couldn't take the screenshot"])
            }
            act.answer(.ok, ["screenshot \(file.path)"])
        default:
            act.answer(.usage, ["preview: \(FacePreview.ops.joined(separator: ", "))"])
        }
    }
}

/// preview_log's lines: console errors and failed requests of the page now, one short line each, newest last.
enum PreviewAgentLog {
    static func lines(requests: [PreviewRequest], console: [PreviewConsoleLine], page: URL) -> [String] {
        let errors = console.filter { $0.level == .error }.suffix(30).map { line in
            let first = line.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            return "error " + PreviewMark.clip(first, 300) + (line.source.map { " (\($0))" } ?? "")
        }
        let failed = requests.filter(\.failed).suffix(30).map { request in
            var answer = "failed"
            if let error = request.error { answer = error } else if let status = request.status { answer = status == 0 ? "no answer" : String(status) }
            return "request \(request.method) \(request.shown(on: page)) → \(answer)"
        }
        let all = errors + failed
        return all.isEmpty ? ["no console errors or failed requests since the page loaded"] : all
    }
}

/// preview_screenshot's pictures: `Shots` in Coral Terminal's data folder, only the owner can read it, gone after a day.
enum PreviewAgentShots {
    static func save(_ png: Data, in folder: URL = AgentGuard.appSupportFolder.appendingPathComponent("Shots", isDirectory: true),
                     now: Date = .now) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for old in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where old.pathExtension == "png" {
            let date = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(date) > 24 * 3600 { try? files.removeItem(at: old) }
        }
        let file = folder.appendingPathComponent("preview-\(UUID().uuidString.prefix(8)).png")
        try png.write(to: file, options: [.atomic])
        return file
    }
}
