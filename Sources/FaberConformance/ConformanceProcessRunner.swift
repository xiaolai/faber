import FaberProtocol
import Foundation

/// Typed errors thrown by `FaberConformance` Python bridge wrappers.
public enum ConformanceBridgeError: Error, LocalizedError, Equatable, Sendable {
    case scriptNotFound(scriptName: String, searchedPaths: [String])
    case launchFailed(script: String, underlying: String)
    case executionFailed(script: String, exitCode: Int32, stderr: String, stdout: String)
    case invalidJSONOutput(script: String, detail: String, rawOutput: String)

    public var errorDescription: String? {
        switch self {
        case .scriptNotFound(let scriptName, let searchedPaths):
            "Conformance script '\(scriptName)' not found. Searched: \(searchedPaths.joined(separator: ", "))."
        case .launchFailed(let script, let underlying):
            "Failed to launch '\(script)': \(underlying)"
        case .executionFailed(let script, let exitCode, let stderr, let stdout):
            "Conformance script '\(script)' exited with code \(exitCode): \(stderr.isEmpty ? stdout : stderr)"
        case .invalidJSONOutput(let script, let detail, _):
            "Failed to decode JSON output from '\(script)': \(detail)"
        }
    }
}

/// Captured subprocess execution result from invoking a `conformance/*.py` script.
public struct ConformanceProcessOutput: Hashable, Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

/// Shared subprocess helper locating and invoking `conformance/{gate,runner,harvest}.py`.
public struct ConformanceProcessRunner: Sendable {
    public let conformanceDirectory: URL?
    public let pythonExecutable: String

    public init(
        conformanceDirectory: URL? = nil,
        pythonExecutable: String = "python3"
    ) {
        self.conformanceDirectory = conformanceDirectory
        self.pythonExecutable = pythonExecutable
    }

    /// Resolves `conformance/<scriptName>` from explicit directory, `FABER_CONFORMANCE_DIR`,
    /// bundled app/CLI resource directories, current working directory, and finally `#filePath`.
    public func resolveScript(named scriptName: String) throws -> URL {
        let fm = FileManager.default
        var candidates: [URL] = []

        func appendRoot(_ root: URL) {
            candidates.append(root.appendingPathComponent("conformance").appendingPathComponent(scriptName))
            candidates.append(root.appendingPathComponent(scriptName))
        }

        if let explicit = conformanceDirectory {
            candidates.append(explicit.appendingPathComponent(scriptName))
            candidates.append(explicit.appendingPathComponent("conformance").appendingPathComponent(scriptName))
        }

        if let envDir = ProcessInfo.processInfo.environment["FABER_CONFORMANCE_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            let envURL = URL(fileURLWithPath: envDir)
            candidates.append(envURL.appendingPathComponent(scriptName))
            candidates.append(envURL.appendingPathComponent("conformance").appendingPathComponent(scriptName))
        }

        // App bundle / resource bundle locations (`Faber.app/Contents/Resources/conformance`).
        if let mainRes = Bundle.main.resourceURL {
            appendRoot(mainRes)
        }
        for bundle in Bundle.allBundles {
            if let resURL = bundle.resourceURL {
                appendRoot(resURL)
            }
        }

        // Executable-relative locations (supports `/Applications/Faber.app/Contents/Helpers/faber`
        // and standalone `~/.local/bin/faber` -> `~/.local/share/faber/conformance`).
        var executableURLs: [URL] = []
        if let mainExe = Bundle.main.executableURL {
            executableURLs.append(mainExe.resolvingSymlinksInPath())
        }
        if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
            executableURLs.append(URL(fileURLWithPath: argv0).resolvingSymlinksInPath())
        }
        for exe in executableURLs {
            let binDir = exe.deletingLastPathComponent()
            let parentDir = binDir.deletingLastPathComponent()
            candidates.append(binDir.appendingPathComponent("conformance").appendingPathComponent(scriptName))
            candidates.append(parentDir.appendingPathComponent("Resources").appendingPathComponent("conformance").appendingPathComponent(scriptName))
            let shareDirName = FaberRuntimeProfile.current.shareDirName
            candidates.append(parentDir.appendingPathComponent("share").appendingPathComponent(shareDirName).appendingPathComponent("conformance").appendingPathComponent(scriptName))
            if shareDirName != "faber" {
                candidates.append(parentDir.appendingPathComponent("share").appendingPathComponent("faber").appendingPathComponent("conformance").appendingPathComponent(scriptName))
            }
        }

