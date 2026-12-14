// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "voice-replay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/rsperko/FluidAudio.git", revision: "8ef7dc3d2e94cf8de85537cb47e17235fba256df"),
    ],
    targets: [
        .executableTarget(name: "voice-replay", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
