import FaberIconCore
import FaberConformance
import FaberProtocol
import Foundation
import FaberCore
import FaberRuntime
import FaberSpecRegistry

enum CLIConstants {
    static let version = FaberVersion.current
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
    case initRepo(
        directory: String?,
        write: Bool,
        force: Bool,
        json: Bool
    )
    case initShell(
        directory: String?,
        archetype: GoldenShellArchetype?,
        platforms: [FaberPlatform],
        name: String?,
        appId: String?,
        write: Bool,
        force: Bool,
        json: Bool
    )
    case skill(SkillSubcommand)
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
    case iconEdit(path: String, operation: String, write: Bool, preview: Bool = false, expectedBaseDigest: String? = nil)
    case iconDiscover(directory: String, json: Bool)
    case iconCompare(action: String, args: [String], statePath: String?, json: Bool)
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
    case gate(
        targetPath: String,
        strict: Bool,
        requireTier2: Bool,
        allowlistPath: String?,
        changedOnly: Bool,
        gitRef: String,
        baselinePath: String?,
        platform: PlatformID?,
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
    case screenSharing(ScreenSharingCommand)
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
    case doctor(DoctorCommandOptions)
    case onboard(OnboardVerb)
    case machines(MachinesVerb)
    case target(TargetVerb)
    case app(AppVerb)
    case inspect(InspectCommand)
    case act(ActCommand)
    case matrix(MatrixCommand)
    case higAudit(HIGAuditCommand)
    case check(CheckCommand)
    case hig(HIGVerb)
    case assetAudit(AssetAuditCommand)
    case higImmunity(HIGImmunityVerb)
    case specRefresh(SpecRefreshCommand)
    case pins(PinsVerb)
    case daemon(DaemonVerb)
    case status(json: Bool)
    case permissions(PermissionsVerb)
    case update(UpdateVerb)
    case logs(LogsOptions)
    case design(DesignCommand)
    case review(ReviewRequest)
    case reviewV2(ReviewV2Request)
    case reviewBlade(args: [String])
    case reviewServe(outputId: String?, port: UInt16)
    case reviewSourcePaths(outputId: String?, path: String?)
    case plugin(args: [String])
    case stage(StageCommand)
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
        case "icon-edit":
            return try parseIconEdit(Array(arguments.dropFirst()))
        case "icon-discover":
            return try parseIconDiscover(Array(arguments.dropFirst()))
        case "icon-compare":
            return try parseIconCompare(Array(arguments.dropFirst()))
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
        case "gate":
            return try parseGate(Array(arguments.dropFirst()))
        case "audit":
            let auditArgs = Array(arguments.dropFirst())
            if HIGImmunityCommands.isAssetAudit(auditArgs) {
                return try HIGImmunityCommands.parseAssetAudit(auditArgs)
            }
            return try parseAudit(auditArgs)
        case "check":
            return try CheckCommands.parse(Array(arguments.dropFirst()))
        case "doctor":
            return try parseDoctor(Array(arguments.dropFirst()))
        case "onboard":
            return try parseOnboard(Array(arguments.dropFirst()))
        case "machines":
            return try parseMachines(Array(arguments.dropFirst()))
        case "smoke":
            return try parseSmoke(Array(arguments.dropFirst()))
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
        case "status":
            return try parseStatus(Array(arguments.dropFirst()))
        case "permissions":
            return try HostStatusCommands.parsePermissions(Array(arguments.dropFirst()))
        case "update":
            return try HostStatusCommands.parseUpdate(Array(arguments.dropFirst()))
        case "logs":
            return try LogsCommand.parse(Array(arguments.dropFirst()))
        // v3 commands
        case "routes":
            return try parseRoutes(Array(arguments.dropFirst()))
        case "live":
            return try parseLive(Array(arguments.dropFirst()))
        case "screen-sharing":
            return try ScreenSharingCommand.parse(Array(arguments.dropFirst()))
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
        case "review":
            return try ReviewCommands.parse(Array(arguments.dropFirst()))
        case "plugin":
            return try PluginCommands.parse(Array(arguments.dropFirst()))
        case "blade":
            return try PluginCommands.parse(Array(arguments.dropFirst()))
        case "design":
            return try DesignCommands.parse(Array(arguments.dropFirst()))
        case "stage":
            return try StageCommands.parse(Array(arguments.dropFirst()))
        case "skill":
            return try SkillCommands.parse(Array(arguments.dropFirst()))
        default:
            throw CLIError.usage("Unknown command '\(first)'. Run '\(CLIConstants.toolName) --help' for usage.")
        }
    }

    // MARK: - Subcommand Parsers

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

    // MARK: - Helpers

    static func isOrthogonalAudit(_ args: [String]) -> Bool {
        args.contains("--static") || args.contains("--live") || args.contains("--rubric")
            || args.contains("--require-full") || args.contains("--critique") || args.contains("--require-critique")
            || args.contains { ["--platform", "--bundle", "--inspect-json", "--geometry-json", "--image", "--max-suppressions", "--evidence-receipt", "--author-family"].contains(splitFlag($0)?.flag ?? "") }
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

}
