import Foundation

/// Typed runner for the Wave 3 HIG immunity scripts.
public struct HIGImmunityBridge: Sendable {
    private let runner: ConformanceProcessRunner

    public init(
        conformanceDirectory: URL? = nil,
        pythonExecutable: String = "python3"
    ) {
        self.runner = ConformanceProcessRunner(
            conformanceDirectory: conformanceDirectory,
            pythonExecutable: pythonExecutable
        )
    }

    /// JSON surface card. `lineCount` is at most 40.
    public func brief(platform: String, surfaces: String) throws -> String {
        try run(
            script: "hig_brief.py",
            arguments: ["--platform", platform, "--surface", surfaces, "--json"]
        )
    }

    /// JSON asset-gate receipt for one directory.
    public func auditAssets(root: URL, platform: String? = nil) throws -> String {
        var arguments = ["--path", root.path, "--json"]
        if let platform, !platform.isEmpty {
            arguments.append(contentsOf: ["--platform", platform])
        }
        return try run(script: "asset_gate.py", arguments: arguments)
    }

    private func run(script: String, arguments: [String]) throws -> String {
        #if FABER_APP_STORE
        throw ConformanceBridgeError.launchFailed(
            script: script,
            underlying: "HIG immunity tools require the direct build."
        )
        #else
        let output = try runner.run(scriptName: script, arguments: arguments)
        guard !output.stdout.isEmpty else {
            throw ConformanceBridgeError.executionFailed(
                script: script,
                exitCode: output.exitCode,
                stderr: output.stderrString,
                stdout: output.stdoutString
            )
        }
        return output.stdoutString
        #endif
    }
}
