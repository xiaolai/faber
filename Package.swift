// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IconSmith",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "IconSmithCore", targets: ["IconSmithCore"]),
        .executable(name: "icon-smith", targets: ["IconSmithCLI"]),
        .executable(name: "IconSmithApp", targets: ["IconSmithApp"]),
    ],
    targets: [
        .target(
            name: "IconSmithCore",
            path: "Sources/IconSmithCore"
        ),
        .executableTarget(
            name: "IconSmithCLI",
            dependencies: ["IconSmithCore"],
            path: "Sources/IconSmithCLI"
        ),
        .executableTarget(
            name: "IconSmithApp",
            dependencies: ["IconSmithCore"],
            path: "Sources/IconSmithApp"
        ),
        .testTarget(
            name: "IconSmithCoreTests",
            dependencies: ["IconSmithCore"],
            path: "Tests/IconSmithCoreTests"
        ),
        .testTarget(
            name: "IconSmithCLITests",
            dependencies: ["IconSmithCore", "IconSmithCLI"],
            path: "Tests/IconSmithCLITests"
        ),
        .testTarget(
            name: "IconSmithAppTests",
            dependencies: ["IconSmithApp", "IconSmithCore"],
            path: "Tests/IconSmithAppTests"
        ),
    ]
)
