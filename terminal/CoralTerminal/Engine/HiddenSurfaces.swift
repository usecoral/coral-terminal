import Foundation

/// A surface that can be cooled once it has been off screen a while (`HiddenSurfaces`).
@MainActor
protocol CoolableSurface: AnyObject {
    /// Tells the engine the surface is hidden: it stops drawing and frees its GPU memory, rebuilt when it shows.
    /// Does nothing while the surface is on screen.
    func cool()
}

/// T1.5: surfaces of tabs that aren't on screen (another tab shows, or the Chat face) go cold, so a tab streaming in
/// the background draws nothing. The one that left last stays warm for `warmFor`, so flipping back to it shows at once.
/// Stock Ghostty frees the renderer's swap chain (about 40 MB of IOSurface per surface) when told it is occluded.
@MainActor
final class HiddenSurfaces {
    static let shared = HiddenSurfaces()
    static let warmFor: Duration = .seconds(5)

    private let warmFor: Duration
    /// Gate runs (`-CoralTerminalGateBefore 1`): surfaces never go cold, as before T1.5.
    var off = false
    private weak var warm: (any CoolableSurface)?
    /// The one warm before `warm` left, until it cools: it comes back if `warm` was only leaving to close.
    private weak var previous: (any CoolableSurface)?
    private var cooling: Task<Void, Never>?

    init(warmFor: Duration = HiddenSurfaces.warmFor) {
        self.warmFor = warmFor
    }

    /// `surface` left the screen. The one kept warm before goes cold on the next turn of the run loop, unless it is
    /// back on screen by then: a switch takes the shown tab out before it puts the other one in. At most one is warm.
    func left(_ surface: any CoolableSurface) {
        guard !off else { return }
        let old = warm
        warm = surface
        startCooling(surface)
        guard let old, old !== surface else { return }
        previous = old
        DispatchQueue.main.async { [weak self, weak old] in
            MainActor.assumeIsolated {
                guard let self, let old, self.warm !== old else { return }
                if self.previous === old { self.previous = nil }
                old.cool()
            }
        }
    }

    /// `surface` is on screen again.
    func shown(_ surface: any CoolableSurface) {
        if previous === surface { previous = nil }
        guard warm === surface else { return }
        warm = nil
        cooling?.cancel()
        cooling = nil
    }

    /// `surface` closed. If it was the warm one, the one warm before it stays warm instead.
    func gone(_ surface: any CoolableSurface) {
        if previous === surface { previous = nil }
        guard warm === surface else { return }
        cooling?.cancel()
        cooling = nil
        warm = previous
        previous = nil
        if let warm { startCooling(warm) }
    }

    private func startCooling(_ surface: any CoolableSurface) {
        cooling?.cancel()
        cooling = Task { [weak self, weak surface, warmFor] in
            try? await Task.sleep(for: warmFor)
            guard !Task.isCancelled, let self, let surface, self.warm === surface else { return }
            self.warm = nil
            surface.cool()
        }
    }

    /// The surface kept warm now, for tests.
    var warmSurface: (any CoolableSurface)? { warm }
}
