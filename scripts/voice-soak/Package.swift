// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "voice-soak",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/rsperko/FluidAudio.git", revision: "3d59a7b1c9e713f334017df25c2dc3a09d051c43"),
    ],
    targets: [
        .executableTarget(name: "voice-soak", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
