import FaberRust
import FaberDaemonCore
import FaberConformance
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

struct HIGAuditCommand: Equatable, Sendable {
    var targetPath: String?
    var targetId: String? = nil
    var manifestPath: String? = nil
    var geometryJSON: String? = nil
    var bundlePath: String? = nil
    var imagePath: String? = nil
    var includeInferred = false
    var platform: String
    var platformExplicit: Bool = false
    var staticAudit: Bool
    var liveAudit: Bool
    var rubric: Bool
    var strict: Bool
    var changedOnly: Bool
    var baseline: String?
    var maxSuppressions: Int? = nil
    var requireFull: Bool = false
    var evidenceReceipt: String? = nil
    var critique: Bool = false
    var requireCritique: Bool = false
    var authorFamily: String? = nil
    var json: Bool
    var mode: String? = nil
}

enum HIGVerb: Equatable, Sendable {
    case eras(path: String?, json: Bool)
    case list(platform: String?, limit: Int? = nil, offset: Int? = nil, compact: Bool = true, json: Bool)
    case rule(id: String, platform: String?, json: Bool)
    case crosswalk(pattern: String, json: Bool)
    case search(query: String, platform: String?, limit: Int? = nil, offset: Int? = nil, compact: Bool = true, json: Bool)
}

extension OrthogonalCommands {
    static func higAudit(_ command: HIGAuditCommand) throws -> CLIOutput {
        // Explicit evidence files belong to the caller, never substitute a daemon's latest frame.
        let suppliedEvidence = command.geometryJSON != nil || command.bundlePath != nil || command.imagePath != nil

        let resolvedBaseDir: URL? = if let path = command.targetPath {
            URL(fileURLWithPath: path).standardizedFileURL
        } else if let manifest = command.manifestPath {
            URL(fileURLWithPath: manifest).standardizedFileURL.deletingLastPathComponent()
        } else if command.staticAudit {
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL
        } else {
            nil
        }

        // A desktop target must be resolved before platform discovery merges Linux source paths.
        if command.staticAudit && !command.liveAudit && !command.rubric && !suppliedEvidence,
           let targetId = command.targetId, let baseDir = resolvedBaseDir {
            let project = try manifest(at: command.manifestPath)
            guard let target = project.targets[targetId] else {
                throw CLIError.usage("Unknown manifest target '\(targetId)'.")
            }
            if let desktop = target.desktop {
                guard command.targetPath == nil, !command.platformExplicit || command.platform == "linux",
                      !command.changedOnly, command.baseline == nil else {
                    throw CLIError.usage("Use --target \(targetId) --manifest <file> --static without path, other platforms or baseline filters.")
                }
                guard let paths = target.sourcePaths, !paths.isEmpty else {
                    throw CLIError.usage("Declare sourcePaths for Linux desktop target '\(targetId)'.")
                }
                var receipt = try InProcessStaticAuditor().auditLinuxDesktop(
                    at: baseDir, targetId: targetId, desktop: desktop, sourcePaths: paths, strict: command.strict
                )
                let desktopStatus = receipt.coverageStatus ?? (receipt.summary.filesScanned > 0 ? "STATIC_ONLY_PARTIAL" : "UNMEASURED")
                let desktopUnmeasured = receipt.unmeasuredTiers ?? (receipt.summary.filesScanned > 0 ? ["assets", "runtime"] : ["assets", "runtime", "static"])
                var desktopFindings = receipt.findings
                var desktopVerdict = receipt.verdict
                var desktopExit = receipt.exitCode
                if command.requireFull && desktopStatus != "FULL" {
                    desktopFindings.append(UnifiedAuditFinding(
                        ruleId: "AUD-INCOMPLETE-COVERAGE",
                        source: "audit",
                        tier: "runtime",
                        severity: "error",
                        confidence: "measured",
                        message: "Incomplete audit coverage (\(desktopStatus)); unmeasured tiers: \(desktopUnmeasured.joined(separator: ", ")).",
                        nativeFix: "Run both static and live audits (or use `faber check`) for full coverage."
                    ))
                    desktopVerdict = .fail
                    desktopExit = 1
                }
                let desktopSuppressed = receipt.suppressed
                var evidenceFreshnessSummary: EvidenceFreshnessSummary?
                if let receiptPath = command.evidenceReceipt {
                    evidenceFreshnessSummary = RubricCritiqueCommands.runEvidenceFreshness(
                        at: baseDir,
                        evidenceReceipt: URL(fileURLWithPath: receiptPath),
                        strict: command.strict,
                        requireFull: command.requireFull
                    )
                    if let ef = evidenceFreshnessSummary {
                        desktopFindings.append(contentsOf: ef.findings)
                        if ef.findings.contains(where: { $0.severity == "error" }) {
                            desktopVerdict = .fail
                            desktopExit = 1
                        }
                    }
                }
                var critiquePayload: JSONValue?
                if command.critique || command.requireCritique {
                    let res = try RubricCritiqueCommands.runCritique(
                        platform: "linux",
                        repo: baseDir,
                        panelsJSON: nil,
                        authorFamily: command.authorFamily,
                        requireCritique: command.requireCritique
                    )
                    critiquePayload = res.output
                    if command.requireCritique && res.exitCode != 0 {
                        desktopFindings.append(UnifiedAuditFinding(
                            ruleId: "AUD-CRITIQUE-REQUIRED",
                            source: "critique",
                            tier: "runtime",
                            severity: "error",
                            confidence: "measured",
                            message: "Required cross-family critique failed or remained UNMEASURED.",
                            nativeFix: "Configure a decoupled cross-family evaluator via FABER_CRITIQUE_CMD or omit --require-critique."
                        ))
                        desktopVerdict = .fail
                        desktopExit = 1
                    }
                }
                let desktopMaxAllowed = command.maxSuppressions ?? project.audit?.maxSuppressions
                var desktopByRule: [String: Int] = [:]
                for item in desktopSuppressed {
                    desktopByRule[item.ruleId, default: 0] += 1
                }
                let desktopExceeded = desktopMaxAllowed.map { desktopSuppressed.count > $0 } ?? false
                if desktopExceeded {
                    desktopFindings.append(UnifiedAuditFinding(
                        ruleId: "AUD-SUPPRESSION-BUDGET",
                        source: "static",
                        tier: "static",
                        severity: "error",
                        confidence: "measured",
                        message: "Suppression budget exceeded: \(desktopSuppressed.count) active suppression(s) > max allowed \(desktopMaxAllowed ?? 0).",
                        nativeFix: "Remove faber-allow comments/allowlist entries or raise audit.max_suppressions in faber.yaml."
                    ))
                    desktopVerdict = .fail
                    desktopExit = 1
                }
                let desktopMeasured = desktopFindings.filter { $0.confidence == "measured" }.count
                receipt = UnifiedAuditReceipt(
                    verdict: desktopVerdict,
                    exitCode: desktopExit,
                    platform: receipt.platform,
                    strict: receipt.strict,
                    modes: receipt.modes,
                    coverageStatus: desktopStatus,
                    unmeasuredTiers: desktopUnmeasured,
                    coverage: receipt.coverage,
                    suppressionBudget: .init(
                        inlineCount: desktopSuppressed.count,
                        allowlistCount: 0,
                        totalSuppressed: desktopSuppressed.count,
                        maxAllowed: desktopMaxAllowed,
                        exceeded: desktopExceeded,
                        byRule: desktopByRule
                    ),
                    summary: .init(
                        totalFindings: desktopFindings.count,
                        measuredCount: desktopMeasured,
                        inferredCount: receipt.summary.inferredCount,
                        advisoryCount: receipt.summary.advisoryCount,
                        suppressedCount: desktopSuppressed.count,
                        filesScanned: receipt.summary.filesScanned,
                        elementsInspected: 0
                    ),
                    findings: desktopFindings,
                    suppressed: desktopSuppressed,
                    reason: receipt.reason,
                    evidenceFreshness: evidenceFreshnessSummary,
                    headSha: evidenceFreshnessSummary?.headSha,
                    visualEvidenceSha: evidenceFreshnessSummary?.visualEvidenceSha,
                    critique: critiquePayload,
                    targetId: receipt.targetId,
                    desktop: receipt.desktop,
                    sourceEvidence: receipt.sourceEvidence
                )
                let messages = receipt.findings.map { "\($0.path):\($0.line) \($0.message)" }
                let lines = ["\(targetId) \(receipt.verdict.rawValue) (\(receipt.summary.filesScanned) files)", receipt.reason ?? ""]
                return emit(receipt, exit: Int32(receipt.exitCode), json: command.json, plain: (lines + messages).joined(separator: "\n"))
            }
        }

        // Repo-wide multi-platform static audit when --platform is omitted.
        if command.staticAudit && !command.liveAudit && !command.rubric && !command.platformExplicit && !suppliedEvidence,
           let baseDir = resolvedBaseDir {
            let discovered = discoverStaticAuditPlatforms(at: baseDir, manifestPath: command.manifestPath)
            if discovered.count > 1 || (discovered.count == 1 && discovered[0].dirs.count > 1) {
                return try runMultiPlatformStaticAudit(
                    baseDir: baseDir,
                    targets: discovered,
                    command: command
                )
            } else if let single = discovered.first, let onlyDir = single.dirs.first {
                var narrowed = command
                narrowed.platform = single.platform.rawValue
                narrowed.platformExplicit = true
                narrowed.targetPath = onlyDir.path
                return try higAudit(narrowed)
            }
        }

        // Fast in-process static audit path ONLY when explicitly requested via `mode: "fast"`
        // and no pinned project rule pack, suppression cap, live/rubric mode, or git/baseline filters apply.
        if command.mode == "fast" && command.staticAudit && !command.liveAudit && !command.rubric && !suppliedEvidence
            && !command.changedOnly && command.baseline == nil && command.maxSuppressions == nil
            && !command.critique && !command.requireCritique && command.evidenceReceipt == nil,
           let baseDir = resolvedBaseDir,
           let platform = FaberPlatform(rawValue: command.platform.lowercased() == "harmonyos" ? "harmony" : command.platform.lowercased()),
           InProcessStaticAuditor.isEligibleForUnpinnedStaticAudit(target: baseDir, platform: platform) {
            let inProc = try InProcessStaticAuditor().auditProject(at: baseDir, platform: platform)
            var unifiedFindings: [UnifiedAuditFinding] = inProc.receipt.findings.map { item in
                UnifiedAuditFinding(
                    ruleId: item.ruleId,
                    legacyAlias: item.legacyAlias,
                    source: "static",
                    tier: item.tier.rawValue,
                    severity: (command.strict && item.confidence == .measured && item.severity == .warning) ? "error" : item.severity.rawValue,
                    confidence: item.confidence.rawValue,
                    message: item.message,
                    path: item.path ?? "",
                    line: item.line ?? 0,
                    snippet: item.snippet ?? "",
                    elementId: item.ref ?? "",
                    officialCitation: item.officialCitation,
                    nativeFix: item.nativeFix
                )
            }
            let staticExecuted = inProc.sourceFilesScanned > 0
            let assetsMeasured = inProc.assetFilesScanned > 0
            var unmeasured = ["runtime"]
            if !staticExecuted { unmeasured.append("static") }
            if !assetsMeasured { unmeasured.append("assets") }
            unmeasured.sort()
            let covStatus: String
            if staticExecuted && assetsMeasured {
                covStatus = "STATIC_AND_ASSETS_PARTIAL"
            } else if staticExecuted {
                covStatus = "STATIC_ONLY_PARTIAL"
            } else if assetsMeasured {
                covStatus = "ASSETS_ONLY_PARTIAL"
            } else {
                covStatus = "UNMEASURED"
            }
            if command.requireFull && covStatus != "FULL" {
                unifiedFindings.append(UnifiedAuditFinding(
                    ruleId: "AUD-INCOMPLETE-COVERAGE",
                    source: "audit",
                    tier: "runtime",
                    severity: "error",
                    confidence: "measured",
                    message: "Incomplete audit coverage (\(covStatus)); unmeasured tiers: \(unmeasured.joined(separator: ", ")).",
                    nativeFix: "Run both static and live audits (or use `faber check`) for full coverage."
                ))
            }
            let measured = unifiedFindings.filter { $0.confidence == "measured" }.count
            let inferred = unifiedFindings.filter { $0.confidence == "inferred" }.count
            let advisory = unifiedFindings.filter { $0.confidence == "advisory" }.count
            let hasBlocking = unifiedFindings.contains { $0.severity == "error" && $0.confidence == "measured" }
            let verdict: AuditVerdict = hasBlocking ? .fail : .pass
            let exitCode = hasBlocking ? 1 : 0
            let receipt = UnifiedAuditReceipt(
                verdict: verdict,
                exitCode: exitCode,
                platform: platform.rawValue,
                strict: command.strict,
                modes: .init(staticEnabled: true, liveEnabled: false, rubricEnabled: false),
                coverageStatus: covStatus,
                unmeasuredTiers: unmeasured,
                summary: .init(
                    totalFindings: unifiedFindings.count,
                    measuredCount: measured,
                    inferredCount: inferred,
                    advisoryCount: advisory,
                    suppressedCount: 0,
                    filesScanned: inProc.sourceFilesScanned + inProc.assetFilesScanned,
                    elementsInspected: 0
                ),
                findings: unifiedFindings,
                reason: "In-process static + asset audit (zero subprocess spawn; runtime unmeasured)."
            )
            return emit(
                receipt,
                exit: Int32(exitCode),
                json: command.json,
                plain: "\(verdict.rawValue) exit \(exitCode) (\(inProc.sourceFilesScanned) source, \(inProc.assetFilesScanned) asset files, in-process, \(covStatus))"
            )
        }

        if FaberDaemonClient.controlMode() == "daemon" && !suppliedEvidence {
            var resolvedStaticDir = command.targetPath.map { URL(fileURLWithPath: $0).path }
                ?? command.manifestPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
            if command.staticAudit && resolvedStaticDir == nil {
                if let explicitManifest = resolvedManifestPathIfPresent(explicit: command.manifestPath) {
                    resolvedStaticDir = URL(fileURLWithPath: explicitManifest).deletingLastPathComponent().path
                } else {
                    resolvedStaticDir = FileManager.default.currentDirectoryPath
                }
            }
            var params: [String: Any] = [
                "platform": command.platform,
                "static": command.staticAudit,
                "live": command.liveAudit,
                "rubric": command.rubric,
                "includeInferred": command.includeInferred,
                "strict": command.strict,
                "changedOnly": command.changedOnly,
            ]
            if let resolvedStaticDir { params["targetPath"] = resolvedStaticDir }
            if let baseline = command.baseline { params["baseline"] = URL(fileURLWithPath: baseline).path }
            if let maxSuppressions = command.maxSuppressions { params["maxSuppressions"] = maxSuppressions }
            if command.requireFull { params["requireFull"] = true }
            if let evidenceReceipt = command.evidenceReceipt { params["evidenceReceipt"] = URL(fileURLWithPath: evidenceReceipt).path }
            if command.critique { params["critique"] = true }
            if command.requireCritique { params["requireCritique"] = true }
            if let authorFamily = command.authorFamily { params["authorFamily"] = authorFamily }
            if command.liveAudit || (command.rubric && command.targetId != nil) {
                let targetHint = command.targetId ?? command.platform
                if let resolved = try? resolveDaemonSession(targetOrSession: targetHint) {
                    params["session"] = resolved.session
                    if !command.platformExplicit { params["platform"] = resolved.platform }
                } else {
                    let all = try listDaemonSessions()
                    if command.targetId == nil, let matching = all.last(where: { $0.platform == command.platform }) {
                        params["session"] = matching.session
                    } else if let targetId = command.targetId, command.liveAudit {
                        throw CLIError.infra("No active daemon session found for target '\(targetId)'.")
                    }
                }
            }
            if let forwarded = try forward(method: "audit.run", params: params, timeoutMs: 60_000) { return forwarded }
        }

        var localInspectURL = command.geometryJSON.map { URL(fileURLWithPath: $0) }
        var localImageURL = command.imagePath.map { URL(fileURLWithPath: $0) }
        var tempInspectURL: URL?
        defer { if let tempInspectURL { try? FileManager.default.removeItem(at: tempInspectURL) } }

        if command.liveAudit || command.rubric, !suppliedEvidence, let targetId = command.targetId {
            do {
                let plane = try SharedWebControl.plane()
                let obs = try SyncBridge.wait {
                    try await plane.inspect(targetId: targetId, som: false, depth: nil, logs: nil, timeoutMs: 5_000)
                }
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-live-audit-\(UUID().uuidString).json")
                try JSONEncoder().encode(obs).write(to: tmp)
                tempInspectURL = tmp
                localInspectURL = tmp
                localImageURL = URL(fileURLWithPath: obs.frame.clean.image)
            } catch {
                // An optional rubric can still return its checklist without a capture.
                if command.liveAudit { throw error }
            }
        }

        let resolvedTargetPath: URL? = if let path = command.targetPath {
            URL(fileURLWithPath: path)
        } else if let manifest = command.manifestPath {
            URL(fileURLWithPath: manifest).deletingLastPathComponent()
        } else if command.staticAudit {
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        } else {
            nil
        }

        let bridge = UnifiedAuditBridge()
        let receipt = try bridge.run(options: UnifiedAuditOptions(
            targetPath: resolvedTargetPath,
            inspectJSONURL: localInspectURL,
            bundleDirectory: command.bundlePath.map { URL(fileURLWithPath: $0) },
            imageURL: localImageURL,
            platform: try specPlatform(command.platform),
            staticAudit: command.staticAudit,
            liveAudit: command.liveAudit,
            rubricAudit: command.rubric,
            strict: command.strict,
            includeInferred: command.includeInferred,
            changedOnly: command.changedOnly,
            baselineURL: command.baseline.map { URL(fileURLWithPath: $0) },
            maxSuppressions: command.maxSuppressions,
            requireFull: command.requireFull,
            evidenceReceiptURL: command.evidenceReceipt.map { URL(fileURLWithPath: $0) },
            critique: command.critique,
            requireCritique: command.requireCritique,
            authorFamily: command.authorFamily
        ))
        let exit = Int32(receipt.exitCode)
        var lines = ["\(receipt.verdict.rawValue) exit \(receipt.exitCode)"]
        let covStatus = receipt.coverageStatus ?? "FULL"
        let supCount = receipt.summary.suppressedCount
        if covStatus != "FULL" || supCount > 0 {
            var clauses: [String] = []
            if let skippedRT = receipt.coverage?.skippedRuntimeRuleCount, skippedRT > 0 {
                clauses.append("\(skippedRT) runtime rules UNMEASURED")
            }
            if let tiers = receipt.unmeasuredTiers, !tiers.isEmpty {
                clauses.append("unmeasured tiers: \(tiers.joined(separator: ", "))")
            }
            if supCount > 0 {
                clauses.append("\(supCount) faber-allow suppressions active")
            }
            lines.append("WARNING: \(covStatus) — \(clauses.joined(separator: "; "))")
        }
        if let surfWarning = receipt.surfaceCoverage?.warningMessage {
            lines.append(surfWarning)
        }
        if let freshness = receipt.evidenceFreshness, freshness.status == "STALE" {
            lines.append("WARNING: AUD-STALE-EVIDENCE — \(freshness.staleReceipts.count) stale visual receipt(s) against HEAD")
        }
        if let reason = receipt.reason { lines.append(reason) }
        if command.rubric {
            lines += receipt.findings.map { "\($0.ruleId) (\($0.confidence)) \($0.message)" }
            if case .object(let shelf) = receipt.rubric, case .string(let reason) = shelf["reason"] {
                lines.append(reason)
                if case .array(let criteria) = shelf["criteria"] {
                    for case .object(let item) in criteria {
                        if case .string(let prompt) = item["prompt"] { lines.append(prompt) }
                    }
                }
            }
        }
        return emit(receipt, exit: exit, json: command.json, plain: lines.joined(separator: "\n"))
    }

