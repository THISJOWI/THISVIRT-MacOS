// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Application",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Application", targets: ["Application"]),
        .executable(name: "vm-creation-smoke", targets: ["VMCreationSmoke"])
    ],
    dependencies: [
        .package(path: "../Domain"),
        .package(path: "../Persistence"),
        .package(path: "../Activity"),
        .package(path: "../Storage"),
        .package(path: "../AppleBackend"),
        .package(path: "../Installation"),
        .package(path: "../Console"),
        .package(path: "../Networking"),
        .package(path: "../Devices")
    ],
    targets: [
        .target(
            name: "Application",
            dependencies: [
                .product(name: "Domain", package: "Domain"),
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "Activity", package: "Activity"),
                .product(name: "Storage", package: "Storage"),
                .product(name: "AppleBackend", package: "AppleBackend"),
                .product(name: "Installation", package: "Installation"),
                .product(name: "Networking", package: "Networking")
            ]
        ),
        // Real-host smoke runner (plan §18 Phase 3 exit: "install and reboot
        // supported guests"). Must be signed with the virtualization
        // entitlement via Scripts/run-creation-smoke.sh; not for ordinary CI.
        .executableTarget(
            name: "VMCreationSmoke",
            dependencies: [
                "Application",
                .product(name: "Domain", package: "Domain"),
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "Activity", package: "Activity"),
                .product(name: "Storage", package: "Storage"),
                .product(name: "AppleBackend", package: "AppleBackend"),
                .product(name: "Installation", package: "Installation"),
                .product(name: "Console", package: "Console"),
                .product(name: "Networking", package: "Networking"),
                .product(name: "Devices", package: "Devices")
            ]
        ),
        .testTarget(
            name: "ApplicationTests",
            dependencies: [
                "Application",
                .product(name: "Domain", package: "Domain"),
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "Activity", package: "Activity"),
                .product(name: "Storage", package: "Storage"),
                .product(name: "AppleBackend", package: "AppleBackend"),
                .product(name: "Installation", package: "Installation"),
                .product(name: "Devices", package: "Devices")
            ]
        )
    ]
)
