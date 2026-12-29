import FaberCore
import FaberIconCore
import FaberProtocol
import FaberRust
import Foundation

/// Thin CLI forwarding adapter mounting `FaberPluginIconStudio`'s commands into `FaberCLI`.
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
        if args.contains("-h") || args.contains("--help") {
            return .help(subcommand: "init")
        }
        if containsShellInitFlag(args) {
            return try parseShellInit(args)
        }
        switch IconStudioCLI.classifyInitRoute(args) {
        case .iconProject: return try parseIconProjectInit(args)
        case .repoInit: return try parseRepoInit(args)
        case .conflict:
            throw CLIError.usage("Cannot combine icon-project options (--name/--material/--app-id) with repo-init options (--dir/--write).")
        }
    }

    private static func containsShellInitFlag(_ args: [String]) -> Bool {
        let valueTakingFlags: Set<String> = ["--name", "--material", "--app-id", "--dir", "--archetype", "--platform"]
        var i = 0
        while i < args.count {
            let arg = args[i]
            if let (flag, inlineValue) = splitFlag(arg) {
                if flag == "--archetype" || flag == "--with-shell" {
                    return true
                }
                if valueTakingFlags.contains(flag), inlineValue == nil {
                    i += 2
                } else {
                    i += 1
                }
            } else {
                i += 1
            }
        }
        return false
    }

    private static func parseShellInit(_ args: [String]) throws -> CLICommand {
        var dirFlagValue: String?
        var positionalDir: String?
        var archetype: GoldenShellArchetype?
        var platforms: [FaberPlatform] = []
        var name: String?
        var appId: String?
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
            } else if arg == "--with-shell" {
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
                case "--archetype":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let parsed = GoldenShellArchetype(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
                        let valid = GoldenShellArchetype.allCases.map(\.rawValue).joined(separator: ", ")
                        throw CLIError.usage("Unknown archetype '\(raw)'. Valid archetypes: \(valid).")
                    }
                    archetype = parsed
                case "--platform":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    let parsed = try faberPlatform(raw.trimmingCharacters(in: .whitespacesAndNewlines))
                    platforms.append(parsed)
                case "--name":
                    name = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--app-id":
                    appId = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--material":
                    throw CLIError.usage("Cannot combine icon-only option '--material' with '--archetype' or '--with-shell'.")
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

        return .initShell(
            directory: dirFlagValue ?? positionalDir,
            archetype: archetype,
            platforms: platforms,
            name: name,
            appId: appId,
            write: write,
            force: force,
            json: json
        )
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
                    guard let parsed = Int(raw), faber_icon_layer_v1(1, 1, Int64(parsed), false).error == 0 else {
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
        return .importForeground(inputImage: image, outputPNG: out, canvasSize: canvasSize, preferVision: preferVision, json: json)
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
                    guard let parsed = Int(raw), faber_icon_layer_v1(1, 1, Int64(parsed), false).error == 0 else {
                        throw CLIError.usage("Invalid --size value '\(raw)': expected an integer in 1...\(IconProject.maxCanvasSize).")
                    }
                    canvasSize = parsed
                case "--grain":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let parsed = Double(raw), faber_icon_strength_v1(parsed) else {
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
        return .sampleBackground(inputImage: image, outputPNG: out, canvasSize: canvasSize, grainStrength: grainStrength, json: json)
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
        return .build(inputPath: path, targets: targets, outputDirectory: out, appId: appId, appearances: appearances, json: json)
    }

    static func parseIconEdit(_ args: [String]) throws -> CLICommand {
        var positional: [String] = []
        var write = false
        var preview = false
        var expectedBaseDigest: String?
        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "-h", "--help":
                return .help(subcommand: "icon-edit")
            case "--json":
                i += 1
            case "--preview":
                preview = true
                i += 1
            case "--write", "--in-place":
                write = true
                i += 1
            default:
                if let (flag, inlineValue) = splitFlag(arg), flag == "--expected-digest" {
                    expectedBaseDigest = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                } else if arg.hasPrefix("-") {
                    throw CLIError.usage("Unknown option '\(arg)' for 'icon-edit'.")
                } else {
                    positional.append(arg)
                    i += 1
                }
            }
        }
        guard positional.count == 2 else {
            throw CLIError.usage("Expected icon-edit <project.json|.icon> <operation-json> [--preview] [--expected-digest <sha>] [--write|--in-place] [--json]")
        }
        guard !(preview && write) else {
            throw CLIError.usage("Cannot combine --preview with --write/--in-place.")
        }
        return .iconEdit(path: positional[0], operation: positional[1], write: write, preview: preview, expectedBaseDigest: expectedBaseDigest)
    }

    static func parseIconDiscover(_ args: [String]) throws -> CLICommand {
        var directory: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "icon-discover")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg), flag == "--dir" {
                directory = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
            } else if arg.hasPrefix("-") {
                throw CLIError.usage("Unknown option '\(arg)' for 'icon-discover'.")
            } else if directory == nil {
                directory = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'icon-discover'.")
            }
        }
        return .iconDiscover(directory: directory ?? FileManager.default.currentDirectoryPath, json: json)
    }

    static func parseIconCompare(_ args: [String]) throws -> CLICommand {
        guard let first = args.first else {
            return .iconCompare(action: "list", args: [], statePath: nil, json: false)
        }
        if first == "-h" || first == "--help" {
            return .help(subcommand: "icon-compare")
        }
        let action = first
        var positional: [String] = []
        var statePath: String?
        var json = false
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "icon-compare")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg), flag == "--state" {
                statePath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
            } else {
                positional.append(arg)
                i += 1
            }
        }
        return .iconCompare(action: action, args: positional, statePath: statePath, json: json)
    }
}

