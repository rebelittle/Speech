// swift-tools-version: 6.1
// Unit tests for CaptionPad's voice-matching rules, runnable on a Mac with `swift test` from this folder.
// The app itself is built from CaptionPad.xcodeproj; this package compiles only its model-free logic.
import PackageDescription

let package = Package(
    name: "CaptionPadLogic",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SpeakerMatching", path: "CaptionPad", sources: ["SpeakerMatcher.swift"]),
        .testTarget(name: "SpeakerMatcherTests", dependencies: ["SpeakerMatching"], path: "Tests/SpeakerMatcherTests"),
    ],
    swiftLanguageModes: [.v5]
)
