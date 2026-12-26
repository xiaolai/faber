// swift-tools-version: 6.2
import PackageDescription
import Foundation

// The wrapper supplies content-addressed archives for custom scratch paths.
// All pure core crates link through `core/ffi` (`faber-ffi`), combined with Zone-2
// `runtime/review-shm` into the single `libfaber_host_bridge.a` staticlib.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let suppliedCore = Context.environment["FABER_CORE_ARCHIVE"]
let pluginRoot = root.appending(path: ".build/plugins/outputs/\(root.lastPathComponent.lowercased())/FaberNativeBridge/destination/RustCore")
let archive = suppliedCore ?? pluginRoot.appending(path: "runtime-target/release/libfaber_host_bridge.a").path

let package = Package(
    name: "Faber",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "FaberNativeBridge", targets: ["FaberNativeBridge"]),
        .library(name: "FaberSpecRegistry", targets: ["FaberSpecRegistry"]),
        .library(name: "FaberSpecEngine", targets: ["FaberSpecEngine"]),
        .library(name: "FaberPortableCore", targets: ["FaberPortableCore"]),
        .library(name: "FaberProtocol", targets: ["FaberProtocol"]),
        .library(name: "FaberPluginHostUI", targets: ["FaberPluginHostUI"]),
        .library(name: "FaberConformance", targets: ["FaberConformance"]),
        .library(name: "FaberRuntime", targets: ["FaberRuntime"]),
        .library(name: "FaberCore", targets: ["FaberCore"]),
        .library(name: "FaberIconCore", targets: ["FaberIconCore"]),
        .library(name: "FaberPluginIconStudio", targets: ["FaberPluginIconStudio"]),
        .library(name: "FaberPluginConformance", targets: ["FaberPluginConformance"]),
        .library(name: "FaberPluginUICraft", targets: ["FaberPluginUICraft"]),
        .library(name: "FaberStageCore", targets: ["FaberStageCore"]),
        .library(name: "FaberStageRenderer", targets: ["FaberStageRenderer"]),
        .library(name: "FaberStageUI", targets: ["FaberStageUI"]),
        .library(name: "FaberDaemonCore", targets: ["FaberDaemonCore"]),
        .executable(name: "FaberPortableProbe", targets: ["FaberPortableProbe"]),
        .executable(name: "faber", targets: ["FaberCLI"]),
        .executable(name: "faberd", targets: ["FaberDaemon"]),
        .executable(name: "FaberApp", targets: ["FaberApp"]),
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
            name: "FaberNativeBridge",
            dependencies: ["FaberRust"],
            path: "Sources/FaberNativeBridge",
            linkerSettings: [.unsafeFlags(["-Xlinker", archive]), .linkedLibrary("sqlite3")],
            plugins: suppliedCore == nil ? ["RustCore"] : []
        ),
        .target(
            name: "FaberSpecRegistry",
            dependencies: [],
            path: "Sources/FaberSpecRegistry",
            // Verified plain-file copies (zero symlinks) of immutable guidelines and stack pins.
            // Embed only immutable data, never stack scripts, into standalone tools and MAS.
            resources: [.embedInCode("Bundled")]
        ),
        .target(
            name: "FaberSpecEngine",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberSpecRegistry"],
            path: "Sources/FaberSpecEngine"
        ),
        .target(
            name: "FaberPortableCore",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberSpecEngine", "FaberSpecRegistry"],
            path: "Sources/FaberPortableCore"
        ),
        .executableTarget(
            name: "FaberPortableProbe",
            dependencies: ["FaberPortableCore"],
            path: "Sources/FaberPortableProbe"
        ),
        .target(
            name: "FaberProtocol",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberSpecRegistry"],
            path: "Sources/FaberProtocol"
        ),
        .target(
            name: "FaberPluginHostUI",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberProtocol"],
            path: "Sources/FaberPluginHostUI"
        ),
        .target(
            name: "FaberConformance",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberSpecEngine", "FaberSpecRegistry", "FaberPortableCore", "FaberProtocol"],
            path: "Sources/FaberConformance"
        ),
        .target(
            name: "FaberPluginConformance",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberProtocol", "FaberSpecRegistry", "FaberConformance"],
            path: "Sources/FaberPluginConformance"
        ),
        .target(
            name: "FaberRuntime",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberShm", "FaberSpecEngine", "FaberSpecRegistry", "FaberProtocol", "FaberConformance"],
            path: "Sources/FaberRuntime"
        ),
        .target(
            name: "FaberCore",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberProtocol"],
            path: "Sources/FaberCore"
        ),
        .target(
            name: "FaberIconCore",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberProtocol", "FaberCore"],
            path: "Sources/FaberIconCore"
        ),
        .target(
            name: "FaberPluginIconStudio",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberProtocol", "FaberPluginHostUI", "FaberCore", "FaberIconCore"],
            path: "Sources/FaberPluginIconStudio",
            resources: [
                .process("Resources"),
            ]
        ),
        .target(
            name: "FaberDaemonCore",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberSpecEngine", "FaberSpecRegistry", "FaberProtocol", "FaberCore", "FaberConformance", "FaberRuntime"],
            path: "Sources/FaberDaemonCore"
        ),
        .target(
            name: "FaberStageCore",
            dependencies: ["FaberNativeBridge", "FaberRust", "FaberProtocol"],
            path: "Sources/FaberStageCore"
        ),
        .target(
            name: "FaberStageRenderer",
            dependencies: ["FaberStageCore"],
            path: "Sources/FaberStageRenderer"
        ),
        .target(
            name: "FaberStageUI",
            dependencies: ["FaberStageCore", "FaberStageRenderer", "FaberProtocol", "FaberPluginHostUI"],
            path: "Sources/FaberStageUI"
        ),
        .target(
            name: "FaberPluginUICraft",
            dependencies: [
                "FaberNativeBridge",
                "FaberRust",
                "FaberProtocol",
                "FaberPluginHostUI",
                "FaberSpecRegistry",
                "FaberCore",
                "FaberConformance",
                "FaberRuntime",
                "FaberDaemonCore",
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
                "FaberNativeBridge",
                "FaberRust",
                "FaberSpecEngine",
                "FaberSpecRegistry",
                "FaberProtocol",
                "FaberCore",
                "FaberIconCore",
                "FaberPluginConformance",
                "FaberConformance",
                "FaberRuntime",
                "FaberDaemonCore",
                "FaberStageCore",
                "FaberStageRenderer",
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
                "FaberStageUI",
                "Sparkle",
                "FaberRuntime",
                "FaberDaemonCore",
            ],
            path: "Sources/FaberApp",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(
            name: "FaberProtocolTests",
            dependencies: ["FaberProtocol", "FaberSpecRegistry"],
            path: "Tests/FaberProtocolTests"
        ),
        .testTarget(
            name: "FaberSpecRegistryTests",
            dependencies: ["FaberSpecRegistry", "FaberSpecEngine"],
            path: "Tests/FaberSpecRegistryTests"
        ),
        .testTarget(
            name: "FaberPortableTests",
            dependencies: ["FaberPortableCore", "FaberSpecEngine", "FaberSpecRegistry"],
            path: "Tests/FaberPortableTests"
        ),
        .testTarget(
            name: "FaberConformanceTests",
            dependencies: ["FaberConformance", "FaberSpecEngine", "FaberSpecRegistry"],
            path: "Tests/FaberConformanceTests"
        ),
        .testTarget(
            name: "FaberRuntimeTests",
            dependencies: ["FaberRuntime", "FaberSpecEngine", "FaberSpecRegistry", "FaberProtocol"],
            path: "Tests/FaberRuntimeTests"
        ),
        .testTarget(
            name: "FaberCoreTests",
            dependencies: ["FaberCore", "FaberIconCore", "FaberProtocol"],
            path: "Tests/FaberCoreTests"
        ),
        .testTarget(
            name: "FaberCLITests",
            dependencies: ["FaberCore", "FaberIconCore", "FaberCLI", "FaberRuntime", "FaberDaemonCore", "FaberStageCore", "FaberStageRenderer"],
            path: "Tests/FaberCLITests"
        ),
        .testTarget(
            name: "FaberAppTests",
            dependencies: [
                "FaberApp",
                "FaberProtocol",
                "FaberPluginHostUI",
                "FaberCore",
                "FaberIconCore",
                "FaberPluginIconStudio",
                "FaberPluginConformance",
                "FaberPluginUICraft",
                "FaberStageCore",
                "FaberStageRenderer",
                "FaberStageUI",
                "Sparkle",
                "FaberRuntime",
                "FaberDaemonCore",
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
