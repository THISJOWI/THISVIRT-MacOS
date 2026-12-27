// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Devices",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Devices", targets: ["Devices"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../AppleBackend")
    ],
    targets: [
        .target(
            name: "Devices",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "AppleBackend", package: "AppleBackend")
            ]
        ),
        .testTarget(
            name: "DevicesTests",
            dependencies: ["Devices"]
        )
    ]
)
