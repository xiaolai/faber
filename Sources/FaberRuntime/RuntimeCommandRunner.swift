import CryptoKit
import FaberProtocol
import Foundation

// MARK: - Subprocess & SSH Execution Abstraction

/// Specification for a single local or SSH-wrapped command invocation.
/// Uses argv arrays exclusively — never passes user input through local `/bin/sh -c`.
public struct RuntimeCommandSpec: Equatable, Hashable, Sendable {
    public let executable: String
    public let arguments: [String]
    public let workingDirectory: String?
    public let environment: [String: String]
    public let timeout: TimeInterval?

    public init(
        executable: String,
        arguments: [String],
        workingDirectory: String? = nil,
        environment: [String: String] = [:],
        timeout: TimeInterval? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.timeout = timeout
    }

    // Keep execution arguments intact. Commands carrying private inputs must
    // opt into a static diagnostic before entering the checked runner.
    fileprivate var failureLabel: String?

    func redactingFailures(as label: StaticString) -> Self {
        var copy = self
        copy.failureLabel = label.description
        return copy
    }

    /// Human-readable display string for audit receipts and diagnostics.
    public var displayString: String {
        ([executable] + arguments).map { arg in
            arg.rangeOfCharacter(from: .whitespacesAndNewlines) != nil ? SSHCommandBuilder.shellQuote(arg) : arg
        }.joined(separator: " ")
    }
}

public struct RuntimeCommandOutput: Equatable, Hashable, Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public init(exitCode: Int32, stdoutString: String, stderrString: String = "") {
        self.exitCode = exitCode
        self.stdout = Data(stdoutString.utf8)
        self.stderr = Data(stderrString.utf8)
    }

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

public protocol RuntimeCommandExecutor: Sendable {
    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput
}

public extension RuntimeCommandExecutor {
    /// Executes `spec` and throws `LiveRuntimeError.commandFailed` if `exitCode != 0`.
    @discardableResult
    func executeChecked(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        let out: RuntimeCommandOutput
        do {
            out = try execute(spec)
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            guard let label = spec.failureLabel else { throw error }
            throw LiveRuntimeError.ioFailed("Could not execute \(label). Check the guest connection and agent.")
        }
        if out.exitCode != 0 {
            if let label = spec.failureLabel {
                throw LiveRuntimeError.commandFailed(command: label, exitCode: out.exitCode,
                    stderr: "Check the guest connection and agent.")
            }
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return out
    }
}

// MARK: - Real Subprocess Executor

package struct TartLaunchHandle: Sendable {
    package let pid: pid_t?
    package let isRunning: @Sendable () -> Bool
    package let stop: @Sendable () -> Bool

    package init(
        pid: pid_t?,
        isRunning: @escaping @Sendable () -> Bool,
        stop: @escaping @Sendable () -> Bool
    ) {
        self.pid = pid
        self.isRunning = isRunning
        self.stop = stop
    }
}

public struct ProcessCommandExecutor: RuntimeCommandExecutor {
    public init() {}

    public func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        #if canImport(ObjectiveC)
        return try autoreleasepool {
            try executeImpl(spec)
        }
        #else
        return try executeImpl(spec)
        #endif
    }

    private func executeImpl(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Self.augmentedPATH(existing: env["PATH"])
        if !spec.environment.isEmpty {
            for (k, v) in spec.environment {
                env[k] = v
            }
        }
        let workingDir = spec.workingDirectory.map { URL(fileURLWithPath: $0) }
        let effectiveTimeout = spec.timeout ?? 300
        let result: SafeSubprocessResult
        do {
            result = try SafeSubprocess.run(
                executable: spec.executable,
                arguments: spec.arguments,
                workingDirectory: workingDir,
                environment: env,
                timeout: effectiveTimeout,
                gracePeriod: 1.0,
                stderrRedactor: SafeSubprocess.defaultStderrRedactor
            )
        } catch {
            return RuntimeCommandOutput(
                exitCode: 127,
                stdoutString: "",
                stderrString: "Failed to launch '\(spec.executable)': \(error.localizedDescription)"
            )
        }
        if result.timedOut {
            let tail = result.stderrTail.map { "\n\($0)" } ?? ""
            let timeoutLabel = effectiveTimeout < 1
                ? String(format: "%.2f", effectiveTimeout)
                : String(Int(effectiveTimeout.rounded()))
            return RuntimeCommandOutput(
                exitCode: 124,
                stdout: result.stdout,
                stderr: Data("Command '\(spec.executable)' timed out after \(timeoutLabel)s.\(tail)".utf8)
            )
        }
        return RuntimeCommandOutput(
            exitCode: result.exitCode,
            stdout: result.stdout,
            stderr: result.stderr
        )
    }

