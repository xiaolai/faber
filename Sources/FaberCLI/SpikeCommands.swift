import FaberSpecRegistry
import FaberTokens
import FaberUICompiler
import Foundation

// MARK: - Spike JSON Receipts

struct SpikeTargetSummary: Codable, Sendable {
    let platform: String
    let status: String
    let outputDirectory: String?
    let fileCount: Int
    let generatedDSFile: String?
    let generatedDSSHA256: String?
    let reason: String?
}

struct SpikeCommandReceipt: Codable, Sendable {
    let command: String
    let archetype: String
    let appName: String
    let bundleId: String
    let outputDirectory: String
    let uiIRFile: String
    let tokensFile: String
    let targets: [SpikeTargetSummary]
    let emittedCount: Int
    let unsupportedCount: Int
}

// MARK: - Spike Command Sub-enum

enum SpikeSubcommand: Equatable, Sendable {
    case initSpike(
        archetype: UIArchetype,
        targets: [PlatformID]?,
        outputDirectory: String,
        appName: String?,
        bundleId: String?,
        tokensPath: String?,
        coverPosture: FoldablePaneStrategy?,
        unfoldedPosture: FoldablePaneStrategy?,
        tabletopPosture: FoldablePaneStrategy?,
        dualScreenPosture: FoldablePaneStrategy?,
        json: Bool
    )
    case buildSpike(
        uiIRPath: String,
        tokensPath: String?,
        targets: [PlatformID]?,
        outputDirectory: String?,
        strictTargets: Bool,
        json: Bool
    )
}

// MARK: - Spike Command Handlers

enum SpikeCommands {
    static func run(_ subcommand: SpikeSubcommand) throws -> CLIOutput {
        switch subcommand {
        case .initSpike(let archetype, let targets, let outputDirectory, let appName, let bundleId, let tokensPath, let coverPosture, let unfoldedPosture, let tabletopPosture, let dualScreenPosture, let json):
            return try runInit(
                archetype: archetype,
                requestedTargets: targets,
                outputDirectory: outputDirectory,
                appName: appName,
                bundleId: bundleId,
                tokensPath: tokensPath,
                coverPosture: coverPosture,
                unfoldedPosture: unfoldedPosture,
                tabletopPosture: tabletopPosture,
                dualScreenPosture: dualScreenPosture,
                json: json
            )
        case .buildSpike(let uiIRPath, let tokensPath, let targets, let outputDirectory, let strictTargets, let json):
            return try runBuild(
                uiIRPath: uiIRPath,
                tokensPath: tokensPath,
                requestedTargets: targets,
                outputDirectory: outputDirectory,
                strictTargets: strictTargets,
                json: json
            )
        }
    }

    // MARK: - spike init

