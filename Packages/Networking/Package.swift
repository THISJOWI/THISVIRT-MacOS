// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Networking",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Networking", targets: ["Networking"]),
        .executable(name: "vmnet-spike", targets: ["VmnetSpike"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../Persistence"),
        .package(path: "../AppleBackend"),
        .package(path: "../Activity")
    ],
    targets: [
        .target(
            name: "Networking",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "AppleBackend", package: "AppleBackend"),
                .product(name: "Activity", package: "Activity")
            ],
            linkerSettings: [.linkedFramework("vmnet")]
        ),
        .executableTarget(
            name: "VmnetSpike",
            dependencies: ["Networking"]
        ),
        .testTarget(
            name: "NetworkingTests",
            dependencies: ["Networking"]
        )
    ]
)