    package static func launchTart(_ spec: RuntimeCommandSpec) throws -> @Sendable () -> Bool {
        try launchTartHandle(spec).isRunning
    }

    package static func launchTartHandle(_ spec: RuntimeCommandSpec) throws -> TartLaunchHandle {
        // 'tart run' stays attached for the guest's lifetime. Do not block the
        // daemon lane or retain unbounded stdout/stderr in a command runner.
        guard spec.executable == "tart", spec.arguments.first == "run", spec.arguments.contains("--no-graphics") else {
            throw LiveRuntimeError.invalidInput("Expected a headless Tart launch.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [spec.executable] + spec.arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = augmentedPATH(existing: environment["PATH"])
        environment.merge(spec.environment) { _, value in value }
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let pid = process.processIdentifier
        return TartLaunchHandle(
            pid: pid,
            isRunning: { process.isRunning },
            stop: {
                // Only terminate and reap the child process launched by this handle.
                guard process.isRunning else { return false }
                _ = SafeSubprocess.terminateAndReap(process, gracePeriod: 5.0)
                return !process.isRunning
            }
        )
    }

    /// Ensures LaunchServices-launched macOS apps (`Faber.app`) discover Homebrew, mise, local user binaries,
    /// and Android platform-tools identically to interactive terminal shells.
    package static func augmentedPATH(existing: String?) -> String {
        let baseEntries = (existing ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var seen = Set(baseEntries)
        var result = baseEntries

        let extraEntries = [
            FaberEnvironment.userMiseShimsDirectory.path,
            FaberEnvironment.userLocalBinDirectory.path,
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            FaberEnvironment.userAndroidSDKDirectory.appendingPathComponent("platform-tools").path,
            FaberEnvironment.userAndroidSDKDirectory.appendingPathComponent("emulator").path,
        ]
        for dir in extraEntries where !seen.contains(dir) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue {
                seen.insert(dir)
                result.append(dir)
            }
        }
        return result.joined(separator: ":")
    }
}

// MARK: - Input & SSH Sanitization

public enum RuntimeInputSanitizer {
    private static let hostRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9._@-]{0,127}$")
    private static let deviceRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9._:@-]{0,127}$")
    private static let bundleIdRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
    private static let keyNameRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$")

