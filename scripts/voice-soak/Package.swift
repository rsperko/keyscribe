// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "voice-soak",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/rsperko/FluidAudio.git", revision: "c2279cf4381767b68d90e483b755629ebb0fadaa"),
    ],
    targets: [
        .executableTarget(name: "voice-soak", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
