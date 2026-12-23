@preconcurrency import AVFoundation
@preconcurrency import Speech

/// On-device `SFSpeechRecognizer`: the engine before macOS 26, and the fallback after it. One recognition request
/// holds about a minute of audio, so a long talk runs as a chain: before the limit the current request ends and a
/// new one takes the microphone, and each request writes its own piece of the transcript.
@MainActor
final class RecognizerEngine: SpeechEngine {
    var onText: (String) -> Void = { _ in }
    var onFailure: (SpeechError) -> Void = { _ in }

    /// A new request before this much audio; the recognizer's limit is about a minute.
    static var rollEvery: Duration = .seconds(50)

    private let recognizer: SFSpeechRecognizer
    private var vocabulary: [String] = []
    private var transcript = Transcript()
    /// Requests in order; the last one takes audio.
    private var requests: [SFSpeechAudioBufferRecognitionRequest] = []
    private var tasks: [SFSpeechRecognitionTask] = []
    /// Indexes of requests that delivered their final result or an error.
    private var done = Set<Int>()
    private let box = RequestBox()
    private var roller: Task<Void, Never>?
    private var reported = false
    private var stopped = false
    private var waiter: CheckedContinuation<Void, Never>?

    /// The recognizer for `locale` when it runs on device. Throws `SpeechError`.
    init(locale: Locale) throws {
        let supported = SFSpeechRecognizer.supportedLocales().map(\.identifier)
        let picked = SpeechLocale.pick(current: locale, supported: supported)
        guard let recognizer = SFSpeechRecognizer(locale: picked), recognizer.supportsOnDeviceRecognition else {
            throw SpeechError.onDeviceUnavailable(SpeechLocale.name(of: picked))
        }
        guard recognizer.isAvailable else { throw SpeechError.audio("Speech recognition is busy") }
        self.recognizer = recognizer
    }

    func begin(format: AVAudioFormat, vocabulary: [String]) async throws -> AudioSink {
        self.vocabulary = vocabulary
        startRequest()
        roller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.rollEvery)
                guard !Task.isCancelled, let self, !self.stopped else { return }
                self.startRequest()
            }
        }
        return sink
    }

    func switchInput(format: AVAudioFormat) async throws -> AudioSink {
        // A request keeps the format of its first buffer: a new device gets a new request.
        startRequest()
        return sink
    }

    func finish(timeout: Duration) async -> String {
        roller?.cancel()
        requests.last?.endAudio()
        box.set(nil)
        if !stopped, done.count < tasks.count {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waiter = continuation
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.resumeWaiter()
                }
            }
        }
        let text = transcript.text
        cancel()
        return text
    }

    func cancel() {
        stopped = true
        roller?.cancel()
        box.set(nil)
        tasks.forEach { $0.cancel() }
        tasks = []
        requests = []
        resumeWaiter()
    }

    // MARK: Requests

    private var sink: AudioSink {
        let box = box
        return { buffer in box.append(buffer) }
    }

    /// Ends the current request's audio (its words still arrive) and points the microphone at a new one.
    private func startRequest() {
        guard !stopped else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        if !vocabulary.isEmpty { request.contextualStrings = vocabulary }
        let index = requests.count
        requests.last?.endAudio()
        requests.append(request)
        box.set(request)
        let task = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, isFinal, error in
            self?.receive(text: text, isFinal: isFinal, error: error, index: index)
        })
        tasks.append(task)
    }

    private func receive(text: String?, isFinal: Bool, error: RecognitionError?, index: Int) {
        guard !stopped else { return }
        if let text {
            let before = transcript.text
            transcript.set(text, at: index)
            if transcript.text != before { onText(transcript.text) }
        }
        if let error {
            NSLog("CoralSpeech: recognition error %@ %ld: %@", error.domain, error.code, error.description)
            if !reported, let failure = error.failure {
                reported = true
                onFailure(failure)
            }
        }
        if isFinal || error != nil {
            done.insert(index)
            if done.count >= tasks.count { resumeWaiter() }
        }
    }

    private func resumeWaiter() {
        waiter?.resume()
        waiter = nil
    }

    /// Built outside the main actor so the closure isn't main-actor isolated: it runs on the speech thread.
    private nonisolated static func handler(
        _ deliver: @escaping @Sendable @MainActor (String?, Bool, RecognitionError?) -> Void
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error.map(RecognitionError.init)
            Task { @MainActor in deliver(text, isFinal, failure) }
        }
    }

    /// The request that takes audio, shared with the audio thread (`append` is documented thread-safe).
    private final class RequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?

        func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
            lock.lock()
            self.request = request
            lock.unlock()
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            let request = request
            lock.unlock()
            request?.append(buffer)
        }
    }
}
