import FaberConformance
import FaberCore
import FaberProtocol
import FaberRust
import Foundation

extension DaemonRouter {
    func analysis(_ method: String, value: JSONValue) throws -> JSONValue {
        do {
            switch method {
            case "diff.run", "baseline.op":
                return try visual(method, value.decode(VisualOptions.self))
            case "hig.query":
                return try guidelines(value.decode(GuidelineQuery.self))
            case "audit.run":
                return try audit(value.decode(AuditOptions.self))
            case "web.matrix.evaluate":
                return try webMatrixEvaluate(value)
            default:
                throw JSONRPCError(code: -32601, message: "Method not found")
            }
        } catch let error as VisualBaselineError {
            throw JSONRPCError.invalid(error.localizedDescription)
        } catch is GuidelinesRegistryError {
            throw JSONRPCError.offline("Could not load the Faber guidelines.")
        } catch is ConformanceBridgeError {
            // Avoid exposing subprocess output, which can include raw page data.
            throw JSONRPCError.offline("Could not run the Faber conformance audit.")
        }
    }

    private func file(_ path: String?) throws -> URL {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !path.utf8.contains(0) else { throw JSONRPCError.invalid("Expected a local file path.") }
        return URL(fileURLWithPath: path)
    }

    private struct VisualOptions: Decodable {
        let beforePath, afterPath, sheetOut, heatmapOut: String?
        let threshold, minSsim: Double?
        let ignoreRegions: [IgnoreRegion]?
        let allowSparseCoverage: Bool?
        let op, baselinesDir, imagePath, candidatePath: String?
        let name, platform, theme, posture, osVersion: String?
        let scale: Double?
    }

    private func visual(_ method: String, _ options: VisualOptions) throws -> JSONValue {
        let masks = options.ignoreRegions ?? []
        guard masks.allSatisfy({ faber_audit_region_v1(Int64($0.x), Int64($0.y), Int64($0.width), Int64($0.height)) }) else {
            throw JSONRPCError.invalid("Invalid ignore region.")
        }
        let threshold = options.threshold ?? VisualDiffEngine.defaultThreshold
        let sheet = try options.sheetOut.map(file)
        let heatmap = try options.heatmapOut.map(file)
        if method == "diff.run" {
            return try JSONValue(encoding: VisualDiffEngine.diffImages(
                beforeURL: file(options.beforePath), afterURL: file(options.afterPath),
                outputContactSheetURL: sheet, heatmapOutputURL: heatmap,
                threshold: threshold, ssimThreshold: options.minSsim, ignoreRegions: masks,
                allowSparseCoverage: options.allowSparseCoverage ?? false
            ))
        }

        let root = try options.baselinesDir.map(file) ?? paths.rootURL.appendingPathComponent("baselines")
        let store = VisualBaselineStore(rootURL: root)
        if options.op == "list" { return try JSONValue(encoding: store.list(platform: options.platform)) }
        guard let platform = options.platform, let name = options.name else {
            throw JSONRPCError.invalid("A baseline requires platform and name.")
        }
        let theme = options.theme ?? "light"
        let posture = options.posture ?? "default"
        switch options.op {
        case "save":
            let scale = options.scale ?? 1
            guard scale.isFinite, scale > 0 else { throw JSONRPCError.invalid("Invalid scale.") }
            return try JSONValue(encoding: store.save(
                imageURL: file(options.imagePath), platform: platform, name: name, theme: theme,
                posture: posture, scale: scale, osVersion: options.osVersion, ignoreRegions: masks
            ))
        case "check":
            return try JSONValue(encoding: store.check(
                imageURL: file(options.candidatePath ?? options.imagePath), platform: platform, name: name,
                theme: theme, posture: posture, threshold: threshold,
                minSSIM: options.minSsim ?? VisualDiffEngine.defaultSSIMThreshold,
                heatmapOutputURL: heatmap, contactSheetOutputURL: sheet, extraIgnoreRegions: masks
            ))
        default: throw JSONRPCError.invalid("Unknown baseline operation.")
        }
    }

    private struct GuidelineQuery: Decodable {
        let op: String
        let platform: FaberPlatform?
        let id, pattern, query: String?
        let limit, offset: Int?
        let compact: Bool?
    }

    private struct CompactGuidelineRule: Encodable {
        let id: String
        let platform: String
        let severity: String
        let title: String
    }

