import FaberStageCore
import FaberStageRenderer
import Foundation

enum StageCommand: Equatable, Sendable {
    case validate(path: String, variant: String?, theme: StageTheme?, locale: StageLocale?, json: Bool)
    case variants(path: String, locale: StageLocale?, json: Bool)
    case export(path: String, variant: String?, locale: StageLocale?, outPath: String?, json: Bool)
    case render(
        path: String,
        variant: String?,
        theme: String?,
        locale: StageLocale?,
        outPath: String,
        mode: String,
        json: Bool
    )
    case demo(outDir: String, json: Bool)
    case hotSwap(
        sourcePath: String,
        outPath: String?,
        theme: StageTheme,
        width: Int,
        height: Int,
        scale: Int,
        compileOnly: Bool,
        trustLocalSwift: Bool,
        json: Bool
    )
}

enum StageCommands {
    static func helpText() -> String {
        """
        Usage:
          faber stage validate <file.mock.json|yaml> [--variant <id>] [--theme light|dark] [--locale en|zh|ja] [--json]
          faber stage variants <file.mock.json|yaml> [--locale en|zh|ja] [--json]
          faber stage export <file.mock.json|yaml> [--variant <id>] [--locale en|zh|ja] [--out <View.swift>] [--json]
          faber stage render <file.mock.json|yaml> [--variant <id|all>] [--theme light|dark|all] [--locale en|zh|ja] --out <path> [--mode headless] [--json]
          faber stage demo [--out <dir>] [--json]
          faber stage hot-swap <View.swift> --trust-local-swift [--out <png>] [--theme light|dark] [--width 1120] [--height 720] [--scale 2] [--compile-only] [--json]

        Faber Stage is a CLI-first native macOS 26/27 SwiftUI UX/UI mocking studio backed by
        the formally proved `stage_mock` Rattle T2 kernel (zero HTML, zero fake wireframes).
        """
    }

    static func parse(_ arguments: [String]) throws -> CLICommand {
        guard let sub = arguments.first else {
            return .help(subcommand: "stage")
        }
        if sub == "--help" || sub == "-h" || sub == "help" {
            return .help(subcommand: "stage")
        }
        let rest = Array(arguments.dropFirst())
        switch sub {
        case "validate":
            return .stage(try parseValidate(rest))
        case "variants":
            return .stage(try parseVariants(rest))
        case "export":
            return .stage(try parseExport(rest))
        case "render":
            return .stage(try parseRender(rest))
        case "demo":
            return .stage(try parseDemo(rest))
        case "hot-swap":
            return .stage(try parseHotSwap(rest))
        default:
            throw CLIError.usage("Unknown stage subcommand '\(sub)'. Run 'faber stage --help' for usage.")
        }
    }

    static func run(_ command: StageCommand) -> CLIOutput {
        switch command {
        case .validate(let path, let variant, let theme, let locale, let json):
            return runValidate(path: path, variant: variant, theme: theme, locale: locale, json: json)
        case .variants(let path, let locale, let json):
            return runVariants(path: path, locale: locale, json: json)
        case .export(let path, let variant, let locale, let outPath, let json):
            return runExport(path: path, variant: variant, locale: locale, outPath: outPath, json: json)
        case .render(let path, let variant, let theme, let locale, let outPath, let mode, let json):
            return runRender(path: path, variant: variant, theme: theme, locale: locale, outPath: outPath, mode: mode, json: json)
        case .demo(let outDir, let json):
            return runDemo(outDir: outDir, json: json)
        case .hotSwap(let sourcePath, let outPath, let theme, let width, let height, let scale, let compileOnly, let trustLocalSwift, let json):
            return runHotSwap(
                sourcePath: sourcePath,
                outPath: outPath,
                theme: theme,
                width: width,
                height: height,
                scale: scale,
                compileOnly: compileOnly,
                trustLocalSwift: trustLocalSwift,
                json: json
            )
        }
    }

    // MARK: - Subcommand Parsers

