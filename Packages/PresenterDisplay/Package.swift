// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterDisplay",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterDisplay", targets: ["PresenterDisplay"])],
    dependencies: [.package(path: "../PresenterCore")],
    targets: [
        .target(name: "PresenterDisplay", dependencies: ["PresenterCore"]),
        .testTarget(name: "PresenterDisplayTests", dependencies: ["PresenterDisplay"]),
    ]
)