    private func guidelines(_ request: GuidelineQuery) throws -> JSONValue {
        let registry = GuidelinesRegistry()
        let platform = request.platform?.specPlatformID
        switch request.op {
        case "list":
            let all = try registry.loadRules(platform: platform)
            return try paginatedRules(all, request: request)
        case "search":
            guard let query = request.query else { throw JSONRPCError.invalid("Missing query.") }
            let all = try registry.searchRules(query: query, platform: platform)
            return try paginatedRules(all, request: request)
        case "rule":
            guard let id = request.id, let rule = try registry.rule(idOrAlias: id, platform: platform) else {
                throw JSONRPCError.invalid("Unknown guideline.")
            }
            return try JSONValue(encoding: rule)
        case "crosswalk":
            guard let id = request.pattern else {
                return .object(["patterns": try JSONValue(encoding: registry.loadCrosswalk())])
            }
            guard let row = try registry.crosswalk(patternID: id) else {
                throw JSONRPCError.invalid("Unknown crosswalk pattern.")
            }
            return try JSONValue(encoding: row)
        default: throw JSONRPCError.invalid("Unknown guidelines operation.")
        }
    }

    private func paginatedRules(_ all: [GuidelineRule], request: GuidelineQuery) throws -> JSONValue {
        let page = faber_portable_page_v1(true, faber_audit_limit_v1(Int64(request.limit ?? 50)),
                                          Int64(request.offset ?? 0), all.count)
        let offset = page.offset
        let limit = page.limit
        let compact = request.compact ?? true
        let sliced = Array(all[page.start..<page.end])
        let encodedRules: JSONValue = if compact {
            try JSONValue(encoding: sliced.map {
                CompactGuidelineRule(id: $0.id, platform: $0.platform, severity: $0.severity, title: $0.title)
            })
        } else {
            try JSONValue(encoding: sliced)
        }
        return .object([
            "ok": .bool(true),
            "mode": .string("daemon"),
            "total": .integer(Int64(all.count)),
            "count": .integer(Int64(sliced.count)),
            "offset": .integer(Int64(offset)),
            "limit": .integer(Int64(limit)),
            "truncated": .bool(page.end < all.count),
            "compact": .bool(compact),
            "rules": encodedRules,
        ])
    }

    private struct AuditOptions: Decodable {
        let targetPath, session, snapshot, baseline, evidenceReceipt, authorFamily: String?
        let platform: FaberPlatform?
        let `static`, live, rubric, strict, includeInferred, changedOnly, requireFull, critique, requireCritique: Bool?
        let maxSuppressions: Int?
    }

    private struct Evidence {
        let session: Session
        let observation: InspectObservation
        let treeURL, cleanURL: URL
        let projectRoot: URL?
    }

