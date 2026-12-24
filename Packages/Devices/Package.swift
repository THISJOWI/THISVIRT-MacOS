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
    targets: [
        .target(name: "Devices")
    ]
)
