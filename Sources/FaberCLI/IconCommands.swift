import Darwin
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

        switch faber_icon_init_route_v1(hasIconFlag, hasRepoOnlyFlag, hasPositionalArg) {
        case 1: return try parseIconProjectInit(args)
        case 2: return try parseRepoInit(args)
        default:
            throw CLIError.usage("Cannot combine icon-project options (--name/--material/--app-id) with repo-init options (--dir/--write).")
        }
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
        enum Operation: String, Decodable {
            case transform, reset, delete, move
            case backgroundTexture = "background-texture"
        }
        let op: Operation
        let id: UUID?
        let destination: Int?
        let scale, offsetX, offsetY, rotationDegrees, opacity: Double?
        let enabled: Bool?
        let kind: BackgroundTextureKind?
        let intensity: Double?
        let assetPath: String?
        let seed: UInt64?
        let appearance: IconAppearance?
        let platform: String?
        let resetPlatform: Bool?
    }

    /// A deterministic JSON filter. When `write` is true, atomically replaces the target file
    /// while preserving original POSIX permissions and refusing symlinks.
    static func runIconEdit(path: String, operation: String, write: Bool = false) throws -> CLIOutput {
        let decoder = JSONDecoder()
        guard let edit = try? decoder.decode(Edit.self, from: Data(operation.utf8)) else {
            throw CLIError.usage("Invalid icon edit. See 'faber icon-edit --help'.")
        }
        let rawURL = URL(fileURLWithPath: path)
        guard !path.isEmpty, !path.utf8.contains(0) else {
            throw SafeFileIOError.unsafePath(path)
        }
        let parentPath = rawURL.deletingLastPathComponent().path
        let leafName = rawURL.lastPathComponent
        guard let resolvedParentPtr = realpath(parentPath, nil) else {
            throw SafeFileIOError.ioFailed("Cannot resolve parent directory '\(parentPath)': \(String(cString: strerror(errno)))")
        }
        defer { free(resolvedParentPtr) }
        let resolvedParentURL = URL(fileURLWithPath: String(cString: resolvedParentPtr), isDirectory: true)
        let bytes = try SafeFileIO.readRegularFile(relativePath: leafName, under: resolvedParentURL)
        var fileMode: mode_t = 0o644
        if write {
            var st = stat()
            let targetPath = resolvedParentURL.appendingPathComponent(leafName).path
            guard lstat(targetPath, &st) == 0 else {
                throw SafeFileIOError.ioFailed("Cannot stat '\(path)': \(String(cString: strerror(errno)))")
            }
            guard (st.st_mode & S_IFMT) != S_IFLNK else {
                throw SafeFileIOError.symlinkDisallowed(path)
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw SafeFileIOError.notRegularFile(path)
            }
            fileMode = st.st_mode & 0o777
        }
        var project = try decoder.decode(IconProject.self, from: bytes)
        if edit.op == .backgroundTexture {
            guard let enabled = edit.enabled else {
                throw CLIError.usage("background-texture requires boolean 'enabled'.")
            }
            if !enabled {
                if let appearance = edit.appearance {
                    var map = project.appearanceBackgroundTextures ?? [:]
                    map.removeValue(forKey: appearance)
                    project.appearanceBackgroundTextures = map.isEmpty ? nil : map
                } else {
                    project.backgroundTexture = nil
                }
            } else {
                let existing = edit.appearance.flatMap { project.appearanceBackgroundTextures?[$0] } ?? project.backgroundTexture
                guard let resolvedKind = edit.kind ?? existing?.kind else {
                    throw CLIError.usage("background-texture with enabled=true requires 'kind'.")
                }
                let resolvedIntensity = edit.intensity ?? existing?.intensity ?? BackgroundTextureSpec.defaultIntensity
                let resolvedAssetPath = edit.assetPath ?? (resolvedKind == .customImage ? existing?.assetPath : nil)
                let resolvedSeed = edit.seed ?? existing?.seed
                let spec = BackgroundTextureSpec(
                    kind: resolvedKind,
                    intensity: resolvedIntensity,
                    assetPath: resolvedAssetPath,
                    seed: resolvedSeed
                )
                if let appearance = edit.appearance {
                    var map = project.appearanceBackgroundTextures ?? [:]
                    map[appearance] = spec
                    project.appearanceBackgroundTextures = map
                } else {
                    project.backgroundTexture = spec
                }
            }
        } else {
            guard let targetID = edit.id else {
                throw CLIError.usage("Layer operation '\(edit.op.rawValue)' requires 'id'.")
            }
            if let rawPlatform = edit.platform {
                guard let platform = PlatformTarget(rawValue: rawPlatform) else {
                    throw CLIError.usage("Unknown platform '\(rawPlatform)'. Expected one of: \(PlatformTarget.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                guard edit.op == .transform || edit.op == .reset else {
                    throw CLIError.usage("'platform' is only supported for 'transform' and 'reset' operations.")
                }
                if edit.rotationDegrees != nil || edit.opacity != nil {
                    throw CLIError.usage("Only 'scale', 'offsetX', and 'offsetY' can be overridden per platform (not rotationDegrees or opacity).")
                }
                guard let idx = project.foregroundLayers.firstIndex(where: { $0.id == targetID }) else {
                    throw CLIError.validationFailed(["Unknown layer ID."])
                }
                if edit.op == .reset || edit.resetPlatform == true {
                    project.foregroundLayers[idx].setPlatformTransform(nil, for: platform)
                } else {
                    guard edit.scale != nil || edit.offsetX != nil || edit.offsetY != nil else {
                        throw CLIError.usage("Per-platform transform requires at least one of scale, offsetX, offsetY, or resetPlatform: true.")
                    }
                    var ov = project.foregroundLayers[idx].platformTransforms?[platform] ?? LayerTransformOverride()
                    if let scale = edit.scale {
                        guard scale.isFinite, ForegroundLayer.validScaleRange.contains(scale) else {
                            throw CLIError.validationFailed(["Per-platform scale (\(scale)) must be in \(ForegroundLayer.validScaleRange)."])
                        }
                        ov.scale = scale
                    }
                    if let offsetX = edit.offsetX {
                        guard offsetX.isFinite else {
                            throw CLIError.validationFailed(["Per-platform offsetX must be finite."])
                        }
                        ov.offsetX = offsetX
                    }
                    if let offsetY = edit.offsetY {
                        guard offsetY.isFinite else {
                            throw CLIError.validationFailed(["Per-platform offsetY must be finite."])
                        }
                        ov.offsetY = offsetY
                    }
                    project.foregroundLayers[idx].setPlatformTransform(ov, for: platform)
                }
            } else {
                let op: UInt8 = switch edit.op {
                case .transform: 1
                case .reset: 2
                case .delete: 3
                case .move: 4
                case .backgroundTexture: 0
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
                let request = FaberEditRow(id: targetID.uuid,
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
            }
        }
        let issues = project.validate()
        guard issues.isEmpty else { throw CLIError.validationFailed(issues) }
        let encoded = try encodeJSON(project) + "\n"
        if write {
            let targetURL = resolvedParentURL.appendingPathComponent(leafName)
            try SafeFileIO.writeRegularFileAtomically(Data(encoded.utf8), to: targetURL, mode: fileMode)
        }
        return CLIOutput(stdout: encoded, stderr: "", exitCode: 0)
    }

    static func runIconCompare(
        action: String,
        args: [String],
        statePath: String?,
        json: Bool
    ) throws -> CLIOutput {
        let stateURL = statePath.map { URL(fileURLWithPath: $0).standardizedFileURL }
            ?? IconComparisonBoard.defaultStateURL
        func edit(_ body: (inout IconCompareBoardState) throws -> Void) throws -> IconCompareBoardState {
            try IconComparisonBoard.update(at: stateURL, change: body)
        }
        let state: IconCompareBoardState
        switch action {
        case "list" where args.isEmpty:
            state = try IconComparisonBoard.loadState(from: stateURL)
        case "add" where !args.isEmpty && args.allSatisfy({ !$0.isEmpty }):
            let urls = args.map { URL(fileURLWithPath: $0).standardizedFileURL }
            state = try edit { board in
                guard !IconComparisonBoard.addFiles(urls, to: &board).isEmpty else {
                    throw CLIError.validationFailed(["No readable icon files could be added."])
                }
            }
        case "snapshot" where (1...2).contains(args.count) && !args[0].isEmpty:
            let url = URL(fileURLWithPath: args[0]).standardizedFileURL
            guard let image = IconComparisonBoard.decodeImage(from: url) else {
                throw CLIError.validationFailed(["Could not decode snapshot source: \(args[0])"])
            }
            let label = args.count == 2 ? args[1] : url.deletingPathExtension().lastPathComponent
            state = try edit { board in
                _ = try IconComparisonBoard.snapshot(image, title: label, at: stateURL, in: &board)
            }
        case "move":
            guard args.count == 2, let id = UUID(uuidString: args[0]), let delta = Int(args[1]) else {
                throw CLIError.usage("Expected 'faber icon-compare move <uuid> <delta>'")
            }
            state = try edit { board in
                guard IconComparisonBoard.move(id, by: delta, in: &board) else {
                    throw CLIError.validationFailed(["Unknown comparison item ID: \(args[0])"])
                }
            }
        case "select" where args.count == 1 && args[0].lowercased() == "none":
            state = try edit { _ = IconComparisonBoard.select(id: nil, in: &$0) }
        case "select", "pin", "remove":
            guard args.count == 1, let id = UUID(uuidString: args[0]) else {
                throw CLIError.usage("Expected a UUID for 'icon-compare \(action)'.")
            }
            state = try edit { board in
                let changed = switch action {
                case "select": IconComparisonBoard.select(id: id, in: &board)
                case "pin": IconComparisonBoard.togglePin(id: id, in: &board)
                default: IconComparisonBoard.remove(id: id, from: &board)
                }
                guard changed else {
                    throw CLIError.validationFailed(["Cannot \(action) comparison item ID: \(args[0])"])
                }
            }
        case "layout":
            guard args.count == 2, let density = IconCompareLayoutDensity(rawValue: args[0]),
                  let backdrop = IconCompareBackdrop(rawValue: args[1]) else {
                throw CLIError.usage("Expected 'faber icon-compare layout <density> <backdrop>'")
            }
            state = try edit {
                $0.density = density.rawValue
                $0.backdrop = backdrop.rawValue
            }
        case "clear" where args.isEmpty:
            state = try edit { IconComparisonBoard.clearUnpinned(in: &$0) }
        default:
            throw CLIError.usage("Invalid icon-compare action or arguments. See 'faber icon-compare --help'.")
        }

        if json {
            return CLIOutput(stdout: try encodeJSON(state) + "\n", stderr: "", exitCode: 0)
        }
        let ordered = state.orderedItems
        let summary = ordered.isEmpty
            ? "0 icons on comparison board\n"
            : ordered.map { "\($0.isPinned ? "[PIN] " : "")\($0.title) (\($0.pixelDimensions)) [\($0.id.uuidString)]" }.joined(separator: "\n") + "\n"
        return CLIOutput(stdout: summary, stderr: "", exitCode: 0)
    }
}

extension CLIParser {
    static func parseIconEdit(_ args: [String]) throws -> CLICommand {
        var positional: [String] = []
        var write = false
        for arg in args {
            switch arg {
            case "-h", "--help":
                return .help(subcommand: "icon-edit")
            case "--json":
                continue
            case "--write", "--in-place":
                write = true
            default:
                if arg.hasPrefix("-") {
                    throw CLIError.usage("Unknown option '\(arg)' for 'icon-edit'.")
                }
                positional.append(arg)
            }
        }
        guard positional.count == 2 else {
            throw CLIError.usage("Expected icon-edit <project.json> <operation-json> [--write|--in-place] [--json]")
        }
        return .iconEdit(path: positional[0], operation: positional[1], write: write)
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
