import SwiftUI

/// The one-time hint at the top of the project's tabs (Figma I3.5c `1539:18208`): "Show PRs and checks on tabs?"
/// Show turns Coral's GitHub mod on, and the consent card asks for this project only (other projects turn on from their
/// own switch in Settings › Integrations); Not now. Asked once per Mac and never
/// again after either answer; only for a project with a GitHub remote, with `gh` signed in and the mod off
/// (`GitHubSetup.showsHint`). It slides in under Overview and folds away when answered; with Reduce Motion it fades.
struct GitHubHint: View {
    let actions: CoralActions
    var setup: GitHubSetup = .shared

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var folder: String? {
        let model = actions.workspace
        return model.projects.first { $0.id == model.selectedProjectID }?.folder
    }

    var body: some View {
        let shows = setup.showsHint(projectFolder: folder)
        ZStack {
            if shows {
                card
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.86), value: shows)
        // Read off the main actor, never in a draw: whether this project has a GitHub remote, then gh's own file.
        .onAppear { setup.lookAt(folder) }
        .onChange(of: actions.workspace.selectedProjectID) { setup.lookAt(folder) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                ModSendGlyph(sender: .github, size: 13)
                Text("Show PRs and checks on tabs?")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.textStrong)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                CTButton("Show", style: .primary) { setup.answerHint(show: true) }
                    .accessibilityHint("Turns on GitHub. Coral asks before it runs in this project. Other projects turn on in Settings, Integrations.")
                CTButton("Not now") { setup.answerHint(show: false) }
                    .accessibilityHint("Coral won't ask again")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
        .padding(.horizontal, 2)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("GitHub: show PRs and checks on tabs?")
    }
}
