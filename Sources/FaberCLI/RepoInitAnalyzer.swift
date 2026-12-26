import FaberCore
import Foundation

typealias RepoInitReport = FaberCore.RepoInitReport
typealias RepoProjectReport = FaberCore.RepoProjectReport
typealias ProjectFinding = FaberCore.ProjectFinding
typealias DiscoveredTargetInfo = FaberCore.DiscoveredTargetInfo

/// Internal CLI adapter wrapping `FaberCore.RepoInitAnalyzer` so CLI callers and tests
/// continue to receive `CLIError.runtime` while `FaberPluginUICraft` calls `FaberCore` in-process.
enum RepoInitAnalyzer {
    static func analyze(directory: String, write: Bool, force: Bool) throws -> RepoInitReport {
        do {
            return try FaberCore.RepoInitAnalyzer.analyze(directory: directory, write: write, force: force)
        } catch RepoInitError.runtime(let message) {
            throw CLIError.runtime(message)
        }
    }

    static func inspectProject(
        directory: String,
        write: Bool,
        repair: Bool,
        dryRun: Bool,
        backupRoot: URL? = nil
    ) throws -> RepoProjectReport {
        do {
            return try FaberCore.RepoInitAnalyzer.inspectProject(
                directory: directory,
                write: write,
                repair: repair,
                dryRun: dryRun,
                backupRoot: backupRoot
            )
        } catch RepoInitError.runtime(let message) {
            throw CLIError.runtime(message)
        }
    }

    static func yamlQuoted(_ value: String) -> String {
        FaberCore.RepoInitAnalyzer.yamlQuoted(value)
    }
}
