import Foundation

/// Method 2: Single-file SwiftUI hot-swap safety gate & `swiftc` compiler wrapper.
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
        compileOnly: Bool = false
    ) -> StageHotSwapResult {
        let extIsSwift = sourceURL.pathExtension.lowercased() == "swift"
        let rawData = try? Data(contentsOf: sourceURL)
        let byteCount = UInt64(rawData?.count ?? 0)
        let source = rawData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let hasImportSwiftUI = source.contains("import SwiftUI")
        let forbiddenHit = forbiddenTokens.first { source.contains($0) }

        let preCode = StageKernelBridge.hotSwapGate(
            extIsSwift: extIsSwift,
            hasImportSwiftUI: hasImportSwiftUI,
            hasForbiddenCall: forbiddenHit != nil,
            fileBytes: byteCount,
            compileOK: true
        )
        if preCode != 0 {
            let reason: String
            switch preCode {
            case 1: reason = "Hot-swap input must be a .swift file."
            case 2: reason = "Hot-swap file must contain 'import SwiftUI'."
            case 3: reason = "Hot-swap file contains forbidden token '\(forbiddenHit ?? "unknown")'."
            case 4: reason = "Hot-swap file size (\(byteCount) bytes) must be within 1...262144 bytes."
            default: reason = "Hot-swap rejected by stage_hotswap_gate (code \(preCode))."
            }
            return StageHotSwapResult(
                ok: false,
                gateCode: preCode,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: nil,
                compilerStderr: nil,
                error: reason
            )
        }

        guard let viewType = detectPrimaryViewType(in: source) else {
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: nil,
                compilerStderr: nil,
                error: "Could not find a 'struct <Name>: View' declaration in '\(sourceURL.lastPathComponent)'."
            )
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-stage-hotswap-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        } catch {
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: nil,
                error: "Failed to create hot-swap scratch directory: \(error.localizedDescription)"
            )
        }
        let hostFile = workDir.appendingPathComponent("HotSwapHost.swift")
        let binFile = workDir.appendingPathComponent("faber-stage-hotswap")
        let pngTarget = outputPNG?.path ?? ""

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
                        fputs("Failed to create PNG destination\\n", stderr)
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
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: nil,
                error: "Failed to write host harness: \(error.localizedDescription)"
            )
        }

        let cLog = workDir.appendingPathComponent("swiftc.log")
        FileManager.default.createFile(atPath: cLog.path, contents: nil)
        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compile.arguments = [
            "-parse-as-library",
            "-swift-version", "6",
            sourceURL.path,
            hostFile.path,
            "-o", binFile.path,
        ]
        guard let logHandle = try? FileHandle(forWritingTo: cLog) else {
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: nil,
                error: "Failed to open compiler log file."
            )
        }
        compile.standardOutput = logHandle
        compile.standardError = logHandle
        do {
            try compile.run()
            compile.waitUntilExit()
        } catch {
            try? logHandle.close()
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: error.localizedDescription,
                error: "Failed to launch swiftc."
            )
        }
        try? logHandle.close()
        let stderr = (try? String(contentsOf: cLog, encoding: .utf8)) ?? ""
        let postCode = StageKernelBridge.hotSwapGate(
            extIsSwift: true,
            hasImportSwiftUI: true,
            hasForbiddenCall: false,
            fileBytes: byteCount,
            compileOK: compile.terminationStatus == 0
        )
        guard postCode == 0 else {
            return StageHotSwapResult(
                ok: false,
                gateCode: postCode,
                sourcePath: sourceURL.path,
                binaryPath: nil,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: stderr,
                error: "Hot-swap SwiftUI compile failed."
            )
        }

        if compileOnly || outputPNG == nil {
            return StageHotSwapResult(
                ok: true,
                gateCode: 0,
                sourcePath: sourceURL.path,
                binaryPath: binFile.path,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: stderr.isEmpty ? nil : stderr,
                error: nil
            )
        }

        let runLog = workDir.appendingPathComponent("run.log")
        FileManager.default.createFile(atPath: runLog.path, contents: nil)
        let run = Process()
        run.executableURL = binFile
        guard let runHandle = try? FileHandle(forWritingTo: runLog) else {
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: binFile.path,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: nil,
                error: "Failed to open hot-swap runtime log."
            )
        }
        run.standardOutput = runHandle
        run.standardError = runHandle
        do {
            try run.run()
            run.waitUntilExit()
        } catch {
            try? runHandle.close()
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: binFile.path,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: error.localizedDescription,
                error: "Failed to execute compiled hot-swap binary."
            )
        }
        try? runHandle.close()
        let runErr = (try? String(contentsOf: runLog, encoding: .utf8)) ?? ""
        guard run.terminationStatus == 0, let outputPNG, FileManager.default.fileExists(atPath: outputPNG.path) else {
            return StageHotSwapResult(
                ok: false,
                gateCode: 5,
                sourcePath: sourceURL.path,
                binaryPath: binFile.path,
                outputPNG: nil,
                viewType: viewType,
                compilerStderr: runErr,
                error: "Hot-swap render failed."
            )
        }
        return StageHotSwapResult(
            ok: true,
            gateCode: 0,
            sourcePath: sourceURL.path,
            binaryPath: binFile.path,
            outputPNG: outputPNG.path,
            viewType: viewType,
            compilerStderr: nil,
            error: nil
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
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