    struct StaticPlatformTarget {
        let platform: FaberPlatform
        let dirs: [URL]
    }

    private static func pruneNestedDirectories(_ urls: [URL]) -> [URL] {
        let withReal = urls.map { (orig: $0.standardizedFileURL, real: $0.resolvingSymlinksInPath().standardizedFileURL.path) }
            .sorted { $0.real.count < $1.real.count }
        var kept: [(orig: URL, real: String)] = []
        for candidate in withReal {
            let covered = kept.contains { parent in
                let p = parent.real.hasSuffix("/") ? parent.real : parent.real + "/"
                return faber_cli_path_v1(candidate.real == parent.real, candidate.real.hasPrefix(p))
            }
            if !covered {
                kept.append(candidate)
            }
        }
        return kept.map(\.orig).sorted { $0.path < $1.path }
    }

    static func discoverStaticAuditPlatforms(at baseDir: URL, manifestPath: String?) -> [StaticPlatformTarget] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: baseDir.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        // 1. Prefer declared platforms & union of declared sourcePaths from faber.yaml / legacy manifest.
        let loadedManifest: FaberManifest? = if let manifestPath {
            try? FaberManifest.load(from: URL(fileURLWithPath: manifestPath))
        } else {
            try? FaberManifest.load(fromRepo: baseDir)
        }
        if let manifest = loadedManifest {
            var pathsByPlatform: [FaberPlatform: Set<String>] = [:]
            var hasUnscopedTarget: Set<FaberPlatform> = []
            for target in manifest.targets.values {
                let declared = target.sourcePaths ?? []
                if declared.isEmpty { hasUnscopedTarget.insert(target.platform) }
                let existing = declared.map { baseDir.appendingPathComponent($0).standardizedFileURL.path }
                    .filter { fm.fileExists(atPath: $0) }
                pathsByPlatform[target.platform, default: []].formUnion(existing)
            }
            if !pathsByPlatform.isEmpty {
                return pathsByPlatform.keys
                    .sorted { $0.rawValue < $1.rawValue }
                    .map { platform in
                        let dirs: [URL] = if faber_cli_folder_v1(
                            pathsByPlatform[platform] != nil, pathsByPlatform[platform]?.isEmpty != false,
                            hasUnscopedTarget.contains(platform)
                        ) {
                            [baseDir]
                        } else {
                            pruneNestedDirectories((pathsByPlatform[platform] ?? [baseDir.path]).map { URL(fileURLWithPath: $0) })
                        }
                        return StaticPlatformTarget(platform: platform, dirs: dirs)
                    }
            }
        }

