// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Faber",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "FaberSpecRegistry", targets: ["FaberSpecRegistry"]),
        .library(name: "FaberTokens", targets: ["FaberTokens"]),
        .library(name: "FaberUICompiler", targets: ["FaberUICompiler"]),
        .library(name: "FaberConformance", targets: ["FaberConformance"]),
        .library(name: "FaberRuntime", targets: ["FaberRuntime"]),
        .library(name: "FaberCore", targets: ["FaberCore"]),
        .executable(name: "faber", targets: ["FaberCLI"]),
        .executable(name: "FaberApp", targets: ["FaberApp"]),
    ],
    targets: [
        .target(
            name: "FaberSpecRegistry",
            path: "Sources/FaberSpecRegistry"
        ),
        .target(
            name: "FaberTokens",
            dependencies: ["FaberSpecRegistry"],
            path: "Sources/FaberTokens"
        ),
        .target(
            name: "FaberUICompiler",
            dependencies: ["FaberSpecRegistry", "FaberTokens"],
            path: "Sources/FaberUICompiler"
        ),
        .target(
            name: "FaberConformance",
            dependencies: ["FaberSpecRegistry", "FaberTokens", "FaberUICompiler"],
            path: "Sources/FaberConformance"
        ),
        .target(
            name: "FaberRuntime",
            dependencies: ["FaberSpecRegistry", "FaberConformance"],
            path: "Sources/FaberRuntime"
        ),
        .target(
            name: "FaberCore",
            dependencies: ["FaberSpecRegistry"],
            path: "Sources/FaberCore"
        ),
        .executableTarget(
            name: "FaberCLI",
            dependencies: [
                "FaberSpecRegistry",
                "FaberCore",
                "FaberTokens",
                "FaberUICompiler",
                "FaberConformance",
                "FaberRuntime",
            ],
            path: "Sources/FaberCLI"
        ),
        .executableTarget(
            name: "FaberApp",
            dependencies: [
                "FaberSpecRegistry",
                "FaberCore",
                "FaberTokens",
                "FaberUICompiler",
                "FaberConformance",
                "FaberRuntime",
            ],
            path: "Sources/FaberApp",
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "FaberSpecRegistryTests",
            dependencies: ["FaberSpecRegistry"],
            path: "Tests/FaberSpecRegistryTests"
        ),
        .testTarget(
            name: "FaberTokensTests",
            dependencies: ["FaberTokens", "FaberSpecRegistry"],
            path: "Tests/FaberTokensTests"
        ),
        .testTarget(
            name: "FaberUICompilerTests",
            dependencies: ["FaberUICompiler", "FaberTokens", "FaberSpecRegistry"],
            path: "Tests/FaberUICompilerTests"
        ),
        .testTarget(
            name: "FaberConformanceTests",
            dependencies: ["FaberConformance", "FaberUICompiler", "FaberTokens", "FaberSpecRegistry"],
            path: "Tests/FaberConformanceTests"
        ),
        .testTarget(
            name: "FaberRuntimeTests",
            dependencies: ["FaberRuntime", "FaberSpecRegistry", "FaberCLI"],
            path: "Tests/FaberRuntimeTests"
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
            dependencies: ["FaberApp", "FaberCore", "FaberRuntime"],
            path: "Tests/FaberAppTests"
        ),
    ]
)
