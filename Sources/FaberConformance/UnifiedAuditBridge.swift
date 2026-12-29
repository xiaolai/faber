import FaberRust
import FaberSpecRegistry
import FaberProtocol
import Foundation

// MARK: - Unified HIG Audit Receipt Models (conformance/audit.py)

public struct UnifiedAuditModes: Codable, Equatable, Hashable, Sendable {
    public let staticEnabled: Bool
    public let liveEnabled: Bool
    public let rubricEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case staticEnabled = "static"
        case liveEnabled = "live"
        case rubricEnabled = "rubric"
    }

    public init(staticEnabled: Bool, liveEnabled: Bool, rubricEnabled: Bool) {
        self.staticEnabled = staticEnabled
        self.liveEnabled = liveEnabled
        self.rubricEnabled = rubricEnabled
    }
}

public struct UnifiedAuditSummary: Codable, Equatable, Hashable, Sendable {
    public let totalFindings: Int
    public let measuredCount: Int
    public let inferredCount: Int
    public let advisoryCount: Int
    public let suppressedCount: Int
    public let filesScanned: Int
    public let elementsInspected: Int

    public init(
        totalFindings: Int,
        measuredCount: Int,
        inferredCount: Int,
        advisoryCount: Int,
        suppressedCount: Int,
        filesScanned: Int,
        elementsInspected: Int
    ) {
        self.totalFindings = totalFindings
        self.measuredCount = measuredCount
        self.inferredCount = inferredCount
        self.advisoryCount = advisoryCount
        self.suppressedCount = suppressedCount
        self.filesScanned = filesScanned
        self.elementsInspected = elementsInspected
    }
}

public struct UnifiedAuditFinding: Codable, Equatable, Hashable, Sendable {
    public let ruleId: String
    public let legacyAlias: String?
    public let source: String
    public let tier: String
    public let severity: String
    public let confidence: String
    public let message: String
    public let path: String
    public let line: Int
    public let snippet: String
    public let elementId: String
    public let cellId: String?
    public let metrics: JSONValue?
    public let officialCitation: String?
    public let nativeFix: String?

    public init(
        ruleId: String,
        legacyAlias: String? = nil,
        source: String,
        tier: String,
        severity: String,
        confidence: String,
        message: String,
        path: String = "",
        line: Int = 0,
        snippet: String = "",
        elementId: String = "",
        cellId: String? = nil,
        metrics: JSONValue? = nil,
        officialCitation: String? = nil,
        nativeFix: String? = nil
    ) {
        self.ruleId = ruleId
        self.legacyAlias = legacyAlias
        self.source = source
        self.tier = tier
        self.severity = severity
        self.confidence = confidence
        self.message = message
        self.path = path
        self.line = line
        self.snippet = snippet
        self.elementId = elementId
        self.cellId = cellId
        self.metrics = metrics
        self.officialCitation = officialCitation
        self.nativeFix = nativeFix
    }
}

public struct UnifiedAuditSuppressedItem: Codable, Equatable, Hashable, Sendable {
    public let ruleId: String
    public let reason: String
    public let source: String
    public let path: String
    public let line: Int

    public init(ruleId: String, reason: String, source: String, path: String = "", line: Int = 0) {
        self.ruleId = ruleId
        self.reason = reason
        self.source = source
        self.path = path
        self.line = line
    }
}

public struct UnifiedAuditBaselineInfo: Codable, Equatable, Hashable, Sendable {
    public let path: String
    public let suppressedCount: Int
    public let newFindingsCount: Int
    public let resolvedCount: Int

    public init(path: String, suppressedCount: Int, newFindingsCount: Int, resolvedCount: Int) {
        self.path = path
        self.suppressedCount = suppressedCount
        self.newFindingsCount = newFindingsCount
        self.resolvedCount = resolvedCount
    }
}

public struct DesktopSourceEvidence: Codable, Equatable, Hashable, Sendable {
    public let symbol: String
    public let path: String
    public let line: Int
}

public struct UnifiedAuditCoverage: Codable, Equatable, Hashable, Sendable {
    public let checkedRuleCount: Int
    public let totalPlatformRules: Int
    public let skippedRuntimeRuleCount: Int

    public init(checkedRuleCount: Int, totalPlatformRules: Int, skippedRuntimeRuleCount: Int) {
        self.checkedRuleCount = checkedRuleCount
        self.totalPlatformRules = totalPlatformRules
        self.skippedRuntimeRuleCount = skippedRuntimeRuleCount
    }
}

public struct UnifiedAuditSuppressionBudget: Codable, Equatable, Hashable, Sendable {
    public let inlineCount: Int
    public let allowlistCount: Int
    public let totalSuppressed: Int
    public let maxAllowed: Int?
    public let exceeded: Bool
    public let byRule: [String: Int]

