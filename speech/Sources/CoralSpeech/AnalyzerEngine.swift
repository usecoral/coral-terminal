@preconcurrency import AVFoundation
@preconcurrency import Speech

/// `SpeechAnalyzer` with `SpeechTranscriber` (macOS 26+, iOS 26+): Apple's newer on-device model. No time limit, and
/// its model is a system asset (`AssetInventory`), so nothing ships in the app. English only in Coral for now; it
/// has no Hebrew at all.
@available(macOS 26.0, iOS 26.0, *)
@MainActor
final class AnalyzerEngine: SpeechEngine {
    var onText: (String) -> Void = { _ in }
    var onFailure: (SpeechError) -> Void = { _ in }

    private let transcriber: SpeechTranscriber
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var results: Task<Void, Never>?
    private var analyzerFormat: AVAudioFormat?
    private var transcript = Transcript()
    private var stopped = false
    private var reported = false

    /// `locale` must be one `readyLocale(for:)` returned.
    init(locale: Locale) {
        transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                        reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    // MARK: Availability

    /// The locale this engine would listen in for `locale`, when the model for it is already on this device.
    static func readyLocale(for locale: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let installed = await SpeechTranscriber.installedLocales.map(\.identifier)
        return installed.contains(supported.identifier) ? supported : nil
    }

    /// Downloads the model for `locale` when the system has one for it and it isn't installed yet. False when this
    /// engine can't serve `locale` on this device.
    static func install(for locale: Locale) async -> Bool {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return false }
        let module = SpeechTranscriber(locale: supported, preset: .transcription)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
            return true
        } catch {
            NSLog("CoralSpeech: speech model download failed: %@", error.localizedDescription)
            return false
        }
    }

    // MARK: SpeechEngine

    func begin(format: AVAudioFormat, vocabulary: [String]) async throws -> AudioSink {
        let modules: [any SpeechModule] = [transcriber]
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules,
                                                                                 considering: format) else {
            throw SpeechError.audio("Speech recognition can't use this microphone's audio.")
        }
        // Every await below can outlast a `cancel()` or `finish()`: never start an analyzer after one.
        guard !stopped else { return { _ in } }
        let analyzer = SpeechAnalyzer(modules: modules,
                                      options: .init(priority: .userInitiated, modelRetention: .lingering))
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try? await analyzer.setContext(context)
            guard !stopped else { return { _ in } }
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        self.analyzer = analyzer
        self.analyzerFormat = analyzerFormat
        input = continuation
        results = Task { [weak self, transcriber] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    let isFinal = result.isFinal
                    await MainActor.run { self?.receive(text, isFinal: isFinal) }
                }
            } catch {
                await MainActor.run { self?.fail(error) }
            }
        }
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            cancel()
            throw SpeechError.audio(error.localizedDescription)
        }
        guard !stopped else {
            cancel()
            return { _ in }
        }
        return try sink(from: format)
    }

    func switchInput(format: AVAudioFormat) async throws -> AudioSink {
        try sink(from: format)
    }

    func finish(timeout: Duration) async -> String {
        input?.finish()
        input = nil
        if let analyzer, !stopped {
            let finished = await withTimeout(timeout) { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
            if finished, let results { await withTimeout(.milliseconds(300)) { await results.value } }
        }
        let text = transcript.text
        cancel()
        return text
    }

    func cancel() {
        stopped = true
        input?.finish()
        input = nil
        results?.cancel()
        results = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }

    // MARK: Private

    private func sink(from format: AVAudioFormat) throws -> AudioSink {
        guard let input, let analyzerFormat else { return { _ in } }
        guard let converter = BufferConverter(from: format, to: analyzerFormat) else {
            throw SpeechError.audio("Speech recognition can't use this microphone's audio.")
        }
        return { buffer in
            guard let converted = converter.convert(buffer) else { return }
            input.yield(AnalyzerInput(buffer: converted))
        }
    }

    private func receive(_ text: String, isFinal: Bool) {
        guard !stopped else { return }
        if isFinal { transcript.settle(text) } else { transcript.setLive(text) }
        onText(transcript.text)
    }

    private func fail(_ error: Error) {
        guard !stopped, !reported, !(error is CancellationError) else { return }
        reported = true
        let mapped = RecognitionError(error)
        NSLog("CoralSpeech: analyzer error %@ %ld: %@", mapped.domain, mapped.code, mapped.description)
        onFailure(mapped.failure ?? .audio(mapped.description))
    }
}

/// Converts microphone buffers to the format an analyzer wants. Used only from the audio thread, one buffer at a time.
final class BufferConverter: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let output: AVAudioFormat

    init?(from input: AVAudioFormat, to output: AVAudioFormat) {
        self.output = output
        if input == output {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: input, to: output) else { return nil }
            self.converter = converter
        }
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
        // The converter calls back on this thread, synchronously; the box only satisfies the Sendable check.
        final class Fed: @unchecked Sendable { var done = false }
        let fed = Fed()
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed.done {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed.done = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}
