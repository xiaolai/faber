// swift-tools-version: 6.2
import PackageDescription

let directStudio = TargetDependencyCondition.when(traits: ["DirectStudio"])

let package = Package(
    name: "Faber",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "FaberSpecRegistry", targets: ["FaberSpecRegistry"]),
        .library(name: "FaberProtocol", targets: ["FaberProtocol"]),
        .library(name: "FaberConformance", targets: ["FaberConformance"]),
        .library(name: "FaberRuntime", targets: ["FaberRuntime"]),
        .library(name: "FaberCore", targets: ["FaberCore"]),
        .library(name: "FaberDaemonCore", targets: ["FaberDaemonCore"]),
        .executable(name: "faber", targets: ["FaberCLI"]),
        .executable(name: "faberd", targets: ["FaberDaemon"]),
        .executable(name: "FaberApp", targets: ["FaberApp"]),
    ],
    traits: [
        .trait(name: "DirectStudio", description: "Link live runtime and daemon clients into FaberApp"),
        .default(enabledTraits: ["DirectStudio"]),
    ],
    targets: [
        .target(
            name: "FaberSpecRegistry",
            path: "Sources/FaberSpecRegistry",
            // Relative links name the authoritative inputs uniquely. Embed only
            // immutable data, never stack scripts, into standalone tools and MAS.
            resources: [.embedInCode("Bundled")]
        ),
        .target(
            name: "FaberProtocol",
            dependencies: ["FaberSpecRegistry"],
            path: "Sources/FaberProtocol"
        ),
        .target(
            name: "FaberConformance",
            dependencies: ["FaberSpecRegistry", "FaberProtocol"],
            path: "Sources/FaberConformance"
        ),
        .target(
            name: "FaberRuntime",
            dependencies: ["FaberSpecRegistry", "FaberProtocol", "FaberConformance", "FaberCore"],
            path: "Sources/FaberRuntime"
        ),
        .target(
            name: "FaberCore",
            dependencies: ["FaberSpecRegistry"],
            path: "Sources/FaberCore"
        ),
        .target(
            name: "FaberDaemonCore",
            dependencies: ["FaberSpecRegistry", "FaberProtocol", "FaberCore", "FaberConformance", "FaberRuntime"],
            path: "Sources/FaberDaemonCore"
        ),
        .executableTarget(
            name: "FaberDaemon",
            dependencies: ["FaberDaemonCore", "FaberProtocol", "FaberRuntime"],
            path: "Sources/FaberDaemon"
        ),
        .executableTarget(
            name: "FaberCLI",
            dependencies: [
                "FaberSpecRegistry",
                "FaberProtocol",
                "FaberCore",
                "FaberConformance",
                "FaberRuntime",
                "FaberDaemonCore",
            ],
            path: "Sources/FaberCLI"
        ),
        .executableTarget(
            name: "FaberApp",
            dependencies: [
                "FaberSpecRegistry",
                "FaberProtocol",
                "FaberCore",
                .target(name: "FaberRuntime", condition: directStudio),
                .target(name: "FaberConformance", condition: directStudio),
                .target(name: "FaberDaemonCore", condition: directStudio),
            ],
            path: "Sources/FaberApp",
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "FaberProtocolTests",
            dependencies: ["FaberProtocol", "FaberSpecRegistry", "FaberRuntime"],
            path: "Tests/FaberProtocolTests"
        ),
        .testTarget(
            name: "FaberSpecRegistryTests",
            dependencies: ["FaberSpecRegistry"],
            path: "Tests/FaberSpecRegistryTests"
        ),
        .testTarget(
            name: "FaberConformanceTests",
            dependencies: ["FaberConformance", "FaberSpecRegistry"],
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
            dependencies: [
                "FaberApp",
                "FaberCore",
                .target(name: "FaberRuntime", condition: directStudio),
                .target(name: "FaberDaemonCore", condition: directStudio),
            ],
            path: "Tests/FaberAppTests"
        ),
        .testTarget(
            name: "FaberDaemonCoreTests",
            dependencies: ["FaberDaemonCore", "FaberProtocol", "FaberRuntime", "FaberCore"],
            path: "Tests/FaberDaemonCoreTests"
        ),
    ]
)
