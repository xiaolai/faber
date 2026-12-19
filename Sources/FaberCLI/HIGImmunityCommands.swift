import FaberRust
import FaberConformance
import Foundation

struct AssetAuditCommand: Equatable, Sendable {
    var path: String
    var platform: String?
    var json: Bool
}

struct HIGBriefCommand: Equatable, Sendable {
    var platform: String
    var surfaces: String
    var guidelines: String?
    var stacks: String?
    var json: Bool
}

struct HIGFlywheelCommand: Equatable, Sendable {
    var id: String
    var inbox: String
    var platform: String
    var note: String
    var tier: String
    var ruleID: String
    var bad: String?
    var good: String?
    var clean: String?
    var title: String
    var citation: String
    var citationSHA256: String
    var observedSHA256: String
    var threshold: String
    var since: String
    var nativeFix: String
    var golden: String
    var detect: String
    var confidence: String
    var apply: Bool
    var rules: String?
    var json: Bool
}

struct SpecRefreshCommand: Equatable, Sendable {
    var guidelines: String?
    var state: String?
    var due: Bool
    var force: Bool
    var autoPromoteSafe: Bool
    var observe: [String]
    var compact: Bool = false
    var full: Bool = false
    var limit: Int? = nil
    var json: Bool
}

enum HIGImmunityVerb: Equatable, Sendable {
    case brief(HIGBriefCommand)
    case learn(HIGFlywheelCommand)
    case promote(HIGFlywheelCommand)
}

enum HIGImmunityCommands {
    static func ownsHIGVerb(_ verb: String) -> Bool {
        verb == "brief" || verb == "learn" || verb == "promote"
    }

    static func isAssetAudit(_ args: [String]) -> Bool {
        args.contains("--assets") || args.contains { $0.hasPrefix("--assets=") }
    }

