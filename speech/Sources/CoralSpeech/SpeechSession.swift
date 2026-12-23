@preconcurrency import AVFoundation

/// One place to listen: the microphone plus the best Apple engine this device has. Hold to talk: `start()`, then
/// `finish()` for the text (or `cancel()`). Words arrive in `onText` while the person talks. No audio leaves the
/// device. Reusable: every `start()` begins a new session and drops callbacks from the one before.
@MainActor
public final class SpeechSession {
    /// The whole transcript so far, each time it changes.
    public var onText: (String) -> Void = { _ in }
    /// Input loudness 0...1, about 20 times a second while listening.
    public var onLevel: (Float) -> Void = { _ in }
    /// Recognition or the microphone stopped working mid-session; at most once per session.
    public var onFailure: (SpeechError) -> Void = { _ in }

    /// Which microphone to use; read at every `start()` and when devices change.
    public var inputChoice: InputChoice
    /// Words to expect (file names, agent names, CLI words); cleaned by `Vocabulary.clean`.
    public var vocabulary: [String] = []
    /// The language to listen in. English only for now.
    public var locale: Locale
    /// How long the microphone stays on after `finish()`, so the last word isn't cut off.
    public var tail: Duration = .milliseconds(250)
    /// How long `finish()` waits for the engine's last words.
    public var finalTimeout: Duration = .seconds(3)

    /// The engine the current or last session used.
    public private(set) var engineKind: SpeechEngineKind?
    /// Why the current or last session failed, if it did (reset by `start()`).
    public private(set) var failure: SpeechError?
    /// The microphone's name, for "Nothing came through …"; nil when unknown.
    public var inputName: String? {
        #if os(macOS)
        audio.device?.name ?? InputDevices.resolve(inputChoice)?.name
        #else
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName
        #endif
    }

    private let audio = AudioInput()
    private var engine: SpeechEngine?
    private let sinkBox = SinkBox()
    private var session = 0
    private var cancelled = false
    /// The current session's start, which `finish()` waits for so a short phrase released early isn't lost.
    private var starting: Task<Void, Error>?
    private var finishing: Task<String, Never>?
    /// The engine takes audio (its `begin` returned); before that an input change waits (`pendingChange`).
    private var started = false
    private var pendingChange = false
    /// Restarts after input changes this session; past `maxRestarts` the session fails instead of looping.
    private var restarts = 0
    static let maxRestarts = 8
    private var latest = ""
    /// This session's spelling fixes, from `vocabulary` (`Polish`).
    private var polish = Polish(terms: [])

    public init(inputChoice: InputChoice = .automatic, locale: Locale = Locale(identifier: "en-US")) {
        self.inputChoice = inputChoice
        self.locale = locale
    }

