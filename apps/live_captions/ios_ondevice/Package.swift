// swift-tools-version: 6.1
// Mac tests for CaptionPad's voice recognition, run from this folder. The app is built from CaptionPad.xcodeproj;
// this package compiles only the voice recognition files.
//   swift test --filter SpeakerMatcherTests                         fast unit tests, no model
//   CAPTIONPAD_E2E=1 swift test --filter VoiceEndToEndTests         real model on synthetic conversations
import PackageDescription

let package = Package(
    name: "CaptionPadLogic",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.7")
    ],
    targets: [
        .target(
            name: "SpeakerMatching",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "CaptionPad",
            sources: [
                "SpeakerMatcher.swift",
                "SpeakerEmbedder.swift",
                "SpeakerProfileStore.swift",
                "SpeakerRecognizing.swift",
                "VoiceSpeakerRecognizer.swift",
            ]
        ),
        .testTarget(name: "SpeakerMatcherTests", dependencies: ["SpeakerMatching"], path: "Tests/SpeakerMatcherTests"),
        .testTarget(name: "VoiceEndToEndTests", dependencies: ["SpeakerMatching"], path: "Tests/VoiceEndToEndTests"),
    ],
    swiftLanguageModes: [.v5]
)