    public init(
        inlineCount: Int,
        allowlistCount: Int,
        totalSuppressed: Int,
        maxAllowed: Int? = nil,
        exceeded: Bool = false,
        byRule: [String: Int] = [:]
    ) {
        self.inlineCount = inlineCount
        self.allowlistCount = allowlistCount
        self.totalSuppressed = totalSuppressed
        self.maxAllowed = maxAllowed
        self.exceeded = exceeded
        self.byRule = byRule
    }
}

public struct SurfaceCoverageSummary: Codable, Equatable, Hashable, Sendable {
    public let declaredSurfaces: Int
    public let coveredSurfaces: Int
    public let sheetCount: Int
    public let popoverCount: Int
    public let settingsCount: Int
    public let missingSurfaces: [String]
    public let missingEmptyStates: [String]
    public let status: String

    public init(
        declaredSurfaces: Int,
        coveredSurfaces: Int,
        sheetCount: Int,
        popoverCount: Int,
        settingsCount: Int,
        missingSurfaces: [String] = [],
        missingEmptyStates: [String] = [],
        status: String
    ) {
        self.declaredSurfaces = declaredSurfaces
        self.coveredSurfaces = coveredSurfaces
        self.sheetCount = sheetCount
        self.popoverCount = popoverCount
        self.settingsCount = settingsCount
        self.missingSurfaces = missingSurfaces
        self.missingEmptyStates = missingEmptyStates
        self.status = status
    }

    public var warningMessage: String? {
        var parts: [String] = []
        if !missingSurfaces.isEmpty {
            let interactive = sheetCount + popoverCount + settingsCount
            if interactive > 0 && coveredSurfaces == 0 {
                parts.append("\(interactive) declared sheet/popover/settings surface(s) with 0 covered in faber.yaml")
            } else {
                parts.append("uncovered surfaces: \(missingSurfaces.joined(separator: ", "))")
            }
        }
        if !missingEmptyStates.isEmpty {
            parts.append("missing empty-state fixtures for: \(missingEmptyStates.joined(separator: ", "))")
        }
        guard !parts.isEmpty else { return nil }
        return "WARNING: AUD-SURFACE-COVERAGE (\(status)) — \(parts.joined(separator: "; "))"
    }
}

public struct StaleEvidenceReceiptItem: Codable, Equatable, Hashable, Sendable {
    public let receipt: String
    public let visualEvidenceSha: String
    public let headSha: String
    public let changedUIFiles: [String]
}

public struct EvidenceFreshnessSummary: Codable, Equatable, Hashable, Sendable {
    public let status: String
    public let headSha: String?
    public let visualEvidenceSha: String?
    public let receiptsChecked: Int
    public let staleReceipts: [StaleEvidenceReceiptItem]
    public let reason: String?
    public let findings: [UnifiedAuditFinding]
}

public struct UnifiedAuditReceipt: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    public let verdict: AuditVerdict
    public let exitCode: Int
    public let platform: String
    public let strict: Bool
    public let modes: UnifiedAuditModes
    public let coverageStatus: String?
    public let unmeasuredTiers: [String]?
    public let coverage: UnifiedAuditCoverage?
    public let suppressionBudget: UnifiedAuditSuppressionBudget?
    public let summary: UnifiedAuditSummary
    public let contrast: GraderContrastReport?
    public let findings: [UnifiedAuditFinding]
    public let suppressed: [UnifiedAuditSuppressedItem]
    public let baseline: UnifiedAuditBaselineInfo?
    public let reason: String?
    public let rubric: JSONValue?
    public let surfaceCoverage: SurfaceCoverageSummary?
    public let evidenceFreshness: EvidenceFreshnessSummary?
    public let headSha: String?
    public let visualEvidenceSha: String?
    public let critique: JSONValue?
    public let targetId: String?
    public let desktop: LinuxDesktop?
    public let toolkit: String?
    public let sourceEvidence: [DesktopSourceEvidence]?
    public let visualVerified: Bool?

    public var passed: Bool {
        verdict == .pass
    }

    public init(
        schemaVersion: String = "1.0",
        verdict: AuditVerdict,
        exitCode: Int,
        platform: String,
        strict: Bool,
        modes: UnifiedAuditModes,
        coverageStatus: String? = nil,
        unmeasuredTiers: [String]? = nil,
        coverage: UnifiedAuditCoverage? = nil,
        suppressionBudget: UnifiedAuditSuppressionBudget? = nil,
        summary: UnifiedAuditSummary,
        contrast: GraderContrastReport? = nil,
        findings: [UnifiedAuditFinding] = [],
        suppressed: [UnifiedAuditSuppressedItem] = [],
        baseline: UnifiedAuditBaselineInfo? = nil,
        reason: String? = nil,
        rubric: JSONValue? = nil,
        surfaceCoverage: SurfaceCoverageSummary? = nil,
        evidenceFreshness: EvidenceFreshnessSummary? = nil,
        headSha: String? = nil,
        visualEvidenceSha: String? = nil,
        critique: JSONValue? = nil,
        targetId: String? = nil,
        desktop: LinuxDesktop? = nil,
        sourceEvidence: [DesktopSourceEvidence]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.verdict = verdict
        self.exitCode = exitCode
        self.platform = platform
        self.strict = strict
        self.modes = modes
        self.coverageStatus = coverageStatus
        self.unmeasuredTiers = unmeasuredTiers
        self.coverage = coverage
        self.suppressionBudget = suppressionBudget
        self.summary = summary
        self.contrast = contrast
        self.findings = findings
        self.suppressed = suppressed
        self.baseline = baseline
        self.reason = reason
        self.rubric = rubric
        self.surfaceCoverage = surfaceCoverage
        self.evidenceFreshness = evidenceFreshness
        self.headSha = headSha
        self.visualEvidenceSha = visualEvidenceSha
        self.critique = critique
        self.targetId = targetId
        self.desktop = desktop
        self.toolkit = desktop?.toolkit
        self.sourceEvidence = sourceEvidence
        self.visualVerified = sourceEvidence == nil ? nil : false
    }
}

