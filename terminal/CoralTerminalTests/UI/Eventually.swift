import Foundation

/// Polls `done` every 20 ms on the main actor until it holds or `timeout` passes, and says whether it held. Tests use
/// it instead of sleeping a fixed time and then asserting (T0.11, `scripts/test-lint.py`).
@MainActor
func eventually(timeout: Duration = .seconds(10), _ done: () throws -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while try !done() {
        if ContinuousClock.now >= deadline { return false }
        try await Task.sleep(for: .milliseconds(20))
    }
    return true
}
