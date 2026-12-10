// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MytaPhone",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "Engine", targets: ["Engine"]),
        .library(name: "Develop", targets: ["Develop"]),
    ],
    targets: [
        .target(
            name: "Engine",
            path: "Sources/Engine"
        ),
        .target(
            name: "Develop",
            path: "Sources/Develop"
        ),
        .testTarget(
            name: "EngineTests",
            dependencies: ["Engine"],
            path: "Tests"
        ),
    ]
)