    private static func runInit(
        archetype: UIArchetype,
        requestedTargets: [PlatformID]?,
        outputDirectory: String,
        appName: String?,
        bundleId: String?,
        tokensPath: String?,
        coverPosture: FoldablePaneStrategy?,
        unfoldedPosture: FoldablePaneStrategy?,
        tabletopPosture: FoldablePaneStrategy?,
        dualScreenPosture: FoldablePaneStrategy?,
        json: Bool
    ) throws -> CLIOutput {
        let outRoot = URL(fileURLWithPath: outputDirectory).standardizedFileURL
        try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

        let defaultTargets: [PlatformID] = requestedTargets ?? (archetype == .utilityMenuBar ? [.macos] : [.macos, .web])
        let supportedForDoc = defaultTargets.filter { archetype.isSupported(on: $0) }
        let docTargets = supportedForDoc.isEmpty ? [.macos] : supportedForDoc

        let resolvedAppName = appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? appName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "Atelier"
        let resolvedBundleId = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? bundleId!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "com.faber.spike.atelier"

        let foldablePolicy = FoldablePosturePolicy(
            coverScreen: coverPosture ?? .singlePane,
            unfolded: unfoldedPosture ?? .listDetailSplit,
            tabletop: tabletopPosture ?? .tabletopControlsBottom,
            dualScreen: dualScreenPosture ?? .hingeAvoidanceSplit
        )
        let document = try FaberUIDocument.starter(
            archetype: archetype,
            targets: docTargets,
            appName: resolvedAppName,
            bundleId: resolvedBundleId,
            foldablePolicy: foldablePolicy
        )

        let rawTokensJSON: String
        if let tokensPath {
            let sourceTokensURL = URL(fileURLWithPath: tokensPath).standardizedFileURL
            guard FileManager.default.fileExists(atPath: sourceTokensURL.path) else {
                throw CLIError.runtime("Tokens file not found at '\(sourceTokensURL.path)'.")
            }
            let data = try Data(contentsOf: sourceTokensURL)
            guard let text = String(data: data, encoding: .utf8) else {
                throw CLIError.runtime("Tokens file '\(sourceTokensURL.path)' is not valid UTF-8.")
            }
            rawTokensJSON = text.hasSuffix("\n") ? text : text + "\n"
        } else {
            rawTokensJSON = FaberStarterTokens.defaultJSON.hasSuffix("\n")
                ? FaberStarterTokens.defaultJSON
                : FaberStarterTokens.defaultJSON + "\n"
        }
        let resolvedTokens = try DTCGDocument(jsonString: rawTokensJSON).resolve()

        let uiIRURL = outRoot.appendingPathComponent("faber.ui.json", isDirectory: false)
        let tokensURL = outRoot.appendingPathComponent("tokens.json", isDirectory: false)
        try Data(try document.canonicalJSONString().utf8).write(to: uiIRURL, options: .atomic)
        try Data(rawTokensJSON.utf8).write(to: tokensURL, options: .atomic)

        return try emitAndFormat(
            command: "spike init",
            document: document,
            resolvedTokens: resolvedTokens,
            rawTokensJSON: rawTokensJSON,
            requestedTargets: defaultTargets,
            outRoot: outRoot,
            uiIRURL: uiIRURL,
            tokensURL: tokensURL,
            strictTargets: false,
            json: json
        )
    }

    // MARK: - spike build

    private static func runBuild(
        uiIRPath: String,
        tokensPath: String?,
        requestedTargets: [PlatformID]?,
        outputDirectory: String?,
        strictTargets: Bool,
        json: Bool
    ) throws -> CLIOutput {
        let fm = FileManager.default
        let rawURL = URL(fileURLWithPath: uiIRPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rawURL.path, isDirectory: &isDir) else {
            throw CLIError.runtime("UI IR file not found at '\(rawURL.path)'.")
        }

        let uiIRURL = isDir.boolValue
            ? rawURL.appendingPathComponent("faber.ui.json", isDirectory: false)
            : rawURL
        guard fm.fileExists(atPath: uiIRURL.path) else {
            throw CLIError.runtime("UI IR file not found at '\(uiIRURL.path)'.")
        }

        let uiData = try Data(contentsOf: uiIRURL)
        let document = try FaberUIDocument(jsonData: uiData)

        let tokensURL: URL
        if let explicitTokens = tokensPath {
            tokensURL = URL(fileURLWithPath: explicitTokens).standardizedFileURL
        } else {
            tokensURL = uiIRURL.deletingLastPathComponent()
                .appendingPathComponent(document.tokensRef, isDirectory: false)
                .standardizedFileURL
        }

        guard fm.fileExists(atPath: tokensURL.path) else {
            throw CLIError.runtime(
                "Tokens file not found at '\(tokensURL.path)'. Pass --tokens <tokens.json> to specify one."
            )
        }

        let rawTokensData = try Data(contentsOf: tokensURL)
        guard let rawTokensJSON = String(data: rawTokensData, encoding: .utf8) else {
            throw CLIError.runtime("Tokens file '\(tokensURL.path)' is not valid UTF-8.")
        }
        let resolvedTokens = try DTCGDocument(jsonData: rawTokensData).resolve()

        let outRoot: URL
        if let outputDirectory {
            outRoot = URL(fileURLWithPath: outputDirectory).standardizedFileURL
        } else {
            outRoot = uiIRURL.deletingLastPathComponent().appendingPathComponent("dist", isDirectory: true)
        }
        try fm.createDirectory(at: outRoot, withIntermediateDirectories: true)

        let targetsToBuild = requestedTargets ?? document.targets

        return try emitAndFormat(
            command: "spike build",
            document: document,
            resolvedTokens: resolvedTokens,
            rawTokensJSON: rawTokensJSON,
            requestedTargets: targetsToBuild,
            outRoot: outRoot,
            uiIRURL: uiIRURL,
            tokensURL: tokensURL,
            strictTargets: strictTargets,
            json: json
        )
    }

