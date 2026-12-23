// swift-tools-version: 6.2
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "ReferatCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ReferatCore", targets: ["ReferatCore"]),
        .library(name: "ReferatTranscription", targets: ["ReferatTranscription"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"]),
    ],
    targets: [
        .target(name: "ReferatCore", swiftSettings: v5),
        // Ferdig bygg fra whisper.cpp. v1.9.6 har ikke xcframework, derfor nightly låst med sjekksum.
        .binaryTarget(name: "whisper",
                      url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
                      checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"),
        .target(name: "ReferatTranscription",
                dependencies: ["ReferatCore", "whisper", .product(name: "WhisperKit", package: "argmax-oss-swift"),
                               .product(name: "FluidAudio", package: "FluidAudio")],
                swiftSettings: v5),
        .executableTarget(name: "referat-probe", dependencies: ["ReferatCore"], swiftSettings: v5),
        .executableTarget(name: "referat-transcribe", dependencies: ["ReferatTranscription"], swiftSettings: v5),
        .testTarget(name: "ReferatCoreTests", dependencies: ["ReferatCore"], swiftSettings: v5),
        .testTarget(name: "ReferatTranscriptionTests", dependencies: ["ReferatTranscription"], swiftSettings: v5),
    ]
)
