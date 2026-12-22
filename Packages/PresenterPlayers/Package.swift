// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterPlayers",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterPlayers", targets: ["PresenterPlayers"])],
    dependencies: [.package(path: "../PresenterCore")],
    targets: [
        .target(name: "PresenterPlayers", dependencies: ["PresenterCore"]),
        .testTarget(name: "PresenterPlayersTests", dependencies: ["PresenterPlayers"]),
    ]
)