/// Options passed to `conformance/audit.py`.
public struct UnifiedAuditOptions: Hashable, Sendable {
    public let targetPath: URL?
    public let sourcePaths: [URL]?
    public let skipSurfaceCoverage: Bool
    public let inspectJSONURL: URL?
    public let bundleDirectory: URL?
    public let imageURL: URL?
    public let platform: PlatformID
    public let staticAudit: Bool
    public let liveAudit: Bool
    public let rubricAudit: Bool
    public let strict: Bool
    public let includeInferred: Bool
    public let changedOnly: Bool
    public let gitRef: String
    public let baselineURL: URL?
    public let allowlistURL: URL?
    public let maxSuppressions: Int?
    public let requireFull: Bool
    public let evidenceReceiptURL: URL?
    public let critique: Bool
    public let requireCritique: Bool
    public let authorFamily: String?

    public init(
        targetPath: URL? = nil,
        sourcePaths: [URL]? = nil,
        skipSurfaceCoverage: Bool = false,
        inspectJSONURL: URL? = nil,
        bundleDirectory: URL? = nil,
        imageURL: URL? = nil,
        platform: PlatformID = .web,
        staticAudit: Bool? = nil,
        liveAudit: Bool = false,
        rubricAudit: Bool = false,
        strict: Bool = true,
        includeInferred: Bool = false,
        changedOnly: Bool = false,
        gitRef: String = "HEAD",
        baselineURL: URL? = nil,
        allowlistURL: URL? = nil,
        maxSuppressions: Int? = nil,
        requireFull: Bool = false,
        evidenceReceiptURL: URL? = nil,
        critique: Bool = false,
        requireCritique: Bool = false,
        authorFamily: String? = nil
    ) {
        self.targetPath = targetPath
        self.sourcePaths = sourcePaths
        self.skipSurfaceCoverage = skipSurfaceCoverage
        self.inspectJSONURL = inspectJSONURL
        self.bundleDirectory = bundleDirectory
        self.imageURL = imageURL
        self.platform = platform
        self.staticAudit = staticAudit ?? !rubricAudit
        self.liveAudit = liveAudit
        self.rubricAudit = rubricAudit
        self.strict = strict
        self.includeInferred = includeInferred
        self.changedOnly = changedOnly
        self.gitRef = gitRef
        self.baselineURL = baselineURL
        self.allowlistURL = allowlistURL
        self.maxSuppressions = maxSuppressions
        self.requireFull = requireFull
        self.evidenceReceiptURL = evidenceReceiptURL
        self.critique = critique
        self.requireCritique = requireCritique
        self.authorFamily = authorFamily
    }
}

/// Swift bridge wrapping `conformance/audit.py --json` with 1:1 schema parity.
public struct UnifiedAuditBridge: Sendable {
    private let runner: ConformanceProcessRunner
    private let objects: URL

    public init(
        conformanceDirectory: URL? = nil,
        pythonExecutable: String = "python3",
        objects: URL = FaberEnvironment.current.radarObjectsURL
    ) {
        self.objects = objects
        self.runner = ConformanceProcessRunner(
            conformanceDirectory: conformanceDirectory,
            pythonExecutable: pythonExecutable
        )
    }

