import Foundation

// MARK: - Phase 2 & Phase 3 Capability-Reporting Adapters

/// Shared base behavior for Phase 2/3 adapters that report real host/remote tool capabilities
/// today and plug directly into `LiveSessionManager` in subsequent phases.
private func stubUnimplemented(_ platform: LivePlatform, note: String) -> LiveRuntimeError {
    .adapterNotImplemented(platform: platform, note: note)
}

private func hostLabel(for host: String?) -> String {
    guard let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return "local"
    }
    return host
}

private func probeVirtualizationFramework(host: String?, executor: any RuntimeCommandExecutor) -> LiveToolProbe {
    #if FABER_APP_STORE
    return LiveToolProbe(
        tool: "Virtualization.framework",
        available: false,
        path: nil,
        version: "disabled-in-app-store-sandbox"
    )
    #else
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
    #endif
}

/// Phase 2 Linux live adapter stub (probes `limactl` + `Virtualization.framework`).
public struct LinuxLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .linux
    public let isImplemented: Bool = false
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let lima = prober.probeTool("limactl", versionArgs: ["--version"], host: host)
        let vz = probeVirtualizationFramework(host: host, executor: executor)
        return LiveCapabilityStatus(
            platform: .linux,
            tier: platform.tier,
            available: lima.available || vz.available,
            implemented: false,
            host: hostLabel(for: host),
            tools: [lima, vz],
            notes: "Phase 2 target: VZLinuxBootLoader / Lima Wayland live surface."
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        throw stubUnimplemented(.linux, note: "Scheduled for Phase 2 (VZLinuxBootLoader / Lima Wayland).")
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.linux, note: "Scheduled for Phase 2.")
    }

    public func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.linux, note: "Scheduled for Phase 2.")
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.linux, note: "Scheduled for Phase 2.")
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        throw stubUnimplemented(.linux, note: "Scheduled for Phase 2.")
    }
}

/// Phase 2 macOS live adapter stub (probes `Virtualization.framework`, `tart`, `gvproxy`).
public struct MacOSLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .macos
    public let isImplemented: Bool = false
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let vz = probeVirtualizationFramework(host: host, executor: executor)
        let tart = prober.probeTool("tart", versionArgs: ["--version"], host: host)
        let gvproxy = prober.probeTool("gvproxy", versionArgs: ["-version"], host: host)
        return LiveCapabilityStatus(
            platform: .macos,
            tier: platform.tier,
            available: vz.available || tart.available,
            implemented: false,
            host: hostLabel(for: host),
            tools: [vz, tart, gvproxy],
            notes: "Phase 2 target: VZMacOSBootLoader + virtio-fs mailbox + gvproxy (unsandboxed only)."
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        throw stubUnimplemented(.macos, note: "Scheduled for Phase 2 (VZMacOSBootLoader + virtio-fs mailbox).")
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.macos, note: "Scheduled for Phase 2.")
    }

    public func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.macos, note: "Scheduled for Phase 2.")
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.macos, note: "Scheduled for Phase 2.")
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        throw stubUnimplemented(.macos, note: "Scheduled for Phase 2.")
    }
}

/// Phase 3 HarmonyOS NEXT live adapter stub (probes `hdc`).
public struct HarmonyLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .harmony
    public let isImplemented: Bool = false
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hdc = prober.probeTool("hdc", versionArgs: ["-v"], host: host)
        return LiveCapabilityStatus(
            platform: .harmony,
            tier: platform.tier,
            available: hdc.available,
            implemented: false,
            host: hostLabel(for: host),
            tools: [hdc],
            notes: "Phase 3 target: DevEco Studio ARM64 Emulator (-headLess) + hdc + uitest."
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        throw stubUnimplemented(.harmony, note: "Scheduled for Phase 3 (DevEco Emulator + hdc).")
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.harmony, note: "Scheduled for Phase 3.")
    }

    public func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.harmony, note: "Scheduled for Phase 3.")
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.harmony, note: "Scheduled for Phase 3.")
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        throw stubUnimplemented(.harmony, note: "Scheduled for Phase 3.")
    }
}

/// Phase 3 Windows 11 remote live adapter stub (probes `xfreerdp` / `xfreerdp3`).
public struct WindowsLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .windows
    public let isImplemented: Bool = false
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let rdp = prober.probeTool("xfreerdp", versionArgs: ["--version"], host: host)
        let rdp3 = prober.probeTool("xfreerdp3", versionArgs: ["--version"], host: host)
        let effective = rdp.available ? rdp : (rdp3.available ? rdp3 : rdp)
        return LiveCapabilityStatus(
            platform: .windows,
            tier: platform.tier,
            available: rdp.available || rdp3.available,
            implemented: false,
            host: hostLabel(for: host),
            tools: [effective],
            notes: "Phase 3 target: Remote Windows 11 node via FreeRDP/WebRTC + faber-win-agent."
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        throw stubUnimplemented(.windows, note: "Scheduled for Phase 3 (Remote FreeRDP + faber-win-agent).")
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.windows, note: "Scheduled for Phase 3.")
    }

    public func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.windows, note: "Scheduled for Phase 3.")
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        throw stubUnimplemented(.windows, note: "Scheduled for Phase 3.")
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        throw stubUnimplemented(.windows, note: "Scheduled for Phase 3.")
    }
}
