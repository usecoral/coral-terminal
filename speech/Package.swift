// swift-tools-version: 6.0
import PackageDescription

/// Coral's one speech library: Coral Terminal, Coral HQ's island and, later, the iPhone
/// app all listen through it. On-device only: no audio leaves the device. Apple's engines only for now:
/// `SpeechAnalyzer` on macOS 26+, `SFSpeechRecognizer` before that.
let package = Package(
    name: "CoralSpeech",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "CoralSpeech", targets: ["CoralSpeech"]),
    ],
    targets: [
        .target(name: "CoralSpeech"),
        .testTarget(name: "CoralSpeechTests", dependencies: ["CoralSpeech"]),
    ],
    swiftLanguageModes: [.v6]
)
