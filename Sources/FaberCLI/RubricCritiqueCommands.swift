import FaberConformance
import FaberProtocol
import Foundation

/// Thin CLI adapter invoking Wave 3 conformance helpers (`surface_coverage.py`,
/// `evidence_freshness.py`, and decoupled `critique.py`) plus git HEAD lookup.
enum RubricCritiqueCommands {
    static func gitHeadSHA(at directory: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir) else {
            return nil
        }
        let cwd = isDir.boolValue ? directory : directory.deletingLastPathComponent()
        guard let result = try? SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", cwd.path, "rev-parse", "HEAD"],
            timeout: 5.0
        ), result.exitCode == 0 else {
            return nil
        }
        let sha = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (7...40).contains(sha.count),
              sha.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }) else {
            return nil
        }
        return sha
    }

    static func runSurfaceCoverage(
        at directory: URL,
        platform: String?,
        conformanceDirectory: URL? = nil
    ) -> SurfaceCoverageSummary? {
        let runner = ConformanceProcessRunner(conformanceDirectory: conformanceDirectory)
        var args = ["--target", directory.path, "--json"]
        if let platform, !platform.isEmpty {
            args.append(contentsOf: ["--platform", platform])
        }
        guard let output = try? runner.run(scriptName: "surface_coverage.py", arguments: args),
              !output.stdout.isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(SurfaceCoverageSummary.self, from: output.stdout)
    }

    static func runEvidenceFreshness(
        at directory: URL,
        evidenceReceipt: URL?,
        strict: Bool,
        requireFull: Bool,
        conformanceDirectory: URL? = nil
    ) -> EvidenceFreshnessSummary? {
        let runner = ConformanceProcessRunner(conformanceDirectory: conformanceDirectory)
        var args = ["--repo", directory.path, "--json"]
        if let evidenceReceipt {
            args.append(contentsOf: ["--evidence-receipt", evidenceReceipt.path])
        }
        if strict { args.append("--strict") }
        if requireFull { args.append("--require-full") }
        guard let output = try? runner.run(scriptName: "evidence_freshness.py", arguments: args),
              !output.stdout.isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(EvidenceFreshnessSummary.self, from: output.stdout)
    }

    static func runCritique(
        platform: String,
        repo: URL?,
        panelsJSON: URL?,
        authorFamily: String?,
        requireCritique: Bool,
        conformanceDirectory: URL? = nil
    ) throws -> (output: JSONValue, exitCode: Int32) {
        let runner = ConformanceProcessRunner(conformanceDirectory: conformanceDirectory)
        var args = ["--platform", platform, "--json"]
        if let repo {
            args.append(contentsOf: ["--repo", repo.path])
        }
        if let panelsJSON {
            args.append(contentsOf: ["--panels-json", panelsJSON.path])
        }
        if let authorFamily, !authorFamily.isEmpty {
            args.append(contentsOf: ["--author-family", authorFamily])
        }
        if requireCritique {
            args.append("--require-critique")
        }
        let result = try runner.run(scriptName: "critique.py", arguments: args)
        guard !result.stdout.isEmpty else {
            let errText = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CLIError.usage(errText.isEmpty ? "Critique failed with exit code \(result.exitCode)." : errText)
        }
        let decoded = try JSONDecoder().decode(JSONValue.self, from: result.stdout)
        return (decoded, result.exitCode)
    }
}
