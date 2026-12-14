import Foundation

#if MISSIONS
/// Missions' one off switch (missions-plan.md MS0.3, "One off switch"). Two layers:
/// - the MISSIONS build flag (project.yml for the app and its helpers, TerminalKit's Package.swift for the shared
///   code): every Missions type, view, verb and setting sits under `#if MISSIONS`, so a build without it has none of
///   them. It is in Debug only until MS12; tools/release.sh fails a release that has Missions in it by accident.
/// - the runtime setting (Settings › Missions, `TerminalSettings.missions`), off until the person turns it on,
///   so a build with the flag can still run with Missions off.
/// Missions code asks `isOn` before it shows or does anything.
@MainActor
enum Missions {
    static var isOn: Bool { TerminalSettings.shared.missions }
}
#endif
