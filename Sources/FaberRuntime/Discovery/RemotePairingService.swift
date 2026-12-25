import Darwin
import FaberProtocol
import Foundation

// MARK: - Remote Capability & Pairing Models

public struct RemoteCapabilities: Codable, Equatable, Sendable {
    public let osName: String
    public let osVersion: String?
    public let arch: String?
    public let tools: [String]
    public let detectedPlatforms: [String]
    public let helpers: [String: String]
    public let diskFreeBytes: UInt64?
    public let memoryBytes: UInt64?
    public let goldenImages: [String]

    public init(
        osName: String,
        osVersion: String? = nil,
        arch: String? = nil,
        tools: [String] = [],
        detectedPlatforms: [String] = [],
        helpers: [String: String] = [:],
        diskFreeBytes: UInt64? = nil,
        memoryBytes: UInt64? = nil,
        goldenImages: [String] = []
    ) {
        self.osName = osName
        self.osVersion = osVersion
        self.arch = arch
        self.tools = tools
        self.detectedPlatforms = detectedPlatforms
        self.helpers = helpers
        self.diskFreeBytes = diskFreeBytes
        self.memoryBytes = memoryBytes
        self.goldenImages = goldenImages
    }
}

public enum PairingStatus: String, Codable, Equatable, Sendable {
    case planned
    case paired
    case authFailed = "auth_failed"
    case unreachable
    case failed
}

public struct HelperInstallResult: Codable, Equatable, Sendable {
    public let platform: String
    public let helper: String
    public let installed: Bool
    public let verified: Bool
    public let version: String?
    public let detail: String

    public init(
        platform: String,
        helper: String,
        installed: Bool,
        verified: Bool,
        version: String? = nil,
        detail: String
    ) {
        self.platform = platform
        self.helper = helper
        self.installed = installed
        self.verified = verified
        self.version = version
        self.detail = detail
    }
}

public struct RemotePairingRequest: Codable, Equatable, Sendable {
    public let host: String
    public let platforms: [String]
    public let installHelpers: Bool
    public let dryRun: Bool
    public let port: Int?
    public let proxyJump: String?

    public init(
        host: String,
        platforms: [String] = [],
        installHelpers: Bool = false,
        dryRun: Bool = true,
        port: Int? = nil,
        proxyJump: String? = nil
    ) {
        self.host = host
        self.platforms = platforms
        self.installHelpers = installHelpers
        self.dryRun = dryRun
        self.port = port
        self.proxyJump = proxyJump
    }
}

public struct RemotePairingReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let status: PairingStatus
    public let host: String
    public let dryRun: Bool
    public let capabilities: RemoteCapabilities?
    public let pairedPlatforms: [String]
    public let activatedPlatforms: [String]?
    public let preservedPlatforms: [String]?
    public let helperResults: [HelperInstallResult]
    public let runnersConfigPath: String?
    public let attestationStatus: String
    public let attestationScope: String
    public let verifiedLocalTeardown: Bool
    public let errorCode: String?
    public let remediation: String?
    public let exitCode: Int32

    public init(
        ok: Bool,
        status: PairingStatus,
        host: String,
        dryRun: Bool,
        capabilities: RemoteCapabilities? = nil,
        pairedPlatforms: [String] = [],
        activatedPlatforms: [String]? = nil,
        preservedPlatforms: [String]? = nil,
        helperResults: [HelperInstallResult] = [],
        runnersConfigPath: String? = nil,
        attestationStatus: String,
        attestationScope: String = "remoteRunner",
        verifiedLocalTeardown: Bool = false,
        errorCode: String? = nil,
        remediation: String? = nil,
        exitCode: Int32
    ) {
        self.ok = ok
        self.status = status
        self.host = host
        self.dryRun = dryRun
        self.capabilities = capabilities
        self.pairedPlatforms = pairedPlatforms
        self.activatedPlatforms = activatedPlatforms
        self.preservedPlatforms = preservedPlatforms
        self.helperResults = helperResults
        self.runnersConfigPath = runnersConfigPath
        self.attestationStatus = attestationStatus
        self.attestationScope = attestationScope
        self.verifiedLocalTeardown = verifiedLocalTeardown
        self.errorCode = errorCode
        self.remediation = remediation
        self.exitCode = exitCode
    }
}

