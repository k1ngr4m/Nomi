// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NomiCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "NomiCore",
            targets: ["NomiCore"]
        ),
    ],
    targets: [
        .target(
            name: "NomiCore",
            path: "Sources/NomiCore"
        ),
        .testTarget(
            name: "NomiCoreTests",
            dependencies: ["NomiCore"],
            path: "Tests/NomiCoreTests"
        ),
    ]
)
