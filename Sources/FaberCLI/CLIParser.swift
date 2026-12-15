import Foundation
import FaberCore

enum CLIConstants {
    static let version = "0.1.0"
    static let toolName = "faber"
}

enum CLIError: Error, LocalizedError, Equatable {
    case usage(String)
    case runtime(String)
    case validationFailed([String])

    var exitCode: Int32 {
        switch self {
        case .usage: return 2
        case .runtime, .validationFailed: return 1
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
        json: Bool
    )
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
            json: json
        )
    }

    // MARK: - Helpers

    private static func splitFlag(_ arg: String) -> (flag: String, inlineValue: String?)? {
        guard arg.hasPrefix("-"), arg != "-" else { return nil }
        if let eqIndex = arg.firstIndex(of: "=") {
            let flag = String(arg[..<eqIndex])
            let value = String(arg[arg.index(after: eqIndex)...])
            return (flag, value)
        }
        return (arg, nil)
    }

    private static func consumeValue(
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

    static func helpText(for subcommand: String?) -> String {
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
        default:
            let targets = PlatformTarget.allCases.map(\.rawValue).joined(separator: ",")
            return """
            faber \(CLIConstants.version) — Universal All-Platform Icon Factory (Faber - an icon smith)
            Targets: \(targets)

            Usage:
              faber init <dir> [--name <appName>] [--material editorial|glass|obsidian|emerald|white] [--app-id <id>] [--json]
              faber import-foreground <image> --out <png> [--size <px>] [--no-vision] [--json]
              faber sample-background <image> --out <png> [--size <px>] [--grain <strength>] [--json]
              faber validate <project.json|.icon> [--json]
              faber build <project.json|.icon> [--targets apple,android,windows,linux,harmony,web] --out <dir> [--app-id <id>] [--json]
              faber targets [--json]

            Global Options:
              -h, --help                Show help for faber or a subcommand
              -v, --version             Print version
            """
        }
    }
}