    public func run(
        options: UnifiedAuditOptions,
        environmentOverrides: [String: String] = [:]
    ) throws -> UnifiedAuditReceipt {
        var args: [String] = [
            "--platform", options.platform.guidelinesKey,
            "--json",
        ]
        var policyURL: URL?
        defer { if let policyURL { try? FileManager.default.removeItem(at: policyURL) } }
        do {
            if let policy = try ProjectAuditPolicy.resolve(target: options.targetPath, platform: options.platform, objects: objects) {
                let url = FileManager.default.temporaryDirectory.appending(path: "faber-rules-\(UUID().uuidString).json")
                try JSONEncoder().encode(policy).write(to: url, options: .withoutOverwriting)
                policyURL = url
                args += ["--project-rules", url.path]
            }
        } catch {
            // Advisory-only review must not fall back to an unpinned checklist.
            let code = faber_missing_pack_exit_v1(options.rubricAudit, options.staticAudit, options.liveAudit)
            let advisoryOnly = code == 0
            return UnifiedAuditReceipt(
                verdict: advisoryOnly ? .skipped : .infraError, exitCode: Int(code),
                platform: options.platform.guidelinesKey, strict: options.strict,
                modes: .init(staticEnabled: options.staticAudit, liveEnabled: options.liveAudit, rubricEnabled: options.rubricAudit),
                summary: .init(totalFindings: 0, measuredCount: 0, inferredCount: 0, advisoryCount: 0,
                               suppressedCount: 0, filesScanned: 0, elementsInspected: 0),
                reason: error.localizedDescription,
                rubric: advisoryOnly ? .object([
                    "platform": .string(options.platform.guidelinesKey), "limit": .integer(12),
                    "screens": .array([]), "criteria": .array([]), "checklist": .array([]),
                    "truncated": .bool(false), "reason": .string("PROJECT_RULES_UNAVAILABLE")
                ]) : nil
            )
        }
        if options.staticAudit { args.append("--static") }
        if options.liveAudit { args.append("--live") }
        if options.rubricAudit { args.append("--rubric") }
        if options.strict { args.append("--strict") }
        if options.includeInferred { args.append("--include-inferred") }
        if let targetPath = options.targetPath {
            args.append(contentsOf: ["--target", targetPath.path])
        }
        if let sourcePaths = options.sourcePaths {
            for sp in sourcePaths {
                args.append(contentsOf: ["--source-paths", sp.path])
            }
        }
        if options.skipSurfaceCoverage {
            args.append("--skip-surface-coverage")
        }
        if let inspectJSONURL = options.inspectJSONURL {
            args.append(contentsOf: ["--geometry-json", inspectJSONURL.path])
        }
        if let bundleDirectory = options.bundleDirectory {
            args.append(contentsOf: ["--bundle", bundleDirectory.path])
        }
        if let imageURL = options.imageURL {
            args.append(contentsOf: ["--image", imageURL.path])
        }
        if options.changedOnly {
            args.append("--changed-only")
            if !options.gitRef.isEmpty {
                args.append(contentsOf: ["--git-ref", options.gitRef])
            }
        }
        if let baselineURL = options.baselineURL {
            args.append(contentsOf: ["--baseline", baselineURL.path])
        }
        if let allowlistURL = options.allowlistURL {
            args.append(contentsOf: ["--allowlist", allowlistURL.path])
        }
        if let maxSuppressions = options.maxSuppressions {
            args.append(contentsOf: ["--max-suppressions", String(maxSuppressions)])
        }
        if options.requireFull {
            args.append("--require-full")
        }
        if let evidenceReceiptURL = options.evidenceReceiptURL {
            args.append(contentsOf: ["--evidence-receipt", evidenceReceiptURL.path])
        }
        if options.critique {
            args.append("--critique")
        }
        if options.requireCritique {
            args.append("--require-critique")
        }
        if let authorFamily = options.authorFamily, !authorFamily.isEmpty {
            args.append(contentsOf: ["--author-family", authorFamily])
        }

        let output = try runner.run(
            scriptName: "audit.py",
            arguments: args,
            environmentOverrides: environmentOverrides
        )
        guard !output.stdout.isEmpty else {
            throw ConformanceBridgeError.executionFailed(
                script: "audit.py",
                exitCode: output.exitCode,
                stderr: output.stderrString,
                stdout: output.stdoutString
            )
        }

        do {
            return try JSONDecoder().decode(UnifiedAuditReceipt.self, from: output.stdout)
        } catch {
            throw ConformanceBridgeError.invalidJSONOutput(
                script: "audit.py",
                detail: error.localizedDescription,
                rawOutput: output.stdoutString
            )
        }
    }
}
