import AppKit
import SwiftUI

/// The first run in a workspace window: when it starts, and what its choices do to the window under it.
extension WorkspaceWindowController {
    /// At the window's first show: the flow covers a window with no project yet, once (`OnboardingFlow.doneKey`).
    /// A person who already has projects never sees it, and it's marked done for them. Debug runs can ask for it with
    /// `-CoralTerminalOnboarding 1` (the intro first) or `-CoralTerminalOnboardingStep N` (straight to step N,
    /// 0 to 5), with `-SampleAgents 1` for the sample agents and folders.
    func startOnboardingIfNeeded() {
        #if DEBUG
        if let index = LaunchArgument.integer("CoralTerminalOnboardingStep") {
            return showOnboarding(intro: false, at: OnboardingFlow.Step(rawValue: index) ?? .welcome)
        }
        if LaunchArgument.integer("CoralTerminalOnboarding") == 1 { return showOnboarding(intro: true) }
        #endif
        // Tabs count too: someone who works only in Home already knows their way around.
        let hasProjects = !model.listedProjects.isEmpty || !model.tabs.isEmpty
        if hasProjects, !UserDefaults.standard.bool(forKey: OnboardingFlow.doneKey) {
            UserDefaults.standard.set(true, forKey: OnboardingFlow.doneKey)
        }
        guard ui.onboarding == nil, OnboardingFlow.shouldStart(hasProjects: hasProjects),
              !WorkspaceWindowController.all.contains(where: { $0.ui.onboarding != nil }) else { return }
        showOnboarding(intro: true)
    }

    /// Settings › About › Show the welcome again, and the first run: the flow over this window. The intro plays unless Reduce
    /// Motion is on.
    func showOnboarding(intro: Bool, at step: OnboardingFlow.Step = .welcome) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let flow = OnboardingFlow(sample: AgentCatalog.launchesSample, intro: intro && !reduceMotion && step == .welcome,
                                  replay: !model.listedProjects.isEmpty || !model.tabs.isEmpty,
                                  existing: Set(model.listedProjects.compactMap(\.folder)))
        flow.effects = OnboardingFlow.Effects(
            addProjects: { [weak self] paths in self?.addOnboardingProjects(paths) },
            turnOnHooks: {
                guard (try? AgentHooks.default.setOn(true)) != nil else { return false }
                // The window's own observer refreshes what tabs offer (`refreshHooklessKinds`).
                NotificationCenter.default.post(name: AgentHooks.changed, object: nil)
                Task { await AgentHooks.refreshForThisMac() }
                return true
            },
            chooseFolder: { [weak self] picked in self?.chooseOnboardingFolder(picked) },
            finished: { [weak self] in
                guard let self else { return }
                withAnimation(.easeOut(duration: 0.2)) { self.ui.onboarding = nil }
                self.ui.focusTerminal()
            })
        // The flow asks about the hooks itself: the first project coming in must not ask again.
        UserDefaults.standard.set(true, forKey: WorkspaceUI.agentHooksAskedKey)
        if step != .welcome { flow.jump(to: step) }
        withAnimation(.easeOut(duration: 0.2)) { ui.onboarding = flow }
    }

    /// The ticked folders become projects in the list's order; the first opens with a Terminal in its folder, as
    /// the empty state's Add does.
    private func addOnboardingProjects(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let ids = paths.map { actions.addProject(folder: $0, toast: false).id }
        let added = ids.filter { !model.isHome($0) }
        guard let first = added.first ?? ids.first else { return }
        actions.perform(.projectSwitch(first))
        starter.openTerminal(at: .init(projectID: first, groupID: nil, afterTab: nil, folder: nil))
    }

    private func chooseOnboardingFolder(_ picked: @escaping @MainActor (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "Pick a folder you code in."
        TrustSheets.run(panel, on: window) { [weak panel] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel?.url else { return }
                withAnimation(Motion.standard) { picked(Worktrees.canonical(url.path)) }
            }
        }
    }
}
