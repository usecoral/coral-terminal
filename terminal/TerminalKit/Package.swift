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
        // Missions (missions-plan.md MS0.3): its verbs are built in debug only, like the app's MISSIONS in
        // project.yml. Turn both on together at MS12.
        .target(name: "TerminalKit", dependencies: ["TerminalKitRing"],
                swiftSettings: [.define("MISSIONS", .when(configuration: .debug))]),
        // C for what Swift can't say directly: atomics on shared memory, an unnamed shm object, fd passing.
        .target(name: "TerminalKitRing"),
        // C on purpose: Swift must not fork, and the forked child may only make async-signal-safe calls.
        .target(name: "TerminalKitSpawn"),
        .testTarget(name: "TerminalKitTests", dependencies: ["TerminalKit"],
                    swiftSettings: [.define("MISSIONS", .when(configuration: .debug))]),
    ]
)
