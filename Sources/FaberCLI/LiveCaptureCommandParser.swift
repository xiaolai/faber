import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

extension CLIParser {
    static func parseLiveCapture(sub: String, rest: [String]) throws -> CLICommand {
        switch sub {
        case "capture":
            var routeSelector: String?
            var repoPath: String?
            var platforms: [LivePlatform]?
            var themes: [LiveTheme] = [.light]
            var fixture: String?
            var outDir: String?
            var device: String?
            var host: String?
            var port: Int?
            var proxyJump: String?
            var bundleId: String?
            var settleMs: Int?
            var allowHostWindow = false
            var verifyVisual = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--allow-host-window" {
                    allowHostWindow = true
                    i += 1
                } else if arg == "--verify" || arg == "--grade" {
                    verifyVisual = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--platforms", "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platforms = try parseLivePlatformList(raw)
                    case "--themes", "--theme":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        themes = try parseLiveThemeList(raw)
                    case "--fixture":
                        fixture = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--out", "-o":
                        outDir = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--port":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        port = try parseSSHPort(raw)
                    case "--proxy-jump", "-J":
                        proxyJump = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--bundle-id":
                        bundleId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--settle-ms":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), parsed >= 0, parsed <= 30_000 else {
                            throw CLIError.usage("Invalid --settle-ms value '\(raw)': expected an integer in 0...30000.")
                        }
                        settleMs = parsed
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live capture'.")
                    }
                } else if routeSelector == nil {
                    routeSelector = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live capture'.")
                }
            }
            guard let selector = routeSelector, !selector.isEmpty else {
                throw CLIError.usage("Missing required <route-id|all> argument for 'live capture'.")
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'live capture'.")
            }
            guard let resolvedPlatforms = platforms, !resolvedPlatforms.isEmpty else {
                throw CLIError.usage("Missing required --platforms <csv> option for 'live capture'.")
            }
            guard let out = outDir, !out.isEmpty else {
                throw CLIError.usage("Missing required --out <dir> option for 'live capture'.")
            }
            return .live(.capture(
                routeSelector: selector,
                repoPath: repo,
                platforms: resolvedPlatforms,
                themes: themes,
                fixture: fixture,
                outputDirectory: out,
                device: device,
                host: host,
                port: port,
                proxyJump: proxyJump,
                bundleId: bundleId,
                settleMs: settleMs,
                allowHostWindow: allowHostWindow,
                verifyVisual: verifyVisual,
                json: json
            ))

        case "snapshot":
            var platform: LivePlatform?
            var outPath: String?
            var theme: LiveTheme?
            var waylandDisplay: String?
            var device: String?
            var host: String?
            var port: Int?
            var proxyJump: String?
            var bundleId: String?
            var url: String?
            var repoPath: String?
            var allowHostWindow = false
            var verifyVisual = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--allow-host-window" {
                    allowHostWindow = true
                    i += 1
                } else if arg == "--verify" || arg == "--grade" {
                    verifyVisual = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--out", "-o":
                        outPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--theme":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        theme = try parseLiveTheme(raw)
                    case "--wayland-display":
                        waylandDisplay = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--port":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        port = try parseSSHPort(raw)
                    case "--proxy-jump", "-J":
                        proxyJump = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--bundle-id":
                        bundleId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--url", "--base-url":
                        url = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live snapshot'.")
                    }
                } else if outPath == nil {
                    outPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live snapshot'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live snapshot'.")
            }
            guard let resolvedOut = outPath, !resolvedOut.isEmpty else {
                throw CLIError.usage("Missing required --out <png> option for 'live snapshot'.")
            }
            return .live(.snapshot(
                platform: resolvedPlatform,
                outputPath: resolvedOut,
                theme: theme,
                waylandDisplay: waylandDisplay,
                device: device,
                host: host,
                port: port,
                proxyJump: proxyJump,
                bundleId: bundleId,
                url: url,
                repoPath: repoPath,
                allowHostWindow: allowHostWindow,
                verifyVisual: verifyVisual,
                json: json
            ))

        case "ax-tree":
            var platform: LivePlatform?
            var process: String?
            var title: String?
            var maxDepth: Int?
            var device: String?
            var host: String?
            var port: Int?
            var proxyJump: String?
            var allowHostWindow = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--allow-host-window" {
                    allowHostWindow = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--process", "--bundle-id":
                        process = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--title":
                        title = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--max-depth":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), (1...16).contains(parsed) else {
                            throw CLIError.usage("Invalid --max-depth value '\(raw)': expected an integer in 1...16.")
                        }
                        maxDepth = parsed
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--port":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        port = try parseSSHPort(raw)
                    case "--proxy-jump", "-J":
                        proxyJump = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live ax-tree'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live ax-tree'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live ax-tree'.")
            }
            return .live(.axTree(
                platform: resolvedPlatform,
                process: process,
                title: title,
                maxDepth: maxDepth,
                device: device,
                host: host,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow,
                json: json
            ))

        case "flow":
            var flowId: String?
            var repoPath: String?
            var platform: LivePlatform?
            var outDir: String?
            var theme: LiveTheme?
            var device: String?
            var host: String?
            var port: Int?
            var proxyJump: String?
            var bundleId: String?
            var settleMs: Int?
            var allowHostWindow = false
            var verifyVisual = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--allow-host-window" {
                    allowHostWindow = true
                    i += 1
                } else if arg == "--verify" || arg == "--grade" {
                    verifyVisual = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--out", "-o":
                        outDir = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--theme":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        theme = try parseLiveTheme(raw)
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--port":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        port = try parseSSHPort(raw)
                    case "--proxy-jump", "-J":
                        proxyJump = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--bundle-id":
                        bundleId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--settle-ms":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), parsed >= 0, parsed <= 30_000 else {
                            throw CLIError.usage("Invalid --settle-ms value '\(raw)': expected an integer in 0...30000.")
                        }
                        settleMs = parsed
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live flow'.")
                    }
                } else if flowId == nil {
                    flowId = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live flow'.")
                }
            }
            guard let resolvedFlow = flowId, !resolvedFlow.isEmpty else {
                throw CLIError.usage("Missing required <flow-id> argument for 'live flow'.")
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'live flow'.")
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live flow'.")
            }
            guard let out = outDir, !out.isEmpty else {
                throw CLIError.usage("Missing required --out <dir> option for 'live flow'.")
            }
            return .live(.flow(
                flowId: resolvedFlow,
                repoPath: repo,
                platform: resolvedPlatform,
                outputDirectory: out,
                theme: theme,
                device: device,
                host: host,
                port: port,
                proxyJump: proxyJump,
                bundleId: bundleId,
                settleMs: settleMs,
                allowHostWindow: allowHostWindow,
                verifyVisual: verifyVisual,
                json: json
            ))

        case "diff":
            var beforePath: String?
            var afterPath: String?
            var outPath: String?
            var threshold: Double = VisualDiffEngine.defaultThreshold
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--out", "-o":
                        outPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--threshold":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Double(raw), parsed.isFinite, parsed >= 0.0, parsed <= 1.0 else {
                            throw CLIError.usage("Invalid --threshold value '\(raw)': expected a float in 0.0...1.0.")
                        }
                        threshold = parsed
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live diff'.")
                    }
                } else if beforePath == nil {
                    beforePath = arg
                    i += 1
                } else if afterPath == nil {
                    afterPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live diff'.")
                }
            }
            guard let before = beforePath, !before.isEmpty else {
                throw CLIError.usage("Missing required <before> argument for 'live diff'.")
            }
            guard let after = afterPath, !after.isEmpty else {
                throw CLIError.usage("Missing required <after> argument for 'live diff'.")
            }
            return .live(.diff(
                beforePath: before,
                afterPath: after,
                outputContactSheetPath: outPath,
                threshold: threshold,
                json: json
            ))

        default:
            throw CLIError.usage("Unknown 'live' capture subcommand '\(sub)'.")
        }
    }
}
