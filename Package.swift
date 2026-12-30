// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Spaceleap",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Runs the natural reply voices. Only its speech part is built.
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.8", traits: ["TTS"]),
    ],
    targets: [
        .target(name: "AssistantCore"),
        // transcribe.cpp, which runs the speech models. The checksum pins this exact build.
        .binaryTarget(
            name: "CTranscribe",
            url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
            checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"
        ),
        // ONNX Runtime, which runs the voices of Indian languages. scripts/build-app.sh adds the library itself.
        .target(name: "COnnx", exclude: ["onnxruntime/LICENSE"]),
        .executableTarget(
            name: "Assistant",
            dependencies: ["AssistantCore", "COnnx", "CTranscribe", .product(name: "FluidAudio", package: "FluidAudio")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "AssistantCoreTests", dependencies: ["AssistantCore"], exclude: ["Fixtures"]),
    ]
)
