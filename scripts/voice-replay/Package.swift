// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "voice-replay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/rsperko/FluidAudio.git", revision: "45656095521d78850951009a8e3ab5fdee7df748"),
    ],
    targets: [
        .executableTarget(name: "voice-replay", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
