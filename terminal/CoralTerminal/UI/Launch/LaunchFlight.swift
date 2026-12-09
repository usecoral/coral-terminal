import SwiftUI

/// The start card's flight into the sidebar (A2 motion): on ↵ a copy of the card takes its place and sheds the
/// chips, waits for its tab's row, then shrinks into that row while the task gives way to the row's mark and
/// title. The row shows underneath with a glow, and only then does the home step aside, so the eye follows one
/// thing from the card to the row.
struct LaunchFlight: Equatable {
    var task: String
    /// Where the card was, in window coordinates.
    var from: CGRect
    /// When the copy took the card's place: it sheds the chips before it moves.
    var lifted: ContinuousClock.Instant
    /// The new row's look, once the tab is in.
    var tab: TabItem?
    /// The row, in window coordinates, once the copy flies to it.
    var to: CGRect?
}

extension WorkspaceUI {
    /// The flight's curve: a touch slower than Motion.standard, so a long way still reads as one move.
    static let flightCurve = Animation.spring(response: 0.48, dampingFraction: 0.88)
    /// How long the copy shows the card before it moves.
    static let liftTime: Duration = .milliseconds(140)
    /// From take-off to the row showing in its place.
    static let flightTime: Duration = .milliseconds(440)

    /// ↵ on the start card: its copy takes the card's place (the card hides itself).
    func liftLaunch(task: String, from frame: CGRect) {
        launchFlight = LaunchFlight(task: task, from: frame, lifted: .now)
    }

    /// The tab is in: the copy flies into its row, the row lands with a glow, then `then` runs (the home steps
    /// aside). With no flight (Reduce Motion, a start from elsewhere) the row glows and `then` runs at once.
    func landLaunch(on tab: TabItem, then: @escaping @MainActor () -> Void) {
        guard launchFlight != nil else {
            sidebarDrag.glow(tab.id)
            then()
            return
        }
        launchFlight?.tab = tab
        Task { @MainActor [weak self] in
            guard let self else { return }
            // The row reports its frame once it is laid out: a few frames at most. A folded sidebar has none.
            var frame: CGRect?
            for _ in 0..<12 {
                if let found = self.rowFrames[tab.id], found.width > 0 {
                    frame = found
                    break
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            let shed = self.launchFlight.map { $0.lifted.advanced(by: Self.liftTime) } ?? .now
            if shed > .now { try? await Task.sleep(until: shed) }
            guard self.launchFlight?.tab?.id == tab.id else { return }
            if let frame {
                withAnimation(Self.flightCurve) { self.launchFlight?.to = frame }
                try? await Task.sleep(for: Self.flightTime)
                guard self.launchFlight?.tab?.id == tab.id else { return }
                // The row is right under the copy: swap without a fade.
                self.launchFlight = nil
            } else {
                withAnimation(.easeOut(duration: 0.18)) { self.launchFlight = nil }
            }
            self.sidebarDrag.glow(tab.id)
            then()
        }
    }

    /// Nothing started: the copy fades and the card comes back.
    func dropLaunch() {
        withAnimation(.easeOut(duration: 0.18)) { launchFlight = nil }
    }
}

/// The flying copy, drawn over the whole window: the card's look and task at take-off, the selected row's look,
/// mark and title on landing.
struct LaunchGhost: View {
    let flight: LaunchFlight
    /// The overlay's origin in window coordinates.
    let origin: CGPoint

    var body: some View {
        let landing = flight.to != nil
        let frame = flight.to ?? flight.from
        let radius: CGFloat = landing ? 10 : 18
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius)
                .fill(Theme.card)
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.startHairline, lineWidth: 1))
                .opacity(landing ? 0 : 1)
            SelectedBackground(cornerRadius: radius)
                .opacity(landing ? 1 : 0)
            Text(flight.task)
                .font(.system(size: 15))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .frame(width: max(flight.from.width - 30, 0), alignment: .leading)
                .padding(.leading, 18)
                .padding(.top, 16)
                .opacity(landing ? 0 : 1)
                .animation(.easeOut(duration: 0.12), value: landing)
            if let tab = flight.tab {
                row(tab)
                    .frame(width: flight.to?.width, height: flight.to?.height, alignment: .leading)
                    .opacity(landing ? 1 : 0)
                    .animation(.easeIn(duration: 0.16).delay(0.18), value: landing)
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: radius))
        .shadow(color: Theme.startShadow.opacity(landing ? 0 : 1), radius: landing ? 0 : 20, y: landing ? 0 : 16)
        .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The row as TabRow draws it, selected.
    private func row(_ tab: TabItem) -> some View {
        HStack(spacing: 10) {
            AgentMark(kind: tab.kind, status: tab.status, background: tab.inBackground, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title)
                    .font(TypeScale.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(tab.subtitle)
                    .font(TypeScale.rowSubtitle)
                    .foregroundStyle(Theme.chromeTertiary)
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}
