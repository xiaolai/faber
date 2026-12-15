import FaberConformance
import FaberSpecRegistry
import Foundation

// MARK: - Spec JSON Receipts

struct SpecPlatformSummary: Codable, Sendable {
    let platform: String
    let displayName: String
    let iconSpecID: String
    let iconSpecVersion: String
    let canvasSizePx: Int
    let safeZonePercentage: Double
    let primaryMaskID: String
    let maskCount: Int
    let uiSpecID: String
    let designSystemName: String
    let minOSVersion: String
    let tokenEcosystem: String
    let tokenFileName: String
    let supportedArchetypes: [String]
}

struct SpecListReceipt: Codable, Sendable {
    let registryVersion: String
    let platformCount: Int
    let platforms: [SpecPlatformSummary]
}

struct SpecInspectReceipt: Codable, Sendable {
    let registryVersion: String
    let platform: String
    let displayName: String
    let iconSpec: IconSpecRecord
    let uiSpec: UISpecRecord
    let masks: [MaskGeometrySpec]
}

// MARK: - Spec Command Sub-enum

enum SpecSubcommand: Equatable, Sendable {
    case list(json: Bool)
    case inspect(platform: PlatformID, json: Bool)
    case checkFreshness(minMacOSSDK: Double, json: Bool)
    case harvest(
        stacksDirectory: String?,
        lockfilePath: String?,
        outputReportPath: String?,
        json: Bool
    )
}

// MARK: - Spec Command Handlers

enum SpecCommands {
    static func run(_ subcommand: SpecSubcommand) throws -> CLIOutput {
        switch subcommand {
        case .list(let json):
            return try runList(json: json)
        case .inspect(let platform, let json):
            return try runInspect(platform: platform, json: json)
        case .checkFreshness(let minMacOSSDK, let json):
            return try runCheckFreshness(minMacOSSDK: minMacOSSDK, json: json)
        case .harvest(let stacksDir, let lockfilePath, let outputReportPath, let json):
            return try runHarvest(
                stacksDirectory: stacksDir,
                lockfilePath: lockfilePath,
                outputReportPath: outputReportPath,
                json: json
            )
        }
    }

    // MARK: - spec list

    private static func runList(json: Bool) throws -> CLIOutput {
        let registry = FaberSpecRegistry.shared
        let summaries: [SpecPlatformSummary] = registry.allPlatforms.map { platform in
            let icon = registry.iconSpec(for: platform)
            let ui = registry.uiSpec(for: platform)
            return SpecPlatformSummary(
                platform: platform.rawValue,
                displayName: platform.displayName,
                iconSpecID: icon.id,
                iconSpecVersion: icon.specVersion,
                canvasSizePx: icon.canvasSizePx,
                safeZonePercentage: icon.safeZonePercentage,
                primaryMaskID: icon.primaryMask.id,
                maskCount: icon.allMasks.count,
                uiSpecID: ui.id,
                designSystemName: ui.designSystemName,
                minOSVersion: ui.minOSVersion,
                tokenEcosystem: ui.tokenEcosystem.rawValue,
                tokenFileName: ui.tokenFileName,
                supportedArchetypes: ui.supportedArchetypes
            )
        }

        let receipt = SpecListReceipt(
            registryVersion: registry.registryVersion,
            platformCount: summaries.count,
            platforms: summaries
        )

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = [
            "Faber Living Spec Registry v\(registry.registryVersion) (\(summaries.count) platforms):",
        ]
        for item in summaries {
            lines.append(
                "  \(item.platform.padding(toLength: 10, withPad: " ", startingAt: 0))  "
                    + "\(item.designSystemName) | \(item.canvasSizePx)px | mask=\(item.primaryMaskID) | DS=\(item.tokenFileName)"
            )
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - spec inspect

    private static func runInspect(platform: PlatformID, json: Bool) throws -> CLIOutput {
        let registry = FaberSpecRegistry.shared
        let icon = registry.iconSpec(for: platform)
        let ui = registry.uiSpec(for: platform)
        let receipt = SpecInspectReceipt(
            registryVersion: registry.registryVersion,
            platform: platform.rawValue,
            displayName: platform.displayName,
            iconSpec: icon,
            uiSpec: ui,
            masks: icon.allMasks
        )

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        let lines: [String] = [
            "Platform: \(platform.displayName) (\(platform.rawValue)) — Registry v\(registry.registryVersion)",
            "  Icon Spec:     \(icon.id) — \(icon.specVersion)",
            "  Canvas:        \(icon.canvasSizePx)x\(icon.canvasSizePx) px (safe zone \(String(format: "%.1f", icon.safeZonePercentage))%)",
            "  Primary Mask:  \(icon.primaryMask.displayName) (\(icon.primaryMask.id), r=\(icon.primaryMask.cornerRadiusRatio))",
            "  Masks:         \(icon.allMasks.map(\.id).joined(separator: ", "))",
            "  UI Spec:       \(ui.id) — \(ui.designSystemName)",
            "  Min OS:        \(ui.minOSVersion)",
            "  Token Target:  \(ui.tokenEcosystem.rawValue) (\(ui.tokenFileName))",
            "  Archetypes:    \(ui.supportedArchetypes.joined(separator: ", "))",
            "  Keyline Notes: \(icon.opticalKeylineNotes)",
        ]
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - spec check-freshness

    private static func runCheckFreshness(minMacOSSDK: Double, json: Bool) throws -> CLIOutput {
        let auditor = SpecFreshnessAuditor()
        let report = auditor.audit(expectedMinMacOSSDK: minMacOSSDK)

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = [
            "Spec Freshness: \(report.status.rawValue.uppercased()) (audited \(report.auditedAt))",
            "  Xcode:     \(report.xcodeVersion ?? "unavailable")",
            "  macOS SDK: \(report.macosSDKVersion ?? "unavailable")",
            "  iOS SDK:   \(report.iosSDKVersion ?? "unavailable")",
        ]
        for probe in report.probes {
            let state = probe.available ? (probe.version ?? "available") : "missing"
            lines.append("  [\(probe.toolName)] \(state)")
        }
        for warning in report.warnings {
            lines.append("  warning: \(warning)")
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - spec harvest

    private static func runHarvest(
        stacksDirectory: String?,
        lockfilePath: String?,
        outputReportPath: String?,
        json: Bool
    ) throws -> CLIOutput {
        let options = HarvestOptions(
            stacksDirectory: stacksDirectory.map { URL(fileURLWithPath: $0).standardizedFileURL },
            lockfileURL: lockfilePath.map { URL(fileURLWithPath: $0).standardizedFileURL },
            outputReportURL: outputReportPath.map { URL(fileURLWithPath: $0).standardizedFileURL }
        )

        let bridge = SpecHarvesterBridge()
        let report = try bridge.run(options: options)

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = [
            "Spec Harvest (\(report.mode)) — \(report.generatedAt)",
            "  Stacks Dir:        \(report.stacksDir)",
            "  Mutated Lockfiles: \(report.mutatedLockfiles.count)",
            "  Pins Checked:      \(report.pinsChecked.count)",
            "  Proposals:         \(report.proposalCount)",
        ]
        for proposal in report.proposals {
            lines.append(
                "  [\(proposal.platform)] \(proposal.kind) \(proposal.field): "
                    + "\(proposal.current.displayString) -> \(proposal.proposed.displayString) (\(proposal.source))"
            )
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }
}
