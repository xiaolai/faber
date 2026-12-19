import Foundation

/// A different SwiftPM scratch directory can hold an older successful build.
/// Never let its executable satisfy a CLI or MCP integration test.
func currentBuildCLI() throws -> URL {
    final class BundleMarker: NSObject {}
    let directory = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
    for root in [directory, directory.deletingLastPathComponent()] {
        let binary = root.appendingPathComponent("faber")
        if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
    }
    throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: directory.path])
}
