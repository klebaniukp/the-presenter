// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterLibrary",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterLibrary", targets: ["PresenterLibrary"])],
    dependencies: [.package(path: "../PresenterCore")],
    targets: [
        .target(name: "PresenterLibrary", dependencies: ["PresenterCore"]),
        .testTarget(name: "PresenterLibraryTests", dependencies: ["PresenterLibrary"]),
    ]
)
