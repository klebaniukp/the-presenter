// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "clicker-capture",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ClickerKit"),
        .executableTarget(name: "clicker-spike", dependencies: ["ClickerKit"]),
        .testTarget(name: "ClickerKitTests", dependencies: ["ClickerKit"]),
    ],
    swiftLanguageModes: [.v6]
)