    /// Gets the newer engine's model onto this device ahead of the first talk (a system download, once). Safe to
    /// call at launch; does nothing before macOS 26 or when it's already there.
    public static func prepare(locale: Locale = Locale(identifier: "en-US")) async {
        if #available(macOS 26.0, iOS 26.0, *) {
            if await AnalyzerEngine.readyLocale(for: locale) == nil { _ = await AnalyzerEngine.install(for: locale) }
        }
    }

    /// Asks for permissions if needed, then starts the microphone and recognition. Throws `SpeechError`.
    public func start() async throws {
        if engine != nil || finishing != nil || starting != nil { cancel() }
        session += 1
        let id = session
        cancelled = false
        finishing = nil
        failure = nil
        latest = ""
        engineKind = nil
        started = false
        pendingChange = false
        restarts = 0
        let work = Task { try await self.run(session: id) }
        starting = work
        defer { if session == id { starting = nil } }
        try await work.value
    }

    /// Stops listening (after `tail`) and returns the final transcript, trimmed.
    public func finish() async -> String {
        if let finishing { return await finishing.value }
        let id = session
        let work = Task { await self.complete(session: id) }
        finishing = work
        return await work.value
    }

    /// Stops everything at once; no more callbacks after this returns.
    public func cancel() {
        cancelled = true
        starting?.cancel()
        sinkBox.reset()
        audio.stop()
        engine?.cancel()
        engine = nil
        started = false
        #if os(iOS)
        Self.deactivateSession()
        #endif
    }

    // MARK: Private

    private func live(_ id: Int) -> Bool { id == session && !cancelled }

    private func run(session id: Int) async throws {
        #if os(macOS)
        if SpeechPermissions.responsibleAppMissingUsage() { throw SpeechError.launchedFromTerminal }
        // Without an input device AVAudioEngine raises an Objective-C exception, which can't be caught in Swift.
        guard let device = InputDevices.resolve(inputChoice) else { throw SpeechError.noMicrophone }
        #else
        let device: InputDevice? = nil
        #endif
        try await SpeechPermissions.authorize()
        guard live(id) else { return }

        let engine = try await makeEngine()
        guard live(id) else { engine.cancel(); return }
        let terms = Vocabulary.clean(vocabulary)
        polish = Polish(terms: terms)
        engine.onText = { [weak self] text in
            guard let self, self.live(id) else { return }
            let shown = self.polish.apply(text)
            self.latest = shown
            self.onText(shown)
        }
        engine.onFailure = { [weak self] error in self?.fail(error, session: id) }
        self.engine = engine

        do {
            #if os(iOS)
            try Self.activateSession()
            #endif
            sinkBox.reset()
            let format = try startAudio(device: device, session: id)
            let sink = try await engine.begin(format: format, vocabulary: terms)
            guard live(id) else { return }
            sinkBox.set(sink)
            started = true
            if pendingChange {
                pendingChange = false
                inputChanged(session: id)
            }
        } catch {
            if live(id) { cancel() }
            throw error as? SpeechError ?? .audio(error.localizedDescription)
        }
    }

    private func startAudio(device: InputDevice?, session id: Int) throws -> AVAudioFormat {
        let box = sinkBox
        return try audio.start(device: device, sink: { box.send($0) },
                               level: { [weak self] value in
                                   guard let self, self.live(id), self.finishing == nil else { return }
                                   self.onLevel(value)
                               },
                               changed: { [weak self] in self?.inputChanged(session: id) })
    }

    private func makeEngine() async throws -> SpeechEngine {
        if #available(macOS 26.0, iOS 26.0, *), let ready = await AnalyzerEngine.readyLocale(for: locale) {
            engineKind = .analyzer
            return AnalyzerEngine(locale: ready)
        }
        if #available(macOS 26.0, iOS 26.0, *) {
            // The newer model isn't here yet: fetch it for next time, and use the older engine now.
            let locale = locale
            Task.detached(priority: .utility) { _ = await AnalyzerEngine.install(for: locale) }
        }
        engineKind = .recognizer
        return try RecognizerEngine(locale: locale)
    }

    private func complete(session id: Int) async -> String {
        // A start still on its way (permissions, the engine warming up) finishes first: its held audio goes in.
        if let starting { _ = try? await starting.value }
        guard live(id), let engine, started else {
            if id == session { cancel() }
            return latest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try? await Task.sleep(for: tail)
        // Every await may have seen a cancel or a newer session: touch nothing that belongs to it.
        guard live(id) else { return latest.trimmingCharacters(in: .whitespacesAndNewlines) }
        sinkBox.reset()
        audio.stop()
        let text = polish.apply(await engine.finish(timeout: finalTimeout))
        if id == session {
            self.engine = nil
            started = false
            #if os(iOS)
            Self.deactivateSession()
            #endif
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Like the island always did: a failure is the person's news only while nothing was heard. Once there are
    /// words, `finish()` still returns them.
    private func fail(_ error: SpeechError, session id: Int) {
        guard live(id), failure == nil else { return }
        failure = error
        if latest.isEmpty, finishing == nil { onFailure(error) }
    }

    /// The input changed under the engine (it stopped itself): listen on the device the choice picks now.
    private func inputChanged(session id: Int) {
        guard live(id), finishing == nil, let engine else { return }
        guard started else {
            pendingChange = true
            return
        }
        let lost = audio.device?.name
        restarts += 1
        guard restarts <= Self.maxRestarts else {
            audio.stop()
            fail(.audio("The microphone kept changing, so Coral stopped listening."), session: id)
            return
        }
        sinkBox.reset()
        #if os(macOS)
        guard let device = InputDevices.resolve(inputChoice) else {
            audio.stop()
            fail(.inputLost(lost), session: id)
            return
        }
        #else
        let device: InputDevice? = nil
        #endif
        do {
            let format = try startAudio(device: device, session: id)
            Task { [weak self] in
                do {
                    let sink = try await engine.switchInput(format: format)
                    guard let self, self.live(id), self.finishing == nil else { return }
                    self.sinkBox.set(sink)
                } catch {
                    self?.fail(error as? SpeechError ?? .audio(error.localizedDescription), session: id)
                }
            }
        } catch {
            fail(error as? SpeechError ?? .inputLost(lost), session: id)
        }
    }

    #if os(iOS)
    private static func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            throw SpeechError.audio(error.localizedDescription)
        }
    }

    private static func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    #endif

    /// Where the tap sends audio. Holds what arrives before the engine is ready (up to about 10 s), so the first word
    /// isn't lost while the engine starts.
    final class SinkBox: @unchecked Sendable {
        private let lock = NSLock()
        private var sink: AudioSink?
        private var held: [AVAudioPCMBuffer] = []
        static let maxHeld = 500

        func send(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            guard let sink else {
                if held.count < Self.maxHeld { held.append(buffer) }
                lock.unlock()
                return
            }
            lock.unlock()
            sink(buffer)
        }

        /// Starts sending to `sink`, after everything held. The tap keeps holding while the backlog replays, so the
        /// sink never runs on two threads at once and audio stays in order.
        func set(_ sink: @escaping AudioSink) {
            while true {
                lock.lock()
                let backlog = held
                held = []
                if backlog.isEmpty {
                    self.sink = sink
                    lock.unlock()
                    return
                }
                lock.unlock()
                backlog.forEach(sink)
            }
        }

        func reset() {
            lock.lock()
            sink = nil
            held = []
            lock.unlock()
        }
    }
}
