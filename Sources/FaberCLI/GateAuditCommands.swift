import FaberConformance
import FaberCore
import FaberSpecRegistry
import Foundation

// MARK: - Audit Aggregate JSON Receipt

struct AuditCommandReceipt: Codable, Sendable {
    let spikeDir: String
    let outputDirectory: String
    let remoteHost: String?
    let overallVerdict: AuditVerdict
    let results: [AuditReceipt]
}

// MARK: - Gate & Audit Command Handlers

enum GateAuditCommands {
    // MARK: - gate

    private static func normalizedGatePlatform(_ platform: PlatformID?) -> String? {
        guard let platform else { return nil }
        return platform == .harmonyos ? "harmony" : platform.rawValue
    }

    static func runGate(
        targetPath: String,
        strict: Bool,
        requireTier2: Bool,
        allowlistPath: String?,
        changedOnly: Bool = false,
        gitRef: String = "HEAD",
        baselinePath: String? = nil,
        platform: PlatformID? = nil,
        json: Bool
    ) throws -> CLIOutput {
        let targetURL = URL(fileURLWithPath: targetPath).standardizedFileURL
        let allowlistURL = allowlistPath.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let baselineURL = baselinePath.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let options = GateOptions(
            strict: strict,
            requireTier2: requireTier2,
            allowlistURL: allowlistURL,
            changedOnly: changedOnly,
            gitRef: gitRef,
            baselineURL: baselineURL,
            platform: normalizedGatePlatform(platform)
        )
        let bridge = GateBridge()

        let receipt: GateReceipt
        if let childPlatformDirs = detectMultiPlatformSpikeDirectories(at: targetURL) {
            let filteredDirs = platform.map { target in childPlatformDirs.filter { $0.0 == target } } ?? childPlatformDirs
            if !filteredDirs.isEmpty {
                receipt = try runAggregatedGate(
                    rootURL: targetURL,
                    childPlatformDirs: filteredDirs,
                    options: options,
                    bridge: bridge
                )
            } else if let platform {
                let candidateDir = targetURL.appendingPathComponent(platform.rawValue, isDirectory: true)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidateDir.path, isDirectory: &isDir), isDir.boolValue {
                    receipt = try runAggregatedGate(
                        rootURL: targetURL,
                        childPlatformDirs: [(platform, candidateDir)],
                        options: options,
                        bridge: bridge
                    )
                } else {
                    receipt = try bridge.run(targetURL: targetURL, options: options)
                }
            } else {
                receipt = try bridge.run(targetURL: targetURL, options: options)
            }
        } else if let platform {
            let rootLock = targetURL.appendingPathComponent("faber.lock.json")
            let rootGenerated = targetURL.appendingPathComponent("Generated", isDirectory: true)
            let candidateDir = targetURL.appendingPathComponent(platform.rawValue, isDirectory: true)
            let candidateGenerated = candidateDir.appendingPathComponent("Generated", isDirectory: true)
            var isGenDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: rootLock.path),
               !FileManager.default.fileExists(atPath: rootGenerated.path),
               FileManager.default.fileExists(atPath: candidateGenerated.path, isDirectory: &isGenDir),
               isGenDir.boolValue {
                receipt = try runAggregatedGate(
                    rootURL: targetURL,
                    childPlatformDirs: [(platform, candidateDir)],
                    options: options,
                    bridge: bridge
                )
            } else {
                receipt = try bridge.run(targetURL: targetURL, options: options)
            }
        } else {
            receipt = try bridge.run(targetURL: targetURL, options: options)
        }

        let exitCode: Int32 = receipt.verdict == .skipped ? 3 : (receipt.passed ? 0 : 1)

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
        }

        var lines: [String] = [
            "GATE \(receipt.verdict.rawValue): \(receipt.target) (strict=\(receipt.strict), files=\(receipt.filesScanned), findings=\(receipt.findings.count))",
        ]
        for tierKey in receipt.tiers.keys.sorted() {
            lines.append("  \(tierKey): \(receipt.tiers[tierKey] ?? "")")
        }
        for finding in receipt.findings {
            let loc = finding.line > 0 ? "\(finding.path):\(finding.line)" : finding.path
            lines.append("  - [\(finding.ruleID)] (\(finding.severity)) \(loc): \(finding.message)")
        }
        if receipt.passed {
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
        }
        return CLIOutput(stdout: "", stderr: lines.joined(separator: "\n") + "\n", exitCode: exitCode)
    }

    /// Detects a multi-platform spike workspace root (`<root>/<platform>/faber.lock.json`)
    /// when `<root>/faber.lock.json` is not present directly at the root.
    private static func detectMultiPlatformSpikeDirectories(at rootURL: URL) -> [(PlatformID, URL)]? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let rootLock = rootURL.appendingPathComponent("faber.lock.json")
        if fm.fileExists(atPath: rootLock.path) {
            return nil
        }

        var children: [(PlatformID, URL)] = []
        for platform in PlatformID.allCases.sorted(by: { $0.rawValue < $1.rawValue }) {
            let childDir = rootURL.appendingPathComponent(platform.rawValue, isDirectory: true)
            let childLock = childDir.appendingPathComponent("faber.lock.json", isDirectory: false)
            if fm.fileExists(atPath: childLock.path) {
                children.append((platform, childDir))
            }
        }
        return children.isEmpty ? nil : children
    }

    private static func prefixAggregatedPath(_ rawPath: String, platform: PlatformID) -> String {
        guard !rawPath.isEmpty, !rawPath.hasPrefix("/") else { return rawPath }
        return "\(platform.rawValue)/\(rawPath)"
    }

    private struct AggregatedBaselineEntry {
        let path: String
        let ruleID: String
        let snippet: String
        let message: String
        let explicitTier: String
    }

    private static func loadAggregatedBaselineEntries(
        from baselineURL: URL,
        rootURL: URL,
        expectedPlatform: String? = nil
    ) throws -> [AggregatedBaselineEntry] {
        let data = try Data(contentsOf: baselineURL)
        let rawObj = try JSONSerialization.jsonObject(with: data)
        let rawEntries: [[String: Any]]
        if let dict = rawObj as? [String: Any] {
            if let expectedPlatform, !expectedPlatform.isEmpty,
               let rawBP = (dict["platform"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawBP.isEmpty {
                let normBP = rawBP.lowercased() == "harmonyos" ? "harmony" : rawBP.lowercased()
                if normBP != expectedPlatform {
                    throw CLIError.runtime("Baseline platform '\(rawBP)' does not match requested --platform '\(expectedPlatform)'.")
                }
            }
            if let f = dict["findings"] as? [[String: Any]] {
                rawEntries = f
            } else if let e = dict["entries"] as? [[String: Any]] {
                rawEntries = e
            } else {
                rawEntries = []
            }
        } else if let arr = rawObj as? [[String: Any]] {
            rawEntries = arr
        } else {
            throw CLIError.runtime("Invalid baseline JSON structure in '\(baselineURL.path)'.")
        }

        let rootPrefix = rootURL.standardizedFileURL.path.hasSuffix("/")
            ? rootURL.standardizedFileURL.path
            : rootURL.standardizedFileURL.path + "/"
        var entries: [AggregatedBaselineEntry] = []
        for item in rawEntries {
            let ruleID = ((item["rule_id"] as? String) ?? (item["ruleId"] as? String) ?? (item["rule"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ruleID.isEmpty else { continue }
            var pathStr = (item["path"] as? String) ?? ""
            if pathStr.hasPrefix(rootPrefix) {
                pathStr = String(pathStr.dropFirst(rootPrefix.count))
            } else if pathStr.hasPrefix("./") {
                pathStr = String(pathStr.dropFirst(2))
            }
            let snippet = ((item["snippet"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let message = ((item["message"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let explicitTier = ((item["tier"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            entries.append(
                AggregatedBaselineEntry(
                    path: pathStr,
                    ruleID: ruleID,
                    snippet: snippet,
                    message: message,
                    explicitTier: explicitTier
                )
            )
        }
        return entries
    }

    private static func runAggregatedGate(
        rootURL: URL,
        childPlatformDirs: [(PlatformID, URL)],
        options: GateOptions,
        bridge: GateBridge
    ) throws -> GateReceipt {
        var totalFiles = 0
        var rawFindings: [GateFinding] = []
        var verifiedFiles: [String: VerifiedFileRecord] = [:]
        var anySkipped = false
        var anyTier2Evaluated = false
        var anyTier2NonSuppressibleFail = false
        var rulesTotal = 21
        var allLockfilesFound = true
        var allUIIRFound = true

        let childOptions = GateOptions(
            strict: options.strict,
            requireTier2: options.requireTier2,
            allowlistURL: options.allowlistURL,
            changedOnly: options.changedOnly,
            gitRef: options.gitRef,
            baselineURL: nil,
            platform: nil
        )

        for (platform, dir) in childPlatformDirs {
            let perPlatformOptions = GateOptions(
                strict: childOptions.strict,
                requireTier2: childOptions.requireTier2,
                allowlistURL: childOptions.allowlistURL,
                changedOnly: childOptions.changedOnly,
                gitRef: childOptions.gitRef,
                baselineURL: nil,
                platform: normalizedGatePlatform(platform)
            )
            let sub = try bridge.run(targetURL: dir, options: perPlatformOptions)
            totalFiles += sub.filesScanned
            rulesTotal = max(rulesTotal, sub.rulesTotal)
            for f in sub.findings {
                rawFindings.append(
                    GateFinding(
                        ruleID: f.ruleID,
                        tier: f.tier,
                        severity: f.severity,
                        message: f.message,
                        path: prefixAggregatedPath(f.path, platform: platform),
                        line: f.line,
                        snippet: f.snippet
                    )
                )
            }
            if sub.verdict == .skipped { anySkipped = true }
            if !sub.provenance.lockfileFound { allLockfilesFound = false }
            if !sub.provenance.uiIRFound { allUIIRFound = false }
            for (relPath, rec) in sub.provenance.verifiedFiles {
                verifiedFiles["\(platform.rawValue)/\(relPath)"] = rec
            }
            if sub.tiers["tier2"] == "PASS" || sub.tiers["tier2"] == "FAIL" { anyTier2Evaluated = true }
            if sub.tiers["tier2"] == "FAIL" && !sub.findings.contains(where: { $0.tier == "tier2" }) {
                anyTier2NonSuppressibleFail = true
            }
        }

        var allFindings = rawFindings
        var aggregatedBaseline: GateBaselineInfo? = nil
        if let baselineURL = options.baselineURL {
            let scannedPrefixes = Set(childPlatformDirs.map { "\($0.0.rawValue)/" })
            let loadedEntries: [AggregatedBaselineEntry]
            do {
                loadedEntries = try loadAggregatedBaselineEntries(
                    from: baselineURL,
                    rootURL: rootURL,
                    expectedPlatform: options.platform
                )
            } catch {
                let errFinding = GateFinding(
                    ruleID: "PROV-002",
                    tier: "tier0",
                    severity: "error",
                    message: "Failed to load baseline '\(baselineURL.path)': \(error.localizedDescription)",
                    path: baselineURL.path
                )
                return GateReceipt(
                    verdict: .fail,
                    strict: options.strict,
                    target: rootURL.path,
                    filesScanned: 0,
                    tiers: ["tier0": "FAIL", "tier1": "SKIPPED", "tier2": "SKIPPED"],
                    provenance: GateProvenanceInfo(),
                    rulesTotal: rulesTotal,
                    findings: [errFinding],
                    changedOnly: options.changedOnly ? true : nil,
                    gitRef: options.changedOnly ? options.gitRef : nil,
                    baseline: nil,
                    platform: options.platform
                )
            }
            var remainingEntries = loadedEntries.filter { entry in
                options.platform == nil || scannedPrefixes.contains { entry.path.hasPrefix($0) }
            }
            var filtered: [GateFinding] = []
            var suppressedCount = 0
            for f in rawFindings {
                if f.tier != "tier0" {
                    let fRule = f.ruleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fSnippet = f.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fMsg = f.message.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let matchIdx = remainingEntries.firstIndex(where: { entry in
                        guard entry.path == f.path, entry.ruleID == fRule, entry.snippet == fSnippet else {
                            return false
                        }
                        if !entry.explicitTier.isEmpty && entry.explicitTier != f.tier {
                            return false
                        }
                        if f.tier == "tier2" {
                            return entry.message == fMsg
                        }
                        return true
                    }) {
                        remainingEntries.remove(at: matchIdx)
                        suppressedCount += 1
                        continue
                    }
                }
                filtered.append(f)
            }
            let resolvedCount = remainingEntries.count
            allFindings = filtered
            aggregatedBaseline = GateBaselineInfo(
                path: baselineURL.path,
                suppressedCount: suppressedCount,
                newFindingsCount: filtered.count,
                resolvedCount: resolvedCount
            )
        }

        let anyTier0Fail = allFindings.contains { $0.tier == "tier0" }
        let anyTier1Fail = allFindings.contains { $0.tier == "tier1" }
        let anyTier2Fail = anyTier2NonSuppressibleFail || allFindings.contains { $0.tier == "tier2" }
        let allPassed = !allFindings.contains { f in
            f.severity == "error" || (options.strict && f.severity == "warning")
        }

        let tiers: [String: String] = [
            "tier0": anyTier0Fail ? "FAIL" : "PASS",
            "tier1": anyTier1Fail ? "FAIL" : "PASS",
            "tier2": anyTier2Fail ? "FAIL" : (anyTier2Evaluated ? "PASS" : "SKIPPED"),
        ]

        return GateReceipt(
            verdict: anySkipped ? .skipped : (allPassed ? .pass : .fail),
            strict: options.strict,
            target: rootURL.path,
            filesScanned: totalFiles,
            tiers: tiers,
            provenance: GateProvenanceInfo(
                lockfileFound: allLockfilesFound,
                uiIRFound: allUIIRFound,
                verifiedFiles: verifiedFiles
            ),
            rulesTotal: rulesTotal,
            findings: allFindings,
            changedOnly: options.changedOnly ? true : nil,
            gitRef: options.changedOnly ? options.gitRef : nil,
            baseline: aggregatedBaseline,
            platform: options.platform
        )
    }

    // MARK: - audit

    static func runAudit(
        spikeDirPath: String,
        targets: [PlatformID],
        remoteHost: String?,
        outputDirectory: String?,
        baselineDirectory: String?,
        browser: String,
        allowLocalHeadless: Bool = false,
        cells: [String] = [],
        limaInstance: String? = nil,
        appCmd: String? = nil,
        serial: String? = nil,
        udid: String? = nil,
        bundleId: String? = nil,
        url: String? = nil,
        windowsTransport: String? = nil,
        json: Bool
    ) throws -> CLIOutput {
        let fm = FileManager.default
        let spikeRoot = URL(fileURLWithPath: spikeDirPath).standardizedFileURL
        guard fm.fileExists(atPath: spikeRoot.path) else {
            throw CLIError.runtime("Spike directory not found at '\(spikeRoot.path)'.")
        }

        let outRoot: URL
        if let outputDirectory {
            outRoot = URL(fileURLWithPath: outputDirectory).standardizedFileURL
        } else {
            outRoot = spikeRoot.appendingPathComponent(".faber-audit", isDirectory: true)
        }
        try fm.createDirectory(at: outRoot, withIntermediateDirectories: true)

        let baselineURL = baselineDirectory.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let bridge = AuditRunnerBridge()
        let orderedTargets = targets.sorted { $0.rawValue < $1.rawValue }

        var results: [AuditReceipt] = []
        for target in orderedTargets {
            let platformSubdir = spikeRoot.appendingPathComponent(target.rawValue, isDirectory: true)
            var isDir: ObjCBool = false
            let targetSpikeDir = (fm.fileExists(atPath: platformSubdir.path, isDirectory: &isDir) && isDir.boolValue)
                ? platformSubdir
                : spikeRoot

            let targetOutDir = orderedTargets.count == 1
                ? outRoot
                : outRoot.appendingPathComponent(target.rawValue, isDirectory: true)
            try fm.createDirectory(at: targetOutDir, withIntermediateDirectories: true)

            let receipt = try bridge.run(
                spikeDirectory: targetSpikeDir,
                options: AuditOptions(
                    target: target,
                    outputDirectory: targetOutDir,
                    remoteHost: remoteHost,
                    baselineDirectory: baselineURL,
                    browser: browser,
                    allowLocalHeadless: allowLocalHeadless,
                    cells: cells,
                    limaInstance: limaInstance,
                    appCmd: appCmd,
                    serial: serial,
                    udid: udid,
                    bundleId: bundleId,
                    url: url,
                    windowsTransport: windowsTransport
                )
            )
            results.append(receipt)
        }

        let overallVerdict = aggregateAuditVerdict(results.map(\.verdict))
        let aggregate = AuditCommandReceipt(
            spikeDir: spikeRoot.path,
            outputDirectory: outRoot.path,
            remoteHost: remoteHost,
            overallVerdict: overallVerdict,
            results: results
        )

        let exitCode: Int32 = (overallVerdict == .fail || overallVerdict == .infraError) ? 1 : 0

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(aggregate) + "\n", stderr: "", exitCode: exitCode)
        }

        var lines: [String] = [
            "AUDIT \(overallVerdict.rawValue): \(spikeRoot.path) -> \(outRoot.path)",
        ]
        for res in results {
            let reasonSuffix = res.reason.map { " (\($0))" } ?? ""
            lines.append("  [\(res.target)] \(res.verdict.rawValue)\(reasonSuffix) -> \(res.bundleDir)")
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: exitCode)
    }

    private static func aggregateAuditVerdict(_ verdicts: [AuditVerdict]) -> AuditVerdict {
        if verdicts.contains(.fail) { return .fail }
        if verdicts.contains(.infraError) { return .infraError }
        if verdicts.contains(.reviewRequired) { return .reviewRequired }
        if verdicts.contains(.pass) { return .pass }
        return .skipped
    }

    // MARK: - audit diff

    static func runAuditDiff(
        runAPath: String,
        runBPath: String,
        outputPath: String?,
        threshold: Double,
        json: Bool
    ) throws -> CLIOutput {
        let runAURL = URL(fileURLWithPath: runAPath).standardizedFileURL
        let runBURL = URL(fileURLWithPath: runBPath).standardizedFileURL
        let outURL = outputPath.map { URL(fileURLWithPath: $0).standardizedFileURL }

        let receipt = try VisualDiffEngine.diffAuditRuns(
            runAURL: runAURL,
            runBURL: runBURL,
            outputPathURL: outURL,
            threshold: threshold
        )
        let exitCode: Int32 = receipt.passed ? 0 : 1

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
        }

        var lines: [String] = [
            "AUDIT DIFF \(receipt.passed ? "PASS" : "FAIL"): meanPixelDiff=\(String(format: "%.2f%%", receipt.pixelDiffRatio * 100.0)), maxPixelDiff=\(String(format: "%.2f%%", receipt.maxPixelDiffRatio * 100.0)), maxDHash=\(receipt.dhashDistance)/64",
            "  runA: \(receipt.before)\(receipt.verdictA.map { " (\($0))" } ?? "")",
            "  runB: \(receipt.after)\(receipt.verdictB.map { " (\($0))" } ?? "")",
        ]
        if let sheet = receipt.contactSheetPath {
            lines.append("  sheet: \(sheet)")
        }
        for item in receipt.items {
            if let diff = item.diff {
                lines.append("  - [\(item.status)] \(item.name): \(diff.passed ? "PASS" : "FAIL") pixelDiff=\(String(format: "%.2f%%", diff.pixelDiffPercent)) dHash=\(diff.dhashDistance)")
            } else {
                lines.append("  - [\(item.status)] \(item.name)")
            }
        }
        return CLIOutput(
            stdout: receipt.passed ? lines.joined(separator: "\n") + "\n" : "",
            stderr: receipt.passed ? "" : lines.joined(separator: "\n") + "\n",
            exitCode: exitCode
        )
    }
}
