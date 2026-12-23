import CoralSpeech
import Foundation
import Observation

/// Talking instead of typing, for every place in the window that takes words (the Chat composer, Start, questions,
/// and a Terminal tab's agent). One microphone at a time: whoever starts it owns it until `finish()` or `cancel()`.
/// Words land in a draft the person can read and edit; nothing is sent from here. A Terminal tab's text goes in
/// with `WorkspaceWindowController.typeIntoAgent` (one bracketed paste and a Return, only while the agent is in
/// front), never key by key, so a word the engine rewrites never reaches the terminal twice.
///
/// Built on CoralSpeech, the library Coral HQ's island uses too. On-device only.
@MainActor @Observable
final class VoiceInput {
    static let shared = VoiceInput()

    /// Who holds the microphone, e.g. a tab id or "start"; nil when nobody listens.
    private(set) var owner: String?
    /// The words heard so far in this session.
    private(set) var text = ""
    /// Input loudness 0...1 while listening.
    private(set) var level: Float = 0
    /// Why the last session failed, if it did.
    private(set) var failure: SpeechError?
    /// Which microphone to use. `.automatic` keeps Bluetooth headphones out of their call mode when the Mac has a
    /// built-in microphone.
    var inputChoice: InputChoice = .automatic

    var isListening: Bool { owner != nil }
    /// Told when a session stops by itself with a failure (a microphone unplugged), after `failure` is set.
    @ObservationIgnored var onFailure: ((SpeechError) -> Void)?

    @ObservationIgnored private let session: SpeechSession

    init(session: SpeechSession = SpeechSession()) {
        self.session = session
        session.onText = { [weak self] in self?.text = $0 }
        session.onLevel = { [weak self] in self?.level = $0 }
        session.onFailure = { [weak self] error in
            guard let self else { return }
            self.failure = error
            self.session.cancel()
            self.owner = nil
            self.level = 0
            self.onFailure?(error)
        }
    }

    /// Starts listening for `owner` with `vocabulary` (`Vocabulary.coding` with the project's files, changed first). Takes the microphone from anyone
    /// else, whose words are dropped. False (and `failure` set) when it couldn't start.
    @discardableResult
    func start(owner: String, vocabulary: [String] = []) async -> Bool {
        if self.owner != nil { cancel() }
        self.owner = owner
        text = ""
        level = 0
        failure = nil
        session.inputChoice = inputChoice
        session.vocabulary = vocabulary
        do {
            try await session.start()
            return self.owner == owner
        } catch {
            if self.owner == owner { self.owner = nil }
            failure = error as? SpeechError ?? .audio(error.localizedDescription)
            return false
        }
    }

    /// Stops listening and returns the final words, trimmed; empty when `owner` doesn't hold the microphone.
    func finish(owner: String) async -> String {
        guard self.owner == owner else { return "" }
        let words = await session.finish()
        if self.owner == owner {
            self.owner = nil
            level = 0
            text = words
        }
        return words
    }

    /// Stops at once and drops the words.
    func cancel() {
        session.cancel()
        owner = nil
        level = 0
        text = ""
    }

    /// Fetches the newer speech model ahead of the first talk (macOS 26+; a system download, once).
    static func prepare() {
        Task.detached(priority: .utility) { await SpeechSession.prepare() }
    }
}
