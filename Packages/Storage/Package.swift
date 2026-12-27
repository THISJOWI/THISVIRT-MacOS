// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Storage",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Storage", targets: ["Storage"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../Persistence")
    ],
    targets: [
        .target(
            name: "Storage",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "Persistence", package: "Persistence")
            ]
        ),
        .testTarget(
            name: "StorageTests",
            dependencies: ["Storage"]
        )
    ]
)
