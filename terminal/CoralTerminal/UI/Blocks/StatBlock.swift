import SwiftUI

/// `coral/stat`: "● 1 needs you". A count and what it counts, with the dot in its status color when it has one. The
/// number rolls when it changes (Reduce Motion: it swaps). Taken from the overview's status line.
struct StatBlock: View {
    let value: Int
    /// "needs you"
    let label: String
    var dot: Color? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
            }
            Text("\(value) \(label)")
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .contentTransition(reduceMotion ? .identity : .numericText())
        }
    }
}
