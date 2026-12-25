import FaberProtocol
import FaberRust
import FaberRuntime
import Foundation

/// Check the proof needed for the requested operation, not the overall
/// health of the runtime. Recovery and stop deliberately have no gate.
enum CapabilityOperation: String, Sendable {
    case start, capture, inspect, act, checkpoint, posture, audit

    var wireCode: UInt8 {
        switch self {
        case .start: 0
        case .capture: 1
        case .inspect: 2
        case .act: 3
        case .checkpoint: 4
        case .posture: 5
        case .audit: 6
        }
    }

    func requirements(for platform: FaberPlatform) -> Set<String> {
        Self.probes(platform, wireCode)
    }

    /// Queries the proved Rattle T2 `connection_matrix` kernel (`#3074`) for the exact required
    /// probe names under `(platform, mode, op, subkinds)`.
    /// Guarantees `physical_device` never requests emulator probes and `lan_ssh` never requests local hypervisors.
    func requirements(
        for platform: FaberPlatform,
        mode: MachineConnectionMode,
        linuxRemoteKind: LinuxRemoteKind? = nil,
        webRemoteKind: WebRemoteKind? = nil,
        deviceTransport: DeviceTransport? = nil
    ) -> Set<String> {
        let lrk = (platform == .linux && mode == .lanSSH) ? (linuxRemoteKind ?? .remoteLima).wireCode : 0
        let wrk = (platform == .web && mode == .lanSSH) ? (webRemoteKind ?? .remoteBrowser).wireCode : 0
        let dtr = (mode == .physicalDevice) ? (deviceTransport ?? DeviceTransport.defaultTransport(for: platform))?.wireCode ?? 0 : 0
        var result = Set<String>()
        for probeID: UInt64 in 0...45 {
            let needed = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
                op: 2,
                a0: platform.connectionMatrixCode,
                a1: mode.wireCode,
                a2: UInt64(wireCode),
                a3: lrk,
                a4: wrk,
                a5: dtr,
                a6: probeID,
                a7: 0
            ))
            if needed == 1, let name = Self.connectionMatrixProbeName(probeID) {
                result.insert(name)
            }
        }
        return result
    }

    static func connectionMatrixProbeName(_ id: UInt64) -> String? {
        switch id {
        case 0: "tart"
        case 1: "clone"
        case 2: "boot"
        case 3: "screenCaptureKit"
        case 4: "axUIElement"
        case 5: "verifiedStop"
        case 6: "runtimeBuildMatch"
        case 7: "wdaMJPEG"
        case 8: "xcTestTree"
        case 10: "avdMatch"
        case 11: "emulatorSerial"
        case 12: "bootCompleted"
        case 13: "scrcpy"
        case 14: "uiAutomation"
        case 15: "posture"
        case 16: "qemuHVF"
        case 17: "qmpQueryCommands"
        case 18: "agentHealth"
        case 19: "wgc"
        case 20: "uia"
        case 21: "verifiedProcessExit"
        case 22: "limaJSONInventory"
        case 23: "grimPNG"
        case 24: "atSPI2"
        case 25: "notoSansCJKSC"
        case 26: "devEco61"
        case 27: "emulatorList"
        case 28: "emulatorStart"
        case 29: "hdcEmulator"
        case 30: "uiTestScreenCap"
        case 31: "dumpLayout"
        case 32: "browserRevision"
        case 33: "isolatedContext"
        case 34: "cdpScreencast"
        case 35: "dom"
        case 36: "ax"
        case 37: "axeCore"
        case 38: "simctl"
        case 39: "adbDeviceSerial"
        case 40: "hdcDeviceTarget"
        case 41: "devicectlUDID"
        case 42: "sshReachable"
        case 43: "remoteDisplay"
        case 44: "remoteUrlReachable"
        case 45: "hostWindowConsent"
        default: nil
        }
    }

    static func probes(_ platform: FaberPlatform, _ operation: UInt8) -> Set<String> {
        var result = Set<String>()
        var index = 0
        while true {
            let name = faber_probe_name_v1(ProjectTargetPolicy.platformID(platform), operation, index)
            guard name.len > 0, let data = name.data else { return result }
            result.insert(String(decoding: UnsafeBufferPointer(start: data, count: name.len), as: UTF8.self))
            index += 1
        }
    }
}

