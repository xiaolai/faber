// swift-tools-version: 6.2
import PackageDescription
import Foundation

// The wrapper supplies content-addressed archives for custom scratch paths.
// Kernel (`FABER_KERNEL_ARCHIVE`) and plugin (`FABER_PLUGIN_ARCHIVE`) crates build
// cleanly into separate staticlibs; host binaries link the single collision-free
// `libfaber_host_bridge.a` (combining `core/bridge` + Zone-2 `runtime/review-shm`).
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let suppliedCore = Context.environment["FABER_CORE_ARCHIVE"]
let suppliedKernel = Context.environment["FABER_KERNEL_ARCHIVE"]
let suppliedPlugin = Context.environment["FABER_PLUGIN_ARCHIVE"]
let pluginRoot = root.appending(path: ".build/plugins/outputs/\(root.lastPathComponent.lowercased())/FaberSpecRegistry/destination/RustCore")
let archive = suppliedCore ?? pluginRoot.appending(path: "runtime-target/release/libfaber_host_bridge.a").path
let _ = (suppliedKernel, suppliedPlugin)

let directStudio = TargetDependencyCondition.when(traits: ["DirectStudio"])

let package = Package(
    name: "Faber",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "FaberSpecRegistry", targets: ["FaberSpecRegistry"]),
        .library(name: "FaberPortableCore", targets: ["FaberPortableCore"]),
        .library(name: "FaberProtocol", targets: ["FaberProtocol"]),
        .library(name: "FaberPluginHostUI", targets: ["FaberPluginHostUI"]),
        .library(name: "FaberConformance", targets: ["FaberConformance"]),
        .library(name: "FaberRuntime", targets: ["FaberRuntime"]),
        .library(name: "FaberCore", targets: ["FaberCore"]),
        .library(name: "FaberPluginIconStudio", targets: ["FaberPluginIconStudio"]),
        .library(name: "FaberPluginConformance", targets: ["FaberPluginConformance"]),
        .library(name: "FaberPluginUICraft", targets: ["FaberPluginUICraft"]),
        .library(name: "FaberDaemonCore", targets: ["FaberDaemonCore"]),
        .executable(name: "FaberPortableProbe", targets: ["FaberPortableProbe"]),
        .executable(name: "faber", targets: ["FaberCLI"]),
        .executable(name: "faberd", targets: ["FaberDaemon"]),
        .executable(name: "FaberApp", targets: ["FaberApp"]),
    ],
    traits: [
        .trait(name: "DirectStudio", description: "Link live runtime and daemon clients into FaberApp"),
        .default(enabledTraits: ["DirectStudio"]),
    ],
    targets: [
        .plugin(name: "RustCore", capability: .buildTool()),
        .systemLibrary(name: "FaberRust", path: "Sources/FaberRust"),
        .systemLibrary(name: "FaberShm", path: "Sources/FaberShm"),
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
        ),
        .target(
            name: "FaberSpecRegistry",
            dependencies: ["FaberRust"],
            path: "Sources/FaberSpecRegistry",
            // Verified plain-file copies (zero symlinks) of immutable guidelines and stack pins.
            // Embed only immutable data, never stack scripts, into standalone tools and MAS.
            resources: [.embedInCode("Bundled")],
            linkerSettings: [.unsafeFlags(["-Xlinker", archive]), .linkedLibrary("sqlite3")],
            plugins: suppliedCore == nil ? ["RustCore"] : []
        ),
        .target(
            name: "FaberPortableCore",
            dependencies: ["FaberRust", "FaberSpecRegistry"],
            path: "Sources/FaberPortableCore"
        ),
        .executableTarget(
            name: "FaberPortableProbe",
            dependencies: ["FaberPortableCore"],
            path: "Sources/FaberPortableProbe"
        ),
        .target(
            name: "FaberProtocol",
            dependencies: ["FaberRust", "FaberSpecRegistry"],
            path: "Sources/FaberProtocol"
        ),
        .target(
            name: "FaberPluginHostUI",
            dependencies: ["FaberRust", "FaberProtocol"],
            path: "Sources/FaberPluginHostUI"
        ),
        .target(
            name: "FaberConformance",
            dependencies: ["FaberRust", "FaberSpecRegistry", "FaberPortableCore", "FaberProtocol"],
            path: "Sources/FaberConformance"
        ),
        .target(
            name: "FaberPluginConformance",
            dependencies: ["FaberRust", "FaberProtocol", "FaberSpecRegistry", "FaberConformance"],
            path: "Sources/FaberPluginConformance"
        ),
        .target(
            name: "FaberRuntime",
            dependencies: ["FaberRust", "FaberShm", "FaberSpecRegistry", "FaberProtocol", "FaberConformance"],
            path: "Sources/FaberRuntime"
        ),
        .target(
            name: "FaberCore",
            dependencies: ["FaberRust", "FaberProtocol"],
            path: "Sources/FaberCore"
        ),
        .target(
            name: "FaberPluginIconStudio",
            dependencies: ["FaberRust", "FaberProtocol", "FaberPluginHostUI", "FaberCore"],
            path: "Sources/FaberPluginIconStudio",
            resources: [
                .process("Resources"),
            ]
        ),
        .target(
            name: "FaberDaemonCore",
            dependencies: ["FaberRust", "FaberSpecRegistry", "FaberProtocol", "FaberCore", "FaberConformance", "FaberRuntime"],
            path: "Sources/FaberDaemonCore"
        ),
        .target(
            name: "FaberPluginUICraft",
            dependencies: [
                "FaberRust",
                "FaberProtocol",
                "FaberPluginHostUI",
                "FaberSpecRegistry",
                "FaberCore",
                "FaberConformance",
                .target(name: "FaberRuntime", condition: directStudio),
                .target(name: "FaberDaemonCore", condition: directStudio),
            ],
            path: "Sources/FaberPluginUICraft"
        ),
        .executableTarget(
            name: "FaberDaemon",
            dependencies: ["FaberDaemonCore", "FaberProtocol"],
            path: "Sources/FaberDaemon"
        ),
        .executableTarget(
            name: "FaberCLI",
            dependencies: [
                "FaberRust",
                "FaberSpecRegistry",
                "FaberProtocol",
                "FaberCore",
                "FaberPluginIconStudio",
                "FaberPluginConformance",
                "FaberConformance",
                "FaberRuntime",
                "FaberDaemonCore",
            ],
            path: "Sources/FaberCLI",
            resources: [
                .embedInCode("Bundled"),
            ]
        ),
        .executableTarget(
            name: "FaberApp",
            dependencies: [
                "FaberProtocol",
                "FaberPluginHostUI",
                "FaberCore",
                "FaberPluginIconStudio",
                "FaberPluginConformance",
                "FaberPluginUICraft",
                .target(name: "Sparkle", condition: directStudio),
                .target(name: "FaberRuntime", condition: directStudio),
                .target(name: "FaberDaemonCore", condition: directStudio),
            ],
            path: "Sources/FaberApp",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"], .when(traits: ["DirectStudio"])),
            ]
        ),
        .testTarget(
            name: "FaberProtocolTests",
            dependencies: ["FaberProtocol", "FaberSpecRegistry"],
            path: "Tests/FaberProtocolTests"
        ),
        .testTarget(
            name: "FaberSpecRegistryTests",
            dependencies: ["FaberSpecRegistry"],
            path: "Tests/FaberSpecRegistryTests"
        ),
        .testTarget(
            name: "FaberPortableTests",
            dependencies: ["FaberPortableCore", "FaberSpecRegistry"],
            path: "Tests/FaberPortableTests"
        ),
        .testTarget(
            name: "FaberConformanceTests",
            dependencies: ["FaberConformance", "FaberSpecRegistry"],
            path: "Tests/FaberConformanceTests"
        ),
        .testTarget(
            name: "FaberRuntimeTests",
            dependencies: ["FaberRuntime", "FaberSpecRegistry", "FaberProtocol"],
            path: "Tests/FaberRuntimeTests"
        ),
        .testTarget(
            name: "FaberCoreTests",
            dependencies: ["FaberCore", "FaberPluginIconStudio", "FaberProtocol"],
            path: "Tests/FaberCoreTests"
        ),
        .testTarget(
            name: "FaberCLITests",
            dependencies: ["FaberCore", "FaberPluginIconStudio", "FaberCLI", "FaberRuntime", "FaberDaemonCore"],
            path: "Tests/FaberCLITests"
        ),
        .testTarget(
            name: "FaberAppTests",
            dependencies: [
                "FaberApp",
                "FaberProtocol",
                "FaberPluginHostUI",
                "FaberCore",
                "FaberPluginIconStudio",
                "FaberPluginConformance",
                "FaberPluginUICraft",
                .target(name: "Sparkle", condition: directStudio),
                .target(name: "FaberRuntime", condition: directStudio),
                .target(name: "FaberDaemonCore", condition: directStudio),
            ],
            path: "Tests/FaberAppTests"
        ),
        .testTarget(
            name: "FaberDaemonCoreTests",
            dependencies: ["FaberDaemonCore", "FaberProtocol", "FaberRuntime", "FaberCore"],
            path: "Tests/FaberDaemonCoreTests",
            resources: [
                .copy("Fixtures"),
            ]
        ),
    ]
)
