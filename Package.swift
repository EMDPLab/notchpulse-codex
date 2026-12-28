// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotchPulse",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "SidePulseCore"),
        .target(name: "PulseMonitor", dependencies: ["SidePulseCore"]),
        .executableTarget(name: "NotchPulse", dependencies: ["PulseMonitor", "SidePulseCore"]),
        .executableTarget(name: "sidepulse", dependencies: ["SidePulseCore"]),
        .testTarget(name: "SidePulseCoreTests", dependencies: ["SidePulseCore"]),
        .testTarget(name: "PulseMonitorTests", dependencies: ["PulseMonitor", "SidePulseCore"])
    ],
    swiftLanguageModes: [.v5]
)
