// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotchPulse",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.1")
    ],
    targets: [
        .target(name: "SidePulseCore"),
        .target(name: "PulseMonitor", dependencies: ["SidePulseCore"]),
        .executableTarget(name: "NotchPulse", dependencies: [
            "PulseMonitor", "SidePulseCore", .product(name: "Sparkle", package: "Sparkle")
        ], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
        ]),
        .executableTarget(name: "sidepulse", dependencies: ["SidePulseCore"]),
        .testTarget(name: "SidePulseCoreTests", dependencies: ["SidePulseCore"]),
        .testTarget(name: "PulseMonitorTests", dependencies: ["PulseMonitor", "SidePulseCore"])
    ],
    swiftLanguageModes: [.v5]
)
