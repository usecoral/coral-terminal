@preconcurrency import AVFoundation

/// Turns audio into text. `SpeechSession` owns the microphone and feeds an engine through the sink it returns.
@MainActor
protocol SpeechEngine: AnyObject {
    /// The whole transcript so far, each time it changes.
    var onText: (String) -> Void { get set }
    /// Recognition stopped working; at most once per session.
    var onFailure: (SpeechError) -> Void { get set }
    /// Starts recognizing audio that comes in `format`; returns where the microphone sends it. Throws `SpeechError`.
    func begin(format: AVAudioFormat, vocabulary: [String]) async throws -> AudioSink
    /// The microphone changed (another device, another format): where to send its audio from now on.
    func switchInput(format: AVAudioFormat) async throws -> AudioSink
    /// No more audio is coming: waits at most `timeout` for the last words, then returns the trimmed transcript.
    func finish(timeout: Duration) async -> String
    /// Stops at once. No callbacks after this returns.
    func cancel()
}

/// Which engine a session used.
public enum SpeechEngineKind: String, Sendable {
    /// `SpeechAnalyzer` with `SpeechTranscriber` (macOS 26+, iOS 26+): no Dictation setting, no time limit.
    case analyzer
    /// `SFSpeechRecognizer` on device: needs Dictation's model, one request per minute.
    case recognizer
}

/// Runs `operation`, giving up after `timeout`. True when it finished in time.
@discardableResult
func withTimeout(_ timeout: Duration, _ operation: @escaping @Sendable () async -> Void) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask { await operation(); return true }
        group.addTask { try? await Task.sleep(for: timeout); return false }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
    }
}
