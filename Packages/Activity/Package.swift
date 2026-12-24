// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Activity",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Activity", targets: ["Activity"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../Persistence")
    ],
    targets: [
        .target(
            name: "Activity",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "Persistence", package: "Persistence")
            ]
        ),
        .testTarget(
            name: "ActivityTests",
            dependencies: [
                "Activity",
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "Domain", package: "Domain")
            ]
        )
    ]
)
