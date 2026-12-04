// swift-tools-version:5.9
// Pinned to 5.9 deliberately: this keeps the Swift 5 concurrency-checking
// language mode even when built with a newer (Swift 6) compiler, since
// Swift 6's stricter concurrency checks are an extra source of surprise
// errors this blind-written code hasn't been checked against. Can move to
// a newer tools-version later once the app builds clean and someone wants
// to actually adopt Swift 6 strict concurrency on purpose.
import PackageDescription

let package = Package(
    name: "OpenVoice",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "OpenVoice",
            path: "Sources/OpenVoice",
            resources: [.copy("Resources/openvoice-mark.svg")]
        )
    ]
)
