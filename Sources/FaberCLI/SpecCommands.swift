import FaberConformance
import FaberProtocol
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
    case harvest(options: HarvestOptions, json: Bool)
    case status(project: String?, json: Bool)
    case lock(project: String, json: Bool)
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
        case .harvest(let options, let json):
            return try runHarvest(options: options, json: json)
        case .status(let project, let json):
            return try EraCommands.status(project: project, json: json)
        case .lock(let project, let json):
            return try EraCommands.lock(project: project, json: json)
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
        let auditor = SpecFreshnessAuditor(runner: SafeSubprocessToolchainRunner())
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

    private static func runHarvest(options: HarvestOptions, json: Bool) throws -> CLIOutput {
        let bridge = SpecHarvesterBridge()
        let report = try bridge.run(options: options)

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: report.exitCode)
        }

        var lines: [String] = [
            "Spec Harvest [\(report.status.rawValue)] (\(report.mode)) — \(report.generatedAt)",
            "  Stacks Dir:        \(report.stacksDir)",
            "  Mutated Lockfiles: \(report.mutatedLockfiles.count)",
            "  Pins Checked:      \(report.pinsChecked.count)",
            "  Proposals:         \(report.proposalCount)",
        ]
        lines.append("  Coverage:          " + report.coverage.joined(separator: ", "))
        for finding in report.findings {
            lines.append("  " + finding)
        }
        if !report.remediation.isEmpty {
            lines.append("  " + report.remediation)
        }
        for proposal in report.proposals {
            lines.append(
                "  [\(proposal.platform)] \(proposal.kind) \(proposal.field): "
                    + "\(proposal.current.displayString) -> \(proposal.proposed.displayString) (\(proposal.source))"
            )
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: report.exitCode)
    }
}

// MARK: - Spec CLI Parsing

extension CLIParser {
    static func parseSpec(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "spec")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "spec")
        case "list":
            var json = false
            for arg in rest {
                switch arg {
                case "-h", "--help": return .help(subcommand: "spec")
                case "--json": json = true
                default: throw CLIError.usage("Unexpected argument '\(arg)' for 'spec list'.")
                }
            }
            return .spec(.list(json: json))
        case "inspect":
            var platformRaw: String?
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "spec")
                } else if arg == "--json" {
                    json = true
                } else if arg.hasPrefix("-") {
                    throw CLIError.usage("Unknown option '\(arg)' for 'spec inspect'.")
                } else if platformRaw == nil {
                    platformRaw = arg
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'spec inspect'.")
                }
            }
            guard let raw = platformRaw, !raw.isEmpty else {
                throw CLIError.usage("Missing required <platform> argument for 'spec inspect'.")
            }
            let platform = try parsePlatformID(raw)
            return .spec(.inspect(platform: platform, json: json))
        case "check-freshness":
            var minMacOSSDK = 26.0
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "spec")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--min-macos-sdk":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite, val > 0 else {
                            throw CLIError.usage("Invalid --min-macos-sdk value '\(raw)': expected a positive number.")
                        }
                        minMacOSSDK = val
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'spec check-freshness'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'spec check-freshness'.")
                }
            }
            return .spec(.checkFreshness(minMacOSSDK: minMacOSSDK, json: json))
        case "status", "lock":
            var project: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" { return .help(subcommand: "spec") }
                if arg == "--json" { json = true; i += 1; continue }
                guard let (flag, inline) = splitFlag(arg), flag == "--project", project == nil else {
                    throw CLIError.usage("Unexpected option '\(arg)' for 'spec \(sub)'.")
                }
                project = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
            }
            return .spec(sub == "lock" ? .lock(project: project ?? ".", json: json) : .status(project: project, json: json))
        case "harvest":
            return try parseSpecHarvest(rest)
        default:
            throw CLIError.usage("Unknown 'spec' subcommand '\(sub)'. Valid subcommands: list, inspect, status, lock, check-freshness, harvest, refresh.")
        }
    }

    static func parseSpecHarvest(_ args: [String]) throws -> CLICommand {
        var inputs: [String: [URL]] = [:]
        var platform: String?
        var source = "local"
        var json = false, check = false, i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" { return .help(subcommand: "spec") }
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--check" { check = true; i += 1; continue }
            guard let (flag, inline) = splitFlag(arg) else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'spec harvest'.")
            }
            let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            switch flag {
            case "--source":
                guard ["local", "upstream", "both"].contains(raw) else { throw CLIError.usage("Invalid harvest source.") }
                source = raw
            case "--platform":
                guard raw == "all" || FaberPlatform(rawValue: raw) != nil || raw == "harmonyos" else {
                    throw CLIError.usage("Unknown harvest platform.")
                }
                platform = raw == "harmonyos" ? "harmony" : raw
            case "--stacks-dir", "--lockfile", "--out", "-o", "--swiftinterface", "--gir", "--maven", "--mdn-bcd", "--winmd", "--harmony-sdk":
                inputs[flag == "-o" ? "--out" : flag, default: []].append(URL(fileURLWithPath: raw).standardizedFileURL)
            default: throw CLIError.usage("Unknown option '\(flag)' for 'spec harvest'.")
            }
        }
        return .spec(.harvest(options: HarvestOptions(
            stacksDirectory: inputs["--stacks-dir"]?.last, lockfileURL: inputs["--lockfile"]?.last,
            swiftinterfaceURLs: inputs["--swiftinterface"] ?? [], girURLs: inputs["--gir"] ?? [],
            mavenURLs: inputs["--maven"] ?? [], mdnBCDURLs: inputs["--mdn-bcd"] ?? [],
            winmdURLs: inputs["--winmd"] ?? [], harmonySDKURLs: inputs["--harmony-sdk"] ?? [],
            outputReportURL: inputs["--out"]?.last, check: check, platform: platform, source: source
        ), json: json))
    }

}
