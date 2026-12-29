import FaberConformance
import FaberProtocol
import FaberSpecRegistry
import Foundation

// MARK: - `faber check` Models

struct CheckCommand: Equatable, Sendable {
    var directory: String?
    var platform: String?
    var changedOnly: Bool = false
    var noAssets: Bool = false
    var native: Bool = false
    var updateSnapshots: Bool = false
    var maxSuppressions: Int? = nil
    var strict: Bool = false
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
}

// MARK: - `faber check` Parser & Runner

enum CheckCommands {
    static func parse(_ args: [String]) throws -> CLICommand {
        var directory: String?
        var platform: String?
        var changedOnly = false
        var noAssets = false
        var native = false
        var updateSnapshots = false
        var maxSuppressions: Int?
        var strict = false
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
                case "--dir", "--path":
                    directory = value
                case "--max-suppressions":
                    guard let parsed = Int(value), parsed >= 0 else {
                        throw CLIError.usage("Option '--max-suppressions' requires a non-negative integer (got '\(value)').")
                    }
                    maxSuppressions = parsed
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
            changedOnly: changedOnly,
            noAssets: noAssets,
            native: native,
            updateSnapshots: updateSnapshots,
            maxSuppressions: maxSuppressions,
            strict: strict,
            json: json
        ))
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

        // Stage 1: Static audit per target platform
        for (platform, dirs) in targets {
            let specPlatform: PlatformID
            do {
                specPlatform = try CLIParser.parsePlatformID(platform.rawValue)
            } catch {
                hadInfra = true
                remediation.append("Unsupported platform '\(platform.rawValue)'.")
                continue
            }
            for dir in dirs {
                do {
                    let receipt = try bridge.run(options: UnifiedAuditOptions(
                        targetPath: dir,
                        platform: specPlatform,
                        staticAudit: true,
                        liveAudit: false,
                        rubricAudit: false,
                        strict: command.strict,
                        changedOnly: command.changedOnly,
                        maxSuppressions: command.maxSuppressions
                    ))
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
                        let repoRelPath = repoRelativePath(item.path, scannedDir: dir, baseDir: baseDir)
                        let key = "\(platform.rawValue)|\(repoRelPath)|\(item.line)|\(item.ruleId)|\(item.reason)"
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

        // Stage 3: Native OS Audits (Wave 2 hook — honestly UNMEASURED, never fake PASS)
        var nativeResults: [CheckNativeResult] = []
        var nativeAllMeasured = false
        if command.native {
            for (platform, _) in targets {
                nativeResults.append(CheckNativeResult(
                    platform: platform.rawValue,
                    status: "UNMEASURED",
                    reason: "NOT_CONFIGURED",
                    detail: "Wave 2 native OS audit driver is not yet configured for '\(platform.rawValue)'. Use 'faber matrix --json' for visual capture."
                ))
            }
            nativeAllMeasured = false
            remediation.append("Native OS audit drivers (--native) are scheduled for Wave 2 and reported UNMEASURED (NOT_CONFIGURED).")
        }

        if command.updateSnapshots {
            remediation.append("--update-snapshots requested; baseline updates run via 'faber baseline save' or 'faber matrix' once live snapshots are captured.")
        }

        var unmeasured = Set<String>()
        unmeasured.insert("runtime")
        if !staticExecuted {
            unmeasured.insert("static")
        }
        if !assetsMeasured {
            unmeasured.insert("assets")
        }
        if command.native && !nativeAllMeasured {
            unmeasured.insert("native")
        }

        let coverageStatus: String
        if staticExecuted && assetsMeasured && nativeAllMeasured {
            coverageStatus = "FULL"
        } else if staticExecuted && assetsMeasured {
            coverageStatus = "STATIC_AND_ASSETS_PARTIAL"
        } else if staticExecuted {
            coverageStatus = "STATIC_ONLY_PARTIAL"
        } else if assetsMeasured {
            coverageStatus = "ASSETS_ONLY_PARTIAL"
        } else {
            coverageStatus = "UNMEASURED"
        }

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
            unmeasuredTiers: unmeasured.sorted(),
            updateSnapshotsRequested: command.updateSnapshots,
            suppressionSummary: suppressionSummary,
            staticResults: staticResults,
            assetResult: assetResult,
            nativeResults: nativeResults,
            remediation: remediation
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