    private static func parseValidate(_ args: [String]) throws -> StageCommand {
        var path: String?
        var variant: String?
        var theme: StageTheme?
        var locale: StageLocale?
        var json = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--json": json = true
            case "--variant":
                i += 1
                guard i < args.count else { throw CLIError.usage("--variant requires a value.") }
                variant = args[i]
            case "--theme":
                i += 1
                guard i < args.count, let parsed = StageTheme(rawValue: args[i].lowercased()) else {
                    throw CLIError.usage("--theme must be 'light' or 'dark'.")
                }
                theme = parsed
            case "--locale":
                i += 1
                guard i < args.count, let parsed = StageLocale(rawValue: args[i].lowercased()) else {
                    throw CLIError.usage("--locale must be 'en', 'zh', or 'ja'.")
                }
                locale = parsed
            default:
                if args[i].hasPrefix("-") { throw CLIError.usage("Unknown option '\(args[i])'.") }
                path = args[i]
            }
            i += 1
        }
        guard let path else { throw CLIError.usage("Usage: faber stage validate <file.mock.json|yaml> [--json]") }
        return .validate(path: path, variant: variant, theme: theme, locale: locale, json: json)
    }

    private static func parseVariants(_ args: [String]) throws -> StageCommand {
        var path: String?
        var locale: StageLocale?
        var json = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--json": json = true
            case "--locale":
                i += 1
                guard i < args.count, let parsed = StageLocale(rawValue: args[i].lowercased()) else {
                    throw CLIError.usage("--locale must be 'en', 'zh', or 'ja'.")
                }
                locale = parsed
            default:
                if args[i].hasPrefix("-") { throw CLIError.usage("Unknown option '\(args[i])'.") }
                path = args[i]
            }
            i += 1
        }
        guard let path else { throw CLIError.usage("Usage: faber stage variants <file.mock.json|yaml> [--json]") }
        return .variants(path: path, locale: locale, json: json)
    }

    private static func parseExport(_ args: [String]) throws -> StageCommand {
        var path: String?
        var variant: String?
        var locale: StageLocale?
        var outPath: String?
        var json = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--json": json = true
            case "--variant":
                i += 1
                guard i < args.count else { throw CLIError.usage("--variant requires a value.") }
                variant = args[i]
            case "--locale":
                i += 1
                guard i < args.count, let parsed = StageLocale(rawValue: args[i].lowercased()) else {
                    throw CLIError.usage("--locale must be 'en', 'zh', or 'ja'.")
                }
                locale = parsed
            case "--out":
                i += 1
                guard i < args.count else { throw CLIError.usage("--out requires a path.") }
                outPath = args[i]
            default:
                if args[i].hasPrefix("-") { throw CLIError.usage("Unknown option '\(args[i])'.") }
                path = args[i]
            }
            i += 1
        }
        guard let path else { throw CLIError.usage("Usage: faber stage export <file.mock.json|yaml> [--variant <id>] [--out <View.swift>] [--json]") }
        return .export(path: path, variant: variant, locale: locale, outPath: outPath, json: json)
    }

    private static func parseRender(_ args: [String]) throws -> StageCommand {
        var path: String?
        var variant: String?
        var theme: String?
        var locale: StageLocale?
        var outPath: String?
        var mode = "headless"
        var json = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--json": json = true
            case "--variant":
                i += 1
                guard i < args.count else { throw CLIError.usage("--variant requires a value.") }
                variant = args[i]
            case "--theme":
                i += 1
                guard i < args.count else { throw CLIError.usage("--theme requires 'light', 'dark', or 'all'.") }
                theme = args[i].lowercased()
            case "--locale":
                i += 1
                guard i < args.count, let parsed = StageLocale(rawValue: args[i].lowercased()) else {
                    throw CLIError.usage("--locale must be 'en', 'zh', or 'ja'.")
                }
                locale = parsed
            case "--out":
                i += 1
                guard i < args.count else { throw CLIError.usage("--out requires a path.") }
                outPath = args[i]
            case "--mode":
                i += 1
                guard i < args.count else { throw CLIError.usage("--mode requires 'headless' or 'window'.") }
                mode = args[i].lowercased()
                guard mode == "headless" || mode == "window" else {
                    throw CLIError.usage("--mode must be 'headless' or 'window'.")
                }
            default:
                if args[i].hasPrefix("-") { throw CLIError.usage("Unknown option '\(args[i])'.") }
                path = args[i]
            }
            i += 1
        }
        guard let path, let outPath else {
            throw CLIError.usage("Usage: faber stage render <file.mock.json|yaml> --out <dir-or-png> [--variant A|all] [--theme light|dark|all] [--locale en|zh|ja] [--mode headless] [--json]")
        }
        return .render(path: path, variant: variant, theme: theme, locale: locale, outPath: outPath, mode: mode, json: json)
    }

    private static func parseDemo(_ args: [String]) throws -> StageCommand {
        var outDir = "examples/stage-demos"
        var json = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--json": json = true
            case "--out":
                i += 1
                guard i < args.count else { throw CLIError.usage("--out requires a directory path.") }
                outDir = args[i]
            default:
                throw CLIError.usage("Unknown option '\(args[i])'.")
            }
            i += 1
        }
        return .demo(outDir: outDir, json: json)
    }

    private static func parseHotSwap(_ args: [String]) throws -> StageCommand {
        var sourcePath: String?
        var outPath: String?
        var theme: StageTheme = .light
        var width = 1120
        var height = 720
        var scale = 2
        var compileOnly = false
        var trustLocalSwift = false
        var json = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--json": json = true
            case "--compile-only": compileOnly = true
            case "--trust-local-swift": trustLocalSwift = true
            case "--out":
                i += 1
                guard i < args.count else { throw CLIError.usage("--out requires a PNG path.") }
                outPath = args[i]
            case "--theme":
                i += 1
                guard i < args.count, let parsed = StageTheme(rawValue: args[i].lowercased()) else {
                    throw CLIError.usage("--theme must be 'light' or 'dark'.")
                }
                theme = parsed
            case "--width":
                i += 1
                guard i < args.count, let v = Int(args[i]) else { throw CLIError.usage("--width requires an integer.") }
                width = v
            case "--height":
                i += 1
                guard i < args.count, let v = Int(args[i]) else { throw CLIError.usage("--height requires an integer.") }
                height = v
            case "--scale":
                i += 1
                guard i < args.count, let v = Int(args[i]) else { throw CLIError.usage("--scale requires an integer.") }
                scale = v
            default:
                if args[i].hasPrefix("-") { throw CLIError.usage("Unknown option '\(args[i])'.") }
                sourcePath = args[i]
            }
            i += 1
        }
        guard let sourcePath else {
            throw CLIError.usage("Usage: faber stage hot-swap <View.swift> --trust-local-swift [--out <png>] [--theme light|dark] [--compile-only] [--json]")
        }
        return .hotSwap(
            sourcePath: sourcePath,
            outPath: outPath,
            theme: theme,
            width: width,
            height: height,
            scale: scale,
            compileOnly: compileOnly,
            trustLocalSwift: trustLocalSwift,
            json: json
        )
    }

    // MARK: - Execution

    private static func runValidate(path: String, variant: String?, theme: StageTheme?, locale: StageLocale?, json: Bool) -> CLIOutput {
        do {
            let doc = try StageDocumentLoader.load(from: URL(fileURLWithPath: path))
            let report = StageDocumentLoader.validate(doc, requestedVariantID: variant, overrideTheme: theme, overrideLocale: locale)
            let code: Int32 = report.ok ? 0 : 1
            if json {
                return CLIOutput(stdout: encode(report) + "\n", stderr: "", exitCode: code)
            }
            if report.ok {
                return CLIOutput(stdout: "OK: '\(doc.id)' valid (\(report.variantStats.count) variants, active=\(report.activeVariantID ?? "none"))\n", stderr: "", exitCode: 0)
            }
            return CLIOutput(stdout: "", stderr: report.errors.joined(separator: "\n") + "\n", exitCode: 1)
        } catch {
            return errorOutput(error.localizedDescription, json: json)
        }
    }

    private struct VariantSummaryRow: Codable {
        let id: String
        let label: String
        let summary: String
        let nodeCount: Int
        let maxDepth: Int
        let active: Bool
    }

    private struct VariantsPayload: Codable {
        let ok: Bool
        let screenID: String
        let locale: String
        let activeVariant: String?
        let variants: [VariantSummaryRow]
    }

    private static func runVariants(path: String, locale: StageLocale?, json: Bool) -> CLIOutput {
        do {
            let doc = try StageDocumentLoader.load(from: URL(fileURLWithPath: path))
            let effectiveLocale = locale ?? StageLocale(rawValue: doc.locale) ?? .en
            let report = StageDocumentLoader.validate(doc, overrideLocale: effectiveLocale)
            let rows = zip(doc.variants, report.variantStats).map { variant, stat in
                VariantSummaryRow(
                    id: variant.id,
                    label: variant.resolvedLabel(for: effectiveLocale),
                    summary: variant.resolvedSummary(for: effectiveLocale),
                    nodeCount: stat.nodeCount,
                    maxDepth: stat.maxDepth,
                    active: variant.id == report.activeVariantID
                )
            }
            let payload = VariantsPayload(
                ok: report.ok,
                screenID: doc.id,
                locale: effectiveLocale.rawValue,
                activeVariant: report.activeVariantID,
                variants: rows
            )
            if json {
                return CLIOutput(stdout: encode(payload) + "\n", stderr: "", exitCode: report.ok ? 0 : 1)
            }
            let lines = rows.map { "\($0.active ? "*" : " ") \($0.id)  \($0.label)  (\($0.nodeCount) nodes, depth \($0.maxDepth))" }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: report.ok ? 0 : 1)
        } catch {
            return errorOutput(error.localizedDescription, json: json)
        }
    }

    private static func runExport(path: String, variant: String?, locale: StageLocale?, outPath: String?, json: Bool) -> CLIOutput {
        do {
            let doc = try StageDocumentLoader.load(from: URL(fileURLWithPath: path))
            let result = FaberStageSwiftUICodegen.export(document: doc, variantID: variant, locale: locale)
            if result.ok, let outPath {
                let url = URL(fileURLWithPath: outPath)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try result.source.write(to: url, atomically: true, encoding: .utf8)
            }
            if json {
                return CLIOutput(stdout: encode(result) + "\n", stderr: "", exitCode: result.ok ? 0 : 1)
            }
            if result.ok {
                return CLIOutput(stdout: outPath != nil ? "Exported \(result.structName) to \(outPath!)\n" : result.source, stderr: "", exitCode: 0)
            }
            return CLIOutput(stdout: "", stderr: (result.error ?? "Export failed") + "\n", exitCode: 1)
        } catch {
            return errorOutput(error.localizedDescription, json: json)
        }
    }

    private struct RenderPayload: Codable {
        let ok: Bool
        let screenID: String
        let artifacts: [StageRenderArtifact]
    }

    private static func runRender(
        path: String,
        variant: String?,
        theme: String?,
        locale: StageLocale?,
        outPath: String,
        mode: String,
        json: Bool
    ) -> CLIOutput {
        if mode == "window" {
            return errorOutput(
                "WindowServer mode must run explicitly via the standalone Stage Preview SwiftUI host on an idle Mac mini (never hijacks the active desktop).",
                json: json,
                exitCode: 3
            )
        }
        do {
            let doc = try StageDocumentLoader.load(from: URL(fileURLWithPath: path))
            let effectiveLocale = locale ?? StageLocale(rawValue: doc.locale) ?? .en
            let report = StageDocumentLoader.validate(doc, overrideLocale: effectiveLocale)
            guard report.ok else {
                return errorOutput(report.errors.joined(separator: "; "), json: json)
            }

            let targetVariants: [StageVariant]
            if variant?.lowercased() == "all" {
                targetVariants = doc.variants
            } else {
                let id = variant ?? report.activeVariantID ?? doc.activeVariant
                guard let found = doc.variants.first(where: { $0.id == id }) else {
                    return errorOutput("Variant '\(id)' not found in '\(doc.id)'.", json: json)
                }
                targetVariants = [found]
            }

            let targetThemes: [StageTheme]
            switch theme ?? doc.theme {
            case "all": targetThemes = [.light, .dark]
            case "dark": targetThemes = [.dark]
            case "light": targetThemes = [.light]
            default: return errorOutput("Theme must be 'light', 'dark', or 'all'.", json: json)
            }

            let singleOutput = targetVariants.count == 1 && targetThemes.count == 1 && outPath.lowercased().hasSuffix(".png")
            let artifacts = try renderHeadlessBatch(
                document: doc,
                variants: targetVariants,
                themes: targetThemes,
                locale: effectiveLocale,
                outPath: outPath,
                singleFile: singleOutput
            )
            let payload = RenderPayload(ok: true, screenID: doc.id, artifacts: artifacts)
            if json {
                return CLIOutput(stdout: encode(payload) + "\n", stderr: "", exitCode: 0)
            }
            return CLIOutput(stdout: artifacts.map(\.outputPath).joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
        } catch {
            return errorOutput(error.localizedDescription, json: json)
        }
    }

    private static func renderHeadlessBatch(
        document: StageMockDocument,
        variants: [StageVariant],
        themes: [StageTheme],
        locale: StageLocale,
        outPath: String,
        singleFile: Bool
    ) throws -> [StageRenderArtifact] {
        let perform: @MainActor () throws -> [StageRenderArtifact] = {
            var rendered: [StageRenderArtifact] = []
            let outDirURL = URL(fileURLWithPath: outPath, isDirectory: true)
            for v in variants {
                for t in themes {
                    let url: URL
                    if singleFile {
                        url = URL(fileURLWithPath: outPath)
                    } else {
                        url = try FaberStageRendererHost.safeBatchOutputURL(
                            directory: outDirURL,
                            documentID: document.id,
                            variantID: v.id,
                            theme: t,
                            locale: locale
                        )
                    }
                    let artifact = try FaberStageRendererHost.renderHeadlessPNG(
                        document: document,
                        variant: v,
                        theme: t,
                        locale: locale,
                        outputURL: url
                    )
                    rendered.append(artifact)
                }
            }
            return rendered
        }
        if Thread.isMainThread {
            return try MainActor.assumeIsolated(perform)
        }
        return try DispatchQueue.main.sync {
            try MainActor.assumeIsolated(perform)
        }
    }

    private struct DemoPayload: Codable {
        let ok: Bool
        let mockPath: String
        let exportedSwift: [String]
        let variantCount: Int
    }

    private static func runDemo(outDir: String, json: Bool) -> CLIOutput {
        do {
            let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let doc = FaberStageDemoCatalog.healthStudioDocument()
            let mockURL = dirURL.appendingPathComponent("faber-health-studio.mock.json")
            try StageDocumentLoader.encode(doc).write(to: mockURL, options: .atomic)

            var exported: [String] = []
            for variant in doc.variants {
                let res = FaberStageSwiftUICodegen.export(document: doc, variantID: variant.id, locale: .en)
                guard res.ok else {
                    return errorOutput(res.error ?? "Demo export failed for variant \(variant.id).", json: json)
                }
                let swiftURL = dirURL.appendingPathComponent("FaberHealthStudio\(variant.id)View.swift")
                try res.source.write(to: swiftURL, atomically: true, encoding: .utf8)
                exported.append(swiftURL.path)
            }
            let payload = DemoPayload(
                ok: true,
                mockPath: mockURL.path,
                exportedSwift: exported,
                variantCount: doc.variants.count
            )
            if json {
                return CLIOutput(stdout: encode(payload) + "\n", stderr: "", exitCode: 0)
            }
            return CLIOutput(stdout: "Wrote demo mock to \(mockURL.path) and \(exported.count) SwiftUI views.\n", stderr: "", exitCode: 0)
        } catch {
            return errorOutput(error.localizedDescription, json: json)
        }
    }

    private static func runHotSwap(
        sourcePath: String,
        outPath: String?,
        theme: StageTheme,
        width: Int,
        height: Int,
        scale: Int,
        compileOnly: Bool,
        trustLocalSwift: Bool,
        json: Bool
    ) -> CLIOutput {
        let res = FaberStageHotSwap.validateAndCompile(
            sourceURL: URL(fileURLWithPath: sourcePath),
            outputPNG: outPath.map { URL(fileURLWithPath: $0) },
            theme: theme,
            width: width,
            height: height,
            scale: scale,
            compileOnly: compileOnly,
            trustLocalSwift: trustLocalSwift
        )
        if json {
            return CLIOutput(stdout: encode(res) + "\n", stderr: "", exitCode: res.ok ? 0 : 1)
        }
        if res.ok {
            return CLIOutput(stdout: res.outputPNG ?? res.binaryPath ?? "OK\n", stderr: "", exitCode: 0)
        }
        return CLIOutput(stdout: "", stderr: (res.error ?? "Hot-swap failed") + "\n" + (res.compilerStderr ?? ""), exitCode: 1)
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false,\"error\":\"JSON encoding failed\"}"
        }
        return string
    }

    private struct CLIErrorPayload: Encodable {
        let ok: Bool
        let error: String
    }

    private static func errorOutput(_ message: String, json: Bool, exitCode: Int32 = 1) -> CLIOutput {
        if json {
            let encoded = encode(CLIErrorPayload(ok: false, error: message))
            return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: exitCode)
        }
        return CLIOutput(stdout: "", stderr: "faber stage: \(message)\n", exitCode: exitCode)
    }
}
