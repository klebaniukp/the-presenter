// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PresenterInput",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PresenterInput", targets: ["PresenterInput"])],
    dependencies: [.package(path: "../PresenterCore")],
    targets: [
        .target(name: "PresenterInput", dependencies: ["PresenterCore"]),
        .testTarget(name: "PresenterInputTests", dependencies: ["PresenterInput"]),
    ]
)
