// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Monitoring",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Monitoring", targets: ["Monitoring"])
    ],
    dependencies: [
        .package(path: "../Domain")
    ],
    targets: [
        .target(
            name: "Monitoring",
            dependencies: [
                .product(name: "Domain", package: "Domain")
            ]
        ),
        .testTarget(
            name: "MonitoringTests",
            dependencies: ["Monitoring"]
        )
    ]
)
