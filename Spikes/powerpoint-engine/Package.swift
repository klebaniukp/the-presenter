// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PowerPointSpike",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "powerpoint-spike", targets: ["powerpoint-spike"])
    ],
    dependencies: [.package(path: "../engine-kit")],
    targets: [
        .executableTarget(
            name: "powerpoint-spike",
            dependencies: [.product(name: "EngineKit", package: "engine-kit")],
            // The bundle identifier and the Apple Events usage text, inside the executable.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "\(Context.packageDirectory)/Info.plist",
                ])
            ]),
        .testTarget(
            name: "PowerPointSpikeTests",
            dependencies: [
                "powerpoint-spike",
                .product(name: "EngineKit", package: "engine-kit"),
                .product(name: "EngineKitTesting", package: "engine-kit"),
            ],
            exclude: ["Fixtures"]),
    ]
)
