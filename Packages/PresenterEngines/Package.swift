// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterEngines",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterEngines", targets: ["PresenterEngines"])],
    dependencies: [.package(path: "../PresenterCore"), .package(path: "../PresenterPlayers")],
    targets: [
        .target(name: "PresenterEngines", dependencies: ["PresenterCore", "PresenterPlayers"]),
        .testTarget(name: "PresenterEnginesTests", dependencies: ["PresenterEngines"]),
    ]
)
