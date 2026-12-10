import SwiftUI

/// `coral/strip-tabs`: a hairline, then the open project's tabs and groups. Taken from tabs on top's strip (Figma H1),
/// which hands it the tabs it scrolls (`TabStrip`): every tab, its mark, status and needs you, are the strip's own, so
/// a file that draws the strip can't leave one out.
struct StripTabsBlock<Tabs: View>: View {
    @ViewBuilder let tabs: () -> Tabs

    var body: some View {
        HStack(spacing: TabStrip.spacing) {
            Rectangle()
                .fill(Theme.hairline(0.1))
                .frame(width: 1, height: 18)
                .padding(.horizontal, 2)
                .accessibilityHidden(true)
            tabs()
        }
    }
}