extension LinuxPreview {
    /// Never infer ownership from the generic Linux guest or from a failed lookup.
    func inventoryState(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) throws -> String {
        try Self.inventoryState(name: desktop.defaultDevice, executor: executor)
    }

    package static func inventoryState(name: String, executor: any RuntimeCommandExecutor, console: Bool = false) throws -> String {
        struct Guest: Decodable { let name, status: String; let vmType: String? }
        let command = RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--json", name])
        guard let output = try? executor.execute(command), output.exitCode == 0,
              let guest = try? JSONDecoder().decode(Guest.self, from: output.stdout),
              guest.name == name, !console || guest.vmType == "qemu", ["running", "stopped"].contains(guest.status.lowercased()) else {
            let cli = FaberRuntimeProfile.current.cliName
            throw JSONRPCError.offline("Cannot verify \(name). Check \(cli) vm list or run \(FaberRemediation.command(for: .linux, name: name, cliName: cli)).")
        }
        return guest.status.lowercased()
    }

    /// Only invoke the same guest drivers used by the requested operation.
    func probe(_ operation: CapabilityOperation, thenInspect: Bool = false, live: LiveSession, executor: any RuntimeCommandExecutor) throws {
        guard live.platform == .linux, live.device == desktop.defaultDevice, live.host == "local" else {
            throw JSONRPCError.offline("The Linux preview guest changed.")
        }
        let driver = DesktopObservationDriver(executor: executor)
        let checks = operation.requirements(for: .linux).union(thenInspect ? CapabilityOperation.inspect.requirements(for: .linux) : [])
        if checks.contains("grimPNG"), (try? driver.frame(live)) == nil {
            throw JSONRPCError.offline("Cannot capture \(desktop.defaultDevice). Check grim and the guest compositor.")
        }
        if checks.contains("atSPI2"), (try? driver.tree(live).isEmpty) != false {
            throw JSONRPCError.offline("No AT-SPI2 tree is available in \(desktop.defaultDevice).")
        }
        if checks.contains("notoSansCJKSC") {
            let fontCmd = RuntimeCommandSpec(
                executable: "limactl",
                arguments: ["shell", "--workdir=/tmp", desktop.defaultDevice, "--", "fc-list", ":", "family"]
            )
            guard let output = try? executor.execute(fontCmd), output.exitCode == 0,
                  output.stdoutString.split(whereSeparator: { $0.isNewline || $0 == "," }).contains(where: {
                      $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Noto Sans CJK SC") == .orderedSame
                  }) else {
                throw JSONRPCError.offline("Noto Sans CJK SC is not installed in \(desktop.defaultDevice).")
            }
        }
    }
}

