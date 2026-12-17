import FaberConformance
import FaberProtocol
import Foundation
import FaberCore
import FaberRuntime
import FaberSpecRegistry
import FaberUICompiler

enum CLIConstants {
    static let version = "0.3.0"
    static let toolName = "faber"
}

enum CLIError: Error, LocalizedError, Equatable {
    case usage(String)
    case runtime(String)
    case validationFailed([String])
    case infra(String)

    var exitCode: Int32 {
        switch self {
        case .usage: return 2
        case .runtime, .validationFailed: return 1
        case .infra: return 3
        }
    }

    var errorDescription: String? {
        switch self {
        case .usage(let message):
            return message
        case .runtime(let message):
            return message
        case .validationFailed(let issues):
            return issues.joined(separator: "\n")
        case .infra(let message):
            return message
        }
    }
}

enum CLICommand: Equatable, Sendable {
    case help(subcommand: String?)
    case version
    case targets(json: Bool)
    case initProject(
        directory: String,
        name: String?,
        material: MaterialPresetID,
        appId: String?,
        force: Bool,
        json: Bool
    )
    case importForeground(
        inputImage: String,
        outputPNG: String,
        canvasSize: Int,
        preferVision: Bool,
        json: Bool
    )
    case sampleBackground(
        inputImage: String,
        outputPNG: String,
        canvasSize: Int,
        grainStrength: Double,
        json: Bool
    )
    case validate(
        inputPath: String,
        json: Bool
    )
    case build(
        inputPath: String,
        targets: [PlatformTarget]?,
        outputDirectory: String,
        appId: String?,
        appearances: [IconAppearance],
        json: Bool
    )
    // v2 commands
    case spec(SpecSubcommand)
    case tokens(TokensSubcommand)
    case spike(SpikeSubcommand)
    case gate(
        targetPath: String,
        strict: Bool,
        requireTier2: Bool,
        allowlistPath: String?,
        changedOnly: Bool,
        gitRef: String,
        baselinePath: String?,
        json: Bool
    )
    case audit(
        spikeDirPath: String,
        targets: [PlatformID],
        remoteHost: String?,
        outputDirectory: String?,
        baselineDirectory: String?,
        browser: String,
        allowLocalHeadless: Bool,
        cells: [String],
        limaInstance: String?,
        appCmd: String?,
        serial: String?,
        udid: String?,
        bundleId: String?,
        url: String?,
        windowsTransport: String?,
        json: Bool
    )
    case auditDiff(
        runAPath: String,
        runBPath: String,
        outputPath: String?,
        threshold: Double,
        json: Bool
    )
    // v3 commands
    case routes(RoutesSubcommand)
    case live(LiveSubcommand)
    case vm(VMSubcommand)
    // v4 commands (Wave 4: SSIM diff, canonical baselines, grid contact sheets, MCP server)
    case diff(
        beforePath: String,
        afterPath: String,
        outputSheetPath: String?,
        heatmapPath: String?,
        threshold: Double,
        minSSIM: Double,
        ignoreRegions: [IgnoreRegion],
        json: Bool
    )
    case baseline(BaselineSubcommand)
    case contactSheet(
        inputs: [ContactSheetInputSpec],
        directoryPath: String?,
        fromLiveState: Bool,
        outputPath: String,
        columns: Int?,
        cellWidth: Int,
        cellHeight: Int,
        title: String?,
        json: Bool
    )
    case mcp
    case doctor(platform: FaberPlatform?, deep: Bool, fix: Bool, json: Bool)
    case target(TargetVerb)
    case app(AppVerb)
    case inspect(InspectCommand)
    case act(ActCommand)
    case matrix(MatrixCommand)
    case higAudit(HIGAuditCommand)
    case hig(HIGVerb)
    case assetAudit(AssetAuditCommand)
    case higImmunity(HIGImmunityVerb)
    case specRefresh(SpecRefreshCommand)
    case pins(PinsVerb)
    case daemon(DaemonVerb)
}

enum CLIParser {
    static func parse(_ arguments: [String]) throws -> CLICommand {
        guard let first = arguments.first else {
            return .help(subcommand: nil)
        }

        switch first {
        case "-h", "--help", "help":
            let sub = arguments.dropFirst().first
            return .help(subcommand: sub)
        case "-v", "--version", "version":
            return .version
        case "targets":
            return try parseTargets(Array(arguments.dropFirst()))
        case "init":
            return try parseInit(Array(arguments.dropFirst()))
        case "import-foreground":
            return try parseImportForeground(Array(arguments.dropFirst()))
        case "sample-background":
            return try parseSampleBackground(Array(arguments.dropFirst()))
        case "validate":
            return try parseValidate(Array(arguments.dropFirst()))
        case "build":
            return try parseBuild(Array(arguments.dropFirst()))
        // v2 commands
        case "spec":
            let specArgs = Array(arguments.dropFirst())
            if specArgs.first == "refresh" {
                return try HIGImmunityCommands.parseRefresh(Array(specArgs.dropFirst()))
            }
            return try parseSpec(specArgs)
        case "harvest":
            return try parseSpecHarvest(Array(arguments.dropFirst()))
        case "tokens":
            return try parseTokens(Array(arguments.dropFirst()))
        case "spike":
            return try parseSpike(Array(arguments.dropFirst()))
        case "gate":
            return try parseGate(Array(arguments.dropFirst()))
        case "audit":
            let auditArgs = Array(arguments.dropFirst())
            if HIGImmunityCommands.isAssetAudit(auditArgs) {
                return try HIGImmunityCommands.parseAssetAudit(auditArgs)
            }
            return try parseAudit(auditArgs)
        case "doctor":
            return try parseDoctor(Array(arguments.dropFirst()))
        case "target":
            return try parseTarget(Array(arguments.dropFirst()))
        case "app":
            return try parseApp(Array(arguments.dropFirst()))
        case "inspect":
            return try parseInspect(Array(arguments.dropFirst()))
        case "act":
            return try parseAct(Array(arguments.dropFirst()))
        case "matrix":
            return try parseMatrix(Array(arguments.dropFirst()))
        case "hig":
            let higArgs = Array(arguments.dropFirst())
            if let verb = higArgs.first, HIGImmunityCommands.ownsHIGVerb(verb) {
                return try HIGImmunityCommands.parseHIG(higArgs)
            }
            return try parseHIG(higArgs)
        case "pins":
            return try parsePins(Array(arguments.dropFirst()))
        case "daemon":
            return try parseDaemon(Array(arguments.dropFirst()))
        // v3 commands
        case "routes":
            return try parseRoutes(Array(arguments.dropFirst()))
        case "live":
            return try parseLive(Array(arguments.dropFirst()))
        case "vm":
            return try parseVM(Array(arguments.dropFirst()))
        // v4 commands
        case "diff":
            return try parseDiff(Array(arguments.dropFirst()))
        case "baseline":
            return try parseBaseline(Array(arguments.dropFirst()))
        case "contact-sheet":
            return try parseContactSheet(Array(arguments.dropFirst()))
        case "mcp":
            return try parseMCP(Array(arguments.dropFirst()))
        default:
            throw CLIError.usage("Unknown command '\(first)'. Run '\(CLIConstants.toolName) --help' for usage.")
        }
    }

