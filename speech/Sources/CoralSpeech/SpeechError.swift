import Foundation

/// Why listening can't start or stopped working. The cases are what the person can act on.
public enum SpeechError: Error, Equatable, Sendable {
    case micDenied
    case speechDenied
    /// On-device recognition isn't available for this language (associated: the language's display name).
    case onDeviceUnavailable(String)
    /// On-device recognition fails because Dictation is off (the old recognizer needs it for its model).
    case dictationOff
    /// Anything else, in words the person can read.
    case audio(String)

    static let noMicrophone = SpeechError.audio(
        "No microphone is connected. Connect one, like AirPods or a headset, then try again.")
    static let launchedFromTerminal = SpeechError.audio(
        "Coral was started from a terminal, so macOS won't let it listen. Open it from Finder or with `open`.")
    static func inputLost(_ name: String?) -> SpeechError {
        .audio("\(name ?? "The microphone") was disconnected.")
    }
}

/// A recognition error as plain values, so it can cross from the speech thread to the main actor.
public struct RecognitionError: Equatable, Sendable {
    public let domain: String
    public let code: Int
    public let description: String

    public init(domain: String, code: Int, description: String) {
        self.domain = domain
        self.code = code
        self.description = description
    }

    public init(_ error: Error) {
        let e = error as NSError
        self.init(domain: e.domain, code: e.code, description: e.localizedDescription)
    }

    public static let assistantDomain = "kAFAssistantErrorDomain"
    /// "No speech detected": nothing was heard, which isn't a failure.
    public static let noSpeech = 1110
    /// The request was cancelled (by Coral finishing or cancelling).
    public static let cancelledCodes: Set<Int> = [203, 216, 301]
    public static let localDomain = "kLSRErrorDomain"
    /// "Siri and Dictation are disabled".
    public static let localDisabled = 201

    /// What the person should be told, or nil when it just means nothing was said (or Coral stopped it).
    public var failure: SpeechError? {
        if domain == Self.assistantDomain {
            if code == Self.noSpeech || Self.cancelledCodes.contains(code) { return nil }
            return .dictationOff
        }
        if domain == Self.localDomain, code == Self.localDisabled { return .dictationOff }
        return .audio(description)
    }
}
