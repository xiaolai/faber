#if !FABER_APP_STORE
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

    static func inventoryState(name: String, executor: any RuntimeCommandExecutor, console: Bool = false) throws -> String {
        struct Guest: Decodable { let name, status: String; let vmType: String? }
        let command = RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--json", name])
        guard let output = try? executor.execute(command), output.exitCode == 0,
              let guest = try? JSONDecoder().decode(Guest.self, from: output.stdout),
              guest.name == name, !console || guest.vmType == "qemu", ["running", "stopped"].contains(guest.status.lowercased()) else {
            let cli = FaberRuntimeProfile.current.cliName
            throw JSONRPCError.offline("Cannot verify \(name). Check \(cli) vm list or run \(cli) vm setup linux --name \(name).")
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
        if request.platform == .linux, let sessions = runtime as? RuntimeSessions,
           let name = request.device, LocalVMManager.isManagedLinuxDesktop(.linux, name: name) {
            if let preview = try LinuxPreview(path: request.manifestPath, targetId: request.targetId,
                                              device: name, bundle: request.bundleId) {
                _ = try preview.inventoryState(executor: sessions.windows.executor)
            } else {
                guard sessions.remoteSSHHost(for: .linux) == nil else {
                    throw JSONRPCError.invalid("A managed Linux console requires a local guest.")
                }
                _ = try LinuxPreview.inventoryState(name: name, executor: sessions.windows.executor, console: true)
            }
            return
        }
        if let sessions = runtime as? RuntimeSessions,
           faber_remote_guest_v1(request.platform == .macos, request.platform == .windows,
              sessions.remoteSSHHost(for: request.platform) != nil, false, true, false) {
            return
        }
        if request.platform == .windows, let sessions = runtime as? RuntimeSessions,
           sessions.remoteSSHHost(for: .windows) == nil {
            let guest = sessions.windows.probeWindowsDefaultVM()
            // A guest may still be in the installer. The managed launch path
            // requires matching QEMU ownership and a working display socket.
            if guest.provisioned, guest.backend == PlatformVMBackend.qemuHVF.rawValue,
               guest.vmName == (request.device ?? LocalVMManager.defaultVMName(for: .windows)) { return }
        }
        try requireCapability(.start, for: request.platform)
    }

    func requireCapability(_ operation: CapabilityOperation, for session: Session, thenInspect: Bool = false) throws {
        // A managed display is supplied by the hypervisor. The console driver
        // checks socket peer PID and VM ownership on connect, independently of SSH.
        if operation == .capture, let sessions = runtime as? RuntimeSessions, let live = try? sessions.nativeGuest(session),
           session.platform == .windows || (session.platform == .linux && !thenInspect && live.metadata["linuxConsoleOnly"] == "1"),
           live.metadata["transport"] == "qemu-rfb", live.metadata["vmPID"] != nil { return }
        let path = faber_proof_path_v1(operation.wireCode, session.platform == .linux)
        if path == 1,
           let sessions = runtime as? RuntimeSessions,
           LocalVMManager.isManagedLinuxDesktop(.linux, name: session.device),
           let preview = try LinuxPreview(path: session.manifestPath, targetId: session.targetId, device: session.device) {
            let live = try sessions.nativeGuest(session)
            _ = try preview.evidence(live, console: operation == .capture && !thenInspect)
            try preview.probe(operation, thenInspect: thenInspect, live: live, executor: sessions.windows.executor)
            return
        }
        let interactive = path == 2
        if faber_remote_guest_v1(session.platform == .macos, session.platform == .windows,
                                 true, false, false, interactive),
           let sessions = runtime as? RuntimeSessions, let live = try? sessions.nativeGuest(session),
           faber_remote_guest_v1(session.platform == .macos, session.platform == .windows,
                                 live.host != "local", live.metadata["vmPID"] != nil, false, interactive) {
            return
        }
        try requireCapability(operation, for: session.platform)
        if thenInspect { try requireCapability(.inspect, for: session.platform) }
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
#endif