    /// Validates an SSH host alias to prevent option injection (leading `-`) and shell injection.
    public static func validateRemoteHost(_ host: String) throws -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              matches(hostRegex, trimmed) else {
            throw LiveRuntimeError.invalidRemoteHost(host)
        }
        return trimmed
    }

    /// Validates a simulator UDID, emulator AVD name, or ADB device serial.
    public static func validateDeviceIdentifier(_ device: String) throws -> String {
        let trimmed = device.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              matches(deviceRegex, trimmed) else {
            throw LiveRuntimeError.invalidInput(
                "Invalid device identifier '\(device)': must start with alphanumeric and contain only [A-Za-z0-9._:@-]."
            )
        }
        return trimmed
    }

    /// Validates a macOS / Apple bundle identifier (e.g. `com.lixiaolai.mochie`).
    public static func validateBundleIdentifier(_ bundleId: String) throws -> String {
        let trimmed = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              matches(bundleIdRegex, trimmed) else {
            throw LiveRuntimeError.invalidInput(
                "Invalid bundle identifier '\(bundleId)': must start with alphanumeric and contain only [A-Za-z0-9._-]."
            )
        }
        return trimmed
    }

    /// Validates a URL / deep link before passing it to simctl/adb/playwright.
    public static func validateDeepLink(_ url: String) throws -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw LiveRuntimeError.invalidInput("Invalid deep link '\(url)': must not be empty, start with '-', or contain whitespace/control characters.")
        }
        return trimmed
    }

    /// Validates a key name / keycode before passing it to shell-invoked input commands.
    public static func validateKeyName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              matches(keyNameRegex, trimmed) else {
            throw LiveRuntimeError.invalidInput(
                "Invalid key name '\(name)': must start with alphanumeric and contain only [A-Za-z0-9._+-]."
            )
        }
        return trimmed
    }

    /// Sanitizes an arbitrary route/fixture/flow identifier into a safe, strictly injective
    /// single filename component with zero path separators, traversal segments, or collisions.
    public static func sanitizeFilenameComponent(_ raw: String) -> String {
        guard !raw.isEmpty else { return "_empty_" }
        var encoded = ""
        encoded.reserveCapacity(raw.utf8.count)
        for byte in raw.utf8 {
            // Only lowercase ASCII [a-z0-9-] pass through verbatim so distinct case-only IDs
            // (e.g. "Home" vs "home") remain collision-free on case-insensitive APFS.
            let isLowerAlnumOrHyphen = (byte >= 0x30 && byte <= 0x39) // 0-9
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || byte == 0x2D // '-'
            if isLowerAlnumOrHyphen {
                encoded.unicodeScalars.append(UnicodeScalar(byte))
            } else if byte == 0x5F { // '_'
                encoded.append("__")
            } else {
                encoded.append(String(format: "_%02x_", byte))
            }
        }
        if encoded.count > 180 {
            let digest = SHA256.hash(data: Data(raw.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            return "_h_\(hex)"
        }
        return encoded
    }

    /// Validates free-form text input (rejects NUL bytes).
    public static func validateTextInput(_ text: String) throws -> String {
        guard !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw LiveRuntimeError.invalidInput("Text input must not contain NUL bytes.")
        }
        return text
    }

    /// Validates target launch arguments (rejects NUL bytes).
    public static func validateLaunchArguments(_ arguments: [String]) throws -> [String] {
        for argument in arguments where argument.utf8.contains(0) {
            throw LiveRuntimeError.invalidInput("Launch arguments must not contain NUL bytes.")
        }
        return arguments
    }

    /// Validates a local/remote app artifact path (.app/.apk/.hap/binary), blocking empty values, NULs, path traversal (`..`), and leading-dash option injection.
    public static func validateArtifactPath(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LiveRuntimeError.invalidInput("Artifact path cannot be empty.")
        }
        guard !trimmed.hasPrefix("-") else {
            throw LiveRuntimeError.invalidInput("Invalid artifact path '\(trimmed)': must not start with '-'.")
        }
        guard !trimmed.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 10 || $0.value == 13 }) else {
            throw LiveRuntimeError.invalidInput("Invalid artifact path '\(trimmed)': control characters are forbidden.")
        }
        let segments = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !segments.contains("..") else {
            throw LiveRuntimeError.invalidInput("Invalid artifact path '\(trimmed)': '..' traversal segments are forbidden.")
        }
        return trimmed
    }

    /// Escapes text for `adb shell input text <escaped>`.
    /// Rejects control characters (including `\0`, `\n`, `\r`, `\r\n`, and `\t`) and escapes
    /// shell metacharacters including `{` and `}` so `adb shell` cannot execute injected commands or split argv.
    public static func escapeForADBInputText(_ text: String) throws -> String {
        if let bad = text.unicodeScalars.first(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            throw LiveRuntimeError.invalidInput(
                "ADB text input must not contain control characters (found U+\(String(format: "%04X", bad.value)))."
            )
        }
        var out = ""
        for ch in text {
            switch ch {
            case " ":
                out.append("%s")
            case "\\", "\"", "'", ";", "|", "&", "$", "`", "(", ")", "<", ">", "*", "?", "[", "]", "{", "}", "~", "#", "!":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    private static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, options: [], range: range) != nil
    }

    /// Bounds a complete filename (with extension) to <= 255 UTF-8 bytes without collisions.
    /// When `candidate` fits within 255 bytes, returns `candidate`; otherwise returns a deterministic
    /// 72-byte `_fn_<sha256>.<ext>` name keyed on `canonicalRawComponents` joined by NUL.
    public static func boundedFilename(
        candidate: String,
        canonicalRawComponents: [String],
        fileExtension: String
    ) -> String {
        if candidate.utf8.count <= 255 {
            return candidate
        }
        let joined = canonicalRawComponents.joined(separator: "\u{0000}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "_fn_\(hex).\(fileExtension)"
    }
}

/// Validated SSH connection target supporting standard host aliases, `user@host:port`,
/// `ssh://user@host:port`, explicit `--port`, and ProxyJump (`-J`).
public struct SSHConnectionSpec: Codable, Equatable, Hashable, Sendable {
    public let host: String
    public let port: Int?
    public let proxyJump: String?

    public init(host: String, port: Int? = nil, proxyJump: String? = nil) throws {
        self.host = try RuntimeInputSanitizer.validateRemoteHost(host)
        if let port {
            guard (1...65535).contains(port) else {
                throw LiveRuntimeError.invalidInput("Invalid SSH port '\(port)': expected 1...65535.")
            }
            self.port = port
        } else {
            self.port = nil
        }
        if let proxyJump, !proxyJump.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.proxyJump = try RuntimeInputSanitizer.validateRemoteHost(proxyJump)
        } else {
            self.proxyJump = nil
        }
    }

    /// Parses a host string such as `win11-node`, `faber@127.0.0.1:2222`, or `ssh://faber@127.0.0.1:2222`.
    public static func parse(
        _ raw: String,
        explicitPort: Int? = nil,
        explicitProxyJump: String? = nil
    ) throws -> SSHConnectionSpec {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if working.lowercased().hasPrefix("ssh://") {
            working = String(working.dropFirst("ssh://".count))
        }
        guard !working.isEmpty else {
            throw LiveRuntimeError.invalidRemoteHost(raw)
        }

        var parsedHost = working
        var parsedPort: Int? = nil
        if let colonIdx = working.lastIndex(of: ":") {
            let portSlice = String(working[working.index(after: colonIdx)...])
            let hostSlice = String(working[..<colonIdx])
            if let numericPort = Int(portSlice), !hostSlice.isEmpty {
                parsedHost = hostSlice
                parsedPort = numericPort
            } else {
                throw LiveRuntimeError.invalidRemoteHost(raw)
            }
        }

        return try SSHConnectionSpec(
            host: parsedHost,
            port: explicitPort ?? parsedPort,
            proxyJump: explicitProxyJump
        )
    }

    /// Canonical string representation (`host` or `host:port`) for session persistence.
    public var canonicalHostString: String {
        if let port {
            return "\(host):\(port)"
        }
        return host
    }
}

