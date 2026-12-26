// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Console",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Console", targets: ["Console"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../AppleBackend")
    ],
    targets: [
        .target(
            name: "Console",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "AppleBackend", package: "AppleBackend")
            ]
        ),
        .testTarget(
            name: "ConsoleTests",
            dependencies: ["Console"]
        )
    ]
)
