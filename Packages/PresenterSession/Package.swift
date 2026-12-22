// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterSession",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterSession", targets: ["PresenterSession"])],
    dependencies: [
        .package(path: "../PresenterCore"), .package(path: "../PresenterLibrary"), .package(path: "../PresenterPlayers"),
    ],
    targets: [
        .target(name: "PresenterSession", dependencies: ["PresenterCore", "PresenterLibrary"]),
        // The players are only for the tests: the app passes a factory in.
        .testTarget(name: "PresenterSessionTests",
                    dependencies: ["PresenterSession", "PresenterCore", "PresenterPlayers"]),
    ]
)
