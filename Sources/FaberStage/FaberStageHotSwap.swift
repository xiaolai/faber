import Darwin
import Foundation

/// Method 2: Single-file SwiftUI hot-swap safety gate & `swiftc` compiler wrapper.
///
/// Security model:
/// - Executing arbitrary Swift source requires explicit caller opt-in (`trustLocalSwift: true`
///   / CLI `--trust-local-swift`).
/// - Compiled binaries execute inside `/usr/bin/sandbox-exec` denying network access and file
///   writes outside the scratch `workDir` and the requested output PNG directory.
/// - `forbiddenTokens` below is strictly **defense-in-depth** to catch obvious mistakes early;
///   it is NOT a substitute for explicit opt-in and OS sandboxing.
public struct StageHotSwapResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let gateCode: UInt64
    public let sourcePath: String
    public let binaryPath: String?
    public let outputPNG: String?
    public let viewType: String?
    public let compilerStderr: String?
    public let error: String?
}

public enum FaberStageHotSwap {
    private static let compileTimeoutSeconds: TimeInterval = 30
    private static let runTimeoutSeconds: TimeInterval = 15

    /// Defense-in-depth static token filter only (NOT a security boundary — see type docs).
    private static let forbiddenTokens: [String] = [
        "Process(",
        "NSTask",
        "system(",
        "popen(",
        "window.toolbar =",
        "hiddenTitleBar",
        "NSWindow(",
        "NSHostingView(",
        "URLSession",
    ]

