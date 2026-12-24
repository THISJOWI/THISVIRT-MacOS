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
    targets: [
        .target(name: "Installation")
    ]
)