extension CLIRunner {
    static func runIconEdit(
        path: String,
        operation: String,
        write: Bool = false,
        preview: Bool = false,
        expectedBaseDigest: String? = nil
    ) throws -> CLIOutput {
        do {
            let out = try IconStudioCLI.runIconEdit(
                path: path,
                operation: operation,
                write: write,
                expectedBaseDigest: expectedBaseDigest,
                previewEnvelope: preview
            )
            return CLIOutput(stdout: out.stdout, stderr: out.stderr, exitCode: out.exitCode)
        } catch let err as IconStudioEditError {
            switch err {
            case .usage(let msg): throw CLIError.usage(msg)
            case .validationFailed(let issues): throw CLIError.validationFailed(issues)
            case .conflict(let msg), .notFound(let msg): throw CLIError.validationFailed([msg])
            }
        }
    }

    static func runIconDiscover(directory: String, json: Bool) throws -> CLIOutput {
        do {
            let out = try IconStudioCLI.runIconDiscover(directory: directory, json: json)
            return CLIOutput(stdout: out.stdout, stderr: out.stderr, exitCode: out.exitCode)
        } catch let err as IconStudioEditError {
            switch err {
            case .usage(let msg): throw CLIError.usage(msg)
            case .validationFailed(let issues): throw CLIError.validationFailed(issues)
            case .conflict(let msg), .notFound(let msg): throw CLIError.validationFailed([msg])
            }
        }
    }

    static func runIconCompare(action: String, args: [String], statePath: String?, json: Bool) throws -> CLIOutput {
        do {
            let out = try IconStudioCLI.runIconCompare(action: action, args: args, statePath: statePath, json: json)
            return CLIOutput(stdout: out.stdout, stderr: out.stderr, exitCode: out.exitCode)
        } catch let err as IconStudioEditError {
            switch err {
            case .usage(let msg): throw CLIError.usage(msg)
            case .validationFailed(let issues): throw CLIError.validationFailed(issues)
            case .conflict(let msg), .notFound(let msg): throw CLIError.validationFailed([msg])
            }
        }
    }
}
