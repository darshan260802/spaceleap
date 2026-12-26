// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacBot",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "MacBotCore"),
        .executableTarget(name: "MacBot", dependencies: ["MacBotCore"]),
        .testTarget(name: "MacBotCoreTests", dependencies: ["MacBotCore"]),
    ]
)
