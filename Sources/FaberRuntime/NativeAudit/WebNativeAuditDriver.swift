import FaberConformance
import Foundation

// MARK: - Shared Native OS Audit Result Models

public struct NativeAuditSnapshotRecord: Codable, Equatable, Hashable, Sendable {
    public let cellId: String
    public let route: String
    public let state: String
    public let status: String // "PASS" | "FAIL" | "MISSING_BASELINE" | "UPDATED"
    public let updated: Bool
    public let path: String

    public init(cellId: String, route: String, state: String, status: String, updated: Bool, path: String) {
        self.cellId = cellId
        self.route = route
        self.state = state
        self.status = status
        self.updated = updated
        self.path = path
    }
}

public struct NativeAuditResult: Codable, Equatable, Sendable {
    public let platform: String
    public let status: String // "PASS" | "FAIL" | "UNMEASURED" | "INFRA_ERROR"
    public let reason: String
    public let exitCode: Int
    public let detail: String
    public let remediation: String
    public let axeStatus: String?
    public let detectorsStatus: String?
    public let runnerHost: String?
    public let snapshotUpdated: Bool
    public let snapshots: [NativeAuditSnapshotRecord]
    public let findings: [UnifiedAuditFinding]
    public let cellsMeasured: Int

    public var isMeasured: Bool {
        (status == "PASS" || status == "FAIL")
            && cellsMeasured > 0
            && axeStatus == "MEASURED"
            && detectorsStatus == "MEASURED"
    }

    public init(
        platform: String,
        status: String,
        reason: String,
        exitCode: Int,
        detail: String,
        remediation: String = "",
        axeStatus: String? = nil,
        detectorsStatus: String? = nil,
        runnerHost: String? = nil,
        snapshotUpdated: Bool = false,
        snapshots: [NativeAuditSnapshotRecord] = [],
        findings: [UnifiedAuditFinding] = [],
        cellsMeasured: Int = 0
    ) {
        self.platform = platform
        self.status = status
        self.reason = reason
        self.exitCode = exitCode
        self.detail = detail
        self.remediation = remediation
        self.axeStatus = axeStatus
        self.detectorsStatus = detectorsStatus
        self.runnerHost = runnerHost
        self.snapshotUpdated = snapshotUpdated
        self.snapshots = snapshots
        self.findings = findings
        self.cellsMeasured = cellsMeasured
    }
}

// MARK: - Web Native Audit Driver (`conformance/native_web_audit.py`)

public enum WebNativeAuditDriver {
    private struct RawWebAuditReceipt: Decodable {
        let platform: String
        let status: String
        let reason: String
        let exitCode: Int
        let axeStatus: String?
        let detectorsStatus: String?
        let snapshotUpdated: Bool?
        let snapshots: [NativeAuditSnapshotRecord]?
        let findings: [UnifiedAuditFinding]?
        let cells: [CellStub]?
        let detail: String
        let remediation: String?

        struct CellStub: Decodable {
            let cellId: String?
            let axeStatus: String?
            let snapshotStatus: String?
        }
    }

    public static func run(
        projectRoot: URL,
        url: String? = nil,
        routes: [String]? = nil,
        fixtures: [String]? = nil,
        themes: [String]? = nil,
        locales: [String]? = nil,
        updateSnapshots: Bool = false,
        outDir: URL? = nil,
        runner: ConformanceProcessRunner = ConformanceProcessRunner()
    ) -> NativeAuditResult {
        var args = [projectRoot.standardizedFileURL.path, "--json"]
        if let url, !url.isEmpty {
            args.append(contentsOf: ["--url", url])
        }
        if let routes, !routes.isEmpty {
            args.append(contentsOf: ["--routes", routes.joined(separator: ",")])
        }
        if let fixtures, !fixtures.isEmpty {
            args.append(contentsOf: ["--fixtures", fixtures.joined(separator: ",")])
        }
        if let themes, !themes.isEmpty {
            args.append(contentsOf: ["--themes", themes.joined(separator: ",")])
        }
        if let locales, !locales.isEmpty {
            args.append(contentsOf: ["--locales", locales.joined(separator: ",")])
        }
        if updateSnapshots {
            args.append("--update-snapshots")
        }
        if let outDir {
            args.append(contentsOf: ["--out", outDir.standardizedFileURL.path])
        }

        let output: ConformanceProcessOutput
        do {
            output = try runner.run(scriptName: "native_web_audit.py", arguments: args)
        } catch {
            return NativeAuditResult(
                platform: "web",
                status: "INFRA_ERROR",
                reason: "DRIVER_LAUNCH_FAILED",
                exitCode: 3,
                detail: "Failed to launch conformance/native_web_audit.py: \(error.localizedDescription)",
                remediation: "Ensure python3 and conformance/native_web_audit.py are installed and readable."
            )
        }

        let rawStdout = output.stdout
        let decoded: RawWebAuditReceipt
        do {
            decoded = try JSONDecoder().decode(RawWebAuditReceipt.self, from: rawStdout)
        } catch {
            let errText = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            let outPreview = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)
            return NativeAuditResult(
                platform: "web",
                status: "INFRA_ERROR",
                reason: "INVALID_RECEIPT",
                exitCode: 3,
                detail: "native_web_audit.py returned unreadable JSON (exit \(output.exitCode)): \(error.localizedDescription) — \(errText.isEmpty ? String(outPreview) : errText)",
                remediation: "Run `python3 conformance/native_web_audit.py \(projectRoot.path) --json` to inspect diagnostics."
            )
        }

        let measuredCells = (decoded.cells ?? []).filter {
            $0.snapshotStatus != "INFRA_ERROR"
        }.count
        return NativeAuditResult(
            platform: decoded.platform,
            status: decoded.status,
            reason: decoded.reason,
            exitCode: decoded.exitCode,
            detail: decoded.detail,
            remediation: decoded.remediation ?? "",
            axeStatus: decoded.axeStatus,
            detectorsStatus: decoded.detectorsStatus,
            runnerHost: "local-loopback",
            snapshotUpdated: decoded.snapshotUpdated ?? false,
            snapshots: decoded.snapshots ?? [],
            findings: decoded.findings ?? [],
            cellsMeasured: measuredCells
        )
    }
}
