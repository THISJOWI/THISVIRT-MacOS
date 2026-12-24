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
    targets: [
        .target(name: "Monitoring")
    ]
)
