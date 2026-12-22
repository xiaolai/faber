// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TemplateSwiftPlugin",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TemplateSwiftPlugin", targets: ["TemplateSwiftPlugin"]),
    ],
    dependencies: [
        // Point to your local Faber checkout or publish FaberProtocol to mount in FaberHost.
        .package(path: "../../../../.."),
    ],
    targets: [
        .target(
            name: "TemplateSwiftPlugin",
            dependencies: [
                .product(name: "FaberProtocol", package: "Faber"),
            ]
        ),
    ]
)
