import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

extension CLIParser {
    static func parseLive(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "live")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "live")

        case "tap", "type", "key", "swipe", "wait", "install":
            return try parseLiveInput(sub: sub, rest: rest)

        case "capture", "snapshot", "ax-tree", "flow", "diff":
            return try parseLiveCapture(sub: sub, rest: rest)

        case "open":
            var repoPath: String?
            var webBaseURL: String?
            var bundleId: String?
            var routeId: String?
            var theme: LiveTheme?
            var fixture: String?
            var posture: DevicePosture?
            var host: String?
            var platforms: [LivePlatform]?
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
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--web-base-url", "--base-url", "--url":
                        webBaseURL = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--bundle-id":
                        bundleId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--route":
                        routeId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--theme":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        theme = try parseLiveTheme(raw)
                    case "--fixture":
                        fixture = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--posture":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        posture = try parsePosture(raw)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--platforms", "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platforms = try parseLivePlatformList(raw)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live open'.")
                    }
                } else if repoPath == nil {
                    repoPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live open'.")
                }
            }
            return .live(.open(
                repoPath: repoPath,
                webBaseURL: webBaseURL,
                bundleId: bundleId,
                routeId: routeId,
                theme: theme,
                fixture: fixture,
                posture: posture,
                host: host,
                platforms: platforms,
                allowHostWindow: allowHostWindow,
                json: json
            ))

        case "status":
            var host: String?
            var platforms: [LivePlatform]?
            var probeAvailability = true
            var fast = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--no-probe" {
                    probeAvailability = false
                    i += 1
                } else if arg == "--fast" {
                    fast = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--platform", "--platforms", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platforms = try parseLivePlatformList(raw)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live status'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live status'.")
                }
            }
            return .live(.status(host: host, platforms: platforms, probeAvailability: probeAvailability, fast: fast, json: json))

        case "state":
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live state'.")
                }
            }
            return .live(.state(json: json))

        case "errors":
            var platform: LivePlatform?
            var limit = LiveWallState.maxErrorHistoryCount
            var clear = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "live")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--clear" {
                    clear = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--limit", "-n":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), parsed >= 0, parsed <= 100 else {
                            throw CLIError.usage("Invalid --limit value '\(raw)': expected an integer in 0...100.")
                        }
                        limit = parsed
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live errors'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live errors'.")
                }
            }
            return .live(.errors(platform: platform, limit: limit, clear: clear, json: json))

        case "start":
            var platform: LivePlatform?
            var device: String?
            var posture: DevicePosture?
            var host: String?
            var port: Int?
            var proxyJump: String?
            var baseURL: String?
            var bundleId: String?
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
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--posture":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        posture = try parsePosture(raw)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--port":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        port = try parseSSHPort(raw)
                    case "--proxy-jump", "-J":
                        proxyJump = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--base-url":
                        baseURL = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--bundle-id":
                        bundleId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live start'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live start'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live start'.")
            }
            return .live(.start(platform: resolvedPlatform, device: device, posture: posture, host: host, port: port, proxyJump: proxyJump, baseURL: baseURL, bundleId: bundleId, allowHostWindow: allowHostWindow, json: json))

        case "stop":
            var platform: LivePlatform?
            var sessionId: String?
            var host: String?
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
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--session":
                        sessionId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live stop'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live stop'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live stop'.")
            }
            return .live(.stop(platform: resolvedPlatform, sessionId: sessionId, host: host, json: json))

        case "route":
            var routeId: String?
            var repoPath: String?
            var platform: LivePlatform?
            var theme: LiveTheme?
            var fixture: String?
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
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--theme":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        theme = try parseLiveTheme(raw)
                    case "--fixture":
                        fixture = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--port":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        port = try parseSSHPort(raw)
                    case "--proxy-jump", "-J":
                        proxyJump = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live route'.")
                    }
                } else if routeId == nil {
                    routeId = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live route'.")
                }
            }
            guard let resolvedRoute = routeId, !resolvedRoute.isEmpty else {
                throw CLIError.usage("Missing required <route-id> argument for 'live route'.")
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'live route'.")
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live route'.")
            }
            return .live(.route(
                routeId: resolvedRoute,
                repoPath: repo,
                platform: resolvedPlatform,
                theme: theme,
                fixture: fixture,
                device: device,
                host: host,
                port: port,
                proxyJump: proxyJump,
                allowHostWindow: allowHostWindow,
                json: json
            ))


        case "posture":
            var platform: LivePlatform?
            var state: DevicePosture?
            var device: String?
            var host: String?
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
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--state":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        state = try parsePosture(raw)
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'live posture'.")
                    }
                } else if state == nil {
                    state = try parsePosture(arg)
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live posture'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live posture'.")
            }
            guard let resolvedState = state else {
                throw CLIError.usage("Missing required <state> (or --state <state>) argument for 'live posture'.")
            }
            return .live(.posture(platform: resolvedPlatform, state: resolvedState, device: device, host: host, json: json))


        case "pins":
            let pinsSub = rest.first ?? "list"
            let pinsRest = rest.isEmpty ? [] : Array(rest.dropFirst())
            switch pinsSub {
            case "-h", "--help", "help":
                return .help(subcommand: "live")
            case "list":
                var platform: LivePlatform?
                var json = false
                var i = 0
                while i < pinsRest.count {
                    let arg = pinsRest[i]
                    if arg == "--json" {
                        json = true; i += 1
                    } else if let (flag, inlineValue) = splitFlag(arg) {
                        switch flag {
                        case "--platform", "-p":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            platform = try parseLivePlatform(raw)
                        default:
                            throw CLIError.usage("Unknown option '\(flag)' for 'live pins list'.")
                        }
                    } else {
                        throw CLIError.usage("Unexpected argument '\(arg)' for 'live pins list'.")
                    }
                }
                return .live(.pins(.list(platform: platform, json: json)))

            case "add":
                var platform: LivePlatform?
                var x: Double?
                var y: Double?
                var note: String?
                var routeId: String?
                var fixture: String?
                var theme: LiveTheme?
                var posture: DevicePosture?
                var json = false
                var i = 0
                while i < pinsRest.count {
                    let arg = pinsRest[i]
                    if arg == "--json" {
                        json = true; i += 1
                    } else if let (flag, inlineValue) = splitFlag(arg) {
                        switch flag {
                        case "--platform", "-p":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            platform = try parseLivePlatform(raw)
                        case "--x":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            guard let v = Double(raw), v.isFinite else { throw CLIError.usage("Invalid --x '\(raw)'.") }
                            x = v
                        case "--y":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            guard let v = Double(raw), v.isFinite else { throw CLIError.usage("Invalid --y '\(raw)'.") }
                            y = v
                        case "--note":
                            note = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                        case "--route":
                            routeId = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                        case "--fixture":
                            fixture = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                        case "--theme":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            theme = try parseLiveTheme(raw)
                        case "--posture":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            posture = try parsePosture(raw)
                        default:
                            throw CLIError.usage("Unknown option '\(flag)' for 'live pins add'.")
                        }
                    } else {
                        throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live pins add'.")
                    }
                }
                guard let resolvedPlatform = platform else {
                    throw CLIError.usage("Missing required --platform <p> option for 'live pins add'.")
                }
                guard let rx = x, let ry = y else {
                    throw CLIError.usage("'live pins add' requires numeric --x <0..1> and --y <0..1>.")
                }
                return .live(.pins(.add(
                    platform: resolvedPlatform,
                    normalizedX: rx,
                    normalizedY: ry,
                    note: note ?? "Pinned issue on \(resolvedPlatform.rawValue)",
                    routeId: routeId,
                    fixture: fixture,
                    theme: theme,
                    posture: posture,
                    json: json
                )))

            case "clear":
                var platform: LivePlatform?
                var json = false
                var i = 0
                while i < pinsRest.count {
                    let arg = pinsRest[i]
                    if arg == "--json" {
                        json = true; i += 1
                    } else if let (flag, inlineValue) = splitFlag(arg) {
                        switch flag {
                        case "--platform", "-p":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            platform = try parseLivePlatform(raw)
                        default:
                            throw CLIError.usage("Unknown option '\(flag)' for 'live pins clear'.")
                        }
                    } else {
                        throw CLIError.usage("Unexpected argument '\(arg)' for 'live pins clear'.")
                    }
                }
                return .live(.pins(.clear(platform: platform, json: json)))

            case "export":
                var platform: LivePlatform?
                var format: LivePinnedIssueExportFormat = .json
                var appName: String?
                var outputPath: String?
                var json = false
                var i = 0
                while i < pinsRest.count {
                    let arg = pinsRest[i]
                    if arg == "--json" {
                        json = true; i += 1
                    } else if let (flag, inlineValue) = splitFlag(arg) {
                        switch flag {
                        case "--platform", "-p":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                            platform = try parseLivePlatform(raw)
                        case "--format":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i).lowercased()
                            guard let parsedFmt = LivePinnedIssueExportFormat(rawValue: raw) else {
                                throw CLIError.usage("Invalid --format '\(raw)'. Expected: json, markdown.")
                            }
                            format = parsedFmt
                        case "--app":
                            appName = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                        case "--out", "-o":
                            outputPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: pinsRest, index: &i)
                        default:
                            throw CLIError.usage("Unknown option '\(flag)' for 'live pins export'.")
                        }
                    } else {
                        throw CLIError.usage("Unexpected argument '\(arg)' for 'live pins export'.")
                    }
                }
                return .live(.pins(.export(platform: platform, format: format, appName: appName, outputPath: outputPath, json: json)))

            default:
                throw CLIError.usage("Unknown 'live pins' subcommand '\(pinsSub)'. Valid: list, add, clear, export.")
            }

        case "runners":
            let firstRunnerArg = rest.first
            if firstRunnerArg == "init" {
                var force = false
                var json = false
                for arg in rest.dropFirst() {
                    if arg == "--force" { force = true }
                    else if arg == "--json" { json = true }
                    else if arg == "-h" || arg == "--help" { return .help(subcommand: "live") }
                    else { throw CLIError.usage("Unexpected argument '\(arg)' for 'live runners init'.") }
                }
                return .live(.runners(.initConfig(force: force, json: json)))
            } else if firstRunnerArg == "set" {
                var platform: LivePlatform?
                var transport: RunnerTransport?
                var host: String?
                var vmName: String?
                var device: String?
                var enabled: Bool?
                var notes: String?
                var json = false
                var i = 1
                while i < rest.count {
                    let arg = rest[i]
                    if arg == "--json" {
                        json = true; i += 1
                    } else if arg == "-h" || arg == "--help" {
                        return .help(subcommand: "live")
                    } else if let (flag, inlineValue) = splitFlag(arg) {
                        switch flag {
                        case "--platform", "-p":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                            platform = try parseLivePlatform(raw)
                        case "--transport":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i).lowercased()
                            guard let t = RunnerTransport(rawValue: raw) else {
                                throw CLIError.usage("Unknown --transport '\(raw)'. Expected: local, vm, ssh.")
                            }
                            transport = t
                        case "--host":
                            host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        case "--vm":
                            vmName = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        case "--device":
                            device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        case "--enabled":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i).lowercased()
                            guard raw == "true" || raw == "false" || raw == "1" || raw == "0" else {
                                throw CLIError.usage("Invalid --enabled '\(raw)'. Expected: true or false.")
                            }
                            enabled = (raw == "true" || raw == "1")
                        case "--notes":
                            notes = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        default:
                            throw CLIError.usage("Unknown option '\(flag)' for 'live runners set'.")
                        }
                    } else if platform == nil {
                        platform = try parseLivePlatform(arg)
                        i += 1
                    } else {
                        throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live runners set'.")
                    }
                }
                guard let resolvedPlatform = platform else {
                    throw CLIError.usage("Missing required platform (<platform> or --platform <p>) for 'live runners set'.")
                }
                return .live(.runners(.setProfile(
                    platform: resolvedPlatform,
                    transport: transport,
                    host: host,
                    vmName: vmName,
                    device: device,
                    enabled: enabled,
                    notes: notes,
                    json: json
                )))
            } else if firstRunnerArg == "check" {
                var platforms: [LivePlatform]?
                var json = false
                var i = 1
                while i < rest.count {
                    let arg = rest[i]
                    if arg == "--json" { json = true; i += 1 }
                    else if arg == "-h" || arg == "--help" { return .help(subcommand: "live") }
                    else if let (flag, inlineValue) = splitFlag(arg) {
                        switch flag {
                        case "--platform", "--platforms", "-p":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                            platforms = try parseLivePlatformList(raw)
                        default:
                            throw CLIError.usage("Unknown option '\(flag)' for 'live runners check'.")
                        }
                    } else {
                        throw CLIError.usage("Unexpected argument '\(arg)' for 'live runners check'.")
                    }
                }
                return .live(.runners(.check(platforms: platforms, json: json)))
            } else {
                var platforms: [LivePlatform]?
                var probe = true
                var json = false
                var i = (firstRunnerArg == "show") ? 1 : 0
                while i < rest.count {
                    let arg = rest[i]
                    if arg == "-h" || arg == "--help" {
                        return .help(subcommand: "live")
                    } else if arg == "--json" {
                        json = true; i += 1
                    } else if arg == "--no-probe" {
                        probe = false; i += 1
                    } else if let (flag, inlineValue) = splitFlag(arg) {
                        switch flag {
                        case "--platform", "--platforms", "-p":
                            let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                            platforms = try parseLivePlatformList(raw)
                        default:
                            throw CLIError.usage("Unknown option '\(flag)' for 'live runners'.")
                        }
                    } else {
                        throw CLIError.usage("Unexpected argument '\(arg)' for 'live runners'.")
                    }
                }
                return .live(.runners(.show(platforms: platforms, probeAvailability: probe, json: json)))
            }

        case "grid":
            return try parseContactSheet(rest)

        default:
            throw CLIError.usage("Unknown 'live' subcommand '\(sub)'. Valid subcommands: open, status, state, errors, pins, runners, start, stop, install, route, tap, type, key, swipe, wait, posture, capture, snapshot, ax-tree, flow, diff, grid.")
        }
    }
}
