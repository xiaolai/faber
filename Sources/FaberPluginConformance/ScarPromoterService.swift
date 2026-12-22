import FaberConformance
import FaberProtocol
import Foundation

/// VM-free Stage B Scar Promoter backed by `conformance/hig_flywheel.py`.
/// Supports both `spec_rule` (requires verified official citation SHA-256) and `project_rule`.
public struct ScarPromoterService: Sendable {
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

    /// Runs `hig_flywheel.py learn` + `promote` against `bad`, `good`, and `clean` corpora.
    /// Rejects false positives in `clean`, missing hits in `bad`, and stale `spec_rule` citations.
    public func promote(request: FaberPluginScarRequest) throws -> ReviewScarRecord {
        let inbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-scar-inbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: inbox) }

        var learnArgs = [
            "learn",
            "--id", request.scarId,
            "--platform", request.platform,
            "--note", "Promoted via FaberPluginConformance",
            "--tier", "static",
            "--rule-id", request.ruleId,
            "--rule-tier", request.ruleTier,
            "--inbox", inbox.path,
            "--bad", request.badCorpusURL.path,
            "--good", request.goodCorpusURL.path,
            "--clean", request.cleanCorpusURL.path,
        ]
        if let citation = request.officialCitation, !citation.isEmpty {
            learnArgs.append(contentsOf: ["--official-citation", citation])
        }
        if let sha = request.citationSha256, !sha.isEmpty {
            learnArgs.append(contentsOf: ["--citation-sha256", sha])
        }
        _ = try runner.run(scriptName: "hig_flywheel.py", arguments: learnArgs)

        var promoteArgs = [
            "promote",
            "--id", request.scarId,
            "--inbox", inbox.path,
        ]
        if request.apply {
            promoteArgs.append("--apply")
        }
        let output = try runner.run(scriptName: "hig_flywheel.py", arguments: promoteArgs)
        let rawJSON = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = rawJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ReviewScarRecord(
                scarId: request.scarId,
                outputId: "out_conformance",
                bladeId: ConformancePlugin.pluginID,
                issueId: request.scarId,
                ruleTier: request.ruleTier,
                ruleId: request.ruleId,
                status: output.exitCode == 0 ? "PROMOTABLE" : "REJECTED",
                detail: output.stderrString.isEmpty ? rawJSON : output.stderrString
            )
        }
        let status = (obj["status"] as? String) ?? (output.exitCode == 0 ? "PROMOTABLE" : "REJECTED")
        let detail = (obj["reason"] as? String) ?? (obj["detail"] as? String) ?? status
        let appliedTo = obj["appliedTo"] as? String
        return ReviewScarRecord(
            scarId: request.scarId,
            outputId: "out_conformance",
            bladeId: ConformancePlugin.pluginID,
            issueId: request.scarId,
            ruleTier: request.ruleTier,
            ruleId: request.ruleId,
            status: status,
            detail: detail,
            appliedTo: appliedTo
        )
    }
}
