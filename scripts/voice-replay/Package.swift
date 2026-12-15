// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "voice-replay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/rsperko/FluidAudio.git", revision: "b4834b233c4ff5f999c34eb627289a6bb0c23612"),
    ],
    targets: [
        .executableTarget(name: "voice-replay", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
