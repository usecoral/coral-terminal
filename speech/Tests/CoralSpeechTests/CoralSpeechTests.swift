import Foundation
import Testing
@testable import CoralSpeech

@Suite struct TranscriptTests {
    @Test func joinsPiecesAndLiveTail() {
        var t = Transcript()
        t.set("run the tests", at: 0)
        t.setLive("again")
        #expect(t.text == "run the tests again")
        t.settle("again please")
        #expect(t.text == "run the tests again please")
        #expect(t.live.isEmpty)
    }

    @Test func rewritesAPieceInPlaceAndSkipsBlanks() {
        var t = Transcript()
        t.set("first", at: 0)
        t.set("third", at: 2)
        #expect(t.text == "first third")
        t.set("  first, fixed ", at: 0)
        #expect(t.text == "first, fixed third")
        t.set("x", at: -1)
        #expect(t.pieces.count == 3)
    }
}

@Suite struct VocabularyTests {
    @Test func addsStemsDedupesAndCaps() {
        let out = Vocabulary.clean(["Sources/SurfaceView.swift", "surfaceview.swift", "  ", "pnpm", ".env", "CLAUDE.md"])
        #expect(out == ["SurfaceView.swift", "SurfaceView", "pnpm", ".env", "CLAUDE.md", "CLAUDE"])
        #expect(Vocabulary.clean((0..<300).map { "word\($0)" }).count == Vocabulary.limit)
        #expect(Vocabulary.clean([String(repeating: "a", count: 61)]).isEmpty)
    }
}

@Suite struct CodingVocabularyTests {
    @Test func fixedWordsFirstThenNamesWithoutFolders() {
        let terms = Vocabulary.coding(["CoralTerminal/Engine/SurfaceView.swift", "docs/", "README.md", "hawkins"])
        #expect(terms.first == "Claude Code")
        #expect(terms.contains("pnpm"))
        #expect(terms.contains("SurfaceView.swift"))
        #expect(terms.contains("SurfaceView"))
        #expect(terms.contains("hawkins"))
        #expect(!terms.contains("docs/"))
        // README is already a fixed word; README.md still adds the file name.
        #expect(terms.filter { $0.lowercased() == "readme" }.count == 1)
        #expect(terms.contains("README.md"))
    }

    @Test func staysWithinTheEngineBudget() {
        let files = (0..<500).map { "Sources/File\($0).swift" }
        #expect(Vocabulary.coding(files).count <= Vocabulary.limit)
    }
}

@Suite struct PolishTests {
    let polish = Polish(terms: Vocabulary.coding(["SurfaceView.swift", "web"]))

    @Test func fixesWhatTheRecognizerHeard() {
        #expect(polish.apply("Run PNPM test in the walk tree.") == "Run pnpm test in the worktree.")
        #expect(polish.apply("Open surfaceview.swift and read claude dot md") == "Open SurfaceView.swift and read CLAUDE.md")
        #expect(polish.apply("ask cloud code, then check the json and dot env") == "ask Claude Code, then check the JSON and .env")
        #expect(polish.apply("Work  tree") == "worktree")
        #expect(polish.apply("Run p.m. test in the worktree.") == "Run pnpm test in the worktree.")
        #expect(polish.apply("PM install and n p m run dev") == "pnpm install and npm run dev")
        // From the 90-second live test (2026-12-21).
        #expect(polish.apply("First, open surface view.swift, then read cloud.md") ==
                "First, open SurfaceView.swift, then read CLAUDE.md")
        #expect(polish.apply("check that the Jason config still loads") == "check that the JSON config still loads")
        #expect(polish.apply("look at surface view dot swift") == "look at SurfaceView.swift")
    }

    @Test func leavesPlainWordsAndPartsOfWordsAlone() {
        // A sentence-start capital on a plain word stays; "web" is a project, not a spelling.
        #expect(polish.apply("Git status, then Web.") == "Git status, then Web.")
        #expect(polish.apply("npmjs and pnpmfile") == "npmjs and pnpmfile")
        #expect(polish.apply("a walk outside") == "a walk outside")
        // A time stays a time: no command word after it.
        #expect(polish.apply("Ship it at 3 p.m. today, PM me") == "Ship it at 3 p.m. today, PM me")
        #expect(polish.apply("Ask Jason about it") == "Ask Jason about it")
        #expect(polish.apply("the surface view looks off") == "the surface view looks off")
    }

    @Test func misheardOnlyForTermsInTheVocabulary() {
        #expect(Polish(terms: ["hello"]).apply("walk tree") == "walk tree")
    }
}

