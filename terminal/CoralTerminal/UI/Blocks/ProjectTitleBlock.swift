import SwiftUI

/// `coral/project-title`: "● core-api". A project's color dot and its name, quiet, over that project's rows. Taken
/// from the Servers menu's groups.
struct ProjectTitleBlock: View {
    let name: String
    /// The project's color; nil draws no dot.
    var color: Color? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let color {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
        }
    }
}