        // 2. Fallback: auto-detect platforms via RepoInitAnalyzer; keep baseDir so all source dirs
        //    and root allowlists are preserved (audit.py filters files by platform extensions).
        if let report = try? RepoInitAnalyzer.analyze(directory: baseDir.path, write: false, force: false) {
            var seen = Set<FaberPlatform>()
            var out: [StaticPlatformTarget] = []
            for raw in report.detectedPlatforms {
                let normalized = raw.lowercased() == "harmonyos" ? "harmony" : raw.lowercased()
                guard let platform = FaberPlatform(rawValue: normalized), !seen.contains(platform) else { continue }
                seen.insert(platform)
                out.append(StaticPlatformTarget(platform: platform, dirs: [baseDir]))
            }
            return out.sorted { $0.platform.rawValue < $1.platform.rawValue }
        }
        return []
    }

    private static func repoRelativeFindingPath(_ rawPath: String, dir: URL, baseDir: URL) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let fullURL: URL = trimmed.hasPrefix("/")
            ? URL(fileURLWithPath: trimmed).standardizedFileURL
            : dir.appendingPathComponent(trimmed).standardizedFileURL
        let basePrefix = baseDir.standardizedFileURL.path.hasSuffix("/")
            ? baseDir.standardizedFileURL.path
            : baseDir.standardizedFileURL.path + "/"
        if fullURL.path.hasPrefix(basePrefix) {
            return String(fullURL.path.dropFirst(basePrefix.count))
        }
        return trimmed
    }

    static func appleDuplicates(
        mac: [[String: Any]], macPaths: [String], ios: [[String: Any]], iosPaths: [String]
    ) throws -> [UInt8] {
        guard mac.count == macPaths.count, ios.count == iosPaths.count else {
            throw CLIError.infra("Missing source path in shared Apple audit.")
        }
        guard !ios.isEmpty else { return [] }
        var bytes: [UInt8] = []
        func encode(_ value: String) {
            var size = UInt64(value.utf8.count).littleEndian
            withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: value.utf8)
        }
        for (findings, paths) in [(mac, macPaths), (ios, iosPaths)] {
            for (finding, path) in zip(findings, paths) {
                encode(finding["ruleId"] as? String ?? "")
                encode(path)
                encode(String(finding["line"] as? Int ?? 0))
                encode(finding["snippet"] as? String ?? "")
                encode(finding["severity"] as? String ?? "error")
                encode(finding["confidence"] as? String ?? "measured")
            }
        }
        var flags = [UInt8](repeating: 0, count: ios.count)
        guard faber_cli_apple_duplicates_v1(bytes, bytes.count, mac.count, ios.count, &flags) else {
            throw CLIError.infra("Invalid shared Apple audit findings.")
        }
        return flags
    }

    private static func scopedBaselineFile(
        originalBaselinePath: String,
        platform: String,
        sourceDirRel: String
    ) -> URL? {
        let url = URL(fileURLWithPath: originalBaselinePath)
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (raw["mode"] as? String) == "multi-platform",
              let results = raw["results"] as? [[String: Any]] else {
            return nil
        }
        guard let matched = results.first(where: { ($0["platform"] as? String)?.lowercased() == platform.lowercased() }) else {
            return nil
        }
        var combined: [[String: Any]] = []
        if let rawFindings = matched["findings"] {
            guard let fs = rawFindings as? [[String: Any]] else { return nil }
            combined.append(contentsOf: fs)
        }
        if let rawDedup = matched["deduplicatedFindings"] {
            guard let dfs = rawDedup as? [[String: Any]] else { return nil }
            combined.append(contentsOf: dfs)
        }

        // Infer fallback sourceDir from matched["target"] relative to raw["target"] for older unscoped baselines.
        let fallbackSourceDir: String
        if let rawBase = raw["target"] as? String, let platTarget = matched["target"] as? String {
            let baseURL = URL(fileURLWithPath: rawBase).standardizedFileURL
            let targetURL = URL(fileURLWithPath: platTarget).standardizedFileURL
            fallbackSourceDir = targetURL.path == baseURL.path
                ? ""
                : repoRelativeFindingPath(targetURL.path, dir: baseURL, baseDir: baseURL)
        } else {
            fallbackSourceDir = ""
        }

        // Preserve backward compatibility for legacy multi-dir baselines whose target was repo root (no sourceDir).
        let hasAnySourceDir = combined.contains { $0["sourceDir"] != nil }
        if !hasAnySourceDir && fallbackSourceDir.isEmpty {
            return nil
        }

        let filtered = combined.filter { item in
            let sd = (item["sourceDir"] as? String) ?? fallbackSourceDir
            return sd == sourceDirRel
        }
        let scopedPayload: [String: Any] = [
            "platform": platform,
            "findings": filtered,
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: scopedPayload) else { return nil }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-scoped-baseline-\(UUID().uuidString).json")
        guard (try? encoded.write(to: tmp)) != nil else { return nil }
        return tmp
    }

    private static func runMultiPlatformStaticAudit(
        baseDir: URL,
        targets: [StaticPlatformTarget],
        command: HIGAuditCommand
    ) throws -> CLIOutput {
        func coveragePair(staticExecuted: Bool, assetsMeasured: Bool) -> (String, [String]) {
            var unm = ["runtime"]
            if !staticExecuted { unm.append("static") }
            if !assetsMeasured { unm.append("assets") }
            unm.sort()
            if staticExecuted && assetsMeasured {
                return ("STATIC_AND_ASSETS_PARTIAL", unm)
            } else if staticExecuted {
                return ("STATIC_ONLY_PARTIAL", unm)
            } else if assetsMeasured {
                return ("ASSETS_ONLY_PARTIAL", unm)
            }
            return ("UNMEASURED", unm)
        }

        struct CollectedPlatformResult {
            let item: StaticPlatformTarget
            var findings: [[String: Any]]
            var repoRelPaths: [String]
            var suppressed: [[String: Any]]
            var totalFilesScanned: Int
            var anyStaticExecuted: Bool
            var anyAssetsMeasured: Bool
            var resolvedMaxAllowed: Int?
            var hadFail: Bool
            var hadInfra: Bool
            var hadError: Bool
            var firstErrorExit: Int32?
            var lastObj: [String: Any]
            var deduplicatedFindings: [[String: Any]] = []
            var deduplicatedSharedCount: Int = 0
            var deduplicatedAgainst: String? = nil

            var effectiveExit: Int32 {
                faber_cli_hig_exit_v1(hadError, hadFail, hadInfra, firstErrorExit ?? 2)
            }
        }

        var collected: [CollectedPlatformResult] = []

        for item in targets {
            var mergedFindings: [[String: Any]] = []
            var mergedRelPaths: [String] = []
            var scannedFilePaths = Set<String>()
            var mergedSuppressed: [[String: Any]] = []
            var seenSuppressedKeys = Set<String>()
            var totalFilesScanned = 0
            var anyStaticExecuted = false
            var anyAssetsMeasured = false
            var resolvedMaxAllowed = command.maxSuppressions
            var hadFail = false
            var hadInfra = false
            var hadError = false
            var firstErrorExit: Int32?
            var lastObj: [String: Any] = [:]

            for dir in item.dirs {
                let sourceDirRel = repoRelativeFindingPath(dir.path, dir: baseDir, baseDir: baseDir)
                var subCommand = command
                subCommand.platform = item.platform.rawValue
                subCommand.platformExplicit = true
                subCommand.targetPath = dir.path
                subCommand.json = true

                var tempScopedBaseline: URL? = nil
                if item.dirs.count > 1, let baseBaseline = command.baseline {
                    tempScopedBaseline = scopedBaselineFile(
                        originalBaselinePath: baseBaseline,
                        platform: item.platform.rawValue,
                        sourceDirRel: sourceDirRel
                    )
                    if let scoped = tempScopedBaseline {
                        subCommand.baseline = scoped.path
                    }
                }
                defer { if let scoped = tempScopedBaseline { try? FileManager.default.removeItem(at: scoped) } }

                let output = try higAudit(subCommand)
                if output.exitCode == 1 {
                    hadFail = true
                } else if output.exitCode == 3 {
                    hadInfra = true
                } else if output.exitCode != 0 {
                    hadError = true
                    if firstErrorExit == nil { firstErrorExit = output.exitCode }
                }

                let data = Data(output.stdout.utf8)
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [
                    "platform": item.platform.rawValue,
                    "status": output.exitCode == 0 ? "PASS" : (output.exitCode == 3 ? "SKIPPED" : "FAIL"),
                    "exitCode": Int(output.exitCode),
                    "findings": [] as [Any],
                ]
                lastObj = obj
                if let unm = obj["unmeasuredTiers"] as? [String], output.exitCode != 3 {
                    if !unm.contains("assets") {
                        anyAssetsMeasured = true
                    }
                }
                if let summary = obj["summary"] as? [String: Any],
                   let fsCount = summary["filesScanned"] as? Int {
                    totalFilesScanned += fsCount
                    if output.exitCode != 3 && fsCount > 0 {
                        let unm = obj["unmeasuredTiers"] as? [String] ?? []
                        if !unm.contains("static") {
                            anyStaticExecuted = true
                        }
                    }
                }
                if resolvedMaxAllowed == nil,
                   let budget = obj["suppressionBudget"] as? [String: Any],
                   let maxA = budget["maxAllowed"] as? Int {
                    resolvedMaxAllowed = maxA
                }
                if let sups = obj["suppressed"] as? [[String: Any]] {
                    for var sup in sups {
                        let rawPath = (sup["path"] as? String) ?? ""
                        let relPath = repoRelativeFindingPath(rawPath, dir: dir, baseDir: baseDir)
                        sup["path"] = relPath
                        let line = (sup["line"] as? Int) ?? 0
                        let ruleId = (sup["ruleId"] as? String) ?? ""
                        let key = "\(relPath)|\(line)|\(ruleId)"
                        if seenSuppressedKeys.insert(key).inserted {
                            mergedSuppressed.append(sup)
                        }
                    }
                }
                if let fs = obj["findings"] as? [[String: Any]] {
                    // Only deduplicate overlapping files across distinct `dirs`; preserve exact multiplicity within one scan.
                    var currentDirPaths = Set<String>()
                    for var f in fs {
                        let ruleId = (f["ruleId"] as? String) ?? ""
                        // Re-evaluate aggregate suppression budget & coverage across all dirs of this platform.
                        if (ruleId == "AUD-SUPPRESSION-BUDGET" || ruleId == "AUD-INCOMPLETE-COVERAGE") && item.dirs.count > 1 {
                            continue
                        }
                        let relPath = repoRelativeFindingPath((f["path"] as? String) ?? "", dir: dir, baseDir: baseDir)
                        if !relPath.isEmpty && scannedFilePaths.contains(relPath) {
                            continue
                        }
                        if !relPath.isEmpty { currentDirPaths.insert(relPath) }
                        f["sourceDir"] = sourceDirRel
                        mergedFindings.append(f)
                        mergedRelPaths.append(relPath)
                    }
                    scannedFilePaths.formUnion(currentDirPaths)
                }
            }

            if item.dirs.count > 1 {
                let aggBudgetExceeded = resolvedMaxAllowed.map { mergedSuppressed.count > $0 } ?? false
                if aggBudgetExceeded {
                    mergedFindings.append([
                        "ruleId": "AUD-SUPPRESSION-BUDGET",
                        "source": "static",
                        "tier": "static",
                        "severity": "error",
                        "confidence": "measured",
                        "message": "Suppression budget exceeded: \(mergedSuppressed.count) active suppression(s) > max allowed \(resolvedMaxAllowed ?? 0).",
                        "path": "",
                        "line": 0,
                        "snippet": "",
                        "elementId": "",
                    ])
                    mergedRelPaths.append("")
                    hadFail = true
                }
                let (aggCovStatus, aggUnmeasured) = coveragePair(
                    staticExecuted: anyStaticExecuted,
                    assetsMeasured: anyAssetsMeasured
                )
                if command.requireFull && aggCovStatus != "FULL" {
                    mergedFindings.append([
                        "ruleId": "AUD-INCOMPLETE-COVERAGE",
                        "source": "audit",
                        "tier": "runtime",
                        "severity": "error",
                        "confidence": "measured",
                        "message": "Incomplete audit coverage (\(aggCovStatus)); unmeasured tiers: \(aggUnmeasured.joined(separator: ", ")).",
                        "path": "",
                        "line": 0,
                        "snippet": "",
                        "elementId": "",
                    ])
                    mergedRelPaths.append("")
                    hadFail = true
                }
                // Re-derive failure from merged findings if per-child budget/coverage errors were recomputed.
                if !hadFail {
                    hadFail = mergedFindings.contains { f in
                        let conf = ((f["confidence"] as? String) ?? "measured").lowercased()
                        let sev = ((f["severity"] as? String) ?? "error").lowercased()
                        return faber_cli_block_v1(conf == "measured", f["mutedReason"] != nil,
                                                  sev == "error", sev == "warning", command.strict)
                    }
                }
            }

            collected.append(CollectedPlatformResult(
                item: item,
                findings: mergedFindings,
                repoRelPaths: mergedRelPaths,
                suppressed: mergedSuppressed,
                totalFilesScanned: totalFilesScanned,
                anyStaticExecuted: anyStaticExecuted,
                anyAssetsMeasured: anyAssetsMeasured,
                resolvedMaxAllowed: resolvedMaxAllowed,
                hadFail: hadFail,
                hadInfra: hadInfra,
                hadError: hadError,
                firstErrorExit: firstErrorExit,
                lastObj: lastObj
            ))
        }

        // Deduplicate identical shared-file findings across macOS and iOS (preserving multiset multiplicity)
        // so repo-wide totals never double-count shared Apple targets (single-platform `--platform ios` is unaffected).
        if let macIndex = collected.firstIndex(where: { $0.item.platform == .macos }),
           let iosIndex = collected.firstIndex(where: { $0.item.platform == .ios }) {
            let duplicates = try appleDuplicates(
                mac: collected[macIndex].findings, macPaths: collected[macIndex].repoRelPaths,
                ios: collected[iosIndex].findings, iosPaths: collected[iosIndex].repoRelPaths
            )
            var uniqueIOSFindings: [[String: Any]] = []
            var uniqueIOSPaths: [String] = []
            var dedupedIOSFindings: [[String: Any]] = []
            for (index, finding) in collected[iosIndex].findings.enumerated() {
                let relPath = collected[iosIndex].repoRelPaths[index]
                if duplicates[index] == 1 {
                    dedupedIOSFindings.append(finding)
                } else {
                    uniqueIOSFindings.append(finding)
                    uniqueIOSPaths.append(relPath)
                }
            }
            if !dedupedIOSFindings.isEmpty {
                collected[iosIndex].findings = uniqueIOSFindings
                collected[iosIndex].repoRelPaths = uniqueIOSPaths
                collected[iosIndex].deduplicatedFindings = dedupedIOSFindings
                collected[iosIndex].deduplicatedSharedCount = dedupedIOSFindings.count
                collected[iosIndex].deduplicatedAgainst = "macos"
                // Never clear iOS's blocking status if macOS is not also failing or if any blocking iOS finding remains.
                let hasRemainingBlockingIOS = uniqueIOSFindings.contains { f in
                    let conf = ((f["confidence"] as? String) ?? "measured").lowercased()
                    let sev = ((f["severity"] as? String) ?? "error").lowercased()
                    return faber_cli_block_v1(conf == "measured", f["mutedReason"] != nil,
                                              sev == "error", sev == "warning", command.strict)
                }
                collected[iosIndex].hadFail = faber_cli_shared_v1(
                    collected[iosIndex].hadFail, collected[macIndex].hadFail, hasRemainingBlockingIOS
                )
            }
        }

        var resultObjects: [Any] = []
        var totalFindings = 0
        var totalDeduplicatedShared = 0
        var anyFail = false
        var anySkipped = false
        var anyError = false
        var firstErrorExit: Int32?
        var plainLines: [String] = []

        for entry in collected {
            let item = entry.item
            let platformExit = entry.effectiveExit
            if entry.hadError {
                anyError = true
                if firstErrorExit == nil { firstErrorExit = entry.firstErrorExit ?? platformExit }
            }
            if entry.hadFail { anyFail = true }
            if entry.hadInfra { anySkipped = true }

            let unmutedCount = entry.findings.filter { $0["mutedReason"] == nil }.count
            var platformObj = entry.lastObj
            platformObj["platform"] = item.platform.rawValue
            platformObj["target"] = item.dirs.count == 1 ? item.dirs[0].path : baseDir.path
            platformObj["targets"] = item.dirs.map(\.path)
            platformObj["findings"] = entry.findings
            platformObj["findingCount"] = unmutedCount
            platformObj["suppressed"] = entry.suppressed
            var platInline = 0
            var platAllowlist = 0
            var platByRule: [String: Int] = [:]
            for sup in entry.suppressed {
                if (sup["reason"] as? String) == "faber.allowlist.json" {
                    platAllowlist += 1
                } else {
                    platInline += 1
                }
                let rid = (sup["ruleId"] as? String) ?? "unknown"
                platByRule[rid, default: 0] += 1
            }
            let platTotalSup = entry.suppressed.count
            let platBudgetExceeded = entry.resolvedMaxAllowed.map { platTotalSup > $0 } ?? false
            var platBudgetObj: [String: Any] = [
                "inlineCount": platInline,
                "allowlistCount": platAllowlist,
                "totalSuppressed": platTotalSup,
                "exceeded": platBudgetExceeded,
                "byRule": platByRule,
            ]
            if let maxA = entry.resolvedMaxAllowed { platBudgetObj["maxAllowed"] = maxA }
            platformObj["suppressionBudget"] = platBudgetObj
            let (platCovStatus, platUnmeasured) = coveragePair(
                staticExecuted: entry.anyStaticExecuted,
                assetsMeasured: entry.anyAssetsMeasured
            )
            platformObj["coverageStatus"] = platCovStatus
            platformObj["unmeasuredTiers"] = platUnmeasured
            if var summary = platformObj["summary"] as? [String: Any] {
                summary["totalFindings"] = unmutedCount
                summary["measuredCount"] = entry.findings.filter { ($0["confidence"] as? String) == "measured" }.count
                summary["suppressedCount"] = platTotalSup
                summary["filesScanned"] = entry.totalFilesScanned
                platformObj["summary"] = summary
            }
            if entry.deduplicatedSharedCount > 0 {
                platformObj["deduplicatedSharedCount"] = entry.deduplicatedSharedCount
                platformObj["deduplicatedFindings"] = entry.deduplicatedFindings
                if let against = entry.deduplicatedAgainst {
                    platformObj["deduplicatedAgainst"] = against
                }
                totalDeduplicatedShared += entry.deduplicatedSharedCount
            }
            platformObj["exitCode"] = Int(platformExit)
            let verdictLabel = platformExit == 0 ? "PASS" : (platformExit == 3 ? "SKIPPED" : (platformExit == 1 ? "FAIL" : "ERROR"))
            platformObj["status"] = verdictLabel
            if platformObj["verdict"] != nil { platformObj["verdict"] = verdictLabel }
            totalFindings += unmutedCount
            resultObjects.append(platformObj)

            let dedupNote = entry.deduplicatedSharedCount > 0
                ? " (deduplicated \(entry.deduplicatedSharedCount) shared with \(entry.deduplicatedAgainst ?? "macos"))"
                : ""
            plainLines.append("  [\(item.platform.rawValue)] \(verdictLabel) findings=\(unmutedCount)\(dedupNote) (\(item.dirs.map(\.path).joined(separator: ", ")))")
        }

        let anyAggStaticExecuted = collected.contains { $0.anyStaticExecuted }
        let anyAggAssetsMeasured = collected.contains { $0.anyAssetsMeasured }
        let (overallCovStatus, overallUnmeasured) = coveragePair(
            staticExecuted: anyAggStaticExecuted,
            assetsMeasured: anyAggAssetsMeasured
        )
        var seenAllSup = Set<String>()
        var allInline = 0
        var allAllowlist = 0
        var allByRule: [String: Int] = [:]
        var overallMaxAllowed = command.maxSuppressions
        for entry in collected {
            if overallMaxAllowed == nil, let m = entry.resolvedMaxAllowed { overallMaxAllowed = m }
            for sup in entry.suppressed {
                let relP = (sup["path"] as? String) ?? ""
                let line = (sup["line"] as? Int) ?? 0
                let rid = (sup["ruleId"] as? String) ?? ""
                let rsn = (sup["reason"] as? String) ?? ""
                guard seenAllSup.insert("\(relP)|\(line)|\(rid)").inserted else { continue }
                if rsn == "faber.allowlist.json" { allAllowlist += 1 } else { allInline += 1 }
                allByRule[rid, default: 0] += 1
            }
        }
        let allTotalSup = allInline + allAllowlist
        let overallBudgetExceeded = overallMaxAllowed.map { allTotalSup > $0 } ?? false
        var overallBudget: [String: Any] = [
            "inlineCount": allInline,
            "allowlistCount": allAllowlist,
            "totalSuppressed": allTotalSup,
            "exceeded": overallBudgetExceeded,
            "byRule": allByRule,
        ]
        if let overallMaxAllowed { overallBudget["maxAllowed"] = overallMaxAllowed }
        var aggregateFindings: [[String: Any]] = []
        if overallBudgetExceeded {
            anyFail = true
            let alreadyReported = collected.contains { entry in
                entry.findings.contains { ($0["ruleId"] as? String) == "AUD-SUPPRESSION-BUDGET" }
            }
            if !alreadyReported {
                aggregateFindings.append([
                    "ruleId": "AUD-SUPPRESSION-BUDGET",
                    "source": "static",
                    "tier": "static",
                    "severity": "error",
                    "confidence": "measured",
                    "message": "Suppression budget exceeded: \(allTotalSup) active suppression(s) > max allowed \(overallMaxAllowed ?? 0).",
                    "path": "",
                    "line": 0,
                    "snippet": "",
                    "elementId": "",
                ])
            }
        }
        let overallExit = faber_cli_hig_exit_v1(anyError, anyFail, anySkipped, firstErrorExit ?? 2)
        let overallVerdict = [0: "PASS", 1: "FAIL", 3: "SKIPPED"][Int(overallExit)] ?? "ERROR"
        var payload: [String: Any] = [
            "schemaVersion": "1.0",
            "mode": "multi-platform",
            "target": baseDir.path,
            "platforms": targets.map(\.platform.rawValue),
            "coverageStatus": overallCovStatus,
            "unmeasuredTiers": overallUnmeasured,
            "suppressionBudget": overallBudget,
            "status": overallVerdict,
            "verdict": overallVerdict,
            "exitCode": Int(overallExit),
            "totalFindings": totalFindings + aggregateFindings.count,
            "results": resultObjects,
        ]
        if !aggregateFindings.isEmpty {
            payload["findings"] = aggregateFindings
        }
        if totalDeduplicatedShared > 0 {
            payload["deduplicatedSharedFindings"] = totalDeduplicatedShared
        }
        if command.json {
            let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            return CLIOutput(stdout: String(decoding: encoded, as: UTF8.self) + "\n", stderr: "", exitCode: overallExit)
        }
        let header = "STATIC AUDIT \(overallVerdict) (\(targets.count) platforms, \(totalFindings + aggregateFindings.count) findings): \(baseDir.path)"
        return CLIOutput(stdout: ([header] + plainLines).joined(separator: "\n") + "\n", stderr: "", exitCode: overallExit)
    }

    static func hig(_ verb: HIGVerb) throws -> CLIOutput {
        // Lock HIG queries directly to the verified embedded `FaberSpecRegistry` bundle
        // so Mac CLI/MCP and `PortableGuidelinesStore` read the exact same version & bytes.
        let registry = GuidelinesRegistry(specRegistry: .shared)
        switch verb {
        case .eras(let path, let json):
            let yaml = try path.map { try String(contentsOfFile: $0, encoding: .utf8) }
            if let yaml { _ = try FaberManifest.parse(yaml: yaml) }
            let cards = FaberEraDigest.cards(guidelinesDirectory: try? registry.resolveGuidelinesDirectory(), projectYAML: yaml)
            return emit(cards, exit: 0, json: json, plain: cards.map {
                [$0.platformKey, $0.designChip, $0.toolsChip].joined(separator: " · ")
            }.joined(separator: "\n"))
        case .list(let platform, let limit, let offset, let compact, let json):
            let (resolvedLimit, resolvedOffset): (Int, Int)
            do {
                (resolvedLimit, resolvedOffset) = try PortableGuidelinesStore.validatePagination(limit: limit, offset: offset)
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let all = try registry.loadRules(platform: try platform.map { try specPlatform($0) })
            return emitPaginatedHIG(all, offset: resolvedOffset, limit: resolvedLimit, compact: compact, json: json, noun: "rule(s)")
        case .rule(let id, let platform, let json):
            guard let rule = try registry.rule(idOrAlias: id, platform: try platform.map { try specPlatform($0) }) else {
                let receipt = CLIErrorReceipt.make(
                    message: "Unknown guideline '\(id)'.",
                    exitCode: 2,
                    code: "NOT_FOUND",
                    hint: "Run 'faber hig search <query> --json' to discover valid guideline IDs.",
                    retryable: false
                )
                return emit(receipt, exit: 2, json: json, plain: receipt.error.message)
            }
            return emit(rule, exit: 0, json: json, plain: "\(rule.id) \(rule.title)")
        case .crosswalk(let pattern, let json):
            guard let row = try registry.crosswalk(patternID: pattern) else {
                let receipt = CLIErrorReceipt.make(
                    message: "Unknown crosswalk pattern '\(pattern)'.",
                    exitCode: 2,
                    code: "NOT_FOUND",
                    hint: "Run 'faber hig list --json' to inspect available patterns.",
                    retryable: false
                )
                return emit(receipt, exit: 2, json: json, plain: receipt.error.message)
            }
            return emit(row, exit: 0, json: json, plain: "\(row.id) \(row.title)")
        case .search(let query, let platform, let limit, let offset, let compact, let json):
            let (resolvedLimit, resolvedOffset): (Int, Int)
            do {
                (resolvedLimit, resolvedOffset) = try PortableGuidelinesStore.validatePagination(limit: limit, offset: offset)
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let all = try registry.searchRules(query: query, platform: try platform.map { try specPlatform($0) })
            return emitPaginatedHIG(all, offset: resolvedOffset, limit: resolvedLimit, compact: compact, json: json, noun: "match(es)")
        }
    }

    private static func emitPaginatedHIG(
        _ all: [GuidelineRule],
        offset: Int,
        limit: Int,
        compact: Bool,
        json: Bool,
        noun: String
    ) -> CLIOutput {
        let count = faber_cli_hig_page_v1(all.count, offset, limit)
        let sliced = count > 0 ? Array(all[offset..<(offset + count)]) : []
        let truncated = offset + sliced.count < all.count
        if compact {
            let compactRules = sliced.map {
                CompactHIGRule(id: $0.id, platform: $0.platform, severity: $0.severity, title: $0.title)
            }
            let receipt = CompactHIGListReceipt(
                ok: true,
                mode: "local",
                total: all.count,
                count: compactRules.count,
                offset: offset,
                limit: limit,
                truncated: truncated,
                compact: true,
                rules: compactRules
            )
            return emit(receipt, exit: 0, json: json, plain: "\(compactRules.count)/\(all.count) \(noun)")
        }
        let receipt = HIGListReceipt(
            ok: true,
            mode: "local",
            total: all.count,
            count: sliced.count,
            offset: offset,
            limit: limit,
            truncated: truncated,
            compact: false,
            rules: sliced
        )
        return emit(receipt, exit: 0, json: json, plain: "\(sliced.count)/\(all.count) \(noun)")
    }
}

extension CLIParser {
    static func parseHIGAudit(_ args: [String]) throws -> CLICommand {
        var targetPath: String?
        var targetId: String?
        var manifestPath: String?
        var geometryJSON: String?
        var bundlePath: String?
        var imagePath: String?
        var includeInferred = false
        var platform = "web"
        var platformExplicit = false
        var staticAudit = false
        var liveAudit = false
        var rubric = false
        var strict = false
        var changedOnly = false
        var baseline: String?
        var maxSuppressions: Int?
        var requireFull = false
        var evidenceReceipt: String?
        var critique = false
        var requireCritique = false
        var authorFamily: String?
        var mode: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--static" { staticAudit = true; i += 1; continue }
            if arg == "--live" { liveAudit = true; i += 1; continue }
            if arg == "--include-inferred" { includeInferred = true; i += 1; continue }
            if arg == "--rubric" { rubric = true; i += 1; continue }
            if arg == "--strict" { strict = true; i += 1; continue }
            if arg == "--changed-only" { changedOnly = true; i += 1; continue }
            if arg == "--require-full" { requireFull = true; i += 1; continue }
            if arg == "--critique" { critique = true; i += 1; continue }
            if arg == "--require-critique" { requireCritique = true; critique = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "audit") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform":
                    platform = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    platformExplicit = true
                case "--baseline": baseline = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--evidence-receipt": evidenceReceipt = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--author-family": authorFamily = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--max-suppressions":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    guard let parsed = Int(raw), parsed >= 0 else {
                        throw CLIError.usage("Option '--max-suppressions' requires a non-negative integer.")
                    }
                    maxSuppressions = parsed
                case "--mode":
                    let val = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    guard val == "fast" || val == "evidence" else {
                        throw CLIError.usage("audit --mode must be 'fast' or 'evidence'")
                    }
                    mode = val
                case "--path": targetPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--manifest": manifestPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--bundle": bundlePath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--image": imagePath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--geometry-json", "--inspect-json": geometryJSON = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--target":
                    let val = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    let explicitManifest = args.contains { $0 == "--manifest" || $0.hasPrefix("--manifest=") }
                    if !explicitManifest && targetPath == nil && FileManager.default.fileExists(atPath: val) {
                        targetPath = val
                    } else {
                        targetId = val
                    }
                default: throw CLIError.usage("Unknown option '\(flag)' for orthogonal 'audit'.")
                }
            } else if targetPath == nil {
                targetPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for orthogonal 'audit'.")
            }
        }
        platform = platform == "harmonyos" ? "harmony" : platform
        _ = try faberPlatform(platform)
        if bundlePath != nil && (geometryJSON != nil || imagePath != nil) {
            throw CLIError.usage("Use either --bundle or a single observation with --inspect-json and --image.")
        }
        if !staticAudit && !liveAudit && !rubric {
            liveAudit = geometryJSON != nil || bundlePath != nil
            staticAudit = !liveAudit
        }
        return .higAudit(HIGAuditCommand(
            targetPath: targetPath,
            targetId: targetId,
            manifestPath: manifestPath,
            geometryJSON: geometryJSON,
            bundlePath: bundlePath,
            imagePath: imagePath,
            includeInferred: includeInferred,
            platform: platform,
            platformExplicit: platformExplicit,
            staticAudit: staticAudit,
            liveAudit: liveAudit,
            rubric: rubric,
            strict: strict,
            changedOnly: changedOnly,
            baseline: baseline,
            maxSuppressions: maxSuppressions,
            requireFull: requireFull,
            evidenceReceipt: evidenceReceipt,
            critique: critique,
            requireCritique: requireCritique,
            authorFamily: authorFamily,
            json: json,
            mode: mode
        ))
    }

    static func parseHIG(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber hig eras|list|rule|crosswalk|search|brief|learn|promote") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "hig") }
        var platform: String?
        var limit: Int?
        var offset: Int?
        var compact = true
        var json = false
        var positional: [String] = []
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--compact" { compact = true; i += 1; continue }
            if arg == "--full" { compact = false; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "hig") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform": platform = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--limit":
                    let val = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    guard faber_cli_hig_limit_v1(Int64(val), false) else { throw CLIError.usage("Option '--limit' must be in 1...500.") }
                    limit = val
                case "--offset":
                    let val = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    guard val >= 0 else { throw CLIError.usage("Option '--offset' must be >= 0.") }
                    offset = val
                default: throw CLIError.usage("Unknown option '\(flag)' for 'hig'.")
                }
            } else {
                positional.append(arg)
                i += 1
            }
        }
        if platform == "harmonyos" { platform = "harmony" }
        if let platform { _ = try faberPlatform(platform) }
        switch verb {
        case "eras":
            guard positional.count <= 1, platform == nil, limit == nil, offset == nil else {
                throw CLIError.usage("Usage: faber hig eras [faber.yaml] [--json]")
            }
            return .hig(.eras(path: positional.first, json: json))
        case "list": return .hig(.list(platform: platform, limit: limit, offset: offset, compact: compact, json: json))
        case "rule":
            guard let id = positional.first else { throw CLIError.usage("hig rule requires an id") }
            return .hig(.rule(id: id, platform: platform, json: json))
        case "crosswalk":
            guard let pattern = positional.first else { throw CLIError.usage("hig crosswalk requires a pattern id") }
            return .hig(.crosswalk(pattern: pattern, json: json))
        case "search":
            guard let query = positional.first else { throw CLIError.usage("hig search requires a query") }
            return .hig(.search(query: query, platform: platform, limit: limit, offset: offset, compact: compact, json: json))
        default: throw CLIError.usage("Unknown hig verb '\(verb)'.")
        }
    }
}

private struct CompactHIGRule: Codable {
    var id: String
    var platform: String
    var severity: String
    var title: String
}

private struct CompactHIGListReceipt: Codable {
    var ok: Bool
    var mode: String
    var total: Int
    var count: Int
    var offset: Int
    var limit: Int
    var truncated: Bool
    var compact: Bool
    var rules: [CompactHIGRule]
}

private struct HIGListReceipt: Codable {
    var ok: Bool
    var mode: String
    var total: Int
    var count: Int
    var offset: Int
    var limit: Int
    var truncated: Bool
    var compact: Bool
    var rules: [GuidelineRule]
}
