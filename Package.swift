// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Gravity",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "AssistantCore"),
        .executableTarget(name: "Assistant", dependencies: ["AssistantCore"]),
        .testTarget(name: "AssistantCoreTests", dependencies: ["AssistantCore"]),
    ]
)