    /// Use the immutable image belonging to this tree. The driver's original
    /// capture path may already contain a later frame, or have been removed.
    private func evidence(_ request: AuditOptions) throws -> Evidence {
        guard let id = request.session else { throw JSONRPCError.invalid("Live audit requires a session.") }
        guard let session = try ledger.sessions().first(where: { $0.session == id }),
              let ref = try request.snapshot ?? ledger.latestSnapshot(session: id),
              let hashes = try ledger.snapshotHashes(session: id, snapshot: ref),
              let tree = hashes.tree, let clean = hashes.clean else {
            throw JSONRPCError.offline("No matching observation in the current session epoch.")
        }
        guard request.platform == nil || session.platform == request.platform else {
            throw JSONRPCError.invalid("Audit platform differs from the session.")
        }
        guard let bytes = try? artifacts.read(tree),
              let observed = try? JSONDecoder().decode(InspectObservation.self, from: bytes),
              let frame = try? artifacts.read(clean),
              let size = RasterImageCodec.rasterDimensions(from: frame),
              faber_capture_identity_v1(observed.session == id, observed.snapshot == ref, observed.epoch == session.epoch,
                  observed.platform == session.platform, [Int(size.width), Int(size.height)] == observed.frame.clean.px) else {
            throw JSONRPCError.offline("Missing, corrupt or mismatched observation artifacts.")
        }
        return try Evidence(session: session, observation: observed, treeURL: artifacts.url(for: tree), cleanURL: artifacts.url(for: clean),
                            projectRoot: session.manifestPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
    }

    private func audit(_ request: AuditOptions) throws -> JSONValue {
        let useRubric = request.rubric ?? false
        let useStatic = faber_audit_choice_v1(request.static != nil, request.static == true, useRubric, request.targetPath != nil)
        let useLive = faber_audit_choice_v1(request.live != nil, request.live == true, useRubric,
                                            request.session != nil || request.snapshot != nil)
        let plan = faber_audit_capture_v1(useStatic, useLive, useRubric, request.session != nil)
        guard plan != 0 else { throw JSONRPCError.invalid("Missing audit input.") }
        let capture = plan == 2 ? try evidence(request) : nil
        let platform = capture?.observation.platform ?? request.platform ?? .web
        if useLive, let capture { try requireCapability(.audit, for: capture.session) }
        if useLive, let capture, !capture.observation.isGradable {
            return try JSONValue(encoding: FaberProtocol.AuditReceipt(
                platform: platform, findings: [], skipReason: "UNSETTLED_FRAME"
            ))
        }
        if let maxSuppressions = request.maxSuppressions, maxSuppressions < 0 {
            throw JSONRPCError.invalid("maxSuppressions must be a non-negative integer.")
        }
        let options = try UnifiedAuditOptions(
            targetPath: useStatic ? file(request.targetPath) : request.targetPath.map(file) ?? capture?.projectRoot,
            inspectJSONURL: capture?.treeURL, imageURL: capture?.cleanURL, platform: platform.specPlatformID,
            staticAudit: useStatic, liveAudit: useLive, rubricAudit: useRubric,
            strict: request.strict ?? false, includeInferred: request.includeInferred ?? false,
            changedOnly: request.changedOnly ?? false, baselineURL: request.baseline.map(file),
            maxSuppressions: request.maxSuppressions, requireFull: request.requireFull ?? false,
            evidenceReceiptURL: request.evidenceReceipt.map { URL(fileURLWithPath: $0) },
            critique: request.critique ?? false,
            requireCritique: request.requireCritique ?? false,
            authorFamily: request.authorFamily
        )
        let report = try UnifiedAuditBridge().run(options: options)
        // Only attach references that the matching observation actually owns.
        var bounds = [String: AgentRect]()
        for node in capture?.observation.nodes ?? [] {
            if let ref = node.ref { bounds[ref] = node.bounds }
        }
        var findings = try report.findings.map { item in
            guard let tier = AuditFinding.Tier(rawValue: item.tier),
                  let confidence = AuditFinding.Confidence(rawValue: item.confidence),
                  let severity = AuditFinding.Severity(rawValue: item.severity) else {
                throw JSONRPCError.offline("Invalid finding in conformance response.")
            }
            let rect = bounds[item.elementId]
            return try AuditFinding(
                ruleId: item.ruleId, tier: tier,
                severity: report.strict && confidence == .measured && severity == .warning ? .error : severity,
                confidence: confidence, message: item.message,
                path: item.path.isEmpty ? nil : item.path,
                line: item.line > 0 ? item.line : nil,
                snippet: item.snippet.isEmpty ? nil : item.snippet,
                legacyAlias: item.legacyAlias,
                ref: rect == nil ? nil : item.elementId,
                bounds: rect, officialCitation: item.officialCitation, nativeFix: item.nativeFix
            )
        }
        for muted in report.suppressed {
            findings.append(try AuditFinding(
                ruleId: muted.ruleId, tier: muted.source == "live" ? .runtime : .static,
                severity: .info, confidence: .advisory, message: muted.reason,
                path: muted.path.isEmpty ? nil : muted.path,
                line: muted.line > 0 ? muted.line : nil,
                mutedReason: muted.reason
            ))
        }
        let receipt = try FaberProtocol.AuditReceipt(
            platform: platform, findings: findings,
            skipReason: report.exitCode == 3 ? (report.reason ?? "INFRA_ERROR") : nil,
            rubric: report.rubric,
            coverageStatus: report.coverageStatus,
            unmeasuredTiers: report.unmeasuredTiers,
            suppressionBudget: report.suppressionBudget.map {
                .init(
                    inlineCount: $0.inlineCount,
                    allowlistCount: $0.allowlistCount,
                    totalSuppressed: $0.totalSuppressed,
                    maxAllowed: $0.maxAllowed,
                    exceeded: $0.exceeded,
                    byRule: $0.byRule
                )
            },
            summary: .init(
                totalFindings: report.summary.totalFindings,
                measuredCount: report.summary.measuredCount,
                inferredCount: report.summary.inferredCount,
                advisoryCount: report.summary.advisoryCount,
                suppressedCount: report.summary.suppressedCount,
                filesScanned: report.summary.filesScanned,
                elementsInspected: report.summary.elementsInspected
            ),
            suppressed: report.suppressed.map {
                .init(ruleId: $0.ruleId, reason: $0.reason, source: $0.source, path: $0.path, line: $0.line)
            },
            surfaceCoverage: try report.surfaceCoverage.map { try JSONValue(encoding: $0) },
            evidenceFreshness: try report.evidenceFreshness.map { try JSONValue(encoding: $0) },
            headSha: report.headSha,
            visualEvidenceSha: report.visualEvidenceSha,
            critique: report.critique
        )
        guard receipt.exitCode == report.exitCode else {
            throw JSONRPCError.offline("Inconsistent audit verdict.")
        }
        return try JSONValue(encoding: receipt)
    }
}
