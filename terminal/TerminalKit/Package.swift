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
        // Missions (missions-plan.md MS0.3) and Memory (docs/44-memory-in-terminal.md MEM3.1): built in debug only,
        // matching project.yml until MS12 and MEM6 turn them on in Release.
        .target(name: "TerminalKit", dependencies: ["TerminalKitRing"],
                swiftSettings: [.define("MISSIONS", .when(configuration: .debug)),
                                .define("CORAL_MEMORY", .when(configuration: .debug))]),
        // C for what Swift can't say directly: atomics on shared memory, an unnamed shm object, fd passing.
        .target(name: "TerminalKitRing"),
        // C on purpose: Swift must not fork, and the forked child may only make async-signal-safe calls.
        .target(name: "TerminalKitSpawn"),
        .testTarget(name: "TerminalKitTests", dependencies: ["TerminalKit"],
                    swiftSettings: [.define("MISSIONS", .when(configuration: .debug)),
                                    .define("CORAL_MEMORY", .when(configuration: .debug))]),
    ]
)
