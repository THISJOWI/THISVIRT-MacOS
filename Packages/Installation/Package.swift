// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Installation",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Installation", targets: ["Installation"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../Persistence"),
        .package(path: "../AppleBackend"),
        .package(path: "../Storage")
    ],
    targets: [
        .target(
            name: "Installation",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "AppleBackend", package: "AppleBackend"),
                .product(name: "Storage", package: "Storage")
            ]
        ),
        .testTarget(
            name: "InstallationTests",
            dependencies: ["Installation"]
        )
    ]
)
