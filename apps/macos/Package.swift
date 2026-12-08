// swift-tools-version:6.0
// Swift 6 language mode: the compiler checks concurrency safety (data races) strictly.
import PackageDescription

let package = Package(
    name: "OpenVoice",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "OpenVoice",
            path: "Sources/OpenVoice"
        ),
        .testTarget(
            name: "OpenVoiceTests",
            dependencies: ["OpenVoice"],
            path: "Tests/OpenVoiceTests"
        ),
    ]
)