    // MARK: - Shared Emission & Receipt Formatter

    private static func emitAndFormat(
        command: String,
        document: FaberUIDocument,
        resolvedTokens: ResolvedTokenSet,
        rawTokensJSON: String,
        requestedTargets: [PlatformID],
        outRoot: URL,
        uiIRURL: URL,
        tokensURL: URL,
        strictTargets: Bool,
        json: Bool
    ) throws -> CLIOutput {
        let registry = SpikeCompilerRegistry.default
        let orderedTargets = requestedTargets.sorted { $0.rawValue < $1.rawValue }

        var targetSummaries: [SpikeTargetSummary] = []
        var emittedCount = 0
        var unsupportedCount = 0

        for target in orderedTargets {
            let result = try registry.compile(
                document: document,
                tokens: resolvedTokens,
                rawTokensJSON: rawTokensJSON,
                target: target
            )
            switch result {
            case .emitted(let spike):
                let targetDir = outRoot.appendingPathComponent(target.rawValue, isDirectory: true)
                try spike.write(to: targetDir)
                emittedCount += 1
                targetSummaries.append(
                    SpikeTargetSummary(
                        platform: target.rawValue,
                        status: "EMITTED",
                        outputDirectory: targetDir.path,
                        fileCount: spike.files.count,
                        generatedDSFile: "Generated/\(spike.generatedDSArtifact.fileName)",
                        generatedDSSHA256: spike.generatedDSArtifact.sha256,
                        reason: nil
                    )
                )
            case .unsupported(let platform, _, let reason):
                unsupportedCount += 1
                targetSummaries.append(
                    SpikeTargetSummary(
                        platform: platform.rawValue,
                        status: "UNSUPPORTED",
                        outputDirectory: nil,
                        fileCount: 0,
                        generatedDSFile: nil,
                        generatedDSSHA256: nil,
                        reason: reason
                    )
                )
            }
        }

        let receipt = SpikeCommandReceipt(
            command: command,
            archetype: document.archetype.rawValue,
            appName: document.app.name,
            bundleId: document.app.bundleId,
            outputDirectory: outRoot.path,
            uiIRFile: uiIRURL.path,
            tokensFile: tokensURL.path,
            targets: targetSummaries,
            emittedCount: emittedCount,
            unsupportedCount: unsupportedCount
        )

        let exitCode: Int32 = ((emittedCount == 0 && unsupportedCount > 0) || (strictTargets && unsupportedCount > 0)) ? 1 : 0

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
        }

        var lines: [String] = [
            "[\(command)] '\(document.app.name)' (\(document.archetype.rawValue)) -> \(outRoot.path)",
        ]
        for item in targetSummaries {
            if item.status == "EMITTED" {
                let ds = item.generatedDSFile ?? ""
                lines.append("  [\(item.platform)] EMITTED \(item.fileCount) file(s) (\(ds)) -> \(item.outputDirectory ?? "")")
            } else {
                lines.append("  [\(item.platform)] UNSUPPORTED: \(item.reason ?? "Unsupported target")")
            }
        }
        lines.append("Summary: \(emittedCount) emitted, \(unsupportedCount) unsupported")
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: exitCode)
    }
}
