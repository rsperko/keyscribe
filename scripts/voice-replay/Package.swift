// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "voice-replay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/rsperko/FluidAudio.git", revision: "e5bb793867bc25e97b8a5d281dd8e89081fc2dda"),
    ],
    targets: [
        .executableTarget(name: "voice-replay", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
