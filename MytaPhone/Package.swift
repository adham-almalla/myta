// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MytaPhone",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "Engine", targets: ["Engine"]),
        .library(name: "Develop", targets: ["Develop"]),
    ],
    dependencies: [
        // libopus, the reference Opus decoder (Apple's turned the glasses' microphone into noise). User approved 2026-12-14.
        .package(url: "https://github.com/alta/swift-opus", revision: "6f3cb6bd3ffed1fe5f06d00a962d5c191a50daf8"),
    ],
    targets: [
        .target(
            name: "Engine",
            dependencies: [.product(name: "Copus", package: "swift-opus")],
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