extension DaemonRouter {
    func requireStartCapability(_ request: SessionStart, pinned: RuntimeSessions? = nil) throws {
        let runtime: any SessionRuntime = pinned ?? self.runtime
        let sessions = runtime as? RuntimeSessions
        let machinesDoc = MachinesRegistry.loadOrDefault(from: paths.machinesConfigURL).document
        let platformCfg = machinesDoc.platformConfig(for: request.platform)
        let hasRemoteSSH = sessions?.remoteSSHHost(for: request.platform) != nil
        let isBareMetalSSHLinux = request.platform == .linux &&
            machinesDoc.resolvedLinuxRemoteKind() == .bareMetalSSH &&
            hasRemoteSSH
        let managedLinux = request.platform == .linux && !isBareMetalSSHLinux && request.device.map {
            LocalVMManager.isManagedLinuxDesktop(.linux, name: $0)
        } == true
        let preview = managedLinux ? try LinuxPreview(
            path: request.manifestPath, targetId: request.targetId,
            device: request.device, bundle: request.bundleId
        ) : nil
        let explicitPhysicalSelector = [.ios, .android, .harmony].contains(request.platform) && (
            request.device?.hasPrefix("physical:") == true
                || (request.device.map { MobileDeviceSelector.isUnambiguousPhysicalGuestKey("mobile:\(request.platform.rawValue):\($0)", platform: request.platform) } == true)
        )
        let activeMode: MachineConnectionMode = {
            if platformCfg.activeMode == .physicalDevice || explicitPhysicalSelector { return .physicalDevice }
            if platformCfg.activeMode == .hostWindowOptIn && request.platform == .macos { return .hostWindowOptIn }
            if hasRemoteSSH || platformCfg.activeMode == .lanSSH { return .lanSSH }
            return MachineConnectionMode.defaultMode(for: request.platform)
        }()
        let linuxRK: UInt64 = (request.platform == .linux && activeMode == .lanSSH)
            ? (machinesDoc.resolvedLinuxRemoteKind() ?? .remoteLima).wireCode
            : 0
        let webRK: UInt64 = (request.platform == .web && activeMode == .lanSSH)
            ? (machinesDoc.resolvedWebRemoteKind() ?? .remoteBrowser).wireCode
            : 0
        let linuxPreviewKind: UInt64 = managedLinux ? (preview != nil ? 1 : 2) : 0
        var windowsQemuMatch = false
        if request.platform == .windows, let sessions, activeMode == .localVM {
            let guest = sessions.windows.probeWindowsDefaultVM()
            windowsQemuMatch = guest.provisioned && guest.backend == PlatformVMBackend.qemuHVF.rawValue &&
                guest.vmName == (request.device ?? LocalVMManager.defaultVMName(for: .windows))
        }
        let route = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
            op: 3,
            a0: request.platform.connectionMatrixCode,
            a1: activeMode.wireCode,
            a2: linuxRK,
            a3: webRK,
            a4: sessions != nil ? 1 : 0,
            a5: linuxPreviewKind,
            a6: windowsQemuMatch ? 1 : 0,
            a7: activeMode == .hostWindowOptIn ? 1 : 0
        ))
        switch route {
        case 0:
            throw JSONRPCError.invalid("Connection mode '\(activeMode.rawValue)' is not allowed for platform '\(request.platform.rawValue)'.")
        case 2:
            if let preview, let sessions {
                _ = try preview.inventoryState(executor: sessions.windows.executor)
            }
            return
        case 3:
            if let name = request.device, let sessions {
                _ = try LinuxPreview.inventoryState(name: name, executor: sessions.windows.executor, console: true)
            }
            return
        case 4:
            throw JSONRPCError.invalid("A managed Linux console requires a local guest.")
        case 5, 6, 7, 8, 10, 11:
            // Remote SSH, local provisioned Windows QEMU-HVF, physical device, explicit host-window opt-in,
            // Web remote_url, and bare-metal Linux SSH never demand local hypervisor/emulator probes.
            return
        case 9:
            throw JSONRPCError.invalid("Host Window mode requires explicit Decision #254 opt-in consent on macOS.")
        default:
            try requireCapability(.start, for: request.platform)
        }
    }

    func requireCapability(_ operation: CapabilityOperation, for session: Session, thenInspect: Bool = false) throws {
        let sessions = runtime as? RuntimeSessions
        let live = sessions.flatMap { try? $0.nativeGuest(session) }
        let isBareMetalSSHLinux = session.platform == .linux && live.map {
            LinuxLiveAdapter.isBareMetalSSH(metadata: $0.metadata)
        } == true
        let managedLinux = session.platform == .linux && !isBareMetalSSHLinux &&
            LocalVMManager.isManagedLinuxDesktop(.linux, name: session.device)
        let preview = managedLinux ? try LinuxPreview(
            path: session.manifestPath, targetId: session.targetId, device: session.device
        ) : nil
        let machinesDoc = MachinesRegistry.loadOrDefault(from: paths.machinesConfigURL).document
        let hasLocalVMPID = live?.metadata["vmPID"] != nil
        let liveIsRemote = live.map {
            $0.host != "local" && !(session.platform == .windows && hasLocalVMPID)
        } ?? false
        let liveIsPhysical = live.map(MobileObservationDriver.isPhysicalSession) == true
            || live?.metadata["connectionMode"] == MachineConnectionMode.physicalDevice.rawValue
            || live?.metadata["deviceClass"] == "physical"
            || (machinesDoc.platformConfig(for: session.platform).activeMode == .physicalDevice && !liveIsRemote)
        let liveIsHostWindow = live?.metadata["allowHostWindow"] == "1"
        let activeMode: MachineConnectionMode = {
            if liveIsPhysical { return .physicalDevice }
            if liveIsHostWindow && session.platform == .macos { return .hostWindowOptIn }
            if liveIsRemote { return .lanSSH }
            return MachineConnectionMode.defaultMode(for: session.platform)
        }()
        let liveKind: UInt64 = {
            guard let live else { return 0 }
            if live.metadata["transport"] == "qemu-rfb" && live.metadata["vmPID"] != nil { return 2 }
            return 1
        }()
        let route = faber_connection_matrix_eval_v1(FaberConnectionMatrixInput(
            op: 4,
            a0: session.platform.connectionMatrixCode,
            a1: activeMode.wireCode,
            a2: UInt64(operation.wireCode),
            a3: thenInspect ? 1 : 0,
            a4: sessions != nil ? 1 : 0,
            a5: liveKind,
            a6: (managedLinux && preview != nil) ? 1 : 0,
            a7: live?.metadata["linuxConsoleOnly"] == "1" ? 1 : 0
        ))
        switch route {
        case 0:
            throw JSONRPCError.invalid("Invalid connection mode '\(activeMode.rawValue)' for platform '\(session.platform.rawValue)'.")
        case 2, 4, 5, 6:
            // Preserve legacy behavior: remote Linux non-managed sessions still bypass local hypervisor probes,
            // physical devices bypass emulator probes, and qemu-rfb without thenInspect bypasses inspect.
            return
        case 3:
            if let sessions, let preview {
                let liveGuest = try sessions.nativeGuest(session)
                _ = try preview.evidence(liveGuest, console: operation == .capture && !thenInspect)
                try preview.probe(operation, thenInspect: thenInspect, live: liveGuest, executor: sessions.windows.executor)
            }
            return
        default:
            try requireCapability(operation, for: session.platform)
            if thenInspect { try requireCapability(.inspect, for: session.platform) }
        }
    }

    func requireCapability(_ operation: CapabilityOperation, for platform: FaberPlatform) throws {
        let required = operation.requirements(for: platform)
        guard !required.isEmpty else { return }

        // Existing installations without a doctor history keep the legacy
        // sampled-preview path. A pending or damaged record is not legacy.
        let recorded = try ledger.runtimeCapability(platform, includePending: true)
        let matches = mobileIdentity.matches(paths: paths, platform: platform, fingerprint: recorded?.fingerprint)
        let proof = recorded ?? RuntimeCapability(platform: platform, fingerprint: nil, checkedAt: "",
            status: "UNKNOWN", passed: [], quarantined: [], remediation: nil)
        let fingerprint = Array((proof.fingerprint ?? "").utf8)
        let raw = Array(proof.status.utf8)
        let status = faber_proof_status_v1(raw, raw.count)
        let plan = faber_proof_state_v1(matches, recorded != nil, proof.platform == platform,
            faber_registry_digest_v1(fingerprint, fingerprint.count), status != 0, status == 2)
        if plan == 1 { return }
        let valid = plan >= 2
        let decisions = required.map { name in
            (name, faber_proof_requirement_v1(valid, proof.passed.contains(name),
                proof.quarantined.contains(name), plan == 3))
        }
        let missing = decisions.compactMap { $0.1 == 0 ? nil : $0.0 }
        guard !missing.isEmpty else { return }

        let incompatible = decisions.contains { $0.1 == 3 }
        let recovery = "Run faber doctor --platform \(platform.rawValue) --deep after repairing the runtime."
        let remediation = valid ? proof.remediation.flatMap { $0.isEmpty ? nil : $0 } ?? recovery : recovery
        let names = missing.sorted()
        throw JSONRPCError(code: incompatible ? -32005 : -32003,
            message: "\(platform.rawValue) \(operation.rawValue) requires \(names.joined(separator: ", ")). \(remediation)",
            data: .object([
                "exitCode": .integer(incompatible ? 5 : 3),
                "status": .string(incompatible ? "INCOMPATIBLE" : "UNKNOWN"),
                "platform": .string(platform.rawValue), "operation": .string(operation.rawValue),
                "quarantined": .array(names.map(JSONValue.string)), "remediation": .string(remediation)
            ]))
    }
}
