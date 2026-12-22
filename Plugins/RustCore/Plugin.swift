import PackagePlugin
import Foundation

@main
struct RustCore: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let script = root.appending(path: "scripts/build-core.sh")
        var inputs = [script]
        for sub in ["core", "runtime"] {
            let dir = root.appending(path: sub)
            guard let files = FileManager.default.enumerator(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in files {
                if url.lastPathComponent == "target" { files.skipDescendants(); continue }
                if ["rs", "toml", "lock"].contains(url.pathExtension) { inputs.append(url) }
            }
        }
        let output = context.pluginWorkDirectoryURL
        return [.buildCommand(
            displayName: "Build Faber Rust core offline",
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [script.path, output.path],
            environment: ["HOME": FileManager.default.homeDirectoryForCurrentUser.path],
            inputFiles: inputs.sorted { $0.path < $1.path },
            outputFiles: [output.appending(path: "RustCoreDigest.swift")]
        )]
    }
}
