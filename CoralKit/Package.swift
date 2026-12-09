// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoralKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "CoralKit", targets: ["CoralKit"]),
        .library(name: "CoralHistory", targets: ["CoralHistory"]),
        .library(name: "CoralParts", targets: ["CoralParts"]),
        .library(name: "CoralCrash", targets: ["CoralCrash"]),
        .library(name: "CoralCrashHandler", targets: ["CoralCrashHandler"]),
        .library(name: "CoralUsage", targets: ["CoralUsage"]),
        .executable(name: "coral-svg-fuzz", targets: ["CoralSVGFuzz"]),
    ],
    dependencies: [
        // CryptoKit for Linux (the server relay); kept below 5 as Coral's own build pins it.
        .package(url: "https://github.com/apple/swift-crypto.git", "4.5.2"..<"5.0.0"),
    ],
    targets: [
        // Dependency-free on Apple platforms: models, envelope and crypto.
        .target(name: "CoralKit", dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        // Readers for agent transcripts (Claude Code, Codex, Copilot, OpenCode, Grok), shared by Coral and Coral Terminal.
        .target(name: "CoralHistory", dependencies: ["CoralKit"]),
        // Parts (docs/36-parts-architecture.md §18.4): manifests, the view tree and its diff, block descriptors and
        // version ranges, shared by Coral Terminal, Coral and the iPhone. No UI, no I/O.
        .target(name: "CoralParts", dependencies: ["CoralKit"]),
        // Crash reports (docs/15-crash-reports.md), shared by Coral and Coral Terminal: the allow-list report, finding
        // the last crash, and sending it. macOS only.
        .target(name: "CoralCrash", dependencies: ["CoralCrashHandler"]),
        // The async-signal-safe handler that writes a crash note. Plain C, no dependencies. Coral Terminal's pty host
        // installs it, with CoralCrash for the note's header (CrashMachine).
        .target(name: "CoralCrashHandler"),
        // Each agent tool's plan and limits (Claude Code, Codex, Copilot, Grok), read from the tool's own account on this
        // Mac, shared by Coral's island and Coral Terminal's top bar. macOS only.
        .target(name: "CoralUsage", dependencies: ["CoralKit"]),
        // Fuzzes Coral's own SVG reader (V1.4) as its own process: a trap here never reaches the app's crash alert.
        // `swift run coral-svg-fuzz fuzz <fixtures folder> [seconds]`, or `render <file.svg> <out.png>`.
        .executableTarget(name: "CoralSVGFuzz", dependencies: ["CoralParts"]),
        .testTarget(name: "CoralKitTests", dependencies: ["CoralKit"]),
        .testTarget(name: "CoralHistoryTests", dependencies: ["CoralHistory", "CoralKit"]),
        .testTarget(name: "CoralPartsTests", dependencies: ["CoralParts", "CoralKit"], resources: [.copy("Fixtures")]),
        .testTarget(name: "CoralCrashTests", dependencies: ["CoralCrash"], resources: [.copy("crash-sample.ips")]),
    ],
    swiftLanguageModes: [.v6]
)
