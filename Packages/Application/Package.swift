// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Application",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "Application", targets: ["Application"])
    ],
    targets: [
        .target(name: "Application")
    ]
)
