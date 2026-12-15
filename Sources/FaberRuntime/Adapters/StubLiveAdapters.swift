import Foundation

// MARK: - Phase 3 Capability-Reporting Adapters

/// Shared base behavior for Phase 3 adapters that report real host/remote tool capabilities
/// today and plug directly into `LiveSessionManager` in Phase 3.
private func stubUnimplemented(_ platform: LivePlatform, note: String) -> LiveRuntimeError {
    .adapterNotImplemented(platform: platform, note: note)
}

private func hostLabel(for host: String?) -> String {
    guard let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return "local"
    }
    return host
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
