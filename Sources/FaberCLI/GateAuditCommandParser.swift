import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

extension CLIParser {
    static func parseGate(_ args: [String]) throws -> CLICommand {
        var targetPath: String?
        var strict = false
        var requireTier2 = false
        var allowlistPath: String?
        var changedOnly = false
        var gitRef = "HEAD"
        var baselinePath: String?
        var platform: PlatformID?
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "gate")
            } else if arg == "--strict" {
                strict = true
                i += 1
            } else if arg == "--require-tier2" {
                requireTier2 = true
                i += 1
            } else if arg == "--changed-only" {
                changedOnly = true
                i += 1
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--allowlist":
                    allowlistPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--git-ref":
                    gitRef = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--baseline":
                    baselinePath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--platform", "-p":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    platform = try parsePlatformID(raw)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'gate'.")
                }
            } else if targetPath == nil {
                targetPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'gate'.")
            }
        }
        guard let path = targetPath, !path.isEmpty else {
            throw CLIError.usage("Missing required <spike-dir> argument for 'gate'.")
        }
        return .gate(
            targetPath: path,
            strict: strict,
            requireTier2: requireTier2,
            allowlistPath: allowlistPath,
            changedOnly: changedOnly,
            gitRef: gitRef,
            baselinePath: baselinePath,
            platform: platform,
            json: json
        )
    }

    static func parseAudit(_ args: [String]) throws -> CLICommand {
        if args.first == "diff" {
            return try parseAuditDiff(Array(args.dropFirst()))
        }
        if isOrthogonalAudit(args) {
            return try parseHIGAudit(args)
        }

        var spikeDirPath: String?
        var targets: [PlatformID]?
        var remoteHost: String?
        var outDir: String?
        var baselineDir: String?
        var browser = "chromium"
        var allowLocalHeadless = false
        var cells: [String] = []
        var limaInstance: String?
        var appCmd: String?
        var serial: String?
        var udid: String?
        var bundleId: String?
        var url: String?
        var windowsTransport: String?
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "audit")
            } else if arg == "--allow-local-headless" {
                allowLocalHeadless = true
                i += 1
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--targets", "-t":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    targets = try parsePlatformIDList(raw)
                case "--remote":
                    remoteHost = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--out", "-o":
                    outDir = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--baseline":
                    baselineDir = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--browser":
                    browser = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--cells":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    cells = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                case "--lima-instance":
                    limaInstance = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--app-cmd":
                    appCmd = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--serial":
                    serial = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--udid":
                    udid = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--bundle-id":
                    bundleId = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--url":
                    url = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--windows-transport":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i).lowercased()
                    guard raw == "ssh" || raw == "winrm" else {
                        throw CLIError.usage("Unknown --windows-transport '\(raw)'. Expected: ssh, winrm.")
                    }
                    windowsTransport = raw
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'audit'.")
                }
            } else if spikeDirPath == nil {
                spikeDirPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'audit'.")
            }
        }
        guard let path = spikeDirPath, !path.isEmpty else {
            throw CLIError.usage("Missing required <spike-dir> argument for 'audit'.")
        }
        guard let resolvedTargets = targets, !resolvedTargets.isEmpty else {
            throw CLIError.usage("Missing required --targets <csv> option for 'audit'.")
        }
        return .audit(
            spikeDirPath: path,
            targets: resolvedTargets,
            remoteHost: remoteHost,
            outputDirectory: outDir,
            baselineDirectory: baselineDir,
            browser: browser,
            allowLocalHeadless: allowLocalHeadless,
            cells: cells,
            limaInstance: limaInstance,
            appCmd: appCmd,
            serial: serial,
            udid: udid,
            bundleId: bundleId,
            url: url,
            windowsTransport: windowsTransport,
            json: json
        )
    }

    static func parseAuditDiff(_ args: [String]) throws -> CLICommand {
        var runA: String?
        var runB: String?
        var outPath: String?
        var threshold: Double = VisualDiffEngine.defaultThreshold
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "audit")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--out", "-o":
                    outPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--threshold":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let parsed = Double(raw), parsed.isFinite, parsed >= 0.0, parsed <= 1.0 else {
                        throw CLIError.usage("Invalid --threshold value '\(raw)': expected a float in 0.0...1.0.")
                    }
                    threshold = parsed
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'audit diff'.")
                }
            } else if runA == nil {
                runA = arg
                i += 1
            } else if runB == nil {
                runB = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'audit diff'.")
            }
        }

        guard let a = runA, !a.isEmpty else {
            throw CLIError.usage("Missing required <runA> argument for 'audit diff'.")
        }
        guard let b = runB, !b.isEmpty else {
            throw CLIError.usage("Missing required <runB> argument for 'audit diff'.")
        }
        return .auditDiff(runAPath: a, runBPath: b, outputPath: outPath, threshold: threshold, json: json)
    }

    // MARK: - v3 Subcommand Parsers (routes & live)

}
