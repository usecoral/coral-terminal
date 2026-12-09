import SwiftUI

/// V1.2 (docs/36 §14): the bar at the top of a mod's pane while a change from
/// outside is on it (`PartHistory.baseline(of:)`). "Changed by …", Before | After, Undo and Keep. The mark stays
/// until Keep or Undo. Purple, the color the window gives a mod's own marks (`Theme.yours…`).
struct ChangedBar: View {
    /// "Changed outside Coral", or "Changed by Claude 1" once Coral can tell which agent wrote it.
    let who: String
    /// Before shows (else After).
    let before: Bool
    /// ⌘Z would take this mod's change back right now: Undo shows the key.
    let undoKey: Bool
    /// How many kept changes Undo takes back, for VoiceOver.
    let changes: Int
    let running: Bool
    let show: (Bool) -> Void
    let undo: () -> Void
    let keep: () -> Void

    static let height: CGFloat = 40
    static let outside = "Changed outside Coral"

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.yoursText).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(who)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            segments
            Spacer(minLength: 8)
            Button(action: undo) {
                HStack(spacing: 6) {
                    Text("Undo")
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.textStrong)
                    if undoKey { Keycap("⌘Z") }
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Theme.overlay(0.06), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .disabled(running)
            .accessibilityLabel("Undo \(changes) \(changes == 1 ? "change" : "changes")")
            Button(action: keep) {
                Text("Keep")
                    .font(TypeScale.chip)
                    .foregroundStyle(Theme.onYoursButton)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Theme.yoursButton, in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .disabled(running)
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .frame(height: Self.height)
        .background(Theme.yoursPill, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.yoursText.opacity(contrast == .increased ? 0.8 : 0.35), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(who)
    }

    /// Before | After, After picked at first. The picked one is raised and in the strong color: never color alone.
    private var segments: some View {
        HStack(spacing: 2) {
            segment("Before", picked: before) { show(true) }
            segment("After", picked: !before) { show(false) }
        }
        .padding(2)
        .background(Theme.segmentTrack, in: .rect(cornerRadius: 7))
    }

    private func segment(_ title: String, picked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: picked ? .semibold : .regular))
                .foregroundStyle(picked ? Theme.textStrong : Theme.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(picked ? Theme.segmentPicked : .clear, in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityLabel(title)
    }
}