/// Safely wraps any `RuntimeCommandSpec` for execution on a remote SSH host via `ssh -o BatchMode=yes`.
public enum SSHCommandBuilder {
    /// SSH ControlMaster socket directory template scoped strictly to `FaberEnvironment.current.sshControlDirectory`.
    public static var controlPathTemplate: String {
        FaberEnvironment.current.sshControlPathTemplate
    }
    public static let controlPersistDuration = "2m"

    private static let controlDirLock = NSLock()
    private nonisolated(unsafe) static var ensuredControlDirs: Set<String> = []
    private struct TrackedSSHHost: Hashable {
        let controlDirectoryPath: String
        let host: String
        let port: Int?
        let proxyJump: String?
    }
    private nonisolated(unsafe) static var trackedHosts: Set<TrackedSSHHost> = []

    /// Records an SSH host whose ControlMaster socket was created by this process for graceful teardown.
    public static func recordControlHost(
        _ target: SSHConnectionSpec,
        directory: URL = FaberEnvironment.current.sshControlDirectory
    ) {
        let entry = TrackedSSHHost(
            controlDirectoryPath: directory.standardizedFileURL.path,
            host: target.host,
            port: target.port,
            proxyJump: target.proxyJump
        )
        controlDirLock.withLock { _ = trackedHosts.insert(entry) }
    }

