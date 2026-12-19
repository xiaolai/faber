import FaberRust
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
        var hasPositionalArg = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "init")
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
        if hasRepoOnlyFlag || !hasPositionalArg {
            return try parseRepoInit(args)
        }
        // Preserve legacy positional `faber init <dir>` (including `--json` / `--force`) for Icon Smith callers.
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
                    guard let parsed = Int(raw), faber_icon_layer_v1(1, 1, Int64(parsed), false).error == 0 else {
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

extension CLIRunner {
    private struct Edit: Decodable {
        enum Operation: String, Decodable { case transform, reset, delete, move }
        let op: Operation
        let id: UUID
        let destination: Int?
        let scale, offsetX, offsetY, rotationDegrees, opacity: Double?
    }

    /// A deterministic JSON filter. Loading assets is unnecessary for document-only edits.
    static func runIconEdit(path: String, operation: String) throws -> CLIOutput {
        let decoder = JSONDecoder()
        guard let edit = try? decoder.decode(Edit.self, from: Data(operation.utf8)) else {
            throw CLIError.usage("Invalid icon edit. See 'faber icon-edit --help'.")
        }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let bytes = try SafeFileIO.readRegularFile(relativePath: file.lastPathComponent, under: file.deletingLastPathComponent())
        var project = try decoder.decode(IconProject.self, from: bytes)
        let op: UInt8 = switch edit.op {
        case .transform: 1
        case .reset: 2
        case .delete: 3
        case .move: 4
        }
        let layers = project.foregroundLayers
        var rows = layers.enumerated().map { i, layer in
            FaberEditRow(id: layer.id.uuid, values: (layer.scale, layer.offsetX, layer.offsetY,
                         layer.rotationDegrees, layer.opacity), slot: i)
        }
        let fields = [edit.scale, edit.offsetX, edit.offsetY, edit.rotationDegrees, edit.opacity]
        let mask = fields.enumerated().reduce(UInt8(0)) { bits, pair in
            pair.element == nil ? bits : bits | (1 << pair.offset)
        }
        let request = FaberEditRow(id: edit.id.uuid,
            values: (edit.scale ?? 0, edit.offsetX ?? 0, edit.offsetY ?? 0,
                     edit.rotationDegrees ?? 0, edit.opacity ?? 0), slot: 0)
        let gap = edit.destination.flatMap { UInt64(exactly: $0) } ?? .max
        switch faber_icon_command_v1(&rows, layers.count, op, gap, mask, request) {
        case 0: break
        case 1: throw CLIError.validationFailed(["Unknown layer ID."])
        case 2: throw CLIError.usage("Transform requires at least one transform field.")
        case 3: throw CLIError.usage("Move requires a valid destination.")
        case 5: throw CLIError.validationFailed(["Invalid layer transform."])
        default: throw CLIError.validationFailed(["Cannot apply layer edit."])
        }
        project.foregroundLayers = rows.compactMap { row in
            guard row.slot != layers.count else { return nil }
            var layer = layers[row.slot]
            (layer.scale, layer.offsetX, layer.offsetY, layer.rotationDegrees, layer.opacity) = rows[row.slot].values
            return layer
        }
        let issues = project.validate()
        guard issues.isEmpty else { throw CLIError.validationFailed(issues) }
        return CLIOutput(stdout: try encodeJSON(project) + "\n", stderr: "", exitCode: 0)
    }
}
