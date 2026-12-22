// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "output-window",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "OutputWindowKit"),
        .executableTarget(name: "output-spike", dependencies: ["OutputWindowKit"]),
        .testTarget(name: "OutputWindowKitTests", dependencies: ["OutputWindowKit"]),
    ],
    swiftLanguageModes: [.v6]
)