    /// Issues bounded `ssh -O exit` strictly for ControlMaster hosts opened by this process.
    @discardableResult
    public static func closeControlMasters(
        directory: URL? = nil,
        timeout: TimeInterval = 2.0
    ) -> Int {
        let filterPath = directory?.standardizedFileURL.path
        let targets: [TrackedSSHHost] = controlDirLock.withLock {
            let matching = trackedHosts.filter { filterPath == nil || $0.controlDirectoryPath == filterPath }
            trackedHosts.subtract(matching)
            return Array(matching)
        }
        guard !targets.isEmpty else { return 0 }
        var closed = 0
        for item in targets {
            let rawTemplate = URL(fileURLWithPath: item.controlDirectoryPath, isDirectory: true)
                .appendingPathComponent("%C", isDirectory: false).path
            var args = [
                "-O", "exit",
                "-o", "BatchMode=yes",
                "-o", "ControlPath=\(rawTemplate)",
            ]
            if let port = item.port { args += ["-p", "\(port)"] }
            if let jump = item.proxyJump { args += ["-J", jump] }
            args += ["--", item.host]
            if let res = try? SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
                arguments: args,
                captureStdout: false,
                captureStderr: false,
                stderrTailBytes: 256,
                timeout: timeout,
                stderrRedactor: SafeSubprocess.defaultStderrRedactor
            ), res.succeeded {
                closed += 1
            }
        }
        return closed
    }

    /// Ensures the SSH ControlMaster socket directory exists with mode `0o700`.
    public static func ensureControlDirectory(
        directory: URL = FaberEnvironment.current.sshControlDirectory
    ) {
        let dir = directory.standardizedFileURL
        controlDirLock.lock()
        if ensuredControlDirs.contains(dir.path), FileManager.default.fileExists(atPath: dir.path) {
            controlDirLock.unlock()
            return
        }
        controlDirLock.unlock()
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = chmod(dir.path, 0o700)
            controlDirLock.lock()
            ensuredControlDirs.insert(dir.path)
            controlDirLock.unlock()
        } catch {
            // Leave uncached so a subsequent call can retry; SSH degrades cleanly if unavailable.
        }
    }

    /// Home-relative convenience wrapper (`<homeDirectory>/.faber/ssh`) for callers passing an explicit home URL.
    public static func ensureControlDirectory(homeDirectory: URL) {
        ensureControlDirectory(directory: homeDirectory.appendingPathComponent(".faber/ssh", isDirectory: true))
    }

    /// Strict POSIX single-quote escaping: `'foo'\''bar'`.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Wraps `spec` in `ssh -o BatchMode=yes -o ConnectTimeout=8 -o ControlMaster=auto -o ControlPersist=10m -o ControlPath=~/.faber/ssh/%C [-p <port>] [-J <jump>] -- <host> <quoted-cmd>` when `host` is non-nil.
    public static func wrap(
        _ spec: RuntimeCommandSpec,
        host: String?,
        port: Int? = nil,
        proxyJump: String? = nil
    ) throws -> RuntimeCommandSpec {
        guard let rawHost = host, !rawHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return spec
        }
        let target = try SSHConnectionSpec.parse(rawHost, explicitPort: port, explicitProxyJump: proxyJump)
        var remoteParts: [String] = []
        if let cwd = spec.workingDirectory, !cwd.isEmpty {
            remoteParts.append("cd \(shellQuote(cwd)) &&")
        }
        for key in spec.environment.keys.sorted() {
            if let value = spec.environment[key],
               let first = key.first,
               ((first.isASCII && first.isLetter) || first == "_"),
               key.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" }) {
                remoteParts.append("\(key)=\(shellQuote(value))")
            }
        }
        remoteParts.append(shellQuote(spec.executable))
        remoteParts.append(contentsOf: spec.arguments.map(shellQuote))
        let remoteCommand = remoteParts.joined(separator: " ")

        return wrapRawCommand(remoteCommand, target: target, timeout: spec.timeout)
    }

    /// Wraps a pre-formatted remote command string (e.g. `powershell.exe -EncodedCommand <b64>`)
    /// in `ssh -o BatchMode=yes -o ConnectTimeout=<connectTimeout> -o ControlMaster=auto -o ControlPersist=2m -o ControlPath=<sshControlDirectory>/%C [-p <port>] [-J <jump>] -- <host> <remoteCommand>`.
    public static func wrapRawCommand(
        _ remoteCommand: String,
        target: SSHConnectionSpec,
        connectTimeout: Int = 8,
        connectionAttempts: Int? = nil,
        timeout: TimeInterval? = nil
    ) -> RuntimeCommandSpec {
        let controlDir = FaberEnvironment.current.sshControlDirectory
        ensureControlDirectory(directory: controlDir)
        recordControlHost(target, directory: controlDir)
        var args: [String] = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(max(1, connectTimeout))",
        ]
        if let connectionAttempts {
            args += ["-o", "ConnectionAttempts=\(max(1, connectionAttempts))"]
        }
        args += [
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=\(controlPersistDuration)",
            "-o", "ControlPath=\(controlPathTemplate)",
        ]
        if let port = target.port {
            args += ["-p", "\(port)"]
        }
        if let jump = target.proxyJump {
            args += ["-J", jump]
        }
        args += ["--", target.host, remoteCommand]
        return RuntimeCommandSpec(executable: "/usr/bin/ssh", arguments: args, timeout: timeout)
    }
}

