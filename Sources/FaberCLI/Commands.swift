import CoreGraphics
import Foundation
import FaberCore
import FaberProtocol
import FaberRuntime

// MARK: - JSON Receipts

struct InitReceipt: Codable, Sendable {
    let projectFile: String
    let assetsDirectory: String
    let appName: String
    let appId: String
    let material: String
    let generatedFiles: [String]
}

struct ImageProcessReceipt: Codable, Sendable {
    let command: String
    let input: String
    let output: String
    let width: Int
    let height: Int
    let bytes: Int
    let method: String?
}

struct ValidationReceipt: Codable, Sendable {
    let valid: Bool
    let input: String
    let kind: String?
    let appName: String?
    let assetCount: Int
    let issues: [String]
    let warnings: [String]
    let opticalCraft: OpticalCraftReport?
}

struct TargetBuildSummary: Codable, Sendable {
    let target: String
    let outputDirectory: String
    let fileCount: Int
    let totalBytes: Int
    let files: [String]
    let warnings: [String]
}

struct BuildReceipt: Codable, Sendable {
    let input: String
    let kind: String
    let outputDirectory: String
    let appName: String
    let appId: String
    let targets: [TargetBuildSummary]
    let totalFiles: Int
    let totalBytes: Int
}

// MARK: - Command Execution

struct CLIOutput: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

struct StructuredErrorDetail: Codable, Sendable, Equatable {
    let code: String
    let message: String
    let hint: String
    let retryable: Bool
}

struct CLIErrorReceipt: Codable, Sendable, Equatable {
    let ok: Bool
    let error: StructuredErrorDetail
    let exitCode: Int32

    init(code: String, message: String, hint: String, retryable: Bool, exitCode: Int32) {
        self.ok = false
        self.error = StructuredErrorDetail(code: code, message: message, hint: hint, retryable: retryable)
        self.exitCode = exitCode
    }

    static func make(
        message: String,
        exitCode: Int32,
        code: String? = nil,
        hint: String? = nil,
        retryable: Bool? = nil
    ) -> CLIErrorReceipt {
        let resolvedCode = code ?? {
            switch exitCode {
            case 2: return "USAGE_ERROR"
            case 3: return "INFRA_UNAVAILABLE"
            default: return "RUNTIME_ERROR"
            }
        }()
        let resolvedRetryable = retryable ?? (exitCode == 3)
        let resolvedHint = hint ?? {
            switch exitCode {
            case 2: return "Run 'faber --help' or '<subcommand> --help' to inspect valid options."
            case 3: return "Check daemon and runtime readiness with 'faber status --json' or 'faber doctor --json'."
            default: return "Inspect the error message and retry after correcting the input or target state."
            }
        }()
        return CLIErrorReceipt(
            code: resolvedCode,
            message: message,
            hint: resolvedHint,
            retryable: resolvedRetryable,
            exitCode: exitCode
        )
    }
}

