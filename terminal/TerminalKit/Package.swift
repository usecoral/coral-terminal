// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TerminalKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TerminalKit", targets: ["TerminalKit"]),
        .library(name: "TerminalKitSpawn", targets: ["TerminalKitSpawn"]),
        .library(name: "TerminalKitRing", targets: ["TerminalKitRing"]),
    ],
    targets: [
        .target(name: "TerminalKit", dependencies: ["TerminalKitRing"]),
        // C for what Swift can't say directly: atomics on shared memory, an unnamed shm object, fd passing.
        .target(name: "TerminalKitRing"),
        // C on purpose: Swift must not fork, and the forked child may only make async-signal-safe calls.
        .target(name: "TerminalKitSpawn"),
        .testTarget(name: "TerminalKitTests", dependencies: ["TerminalKit"]),
    ]
)
