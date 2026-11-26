// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SmartDock",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "SmartDock", targets: ["SmartDock"])
    ],
    targets: [
        .executableTarget(
            name: "SmartDock",
            path: "Sources/SmartDock"
        )
    ]
)