enum CLIRunner {
    static func run(arguments: [String]) -> CLIOutput {
        let wantsJSON = arguments.contains("--json")
        let command: CLICommand
        do {
            command = try CLIParser.parse(arguments)
        } catch let error as ParityCommands.InvalidRequest {
            return ParityCommands.output(error.receipt)
        } catch let error as ReviewCommands.Failure {
            return ReviewCommands.output(error.receipt)
        } catch let error as DesignCommands.ParseDomainError {
            let receipt = error.error.toReceipt(op: error.op)
            if wantsJSON {
                let encoded = (try? encodeJSON(receipt))
                    ?? #"{"version":1,"op":"status","status":"error","verified":false,"exitCode":5,"code":"OUTCOME_UNKNOWN","retry":"reconcile"}"#
                return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: receipt.exitCode)
            }
            let code = receipt.code?.rawValue ?? "RUNTIME_ERROR"
            let message = receipt.message ?? receipt.status
            return CLIOutput(
                stdout: "",
                stderr: "\(CLIConstants.toolName) design \(receipt.op.rawValue): \(code) \(message)\n",
                exitCode: receipt.exitCode
            )
        } catch let error as CLIError {
            return formattedErrorOutput(message: error.localizedDescription, exitCode: error.exitCode, json: wantsJSON)
        } catch let failure as AgentFailure {
            if wantsJSON, let encoded = try? encodeJSON(failure) {
                return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: 1)
            }
            return CLIOutput(stdout: "", stderr: "\(CLIConstants.toolName): \(failure.code.rawValue) \(failure.message)\n", exitCode: 1)
        } catch let error as ControlPlaneError {
            let message: String
            let exit: Int32
            switch error {
            case .usage(let text):
                message = text
                exit = 2
            case .unavailable(let text):
                message = text
                exit = 3
            }
            return formattedErrorOutput(message: message, exitCode: exit, json: wantsJSON)
        } catch {
            return formattedErrorOutput(message: error.localizedDescription, exitCode: 1, json: wantsJSON)
        }

        return execute(command, wantsJSON: wantsJSON)
    }

    static func execute(_ command: CLICommand, wantsJSON: Bool = true) -> CLIOutput {
        do {
            switch command {
            case .help(let subcommand):
                return CLIOutput(stdout: CLIParser.helpText(for: subcommand) + "\n", stderr: "", exitCode: 0)

            case .version:
                return CLIOutput(stdout: "\(CLIConstants.toolName) \(CLIConstants.version)\n", stderr: "", exitCode: 0)

            case .targets(let json):
                return try runTargets(json: json)

            case .initProject(let directory, let name, let material, let appId, let force, let json):
                return try runInit(directory: directory, name: name, material: material, appId: appId, force: force, json: json)

            case .initRepo(let directory, let write, let force, let json):
                return try runRepoInit(directory: directory, write: write, force: force, json: json)

            case .skill(let subcommand):
                return try SkillCommands.run(subcommand)

            case .importForeground(let inputImage, let outputPNG, let canvasSize, let preferVision, let json):
                return try runImportForeground(
                    inputImage: inputImage,
                    outputPNG: outputPNG,
                    canvasSize: canvasSize,
                    preferVision: preferVision,
                    json: json
                )

            case .sampleBackground(let inputImage, let outputPNG, let canvasSize, let grainStrength, let json):
                return try runSampleBackground(
                    inputImage: inputImage,
                    outputPNG: outputPNG,
                    canvasSize: canvasSize,
                    grainStrength: grainStrength,
                    json: json
                )

            case .validate(let inputPath, let json):
                return try runValidate(inputPath: inputPath, json: json)

            case .build(let inputPath, let targets, let outputDirectory, let appId, let appearances, let json):
                return try runBuild(
                    inputPath: inputPath,
                    requestedTargets: targets,
                    outputDirectory: outputDirectory,
                    appIdOverride: appId,
                    appearances: appearances,
                    json: json
                )

            case .spec(let subcommand):
                return try SpecCommands.run(subcommand)

            case .gate(let targetPath, let strict, let requireTier2, let allowlistPath, let changedOnly, let gitRef, let baselinePath, let platform, let json):
                return try GateAuditCommands.runGate(
                    targetPath: targetPath,
                    strict: strict,
                    requireTier2: requireTier2,
                    allowlistPath: allowlistPath,
                    changedOnly: changedOnly,
                    gitRef: gitRef,
                    baselinePath: baselinePath,
                    platform: platform,
                    json: json
                )

            case .audit(let spikeDirPath, let targets, let remoteHost, let outputDirectory, let baselineDirectory, let browser, let allowLocalHeadless, let cells, let limaInstance, let appCmd, let serial, let udid, let bundleId, let url, let windowsTransport, let json):
                return try GateAuditCommands.runAudit(
                    spikeDirPath: spikeDirPath,
                    targets: targets,
                    remoteHost: remoteHost,
                    outputDirectory: outputDirectory,
                    baselineDirectory: baselineDirectory,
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

            case .auditDiff(let runAPath, let runBPath, let outputPath, let threshold, let json):
                return try GateAuditCommands.runAuditDiff(
                    runAPath: runAPath,
                    runBPath: runBPath,
                    outputPath: outputPath,
                    threshold: threshold,
                    json: json
                )

            case .routes(let subcommand):
                return try RoutesCommands.run(subcommand)

            case .live(let subcommand):
                return try LiveCommands.run(subcommand)

            case .vm(let subcommand):
                return try VMCommands.run(subcommand)

            case .diff(let beforePath, let afterPath, let outputSheetPath, let heatmapPath, let threshold, let minSSIM, let ignoreRegions, let json):
                return try VisualCommands.runDiff(
                    beforePath: beforePath,
                    afterPath: afterPath,
                    outputSheetPath: outputSheetPath,
                    heatmapPath: heatmapPath,
                    threshold: threshold,
                    minSSIM: minSSIM,
                    ignoreRegions: ignoreRegions,
                    json: json
                )

            case .baseline(let subcommand):
                return try VisualCommands.runBaseline(subcommand)

            case .contactSheet(let inputs, let directoryPath, let fromLiveState, let outputPath, let columns, let cellWidth, let cellHeight, let title, let json):
                return try VisualCommands.runContactSheet(
                    inputs: inputs,
                    directoryPath: directoryPath,
                    fromLiveState: fromLiveState,
                    outputPath: outputPath,
                    columns: columns,
                    cellWidth: cellWidth,
                    cellHeight: cellHeight,
                    title: title,
                    json: json
                )

            case .mcp:
                MCPServer.runStdio()
                return CLIOutput(stdout: "", stderr: "", exitCode: 0)

            case .doctor(let platform, let deep, let fix, let cached, let json):
                return try OrthogonalCommands.doctor(platform: platform, deep: deep, fix: fix, cached: cached, json: json)
            case .target(let verb):
                return try OrthogonalCommands.target(verb)
            case .app(let verb):
                return try OrthogonalCommands.app(verb)
            case .inspect(let command):
                return try OrthogonalCommands.inspect(command)
            case .act(let command):
                return try OrthogonalCommands.act(command)
            case .matrix(let command):
                return try OrthogonalCommands.matrix(command)
            case .higAudit(let command):
                return try OrthogonalCommands.higAudit(command)
            case .hig(let verb):
                return try OrthogonalCommands.hig(verb)
            case .assetAudit(let command):
                return HIGImmunityCommands.runAsset(command)
            case .higImmunity(let verb):
                return HIGImmunityCommands.run(verb)
            case .specRefresh(let command):
                return HIGImmunityCommands.runRefresh(command)
            case .pins(let verb):
                return try OrthogonalCommands.pins(verb)
            case .daemon(let verb):
                return try OrthogonalCommands.daemon(verb)
            case .status(let json):
                return try OrthogonalCommands.status(json: json)
            case .review(let request):
                return ReviewCommands.run(request)
            case .logs(let options):
                return try LogsCommand.run(options)
            case .design(let command):
                return DesignCommands.run(command)
            }
        } catch let error as ResourceGovernor.Refusal {
            return formattedErrorOutput(message: error.localizedDescription, exitCode: 3, json: wantsJSON)
        } catch let error as CLIError {
            return formattedErrorOutput(message: error.localizedDescription, exitCode: error.exitCode, json: wantsJSON)
        } catch let failure as AgentFailure {
            if wantsJSON, let encoded = try? encodeJSON(failure) {
                return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: 1)
            }
            return CLIOutput(stdout: "", stderr: "\(CLIConstants.toolName): \(failure.code.rawValue) \(failure.message)\n", exitCode: 1)
        } catch let error as ControlPlaneError {
            let message: String
            let exit: Int32
            switch error {
            case .usage(let text):
                message = text
                exit = 2
            case .unavailable(let text):
                message = text
                exit = 3
            }
            return formattedErrorOutput(message: message, exitCode: exit, json: wantsJSON)
        } catch {
            return formattedErrorOutput(message: error.localizedDescription, exitCode: 1, json: wantsJSON)
        }
    }

    private static func formattedErrorOutput(
        message: String,
        exitCode: Int32,
        json: Bool,
        code: String? = nil,
        hint: String? = nil,
        retryable: Bool? = nil
    ) -> CLIOutput {
        if json {
            let payload = CLIErrorReceipt.make(
                message: message,
                exitCode: exitCode,
                code: code,
                hint: hint,
                retryable: retryable
            )
            if let encoded = try? encodeJSON(payload) {
                return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: exitCode)
            }
        }
        return CLIOutput(
            stdout: "",
            stderr: "\(CLIConstants.toolName): \(message)\n",
            exitCode: exitCode
        )
    }

    // MARK: - targets

    private static func runTargets(json: Bool) throws -> CLIOutput {
        let targets = PlatformTarget.allCases.map(\.rawValue)
        if json {
            let text = try encodeJSON(targets)
            return CLIOutput(stdout: text + "\n", stderr: "", exitCode: 0)
        }
        return CLIOutput(stdout: targets.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - init

    private static func runRepoInit(
        directory: String?,
        write: Bool,
        force: Bool,
        json: Bool
    ) throws -> CLIOutput {
        let targetDir = directory ?? FileManager.default.currentDirectoryPath
        let report = try RepoInitAnalyzer.analyze(directory: targetDir, write: write, force: force)
        if json {
            let text = try encodeJSON(report)
            return CLIOutput(stdout: text + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = []
        lines.append("Repository: \(report.repoPath)")
        lines.append("App name:   \(report.appName)")
        lines.append("Platforms:  \(report.detectedPlatforms.isEmpty ? "(none detected; defaulting to web)" : report.detectedPlatforms.joined(separator: ", "))")
        if !report.tokenPrefixes.isEmpty {
            lines.append("Tokens:     \(report.tokenPrefixes.joined(separator: ", "))")
        }
        if !report.deepLinkSchemes.isEmpty {
            lines.append("Schemes:    \(report.deepLinkSchemes.joined(separator: ", "))")
        }
        if let routesFile = report.routesFile {
            lines.append("Routes:     \(routesFile)")
        }
        if report.wroteFile {
            lines.append("Wrote:      \(report.faberYamlPath)")
        } else {
            lines.append("Dry-run preview (pass --write to create \(report.faberYamlPath)):")
            lines.append("---")
            lines.append(report.generatedYaml.trimmingCharacters(in: .newlines))
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    private static func runInit(
        directory: String,
        name: String?,
        material: MaterialPresetID,
        appId: String?,
        force: Bool,
        json: Bool
    ) throws -> CLIOutput {
        let fm = FileManager.default
        let projectDir = URL(fileURLWithPath: directory).standardizedFileURL
        let assetsDir = projectDir.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        let fgAssetName = "fg_mark.png"
        let bgAssetName = material.defaultAssetName

        let existingTargets: [String] = [
            ProjectLoader.projectFilename,
            "\(AppleIconBundleCodec.assetsDirectoryName)/\(fgAssetName)",
            "\(AppleIconBundleCodec.assetsDirectoryName)/\(bgAssetName)",
        ].filter { rel in
            fm.fileExists(atPath: projectDir.appendingPathComponent(rel, isDirectory: false).path)
        }
        if !force && !existingTargets.isEmpty {
            throw CLIError.runtime(
                "Refusing to overwrite existing project file(s): \(existingTargets.joined(separator: ", ")). Pass --force to overwrite."
            )
        }

        let derivedName: String
        if let provided = name?.trimmingCharacters(in: .whitespacesAndNewlines), !provided.isEmpty {
            derivedName = provided
        } else {
            let folder = projectDir.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            derivedName = folder.isEmpty || folder == "/" ? "MyApp" : folder
        }

        let derivedAppId: String
        if let appId = appId?.trimmingCharacters(in: .whitespacesAndNewlines), !appId.isEmpty {
            derivedAppId = try CrossPlatformImageCodec.validateSafeIdentifier(appId)
        } else {
            let slug = derivedName
                .lowercased()
                .replacingOccurrences(of: " ", with: "-")
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            derivedAppId = "com.example.\(slug.isEmpty ? "app" : slug)"
        }

        // Generate all payloads in memory BEFORE touching disk so partial failures never corrupt existing files.
        let fgPNGData = try generateStarterForegroundPNG(material: material, canvasSize: IconProject.defaultCanvasSize)
        let bgPNGData = try MaterialPresets.generatePNGData(preset: material, canvasSize: IconProject.defaultCanvasSize)

        let project = IconProject(
            name: derivedName,
            bundleIdentifier: derivedAppId,
            canvasSize: IconProject.defaultCanvasSize,
            background: .proceduralMaterial(material),
            foregroundLayers: [
                ForegroundLayer(
                    name: "Foreground Mark",
                    assetPath: fgAssetName,
                    scale: 0.72,
                    offsetX: 0.0,
                    offsetY: 0.0,
                    rotationDegrees: 0.0,
                    opacity: 1.0,
                    glass: true,
                    specular: true,
                    contactShadow: .defaultContact
                )
            ],
            targets: PlatformTarget.allCases
        )
        let projectData = try encodeJSONData(project)

        _ = try SafeFileIO.writeFile(
            fgPNGData,
            relativePath: "\(AppleIconBundleCodec.assetsDirectoryName)/\(fgAssetName)",
            under: projectDir,
            overwrite: force
        )
        _ = try SafeFileIO.writeFile(
            bgPNGData,
            relativePath: "\(AppleIconBundleCodec.assetsDirectoryName)/\(bgAssetName)",
            under: projectDir,
            overwrite: force
        )
        let projectURL = try SafeFileIO.writeFile(
            projectData,
            relativePath: ProjectLoader.projectFilename,
            under: projectDir,
            overwrite: force
        )

        let generatedFiles = [
            ProjectLoader.projectFilename,
            "\(AppleIconBundleCodec.assetsDirectoryName)/\(bgAssetName)",
            "\(AppleIconBundleCodec.assetsDirectoryName)/\(fgAssetName)",
        ].sorted()

        let receipt = InitReceipt(
            projectFile: projectURL.path,
            assetsDirectory: assetsDir.path,
            appName: derivedName,
            appId: derivedAppId,
            material: material.rawValue,
            generatedFiles: generatedFiles
        )

        if json {
            return CLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        let summary = """
        Initialized Faber project '\(derivedName)' (\(derivedAppId))
          Project:   \(projectURL.path)
          Material:  \(material.displayName) (\(material.rawValue))
          Assets:    \(assetsDir.path)
          Files:     \(generatedFiles.joined(separator: ", "))
        """
        return CLIOutput(stdout: summary + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - import-foreground

    private static func runImportForeground(
        inputImage: String,
        outputPNG: String,
        canvasSize: Int,
        preferVision: Bool,
        json: Bool
    ) throws -> CLIOutput {
        let inputURL = URL(fileURLWithPath: inputImage).standardizedFileURL
        let outputURL = URL(fileURLWithPath: outputPNG).standardizedFileURL

        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw CLIError.runtime("Input image not found at '\(inputURL.path)'.")
        }

        let rawData = try Data(contentsOf: inputURL)
        let sourceImage = try LayerNormalizer.cgImage(from: rawData)
        let cutout = try SubjectCutoutEngine.extractForeground(
            from: sourceImage,
            canvasSize: canvasSize,
            preferVision: preferVision
        )
        let pngBytes = try LayerNormalizer.pngData(from: cutout.image)

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngBytes.write(to: outputURL, options: .atomic)

        let receipt = ImageProcessReceipt(
            command: "import-foreground",
            input: inputURL.path,
            output: outputURL.path,
            width: cutout.image.width,
            height: cutout.image.height,
            bytes: pngBytes.count,
            method: cutout.method.rawValue
        )

        if json {
            return CLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        let summary = """
        Imported foreground -> \(outputURL.path)
          Dimensions: \(cutout.image.width)x\(cutout.image.height) (transparent RGBA, edge-to-edge normalized)
          Method:     \(cutout.method.rawValue)
          Size:       \(pngBytes.count) bytes
        """
        return CLIOutput(stdout: summary + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - sample-background

    private static func runSampleBackground(
        inputImage: String,
        outputPNG: String,
        canvasSize: Int,
        grainStrength: Double,
        json: Bool
    ) throws -> CLIOutput {
        let inputURL = URL(fileURLWithPath: inputImage).standardizedFileURL
        let outputURL = URL(fileURLWithPath: outputPNG).standardizedFileURL

        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw CLIError.runtime("Input image not found at '\(inputURL.path)'.")
        }

        let rawData = try Data(contentsOf: inputURL)
        let sourceImage = try LayerNormalizer.cgImage(from: rawData)
        let sampled = try BackgroundTextureSampler.sampleFullBleedTexture(
            from: sourceImage,
            canvasSize: canvasSize,
            grainStrength: grainStrength
        )
        let pngBytes = try LayerNormalizer.pngData(from: sampled)

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngBytes.write(to: outputURL, options: .atomic)

        let receipt = ImageProcessReceipt(
            command: "sample-background",
            input: inputURL.path,
            output: outputURL.path,
            width: sampled.width,
            height: sampled.height,
            bytes: pngBytes.count,
            method: nil
        )

        if json {
            return CLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        let summary = """
        Sampled full-bleed background -> \(outputURL.path)
          Dimensions: \(sampled.width)x\(sampled.height) (opaque RGB)
          Size:       \(pngBytes.count) bytes
        """
        return CLIOutput(stdout: summary + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - validate

    private static func runValidate(inputPath: String, json: Bool) throws -> CLIOutput {
        let inputURL = URL(fileURLWithPath: inputPath).standardizedFileURL
        do {
            let loaded = try ProjectLoader.loadAndValidate(from: inputPath)
            let craftReport = OpticalCraftAuditor.audit(project: loaded.project, assets: loaded.assets)
            let warningMessages = craftReport.warnings.map { "[\($0.checkID.rawValue)] \($0.message)" }
            let receipt = ValidationReceipt(
                valid: true,
                input: loaded.inputURL.path,
                kind: loaded.kind.rawValue,
                appName: loaded.project.name,
                assetCount: loaded.assets.count,
                issues: [],
                warnings: warningMessages,
                opticalCraft: craftReport
            )
            if json {
                return CLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            var lines = ["VALID: \(loaded.inputURL.path) (\(loaded.kind.rawValue), \(loaded.assets.count) asset(s))"]
            for warning in craftReport.warnings {
                lines.append("  warning [\(warning.checkID.rawValue)]: \(warning.message)")
            }
            return CLIOutput(
                stdout: lines.joined(separator: "\n") + "\n",
                stderr: "",
                exitCode: 0
            )
        } catch CLIError.validationFailed(let issues) {
            let receipt = ValidationReceipt(
                valid: false,
                input: inputURL.path,
                kind: nil,
                appName: nil,
                assetCount: 0,
                issues: issues,
                warnings: [],
                opticalCraft: nil
            )
            if json {
                return CLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 1)
            }
            let formatted = issues.map { "  - \($0)" }.joined(separator: "\n")
            return CLIOutput(
                stdout: "",
                stderr: "INVALID: \(inputURL.path)\n\(formatted)\n",
                exitCode: 1
            )
        }
    }

    // MARK: - build

    private static func runBuild(
        inputPath: String,
        requestedTargets: [PlatformTarget]?,
        outputDirectory: String,
        appIdOverride: String?,
        appearances: [IconAppearance] = [],
        json: Bool
    ) throws -> CLIOutput {
        let requireTray = requestedTargets.map { req in
            req.contains(.apple) || req.contains(.windows) || req.contains(.linux)
        } ?? true
        let loaded = try ProjectLoader.loadAndValidate(from: inputPath, requireTrayAsset: requireTray)
        var project = loaded.project

        if let appIdOverride {
            let validated = try CrossPlatformImageCodec.validateSafeIdentifier(appIdOverride)
            project.bundleIdentifier = validated
        }

        let targets = requestedTargets ?? (project.targets.isEmpty ? PlatformTarget.allCases : project.targets)
        let outRoot = URL(fileURLWithPath: outputDirectory).standardizedFileURL
        try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

        var targetSummaries: [TargetBuildSummary] = []

        // 1. Apple target (native .icon + Assets.car + AppIcon.appiconset + AppIcon.icns)
        if targets.contains(.apple) {
            try SafeFileIO.assertNoSymlinkPath(relativePath: PlatformTarget.apple.rawValue, under: outRoot)
            let appleDir = outRoot.appendingPathComponent(PlatformTarget.apple.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: appleDir, withIntermediateDirectories: true)
            let appleSummary = try compileAppleTarget(loaded: loaded, project: project, outputDir: appleDir, appearances: appearances)
            targetSummaries.append(appleSummary)
        }

        // 2. Cross-platform targets (android, windows, linux, harmony, web)
        let crossTargets = targets.compactMap(ExportTarget.init(platformTarget:))
        var resolvedAppId = project.bundleIdentifier ?? deriveAppId(from: project.name)
        if !crossTargets.isEmpty {
            let needsTray = crossTargets.contains(.windows) || crossTargets.contains(.linux)
            var exportSource = try IconExportSource(
                project: project,
                assetsDirectory: loaded.assetsDirectory,
                assets: loaded.assets,
                canvasSize: project.canvasSize,
                resolveTrayAsset: needsTray
            )
            if let appIdOverride {
                exportSource.appId = try CrossPlatformImageCodec.validateSafeIdentifier(appIdOverride)
            }
            resolvedAppId = exportSource.appId

            let reports = try CrossPlatformExporter.export(
                targets: crossTargets,
                source: exportSource,
                outputDirectory: outRoot
            )
            for report in reports {
                targetSummaries.append(
                    TargetBuildSummary(
                        target: report.target.rawValue,
                        outputDirectory: report.outputDirectory.path,
                        fileCount: report.generatedFiles.count,
                        totalBytes: report.totalBytes,
                        files: report.generatedFiles,
                        warnings: report.warnings
                    )
                )
            }
        }

        let totalFiles = targetSummaries.reduce(0) { $0 + $1.fileCount }
        let totalBytes = targetSummaries.reduce(0) { $0 + $1.totalBytes }

        let receipt = BuildReceipt(
            input: loaded.inputURL.path,
            kind: loaded.kind.rawValue,
            outputDirectory: outRoot.path,
            appName: project.name,
            appId: resolvedAppId,
            targets: targetSummaries,
            totalFiles: totalFiles,
            totalBytes: totalBytes
        )

        if json {
            return CLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = [
            "Built '\(project.name)' (\(resolvedAppId)) -> \(outRoot.path)",
        ]
        for summary in targetSummaries {
            lines.append("  [\(summary.target)] \(summary.fileCount) file(s), \(summary.totalBytes) bytes -> \(summary.outputDirectory)")
            for warning in summary.warnings {
                lines.append("    warning: \(warning)")
            }
        }
        lines.append("Total: \(totalFiles) file(s), \(totalBytes) bytes across \(targetSummaries.count) target(s)")
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    // MARK: - Apple Compilation Helper

    private static func compileAppleTarget(
        loaded: LoadedIconSource,
        project: IconProject,
        outputDir: URL,
        appearances: [IconAppearance] = []
    ) throws -> TargetBuildSummary {
        var warnings: [String] = []

        // 1. Native .icon bundle
        let iconBundleURL = outputDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        if let existingBundle = loaded.bundle {
            try AppleIconBundleCodec.write(existingBundle, to: iconBundleURL)
        } else {
            try AppleIconCompiler.compileIconBundle(project: project, assets: loaded.assets, to: iconBundleURL)
        }

        // 2. Compiled Assets.car via xcrun actool
        _ = try AppleIconCompiler.compileAssetsCar(
            iconBundleURL: iconBundleURL,
            outputDir: outputDir,
            appIconName: "AppIcon"
        )

        // 3. Multi-platform AppIcon.appiconset
        let appIconSetURL = outputDir.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
        _ = try AppleIconCompiler.exportAppIconSet(
            project: project,
            assets: loaded.assets,
            platforms: AppleIconPlatform.allCases,
            to: appIconSetURL
        )

        // 4. Legacy macOS AppIcon.icns
        let icnsURL = outputDir.appendingPathComponent("AppIcon.icns", isDirectory: false)
        _ = try AppleIconCompiler.exportLegacyMacICNS(
            project: project,
            assets: loaded.assets,
            to: icnsURL
        )

        // 5. macOS MenuBarIcon.imageset (matching Studio GUI export parity per Decision #253)
        let menuBarSetURL = outputDir.appendingPathComponent("MenuBarIcon.imageset", isDirectory: true)
        _ = try AppleIconCompiler.exportMenuBarTemplateSet(
            project: project,
            assets: loaded.assets,
            to: menuBarSetURL
        )

        // 6. Optional appearance-specific 1024x1024 PNG renders (--appearance light|dark|clear|tinted|all)
        for appearance in appearances {
            let previewURL = outputDir.appendingPathComponent("AppIcon-\(appearance.rawValue).png", isDirectory: false)
            _ = try AppleIconCompiler.renderWithIctool(
                iconBundleURL: iconBundleURL,
                appearance: appearance,
                outputPNG: previewURL
            )
        }

        let (files, totalBytes) = try enumerateFiles(under: outputDir)
        if !files.contains("Assets.car") {
            warnings.append("Assets.car was not found in apple output directory.")
        }

        return TargetBuildSummary(
            target: PlatformTarget.apple.rawValue,
            outputDirectory: outputDir.path,
            fileCount: files.count,
            totalBytes: totalBytes,
            files: files,
            warnings: warnings
        )
    }

    // MARK: - Starter Asset Generator & Utilities

    private static func generateStarterForegroundPNG(
        material: MaterialPresetID,
        canvasSize: Int
    ) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        let size = CGFloat(canvasSize)
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

        // High-contrast geometric diamond + inner cutout mark suited to the selected background material.
        let isDarkMaterial = (material == .obsidian || material == .emeraldGlow)
        let fillColor: CGColor = isDarkMaterial
            ? CGColor(colorSpace: colorSpace, components: [0.97, 0.98, 1.0, 1.0])!
            : CGColor(colorSpace: colorSpace, components: [0.11, 0.14, 0.22, 1.0])!
        let accentColor: CGColor = isDarkMaterial
            ? CGColor(colorSpace: colorSpace, components: [0.28, 0.85, 0.66, 1.0])!
            : CGColor(colorSpace: colorSpace, components: [0.14, 0.45, 0.92, 1.0])!

        let center = CGPoint(x: size * 0.5, y: size * 0.5)
        let outerRadius = size * 0.38
        let diamond = CGMutablePath()
        diamond.move(to: CGPoint(x: center.x, y: center.y + outerRadius))
        diamond.addLine(to: CGPoint(x: center.x + outerRadius, y: center.y))
        diamond.addLine(to: CGPoint(x: center.x, y: center.y - outerRadius))
        diamond.addLine(to: CGPoint(x: center.x - outerRadius, y: center.y))
        diamond.closeSubpath()

        ctx.setFillColor(fillColor)
        ctx.addPath(diamond)
        ctx.fillPath()

        let innerSize = size * 0.28
        let innerRect = CGRect(
            x: center.x - innerSize * 0.5,
            y: center.y - innerSize * 0.5,
            width: innerSize,
            height: innerSize
        )
        ctx.setFillColor(accentColor)
        ctx.fillEllipse(in: innerRect)

        guard let rawImage = ctx.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        let normalized = try LayerNormalizer.trimForegroundToSquare(cgImage: rawImage, canvasSize: canvasSize)
        return try LayerNormalizer.pngData(from: normalized)
    }

    private static func deriveAppId(from name: String) -> String {
        let slug = name
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_") }
        return slug.isEmpty ? "app" : slug
    }

    private static func enumerateFiles(under rootURL: URL) throws -> (files: [String], totalBytes: Int) {
        let fm = FileManager.default
        let resolvedRoot = rootURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"

        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], 0)
        }

        var files: [String] = []
        var totalBytes = 0
        for case let itemURL as URL in enumerator {
            let values = try itemURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            let resolvedPath = itemURL.resolvingSymlinksInPath().path
            let relative = resolvedPath.hasPrefix(rootPrefix)
                ? String(resolvedPath.dropFirst(rootPrefix.count))
                : itemURL.lastPathComponent
            files.append(relative)
            totalBytes += values.fileSize ?? 0
        }

        return (files.sorted(), totalBytes)
    }

    static func encodeJSONData<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let data = try encodeJSONData(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
