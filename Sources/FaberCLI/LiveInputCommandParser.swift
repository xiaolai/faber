import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

extension CLIParser {
    static func parseLiveInput(sub: String, rest: [String]) throws -> CLICommand {
        switch sub {
        case "tap":
            var platform: LivePlatform?
            var x: Double?
            var y: Double?
            var target: String?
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
                    case "--x":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite else {
                            throw CLIError.usage("Invalid --x coordinate '\(raw)'.")
                        }
                        x = val
                    case "--y":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite else {
                            throw CLIError.usage("Invalid --y coordinate '\(raw)'.")
                        }
                        y = val
                    case "--target":
                        target = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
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
                        throw CLIError.usage("Unknown option '\(flag)' for 'live tap'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live tap'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live tap'.")
            }
            if target == nil && (x == nil || y == nil) {
                throw CLIError.usage("'live tap' requires either --target <id> or both --x <n> and --y <n>.")
            }
            return .live(.tap(platform: resolvedPlatform, x: x, y: y, target: target, device: device, host: host, port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow, json: json))

        case "type":
            var platform: LivePlatform?
            var text: String?
            var target: String?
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
                    case "--text":
                        text = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--target":
                        target = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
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
                        throw CLIError.usage("Unknown option '\(flag)' for 'live type'.")
                    }
                } else if text == nil {
                    text = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live type'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live type'.")
            }
            guard let resolvedText = text else {
                throw CLIError.usage("Missing required <text> (or --text <text>) argument for 'live type'.")
            }
            return .live(.typeText(platform: resolvedPlatform, text: resolvedText, target: target, device: device, host: host, port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow, json: json))

        case "key":
            var platform: LivePlatform?
            var keyName: String?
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
                    case "--key":
                        keyName = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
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
                        throw CLIError.usage("Unknown option '\(flag)' for 'live key'.")
                    }
                } else if keyName == nil {
                    keyName = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live key'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live key'.")
            }
            guard let resolvedKey = keyName, !resolvedKey.isEmpty else {
                throw CLIError.usage("Missing required <key> argument for 'live key'.")
            }
            return .live(.key(platform: resolvedPlatform, name: resolvedKey, device: device, host: host, port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow, json: json))

        case "swipe":
            var platform: LivePlatform?
            var x1: Double?
            var y1: Double?
            var x2: Double?
            var y2: Double?
            var durationMs: Int?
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
                    case "--x1":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let v = Double(raw), v.isFinite else { throw CLIError.usage("Invalid --x1 '\(raw)'.") }
                        x1 = v
                    case "--y1":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let v = Double(raw), v.isFinite else { throw CLIError.usage("Invalid --y1 '\(raw)'.") }
                        y1 = v
                    case "--x2":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let v = Double(raw), v.isFinite else { throw CLIError.usage("Invalid --x2 '\(raw)'.") }
                        x2 = v
                    case "--y2":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let v = Double(raw), v.isFinite else { throw CLIError.usage("Invalid --y2 '\(raw)'.") }
                        y2 = v
                    case "--duration-ms":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let v = Int(raw), v >= 0, v <= 30_000 else { throw CLIError.usage("Invalid --duration-ms '\(raw)'.") }
                        durationMs = v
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
                        throw CLIError.usage("Unknown option '\(flag)' for 'live swipe'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'live swipe'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live swipe'.")
            }
            guard let rx1 = x1, let ry1 = y1, let rx2 = x2, let ry2 = y2 else {
                throw CLIError.usage("'live swipe' requires --x1, --y1, --x2, and --y2 coordinates.")
            }
            return .live(.swipe(platform: resolvedPlatform, x1: rx1, y1: ry1, x2: rx2, y2: ry2, durationMs: durationMs, device: device, host: host, port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow, json: json))

        case "wait":
            var platform: LivePlatform = .web
            var milliseconds: Int?
            var device: String?
            var host: String?
            var port: Int?
            var proxyJump: String?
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
                    case "--ms":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let v = Int(raw), v >= 0, v <= 30_000 else { throw CLIError.usage("Invalid --ms value '\(raw)'.") }
                        milliseconds = v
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
                        throw CLIError.usage("Unknown option '\(flag)' for 'live wait'.")
                    }
                } else if milliseconds == nil, let parsed = Int(arg), parsed >= 0, parsed <= 30_000 {
                    milliseconds = parsed
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live wait'.")
                }
            }
            guard let resolvedMs = milliseconds else {
                throw CLIError.usage("'live wait' requires <ms> or --ms <ms> in 0...30000.")
            }
            return .live(.wait(platform: platform, milliseconds: resolvedMs, device: device, host: host, port: port, proxyJump: proxyJump, json: json))

        case "install":
            var platform: LivePlatform?
            var appPath: String?
            var device: String?
            var host: String?
            var port: Int?
            var proxyJump: String?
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
                    case "--app":
                        appPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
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
                        throw CLIError.usage("Unknown option '\(flag)' for 'live install'.")
                    }
                } else if appPath == nil {
                    appPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'live install'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required --platform <p> option for 'live install'.")
            }
            guard let resolvedApp = appPath, !resolvedApp.isEmpty else {
                throw CLIError.usage("Missing required <app-path> (or --app <path>) for 'live install'.")
            }
            return .live(.install(platform: resolvedPlatform, appPath: resolvedApp, device: device, host: host, port: port, proxyJump: proxyJump, json: json))

        default:
            throw CLIError.usage("Unknown 'live' input subcommand '\(sub)'.")
        }
    }
}
