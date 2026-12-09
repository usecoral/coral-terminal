import SwiftUI

/// A tab's own text size (K3+++, Figma TS1, TS2): ⌘+ and ⌘− move its terminal's text a point at a time over
/// Settings › Size, within Settings' range; ⌘0 is Settings' size again. Ghostty and iTerm2 do it per tab too. Pure.
enum TextSize {
    /// The points a tab's terminal draws at.
    static func points(base: Double, step: Int) -> Double {
        TerminalSettings.clampedSize(base + Double(step))
    }

    /// The step after one press: a point more or less, never past Settings' range, or 0 for Actual Size.
    static func step(after step: Int, _ how: CoralAction.TextStep, base: Double) -> Int {
        let range = TerminalSettings.fontSizes
        let now = points(base: base, step: step)
        let next = switch how {
        case .bigger: min(now + 1, range.upperBound)
        case .smaller: max(now - 1, range.lowerBound)
        case .actual: base
        }
        return TabItem.textStep(Int((next - base).rounded()))
    }

    /// "115": the tab's size against Settings', as the toast and the header's chip say it.
    static func percent(base: Double, step: Int) -> Int {
        guard base > 0 else { return 100 }
        return Int((points(base: base, step: step) / base * 100).rounded())
    }

    /// The chat's own size a step bigger or smaller (Settings › Chat text), for ⌘+ and ⌘− on the Chat face.
    static func chatText(after text: TerminalSettings.ChatText, _ how: CoralAction.TextStep) -> TerminalSettings.ChatText {
        let all = TerminalSettings.ChatText.allCases
        guard let i = all.firstIndex(of: text) else { return .standard }
        return switch how {
        case .bigger: all[min(i + 1, all.count - 1)]
        case .smaller: all[max(i - 1, 0)]
        case .actual: .standard
        }
    }
}

extension TabItem {
    /// A step kept within what any Settings size could use (9 to 24 points).
    static func textStep(_ step: Int) -> Int { min(max(step, -15), 15) }
}

/// "115%" in a tab's header while its text isn't Settings' size (Figma TS2, Chrome's magnifier): a click is Actual Size.
struct TextSizeChip: View {
    let percent: Int
    let reset: () -> Void

    var body: some View {
        Button(action: reset) {
            Text("\(percent)%")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .contentTransition(.numericText())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.textPrimary.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.textPrimary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Actual Size (\(ShortcutMap.shown(.textActualSize)))")
        .accessibilityLabel("Text \(percent) percent")
        .accessibilityHint("Back to actual size")
    }
}