    static func parseAssetAudit(_ args: [String]) throws -> CLICommand {
        var path: String?
        var platform: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--assets" || arg.hasPrefix("--assets=") {
                i += 1
                continue
            }
            if arg == "--json" {
                json = true
                i += 1
                continue
            }
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "audit")
            }
            if let (flag, inline) = CLIParser.splitFlag(arg) {
                switch flag {
                case "--path":
                    path = try CLIParser.consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--platform":
                    platform = try CLIParser.consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'audit --assets'.")
                }
            } else if path == nil {
                path = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'audit --assets'.")
            }
        }
        guard let path, !path.isEmpty else {
            throw CLIError.usage("Missing required --path <dir> for 'audit --assets'.")
        }
        return .assetAudit(AssetAuditCommand(path: path, platform: platform, json: json))
    }

    static func parseHIG(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else {
            throw CLIError.usage("Usage: faber hig brief|learn|promote")
        }
        let rest = Array(args.dropFirst())
        if rest.contains(where: { $0 == "-h" || $0 == "--help" }) {
            return .help(subcommand: "hig-immunity")
        }
        switch verb {
        case "brief":
            return .higImmunity(.brief(try parseBrief(rest)))
        case "learn":
            return .higImmunity(.learn(try parseFlywheel(rest, verb: "learn")))
        case "promote":
            return .higImmunity(.promote(try parseFlywheel(rest, verb: "promote")))
        default:
            throw CLIError.usage("Unknown hig verb '\(verb)'.")
        }
    }

    static func parseRefresh(_ args: [String]) throws -> CLICommand {
        var guidelines: String?
        var state: String?
        var due = false
        var force = false
        var autoPromoteSafe = false
        var observe: [String] = []
        var compact = false
        var full = false
        var limit: Int?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--due" { due = true; i += 1; continue }
            if arg == "--force" { force = true; i += 1; continue }
            if arg == "--auto-promote-safe" { autoPromoteSafe = true; i += 1; continue }
            if arg == "--compact" { compact = true; i += 1; continue }
            if arg == "--full" { full = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "spec") }
            guard let (flag, inline) = CLIParser.splitFlag(arg) else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'spec refresh'.")
            }
            let value = try CLIParser.consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            switch flag {
            case "--guidelines": guidelines = value
            case "--state": state = value
            case "--observe": observe.append(value)
            case "--limit":
                guard let parsed = Int(value), faber_cli_hig_limit_v1(Int64(parsed), true) else {
                    throw CLIError.usage("Invalid --limit value '\(value)': expected an integer in 0...500.")
                }
                limit = parsed
            default: throw CLIError.usage("Unknown option '\(flag)' for 'spec refresh'.")
            }
        }
        return .specRefresh(SpecRefreshCommand(
            guidelines: guidelines,
            state: state,
            due: due,
            force: force,
            autoPromoteSafe: autoPromoteSafe,
            observe: observe,
            compact: compact,
            full: full,
            limit: limit,
            json: json
        ))
    }

    static func runAsset(_ command: AssetAuditCommand) -> CLIOutput {
        var args = ["--path", command.path]
        append(&args, "--platform", command.platform)
        if command.json { args.append("--json") }
        return runScript(scriptName: "asset_gate.py", arguments: args, json: command.json)
    }

    static func run(_ verb: HIGImmunityVerb) -> CLIOutput {
        switch verb {
        case .brief(let command):
            var args = ["--platform", command.platform, "--surface", command.surfaces]
            append(&args, "--guidelines", command.guidelines)
            append(&args, "--stacks", command.stacks)
            if command.json { args.append("--json") }
            return runScript(scriptName: "hig_brief.py", arguments: args, json: command.json)
        case .learn(let command):
            return runScript(scriptName: "hig_flywheel.py", arguments: flywheelArgs("learn", command), json: command.json)
        case .promote(let command):
            return runScript(scriptName: "hig_flywheel.py", arguments: flywheelArgs("promote", command), json: command.json)
        }
    }

    static func runRefresh(_ command: SpecRefreshCommand) -> CLIOutput {
        var args: [String] = []
        append(&args, "--guidelines", command.guidelines)
        append(&args, "--state", command.state)
        if command.due { args.append("--due") }
        if command.force { args.append("--force") }
        if command.autoPromoteSafe { args.append("--auto-promote-safe") }
        for item in command.observe {
            args.append(contentsOf: ["--observe", item])
        }
        if command.compact { args.append("--compact") }
        if command.full { args.append("--full") }
        if let limit = command.limit { args.append(contentsOf: ["--limit", String(limit)]) }
        if command.json { args.append("--json") }
        return runScript(scriptName: "radar.py", arguments: args, json: command.json)
    }

    private static func parseBrief(_ args: [String]) throws -> HIGBriefCommand {
        var platform: String?
        var surfaces: String?
        var guidelines: String?
        var stacks: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            guard let (flag, inline) = CLIParser.splitFlag(arg) else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'hig brief'.")
            }
            let value = try CLIParser.consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            switch flag {
            case "--platform": platform = value
            case "--surface": surfaces = value
            case "--guidelines": guidelines = value
            case "--stacks": stacks = value
            default: throw CLIError.usage("Unknown option '\(flag)' for 'hig brief'.")
            }
        }
        guard let platform, !platform.isEmpty else {
            throw CLIError.usage("hig brief requires --platform.")
        }
        guard let surfaces, !surfaces.isEmpty else {
            throw CLIError.usage("hig brief requires --surface (e.g. dock-icon, tray-icon, window-shell).")
        }
        return HIGBriefCommand(platform: platform, surfaces: surfaces, guidelines: guidelines, stacks: stacks, json: json)
    }

    private static func parseFlywheel(_ args: [String], verb: String) throws -> HIGFlywheelCommand {
        var id: String?
        var inbox: String?
        var platform = "macos"
        var note = ""
        var tier = "assets"
        var ruleID = ""
        var bad: String?
        var good: String?
        var clean: String?
        var title = ""
        var citation = ""
        var citationSHA256 = ""
        var observedSHA256 = ""
        var threshold = ""
        var since = ""
        var nativeFix = ""
        var golden = ""
        var detect = ""
        var confidence = "measured"
        var apply = false
        var rules: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--apply" {
                guard verb == "promote" else {
                    throw CLIError.usage("--apply is only valid for 'hig promote'.")
                }
                apply = true
                i += 1
                continue
            }
            guard let (flag, inline) = CLIParser.splitFlag(arg) else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'hig \(verb)'.")
            }
            let value = try CLIParser.consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            switch flag {
            case "--id": id = value
            case "--inbox": inbox = value
            case "--platform": platform = value
            case "--note": note = value
            case "--tier": tier = value
            case "--rule-id": ruleID = value
            case "--bad": bad = value
            case "--good": good = value
            case "--clean": clean = value
            case "--title": title = value
            case "--citation": citation = value
            case "--citation-sha256": citationSHA256 = value
            case "--observed-sha256": observedSHA256 = value
            case "--threshold": threshold = value
            case "--since": since = value
            case "--native-fix": nativeFix = value
            case "--golden": golden = value
            case "--detect": detect = value
            case "--confidence": confidence = value
            case "--rules":
                guard verb == "promote" else {
                    throw CLIError.usage("--rules is only valid for 'hig promote'.")
                }
                rules = value
            default:
                throw CLIError.usage("Unknown option '\(flag)' for 'hig \(verb)'.")
            }
        }
        guard let id, !id.isEmpty else { throw CLIError.usage("hig \(verb) requires --id.") }
        guard let inbox, !inbox.isEmpty else { throw CLIError.usage("hig \(verb) requires --inbox.") }
        return HIGFlywheelCommand(
            id: id, inbox: inbox, platform: platform, note: note, tier: tier, ruleID: ruleID,
            bad: bad, good: good, clean: clean, title: title, citation: citation,
            citationSHA256: citationSHA256, observedSHA256: observedSHA256, threshold: threshold,
            since: since, nativeFix: nativeFix, golden: golden, detect: detect, confidence: confidence,
            apply: apply, rules: rules, json: json
        )
    }

    private static func flywheelArgs(_ verb: String, _ command: HIGFlywheelCommand) -> [String] {
        var args = [
            verb, "--id", command.id, "--inbox", command.inbox, "--platform", command.platform,
            "--note", command.note, "--tier", command.tier, "--rule-id", command.ruleID,
            "--title", command.title, "--citation", command.citation,
            "--citation-sha256", command.citationSHA256, "--observed-sha256", command.observedSHA256,
            "--threshold", command.threshold, "--since", command.since,
            "--native-fix", command.nativeFix, "--golden", command.golden,
            "--detect", command.detect, "--confidence", command.confidence,
        ]
        append(&args, "--bad", command.bad)
        append(&args, "--good", command.good)
        append(&args, "--clean", command.clean)
        if command.apply { args.append("--apply") }
        append(&args, "--rules", command.rules)
        if command.json { args.append("--json") }
        return args
    }

    private static func append(_ args: inout [String], _ flag: String, _ value: String?) {
        guard let value, !value.isEmpty else { return }
        args.append(contentsOf: [flag, value])
    }

    /// App Store builds cannot spawn the conformance scripts. The direct build runs them.
    private static func runScript(scriptName: String, arguments: [String], json: Bool) -> CLIOutput {
        #if FABER_APP_STORE
        let message = "HIG immunity tools require the direct build."
        if json, let encoded = try? CLIRunner.encodeJSON(CLIErrorReceipt.make(message: message, exitCode: 3)) {
            return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: 3)
        }
        return CLIOutput(stdout: "", stderr: "\(CLIConstants.toolName): \(message)\n", exitCode: 3)
        #else
        do {
            let output = try ConformanceProcessRunner().run(scriptName: scriptName, arguments: arguments)
            let stdout = String(data: output.stdout, encoding: .utf8) ?? ""
            let stderr = String(data: output.stderr, encoding: .utf8) ?? ""
            return CLIOutput(stdout: stdout, stderr: stderr, exitCode: output.exitCode)
        } catch {
            let message = error.localizedDescription
            if json, let encoded = try? CLIRunner.encodeJSON(CLIErrorReceipt.make(message: message, exitCode: 3)) {
                return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: 3)
            }
            return CLIOutput(stdout: "", stderr: "\(CLIConstants.toolName): \(message)\n", exitCode: 3)
        }
        #endif
    }
}
