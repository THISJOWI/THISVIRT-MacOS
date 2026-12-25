// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AppleBackend",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "AppleBackend", targets: ["AppleBackend"]),
        .executable(name: "linux-boot-spike", targets: ["LinuxBootSpike"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../Storage")
    ],
    targets: [
        .target(
            name: "AppleBackend",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "Storage", package: "Storage")
            ]
        ),
        // Feasibility spike (plan §5, §18 Phase 1): boots a Linux guest with a
        // real VZ configuration and records observed behavior. Runs against a
        // real host; ordinary CI must not depend on it (plan §17).
        .executableTarget(
            name: "LinuxBootSpike",
            dependencies: ["AppleBackend"]
        ),
        .testTarget(
            name: "AppleBackendTests",
            dependencies: [
                "AppleBackend",
                .product(name: "Domain", package: "Domain"),
                .product(name: "Storage", package: "Storage")
            ]
        )
    ]
)