// MARK: - Tool Prober

public struct ToolProber: Sendable {
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probeTool(
        _ name: String,
        versionArgs: [String] = ["--version"],
        host: String? = nil
    ) -> LiveToolProbe {
        do {
            let whichSpec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "which", arguments: [name]),
                host: host
            )
            let whichOut = try executor.execute(whichSpec)
            let path = whichOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard whichOut.exitCode == 0, !path.isEmpty else {
                return LiveToolProbe(tool: name, available: false)
            }

            var version: String?
            if !versionArgs.isEmpty {
                let verSpec = try SSHCommandBuilder.wrap(
                    RuntimeCommandSpec(executable: path, arguments: versionArgs),
                    host: host
                )
                if let verOut = try? executor.execute(verSpec) {
                    let combined = verOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fallback = verOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                    let firstLine = (combined.isEmpty ? fallback : combined)
                        .split(whereSeparator: \.isNewline)
                        .first
                        .map(String.init)
                    if let firstLine, !firstLine.isEmpty {
                        version = firstLine
                    }
                }
            }
            return LiveToolProbe(tool: name, available: true, path: path, version: version)
        } catch {
            return LiveToolProbe(tool: name, available: false)
        }
    }

    /// Probes Apple `Virtualization.framework` hypervisor availability (`kern.hv_support=1`).
    public func probeVirtualizationFramework(host: String? = nil) -> LiveToolProbe {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "sysctl", arguments: ["-n", "kern.hv_support"]),
                host: host
            )
            let out = try executor.execute(spec)
            let val = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            let supported = (out.exitCode == 0 && val == "1")
            return LiveToolProbe(
                tool: "Virtualization.framework",
                available: supported,
                path: supported ? "/System/Library/Frameworks/Virtualization.framework" : nil,
                version: supported ? "hv_support=1" : nil
            )
        } catch {
            return LiveToolProbe(tool: "Virtualization.framework", available: false)
        }
    }

    /// Ensures LaunchServices-launched macOS apps (`Faber.app`) discover Homebrew, mise, local user binaries,
    /// and Android platform-tools identically to interactive terminal shells.
    private static func augmentedPATH(existing: String?) -> String {
        ProcessCommandExecutor.augmentedPATH(existing: existing)
    }
}
