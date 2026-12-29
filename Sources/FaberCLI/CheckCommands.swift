import Darwin
import FaberConformance
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

// MARK: - `faber check` Models

struct CheckCommand: Equatable, Sendable {
    var directory: String?
    var platform: String?
    var host: String? = nil
    var changedOnly: Bool = false
    var noAssets: Bool = false
    var native: Bool = false
    var updateSnapshots: Bool = false
    var maxSuppressions: Int? = nil
    var strict: Bool = false
    var evidenceReceipt: String? = nil
    var json: Bool = false
}

struct CheckSuppressionSummary: Codable, Equatable, Sendable {
    let inlineCount: Int
    let allowlistCount: Int
    let totalSuppressed: Int
    let maxAllowed: Int?
    let exceeded: Bool
    let byRule: [String: Int]
}

struct CheckAssetCheckItem: Codable, Equatable, Sendable {
    let id: String
    let platform: String
    let status: String
    let path: String
    let detail: String
    let metric: Double?
}

struct CheckAssetResult: Codable, Equatable, Sendable {
    let status: String
    let exitCode: Int
    let root: String
    let failureCount: Int
    let checks: [CheckAssetCheckItem]
}

struct CheckNativeResult: Codable, Equatable, Sendable {
    let platform: String
    let status: String
    let reason: String
    let detail: String
    let remediation: String?
    let axeStatus: String?
    let detectorsStatus: String?
    let runnerHost: String?
    let snapshotUpdated: Bool
    let snapshots: [NativeAuditSnapshotRecord]
    let findings: [UnifiedAuditFinding]
    let cellsMeasured: Int

