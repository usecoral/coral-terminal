import SwiftUI

/// Where a mod would be in a project the person said Don't allow in (P2.5), or where a program it runs isn't on this
/// Mac: one plain line and a way to ask again. Coral's own words; nothing asks again on its own.
struct ModOffLine: View {
    let name: String
    /// Why it can't run, when a program wasn't found; nil after Don't allow.
    var reason: String?
    let askAgain: () -> Void

    static func title(_ name: String) -> String { "\(name) is off in this project" }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(name))
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                if let reason {
                    Text(reason)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .lineLimit(2)
            .accessibilityElement(children: .combine)
            CTButton(reason == nil ? "Ask again" : "Try again", action: askAgain)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transition(.opacity)
    }
}

/// What Coral says for a moment at the foot of a mod's place (D18.1): "Spaces: tried to run sh: not in what you allowed".
/// It covers one line of the mod's area, takes no click; VoiceOver says it once (`PartsManager.sayRefused`).
struct ModSaidLine: View {
    let name: String
    let words: String

    var body: some View {
        HStack(spacing: 6) {
            Icon(.alert, size: 12).foregroundStyle(Theme.needs).accessibilityHidden(true)
            Text("\u{201C}\(ModConsentText.name(name))\u{201D} · \(words)")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .overlay(alignment: .top) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
