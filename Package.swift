// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Spaceleap",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "AssistantCore"),
        .executableTarget(name: "Assistant", dependencies: ["AssistantCore"]),
        .testTarget(name: "AssistantCoreTests", dependencies: ["AssistantCore"]),
    ]
)
