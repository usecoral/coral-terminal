import CoreText
import Foundation
import os

private let log = Logger(subsystem: "app.usecoral.Terminal", category: "fonts")

/// The fonts Coral Terminal ships (`Resources/Fonts`): Hack, the terminal's font when the person picks none. Registered
/// for this process alone before the engine starts, so nothing is installed on the Mac and the engine finds them by
/// name like any other.
enum BundledFonts {
    /// The terminal's font when the person picked none (Settings › Appearance › Terminal font).
    static let terminal = "Hack"

    /// Whether `terminal` is there to draw with: registered from the app, or on the Mac.
    @MainActor private(set) static var hasTerminal = false

    /// Registers every font file in the app's `Fonts` folder, once. One that fails is logged and skipped.
    @MainActor static func register() {
        guard !registered else { return }
        registered = true
        let folder = Bundle.main.resourceURL?.appendingPathComponent("Fonts", isDirectory: true)
        let files = folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        for file in files where ["ttf", "otf"].contains(file.pathExtension.lowercased()) {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) {
                let reason = error?.takeRetainedValue().localizedDescription ?? "unknown"
                // Already registered (a second app delegate in tests) is fine.
                log.error("Font \(file.lastPathComponent, privacy: .public) wasn't registered: \(reason, privacy: .public)")
            }
        }
        hasTerminal = LookFont.isAvailable(terminal)
    }

    @MainActor private static var registered = false
}