// MARK: - Remote Pairing Service (Batched BatchMode=yes SSH Probe + Optional Warm Helpers)

/// Pairs a remote LAN/fleet machine using non-interactive `BatchMode=yes` SSH only.
/// Never reads private keys, never prompts for or stores passwords, and respects `$FABER_HOME` / `runnersConfigURL`.
public struct RemotePairingService: Sendable {
    public let executor: any RuntimeCommandExecutor
    public let runnersConfigURL: URL
    public let machinesConfigURL: URL?
    public let sourceRoot: URL?
    public let clock: @Sendable () -> String

    private var effectivePersistURL: URL {
        machinesConfigURL ?? runnersConfigURL
    }

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        runnersConfigURL: URL = RunnerProfileRegistry.defaultConfigURL,
        machinesConfigURL: URL? = nil,
        sourceRoot: URL? = TargetProvisioner.discoverSourceRoot(),
        clock: (@Sendable () -> String)? = nil
    ) {
        self.executor = executor
        self.runnersConfigURL = runnersConfigURL.standardizedFileURL
        self.machinesConfigURL = machinesConfigURL?.standardizedFileURL
        self.sourceRoot = sourceRoot
        self.clock = clock ?? { ISO8601DateFormatter().string(from: Date()) }
    }

    /// Single batched read-only POSIX capability probe script.
    public static let posixProbeScript = #"""
    echo "OS=$(uname -s 2>/dev/null || echo unknown)"
    echo "OSVER=$(sw_vers -productVersion 2>/dev/null || uname -r 2>/dev/null || echo unknown)"
    echo "ARCH=$(uname -m 2>/dev/null || echo unknown)"
    for t in tart limactl qemu-system-aarch64 xcodebuild adb emulator hdc node playwright powershell.exe pwsh; do
      command -v "$t" >/dev/null 2>&1 && echo "TOOL=$t"
    done
    [ -x /usr/bin/xcrun ] && xcrun simctl list >/dev/null 2>&1 && echo "TOOL=simctl"
    (pkg-config --exists gtk4 2>/dev/null || [ -f /usr/include/gtk-4.0/gtk/gtk.h ]) && echo "TOOL=gtk"
    (pkg-config --exists Qt6Core 2>/dev/null || command -v qmake6 >/dev/null 2>&1) && echo "TOOL=qt"
    if command -v faber-macos-guest >/dev/null 2>&1 || [ -x "$HOME/.local/bin/faber-macos-guest" ]; then
      echo "HELPER_MACOS=1.0"
    else
      echo "HELPER_MACOS=missing"
    fi
    if [ -f "$HOME/.faber/faber-win-agent.ps1" ] || command -v faber-win-agent >/dev/null 2>&1; then
      echo "HELPER_WINDOWS=1.0"
    else
      echo "HELPER_WINDOWS=missing"
    fi
    df -k "$HOME" 2>/dev/null | awk 'NR==2{print "DISK_FREE_KB="$4}'
    (sysctl -n hw.memsize 2>/dev/null || awk '/MemTotal:/{print $2*1024}' /proc/meminfo 2>/dev/null) | head -n1 | sed 's/^/MEM_BYTES=/'
    if [ -d "$HOME/.faber/vms/windows" ]; then
      for f in "$HOME/.faber/vms/windows"/*.qcow2.zst; do
        [ -f "$f" ] && [ ! -L "$f" ] && [ -f "$f.sha256" ] && echo "GOLDEN=$(basename "$f")"
      done
    fi
    """#

    /// Fallback single batched PowerShell capability probe for Windows OpenSSH hosts.
    public static let windowsProbePowerShell = #"""
    Write-Output "OS=Windows"
    Write-Output ("OSVER=" + [System.Environment]::OSVersion.Version.ToString())
    Write-Output ("ARCH=" + $env:PROCESSOR_ARCHITECTURE)
    Write-Output "TOOL=powershell"
    foreach ($t in @('adb','emulator','hdc','node','playwright','faber-win-agent')) {
      if (Get-Command $t -ErrorAction SilentlyContinue) { Write-Output ("TOOL=" + $t) }
    }
    $agentPath = Join-Path $env:USERPROFILE '.faber\faber-win-agent.ps1'
    if ((Test-Path $agentPath) -or (Get-Command faber-win-agent -ErrorAction SilentlyContinue)) {
      Write-Output "HELPER_WINDOWS=1.0"
    } else {
      Write-Output "HELPER_WINDOWS=missing"
    }
    $drive = (Get-Item $env:USERPROFILE).PSDrive
    if ($drive -and $drive.Free) { Write-Output ("DISK_FREE_KB=" + [math]::Floor($drive.Free / 1024)) }
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    if ($os) { Write-Output ("MEM_BYTES=" + ([int64]$os.TotalVisibleMemorySize * 1024)) }
    """#

    public func pair(_ request: RemotePairingRequest) -> RemotePairingReport {
        let conn: SSHConnectionSpec
        do {
            conn = try SSHConnectionSpec.parse(
                request.host,
                explicitPort: request.port,
                explicitProxyJump: request.proxyJump
            )
        } catch {
            return RemotePairingReport(
                ok: false,
                status: .failed,
                host: request.host,
                dryRun: request.dryRun,
                attestationStatus: AttestationStatus.configError.rawValue,
                errorCode: "SSH_INVALID_HOST",
                remediation: "Supply a valid host alias, user@host, or user@host:port.",
                exitCode: 2
            )
        }

        let requestedPlatforms = request.platforms
            .compactMap { LivePlatform.parse($0) }
        if request.dryRun {
            return RemotePairingReport(
                ok: true,
                status: .planned,
                host: conn.canonicalHostString,
                dryRun: true,
                pairedPlatforms: requestedPlatforms.map(\.rawValue),
                runnersConfigPath: effectivePersistURL.path,
                attestationStatus: AttestationStatus.needsSetup.rawValue,
                attestationScope: "remoteRunner",
                verifiedLocalTeardown: false,
                remediation: "Re-run without --dry-run to probe '\(conn.canonicalHostString)' via BatchMode SSH and update \(effectivePersistURL.path).",
                exitCode: 0
            )
        }

        // 1. Batched read-only capability probe over BatchMode=yes SSH.
        let probeSpec = SSHCommandBuilder.wrapRawCommand(Self.posixProbeScript, target: conn)
        let probeOut: RuntimeCommandOutput
        do {
            probeOut = try executor.execute(probeSpec)
        } catch {
            return RemotePairingReport(
                ok: false,
                status: .unreachable,
                host: conn.canonicalHostString,
                dryRun: false,
                attestationStatus: AttestationStatus.degraded.rawValue,
                errorCode: "SSH_UNREACHABLE",
                remediation: "Could not invoke SSH for '\(conn.canonicalHostString)': \(error.localizedDescription)",
                exitCode: 3
            )
        }

        var effectiveOutput = probeOut
        if probeOut.exitCode != 0 {
            let errLower = probeOut.stderrString.lowercased()
            if errLower.contains("permission denied") || errLower.contains("publickey") || errLower.contains("authentication failed") {
                return RemotePairingReport(
                    ok: false,
                    status: .authFailed,
                    host: conn.canonicalHostString,
                    dryRun: false,
                    attestationStatus: AttestationStatus.configError.rawValue,
                    errorCode: "SSH_KEY_NOT_AUTHORIZED",
                    remediation: "Authorize your SSH public key non-interactively with 'ssh-copy-id \(conn.host)' and retry.",
                    exitCode: 3
                )
            }
            // Retry with Windows PowerShell probe for OpenSSH-for-Windows targets where cmd.exe rejects POSIX syntax.
            let encoded = WindowsLiveAdapter.encodePowerShellCommand(Self.windowsProbePowerShell)
            let winSpec = SSHCommandBuilder.wrapRawCommand(
                "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand \(encoded)",
                target: conn
            )
            if let winOut = try? executor.execute(winSpec), winOut.exitCode == 0 {
                effectiveOutput = winOut
            } else {
                let redacted = SecretRedactor().logField(
                    probeOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines),
                    maxBytes: 256
                )
                return RemotePairingReport(
                    ok: false,
                    status: .unreachable,
                    host: conn.canonicalHostString,
                    dryRun: false,
                    attestationStatus: AttestationStatus.degraded.rawValue,
                    errorCode: "SSH_UNREACHABLE",
                    remediation: redacted.isEmpty
                        ? "SSH BatchMode probe failed (exit \(probeOut.exitCode)). Verify host reachability and key auth."
                        : "SSH BatchMode probe failed (exit \(probeOut.exitCode)): \(redacted)",
                    exitCode: 3
                )
            }
        }

        var capabilities = Self.parseProbeOutput(effectiveOutput.stdoutString)
        let targetPlatforms: [LivePlatform] = {
            if !requestedPlatforms.isEmpty { return requestedPlatforms }
            let detected = capabilities.detectedPlatforms.compactMap(LivePlatform.parse)
            if !detected.isEmpty { return detected }
            if capabilities.osName.lowercased().contains("darwin") { return [.macos] }
            if capabilities.osName.lowercased().contains("windows") { return [.windows] }
            if capabilities.osName.lowercased().contains("linux") { return [.linux] }
            return []
        }()

        // 2. Optional warm guest helper install/verify (`--install-helpers`).
        var helperResults: [HelperInstallResult] = []
        var updatedHelpers = capabilities.helpers
        if request.installHelpers {
            for platform in targetPlatforms {
                let res = installOrVerifyHelper(for: platform, target: conn, capabilities: capabilities)
                helperResults.append(res)
                if res.verified, let version = res.version {
                    updatedHelpers[platform.rawValue] = version
                }
            }
            capabilities = RemoteCapabilities(
                osName: capabilities.osName,
                osVersion: capabilities.osVersion,
                arch: capabilities.arch,
                tools: capabilities.tools,
                detectedPlatforms: capabilities.detectedPlatforms,
                helpers: updatedHelpers,
                diskFreeBytes: capabilities.diskFreeBytes,
                memoryBytes: capabilities.memoryBytes,
                goldenImages: capabilities.goldenImages
            )
        }

        // 3. Persist paired runner entries atomically (0600, zero secrets, preserving goldenCache fields).
        // When --platforms is omitted, keep existing local_native bindings intact (Bug #2).
        let preserveLocalNative = requestedPlatforms.isEmpty
        var activatedPlatforms: [String] = []
        var preservedPlatforms: [String] = []
        let now = clock()
        do {
            let env = FaberEnvironment.current
            let isExistingMachinesDocument: Bool = {
                guard let data = try? Data(contentsOf: effectivePersistURL),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    return false
                }
                return obj["machines"] != nil || obj["activeByPlatform"] != nil
            }()
            let targetMachinesURL: URL? = {
                if effectivePersistURL.lastPathComponent == "machines.json"
                    || effectivePersistURL == env.machinesConfigURL.standardizedFileURL
                    || isExistingMachinesDocument {
                    return effectivePersistURL
                }
                if effectivePersistURL == env.runnersConfigURL.standardizedFileURL,
                   MachinesRegistry.usesMachinesStoreForDefaultRunnersPath() {
                    return env.machinesConfigURL
                }
                return nil
            }()
            if let targetMachinesURL {
                let faberPlatforms = targetPlatforms.compactMap { FaberPlatform(rawValue: $0.rawValue) }
                var helpersByPlatform: [FaberPlatform: String] = [:]
                for plat in faberPlatforms {
                    if let ver = capabilities.helpers[plat.rawValue], ver != "missing", !ver.isEmpty {
                        helpersByPlatform[plat] = ver
                    }
                }
                let primaryHelper = helpersByPlatform.values.first
                let noteParts = [
                    "Paired remote \(capabilities.osName)",
                    capabilities.arch,
                    primaryHelper.map { "helper=\($0)" },
                ].compactMap { $0 }
                let outcome = try MachinesRegistry.upsertPairedMachine(
                    host: conn.canonicalHostString,
                    platforms: faberPlatforms,
                    preserveLocalNative: preserveLocalNative,
                    remoteOS: capabilities.osName,
                    lastPairedAt: now,
                    helpersByPlatform: helpersByPlatform,
                    notes: noteParts.joined(separator: " "),
                    at: targetMachinesURL
                )
                activatedPlatforms = outcome.activatedPlatforms.map(\.rawValue)
                preservedPlatforms = outcome.preservedPlatforms.map(\.rawValue)
                _ = chmod(targetMachinesURL.path, 0o600)
            } else {
                for platform in targetPlatforms {
                    let helperVer = capabilities.helpers[platform.rawValue].flatMap { $0 == "missing" ? nil : $0 }
                    let noteParts = [
                        "Paired remote \(capabilities.osName)",
                        capabilities.arch,
                        helperVer.map { "helper=\($0)" },
                    ].compactMap { $0 }
                    let before = try? RunnerProfileRegistry.load(from: effectivePersistURL).profile(for: platform)
                    _ = try RunnerProfileRegistry.setProfile(
                        platform: platform,
                        transport: .ssh,
                        host: conn.canonicalHostString,
                        enabled: true,
                        notes: noteParts.joined(separator: " "),
                        lastPairedAt: now,
                        remoteOS: capabilities.osName,
                        helperVersion: helperVer,
                        preserveLocalNative: preserveLocalNative,
                        at: effectivePersistURL
                    )
                    if preserveLocalNative, let before, before.transport == .local, ![.macos, .windows, .linux].contains(platform) {
                        preservedPlatforms.append(platform.rawValue)
                    } else {
                        activatedPlatforms.append(platform.rawValue)
                    }
                }
                _ = chmod(effectivePersistURL.path, 0o600)
            }
        } catch {
            return RemotePairingReport(
                ok: false,
                status: .failed,
                host: conn.canonicalHostString,
                dryRun: false,
                capabilities: capabilities,
                pairedPlatforms: [],
                helperResults: helperResults,
                runnersConfigPath: effectivePersistURL.path,
                attestationStatus: AttestationStatus.configError.rawValue,
                errorCode: "RUNNERS_WRITE_FAILED",
                remediation: "Failed to persist machine config: \(error.localizedDescription)",
                exitCode: 1
            )
        }

        let helpersAllReady = targetPlatforms.allSatisfy { plat in
            switch plat {
            case .macos, .windows:
                if let ver = capabilities.helpers[plat.rawValue], ver != "missing", !ver.isEmpty {
                    return true
                }
                return false
            case .android, .harmony:
                return capabilities.tools.contains(plat == .android ? "adb" : "hdc")
            default:
                return true
            }
        }
        let attestation = helpersAllReady ? AttestationStatus.verifiedRemote : AttestationStatus.degraded
        let remediation: String? = helpersAllReady
            ? nil
            : "Paired '\(conn.canonicalHostString)' via BatchMode SSH, but warm guest helper verification is pending. Re-run with --install-helpers."
        return RemotePairingReport(
            ok: true,
            status: .paired,
            host: conn.canonicalHostString,
            dryRun: false,
            capabilities: capabilities,
            pairedPlatforms: targetPlatforms.map(\.rawValue),
            activatedPlatforms: activatedPlatforms,
            preservedPlatforms: preservedPlatforms,
            helperResults: helperResults,
            runnersConfigPath: effectivePersistURL.path,
            attestationStatus: attestation.rawValue,
            attestationScope: "remoteRunner",
            verifiedLocalTeardown: false,
            remediation: remediation,
            exitCode: 0
        )
    }

    // MARK: - Probe Parser

    public static func parseProbeOutput(_ output: String) -> RemoteCapabilities {
        var osName = "unknown"
        var osVersion: String?
        var arch: String?
        var tools: Set<String> = []
        var helpers: [String: String] = [:]
        var diskFreeBytes: UInt64?
        var memoryBytes: UInt64?
        var goldenImages: [String] = []

        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { continue }
            switch key {
            case "OS": osName = val
            case "OSVER": osVersion = val
            case "ARCH": arch = val
            case "TOOL": tools.insert(val)
            case "HELPER_MACOS": helpers["macos"] = val
            case "HELPER_WINDOWS": helpers["windows"] = val
            case "DISK_FREE_KB":
                if let kb = UInt64(val) {
                    diskFreeBytes = kb.multipliedReportingOverflow(by: 1024).partialValue
                }
            case "MEM_BYTES":
                memoryBytes = UInt64(val)
            case "GOLDEN":
                goldenImages.append(val)
            default:
                continue
            }
        }

        var platforms: [String] = []
        let osLower = osName.lowercased()
        if osLower.contains("darwin") {
            platforms.append("macos")
            if tools.contains("xcodebuild") || tools.contains("simctl") { platforms.append("ios") }
        }
        if osLower.contains("linux") || tools.contains("limactl") || tools.contains("gtk") || tools.contains("qt") {
            platforms.append("linux")
        }
        if osLower.contains("windows") || tools.contains("qemu-system-aarch64") || tools.contains("powershell") {
            platforms.append("windows")
        }
        if tools.contains("adb") || tools.contains("emulator") { platforms.append("android") }
        if tools.contains("hdc") { platforms.append("harmony") }
        if tools.contains("node") || tools.contains("playwright") { platforms.append("web") }

        return RemoteCapabilities(
            osName: osName,
            osVersion: osVersion,
            arch: arch,
            tools: tools.sorted(),
            detectedPlatforms: Array(Set(platforms)).sorted(),
            helpers: helpers,
            diskFreeBytes: diskFreeBytes,
            memoryBytes: memoryBytes,
            goldenImages: goldenImages.sorted()
        )
    }

    // MARK: - Optional Warm Guest Helper Installer

    private func installOrVerifyHelper(
        for platform: LivePlatform,
        target: SSHConnectionSpec,
        capabilities: RemoteCapabilities
    ) -> HelperInstallResult {
        switch platform {
        case .macos:
            let existing = capabilities.helpers["macos"]
            if let existing, existing != "missing" {
                let verifySpec = SSHCommandBuilder.wrapRawCommand(
                    "(command -v faber-macos-guest >/dev/null 2>&1 || [ -x \"$HOME/.local/bin/faber-macos-guest\" ]) && echo ok",
                    target: target
                )
                if let out = try? executor.execute(verifySpec), out.exitCode == 0 {
                    return HelperInstallResult(
                        platform: "macos",
                        helper: "faber-macos-guest",
                        installed: false,
                        verified: true,
                        version: existing,
                        detail: "Existing faber-macos-guest verified on '\(target.canonicalHostString)'."
                    )
                }
            }
            guard let root = sourceRoot else {
                return HelperInstallResult(
                    platform: "macos",
                    helper: "faber-macos-guest",
                    installed: false,
                    verified: false,
                    detail: "Missing Faber source root to stage faber-macos-guest."
                )
            }
            let src = root.appendingPathComponent("tools/faber-macos-guest/faber-macos-guest.swift")
            let hdr = root.appendingPathComponent("tools/faber-macos-guest/GuestPolicy.h")
            let packagedObj = root.appendingPathComponent("tools/faber-macos-guest/GuestPolicy.o")
            let fallbackObj = root.appendingPathComponent("core/target/GuestPolicy.o")
            let obj = FileManager.default.isReadableFile(atPath: packagedObj.path) ? packagedObj : fallbackObj
            let hasObj = FileManager.default.isReadableFile(atPath: obj.path)
            guard FileManager.default.isReadableFile(atPath: src.path),
                  FileManager.default.isReadableFile(atPath: hdr.path) else {
                return HelperInstallResult(
                    platform: "macos",
                    helper: "faber-macos-guest",
                    installed: false,
                    verified: false,
                    detail: "faber-macos-guest sources not found under \(root.path)."
                )
            }
            let mkdirSpec = SSHCommandBuilder.wrapRawCommand("mkdir -p \"$HOME/.local/bin\" \"$HOME/.faber/guest\"", target: target)
            guard (try? executor.execute(mkdirSpec))?.exitCode == 0 else {
                return HelperInstallResult(platform: "macos", helper: "faber-macos-guest", installed: false, verified: false, detail: "Failed to prepare remote guest directory.")
            }
            let copyFiles = [src.path, hdr.path] + (hasObj ? [obj.path] : [])
            let scpArgs = [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=8",
            ] + (target.port.map { ["-P", "\($0)"] } ?? [])
              + (target.proxyJump.map { ["-J", $0] } ?? [])
              + ["--"] + copyFiles + ["\(target.host):.faber/guest/"]
            let scpOut = try? executor.execute(RuntimeCommandSpec(executable: "/usr/bin/scp", arguments: scpArgs))
            guard scpOut?.exitCode == 0 else {
                return HelperInstallResult(platform: "macos", helper: "faber-macos-guest", installed: false, verified: false, detail: "Failed to copy faber-macos-guest sources over BatchMode SCP.")
            }
            let objArg = hasObj ? " GuestPolicy.o" : ""
            let compileCmd = "cd \"$HOME/.faber/guest\" && swiftc -import-objc-header GuestPolicy.h faber-macos-guest.swift\(objArg) -o \"$HOME/.local/bin/faber-macos-guest\" && chmod 755 \"$HOME/.local/bin/faber-macos-guest\""
            let compileOut = try? executor.execute(SSHCommandBuilder.wrapRawCommand(compileCmd, target: target))
            let ok = compileOut?.exitCode == 0
            return HelperInstallResult(
                platform: "macos",
                helper: "faber-macos-guest",
                installed: ok,
                verified: ok,
                version: ok ? "1.0" : nil,
                detail: ok
                    ? "Installed and verified faber-macos-guest on '\(target.canonicalHostString)'."
                    : "Copied guest sources, but remote compilation failed (check GuestPolicy.o / Xcode CLT)."
            )

        case .windows:
            let adapter = WindowsLiveAdapter()
            if let root = sourceRoot {
                let scriptURL = root.appendingPathComponent("tools/faber-win-agent-ps/faber-win-agent.ps1")
                if let script = try? String(contentsOf: scriptURL, encoding: .utf8),
                   let installSpec = try? adapter.buildInstallAgentCommand(
                       scriptContent: script,
                       host: target.host,
                       port: target.port,
                       proxyJump: target.proxyJump
                   ),
                   let installOut = try? executor.execute(installSpec),
                   installOut.exitCode == 0,
                   let healthSpec = try? adapter.buildHealthCommand(
                       host: target.host,
                       port: target.port,
                       proxyJump: target.proxyJump
                   ),
                   let healthOut = try? executor.execute(healthSpec),
                   healthOut.exitCode == 0 {
                    return HelperInstallResult(
                        platform: "windows",
                        helper: "faber-win-agent",
                        installed: true,
                        verified: true,
                        version: "1.0",
                        detail: "Installed and health-checked faber-win-agent.ps1 on '\(target.canonicalHostString)'."
                    )
                }
            }
            if let healthSpec = try? adapter.buildHealthCommand(
                host: target.host,
                port: target.port,
                proxyJump: target.proxyJump
            ), let out = try? executor.execute(healthSpec), out.exitCode == 0 {
                return HelperInstallResult(
                    platform: "windows",
                    helper: "faber-win-agent",
                    installed: false,
                    verified: true,
                    version: capabilities.helpers["windows"] ?? "1.0",
                    detail: "Verified existing faber-win-agent on '\(target.canonicalHostString)'."
                )
            }
            return HelperInstallResult(
                platform: "windows",
                helper: "faber-win-agent",
                installed: false,
                verified: false,
                detail: "Could not install or verify faber-win-agent.ps1 on '\(target.canonicalHostString)'."
            )

        case .android:
            let spec = SSHCommandBuilder.wrapRawCommand("adb version", target: target)
            let ok = (try? executor.execute(spec))?.exitCode == 0
            return HelperInstallResult(
                platform: "android",
                helper: "adb",
                installed: false,
                verified: ok,
                version: ok ? "1.0" : nil,
                detail: ok ? "Verified adb on '\(target.canonicalHostString)'." : "adb unavailable on remote runner."
            )

        case .harmony:
            let spec = SSHCommandBuilder.wrapRawCommand("hdc version", target: target)
            let ok = (try? executor.execute(spec))?.exitCode == 0
            return HelperInstallResult(
                platform: "harmony",
                helper: "hdc",
                installed: false,
                verified: ok,
                version: ok ? "1.0" : nil,
                detail: ok ? "Verified hdc on '\(target.canonicalHostString)'." : "hdc unavailable on remote runner."
            )

        default:
            return HelperInstallResult(
                platform: platform.rawValue,
                helper: "none",
                installed: false,
                verified: true,
                detail: "No separate warm guest helper required for \(platform.rawValue)."
            )
        }
    }
}
