import Darwin
import FaberProtocol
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

        // Open with O_NOFOLLOW and verify regular file + size directly on the fd (no stat-then-read TOCTOU).
        let sourceFD = open(sourceURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard sourceFD >= 0 else {
            let errNo = errno
            let code = StageKernelBridge.hotSwapGate(
                extIsSwift: true,
                hasImportSwiftUI: true,
                hasForbiddenCall: false,
                fileBytes: 0,
                compileOK: false
            )
            let msg = (errNo == ELOOP)
                ? "Hot-swap input must not be a symlink."
                : "Unable to open hot-swap file (errno=\(errNo))."
            return failure(code: code, sourcePath: sourceURL.path, error: msg)
        }
        defer { close(sourceFD) }

        var st = stat()
        guard fstat(sourceFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0 else {
            let code = StageKernelBridge.hotSwapGate(
                extIsSwift: true,
                hasImportSwiftUI: true,
                hasForbiddenCall: false,
                fileBytes: 0,
                compileOK: false
            )
            return failure(code: code, sourcePath: sourceURL.path, error: "Hot-swap input must be a regular file.")
        }
        let byteCount = UInt64(st.st_size)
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

        let maxBytesInt = Int(StageKernelBridge.maxHotSwapBytes)
        var rawData = Data()
        rawData.reserveCapacity(Int(byteCount))
        var readBuf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let remaining = maxBytesInt - rawData.count
            let toRead = min(readBuf.count, remaining + 1)
            let n = Darwin.read(sourceFD, &readBuf, toRead)
            if n < 0 {
                if errno == EINTR { continue }
                let code = StageKernelBridge.hotSwapGate(
                    extIsSwift: true,
                    hasImportSwiftUI: true,
                    hasForbiddenCall: false,
                    fileBytes: 0,
                    compileOK: false
                )
                return failure(code: code, sourcePath: sourceURL.path, error: "Failed reading hot-swap file (errno=\(errno)).")
            }
            if n == 0 { break }
            rawData.append(contentsOf: readBuf[0..<n])
            if UInt64(rawData.count) > StageKernelBridge.maxHotSwapBytes {
                let code = StageKernelBridge.hotSwapGate(
                    extIsSwift: true,
                    hasImportSwiftUI: true,
                    hasForbiddenCall: false,
                    fileBytes: UInt64(rawData.count),
                    compileOK: true
                )
                return failure(
                    code: code,
                    sourcePath: sourceURL.path,
                    error: "Hot-swap file size (\(rawData.count) bytes) must be within 1...\(StageKernelBridge.maxHotSwapBytes) bytes."
                )
            }
        }
        let actualBytes = UInt64(rawData.count)
        let source = String(data: rawData, encoding: .utf8) ?? ""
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
            try FileManager.default.createDirectory(
                at: workDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            guard chmod(workDir.path, 0o700) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
            }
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

        let sourceSnapshotFile = workDir.appendingPathComponent("HotSwapSource.swift")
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
            try writePrivateFile(rawData, to: sourceSnapshotFile)
            try writePrivateFile(Data(hostCode.utf8), to: hostFile)
        } catch {
            return failure(code: 5, sourcePath: sourceURL.path, viewType: viewType, error: "Failed to write host harness: \(error.localizedDescription)")
        }

        let cLog = workDir.appendingPathComponent("swiftc.log")
        let compileResult = runWithTimeout(
            executableURL: URL(fileURLWithPath: "/usr/bin/swiftc"),
            arguments: [
                "-parse-as-library",
                "-swift-version", "6",
                sourceSnapshotFile.path,
                hostFile.path,
                "-o", binFile.path,
            ],
            logURL: cLog,
            timeoutSeconds: compileTimeoutSeconds,
            environment: compilerEnvironment(workDir: workDir)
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

        let sandboxProfile = makeSandboxProfile(workDir: workDir, outputDir: resolvedOutDir, binaryPath: binFile.path)
        let runLog = workDir.appendingPathComponent("run.log")
        let runResult = runWithTimeout(
            executableURL: URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
            arguments: ["-p", sandboxProfile, binFile.path],
            logURL: runLog,
            timeoutSeconds: runTimeoutSeconds,
            environment: sandboxEnvironment(workDir: workDir)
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

    private static func writePrivateFile(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                guard n > 0 else { throw POSIXError(.EIO) }
                written += n
            }
        }
    }

    private static func compilerEnvironment(workDir: URL) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "PATH": current["PATH"] ?? "/usr/bin:/bin",
            "TMPDIR": workDir.path,
        ]
        for key in ["HOME", "DEVELOPER_DIR", "SDKROOT", "TOOLCHAINS", "LANG", "LC_ALL"] {
            if let value = current[key], !value.isEmpty {
                env[key] = value
            }
        }
        return env
    }

    private static func sandboxEnvironment(workDir: URL) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin",
            "HOME": workDir.path,
            "TMPDIR": workDir.path,
        ]
    }

    static func makeSandboxProfile(workDir: URL, outputDir: URL, binaryPath: String? = nil) -> String {
        let workEsc = sandboxLiteral(canonicalPath(workDir))
        let outEsc = sandboxLiteral(canonicalPath(outputDir))
        let binEsc = sandboxLiteral(canonicalPath(URL(fileURLWithPath: binaryPath ?? workDir.appendingPathComponent("faber-stage-hotswap").path)))
        let homeReal = canonicalPath(FaberEnvironment.systemHomeDirectory)
        let homeEsc = sandboxLiteral(homeReal)
        var lines: [String] = [
            "(version 1)",
            "(deny default)",
            "(import \"system.sb\")",
            "(allow sysctl-read)",
            "(allow mach-lookup (global-name \"com.apple.system.logger\"))",
            "(allow file-read-metadata)",
            "(allow file-read* (literal \"/dev/null\") (literal \"/dev/urandom\") (literal \"/dev/random\") (literal \"/dev/dtracehelper\"))",
            "(allow file-read* (subpath \"/usr/lib\") (subpath \"/usr/share\") (subpath \"/System/Library\") (subpath \"/System/Volumes/Preboot/Cryptexes\") (subpath \"/Library/Apple\") (subpath \"/usr/bin\") (subpath \"/Library/Fonts\"))",
        ]
        for extra in [
            "/Applications/Xcode.app/Contents/Developer/usr/lib",
            "/Library/Developer/CommandLineTools/usr/lib",
        ] where FileManager.default.fileExists(atPath: extra) {
            lines.append("(allow file-read* (subpath \"\(sandboxLiteral(extra))\"))")
        }
        lines += [
            "(allow file-read* (subpath \"\(workEsc)\"))",
            "(allow file-write* (subpath \"\(workEsc)\") (subpath \"\(outEsc)\") (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))",
            "(deny process-fork)",
            "(deny process-exec)",
            "(allow process-exec (literal \"\(binEsc)\"))",
            "(deny network*)",
            "(deny file-read* (literal \"/etc/passwd\") (literal \"/private/etc/passwd\") (literal \"/etc/master.passwd\") (literal \"/private/etc/master.passwd\") (literal \"\(workEsc)/.env\"))",
            "(deny file-read* (subpath \"\(homeEsc)/.ssh\") (subpath \"\(homeEsc)/.aws\") (subpath \"\(homeEsc)/.gnupg\") (subpath \"\(homeEsc)/.env\") (subpath \"\(homeEsc)/.faber\"))",
        ]
        return lines.joined(separator: "\n")
    }

    private static func sandboxLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    struct ProcessOutcome: Sendable {
        let exitCode: Int32
        let timedOut: Bool
        let output: String
    }

    static func runWithTimeout(
        executableURL: URL,
        arguments: [String],
        logURL: URL,
        timeoutSeconds: TimeInterval,
        environment: [String: String] = ["PATH": "/usr/bin:/bin"]
    ) -> ProcessOutcome {
        let logFD = open(logURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard logFD >= 0 else {
            return ProcessOutcome(exitCode: -1, timedOut: false, output: "Failed to open log file (errno=\(errno)).")
        }

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            close(logFD)
            return ProcessOutcome(exitCode: -1, timedOut: false, output: "Failed to init spawn file actions.")
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, logFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, logFD, STDERR_FILENO)

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            close(logFD)
            return ProcessOutcome(exitCode: -1, timedOut: false, output: "Failed to init spawn attributes.")
        }
        defer { posix_spawnattr_destroy(&attr) }
        _ = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        _ = posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings = [executableURL.path] + arguments
        var cArgs: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgs.append(nil)
        defer { cArgs.forEach { if let p = $0 { free(p) } } }

        let envStrings = environment.map { "\($0.key)=\($0.value)" }.sorted()
        var cEnv: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        cEnv.append(nil)
        defer { cEnv.forEach { if let p = $0 { free(p) } } }

        var pid: pid_t = 0
        let spawnRC = cArgs.withUnsafeMutableBufferPointer { argBuf in
            cEnv.withUnsafeMutableBufferPointer { envBuf in
                posix_spawn(&pid, executableURL.path, &fileActions, &attr, argBuf.baseAddress, envBuf.baseAddress)
            }
        }
        close(logFD)
        guard spawnRC == 0, pid > 0 else {
            return ProcessOutcome(exitCode: -1, timedOut: false, output: "posix_spawn failed (errno=\(spawnRC)).")
        }

        let childPID = pid
        let done = DispatchSemaphore(value: 0)
        // Use waitid(WNOWAIT) so the child remains an unreaped zombie until any timeout
        // escalation finishes killing -childPID, preventing PGID reuse races.
        DispatchQueue.global(qos: .userInitiated).async {
            var info = siginfo_t()
            while true {
                let waited = waitid(P_PID, id_t(childPID), &info, WEXITED | WNOWAIT)
                if waited < 0 && errno == EINTR { continue }
                break
            }
            done.signal()
        }

        let waitResult = done.wait(timeout: .now() + timeoutSeconds)
        var timedOut = false
        if waitResult == .timedOut {
            timedOut = true
            _ = kill(-childPID, SIGTERM)
            let leaderExitedOnTerm = (done.wait(timeout: .now() + 2) == .success)
            // Always escalate SIGKILL to the full process group on timeout so descendants
            // that ignore SIGTERM cannot outlive a leader that exited on SIGTERM.
            _ = kill(-childPID, SIGKILL)
            if !leaderExitedOnTerm {
                _ = done.wait(timeout: .now() + 1)
            }
        }
        var rawStatus: Int32 = -1
        while true {
            let reaped = waitpid(childPID, &rawStatus, 0)
            if reaped < 0 && errno == EINTR { continue }
            if reaped != childPID { rawStatus = -1 }
            break
        }
        let exitCode: Int32
        if timedOut {
            exitCode = -1
        } else if rawStatus < 0 {
            exitCode = -1
        } else if (rawStatus & 0x7f) == 0 {
            exitCode = (rawStatus >> 8) & 0xff
        } else {
            exitCode = 128 + (rawStatus & 0x7f)
        }
        let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        return ProcessOutcome(exitCode: exitCode, timedOut: timedOut, output: output)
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
