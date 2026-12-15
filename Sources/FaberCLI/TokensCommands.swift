import FaberSpecRegistry
import FaberTokens
import Foundation

// MARK: - Tokens JSON Receipts

struct TokensValidateReceipt: Codable, Sendable {
    let valid: Bool
    let input: String
    let tokenCount: Int
    let tokensSHA256: String?
    let parseError: String?
    let contrast: ContrastAuditReport?
    let craft: CraftValidationReport?
}

struct CompiledTokenFileSummary: Codable, Sendable {
    let ecosystem: String
    let fileName: String
    let outputPath: String
    let sha256: String
    let bytes: Int
}

struct TokensCompileReceipt: Codable, Sendable {
    let input: String
    let outputDirectory: String
    let tokenCount: Int
    let sourceTokensSHA256: String
    let artifacts: [CompiledTokenFileSummary]
}

// MARK: - Tokens Command Sub-enum

enum TokensSubcommand: Equatable, Sendable {
    case validate(inputPath: String, json: Bool)
    case compile(
        inputPath: String,
        ecosystems: [TokenEcosystem],
        outputDirectory: String,
        json: Bool
    )
}

// MARK: - Tokens Command Handlers

enum TokensCommands {
    static func run(_ subcommand: TokensSubcommand) throws -> CLIOutput {
        switch subcommand {
        case .validate(let inputPath, let json):
            return try runValidate(inputPath: inputPath, json: json)
        case .compile(let inputPath, let ecosystems, let outputDirectory, let json):
            return try runCompile(
                inputPath: inputPath,
                ecosystems: ecosystems,
                outputDirectory: outputDirectory,
                json: json
            )
        }
    }

    // MARK: - tokens validate

    private static func runValidate(inputPath: String, json: Bool) throws -> CLIOutput {
        let inputURL = URL(fileURLWithPath: inputPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            return try emitValidationFailure(
                inputPath: inputURL.path,
                message: "Tokens file not found at '\(inputURL.path)'.",
                json: json
            )
        }

        let resolved: ResolvedTokenSet
        do {
            let data = try Data(contentsOf: inputURL)
            let doc = try DTCGDocument(jsonData: data)
            resolved = try doc.resolve()
        } catch {
            return try emitValidationFailure(
                inputPath: inputURL.path,
                message: error.localizedDescription,
                json: json
            )
        }

        let contrastReport = ContrastAuditor().audit(tokens: resolved)
        let craftReport = TypographyCraftValidator().validate(tokens: resolved)
        let tokensSHA = TokenLockHash.canonicalTokensHash(for: resolved)
        let isValid = contrastReport.passed && craftReport.passed

        let receipt = TokensValidateReceipt(
            valid: isValid,
            input: inputURL.path,
            tokenCount: resolved.tokens.count,
            tokensSHA256: tokensSHA,
            parseError: nil,
            contrast: contrastReport,
            craft: craftReport
        )

        if json {
            return CLIOutput(
                stdout: try CLIRunner.encodeJSON(receipt) + "\n",
                stderr: "",
                exitCode: isValid ? 0 : 1
            )
        }

        if isValid {
            let summary = """
            VALID: \(inputURL.path)
              Tokens:   \(resolved.tokens.count) (sha256: \(tokensSHA))
              Contrast: PASS (\(contrastReport.findings.count) pair(s) checked)
              Craft:    PASS (0 violation(s))
            """
            return CLIOutput(stdout: summary + "\n", stderr: "", exitCode: 0)
        }

        var lines = ["INVALID: \(inputURL.path) (\(resolved.tokens.count) token(s))"]
        for finding in contrastReport.failedFindings {
            if let err = finding.missingTokenError {
                lines.append("  - [CONTRAST] \(finding.pairName): \(err)")
            } else {
                lines.append(
                    String(
                        format: "  - [CONTRAST] %@: WCAG %.2f (req %.2f), APCA Lc %.1f (req %.1f)",
                        finding.pairName,
                        finding.wcagRatio,
                        finding.wcagRequired,
                        finding.apcaLc,
                        finding.apcaRequired
                    )
                )
            }
        }
        for violation in craftReport.violations {
            lines.append("  - [\(violation.code)] \(violation.tokenPath): \(violation.message)")
        }
        return CLIOutput(stdout: "", stderr: lines.joined(separator: "\n") + "\n", exitCode: 1)
    }

    private static func emitValidationFailure(
        inputPath: String,
        message: String,
        json: Bool
    ) throws -> CLIOutput {
        if json {
            let receipt = TokensValidateReceipt(
                valid: false,
                input: inputPath,
                tokenCount: 0,
                tokensSHA256: nil,
                parseError: message,
                contrast: nil,
                craft: nil
            )
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 1)
        }
        return CLIOutput(stdout: "", stderr: "INVALID: \(inputPath)\n  - \(message)\n", exitCode: 1)
    }

    // MARK: - tokens compile

    private static func runCompile(
        inputPath: String,
        ecosystems: [TokenEcosystem],
        outputDirectory: String,
        json: Bool
    ) throws -> CLIOutput {
        let inputURL = URL(fileURLWithPath: inputPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            throw CLIError.runtime("Tokens file not found at '\(inputURL.path)'.")
        }

        let data = try Data(contentsOf: inputURL)
        let doc = try DTCGDocument(jsonData: data)
        let resolved = try doc.resolve()

        let outRoot = URL(fileURLWithPath: outputDirectory).standardizedFileURL
        try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

        let emitter = TokenEmitter()
        let sourceSHA = TokenLockHash.canonicalTokensHash(for: resolved)
        var summaries: [CompiledTokenFileSummary] = []

        for eco in ecosystems {
            let artifact = emitter.emit(tokens: resolved, ecosystem: eco)
            let destURL = outRoot.appendingPathComponent(artifact.fileName, isDirectory: false)
            let contentData = Data(artifact.content.utf8)
            try contentData.write(to: destURL, options: .atomic)

            summaries.append(
                CompiledTokenFileSummary(
                    ecosystem: eco.rawValue,
                    fileName: artifact.fileName,
                    outputPath: destURL.path,
                    sha256: artifact.sha256,
                    bytes: contentData.count
                )
            )
        }

        let receipt = TokensCompileReceipt(
            input: inputURL.path,
            outputDirectory: outRoot.path,
            tokenCount: resolved.tokens.count,
            sourceTokensSHA256: sourceSHA,
            artifacts: summaries
        )

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = [
            "Compiled \(resolved.tokens.count) token(s) -> \(outRoot.path) (source sha256: \(sourceSHA))",
        ]
        for item in summaries {
            lines.append("  [\(item.ecosystem)] \(item.fileName) (\(item.bytes) bytes, sha256: \(item.sha256.prefix(12))...)")
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }
}
