// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Faber",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "FaberCore", targets: ["FaberCore"]),
        .executable(name: "faber", targets: ["FaberCLI"]),
        .executable(name: "FaberApp", targets: ["FaberApp"]),
    ],
    targets: [
        .target(
            name: "FaberCore",
            path: "Sources/FaberCore"
        ),
        .executableTarget(
            name: "FaberCLI",
            dependencies: ["FaberCore"],
            path: "Sources/FaberCLI"
        ),
        .executableTarget(
            name: "FaberApp",
            dependencies: ["FaberCore"],
            path: "Sources/FaberApp",
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "FaberCoreTests",
            dependencies: ["FaberCore"],
            path: "Tests/FaberCoreTests"
        ),
        .testTarget(
            name: "FaberCLITests",
            dependencies: ["FaberCore", "FaberCLI"],
            path: "Tests/FaberCLITests"
        ),
        .testTarget(
            name: "FaberAppTests",
            dependencies: ["FaberApp", "FaberCore"],
            path: "Tests/FaberAppTests"
        ),
    ]
)
