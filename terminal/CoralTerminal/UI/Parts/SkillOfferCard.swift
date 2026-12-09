import SwiftUI

/// The one-time offer (Figma W7): after the first change an agent made by being asked through a way in, Coral asks
/// whether each agent found here should get its small skill file, so the next time "add who reviews each PR" works
/// on its own. Every path is shown; nothing is written before Add. The caller places the card and animates it in
/// and out; inside, only a checkbox moves.
struct SkillOfferCard: View {
    /// Only places whose file is missing or Coral's own older one.
    let places: [AgentSkills.Place]
    /// The ticked ones.
    let onAdd: ([AgentSkills.Place]) -> Void
    let onNotNow: () -> Void

    /// Every row starts ticked: the person unticks what they don't want.
    @State private var unticked: Set<AgentSkills.Agent> = []

    init(places: [AgentSkills.Place], onAdd: @escaping ([AgentSkills.Place]) -> Void,
         onNotNow: @escaping () -> Void) {
        self.places = places
        self.onAdd = onAdd
        self.onNotNow = onNotNow
    }

    private var ticked: [AgentSkills.Place] { places.filter { !unticked.contains($0.agent) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Let your agents do this when you just ask?")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("Adds one small file to each agent's skills. It says where Coral's guide is.")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(places) { place in
                    SkillOfferRow(place: place, ticked: !unticked.contains(place.agent)) {
                        if unticked.contains(place.agent) {
                            unticked.remove(place.agent)
                        } else {
                            unticked.insert(place.agent)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                // No key of their own: this card comes by itself, and a ↵ or Esc meant for something else must never
                // be a yes to writing into an agent's folder, or a no that never asks again.
                CTButton("Not now", action: onNotNow)
                YoursButton(title: "Add") { onAdd(ticked) }
                    .disabled(ticked.isEmpty)
            }
        }
        .padding(.top, 18)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(width: 540, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16).fill(Theme.canvas)
                .shadow(color: Theme.popoverShadow, radius: 16, y: 12)
        }
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// One agent: its checkbox, mark, name and the folder the file goes in. The whole row is one button, so Space
/// toggles it when it has the focus.
private struct SkillOfferRow: View {
    let place: AgentSkills.Place
    let ticked: Bool
    let toggle: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(place: AgentSkills.Place, ticked: Bool, toggle: @escaping () -> Void) {
        self.place = place
        self.ticked = ticked
        self.toggle = toggle
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                SkillCheckbox(ticked: ticked)
                    .animation(reduceMotion ? nil : Motion.hover, value: ticked)
                if let kind = place.agent.kind {
                    AgentGlyph(kind: kind, size: 12)
                        .frame(width: 16, height: 16)
                } else {
                    // No mark for this agent: the same gap keeps the names in one column.
                    Color.clear.frame(width: 16, height: 16)
                }
                Text(place.agent.name)
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 12)
                Text(place.shownPath)
                    .font(TypeScale.mono(11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(place.agent.name), \(place.shownPath), \(ticked ? "ticked" : "not ticked")")
        .accessibilityAddTraits(.isButton)
    }
}

/// A 14 pt box: violet with a tick when ticked, an outline when not.
private struct SkillCheckbox: View {
    let ticked: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(ticked ? Theme.yoursButton : Theme.overlay(0.04))
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Theme.hairline(ticked ? 0 : 0.25), lineWidth: 1)
            Icon(.tick, size: 11, lineWidth: 2)
                .foregroundStyle(Theme.onYoursButton)
                .opacity(ticked ? 1 : 0)
                .scaleEffect(ticked ? 1 : 0.6)
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

/// The violet "yours" button, with `CTButton`'s metrics: what confirms something that becomes the person's own.
private struct YoursButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    init(title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TypeScale.chip)
                .foregroundStyle(Theme.onYoursButton)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.yoursButton.opacity(hovering && isEnabled ? 0.88 : 1), in: .rect(cornerRadius: 9))
                .contentShape(.rect(cornerRadius: 9))
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}