@Suite struct LocaleTests {
    @Test func picksTheClosestSupportedLocale() {
        let supported = ["en-US", "en-GB", "he-IL", "fr-FR", "fr-CA"]
        func pick(_ id: String) -> String { SpeechLocale.pick(current: Locale(identifier: id), supported: supported).identifier }
        #expect(pick("en_GB") == "en-GB")
        #expect(pick("en_IL") == "en-US")
        #expect(pick("fr_BE") == "fr-CA")
        #expect(pick("ja_JP") == "en-US")
    }
}

@Suite struct InputChoiceTests {
    let builtIn = InputDevice(deviceID: 1, uid: "BuiltIn", name: "MacBook Pro Microphone", transport: .builtIn)
    let pods = InputDevice(deviceID: 2, uid: "Pods", name: "AirPods", transport: .bluetooth)
    let usb = InputDevice(deviceID: 3, uid: "USB", name: "Yeti", transport: .usb)

    @Test func automaticAvoidsOnlyBluetooth() {
        #expect(InputDevice.resolve(.automatic, devices: [pods, builtIn], systemDefault: pods) == builtIn)
        // A USB microphone the person picked as default stays.
        #expect(InputDevice.resolve(.automatic, devices: [builtIn, usb], systemDefault: usb) == usb)
        // A Mac mini has no built-in microphone: Bluetooth it is.
        #expect(InputDevice.resolve(.automatic, devices: [pods], systemDefault: pods) == pods)
        #expect(InputDevice.resolve(.systemDefault, devices: [pods, builtIn], systemDefault: pods) == pods)
    }

    @Test func aMissingDeviceFallsBackToTheDefault() {
        #expect(InputDevice.resolve(.device(uid: "USB"), devices: [builtIn, usb], systemDefault: builtIn) == usb)
        #expect(InputDevice.resolve(.device(uid: "Gone"), devices: [builtIn, usb], systemDefault: usb) == usb)
        #expect(InputDevice.resolve(.systemDefault, devices: [], systemDefault: nil) == nil)
    }

    @Test func choiceRoundTripsThroughJSON() throws {
        let choice = InputChoice.device(uid: "Pods")
        let data = try JSONEncoder().encode(choice)
        #expect(try JSONDecoder().decode(InputChoice.self, from: data) == choice)
    }
}

@Suite struct RecognitionErrorTests {
    func err(_ domain: String, _ code: Int) -> RecognitionError {
        RecognitionError(domain: domain, code: code, description: "desc")
    }

    @Test func mapsWhatThePersonCanActOn() {
        #expect(err(RecognitionError.assistantDomain, 1110).failure == nil)
        #expect(err(RecognitionError.assistantDomain, 216).failure == nil)
        #expect(err(RecognitionError.assistantDomain, 1700).failure == .dictationOff)
        #expect(err(RecognitionError.localDomain, 201).failure == .dictationOff)
        #expect(err("Other", 5).failure == .audio("desc"))
    }
}

@Suite struct LoudnessTests {
    @Test func silenceIsZeroAndLoudIsOne() {
        let quiet = [Float](repeating: 0, count: 64)
        let loud = [Float](repeating: 0.5, count: 64)
        #expect(quiet.withUnsafeBufferPointer(Loudness.level) == 0)
        #expect(loud.withUnsafeBufferPointer(Loudness.level) == 1)
        #expect([Float]().withUnsafeBufferPointer(Loudness.level) == 0)
    }
}

@Suite struct TimeoutTests {
    @Test func givesUpOnSlowWork() async {
        let fast = await withTimeout(.seconds(2)) {}
        let slow = await withTimeout(.milliseconds(50)) { try? await Task.sleep(for: .seconds(5)) }
        #expect(fast)
        #expect(!slow)
    }
}

import AVFoundation

@Suite struct SinkBoxTests {
    final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [AVAudioFrameCount] = []
        func add(_ n: AVAudioFrameCount) { lock.lock(); frames.append(n); lock.unlock() }
        var all: [AVAudioFrameCount] { lock.lock(); defer { lock.unlock() }; return frames }
    }

    func buffer(_ frames: AVAudioFrameCount) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        b.frameLength = frames
        return b
    }

    @Test func holdsUntilSetThenKeepsOrderWhileAudioKeepsComing() async {
        let box = SpeechSession.SinkBox()
        let got = Collected()
        for i in 1...50 { box.send(buffer(AVAudioFrameCount(i))) }
        // The audio thread keeps sending while the backlog replays.
        let feeder = Task.detached {
            for i in 51...400 { box.send(self.buffer(AVAudioFrameCount(i))) }
        }
        box.set { got.add($0.frameLength) }
        await feeder.value
        #expect(got.all == (1...400).map { AVAudioFrameCount($0) })
    }

    @Test func resetDropsHeldAudio() {
        let box = SpeechSession.SinkBox()
        let got = Collected()
        box.send(buffer(1))
        box.reset()
        box.set { got.add($0.frameLength) }
        box.send(buffer(2))
        #expect(got.all == [2])
    }
}
