import Foundation

/// How much slower than a developer's Mac this machine may be. CI sets `TEST_RUNNER_CORAL_SLOW_MACHINE=1`, which
/// xcodebuild passes to the tests as `CORAL_SLOW_MACHINE`: there, time budgets and waits are three times as long.
/// Everywhere else they stay strict, so a slowdown still shows on a developer's Mac.
enum TestSpeed {
    static let factor: Double = ProcessInfo.processInfo.environment["CORAL_SLOW_MACHINE"] == "1" ? 3 : 1

    static func budget(_ seconds: Double) -> Double { seconds * factor }
    static func budget(_ duration: Duration) -> Duration { duration * factor }
}
