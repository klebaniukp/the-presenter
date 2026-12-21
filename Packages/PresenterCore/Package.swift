// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterCore", targets: ["PresenterCore"])],
    dependencies: [],
    targets: [
        .target(name: "PresenterCore", dependencies: []),
        .testTarget(name: "PresenterCoreTests", dependencies: ["PresenterCore"]),
    ]
)
