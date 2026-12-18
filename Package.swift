// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CodexPulse",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CodexPulse", targets: ["CodexPulse"])],
    targets: [
        .target(name: "PulseCore"),
        .target(name: "PulseLaunch"),
        .executableTarget(name: "PulseGuard"),
        .executableTarget(name: "CodexPulse", dependencies: ["PulseCore", "PulseLaunch"]),
        .testTarget(name: "PulseCoreTests", dependencies: ["PulseCore"])
    ]
)
