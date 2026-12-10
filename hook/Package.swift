// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "coral-hook",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "coral-hook",
            path: "Sources/coral-hook"
        )
    ]
)
