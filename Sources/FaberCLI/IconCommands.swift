import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

extension CLIParser {
    static func parseTargets(_ args: [String]) throws -> CLICommand {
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

    static func parseInit(_ args: [String]) throws -> CLICommand {
        let iconFlags: Set<String> = ["--name", "--material", "--app-id"]
        let repoOnlyFlags: Set<String> = ["--dir", "--write"]
        let valueTakingFlags: Set<String> = ["--name", "--material", "--app-id", "--dir"]

        var hasIconFlag = false
        var hasRepoOnlyFlag = false
        var hasJSONFlag = false
        var hasPositionalArg = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "init")
            } else if arg == "--json" {
                hasJSONFlag = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                if iconFlags.contains(flag) { hasIconFlag = true }
                if repoOnlyFlags.contains(flag) { hasRepoOnlyFlag = true }
                if valueTakingFlags.contains(flag), inlineValue == nil {
                    i += 2
                } else {
                    i += 1
                }
            } else {
                hasPositionalArg = true
                i += 1
            }
        }

        if hasIconFlag && hasRepoOnlyFlag {
            throw CLIError.usage("Cannot combine icon-project options (--name/--material/--app-id) with repo-init options (--dir/--write).")
        }

        if hasIconFlag {
            return try parseIconProjectInit(args)
        }
        if hasRepoOnlyFlag || !hasPositionalArg || hasJSONFlag {
            return try parseRepoInit(args)
        }
        // Preserve legacy positional `faber init <dir>` (and `faber init <dir> --force`) for Icon Smith callers.
        return try parseIconProjectInit(args)
    }

    private static func parseRepoInit(_ args: [String]) throws -> CLICommand {
        var dirFlagValue: String?
        var positionalDir: String?
        var write = false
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
            } else if arg == "--write" {
                write = true
                i += 1
            } else if arg == "--force" || arg == "-f" {
                force = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--dir":
                    let value = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw CLIError.usage("Option '--dir' requires a non-blank directory path.")
                    }
                    dirFlagValue = value
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'init'.")
                }
            } else if positionalDir == nil {
                guard !arg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CLIError.usage("Directory argument for 'init' must not be blank.")
                }
                positionalDir = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'init'.")
            }
        }

        if dirFlagValue != nil && positionalDir != nil {
            throw CLIError.usage("Cannot specify both '--dir' and a positional directory for 'init'.")
        }

        return .initRepo(directory: dirFlagValue ?? positionalDir, write: write, force: force, json: json)
    }

    private static func parseIconProjectInit(_ args: [String]) throws -> CLICommand {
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

    static func parseImportForeground(_ args: [String]) throws -> CLICommand {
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

    static func parseSampleBackground(_ args: [String]) throws -> CLICommand {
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

    static func parseValidate(_ args: [String]) throws -> CLICommand {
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

    static func parseBuild(_ args: [String]) throws -> CLICommand {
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

}