        // Walk up from current working directory.
        var cwd = URL(fileURLWithPath: fm.currentDirectoryPath).standardizedFileURL
        for _ in 0..<6 {
            candidates.append(cwd.appendingPathComponent("conformance").appendingPathComponent(scriptName))
            let parent = cwd.deletingLastPathComponent()
            if parent.path == cwd.path { break }
            cwd = parent
        }

        // Standard installed user/app locations fallback (for out-of-repo CLI runs).
        let profile = FaberRuntimeProfile.current
        candidates.append(FaberEnvironment.userLocalShareDirectory(shareDirName: profile.shareDirName).appendingPathComponent("conformance", isDirectory: true).appendingPathComponent(scriptName))
        if profile.shareDirName != "faber" {
            candidates.append(FaberEnvironment.userLocalShareDirectory(shareDirName: "faber").appendingPathComponent("conformance", isDirectory: true).appendingPathComponent(scriptName))
        }
        candidates.append(URL(fileURLWithPath: "/Applications/\(profile.appBundleName)/Contents/Resources/conformance", isDirectory: true).appendingPathComponent(scriptName))
        candidates.append(FaberEnvironment.userApplicationsDirectory.appendingPathComponent("\(profile.appBundleName)/Contents/Resources/conformance", isDirectory: true).appendingPathComponent(scriptName))
        if profile.appBundleName != "Faber.app" {
            candidates.append(URL(fileURLWithPath: "/Applications/Faber.app/Contents/Resources/conformance", isDirectory: true).appendingPathComponent(scriptName))
            candidates.append(FaberEnvironment.userApplicationsDirectory.appendingPathComponent("Faber.app/Contents/Resources/conformance", isDirectory: true).appendingPathComponent(scriptName))
        }

        // Development fallback from package source root (#filePath -> Sources/FaberConformance/ConformanceProcessRunner.swift).
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(repoRoot.appendingPathComponent("conformance").appendingPathComponent(scriptName))

        var seen: Set<String> = []
        var uniqueCandidates: [URL] = []
        for url in candidates {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                uniqueCandidates.append(url.standardizedFileURL)
            }
        }

        for candidate in uniqueCandidates where fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        throw ConformanceBridgeError.scriptNotFound(
            scriptName: scriptName,
            searchedPaths: uniqueCandidates.map(\.path)
        )
    }

    /// Executes `python3 <script> <arguments...>` capturing stdout and stderr concurrently to avoid pipe deadlocks.
    public func run(
        scriptName: String,
        arguments: [String],
        workingDirectory: URL? = nil,
        environmentOverrides: [String: String] = [:]
    ) throws -> ConformanceProcessOutput {
        let scriptURL = try resolveScript(named: scriptName)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [pythonExecutable, scriptURL.path] + arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        var env = ProcessInfo.processInfo.environment
        let currentPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let preferredBins = ["/opt/homebrew/bin", "/usr/local/bin"]
        let missingBins = preferredBins.filter { !currentPath.split(separator: ":").contains(Substring($0)) }
        if !missingBins.isEmpty {
            env["PATH"] = (missingBins + [currentPath]).joined(separator: ":")
        }
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        for (k, v) in environmentOverrides {
            env[k] = v
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        defer {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
        }

        do {
            try process.run()
        } catch {
            throw ConformanceBridgeError.launchFailed(
                script: scriptURL.path,
                underlying: error.localizedDescription
            )
        }
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        // Read both pipes concurrently so large JSON outputs never block on pipe buffers.
        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return ConformanceProcessOutput(
            exitCode: process.terminationStatus,
            stdout: outBox.data,
            stderr: errBox.data
        )
    }
}