    init(
        platform: String,
        status: String,
        reason: String,
        detail: String,
        remediation: String? = nil,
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

struct FaberCheckReceipt: Codable, Equatable, Sendable {
    let schemaVersion: String
    let target: String
    let overallVerdict: String
    let exitCode: Int
    let coverageStatus: String
    let unmeasuredTiers: [String]
    let updateSnapshotsRequested: Bool
    let suppressionSummary: CheckSuppressionSummary
    let staticResults: [UnifiedAuditReceipt]
    let assetResult: CheckAssetResult?
    let nativeResults: [CheckNativeResult]
    let remediation: [String]
    let headSha: String?
    let visualEvidenceSha: String?
    let surfaceCoverage: SurfaceCoverageSummary?
    let evidenceFreshness: EvidenceFreshnessSummary?

    init(
        schemaVersion: String,
        target: String,
        overallVerdict: String,
        exitCode: Int,
        coverageStatus: String,
        unmeasuredTiers: [String],
        updateSnapshotsRequested: Bool,
        suppressionSummary: CheckSuppressionSummary,
        staticResults: [UnifiedAuditReceipt],
        assetResult: CheckAssetResult?,
        nativeResults: [CheckNativeResult],
        remediation: [String],
        headSha: String? = nil,
        visualEvidenceSha: String? = nil,
        surfaceCoverage: SurfaceCoverageSummary? = nil,
        evidenceFreshness: EvidenceFreshnessSummary? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.target = target
        self.overallVerdict = overallVerdict
        self.exitCode = exitCode
        self.coverageStatus = coverageStatus
        self.unmeasuredTiers = unmeasuredTiers
        self.updateSnapshotsRequested = updateSnapshotsRequested
        self.suppressionSummary = suppressionSummary
        self.staticResults = staticResults
        self.assetResult = assetResult
        self.nativeResults = nativeResults
        self.remediation = remediation
        self.headSha = headSha
        self.visualEvidenceSha = visualEvidenceSha
        self.surfaceCoverage = surfaceCoverage
        self.evidenceFreshness = evidenceFreshness
    }
}

// MARK: - `faber check` Parser & Runner

enum CheckCommands {
    static func parse(_ args: [String]) throws -> CLICommand {
        var directory: String?
        var platform: String?
        var host: String?
        var changedOnly = false
        var noAssets = false
        var native = false
        var updateSnapshots = false
        var maxSuppressions: Int?
        var strict = false
        var evidenceReceipt: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "check")
            }
            if arg == "--changed-only" { changedOnly = true; i += 1; continue }
            if arg == "--no-assets" { noAssets = true; i += 1; continue }
            if arg == "--native" { native = true; i += 1; continue }
            if arg == "--update-snapshots" { updateSnapshots = true; i += 1; continue }
            if arg == "--strict" { strict = true; i += 1; continue }
            if arg == "--json" { json = true; i += 1; continue }
            if let (flag, inline) = CLIParser.splitFlag(arg) {
                let value = try CLIParser.consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                switch flag {
                case "--platform":
                    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let mapped = normalized == "harmonyos" ? "harmony" : normalized
                    _ = try CLIParser.parsePlatformID(mapped)
                    platform = mapped
                case "--host":
                    host = value.trimmingCharacters(in: .whitespacesAndNewlines)
                case "--dir", "--path":
                    directory = value
                case "--max-suppressions":
                    guard let parsed = Int(value), parsed >= 0 else {
                        throw CLIError.usage("Option '--max-suppressions' requires a non-negative integer (got '\(value)').")
                    }
                    maxSuppressions = parsed
                case "--evidence-receipt":
                    evidenceReceipt = value.trimmingCharacters(in: .whitespacesAndNewlines)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'check'.")
                }
            } else if directory == nil {
                directory = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'check'.")
            }
        }
        return .check(CheckCommand(
            directory: directory,
            platform: platform,
            host: host,
            changedOnly: changedOnly,
            noAssets: noAssets,
            native: native,
            updateSnapshots: updateSnapshots,
            maxSuppressions: maxSuppressions,
            strict: strict,
            evidenceReceipt: evidenceReceipt,
            json: json
        ))
    }

    static func foldNativeResults(
        _ results: [NativeAuditResult],
        strict: Bool,
        staticExecuted: Bool,
        assetsMeasured: Bool
    ) -> (nativeResults: [CheckNativeResult], hadFail: Bool, hadInfra: Bool, nativeAllMeasured: Bool, coverageStatus: String, unmeasured: [String], remediation: [String]) {
        var checkResults: [CheckNativeResult] = []
        var hadFail = false
        var hadInfra = false
        var allMeasured = !results.isEmpty
        var remediation: [String] = []

        for result in results {
            let strictWarningFail = strict && result.findings.contains {
                $0.confidence == "measured" && $0.severity == "warning"
            }
            let effectiveStatus: String
            let effectiveReason: String
            if result.status == "FAIL" || result.exitCode == 1 || strictWarningFail {
                effectiveStatus = "FAIL"
                effectiveReason = strictWarningFail && result.status != "FAIL" ? "STRICT_WARNINGS" : result.reason
                hadFail = true
            } else if result.status == "INFRA_ERROR" || result.exitCode == 3 {
                effectiveStatus = "INFRA_ERROR"
                effectiveReason = result.reason
                hadInfra = true
            } else {
                effectiveStatus = result.status
                effectiveReason = result.reason
            }
            if !result.isMeasured {
                allMeasured = false
            }
            if !result.remediation.isEmpty {
                remediation.append("[\(result.platform):native] \(result.remediation)")
            }
            checkResults.append(CheckNativeResult(
                platform: result.platform,
                status: effectiveStatus,
                reason: effectiveReason,
                detail: result.detail,
                remediation: result.remediation.isEmpty ? nil : result.remediation,
                axeStatus: result.axeStatus,
                detectorsStatus: result.detectorsStatus,
                runnerHost: result.runnerHost,
                snapshotUpdated: result.snapshotUpdated,
                snapshots: result.snapshots,
                findings: result.findings,
                cellsMeasured: result.cellsMeasured
            ))
        }

        var unmeasured = Set<String>()
        if !staticExecuted {
            unmeasured.insert("static")
        }
        if !assetsMeasured {
            unmeasured.insert("assets")
        }
        if !allMeasured {
            unmeasured.insert("runtime")
            unmeasured.insert("native")
        }

        let coverageStatus: String
        if staticExecuted && assetsMeasured && allMeasured {
            coverageStatus = "FULL"
        } else if staticExecuted && allMeasured {
            coverageStatus = "STATIC_AND_NATIVE_PARTIAL"
        } else if assetsMeasured && allMeasured {
            coverageStatus = "ASSETS_AND_NATIVE_PARTIAL"
        } else if allMeasured {
            coverageStatus = "NATIVE_ONLY_PARTIAL"
        } else if staticExecuted && assetsMeasured {
            coverageStatus = "STATIC_AND_ASSETS_PARTIAL"
        } else if staticExecuted {
            coverageStatus = "STATIC_ONLY_PARTIAL"
        } else if assetsMeasured {
            coverageStatus = "ASSETS_ONLY_PARTIAL"
        } else {
            coverageStatus = "UNMEASURED"
        }

        return (checkResults, hadFail, hadInfra, allMeasured, coverageStatus, unmeasured.sorted(), remediation)
    }

    static func run(_ command: CheckCommand) -> CLIOutput {
        let baseDir = URL(fileURLWithPath: command.directory ?? FileManager.default.currentDirectoryPath).standardizedFileURL
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: baseDir.path, isDirectory: &isDir)
        guard exists else {
            let receipt = FaberCheckReceipt(
                schemaVersion: "1.0",
                target: baseDir.path,
                overallVerdict: "INFRA_ERROR",
                exitCode: 3,
                coverageStatus: "UNMEASURED",
                unmeasuredTiers: ["assets", "runtime", "static"],
                updateSnapshotsRequested: command.updateSnapshots,
                suppressionSummary: CheckSuppressionSummary(
                    inlineCount: 0, allowlistCount: 0, totalSuppressed: 0,
                    maxAllowed: command.maxSuppressions, exceeded: false, byRule: [:]
                ),
                staticResults: [],
                assetResult: nil,
                nativeResults: [],
                remediation: ["Target path does not exist: \(baseDir.path)"]
            )
            return render(receipt, json: command.json)
        }

        let targets = resolveTargets(baseDir: baseDir, explicitPlatform: command.platform)
        let conformanceBin = resolveConformanceBin()
        let auditEnv: [String: String] = conformanceBin.map { ["FABER_CONFORMANCE_BIN": $0] } ?? [:]
        let bridge = UnifiedAuditBridge()
        var staticResults: [UnifiedAuditReceipt] = []
        var remediation: [String] = []
        var hadFail = false
        var hadInfra = false

        var seenSuppressedKeys = Set<String>()
        var inlineCount = 0
        var allowlistCount = 0
        var byRule: [String: Int] = [:]
        var resolvedMaxAllowed = command.maxSuppressions
        var budgetExceededFromChild = false
        var staticExecuted = false

        // Stage 1: Static audit batched once per target platform (skipping embedded surface coverage).
        for (platform, dirs) in targets {
            let specPlatform: PlatformID
            do {
                specPlatform = try CLIParser.parsePlatformID(platform.rawValue)
            } catch {
                hadInfra = true
                remediation.append("Unsupported platform '\(platform.rawValue)'.")
                continue
            }
            let batchedSourcePaths: [URL]? = (dirs.count == 1 && dirs[0].standardizedFileURL == baseDir.standardizedFileURL)
                ? nil
                : dirs
            do {
                let receipt = try bridge.run(
                    options: UnifiedAuditOptions(
                        targetPath: baseDir,
                        sourcePaths: batchedSourcePaths,
                        skipSurfaceCoverage: true,
                        platform: specPlatform,
                        staticAudit: true,
                        liveAudit: false,
                        rubricAudit: false,
                        strict: command.strict,
                        changedOnly: command.changedOnly,
                        maxSuppressions: command.maxSuppressions
                    ),
                    environmentOverrides: auditEnv
                )
                staticResults.append(receipt)
                if receipt.exitCode == 1 || receipt.verdict == .fail {
                    hadFail = true
                } else if receipt.exitCode == 3 || receipt.verdict == .infraError || receipt.verdict == .skipped {
                    hadInfra = true
                    if let reason = receipt.reason, !reason.isEmpty {
                        remediation.append("[\(platform.rawValue)] \(reason)")
                    }
                }
                let childUnmeasuredStatic = receipt.unmeasuredTiers?.contains("static") ?? false
                if receipt.exitCode != 3
                    && receipt.verdict != .infraError
                    && receipt.verdict != .skipped
                    && receipt.summary.filesScanned > 0
                    && !childUnmeasuredStatic {
                    staticExecuted = true
                }
                if resolvedMaxAllowed == nil, let childMax = receipt.suppressionBudget?.maxAllowed {
                    resolvedMaxAllowed = childMax
                }
                if receipt.suppressionBudget?.exceeded == true {
                    budgetExceededFromChild = true
                }
                for item in receipt.suppressed {
                    let repoRelPath = repoRelativePath(item.path, scannedDir: baseDir, baseDir: baseDir)
                    let key = "\(repoRelPath)|\(item.line)|\(item.ruleId)"
                    guard seenSuppressedKeys.insert(key).inserted else { continue }
                    if item.reason == "faber.allowlist.json" {
                        allowlistCount += 1
                    } else {
                        inlineCount += 1
                    }
                    byRule[item.ruleId, default: 0] += 1
                }
            } catch {
                hadInfra = true
                remediation.append("[\(platform.rawValue)] Static audit failed to launch: \(error.localizedDescription)")
            }
        }

        let totalSuppressed = inlineCount + allowlistCount
        let exceeded = budgetExceededFromChild || (resolvedMaxAllowed.map { totalSuppressed > $0 } ?? false)
        if exceeded {
            hadFail = true
            let capText = resolvedMaxAllowed.map(String.init) ?? "?"
            remediation.append("Suppression budget exceeded (\(totalSuppressed) active > max \(capText)). Remove faber-allow comments or raise audit.max_suppressions in faber.yaml.")
        } else if totalSuppressed > 10 {
            remediation.append("WARNING: \(totalSuppressed) active faber-allow suppressions detected (>10). Set audit.max_suppressions in faber.yaml or --max-suppressions to ratchet them down.")
        }

        let suppressionSummary = CheckSuppressionSummary(
            inlineCount: inlineCount,
            allowlistCount: allowlistCount,
            totalSuppressed: totalSuppressed,
            maxAllowed: resolvedMaxAllowed,
            exceeded: exceeded,
            byRule: byRule
        )

        // Stage 2: Binary & icon assets (`conformance/asset_gate.py`)
        var assetResult: CheckAssetResult?
        var assetsMeasured = false
        if !command.noAssets {
            let assetOutput = HIGImmunityCommands.runAsset(AssetAuditCommand(
                path: baseDir.path,
                platform: command.platform,
                json: true
            ))
            let rawData = Data(assetOutput.stdout.utf8)
            if let decoded = try? JSONDecoder().decode(CheckAssetResult.self, from: rawData) {
                let isOnlyAssetsNone = !decoded.checks.isEmpty && decoded.checks.allSatisfy { $0.id == "ASSETS-NONE" }
                if isOnlyAssetsNone {
                    assetResult = CheckAssetResult(
                        status: "UNMEASURED",
                        exitCode: 0,
                        root: decoded.root,
                        failureCount: 0,
                        checks: decoded.checks
                    )
                    remediation.append("No recognizable icon assets found under \(baseDir.path); add platform icon assets or pass --no-assets.")
                } else if decoded.exitCode == 3 || decoded.status == "INFRA" {
                    assetResult = CheckAssetResult(
                        status: "INFRA_ERROR",
                        exitCode: decoded.exitCode,
                        root: decoded.root,
                        failureCount: decoded.failureCount,
                        checks: decoded.checks
                    )
                    hadInfra = true
                    remediation.append("Asset gate infrastructure error; ensure Pillow is installed and asset paths are readable.")
                } else {
                    assetResult = decoded
                    assetsMeasured = true
                    if decoded.exitCode != 0 || decoded.status == "FAIL" || decoded.failureCount > 0 {
                        hadFail = true
                        let failIds = Array(Set(decoded.checks.filter { $0.status == "FAIL" }.map(\.id))).sorted()
                        remediation.append("Asset gate failed (\(failIds.joined(separator: ", "))); inspect assetResult.checks for paths and optical metrics.")
                    }
                }
            } else {
                hadInfra = true
                let detail = assetOutput.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                assetResult = CheckAssetResult(
                    status: "INFRA_ERROR",
                    exitCode: Int(assetOutput.exitCode == 0 ? 3 : assetOutput.exitCode),
                    root: baseDir.path,
                    failureCount: 0,
                    checks: []
                )
                remediation.append("Asset gate returned unreadable output\(detail.isEmpty ? "" : ": \(detail)").")
            }
        }

        // Stage 3: Native OS Audits (Web headless Playwright/axe + Apple remote Mac mini XCUI)
        var nativeResults: [CheckNativeResult] = []
        let coverageStatus: String
        let unmeasuredTiers: [String]
        if command.native {
            var rawNative: [NativeAuditResult] = []
            for (platform, _) in targets {
                let result: NativeAuditResult
                switch platform {
                case .web:
                    result = WebNativeAuditDriver.run(
                        projectRoot: baseDir,
                        updateSnapshots: command.updateSnapshots
                    )
                case .macos, .ios:
                    result = AppleNativeAuditDriver.run(
                        projectRoot: baseDir,
                        platform: platform.rawValue,
                        explicitHost: command.host,
                        updateSnapshots: command.updateSnapshots
                    )
                default:
                    result = NativeAuditResult(
                        platform: platform.rawValue,
                        status: "UNMEASURED",
                        reason: "NOT_CONFIGURED",
                        exitCode: 0,
                        detail: "Native OS audit driver is not yet implemented for '\(platform.rawValue)'. Use 'faber matrix --json' for visual capture.",
                        remediation: "Run 'faber matrix --json' or use Web/Apple native drivers."
                    )
                }
                rawNative.append(result)
            }
            let folded = foldNativeResults(
                rawNative,
                strict: command.strict,
                staticExecuted: staticExecuted,
                assetsMeasured: assetsMeasured
            )
            nativeResults = folded.nativeResults
            if folded.hadFail { hadFail = true }
            if folded.hadInfra { hadInfra = true }
            remediation.append(contentsOf: folded.remediation)
            coverageStatus = folded.coverageStatus
            unmeasuredTiers = folded.unmeasured
        } else {
            if command.updateSnapshots {
                remediation.append("--update-snapshots updates .faber/snapshots/**/*.tree.yaml when combined with --native.")
            }
            var unmeasured = Set<String>(["runtime"])
            if !staticExecuted { unmeasured.insert("static") }
            if !assetsMeasured { unmeasured.insert("assets") }
            unmeasuredTiers = unmeasured.sorted()
            if staticExecuted && assetsMeasured {
                coverageStatus = "STATIC_AND_ASSETS_PARTIAL"
            } else if staticExecuted {
                coverageStatus = "STATIC_ONLY_PARTIAL"
            } else if assetsMeasured {
                coverageStatus = "ASSETS_ONLY_PARTIAL"
            } else {
                coverageStatus = "UNMEASURED"
            }
        }

        let headSha = RubricCritiqueCommands.gitHeadSHA(at: baseDir)
        let surfaceCoverage = RubricCritiqueCommands.runSurfaceCoverage(
            at: baseDir,
            platform: command.platform
        )
        let evidenceFreshness = RubricCritiqueCommands.runEvidenceFreshness(
            at: baseDir,
            evidenceReceipt: command.evidenceReceipt.map { URL(fileURLWithPath: $0) },
            strict: command.strict,
            requireFull: false
        )
        if let surfWarning = surfaceCoverage?.warningMessage {
            remediation.append(surfWarning)
        }
        if let freshness = evidenceFreshness {
            let freshnessInvalid = freshness.status == "STALE" || freshness.status == "NO_VISUAL_EVIDENCE" || !freshness.findings.isEmpty
            if freshnessInvalid {
                for finding in freshness.findings {
                    remediation.append("WARNING: \(finding.ruleId) (\(finding.severity)) — \(finding.message)")
                }
                if command.strict {
                    hadFail = true
                }
            }
        }
        let nativeCapturedCleanly = !hadFail && !hadInfra
            && !nativeResults.isEmpty
            && nativeResults.contains {
                $0.status == "PASS" && $0.cellsMeasured > 0 && $0.detectorsStatus != "UNMEASURED"
            }
        let visualEvidenceSha = nativeCapturedCleanly ? headSha : evidenceFreshness?.visualEvidenceSha

        let overallVerdict: String
        let exitCode: Int
        if hadFail {
            overallVerdict = "FAIL"
            exitCode = 1
        } else if hadInfra {
            overallVerdict = "INFRA_ERROR"
            exitCode = 3
        } else {
            overallVerdict = "PASS"
            exitCode = 0
        }

        let receipt = FaberCheckReceipt(
            schemaVersion: "1.0",
            target: baseDir.path,
            overallVerdict: overallVerdict,
            exitCode: exitCode,
            coverageStatus: coverageStatus,
            unmeasuredTiers: unmeasuredTiers,
            updateSnapshotsRequested: command.updateSnapshots,
            suppressionSummary: suppressionSummary,
            staticResults: staticResults,
            assetResult: assetResult,
            nativeResults: nativeResults,
            remediation: remediation,
            headSha: headSha,
            visualEvidenceSha: visualEvidenceSha,
            surfaceCoverage: surfaceCoverage,
            evidenceFreshness: evidenceFreshness
        )
        return render(receipt, json: command.json)
    }

    private static func repoRelativePath(_ rawPath: String, scannedDir: URL, baseDir: URL) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let fullURL: URL = trimmed.hasPrefix("/")
            ? URL(fileURLWithPath: trimmed).standardizedFileURL
            : scannedDir.appendingPathComponent(trimmed).standardizedFileURL
        let basePath = baseDir.standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        if fullURL.path.hasPrefix(prefix) {
            return String(fullURL.path.dropFirst(prefix.count))
        }
        return trimmed
    }

    // Keep in sync with conformance/core_adapter.py and core/conformance/src/main.rs.
    static let expectedConformanceProtocol = 18

    private struct ConformanceProtocolReply: Decodable {
        let protocolVersion: Int
        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol"
        }
    }

    static func isCompatibleConformanceBin(_ path: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        guard let res = try? SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: path),
            arguments: ["protocol", "--json"],
            timeout: 3.0
        ), res.succeeded,
           let reply = try? JSONDecoder().decode(ConformanceProtocolReply.self, from: res.stdout) else {
            return false
        }
        return reply.protocolVersion == expectedConformanceProtocol
    }

    private static func currentExecutableURL() -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let raw = buffer.withUnsafeBufferPointer { ptr -> String in
            guard let base = ptr.baseAddress else { return "" }
            return String(cString: base)
        }
        guard raw.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: raw).resolvingSymlinksInPath()
    }

    /// Resolves a protocol-compatible `faber-conformance` strictly from Faber's own
    /// installation/checkout locations (never from the audited target repository or bare relative `argv[0]`).
    static func resolveConformanceBin(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        profile: FaberRuntimeProfile = .current,
        argv0: String? = CommandLine.arguments.first,
        executableURL: URL? = Bundle.main.executableURL,
        localBinDirectory: URL? = nil
    ) -> String? {
        if let envBin = environment["FABER_CONFORMANCE_BIN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envBin.isEmpty {
            let expanded = URL(fileURLWithPath: envBin).standardizedFileURL.path
            if isCompatibleConformanceBin(expanded) {
                return expanded
            }
            // Fall through to compatible Faber-owned helpers if explicit env binary is stale/missing.
        }

        let helperNames = profile.isDev
            ? ["faber-conformance-dev", "faber-conformance"]
            : ["faber-conformance"]
        let appBundles = profile.isDev
            ? ["Faber Dev.app", "Faber.app"]
            : ["Faber.app"]

        var candidates: [URL] = []
        var exeURLs: [URL] = []
        if let mainExe = executableURL, mainExe.path.hasPrefix("/") {
            exeURLs.append(mainExe.resolvingSymlinksInPath())
        }
        if let nsExe = currentExecutableURL() {
            exeURLs.append(nsExe)
        }
        // Only honor argv[0] when absolute; bare names like "faber" would resolve against audited cwd.
        if let argv0, argv0.hasPrefix("/") {
            exeURLs.append(URL(fileURLWithPath: argv0).resolvingSymlinksInPath())
        }
        for exe in exeURLs {
            let binDir = exe.deletingLastPathComponent()
            let parentDir = binDir.deletingLastPathComponent()
            for name in helperNames {
                candidates.append(binDir.appendingPathComponent(name))
                candidates.append(parentDir.appendingPathComponent("Helpers/\(name)"))
            }
        }

        let localBin = localBinDirectory ?? FaberEnvironment.systemHomeDirectory.appendingPathComponent(".local/bin", isDirectory: true)
        for name in helperNames {
            candidates.append(localBin.appendingPathComponent(name))
        }

        for bundle in appBundles {
            for name in helperNames {
                candidates.append(URL(fileURLWithPath: "/Applications/\(bundle)/Contents/Helpers/\(name)"))
                candidates.append(FaberEnvironment.userApplicationsDirectory.appendingPathComponent("\(bundle)/Contents/Helpers/\(name)"))
            }
        }

        // Faber's own checkout root derived from #filePath (never cwd or audited target repo).
        let faberRepoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(faberRepoRoot.appendingPathComponent("core/target/release/faber-conformance"))
        candidates.append(faberRepoRoot.appendingPathComponent("core/target/debug/faber-conformance"))

        var seen = Set<String>()
        for candidate in candidates {
            let path = candidate.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            if isCompatibleConformanceBin(path) {
                return path
            }
        }
        return nil
    }

    private static func resolveTargets(baseDir: URL, explicitPlatform: String?) -> [(FaberPlatform, [URL])] {
        if let explicitPlatform {
            let mapped = explicitPlatform.lowercased() == "harmonyos" ? "harmony" : explicitPlatform.lowercased()
            if let plat = FaberPlatform(rawValue: mapped) {
                return [(plat, [baseDir])]
            }
        }
        let discovered = OrthogonalCommands.discoverStaticAuditPlatforms(at: baseDir, manifestPath: nil)
        if !discovered.isEmpty {
            return discovered.map { ($0.platform, $0.dirs) }
        }
        return [(.web, [baseDir])]
    }

    private static func render(_ receipt: FaberCheckReceipt, json: Bool) -> CLIOutput {
        if json {
            let encoded = (try? CLIRunner.encodeJSON(receipt)) ?? "{}"
            return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: Int32(receipt.exitCode))
        }
        var lines: [String] = [
            "CHECK \(receipt.overallVerdict) (\(receipt.coverageStatus)): \(receipt.target)",
        ]
        if receipt.coverageStatus != "FULL" || receipt.suppressionSummary.totalSuppressed > 0 {
            var warnParts: [String] = []
            if !receipt.unmeasuredTiers.isEmpty {
                warnParts.append("unmeasured tiers: \(receipt.unmeasuredTiers.joined(separator: ", "))")
            }
            if receipt.suppressionSummary.totalSuppressed > 0 {
                let capNote = receipt.suppressionSummary.maxAllowed.map { " (max \($0))" } ?? ""
                let overNote = receipt.suppressionSummary.exceeded ? " [EXCEEDED]" : ""
                warnParts.append("\(receipt.suppressionSummary.totalSuppressed) faber-allow suppressions active\(capNote)\(overNote)")
            }
            lines.append("WARNING: \(receipt.coverageStatus) — \(warnParts.joined(separator: "; "))")
        }
        if let surfWarning = receipt.surfaceCoverage?.warningMessage {
            lines.append(surfWarning)
        }
        if let freshness = receipt.evidenceFreshness, freshness.status == "STALE" {
            for f in freshness.findings {
                lines.append("WARNING: \(f.ruleId) (\(f.severity)) \(f.path): \(f.message)")
            }
        }
        for sr in receipt.staticResults {
            lines.append("  [static:\(sr.platform)] \(sr.verdict.rawValue) findings=\(sr.summary.totalFindings) suppressed=\(sr.summary.suppressedCount) files=\(sr.summary.filesScanned)")
            for f in sr.findings {
                let loc = f.line > 0 ? "\(f.path):\(f.line)" : (f.path.isEmpty ? "-" : f.path)
                lines.append("    - [\(f.ruleId)] (\(f.confidence)/\(f.severity)) \(loc): \(f.message)")
            }
        }
        if let ar = receipt.assetResult {
            lines.append("  [assets] \(ar.status) failures=\(ar.failureCount) checks=\(ar.checks.count)")
            for chk in ar.checks where chk.status == "FAIL" {
                lines.append("    - [\(chk.id)] (\(chk.platform)) \(chk.path): \(chk.detail)")
            }
        }
        for nr in receipt.nativeResults {
            lines.append("  [native:\(nr.platform)] \(nr.status) (\(nr.reason)): \(nr.detail)")
            for f in nr.findings {
                let loc = f.cellId ?? (f.elementId.isEmpty ? "-" : f.elementId)
                lines.append("    - [\(f.ruleId)] (\(f.confidence)/\(f.severity)) \(loc): \(f.message)")
            }
        }
        for rem in receipt.remediation {
            lines.append("  hint: \(rem)")
        }
        let body = lines.joined(separator: "\n") + "\n"
        return CLIOutput(
            stdout: receipt.exitCode == 0 ? body : "",
            stderr: receipt.exitCode == 0 ? "" : body,
            exitCode: Int32(receipt.exitCode)
        )
    }
}