    public static func validateAndCompile(
        sourceURL: URL,
        outputPNG: URL? = nil,
        theme: StageTheme = .light,
        width: Int = 1120,
        height: Int = 720,
        scale: Int = 2,
        compileOnly: Bool = false,
        trustLocalSwift: Bool = false
    ) -> StageHotSwapResult {
        let extIsSwift = sourceURL.pathExtension.lowercased() == "swift"
        guard extIsSwift else {
            let code = StageKernelBridge.hotSwapGate(
                extIsSwift: false,
                hasImportSwiftUI: false,
                hasForbiddenCall: false,
                fileBytes: 0,
                compileOK: false
            )
            return failure(code: code, sourcePath: sourceURL.path, error: "Hot-swap input must be a .swift file.")
        }

        // Check file type & size BEFORE loading bytes into memory.
        let byteCount: UInt64
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
            if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
                let code = StageKernelBridge.hotSwapGate(
                    extIsSwift: true,
                    hasImportSwiftUI: true,
                    hasForbiddenCall: false,
                    fileBytes: 0,
                    compileOK: false
                )
                return failure(code: code, sourcePath: sourceURL.path, error: "Hot-swap input must be a regular file.")
            }
            byteCount = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        } catch {
            let code = StageKernelBridge.hotSwapGate(
                extIsSwift: true,
                hasImportSwiftUI: true,
                hasForbiddenCall: false,
                fileBytes: 0,
                compileOK: false
            )
            return failure(code: code, sourcePath: sourceURL.path, error: "Unable to stat hot-swap file: \(error.localizedDescription)")
        }

        if byteCount == 0 || byteCount > StageKernelBridge.maxHotSwapBytes {
            let code = StageKernelBridge.hotSwapGate(
                extIsSwift: true,
                hasImportSwiftUI: true,
                hasForbiddenCall: false,
                fileBytes: byteCount,
                compileOK: true
            )
            return failure(
                code: code,
                sourcePath: sourceURL.path,
                error: "Hot-swap file size (\(byteCount) bytes) must be within 1...\(StageKernelBridge.maxHotSwapBytes) bytes."
            )
        }

        let rawData = try? Data(contentsOf: sourceURL)
        let actualBytes = UInt64(rawData?.count ?? 0)
        let source = rawData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let hasImportSwiftUI = source.contains("import SwiftUI")
        let forbiddenHit = forbiddenTokens.first { source.contains($0) }

        let preCode = StageKernelBridge.hotSwapGate(
            extIsSwift: extIsSwift,
            hasImportSwiftUI: hasImportSwiftUI,
            hasForbiddenCall: forbiddenHit != nil,
            fileBytes: actualBytes,
            compileOK: true
        )
        if preCode != 0 {
            let reason: String
            switch preCode {
            case 1: reason = "Hot-swap input must be a .swift file."
            case 2: reason = "Hot-swap file must contain 'import SwiftUI'."
            case 3: reason = "Hot-swap file contains forbidden token '\(forbiddenHit ?? "unknown")' (defense-in-depth)."
            case 4: reason = "Hot-swap file size (\(actualBytes) bytes) must be within 1...\(StageKernelBridge.maxHotSwapBytes) bytes."
            default: reason = "Hot-swap rejected by stage_hotswap_gate (code \(preCode))."
            }
            return failure(code: preCode, sourcePath: sourceURL.path, error: reason)
        }

        guard trustLocalSwift else {
            return failure(
                code: 3,
                sourcePath: sourceURL.path,
                error: "Compiling/running local Swift source requires explicit opt-in (--trust-local-swift)."
            )
        }

        let scaleX10: UInt64 = (1...3).contains(scale) ? UInt64(scale) * 10 : 0
        let viewportCode = StageKernelBridge.themeLocaleCheck(
            theme: theme.kernelCode,
            locale: 0,
            scaleX10: scaleX10,
            width: UInt64(max(0, width)),
            height: UInt64(max(0, height))
        )
        guard viewportCode == 0 else {
            return failure(code: 5, sourcePath: sourceURL.path, error: "Invalid hot-swap viewport/scale parameters (code \(viewportCode)).")
        }

        guard let viewType = detectPrimaryViewType(in: source) else {
            return failure(
                code: 5,
                sourcePath: sourceURL.path,
                error: "Could not find a 'struct <Name>: View' declaration in '\(sourceURL.lastPathComponent)'."
            )
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-stage-hotswap-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            return failure(
                code: 5,
                sourcePath: sourceURL.path,
                viewType: viewType,
                error: "Failed to create hot-swap scratch directory: \(error.localizedDescription)"
            )
        }
        defer {
            try? FileManager.default.removeItem(at: workDir)
        }

        let hostFile = workDir.appendingPathComponent("HotSwapHost.swift")
        let binFile = workDir.appendingPathComponent("faber-stage-hotswap")
        let resolvedOutDir: URL? = outputPNG.map { target in
            let parent = target.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            return URL(fileURLWithPath: canonicalPath(parent), isDirectory: true)
        }
        let pngTarget: String
        if let outputPNG, let resolvedOutDir {
            pngTarget = resolvedOutDir.appendingPathComponent(outputPNG.lastPathComponent).path
        } else {
            pngTarget = ""
        }

        let hostCode = """
        import Foundation
        import ImageIO
        import SwiftUI
        import UniformTypeIdentifiers

        @main
        enum HotSwapMain {
            @MainActor
            static func main() {
                let width: CGFloat = \(width)
                let height: CGFloat = \(height)
                let scale: CGFloat = \(scale)
                let scheme: ColorScheme = \(theme == .dark ? ".dark" : ".light")
                let view = \(viewType)()
                    .frame(width: width, height: height)
                    .environment(\\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = scale
                guard let cgImage = renderer.cgImage else {
                    fputs("ImageRenderer failed to render \(viewType)\\n", stderr)
                    exit(1)
                }
                let outPath = \(swiftLiteral(pngTarget))
                if !outPath.isEmpty {
                    let url = URL(fileURLWithPath: outPath)
                    try? FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    guard let dest = CGImageDestinationCreateWithURL(
                        url as CFURL,
                        UTType.png.identifier as CFString,
                        1,
                        nil
                    ) else {
                        fputs("Failed to create PNG destination: \\(outPath)\\n", stderr)
                        exit(1)
                    }
                    CGImageDestinationAddImage(dest, cgImage, nil)
                    guard CGImageDestinationFinalize(dest) else {
                        fputs("Failed to finalize PNG\\n", stderr)
                        exit(1)
                    }
                }
                print("ok " + String(cgImage.width) + "x" + String(cgImage.height))
            }
        }
        """

        do {
            try hostCode.write(to: hostFile, atomically: true, encoding: .utf8)
        } catch {
            return failure(code: 5, sourcePath: sourceURL.path, viewType: viewType, error: "Failed to write host harness: \(error.localizedDescription)")
        }

        let canonicalSourcePath = canonicalPath(sourceURL)
        guard canonicalSourcePath.hasPrefix("/") else {
            return failure(
                code: 5,
                sourcePath: sourceURL.path,
                viewType: viewType,
                error: "Hot-swap source path could not be canonicalized to an absolute path."
            )
        }

        let cLog = workDir.appendingPathComponent("swiftc.log")
        let compileResult = runWithTimeout(
            executableURL: URL(fileURLWithPath: "/usr/bin/swiftc"),
            arguments: [
                "-parse-as-library",
                "-swift-version", "6",
                canonicalSourcePath,
                hostFile.path,
                "-o", binFile.path,
            ],
            logURL: cLog,
            timeoutSeconds: compileTimeoutSeconds
        )
        let compileOK = compileResult.exitCode == 0 && !compileResult.timedOut
        let postCode = StageKernelBridge.hotSwapGate(
            extIsSwift: true,
            hasImportSwiftUI: true,
            hasForbiddenCall: false,
            fileBytes: actualBytes,
            compileOK: compileOK
        )
        guard postCode == 0 else {
            let reason = compileResult.timedOut
                ? "Hot-swap SwiftUI compile timed out after \(Int(compileTimeoutSeconds))s."
                : "Hot-swap SwiftUI compile failed."
            return failure(
                code: postCode,
                sourcePath: sourceURL.path,
                viewType: viewType,
                compilerStderr: compileResult.output,
                error: reason
            )
        }

        if compileOnly || outputPNG == nil {
            return StageHotSwapResult(
                ok: true,
                gateCode: 0,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: compileResult.output.isEmpty ? nil : compileResult.output,
                error: nil
            )
        }

        guard let outputPNG, let resolvedOutDir else {
            return failure(code: 5, sourcePath: sourceURL.path, viewType: viewType, error: "Missing output PNG path.")
        }

        let sandboxProfile = makeSandboxProfile(workDir: workDir, outputDir: resolvedOutDir)
        let runLog = workDir.appendingPathComponent("run.log")
        let runResult = runWithTimeout(
            executableURL: URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
            arguments: ["-p", sandboxProfile, binFile.path],
            logURL: runLog,
            timeoutSeconds: runTimeoutSeconds
        )
        guard !runResult.timedOut,
              runResult.exitCode == 0,
              FileManager.default.fileExists(atPath: outputPNG.path) else {
            let reason = runResult.timedOut
                ? "Hot-swap render timed out after \(Int(runTimeoutSeconds))s."
                : "Hot-swap sandboxed render failed."
            return failure(
                code: 5,
                sourcePath: sourceURL.path,
                viewType: viewType,
                compilerStderr: runResult.output,
                error: reason
            )
        }
        return StageHotSwapResult(
            ok: true,
            gateCode: 0,
            sourcePath: sourceURL.path,
            binaryPath: nil,
            outputPNG: outputPNG.path,
            viewType: viewType,
            compilerStderr: nil,
            error: nil
        )
    }

    private static func canonicalPath(_ url: URL) -> String {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return url.standardizedFileURL.path
    }

    private static func makeSandboxProfile(workDir: URL, outputDir: URL) -> String {
        let workEsc = sandboxLiteral(canonicalPath(workDir))
        let outEsc = sandboxLiteral(canonicalPath(outputDir))
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write*
            (subpath "\(workEsc)")
            (subpath "\(outEsc)")
            (literal "/dev/null"))
        """
    }

    private static func sandboxLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    private struct ProcessOutcome {
        let exitCode: Int32
        let timedOut: Bool
        let output: String
    }

    private static func runWithTimeout(
        executableURL: URL,
        arguments: [String],
        logURL: URL,
        timeoutSeconds: TimeInterval
    ) -> ProcessOutcome {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            return ProcessOutcome(exitCode: -1, timedOut: false, output: "Failed to open log file.")
        }
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments
        proc.standardOutput = logHandle
        proc.standardError = logHandle

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }

        do {
            try proc.run()
        } catch {
            try? logHandle.close()
            return ProcessOutcome(exitCode: -1, timedOut: false, output: error.localizedDescription)
        }

        let waitResult = done.wait(timeout: .now() + timeoutSeconds)
        var timedOut = false
        if waitResult == .timedOut {
            timedOut = true
            proc.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut {
                kill(proc.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 1)
            }
        }
        try? logHandle.close()
        let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        return ProcessOutcome(exitCode: timedOut ? -1 : proc.terminationStatus, timedOut: timedOut, output: output)
    }

    private static func failure(
        code: UInt64,
        sourcePath: String,
        viewType: String? = nil,
        compilerStderr: String? = nil,
        error: String
    ) -> StageHotSwapResult {
        StageHotSwapResult(
            ok: false,
            gateCode: code,
            sourcePath: sourcePath,
            binaryPath: nil,
            outputPNG: nil,
            viewType: viewType,
            compilerStderr: compilerStderr,
            error: error
        )
    }

    private static func detectPrimaryViewType(in source: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"\bstruct\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*View\b"#) else {
            return nil
        }
        let range = NSRange(source.startIndex..., in: source)
        guard let match = regex.firstMatch(in: source, range: range),
              let nameRange = Range(match.range(at: 1), in: source) else {
            return nil
        }
        return String(source[nameRange])
    }

    private static func swiftLiteral(_ value: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\n": escaped.append("\\n")
            case "\r": escaped.append("\\r")
            case "\t": escaped.append("\\t")
            case "\0": escaped.append("\\0")
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    escaped.append(String(format: "\\u{%X}", scalar.value))
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(escaped)\""
    }
}
