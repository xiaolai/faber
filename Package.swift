// swift-tools-version: 6.2
import Foundation
import PackageDescription

// The daemon is delivered in a separate track. SwiftPM rejects even unused
// targets with missing sources, so register the group when its sources land.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
func exists(_ relativePath: String) -> Bool {
    FileManager.default.fileExists(atPath: root.appendingPathComponent(relativePath).path)
}

let hasDaemon = exists("Sources/FaberDaemonCore") && exists("Sources/FaberDaemon")
let directStudio = TargetDependencyCondition.when(traits: ["DirectStudio"])
// The original Workbench still imports the spike compiler and tokens. Drop
// those edges when the Operate workbench replaces the legacy views.
let hasLegacyViews = ["ShellSmithView", "TokenSmithView", "AuditMatrixView"].contains {
    exists("Sources/FaberApp/Workbench/\($0).swift")
}
let workbenchDependencies: [Target.Dependency] = hasLegacyViews
    ? ["FaberTokens", "FaberUICompiler", "FaberConformance"]
    : [.target(name: "FaberConformance", condition: directStudio)]

let package = Package(
    name: "Faber",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "FaberSpecRegistry", targets: ["FaberSpecRegistry"]),
        .library(name: "FaberProtocol", targets: ["FaberProtocol"]),
        .library(name: "FaberTokens", targets: ["FaberTokens"]),
        .library(name: "FaberUICompiler", targets: ["FaberUICompiler"]),
        .library(name: "FaberConformance", targets: ["FaberConformance"]),
        .library(name: "FaberRuntime", targets: ["FaberRuntime"]),
        .library(name: "FaberCore", targets: ["FaberCore"]),
        .executable(name: "faber", targets: ["FaberCLI"]),
        .executable(name: "FaberApp", targets: ["FaberApp"]),
    ] + (hasDaemon ? [
        .library(name: "FaberDaemonCore", targets: ["FaberDaemonCore"]),
        .executable(name: "faberd", targets: ["FaberDaemon"]),
    ] : []),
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
            dependencies: ["FaberSpecRegistry", "FaberProtocol", "FaberTokens", "FaberUICompiler"],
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
        .executableTarget(
            name: "FaberCLI",
            dependencies: [
                "FaberSpecRegistry",
                "FaberProtocol",
                "FaberCore",
                "FaberTokens",
                "FaberUICompiler",
                "FaberConformance",
                "FaberRuntime",
            ] + (hasDaemon ? ["FaberDaemonCore"] : []),
            path: "Sources/FaberCLI"
        ),
        .executableTarget(
            name: "FaberApp",
            dependencies: [
                "FaberSpecRegistry",
                "FaberProtocol",
                "FaberCore",
                .target(name: "FaberRuntime", condition: directStudio),
            ] + workbenchDependencies + (hasDaemon ? [
                .target(name: "FaberDaemonCore", condition: directStudio),
            ] : []),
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
            dependencies: ["FaberApp", "FaberCore", .target(name: "FaberRuntime", condition: directStudio)]
                + (hasDaemon ? [.target(name: "FaberDaemonCore", condition: directStudio)] : []),
            path: "Tests/FaberAppTests"
        ),
    ] + (hasDaemon ? [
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
    ] : []) + (hasDaemon && exists("Tests/FaberDaemonCoreTests") ? [
        .testTarget(
            name: "FaberDaemonCoreTests",
            dependencies: ["FaberDaemonCore", "FaberProtocol", "FaberRuntime", "FaberCore"],
            path: "Tests/FaberDaemonCoreTests"
        ),
    ] : [])
)
