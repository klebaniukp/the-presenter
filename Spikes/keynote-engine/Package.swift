// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeynoteSpike",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "keynote-spike", targets: ["keynote-spike"])
    ],
    dependencies: [
        .package(path: "../engine-kit")
    ],
    targets: [
        .target(
            name: "KeynoteSpikeKit",
            dependencies: [.product(name: "EngineKit", package: "engine-kit")]),
        .executableTarget(
            name: "keynote-spike",
            dependencies: ["KeynoteSpikeKit", .product(name: "EngineKit", package: "engine-kit")],
            // The Info.plist gives the bare tool a bundle identifier and the Apple Events usage text.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "\(Context.packageDirectory)/Info.plist",
                ])
            ]),
        .testTarget(
            name: "KeynoteSpikeKitTests",
            dependencies: [
                "KeynoteSpikeKit",
                .product(name: "EngineKit", package: "engine-kit"),
                .product(name: "EngineKitTesting", package: "engine-kit"),
            ]),
    ]
)