    // MARK: - Subcommand Parsers

    private static func parseTargets(_ args: [String]) throws -> CLICommand {
        var json = false
        for arg in args {
            switch arg {
            case "-h", "--help":
                return .help(subcommand: "targets")
            case "--json":
                json = true
            default:
                throw CLIError.usage("Unexpected argument '\(arg)' for 'targets'.")
            }
        }
        return .targets(json: json)
    }

    private static func parseInit(_ args: [String]) throws -> CLICommand {
        var directory: String?
        var name: String?
        var material: MaterialPresetID = .editorialPaper
        var appId: String?
        var force = false
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "init")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if arg == "--force" || arg == "-f" {
                force = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--name":
                    name = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--material":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    material = try parseMaterial(raw)
                case "--app-id":
                    appId = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'init'.")
                }
            } else if directory == nil {
                directory = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'init'.")
            }
        }

        guard let dir = directory, !dir.isEmpty else {
            throw CLIError.usage("Missing required <dir> argument for 'init'.")
        }
        return .initProject(directory: dir, name: name, material: material, appId: appId, force: force, json: json)
    }

    private static func parseImportForeground(_ args: [String]) throws -> CLICommand {
        var inputImage: String?
        var outputPNG: String?
        var canvasSize = IconProject.defaultCanvasSize
        var preferVision = true
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "import-foreground")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if arg == "--no-vision" {
                preferVision = false
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--out", "-o":
                    outputPNG = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--size":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let parsed = Int(raw), parsed > 0, parsed <= IconProject.maxCanvasSize else {
                        throw CLIError.usage("Invalid --size value '\(raw)': expected an integer in 1...\(IconProject.maxCanvasSize).")
                    }
                    canvasSize = parsed
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'import-foreground'.")
                }
            } else if inputImage == nil {
                inputImage = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'import-foreground'.")
            }
        }

        guard let image = inputImage, !image.isEmpty else {
            throw CLIError.usage("Missing required <image> argument for 'import-foreground'.")
        }
        guard let out = outputPNG, !out.isEmpty else {
            throw CLIError.usage("Missing required --out <png> option for 'import-foreground'.")
        }

        return .importForeground(
            inputImage: image,
            outputPNG: out,
            canvasSize: canvasSize,
            preferVision: preferVision,
            json: json
        )
    }

    private static func parseSampleBackground(_ args: [String]) throws -> CLICommand {
        var inputImage: String?
        var outputPNG: String?
        var canvasSize = IconProject.defaultCanvasSize
        var grainStrength = 1.0
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "sample-background")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--out", "-o":
                    outputPNG = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--size":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let parsed = Int(raw), parsed > 0, parsed <= IconProject.maxCanvasSize else {
                        throw CLIError.usage("Invalid --size value '\(raw)': expected an integer in 1...\(IconProject.maxCanvasSize).")
                    }
                    canvasSize = parsed
                case "--grain":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let parsed = Double(raw), parsed.isFinite, parsed >= 0.0 else {
                        throw CLIError.usage("Invalid --grain value '\(raw)': expected a non-negative number.")
                    }
                    grainStrength = parsed
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'sample-background'.")
                }
            } else if inputImage == nil {
                inputImage = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'sample-background'.")
            }
        }

        guard let image = inputImage, !image.isEmpty else {
            throw CLIError.usage("Missing required <image> argument for 'sample-background'.")
        }
        guard let out = outputPNG, !out.isEmpty else {
            throw CLIError.usage("Missing required --out <png> option for 'sample-background'.")
        }

        return .sampleBackground(
            inputImage: image,
            outputPNG: out,
            canvasSize: canvasSize,
            grainStrength: grainStrength,
            json: json
        )
    }

    private static func parseValidate(_ args: [String]) throws -> CLICommand {
        var inputPath: String?
        var json = false

        for arg in args {
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "validate")
            } else if arg == "--json" {
                json = true
            } else if arg.hasPrefix("-") {
                throw CLIError.usage("Unknown option '\(arg)' for 'validate'.")
            } else if inputPath == nil {
                inputPath = arg
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'validate'.")
            }
        }

        guard let path = inputPath, !path.isEmpty else {
            throw CLIError.usage("Missing required <project.json|.icon> argument for 'validate'.")
        }
        return .validate(inputPath: path, json: json)
    }

    private static func parseBuild(_ args: [String]) throws -> CLICommand {
        var inputPath: String?
        var targets: [PlatformTarget]?
        var outputDirectory: String?
        var appId: String?
        var appearances: [IconAppearance] = []
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "build")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--targets", "-t":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    targets = try parseTargetsList(raw)
                case "--out", "-o":
                    outputDirectory = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--app-id":
                    appId = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--appearance", "--appearances":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    for item in try parseAppearancesList(raw) where !appearances.contains(item) {
                        appearances.append(item)
                    }
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'build'.")
                }
            } else if inputPath == nil {
                inputPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'build'.")
            }
        }

        guard let path = inputPath, !path.isEmpty else {
            throw CLIError.usage("Missing required <project.json|.icon> argument for 'build'.")
        }
        guard let out = outputDirectory, !out.isEmpty else {
            throw CLIError.usage("Missing required --out <dir> option for 'build'.")
        }

        return .build(
            inputPath: path,
            targets: targets,
            outputDirectory: out,
            appId: appId,
            appearances: appearances,
            json: json
        )
    }

    // MARK: - v2 Subcommand Parsers

    private static func parseSpec(_ args: [String]) throws -> CLICommand {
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

    private static func parseSpecHarvest(_ args: [String]) throws -> CLICommand {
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

    private static func parseTokens(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "tokens")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "tokens")
        case "validate":
            var inputPath: String?
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "tokens")
                } else if arg == "--json" {
                    json = true
                } else if arg.hasPrefix("-") {
                    throw CLIError.usage("Unknown option '\(arg)' for 'tokens validate'.")
                } else if inputPath == nil {
                    inputPath = arg
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'tokens validate'.")
                }
            }
            guard let path = inputPath, !path.isEmpty else {
                throw CLIError.usage("Missing required <tokens.json> argument for 'tokens validate'.")
            }
            return .tokens(.validate(inputPath: path, json: json))
        case "compile":
            var inputPath: String?
            var ecosystems: [TokenEcosystem]?
            var outDir: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "tokens")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--targets", "-t":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        ecosystems = try parseTokenEcosystemList(raw)
                    case "--out", "-o":
                        outDir = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'tokens compile'.")
                    }
                } else if inputPath == nil {
                    inputPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'tokens compile'.")
                }
            }
            guard let path = inputPath, !path.isEmpty else {
                throw CLIError.usage("Missing required <tokens.json> argument for 'tokens compile'.")
            }
            guard let targets = ecosystems, !targets.isEmpty else {
                throw CLIError.usage("Missing required --targets <csv> option for 'tokens compile'.")
            }
            guard let out = outDir, !out.isEmpty else {
                throw CLIError.usage("Missing required --out <dir> option for 'tokens compile'.")
            }
            return .tokens(.compile(inputPath: path, ecosystems: targets, outputDirectory: out, json: json))
        default:
            throw CLIError.usage("Unknown 'tokens' subcommand '\(sub)'. Valid subcommands: validate, compile.")
        }
    }

    private static func parseSpike(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "spike")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "spike")
        case "init":
            var archetypeRaw: String?
            var targets: [PlatformID]?
            var outDir: String?
            var appName: String?
            var bundleId: String?
            var tokensPath: String?
            var coverPosture: FoldablePaneStrategy?
            var unfoldedPosture: FoldablePaneStrategy?
            var tabletopPosture: FoldablePaneStrategy?
            var dualScreenPosture: FoldablePaneStrategy?
            var json = false

            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "spike")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--targets", "-t":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        targets = try parsePlatformIDList(raw)
                    case "--out", "-o":
                        outDir = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--name":
                        appName = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--app-id":
                        bundleId = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--tokens":
                        tokensPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--cover":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        coverPosture = try parseFoldableStrategy(raw, flag: flag)
                    case "--unfolded":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        unfoldedPosture = try parseFoldableStrategy(raw, flag: flag)
                    case "--tabletop":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        tabletopPosture = try parseFoldableStrategy(raw, flag: flag)
                    case "--dual-screen":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        dualScreenPosture = try parseFoldableStrategy(raw, flag: flag)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'spike init'.")
                    }
                } else if archetypeRaw == nil {
                    archetypeRaw = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'spike init'.")
                }
            }
            guard let raw = archetypeRaw, !raw.isEmpty else {
                throw CLIError.usage("Missing required <archetype> argument for 'spike init'.")
            }
            guard let archetype = UIArchetype(rawValue: raw) else {
                let valid = UIArchetype.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError.usage("Unknown archetype '\(raw)'. Valid archetypes: \(valid).")
            }
            let resolvedOut = outDir ?? "\(raw)-spike"
            return .spike(.initSpike(
                archetype: archetype,
                targets: targets,
                outputDirectory: resolvedOut,
                appName: appName,
                bundleId: bundleId,
                tokensPath: tokensPath,
                coverPosture: coverPosture,
                unfoldedPosture: unfoldedPosture,
                tabletopPosture: tabletopPosture,
                dualScreenPosture: dualScreenPosture,
                json: json
            ))
        case "build":
            var uiIRPath: String?
            var tokensPath: String?
            var targets: [PlatformID]?
            var outDir: String?
            var strictTargets = false
            var json = false

            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "spike")
                } else if arg == "--strict" {
                    strictTargets = true
                    i += 1
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--tokens":
                        tokensPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--targets", "-t":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        targets = try parsePlatformIDList(raw)
                    case "--out", "-o":
                        outDir = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'spike build'.")
                    }
                } else if uiIRPath == nil {
                    uiIRPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'spike build'.")
                }
            }
            guard let path = uiIRPath, !path.isEmpty else {
                throw CLIError.usage("Missing required <faber.ui.json> argument for 'spike build'.")
            }
            return .spike(.buildSpike(
                uiIRPath: path,
                tokensPath: tokensPath,
                targets: targets,
                outputDirectory: outDir,
                strictTargets: strictTargets,
                json: json
            ))
        default:
            throw CLIError.usage("Unknown 'spike' subcommand '\(sub)'. Valid subcommands: init, build.")
        }
    }

    private static func parseGate(_ args: [String]) throws -> CLICommand {
        var targetPath: String?
        var strict = false
        var requireTier2 = false
        var allowlistPath: String?
        var changedOnly = false
        var gitRef = "HEAD"
        var baselinePath: String?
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
            json: json
        )
    }

    private static func parseAudit(_ args: [String]) throws -> CLICommand {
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

    private static func parseAuditDiff(_ args: [String]) throws -> CLICommand {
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

    private static func parseRoutes(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "routes")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "routes")
        case "list":
            var repoPath: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "routes")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'routes list'.")
                    }
                } else if repoPath == nil {
                    repoPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'routes list'.")
                }
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'routes list'.")
            }
            return .routes(.list(repoPath: repo, json: json))

        case "validate":
            var repoPath: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "routes")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'routes validate'.")
                    }
                } else if repoPath == nil {
                    repoPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'routes validate'.")
                }
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'routes validate'.")
            }
            return .routes(.validate(repoPath: repo, json: json))

        case "init":
            var repoPath: String?
            var appName: String?
            var scheme: String?
            var force = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "routes")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--force" || arg == "-f" {
                    force = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--app":
                        appName = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--scheme":
                        scheme = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'routes init'.")
                    }
                } else if repoPath == nil {
                    repoPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'routes init'.")
                }
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'routes init'.")
            }
            return .routes(.initManifest(repoPath: repo, appName: appName, scheme: scheme, force: force, json: json))

        default:
            throw CLIError.usage("Unknown 'routes' subcommand '\(sub)'. Valid subcommands: list, validate, init.")
        }
    }

    private static func parseLive(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "live")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "live")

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

    // MARK: - v4 Visual Diff, Baseline, Contact Sheet & MCP Parsers

    private static func parseDiff(_ args: [String]) throws -> CLICommand {
        var beforePath: String?
        var afterPath: String?
        var outputSheetPath: String?
        var heatmapPath: String?
        var threshold: Double = VisualDiffEngine.defaultThreshold
        var minSSIM: Double = VisualDiffEngine.defaultSSIMThreshold
        var ignoreRegions: [IgnoreRegion] = []
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "diff")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--out", "-o", "--contact-sheet":
                    outputSheetPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--heatmap":
                    heatmapPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--threshold":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                        throw CLIError.usage("Invalid --threshold '\(raw)': expected a float in 0.0...1.0.")
                    }
                    threshold = val
                case "--min-ssim", "--ssim-threshold":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                        throw CLIError.usage("Invalid --min-ssim '\(raw)': expected a float in 0.0...1.0.")
                    }
                    minSSIM = val
                case "--ignore":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    ignoreRegions.append(try IgnoreRegion.parse(raw))
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'diff'.")
                }
            } else if beforePath == nil {
                beforePath = arg
                i += 1
            } else if afterPath == nil {
                afterPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'diff'.")
            }
        }

        guard let before = beforePath, let after = afterPath else {
            throw CLIError.usage("Usage: faber diff <before> <after> [--out <sheet.png>] [--heatmap <heatmap.png>] [--threshold <0.01>] [--min-ssim <0.95>] [--ignore <x,y,w,h>] [--json]")
        }
        return .diff(
            beforePath: before,
            afterPath: after,
            outputSheetPath: outputSheetPath,
            heatmapPath: heatmapPath,
            threshold: threshold,
            minSSIM: minSSIM,
            ignoreRegions: ignoreRegions,
            json: json
        )
    }

    private static func parseBaseline(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "baseline")
        }
        let rest = Array(args.dropFirst())

        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "baseline")

        case "save", "promote":
            var imagePath: String?
            var platform: String?
            var name: String?
            var theme = "light"
            var posture = "default"
            var dirPath: String?
            var scale = 1.0
            var ignoreRegions: [IgnoreRegion] = []
            var json = false

            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "baseline")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        platform = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--name", "--route", "-n":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--theme":
                        theme = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--posture":
                        posture = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--dir", "--baselines-dir":
                        dirPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--scale":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite, val > 0 else {
                            throw CLIError.usage("Invalid --scale '\(raw)': expected a positive number.")
                        }
                        scale = val
                    case "--ignore":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        ignoreRegions.append(try IgnoreRegion.parse(raw))
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'baseline save'.")
                    }
                } else if imagePath == nil {
                    imagePath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'baseline save'.")
                }
            }
            guard let img = imagePath, let plat = platform, let bName = name else {
                throw CLIError.usage("Usage: faber baseline save <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--json]")
            }
            return .baseline(.save(
                imagePath: img,
                platform: plat,
                name: bName,
                theme: theme,
                posture: posture,
                dirPath: dirPath,
                scale: scale,
                ignoreRegions: ignoreRegions,
                json: json
            ))

        case "check", "diff":
            var imagePath: String?
            var platform: String?
            var name: String?
            var theme = "light"
            var posture = "default"
            var dirPath: String?
            var threshold = VisualDiffEngine.defaultThreshold
            var minSSIM = VisualDiffEngine.defaultSSIMThreshold
            var heatmapPath: String?
            var contactSheetPath: String?
            var ignoreRegions: [IgnoreRegion] = []
            var json = false

            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "baseline")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        platform = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--name", "--route", "-n":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--theme":
                        theme = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--posture":
                        posture = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--dir", "--baselines-dir":
                        dirPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--threshold":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                            throw CLIError.usage("Invalid --threshold '\(raw)': expected a float in 0.0...1.0.")
                        }
                        threshold = val
                    case "--min-ssim", "--ssim-threshold":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                            throw CLIError.usage("Invalid --min-ssim '\(raw)': expected a float in 0.0...1.0.")
                        }
                        minSSIM = val
                    case "--heatmap":
                        heatmapPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--out", "-o", "--contact-sheet":
                        contactSheetPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--ignore":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        ignoreRegions.append(try IgnoreRegion.parse(raw))
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'baseline check'.")
                    }
                } else if imagePath == nil {
                    imagePath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'baseline check'.")
                }
            }
            guard let img = imagePath, let plat = platform, let bName = name else {
                throw CLIError.usage("Usage: faber baseline check <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--threshold <0.01>] [--min-ssim <0.95>] [--heatmap <png>] [--out <sheet.png>] [--json]")
            }
            return .baseline(.check(
                imagePath: img,
                platform: plat,
                name: bName,
                theme: theme,
                posture: posture,
                dirPath: dirPath,
                threshold: threshold,
                minSSIM: minSSIM,
                heatmapPath: heatmapPath,
                contactSheetPath: contactSheetPath,
                ignoreRegions: ignoreRegions,
                json: json
            ))

        case "list":
            var platform: String?
            var dirPath: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "baseline")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        platform = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--dir", "--baselines-dir":
                        dirPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'baseline list'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'baseline list'.")
                }
            }
            return .baseline(.list(platform: platform, dirPath: dirPath, json: json))

        default:
            throw CLIError.usage("Unknown 'baseline' subcommand '\(sub)'. Valid subcommands: save, check, list.")
        }
    }

    private static func parseContactSheet(_ args: [String]) throws -> CLICommand {
        var inputs: [ContactSheetInputSpec] = []
        var directoryPath: String?
        var fromLiveState = false
        var outputPath: String?
        var columns: Int?
        var cellWidth = 480
        var cellHeight = 320
        var title: String?
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "contact-sheet")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if arg == "--from-live-state" {
                fromLiveState = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--out", "-o":
                    outputPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--dir", "-d":
                    directoryPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--columns", "--cols", "-c":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Int(raw), val > 0 else {
                        throw CLIError.usage("Invalid --columns '\(raw)': expected a positive integer.")
                    }
                    columns = val
                case "--cell-width":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Int(raw), val >= 160 else {
                        throw CLIError.usage("Invalid --cell-width '\(raw)': expected an integer >= 160.")
                    }
                    cellWidth = val
                case "--cell-height":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Int(raw), val >= 120 else {
                        throw CLIError.usage("Invalid --cell-height '\(raw)': expected an integer >= 120.")
                    }
                    cellHeight = val
                case "--title":
                    title = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'contact-sheet'.")
                }
            } else {
                if let eqIdx = arg.firstIndex(of: "="), eqIdx != arg.startIndex {
                    let lbl = String(arg[..<eqIdx])
                    let path = String(arg[arg.index(after: eqIdx)...])
                    inputs.append(ContactSheetInputSpec(label: lbl, path: path))
                } else {
                    inputs.append(ContactSheetInputSpec(label: nil, path: arg))
                }
                i += 1
            }
        }

        guard let out = outputPath, !out.isEmpty else {
            throw CLIError.usage("Missing required --out <sheet.png> option for 'contact-sheet'.")
        }
        return .contactSheet(
            inputs: inputs,
            directoryPath: directoryPath,
            fromLiveState: fromLiveState,
            outputPath: out,
            columns: columns,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            title: title,
            json: json
        )
    }

    private static func parseMCP(_ args: [String]) throws -> CLICommand {
        for arg in args {
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "mcp")
            }
            throw CLIError.usage("Unexpected argument '\(arg)' for 'mcp'. Run 'faber mcp --help' for usage.")
        }
        return .mcp
    }

    private static func parseVM(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "vm")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "vm")

        case "status":
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'vm status'.")
                }
            }
            return .vm(.status(json: json))

        case "list":
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'vm list'.")
                }
            }
            return .vm(.list(json: json))

        case "setup":
            var platform: LivePlatform?
            var name: String?
            var image: String?
            var cpus: Int?
            var memoryGiB: Int?
            var diskGiB: Int?
            var resolveOnly = false
            var noFetch = false
            var checkpointable = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--resolve-only" || arg == "--dry-run" {
                    resolveOnly = true
                    i += 1
                } else if arg == "--checkpointable" {
                    checkpointable = true
                    i += 1
                } else if arg == "--no-fetch" {
                    noFetch = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--name", "--device":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--image", "--iso":
                        image = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--cpus":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), (1...16).contains(parsed) else {
                            throw CLIError.usage("Invalid --cpus value '\(raw)': expected an integer in 1...16.")
                        }
                        cpus = parsed
                    case "--memory-gib":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), (2...64).contains(parsed) else {
                            throw CLIError.usage("Invalid --memory-gib value '\(raw)': expected an integer in 2...64.")
                        }
                        memoryGiB = parsed
                    case "--disk-gib":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), (16...512).contains(parsed) else {
                            throw CLIError.usage("Invalid --disk-gib value '\(raw)': expected an integer in 16...512.")
                        }
                        diskGiB = parsed
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'vm setup'.")
                    }
                } else if platform == nil {
                    platform = try parseLivePlatform(arg)
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'vm setup'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required platform argument for 'vm setup'.")
            }
            if TargetProvisioner.mobilePlatforms.contains(resolvedPlatform.rawValue) {
                guard cpus == nil, memoryGiB == nil, diskGiB == nil, !checkpointable, !noFetch || image != nil else {
                    throw CLIError.usage("Mobile setup accepts --name, --image, --dry-run and --json.")
                }
                if let image {
                    return .target(.importImage(platform: resolvedPlatform.rawValue, path: image, name: name, dryRun: resolveOnly, json: json))
                }
                return .target(.provision(platform: resolvedPlatform.rawValue, name: name, channel: "stable", fromLan: nil,
                                          dryRun: resolveOnly, json: json))
            }
            _ = try LocalVMManager.validateVMPlatform(resolvedPlatform)
            guard !checkpointable || resolvedPlatform == .linux else {
                throw CLIError.usage("--checkpointable selects the QEMU backend for new Linux guests.")
            }
            return .vm(.setup(
                platform: resolvedPlatform,
                name: name,
                image: image,
                cpus: cpus,
                memoryGiB: memoryGiB,
                diskGiB: diskGiB,
                resolveOnly: resolveOnly,
                noFetch: noFetch,
                checkpointable: checkpointable,
                json: json
            ))

        case "start":
            var platform: LivePlatform?
            var name: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(raw))
                    case "--name", "--device":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'vm start'.")
                    }
                } else if platform == nil {
                    platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(arg))
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'vm start'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required <macos|linux|windows> argument for 'vm start'.")
            }
            return .vm(.start(platform: resolvedPlatform, name: name, json: json))

        case "stop":
            var platform: LivePlatform?
            var name: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(raw))
                    case "--name", "--device":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'vm stop'.")
                    }
                } else if platform == nil {
                    platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(arg))
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'vm stop'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required <macos|linux|windows> argument for 'vm stop'.")
            }
            return .vm(.stop(platform: resolvedPlatform, name: name, json: json))

        default:
            throw CLIError.usage("Unknown 'vm' subcommand '\(sub)'. Valid subcommands: status, list, setup, start, stop.")
        }
    }

    static func parseSSHPort(_ raw: String) throws -> Int {
        guard let parsed = Int(raw), (1...65535).contains(parsed) else {
            throw CLIError.usage("Invalid --port value '\(raw)': expected an integer in 1...65535.")
        }
        return parsed
    }

    static func parseLivePlatform(_ raw: String) throws -> LivePlatform {
        if let parsed = LivePlatform.parse(raw) {
            return parsed
        }
        let valid = LivePlatform.allCases.map(\.rawValue).joined(separator: ", ")
        throw CLIError.usage("Unknown live platform '\(raw)'. Valid platforms: \(valid).")
    }

    static func parseLivePlatformList(_ raw: String) throws -> [LivePlatform] {
        let tokens = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            throw CLIError.usage("Option '--platforms' requires at least one platform.")
        }
        var result: [LivePlatform] = []
        var seen: Set<LivePlatform> = []
        for token in tokens {
            if token == "all" {
                for p in LivePlatform.allCases where seen.insert(p).inserted {
                    result.append(p)
                }
                continue
            }
            let p = try parseLivePlatform(token)
            if seen.insert(p).inserted {
                result.append(p)
            }
        }
        return result
    }

    static func parseLiveTheme(_ raw: String) throws -> LiveTheme {
        if let parsed = LiveTheme.parse(raw) {
            return parsed
        }
        throw CLIError.usage("Unknown theme '\(raw)'. Valid themes: light, dark.")
    }

    static func parseLiveThemeList(_ raw: String) throws -> [LiveTheme] {
        let tokens = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            throw CLIError.usage("Option '--themes' requires at least one theme (light, dark).")
        }
        var result: [LiveTheme] = []
        var seen: Set<LiveTheme> = []
        for token in tokens {
            let t = try parseLiveTheme(token)
            if seen.insert(t).inserted {
                result.append(t)
            }
        }
        return result
    }

    static func parsePosture(_ raw: String) throws -> DevicePosture {
        if let parsed = DevicePosture.parse(raw) {
            return parsed
        }
        let valid = DevicePosture.allCases.map(\.rawValue).joined(separator: ", ")
        throw CLIError.usage("Unknown posture '\(raw)'. Valid postures: \(valid).")
    }

    static func parseAppearancesList(_ raw: String) throws -> [IconAppearance] {
        let tokens = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            throw CLIError.usage("Option '--appearance' requires at least one appearance (light, dark, clear, tinted, all).")
        }
        var result: [IconAppearance] = []
        for token in tokens {
            switch token {
            case "all":
                for app in IconAppearance.allCases where !result.contains(app) {
                    result.append(app)
                }
            case "light", "default", "default-light":
                if !result.contains(.defaultLight) { result.append(.defaultLight) }
            case "dark":
                if !result.contains(.dark) { result.append(.dark) }
            case "clear":
                if !result.contains(.clear) { result.append(.clear) }
            case "tinted":
                if !result.contains(.tinted) { result.append(.tinted) }
            default:
                throw CLIError.usage("Unknown appearance '\(token)'. Valid: light, dark, clear, tinted, all.")
            }
        }
        return result
    }

    static func parseFoldableStrategy(_ raw: String, flag: String) throws -> FoldablePaneStrategy {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let parsed = FoldablePaneStrategy(rawValue: trimmed) {
            return parsed
        }
        let valid = FoldablePaneStrategy.allCases.map(\.rawValue).joined(separator: ", ")
        throw CLIError.usage("Unknown strategy '\(raw)' for '\(flag)'. Valid: \(valid).")
    }

    // MARK: - Helpers

    static func isOrthogonalAudit(_ args: [String]) -> Bool {
        args.contains("--static") || args.contains("--live") || args.contains("--rubric")
            || args.contains { ["--platform", "--bundle", "--inspect-json", "--geometry-json", "--image"].contains(splitFlag($0)?.flag ?? "") }
    }

    static func splitFlag(_ arg: String) -> (flag: String, inlineValue: String?)? {
        guard arg.hasPrefix("-"), arg != "-" else { return nil }
        if let eqIndex = arg.firstIndex(of: "=") {
            let flag = String(arg[..<eqIndex])
            let value = String(arg[arg.index(after: eqIndex)...])
            return (flag, value)
        }
        return (arg, nil)
    }

    static func consumeValue(
        flag: String,
        inlineValue: String?,
        args: [String],
        index: inout Int
    ) throws -> String {
        if let inlineValue {
            index += 1
            guard !inlineValue.isEmpty else {
                throw CLIError.usage("Option '\(flag)' requires a non-empty value.")
            }
            return inlineValue
        }
        guard index + 1 < args.count else {
            throw CLIError.usage("Option '\(flag)' requires a value.")
        }
        let value = args[index + 1]
        guard !value.isEmpty, !(value.hasPrefix("-") && value != "-") else {
            throw CLIError.usage("Option '\(flag)' requires a value (got '\(value)'). Use '\(flag)=<value>' for values starting with '-'.")
        }
        index += 2
        return value
    }

    static func parseMaterial(_ raw: String) throws -> MaterialPresetID {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "editorial", "editorial-paper":
            return .editorialPaper
        case "glass", "liquid-glass", "liquid-glass-ceramic":
            return .liquidGlassCeramic
        case "obsidian":
            return .obsidian
        case "emerald", "emerald-glow":
            return .emeraldGlow
        case "white", "crisp-white":
            return .crispWhite
        default:
            throw CLIError.usage(
                "Unknown material '\(raw)'. Valid values: editorial, glass, obsidian, emerald, white."
            )
        }
    }

    static func parseTargetsList(_ raw: String) throws -> [PlatformTarget] {
        let tokens = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else {
            throw CLIError.usage("Option '--targets' requires at least one target.")
        }

        var result: [PlatformTarget] = []
        var seen: Set<PlatformTarget> = []
        for token in tokens {
            if token == "all" {
                for target in PlatformTarget.allCases where seen.insert(target).inserted {
                    result.append(target)
                }
                continue
            }
            guard let target = PlatformTarget(rawValue: token) else {
                let valid = PlatformTarget.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError.usage("Unknown target '\(token)'. Valid targets: \(valid), all.")
            }
            if seen.insert(target).inserted {
                result.append(target)
            }
        }
        return result
    }

    static func parsePlatformID(_ raw: String) throws -> PlatformID {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let platform = PlatformID(rawValue: normalized) {
            return platform
        }
        if normalized == "harmony" {
            return .harmonyos
        }
        let valid = PlatformID.allCases.map(\.rawValue).joined(separator: ", ")
        throw CLIError.usage("Unknown platform '\(raw)'. Valid platforms: \(valid).")
    }

    static func parsePlatformIDList(_ raw: String) throws -> [PlatformID] {
        let tokens = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            throw CLIError.usage("Option '--targets' requires at least one platform target.")
        }
        var result: [PlatformID] = []
        var seen: Set<PlatformID> = []
        for token in tokens {
            if token == "all" {
                for p in PlatformID.allCases where seen.insert(p).inserted {
                    result.append(p)
                }
                continue
            }
            let platform = try parsePlatformID(token)
            if seen.insert(platform).inserted {
                result.append(platform)
            }
        }
        return result
    }

    static func parseTokenEcosystemList(_ raw: String) throws -> [TokenEcosystem] {
        let tokens = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            throw CLIError.usage("Option '--targets' requires at least one token ecosystem or platform.")
        }
        var result: [TokenEcosystem] = []
        var seen: Set<TokenEcosystem> = []
        for token in tokens {
            if token == "all" {
                for eco in TokenEcosystem.allCases where seen.insert(eco).inserted {
                    result.append(eco)
                }
                continue
            }
            if let eco = TokenEcosystem(rawValue: token) {
                if seen.insert(eco).inserted { result.append(eco) }
                continue
            }
            if token == "gtkcss" || token == "adwaita" || token == "gtk4" {
                if seen.insert(.gtkcss).inserted { result.append(.gtkcss) }
                continue
            }
            if let platform = PlatformID(rawValue: token) ?? (token == "harmony" ? .harmonyos : nil) {
                let eco = platform.primaryTokenEcosystem
                if seen.insert(eco).inserted { result.append(eco) }
                continue
            }
            let validEco = TokenEcosystem.allCases.map(\.rawValue).joined(separator: ", ")
            let validPlat = PlatformID.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.usage(
                "Unknown token target '\(token)'. Valid ecosystems: \(validEco) (or platforms: \(validPlat), all)."
            )
        }
        return result
    }

    static func helpText(for subcommand: String?) -> String {
        if let orthogonal = OrthogonalHelp.text(for: subcommand) {
            return orthogonal
        }
        switch subcommand?.lowercased() {
        case "init":
            return """
            Usage: faber init <dir> [options]

            Creates a starter faber.json project with normalized starter foreground
            and full-bleed background assets in <dir>/Assets/.

            Options:
              --name <appName>          Display name for the icon project
              --material <preset>       Background preset: editorial (default), glass, obsidian, emerald, white
              --app-id <id>             Bundle / application identifier (e.g. com.example.myapp)
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "import-foreground":
            return """
            Usage: faber import-foreground <image> --out <png> [options]

            Extracts the foreground subject (preserving existing transparency, Apple Vision
            foreground instance mask, or deterministic border flood fill) and trims it
            edge-to-edge into a square transparent PNG (default 1024x1024).

            Options:
              -o, --out <png>           Destination PNG path (required)
              --size <px>               Square output size in pixels (default: 1024)
              --no-vision               Skip Apple Vision and use deterministic border flood fill
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "sample-background":
            return """
            Usage: faber sample-background <image> --out <png> [options]

            Samples clean perimeter strips from a reference icon image and synthesizes a
            seamless full-bleed opaque square PNG (default 1024x1024).

            Options:
              -o, --out <png>           Destination PNG path (required)
              --size <px>               Square output size in pixels (default: 1024)
              --grain <strength>        Micro-grain multiplier >= 0.0 (default: 1.0)
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "validate":
            return """
            Usage: faber validate <project.json|.icon> [options]

            Validates schema, layer bounds, path-traversal safety, and asset readability
            for a faber.json project or native Apple .icon bundle.
            Exits 0 when valid, non-zero with diagnostics when invalid.

            Options:
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "build":
            return """
            Usage: faber build <project.json|.icon> --out <dir> [options]

            Compiles a faber.json project or native Apple .icon bundle into
            production icon artifacts for all requested platforms.

            Options:
              -t, --targets <list>      Comma-separated targets: apple,android,windows,linux,harmony,web (or all)
              -o, --out <dir>           Output root directory (required)
              --app-id <id>             Override bundle / application identifier for exported manifests
              --json                    Emit machine-readable JSON receipt
              -h, --help                Show this help text
            """
        case "targets":
            return """
            Usage: faber targets [--json]

            Lists all supported export platform targets.
            """
        case "spec", "harvest":
            return """
            Usage:
              faber spec list [--json]
              faber spec inspect <platform> [--json]
              faber spec check-freshness [--min-macos-sdk <ver>] [--json]
              faber spec status|lock [--project <dir>] [--json]
              faber spec harvest [--source local|upstream|both] [--platform all|<p>] [--check] [--json]
                  [--swiftinterface <file>] [--gir <file>] [--maven <file>] [--mdn-bcd <file>]
                  [--winmd <file>] [--harmony-sdk <file>]
                  [--stacks-dir <dir>] [--lockfile <file>] [--out <file>]
              faber spec refresh [--due] [--force] [--auto-promote-safe] [--observe <citation=sha256>] [--guidelines <dir>] [--state <file>] [--json]

            Inspects the Faber Living Spec Registry (7 platforms), audits local Xcode/SDK
            freshness, or runs the read-only structured SDK Spec Harvester.

            Platforms: macos, ios, android, windows, linux, harmonyos, web
            """
        case "tokens":
            return """
            Usage:
              faber tokens validate <tokens.json> [--json]
              faber tokens compile <tokens.json> --targets <csv> --out <dir> [--json]

            Validates W3C DTCG 2025.10 design tokens (dual WCAG 2.2 AA + APCA Lc contrast,
            CJK+Latin typography leading, concentric radii) and compiles zero-runtime
            design-system token files across all 7 ecosystems (including WinUI 3 XAML
            ThemeDictionaries and GTK4/Libadwaita CSS).

            Targets: swift, css, kotlin, xaml, rust, gtk-css, arkts (or platform names / all)
            """
        case "spike":
            return """
            Usage:
              faber spike init <archetype> [--targets <csv>] [--out <dir>] [--name <appName>] [--app-id <bundleId>] [--tokens <tokens.json>] [--cover <strategy>] [--unfolded <strategy>] [--tabletop <strategy>] [--dual-screen <strategy>] [--json]
              faber spike build <faber.ui.json> [--tokens <tokens.json>] [--targets <csv>] [--out <dir>] [--strict] [--json]

            Scaffolds or compiles standalone zero-Faber-runtime native UI spikes across
            all 7 target platforms (macos, ios, android, windows, linux, harmonyos, web).

            Archetypes: studio.three-pane, list-detail, settings.grouped, utility.menu-bar
            """
        case "gate":
            return """
            Usage: faber gate <spike-dir> [--strict] [--require-tier2] [--allowlist <file>] [--changed-only] [--git-ref <ref>] [--baseline <file>] [--json]

            Runs the 3-tier fail-closed conformance gate (Tier 0 schema & hash-locked
            Generated/DS.* provenance, Tier 1 21-rule AST/structural scar lint, Tier 2 evidence).
            Exits 0 on PASS, 1 on FAIL.
            """
        case "audit":
            return """
            Usage:
              faber audit <spike-dir> --targets <csv> [--remote <host>] [--out <dir>] [--baseline <dir>] [--browser <name>] [--allow-local-headless] [--cells <csv>] [--lima-instance <name>] [--app-cmd <cmd>] [--serial <id>] [--udid <id>] [--bundle-id <id>] [--url <url>] [--windows-transport ssh|winrm] [--json]
              faber audit [source] [--static] [--live] [--rubric] [--platform <os>] [--baseline <file>] [--changed-only] [--strict] [--include-inferred] [--json]
              faber audit --live|--rubric [--bundle <dir> | --inspect-json <file> [--image <png>]] [--platform <os>] [--json]
              faber audit diff <runA> <runB> [--out <contact-sheet-or-dir>] [--threshold <float>] [--json]
              faber audit --assets --path <dir> [--platform macos|ios|windows|android|harmonyos|linux|web] [--json]

            Executes the deterministic 10-phase visual & conformance audit runner for one
            or more targets and emits immutable evidence bundles with canonical verdicts
            (PASS, FAIL, SKIPPED, INFRA_ERROR, REVIEW_REQUIRED), or compares two audit runs.
            """
        case "routes":
            return """
            Usage:
              faber routes init --repo <path> [--app <name>] [--scheme <scheme>] [--force] [--json]
              faber routes list --repo <path> [--json]
              faber routes validate --repo <path> [--json]

            Manages and strictly validates the declarative route & fixture graph at
            <repo>/contracts/faber.routes.json.
            """
        case "vm":
            return """
            Usage:
              faber vm status [--json]
              faber vm list [--json]
              faber vm setup <macos|linux|windows> [--name <vm>] [--image|--iso <oci-or-iso>] [--cpus <n>] [--memory-gib <n>] [--disk-gib <n>] [--resolve-only|--dry-run] [--no-fetch] [--checkpointable] [--json]
              faber vm setup <ios|android|harmony> [--name <id>] [--image <path>] [--dry-run] [--json]
              faber vm start <macos|linux|windows> [--name <vm>] [--json]
              faber vm stop <macos|linux|windows> [--name <vm>] [--json]

            Manages local-first isolated VMs on the current Mac (Tart/VZ for macOS,
            Lima/VZ for Linux, QEMU+HVF/UTM for Windows 11 ARM64 with official
            Microsoft Windows 11 ARM64 ISO auto-fetch).
            """
        case "live":
            return """
            Usage:
              faber live open --repo <path> [--web-base-url <url>] [--bundle-id <id>] [--route <id>] [--theme light|dark] [--fixture <name>] [--posture <state>] [--host <ssh>] [--platforms <csv>] [--allow-host-window] [--json]
              faber live status [--platform <csv>] [--host <ssh>] [--fast] [--no-probe] [--json]
              faber live state [--json]
              faber live errors [--platform <p>] [--limit <n>] [--clear] [--json]
              faber live pins list [--platform <p>] [--json]
              faber live pins add --platform <p> --x <0..1> --y <0..1> [--note <text>] [--route <id>] [--fixture <name>] [--theme light|dark] [--posture <state>] [--json]
              faber live pins clear [--platform <p>] [--json]
              faber live pins export [--platform <p>] [--format json|markdown] [--app <name>] [--out <file>] [--json]
              faber live runners [show|check] [--platform <csv>] [--no-probe] [--json]
              faber live runners init [--force] [--json]
              faber live runners set --platform <p> [--transport local|vm|ssh] [--host <ssh|local>] [--vm <name>] [--device <id>] [--enabled true|false] [--notes <text>] [--json]
              faber live start --platform <p> [--device <id>] [--posture phone|folded|half-open|unfolded|tablet|desktop] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--base-url <url>] [--allow-host-window] [--json]
              faber live stop --platform <p> [--session <id>] [--host <ssh>] [--json]
              faber live install <app-path> --platform <p> [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--json]
              faber live route <route-id> --repo <path> --platform <p> [--theme light|dark] [--fixture <name>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live tap --platform <p> (--x <n> --y <n> | --target <id>) [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live type <text> --platform <p> [--target <id>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live key <key-name> --platform <p> [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live swipe --platform <p> --x1 <n> --y1 <n> --x2 <n> --y2 <n> [--duration-ms <ms>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live wait <ms> --platform <p> [--device <id>] [--host <ssh>] [--json]
              faber live posture <state> --platform <p> [--device <id>] [--host <ssh>] [--json]
              faber live capture <route-id|all> --repo <path> --platforms <csv> [--themes light,dark] [--fixture <name>] --out <dir> [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--settle-ms <ms>] [--allow-host-window] [--verify] [--json]
              faber live snapshot --platform <p> --out <png> [--url <url>] [--repo <path>] [--device <id>] [--theme light|dark] [--wayland-display <name>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--allow-host-window] [--verify] [--json]
              faber live ax-tree --platform <p> [--process <name>|--bundle-id <name>] [--title <substr>] [--max-depth <n>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live flow <flow-id> --repo <path> --platform <p> --out <dir> [--theme light|dark] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--settle-ms <ms>] [--allow-host-window] [--verify] [--json]
              faber live diff <before> <after> [--out <contact-sheet.png>] [--threshold <float>] [--json]

            Platforms: web, ios, android, linux, macos, harmony, windows
            """
        case "diff":
            return """
            Usage:
              faber diff <before> <after> [--out <sheet.png>] [--heatmap <heatmap.png>] [--threshold <0.01>] [--min-ssim <0.95>] [--ignore <x,y,w,h>] [--json]

            Compares two PNG screenshots (or directories) using perceptual SSIM, pixel diff ratio,
            and 64-bit dHash distance, with optional standalone heatmap and 3-panel contact sheet.
            Exits 0 on PASS, 1 on FAIL.
            """
        case "baseline":
            return """
            Usage:
              faber baseline save <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--scale <d>] [--ignore <x,y,w,h>] [--json]
              faber baseline check <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--threshold <0.01>] [--min-ssim <0.95>] [--heatmap <png>] [--out <sheet.png>] [--ignore <x,y,w,h>] [--json]
              faber baseline list [--platform <p>] [--dir <root>] [--json]

            Manages canonical multi-platform visual baselines and runs perceptual SSIM regression checks.
            """
        case "contact-sheet":
            return """
            Usage:
              faber contact-sheet [<label=path.png>...] [--dir <dir>] [--from-live-state] --out <sheet.png> [--columns <n>] [--cell-width <px>] [--cell-height <px>] [--title <text>] [--json]
              faber live grid ... (alias)

            Composites multi-platform screenshots into a labeled grid contact sheet PNG.
            """
        case "mcp":
            return """
            Usage:
              faber mcp

            Starts a stdio JSON-RPC 2.0 Model Context Protocol (MCP) server exposing Faber's
            live runtime, perceptual SSIM diff, canonical baseline, and contact-sheet tools.
            """
        case "hig-immunity":
            return """
            Usage:
              faber hig brief --platform <os> --surface <id>[,<id>] [--guidelines <dir>] [--stacks <dir>] [--json]
              faber hig learn --id <scar> --inbox <dir> [--platform <os>] [--tier assets|static] [--bad <path>] [--good <path>] [--clean <path>] [--json]
              faber hig promote --id <scar> --inbox <dir> [--apply --rules <file>] [--json]

            Renders a surface contract card of at most 40 lines, records a scar, and
            promotes it only after the Stage B gate. --apply writes the caller-supplied
            rules file. Pinned guideline packs stay unchanged.
            """
        default:
            let targets = PlatformTarget.allCases.map(\.rawValue).joined(separator: ",")
            return """
            faber \(CLIConstants.version) — Unified Icon Smith & v2 Native UI Spike Compiler
            Icon Targets: \(targets)

            Icon Smith (v1) Commands:
              faber init <dir> [--name <appName>] [--material editorial|glass|obsidian|emerald|white] [--app-id <id>] [--json]
              faber import-foreground <image> --out <png> [--size <px>] [--no-vision] [--json]
              faber sample-background <image> --out <png> [--size <px>] [--grain <strength>] [--json]
              faber validate <project.json|.icon> [--json]
              faber build <project.json|.icon> [--targets apple,android,windows,linux,harmony,web] --out <dir> [--app-id <id>] [--appearance light|dark|clear|tinted|all] [--json]
              faber targets [--json]

            Native UI Spike Compiler (v2) Commands:
              faber spec list | inspect <platform> | check-freshness | harvest | refresh [--json]
              faber tokens validate <tokens.json> [--json]
              faber tokens compile <tokens.json> --targets <csv> --out <dir> [--json]
              faber spike init <archetype> [--targets <csv>] [--out <dir>] [--tokens <tokens.json>] [--json]
              faber spike build <faber.ui.json> [--tokens <tokens.json>] [--targets <csv>] [--out <dir>] [--strict] [--json]
              faber gate <spike-dir> [--strict] [--require-tier2] [--changed-only] [--baseline <file>] [--json]
              faber audit <spike-dir> --targets <csv> [--remote <host>] [--out <dir>] [--allow-local-headless] [--json]
              faber audit --assets --path <dir> [--platform <os>] [--json]

            Live OS & Route Engine (v3) Commands:
              faber routes init | list | validate --repo <path> [--json]
              faber vm status | list | setup <macos|linux|windows|ios|android|harmony> | start | stop [--json]
              faber live status [--platform <csv>] [--host <ssh>] [--fast] [--no-probe] [--json]
              faber live state [--json]
              faber live errors [--platform <p>] [--limit <n>] [--clear] [--json]
              faber live pins list | add | clear | export [--json]
              faber live runners [init|set|check] [--json]
              faber live start | stop | install <app> --platform <p> [--device <id>] [--posture <state>] [--host <ssh>] [--json]
              faber live route <route-id> --repo <path> --platform <p> [--theme light|dark] [--fixture <name>] [--json]
              faber live tap | type | key | swipe | wait | posture --platform <p> ... [--json]
              faber live capture <route-id|all> --repo <path> --platforms <csv> --out <dir> [--json]
              faber live snapshot --platform <p> --out <png> [--device <id>] [--wayland-display <name>] [--json]
              faber live flow <flow-id> --repo <path> --platform <p> --out <dir> [--json]
              faber live diff <before> <after> [--out <contact-sheet.png>] [--threshold <float>] [--json]
              faber live grid [<label=path.png>...] [--dir <dir>] [--from-live-state] --out <sheet.png> [--json]

            Autonomous Verification & Agent (v4) Commands:
              faber diff <before> <after> [--out <sheet.png>] [--heatmap <heatmap.png>] [--threshold <0.01>] [--min-ssim <0.95>] [--ignore <x,y,w,h>] [--json]
              faber baseline save | check | list [--platform <p>] [--name <n>] [--dir <root>] [--json]
              faber contact-sheet [<label=path.png>...] [--dir <dir>] [--from-live-state] --out <sheet.png> [--columns <n>] [--title <text>] [--json]
              faber mcp                 Start stdio JSON-RPC 2.0 MCP server (12 orthogonal tools)

            Operate Runtime (v1) Commands:
              faber doctor [--platform all|<p>] [--deep] [--fix] [--json]
              faber target list|up|down|set|snapshot|restore|suspend|resume [--id <target>] [--url <url>] [--json]
              faber app build|install|launch|kill|seed|route [--target <id>] [--manifest <faber.yaml>] [--json]
              faber inspect --target <id> [--som] [--logs] [--after <seq>] [--depth <n>] [--json]
              faber act --target <id> <tap|type|key|swipe|scroll|back|wait> [--ref @eN] [--expect-route <r>] [--then-inspect] [--json]
              faber matrix [--manifest <faber.yaml>] [--scenarios <csv>] [--targets <csv>] [--json]
              faber hig list|rule <id>|crosswalk <pattern>|search <q>|brief|learn|promote [--json]
              faber pins list|add|verify|resolve|export [--format agent-brief|json|markdown] [--json]
              faber daemon status|start|stop [--json]

            Global Options:
              -h, --help                Show help for faber or a subcommand
              -v, --version             Print version
            """
        }
    }
}
