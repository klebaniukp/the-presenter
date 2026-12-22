// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EngineKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EngineKit", targets: ["EngineKit"]),
        .library(name: "EngineKitTesting", targets: ["EngineKitTesting"]),
    ],
    dependencies: [],
    targets: [
        .target(name: "EngineKit", dependencies: []),
        .target(name: "EngineKitTesting", dependencies: ["EngineKit"]),
        .testTarget(name: "EngineKitTests", dependencies: ["EngineKit", "EngineKitTesting"]),
    ]
)
