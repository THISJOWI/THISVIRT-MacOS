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
    targets: [
        .target(name: "Console")
    ]
)
