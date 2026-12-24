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
    targets: [
        .target(name: "Activity")
    ]
)
