import Foundation
import Observation
import SwiftUI

/// When a card's yes may answer (the consent card's rule, for Coral's other cards): only once it has been on screen,
/// in the key window, for `delay`. Any other key, the window losing the keys, or the card coming up again starts the
/// wait over; a held key's repeats never answer. The layout card (Z3) uses it for Use it.
@MainActor @Observable
final class CardArm {
    enum Source: Sendable {
        case key
        case click
        case accessibility
    }

    var shown = false {
        didSet { if shown != oldValue { rearm() } }
    }
    var inKeyWindow = true {
        didSet { if inKeyWindow != oldValue { rearm() } }
    }
    private(set) var armedAt: Date?
    /// The yes looks pressable (from `armedAt` + `delay`), for the button's look only.
    private(set) var armedShown = false
    @ObservationIgnored var delay: TimeInterval = 0.8
    @ObservationIgnored var lastMouseDown: Date?
    @ObservationIgnored private var arming: Task<Void, Never>?

    var canPress: Bool {
        canPress(by: .key)
    }

    func canPress(by source: Source) -> Bool {
        guard let armedAt else { return false }
        let readyAt = armedAt.addingTimeInterval(delay)
        guard Date() >= readyAt else { return false }
        if source == .click {
            return (lastMouseDown ?? .distantPast) >= readyAt
        }
        return true
    }

    func rearm() {
        arming?.cancel()
        armedShown = false
        armedAt = shown && inKeyWindow ? Date() : nil
        guard armedAt != nil else { return }
        let delay = delay
        arming = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.canPress else { return }
            withAnimation(.easeOut(duration: 0.15)) { self.armedShown = true }
        }
    }

    /// Tests: as if it had been up long enough.
    func armNow() {
        shown = true
        inKeyWindow = true
        arming?.cancel()
        armedAt = Date().addingTimeInterval(-delay - 1)
        lastMouseDown = Date()
        armedShown = true
    }
}
