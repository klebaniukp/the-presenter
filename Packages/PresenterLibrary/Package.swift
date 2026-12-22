// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterLibrary",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterLibrary", targets: ["PresenterLibrary"])],
    dependencies: [.package(path: "../PresenterCore"), .package(path: "../PresenterPlayers")],
    targets: [
        .target(name: "PresenterLibrary", dependencies: ["PresenterCore", "PresenterPlayers"]),
        // The `presenter-fonts` tool for a show computer: its logic, and the program that only builds the real context.
        .target(name: "ShowSetup", dependencies: ["PresenterLibrary"]),
        .executableTarget(name: "presenter-fonts", dependencies: ["ShowSetup"]),
        .testTarget(name: "PresenterLibraryTests", dependencies: ["PresenterLibrary", "ShowSetup"]),
    ]
)
