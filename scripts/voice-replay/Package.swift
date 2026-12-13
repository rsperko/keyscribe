// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "voice-replay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/rsperko/FluidAudio.git", revision: "2c5ee11bb615068dece06869784579847a95ca66"),
    ],
    targets: [
        .executableTarget(name: "voice-replay", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
