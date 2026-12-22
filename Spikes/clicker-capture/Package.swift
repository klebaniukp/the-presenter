// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "clicker-capture",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ClickerKit"),
        // Neither SpikeRun nor exit-harness imports IOKit or CoreGraphics: the harness cannot open a device.
        .target(name: "SpikeRun", dependencies: ["ClickerKit"]),
        .executableTarget(name: "clicker-spike", dependencies: ["ClickerKit", "SpikeRun"]),
        .executableTarget(name: "exit-harness", dependencies: ["ClickerKit", "SpikeRun"]),
        .testTarget(name: "ClickerKitTests", dependencies: ["ClickerKit"]),
    ],
    swiftLanguageModes: [.v6]
)
