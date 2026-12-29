import Darwin
import FaberProtocol
import FaberRust
import FaberRuntime
import Foundation
import Synchronization

enum CheckpointFailure: Error, LocalizedError {
    case resumeUnverified

    var errorDescription: String? {
        switch self {
        case .resumeUnverified:
            return "Target resume could not be verified after restore."
        }
    }
}

enum CheckpointOperation: String, Sendable { case snapshot, restore, suspend, resume }

/// Weak box + per-router registry so `DaemonRouter` (defined in `FaberDaemonService.swift`)
/// gets a durable `GuestScheduler` + `GuestReservationStore` without requiring stored-property edits.
private final class WeakRouterBox: @unchecked Sendable {
    weak var router: DaemonRouter?
    init(_ router: DaemonRouter) { self.router = router }
}

private final class RouterSchedulerEntry: Sendable {
    let box: WeakRouterBox
    let scheduler: GuestScheduler
    let leaseBySession = Mutex<[String: String]>([:])

    init(box: WeakRouterBox, scheduler: GuestScheduler) {
        self.box = box
        self.scheduler = scheduler
    }
}

private let routerSchedulerRegistry = Mutex<[ObjectIdentifier: RouterSchedulerEntry]>([:])

/// Only the service that has acquired the sockets may respond to pressure.
/// Event delivery stays responsive while a guest is saving its state.
final class MemoryPressureMonitor: @unchecked Sendable {
    private let source = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: DispatchQueue(label: "faber.pressure"))
    private let evictionQueue = DispatchQueue(label: "faber.eviction", qos: .userInitiated)

    init(router: DaemonRouter) {
        source.setEventHandler { [weak self, weak router] in
            guard let self, let router else { return }
            let event = source.data
            let level: ResourceGovernor.Pressure = event.contains(.critical) ? .critical :
                event.contains(.warning) ? .warning : .normal
            if let victim = router.governor.pressureChanged(level) {
                evictionQueue.async { [weak router] in router?.evict(victim) }
            }
        }
        source.activate()
    }

    deinit { source.cancel() }
}

extension DaemonRouter {
    /// Unified persistent scheduler for all daemon session starts, probes, previews, and verifications.
    func guestScheduler() throws -> GuestScheduler {
        try routerSchedulerEntry().scheduler
    }

    /// Resolve the canonical `ResourceGovernor` key for a `SQLiteLedger` session ID,
    /// falling back to `sessionId` for legacy sessions that predate `GuestReservationStore`.
    func governorGuestKey(forSession sessionId: String) -> String {
        guard let entry = try? routerSchedulerEntry() else { return sessionId }
        if let leaseId = entry.leaseBySession.withLock({ $0[sessionId] }),
           let rec = try? entry.scheduler.store.record(leaseId: leaseId) {
            return GuestScheduler.guestKey(host: rec.host, guest: rec.guest)
        }
        if let active = (try? entry.scheduler.store.activeRecords())?.first(where: {
            $0.processIdentity == sessionId || $0.guest == sessionId
        }) {
            return GuestScheduler.guestKey(host: active.host, guest: active.guest)
        }
        return sessionId
    }

    /// Resolve a `ResourceGovernor` victim/guest key back to the `SQLiteLedger` session ID.
    func sessionId(forGovernorGuestKey guestKey: String) -> String {
        guard let entry = try? routerSchedulerEntry() else { return guestKey }
        if let active = (try? entry.scheduler.store.activeRecords())?.first(where: {
            GuestScheduler.guestKey(host: $0.host, guest: $0.guest) == guestKey
        }) {
            return active.processIdentity ?? active.guest
        }
        return guestKey
    }

    private func routerSchedulerEntry() throws -> RouterSchedulerEntry {
        let key = ObjectIdentifier(self)
        if let existing = routerSchedulerRegistry.withLock({ map -> RouterSchedulerEntry? in
            if let entry = map[key], entry.box.router === self {
                return entry
            }
            return nil
        }) {
            return existing
        }
        let storeURL = paths.databaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("guest-reservations.sqlite")
        let store = try GuestReservationStore(url: storeURL)
        let vmVolume = paths == .standard
            ? LocalVMManager.defaultVMRootDirectory
            : paths.rootURL.appendingPathComponent("vms")
        let scheduler = GuestScheduler(governor: governor, store: store, volumeURL: vmVolume)
        let entry = RouterSchedulerEntry(box: WeakRouterBox(self), scheduler: scheduler)
        routerSchedulerRegistry.withLock { map in
            map = map.filter { $0.value.box.router != nil }
            map[key] = entry
        }
        return entry
    }

    func configuredGuestRAMBytes(for charge: ResourceGovernor.Reservation) -> UInt64? {
        let bytes = faber_guest_memory_v1(ProjectTargetPolicy.platformID(charge.platform), charge.ramBytes, false)
        return bytes == 0 && charge.platform != .web ? nil : bytes
    }

    private func resolvedCanonicalCaptureKind(for live: LiveSession, platform: FaberPlatform) -> CaptureKind {
        if let rawMode = live.metadata["captureMode"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawMode.isEmpty {
            if let browserMode = WebBrowserCaptureMode(rawValue: rawMode) {
                return browserMode.protocolCaptureKind
            }
            switch rawMode {
            case "preview", "sampled_preview", "sampled-preview":
                return .sampledPreview
            case "settled_still", "settled-still":
                return .settledStill
            case "continuous_video", "continuous-video":
                return .continuousVideo
            default:
                if let direct = CaptureKind(rawValue: rawMode) {
                    return direct
                }
            }
        }
        return .sampledPreview
    }

    func guestJobRequest(for request: SessionStart, charge: ResourceGovernor.Reservation,
                         pinned: RuntimeSessions? = nil) throws -> GuestJobRequest {
        let runtime: any SessionRuntime = pinned ?? self.runtime
        let sessions = runtime as? RuntimeSessions
        let resolvedDevice = try sessions?.resolvedGuestDevice(for: request) ?? request.device
        let configuredRemoteHost = sessions?.remoteSSHHost(for: request.platform)
        let remoteHost: String?
        if request.platform == .linux,
           let overrideHost = try sessions?.resolvedBareMetalLinuxHost(explicitDevice: request.device) {
            remoteHost = overrideHost
        } else {
            remoteHost = configuredRemoteHost
        }
        let canonical = GuestScheduler.canonicalGuestDescriptor(
            platform: request.platform,
            host: remoteHost ?? "local",
            device: resolvedDevice,
            targetId: request.targetId,
            dedicatedBrowser: sessions?.dedicatedBrowser == true
        )
        return GuestJobRequest(
            host: canonical.host,
            guest: canonical.guest,
            platform: request.platform,
            workloadKind: canonical.workloadKind,
            jobId: request.targetId,
            hostGuestRAMBytes: remoteHost != nil
                ? nil
                : (charge.platform == .web && !canonical.standaloneHostPlatform ? nil : configuredGuestRAMBytes(for: charge)),
            requiresExclusiveForeground: canonical.requiresExclusiveForeground,
            measured: false,
            standaloneHostPlatform: canonical.standaloneHostPlatform
        )
    }

    func startSession(_ initial: SessionStart) throws -> JSONValue {
        let pinned = try (self.runtime as? RuntimeSessions)?.pinnedForStart()
        let runtime: any SessionRuntime = pinned ?? self.runtime
        let request: SessionStart
        if let sessions = runtime as? RuntimeSessions, let platform = LivePlatform(rawValue: initial.platform.rawValue),
           LocalVMManager.supportedPlatforms.contains(platform) {
            let device = try sessions.resolvedGuestDevice(for: initial) ?? LocalVMManager.defaultVMName(for: platform)
            request = SessionStart(targetId: initial.targetId, platform: initial.platform, device: device,
                                   posture: initial.posture, viewport: initial.viewport, baseURL: initial.baseURL,
                                   bundleId: initial.bundleId, manifestPath: initial.manifestPath,
                                   settleIgnoreRegions: initial.settleIgnoreRegions,
                                   settleAllowLocalizedTick: initial.settleAllowLocalizedTick)
        } else if let sessions = runtime as? RuntimeSessions, let platform = LivePlatform(rawValue: initial.platform.rawValue),
                  PlatformCapabilityMetadata.descriptor(for: platform).family == .mobile {
            let device = try sessions.resolvedGuestDevice(for: initial)
            request = SessionStart(targetId: initial.targetId, platform: initial.platform, device: device,
                                   posture: initial.posture, viewport: initial.viewport, baseURL: initial.baseURL,
                                   bundleId: initial.bundleId, manifestPath: initial.manifestPath,
                                   settleIgnoreRegions: initial.settleIgnoreRegions,
                                   settleAllowLocalizedTick: initial.settleAllowLocalizedTick)
        } else {
            request = initial
        }
        try requireStartCapability(request, pinned: pinned)
        let machinesDoc = MachinesRegistry.loadOrDefault(from: paths.machinesConfigURL).document
        let isPhysicalMobile = request.device?.hasPrefix("physical:") == true
            || (machinesDoc.platformConfig(for: request.platform).activeMode == .physicalDevice
                && [.ios, .android, .harmony].contains(request.platform))
        if request.posture != nil
            && !isPhysicalMobile
            && !(request.platform == .linux && request.posture == .desktop &&
                 LocalVMManager.isManagedLinuxDesktop(.linux, name: request.device)) {
            try requireCapability(.posture, for: request.platform)
        }
        let entry = try routerSchedulerEntry()
        let scheduler = entry.scheduler
        let charge = try runtime.reservation(for: request)
        let jobRequest = try guestJobRequest(for: request, charge: charge, pinned: pinned)

        // Commit durable `.reserving` intent & canonical (host, guest, bootGeneration)
        // reservation BEFORE launching any runtime/VM.
        let decision = try scheduler.submit(jobRequest, enqueueOnTemporaryShortage: false)
        let lease: GuestLease
        switch decision {
        case .admitted(let admitted):
            lease = admitted
        case .queued(_, _, let reason):
            throw ResourceGovernor.Refusal(
                reason: reason,
                usage: governor.usage,
                requestedBytes: charge.ramBytes,
                requiredDiskBytes: ResourceGovernor.diskFloorBytes
                    .addingSaturatedForControl(governor.usage.cloneGrowthBytes)
                    .addingSaturatedForControl(charge.growthBytes),
                availableDiskBytes: nil
            )
        case .unavailable(let remediation):
            throw ResourceGovernor.Refusal(
                reason: remediation,
                usage: governor.usage,
                requestedBytes: charge.ramBytes,
                requiredDiskBytes: ResourceGovernor.diskFloorBytes
                    .addingSaturatedForControl(governor.usage.cloneGrowthBytes)
                    .addingSaturatedForControl(charge.growthBytes),
                availableDiskBytes: nil
            )
        case .rejected(let reason):
            throw ResourceGovernor.Refusal(
                reason: reason,
                usage: governor.usage,
                requestedBytes: charge.ramBytes,
                requiredDiskBytes: ResourceGovernor.diskFloorBytes
                    .addingSaturatedForControl(governor.usage.cloneGrowthBytes)
                    .addingSaturatedForControl(charge.growthBytes),
                availableDiskBytes: nil
            )
        }

        let live: LiveSession
        do {
            live = try runtime.start(request)
        } catch {
            throw scheduler.recordStartFailure(leaseId: lease.leaseId, error: error)
        }

        let record: Session
        do {
            guard faber_resource_launch_match_v1(live.platform.rawValue == request.platform.rawValue, !live.sessionId.isEmpty) else {
                throw JSONRPCError.offline("Unexpected runtime platform")
            }
            // Persist the adapter identity before publishing the session in the other database.
            // Recovery can now correlate either side of the ledger commit to one physical guest.
            _ = try scheduler.confirmLaunched(leaseId: lease.leaseId, processIdentity: live.sessionId)
            record = try ledger.startSession(
                targetId: request.targetId,
                platform: request.platform,
                device: live.device,
                posture: live.posture?.rawValue,
                captureKind: resolvedCanonicalCaptureKind(for: live, platform: request.platform),
                sessionId: live.sessionId,
                manifestPath: request.manifestPath,
                ramReservedBytes: charge.ramBytes,
                diskReservedBytes: charge.growthBytes
            )
        } catch {
            do {
                try runtime.discardStart(live)
                try scheduler.confirmSessionExit(leaseId: lease.leaseId, releaseHost: true)
            } catch {
                // Compensation failed: keep reservation active as `.unverified`!
                _ = try? scheduler.failLaunch(
                    leaseId: lease.leaseId,
                    confirmedNotRunning: false,
                    releaseHostIfIdle: false
                )
                throw error
            }
            throw error
        }

        entry.leaseBySession.withLock { $0[live.sessionId] = lease.leaseId }
        exportLiveSessionsSnapshot()
        if record.platform == .linux, let message = live.metadata["linuxLaunchError"] {
            if live.metadata["linuxBootedHere"] == "1", (try? stopUnderOwnershipLock(record)) != nil {
                throw JSONRPCError.offline(message + " The VM was stopped. Retry target up after correcting the build.")
            }
            linuxRefreshErrors.withLock { $0[record.session] = message }
            throw JSONRPCError.offline(message + " Release the running VM with faber target down --id \(record.session) before retrying.")
        }
        return try withInspectionPolicy(JSONValue(encoding: record), session: record, started: live)
    }

    func recoverReservations() throws {
        let entry = try routerSchedulerEntry()
        let scheduler = entry.scheduler
        let sessions = try ledger.sessions(includeSuspended: true)
        let sessionById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.session, $0) })

        // Re-probe actual live processes, VMs, and adapter registrations instead of trusting SQLite alone.
        let preRecoveryRecords = try scheduler.store.activeRecords()
        // Older builds published sessions before recording the driver ID.
        // Repair only a unique target+physical guest match, never guess between leases.
        for rec in preRecoveryRecords where rec.state == .reserving && rec.processIdentity == nil {
            let matches = sessions.filter { session in
                guard faber_resource_repair_match_v1(session.targetId == rec.jobId, session.platform == rec.platform,
                      !preRecoveryRecords.contains(where: { $0.processIdentity == session.session })) else { return false }
                let descriptor = GuestScheduler.canonicalGuestDescriptor(
                    platform: session.platform, host: rec.host, device: session.device, targetId: session.targetId,
                    dedicatedBrowser: (runtime as? RuntimeSessions)?.dedicatedBrowser == true
                )
                return descriptor.guest == rec.guest
            }
            guard let match = matches.first, faber_resource_repair_unique_v1(matches.count == 1,
                  preRecoveryRecords.filter({ $0.jobId == rec.jobId && $0.guest == rec.guest &&
                      $0.host == rec.host && $0.state == .reserving }).count == 1) else { continue }
            _ = try scheduler.store.updateState(
                leaseId: rec.leaseId, state: .unverified, processIdentity: match.session
            )
        }
        // Older builds could commit either resume transition before updating
        // the suspended lease. Reacquire RAM before running liveness probes.
        for rec in preRecoveryRecords where rec.state == .suspended {
            let matchedSession = rec.processIdentity.flatMap { sessionById[$0] } ?? sessionById[rec.guest]
            if let matchedSession, ["unverified", "running"].contains(matchedSession.status) {
                let ram = matchedSession.ramReservedBytes > 0 ? matchedSession.ramReservedBytes : rec.ramReservedBytes
                _ = try scheduler.store.updateState(
                    leaseId: rec.leaseId,
                    state: .unverified,
                    ramReservedBytes: ram
                )
                _ = try scheduler.store.updateGuestInstanceState(
                    host: rec.host,
                    guest: rec.guest,
                    state: .unverified
                )
            }
        }
        let runtimeSessions = runtime as? RuntimeSessions
        let liveRegistrations = (try? runtimeSessions?.registrations()) ?? []
        let liveRegistrationBySessionId = Dictionary(
            liveRegistrations.map { ($0.sessionId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        var vmStateByGuestKey: [String: String] = [:]
        let hasTrackedVM = try scheduler.store.activeGuestInstances().contains { $0.host == "local" && $0.guest.hasPrefix("vm:") }
        func parseLivePID(_ live: LiveSession) -> Int32? {
            guard let raw = (live.metadata["vmPID"] ?? live.metadata["pid"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let pid = Int32(raw), pid > 0 else { return nil }
            return pid
        }
        let hasUnpidLocalLiveVM = liveRegistrations.contains { live in
            live.platform != .web
                && live.host == "local"
                && LocalVMManager.supportedPlatforms.contains(live.platform)
                && parseLivePID(live) == nil
        }
        if let runtimeSessions, hasTrackedVM || hasUnpidLocalLiveVM {
            for vm in runtimeSessions.windows.list().vms {
                let faberPlatform = PlatformCapabilityMetadata.descriptor(for: vm.platform).faberPlatform
                let key = LocalVMManager.canonicalGuestKey(platform: faberPlatform, vmName: vm.vmName)
                vmStateByGuestKey[key] = vm.state
            }
        }
        let vmStatesSnapshot = vmStateByGuestKey
        let hasLiveRuntimeProbe = runtimeSessions != nil

        enum RegistrationLiveness { case alive, dead, indeterminate }
        func probeLiveRegistration(_ live: LiveSession) -> RegistrationLiveness {
            if live.status.lowercased() == "stopped" {
                return .dead
            }
            if let pid = parseLivePID(live) {
                return (kill(pid, 0) == 0 || errno == EPERM) ? .alive : .dead
            }
            if live.host == "local",
               let platform = FaberPlatform(rawValue: live.platform.rawValue),
               LocalVMManager.supportedPlatforms.contains(live.platform) {
                let device = live.metadata["vmName"] ?? live.metadata["instance"] ?? live.device
                let guest = LocalVMManager.canonicalGuestKey(
                    platform: platform,
                    vmName: device ?? LocalVMManager.defaultVMName(for: live.platform)
                )
                let state = vmStatesSnapshot[guest]
                return (state == "running" || state == "paused") ? .alive : .dead
            }
            // Non-VM mobile simulator or remote registration without a recorded PID cannot be
            // proved dead without querying its platform driver; retain as unverified until verified stop.
            return .indeterminate
        }

        // Reconcile persisted GuestReservationStore records first.
        let report = try scheduler.recover(
            probe: { rec in
                var process: UInt8 = 0
                if rec.host == "local", let pid = rec.processId, pid > 0 {
                    let exists = kill(pid, 0) == 0
                    let error = exists ? 0 : errno
                    process = faber_resource_os_probe_v1(exists, error == EPERM, error == ESRCH)
                }
                let vm = rec.host == "local" ? vmStatesSnapshot[rec.guest] : nil
                let registration = rec.processIdentity.flatMap { liveRegistrationBySessionId[$0] }
                let stored = rec.processIdentity.flatMap { sessionById[$0] } ?? sessionById[rec.guest]
                let snapshot = FaberLeaseProbe(process: process, runtime: hasLiveRuntimeProbe,
                    alive: vm == "running" || vm == "paused", stopped: vm == "stopped",
                    registered: registration != nil, running: registration?.status == "running" || registration?.status == "live",
                    eligible: rec.state != .reserving && rec.state != .unverified,
                    fallback: stored != nil && stored?.status != "unverified")
                switch faber_resource_probe_v1(snapshot) {
                case 1: return .alive
                case 3: return .exited
                default: return .unknown
                }
            },
            legacyWebSessions: sessions.filter { $0.platform == .web && $0.ramReservedBytes == 0 && $0.diskReservedBytes == 0 }
        )

        // Rebuild session -> leaseId lookup for active leases and collect all tracked session IDs
        // so we never double-charge governor for sessions already recovered via GuestReservationStore.
        let activeStoreRecords = try scheduler.store.activeRecords()
        let allStoreRecords = try scheduler.store.allRecords()
        let releasedSet = Set(report.releasedConfirmedDead)
        var trackedSessionIds: Set<String> = []
        var trackedGuestKeys: Set<String> = []
        entry.leaseBySession.withLock { map in
            map.removeAll()
            for rec in activeStoreRecords {
                trackedGuestKeys.insert(GuestScheduler.guestKey(host: rec.host, guest: rec.guest))
                if let identity = rec.processIdentity {
                    map[identity] = rec.leaseId
                    trackedSessionIds.insert(identity)
                } else {
                    map[rec.guest] = rec.leaseId
                    trackedSessionIds.insert(rec.guest)
                }
            }
        }
        for rec in allStoreRecords where releasedSet.contains(rec.leaseId) {
            if let identity = rec.processIdentity {
                trackedSessionIds.insert(identity)
            }
            trackedSessionIds.insert(rec.guest)
        }

        func remoteDesktop(_ live: LiveSession) -> Bool {
            if live.platform == .linux && (live.host != "local" || LinuxLiveAdapter.isBareMetalSSH(metadata: live.metadata)) {
                return true
            }
            return faber_remote_guest_v1(live.platform == .macos, live.platform == .windows, live.host != "local",
                                         live.metadata["vmPID"] != nil, false, true)
        }

        // Reconcile dead live-sessions.json entries already present in SQLiteLedger first
        // so they transition cleanly to stopped(stopReason: "boot_gc") without charging RAM.
        var bootGCedSessionIds: Set<String> = []
        if let runtime = runtimeSessions {
            for live in liveRegistrations where live.platform != .web {
                if probeLiveRegistration(live) == .dead {
                    if let existing = sessionById[live.sessionId] {
                        try? ledger.stopSession(existing.session, reason: "boot_gc")
                        bootGCedSessionIds.insert(existing.session)
                        try? runtime.forgetLiveRegistration(platform: live.platform, sessionId: live.sessionId)
                        FaberErrorLog.log(
                            level: .info,
                            source: .daemon,
                            component: "daemon.boot_gc",
                            platform: live.platform.rawValue,
                            sessionId: live.sessionId,
                            message: "Transitioned dead pre-boot session to stopped (stopReason=boot_gc)",
                            directory: paths.logsURL
                        )
                    }
                }
            }
        }

        // Recover ONLY legacy SQLiteLedger sessions that predate or sit outside GuestReservationStore.
        for session in sessions where !trackedSessionIds.contains(session.session) && !bootGCedSessionIds.contains(session.session) {
            let state = ResourceGovernor.State(rawValue: session.status) ?? .running
            let ram = state == .suspended ? try ledger.suspendedRAM(session.session) : session.ramReservedBytes
            let overhead = ResourceGovernor.Reservation(platform: session.platform, guestRAMBytes: 0).ramBytes
            let guestRAM: UInt64? = session.platform == .web
                ? (ram > 0 ? ram : nil)
                : (ram > overhead ? ram - overhead : nil)
            let charge = ResourceGovernor.Reservation(
                platform: session.platform, guestRAMBytes: guestRAM,
                remoteDesktop: liveRegistrationBySessionId[session.session].map(remoteDesktop) ?? false
            )
            governor.recoverHostGuest(session.session, reservation: charge, state: state)
        }

        // Reconcile orphaned live-sessions.json entries strictly via OS PID / hypervisor liveness.
        // Dead pre-boot rows are NEVER resurrected as unverified; they are recorded stopped (boot_gc)
        // and pruned from live-sessions.json.
        if let runtime = runtimeSessions {
            let known = Set(sessions.map(\.session))
            for live in liveRegistrations where live.platform != .web && !known.contains(live.sessionId) {
                guard let platform = FaberPlatform(rawValue: live.platform.rawValue) else { continue }
                let device = live.metadata["vmName"] ?? live.metadata["instance"] ?? live.device
                if probeLiveRegistration(live) == .dead {
                    try? ledger.recordBootGCedSession(
                        sessionId: live.sessionId,
                        targetId: live.metadata["targetId"] ?? live.sessionId,
                        platform: platform,
                        device: device,
                        posture: live.posture?.rawValue
                    )
                    try? runtime.forgetLiveRegistration(platform: live.platform, sessionId: live.sessionId)
                    FaberErrorLog.log(
                        level: .info,
                        source: .daemon,
                        component: "daemon.boot_gc",
                        platform: platform.rawValue,
                        sessionId: live.sessionId,
                        message: "Pruned dead live-sessions.json entry (stopReason=boot_gc)",
                        directory: paths.logsURL
                    )
                    continue
                }
                let guest = LocalVMManager.supportedPlatforms.contains(live.platform)
                    ? LocalVMManager.canonicalGuestKey(
                        platform: platform,
                        vmName: device ?? LocalVMManager.defaultVMName(for: live.platform)
                    )
                    : live.sessionId
                let remote = remoteDesktop(live)
                let canonicalGuest = GuestScheduler.guestKey(host: remote ? live.host : "local", guest: guest)
                let ram = !remote && LocalVMManager.supportedPlatforms.contains(live.platform)
                    ? try runtime.windows.configuredRAM(platform: live.platform, name: device) : nil
                let charge = ResourceGovernor.Reservation(platform: platform, guestRAMBytes: ram, remoteDesktop: remote)
                try ledger.startSession(targetId: live.metadata["targetId"] ?? live.sessionId, platform: platform,
                    device: device, posture: live.posture?.rawValue, sessionId: live.sessionId,
                    ramReservedBytes: charge.ramBytes, diskReservedBytes: charge.growthBytes, unverified: true)
                if faber_resource_guest_orphan_v1(!trackedSessionIds.contains(live.sessionId), !trackedGuestKeys.contains(canonicalGuest)) {
                    governor.recoverHostGuest(canonicalGuest, reservation: charge, state: .running)
                    trackedGuestKeys.insert(canonicalGuest)
                }
            }
        }
    }

    func evict(_ victim: ResourceGovernor.Eviction) {
        do {
            let targetSessionId = sessionId(forGovernorGuestKey: victim.id)
            try serialized(targetSessionId) {
                guard governor.isCurrent(victim),
                      let current = try ledger.sessions().first(where: { $0.session == targetSessionId }) else { return }
                if victim.pressure == .warning {
                    _ = try checkpoint(.suspend, current)
                } else if victim.pressure == .critical {
                    _ = try stop(current)
                }
                evictionError.withLock { $0 = nil }
            }
        } catch {
            // Never release RAM on an unverified save or stop. No driver output
            // is exposed here, since it may contain guest data.
            let message = "Guest eviction could not be verified. Check target list and retry."
            evictionError.withLock { $0 = message }
            FaberErrorLog.log(
                level: .error,
                source: .daemon,
                component: "resource.governor",
                sessionId: sessionId(forGovernorGuestKey: victim.id),
                message: message,
                directory: paths.logsURL
            )
        }
    }

    func stop(_ current: Session, allowHostWindow: Bool = false) throws -> JSONValue {
        let result = try withOwnership(current.platform) { try stopUnderOwnershipLock(current, allowHostWindow: allowHostWindow) }
        media.show(nil, session: current.session)
        return result
    }

    private func stopUnderOwnershipLock(_ current: Session, allowHostWindow: Bool = false) throws -> JSONValue {
        let outcome = try runtime.stop(current, allowHostWindow: allowHostWindow)
        let outcomeCode: UInt8 = switch outcome {
        case .stopped: 0
        case .detached: 1
        case .remoteDetached: 2
        case .externalDetached: 3
        case .physicalDetached: 4
        }
        let hasCoveringPeer: Bool
        if faber_resource_stop_peer_v1(outcome == .detached, current.platform != .web) {
            let peers = try ledger.sessions(platform: current.platform)
            hasCoveringPeer = peers.contains {
                $0.session != current.session && $0.device == current.device &&
                    $0.ramReservedBytes >= current.ramReservedBytes
            }
        } else {
            hasCoveringPeer = false
        }
        let entry = try routerSchedulerEntry()
        let matches = try entry.scheduler.store.activeRecords().filter {
            $0.processIdentity == current.session && $0.platform == current.platform && $0.state.holdsResources
        }
        let recordIsLocal = matches.first.map { $0.host == "local" } ?? (outcome == .externalDetached)
        let plan = faber_resource_stop_plan_v1(
            outcomeCode, current.platform == .web, hasCoveringPeer,
            UInt64(matches.count), recordIsLocal
        )
        if plan.status == 1 {
            throw JSONRPCError.offline("Guest exit was not verified. The RAM reservation remains active.")
        }
        if plan.status == 2 {
            throw JSONRPCError.offline("Ambiguous guest reservation")
        }
        try ledger.stopSession(current.session)
        if let record = matches.first {
            try entry.scheduler.confirmSessionExit(leaseId: record.leaseId, releaseHost: plan.release_host)
        } else if plan.release_legacy_governor {
            // Old sessions predating the lease store were charged by adapter ID.
            governor.release(current.session)
        }
        entry.leaseBySession.withLock { $0[current.session] = nil }
        media.end(session: current.session)
        exportLiveSessionsSnapshot()
        if plan.detached {
            return .object(["ok": .bool(true), "verifiedDead": .bool(plan.verified_dead), "detached": .bool(true)])
        }
        return .object(["ok": .bool(true), "verifiedDead": .bool(plan.verified_dead)])
    }

    /// Called under the session lane. Invalidate references before any
    /// potentially state-changing driver operation, even if the reply is lost.
    func checkpoint(_ op: CheckpointOperation, _ session: Session, allowHostWindow: Bool = false) throws -> JSONValue {
        let id = session.session
        guard [.macos, .linux, .windows].contains(session.platform) else {
            throw JSONRPCError.offline("This target has no VM checkpoint driver.")
        }
        let sessions = runtime as? RuntimeSessions
        // Resolve ownership from the persisted registration including suspended sessions
        // so switching machines.json to lan_ssh never misclassifies a suspended local VM.
        let persisted = sessions.flatMap {
            try? $0.registrations().first { $0.sessionId == id && $0.device == session.device }
        }
        let hasLocalVMPID = persisted?.metadata["vmPID"] != nil
        let remoteHost: String? = {
            if let persisted {
                if !persisted.host.isEmpty, persisted.host != "local", !(session.platform == .windows && hasLocalVMPID) {
                    return persisted.host
                }
                return nil
            }
            let machinesDoc = MachinesRegistry.loadOrDefault(from: paths.machinesConfigURL).document
            guard machinesDoc.platformConfig(for: session.platform).activeMode == .lanSSH else { return nil }
            return machinesDoc.resolvedSSHHost(for: session.platform) ?? "remote"
        }()
        if let remoteHost {
            let verb = op == .snapshot ? "target snapshot" : "target \(op.rawValue)"
            throw JSONRPCError(
                code: -32003,
                message: "VM checkpoints (`\(verb)`) are only supported on local VMs. For remote SSH runners (`\(remoteHost)`), use `faber inspect` to capture a screen snapshot.",
                data: .object([
                    "exitCode": .integer(2),
                    "status": .string("UNSUPPORTED"),
                    "platform": .string(session.platform.rawValue),
                    "operation": .string(op.rawValue),
                    "host": .string(remoteHost),
                ])
            )
        }
        var effect = try GuestScheduling.checkpoint(op, status: session.status)
        guard effect != .invalidState else {
            throw JSONRPCError.invalid("Invalid guest state for \(op.rawValue)")
        }
        try requireCapability(.checkpoint, for: session.platform)
        if op == .resume { try requireCapability(.start, for: session.platform) }
        let tag = "faber-" + ArtifactStore.sha256(Data(id.utf8)).prefix(24) +
            ((op == .suspend || op == .resume) ? "-sleep" : "-snapshot")
        let entry = try routerSchedulerEntry()
        let matching = try entry.scheduler.store.activeRecords().filter {
            $0.processIdentity == id && $0.platform == session.platform && $0.state.holdsResources
        }
        guard matching.count <= 1 else { throw JSONRPCError.offline("Ambiguous guest reservation") }
        let leaseRec = matching.first
        let leaseId = leaseRec?.leaseId
        let govKey = leaseRec.map { GuestScheduler.guestKey(host: $0.host, guest: $0.guest) } ?? id
        var failure: (any Error)?
        var ram: UInt64 = 0
        while effect != .done {
            var outcome = GuestScheduling.Outcome.success
            do {
                switch effect {
                case .disk: try governor.checkDiskHeadroom()
                case .invalidate:
                    try ledger.advanceEpoch(id)
                    media.end(session: id)
                case .invoke: try runtime.checkpoint(op, session: session, tag: tag, allowHostWindow: allowHostWindow)
                case .suspend:
                    try ledger.confirmSuspension(id)
                    if let leaseId { try entry.scheduler.confirmSuspended(leaseId: leaseId) }
                    else { governor.markSuspended(govKey) }
                    exportLiveSessionsSnapshot()
                case .reserveRAM:
                    ram = try ledger.suspendedRAM(id)
                    try governor.reserveResume(govKey)
                case .reserveLease:
                    if let leaseRec { try entry.scheduler.reserveResume(leaseRec, ram: ram) }
                case .beginResume: try ledger.beginResume(id)
                case .confirmLaunch:
                    if let leaseId { _ = try entry.scheduler.confirmLaunched(leaseId: leaseId, processIdentity: id) }
                case .finishResume:
                    try ledger.finishResume(id, running: true)
                    exportLiveSessionsSnapshot()
                case .undoLedger: try ledger.finishResume(id, running: false)
                case .undoLease:
                    if let leaseId { try entry.scheduler.confirmSuspended(leaseId: leaseId) }
                case .undoRAM: governor.markSuspended(govKey)
                case .start, .invalidState, .done, .failed, .unverified:
                    throw JSONRPCError.offline("Invalid checkpoint effect")
                }
            } catch {
                failure = error
                if case CheckpointFailure.resumeUnverified = error { outcome = .uncertain }
                else { outcome = .failure }
            }
            effect = try GuestScheduling.checkpoint(op, status: session.status, after: effect, outcome: outcome)
            if effect == .failed { throw failure ?? JSONRPCError.offline("Invalid checkpoint transition") }
            if effect == .unverified {
                throw JSONRPCError.offline("Resume was not confirmed. RAM remains reserved until a verified stop.")
            }
        }
        return .object(["ok": .bool(true), "operation": .string(op.rawValue), "session": .string(id),
                        "checkpoint": .string(tag), "status": .string(op == .suspend ? "suspended" : "running"),
                        "epoch": .unsigned(session.epoch + (op == .snapshot ? 0 : 1))])
    }
}

// MARK: - Unified Two-Layer Host/Guest Scheduler (WI-010)

/// Probe used during daemon restart recovery to check whether a previously
/// reserved process/guest is still alive, confirmed exited, or unknown.
public enum LiveProcessStatus: String, Sendable, Equatable {
    case alive
    case exited
    case unknown
}

public struct GuestJobRequest: Codable, Equatable, Sendable {
    public let host: String
    public let guest: String
    public let platform: FaberPlatform
    public let workloadKind: ResourceGovernor.WorkloadKind
    public let jobId: String
    public let hostGuestRAMBytes: UInt64?
    public let guestInternalRAMBytes: UInt64?
    public let guestInternalDiskBytes: UInt64?
    public let requiresExclusiveForeground: Bool
    public let measured: Bool
    public let standaloneHostPlatform: Bool

    public init(
        host: String = "local",
        guest: String = LocalVMManager.defaultVMName(for: .macos),
        platform: FaberPlatform = .macos,
        workloadKind: ResourceGovernor.WorkloadKind = .native,
        jobId: String,
        hostGuestRAMBytes: UInt64? = nil,
        guestInternalRAMBytes: UInt64? = nil,
        guestInternalDiskBytes: UInt64? = nil,
        requiresExclusiveForeground: Bool = true,
        measured: Bool = false,
        standaloneHostPlatform: Bool = false
    ) {
        self.host = host
        self.guest = guest
        self.platform = platform
        self.workloadKind = workloadKind
        self.jobId = jobId
        self.hostGuestRAMBytes = hostGuestRAMBytes
        self.guestInternalRAMBytes = guestInternalRAMBytes
        self.guestInternalDiskBytes = guestInternalDiskBytes
        self.requiresExclusiveForeground = requiresExclusiveForeground
        self.measured = measured
        self.standaloneHostPlatform = standaloneHostPlatform
    }

    public func workloadBudget(leaseId: String) -> ResourceGovernor.WorkloadBudget {
        // Web workloads run inside a shared desktop guest VM (macOS by default)
        // unless explicitly scheduled as a standalone web session.
        let hostPlatform: FaberPlatform = (platform == .web && !standaloneHostPlatform) ? .macos : platform
        let hostReservation = ResourceGovernor.Reservation(
            platform: hostPlatform,
            guestRAMBytes: hostGuestRAMBytes, remoteDesktop: host != "local" && platform != .web
        )
        return ResourceGovernor.WorkloadBudget(
            workloadId: leaseId,
            guestId: GuestScheduler.guestKey(host: host, guest: guest),
            kind: workloadKind,
            hostGuestReservation: hostReservation,
            guestInternalRAMBytes: guestInternalRAMBytes,
            guestInternalDiskBytes: guestInternalDiskBytes,
            requiresExclusiveForeground: requiresExclusiveForeground,
            measured: measured
        )
    }
}

public struct GuestLease: Codable, Equatable, Sendable {
    public let leaseId: String
    public let host: String
    public let guest: String
    public let jobId: String
    public let bootGeneration: UInt64
    public let reusedGuest: Bool
    public let hostRAMReservedBytes: UInt64
    public let hostDiskReservedBytes: UInt64
    public let guestInternalRAMBytes: UInt64
    public let guestInternalDiskBytes: UInt64
    public let state: GuestReservationStore.ReservationState
}

public enum GuestLeaseDecision: Equatable, Sendable {
    case admitted(GuestLease)
    case queued(leaseId: String, position: Int, reason: String)
    case unavailable(remediation: String)
    case rejected(reason: String)
}

public enum GuestCancelOutcome: String, Codable, Equatable, Sendable {
    case cancelledBeforeLaunch
    case cancellationRequestedWhileActive
    case alreadyTerminal
}

public struct RecoveryReport: Equatable, Sendable {
    public let bootGeneration: UInt64
    public let keptRunning: [String]
    public let keptPaused: [String]
    public let keptSuspended: [String]
    public let markedUnverified: [String]
    public let markedReprobeRequired: [String]
    public let releasedConfirmedDead: [String]
    public let cancelRequested: [String]
    public let promotedFromQueue: [GuestLease]
    public let queuedCount: Int
}

/// Coordinates host VM reservations (`ResourceGovernor`), guest-internal budgets,
/// per-guest foreground serialization (enforced in SQLite across daemon instances),
/// durable VM configured-RAM persistence, fair FIFO queueing with cross-guest wake,
/// and crash-safe SQLite recovery.
public final class GuestScheduler: Sendable {
    public let governor: ResourceGovernor
    public let store: GuestReservationStore
    private let volumeURL: URL?

    private struct QueueState {
        var foregroundHolderByGuest: [String: String] = [:] // guestKey -> leaseId
        var fifoQueueByGuest: [String: [String]] = [:]      // guestKey -> [leaseId]
        var requestsByLease: [String: GuestJobRequest] = [:]
        var activeLeases: [String: GuestLease] = [:]
    }

    private let stateLock = NSLock()
    private let state = Mutex(QueueState())

    public init(
        governor: ResourceGovernor,
        store: GuestReservationStore,
        volumeURL: URL? = nil
    ) {
        self.governor = governor
        self.store = store
        self.volumeURL = volumeURL
    }

    /// Canonical identity resolved BEFORE submitting a reservation to `GuestScheduler`.
    public struct CanonicalGuestDescriptor: Equatable, Sendable {
        public let host: String
        public let guest: String
        public let workloadKind: ResourceGovernor.WorkloadKind
        public let requiresExclusiveForeground: Bool
        public let standaloneHostPlatform: Bool
    }

    /// Resolve canonical `(host, guest)` identity and workload attributes before reserving.
    /// Guarantees desktop VMs, mobile devices, and formal Web browsers map to stable,
    /// shared guest keys across `DaemonRouter`, `VMCommands`, `LiveCommands`, and `LocalVMManager`.
    public static func canonicalGuestDescriptor(
        platform: FaberPlatform,
        host: String? = nil,
        device: String? = nil,
        targetId: String? = nil,
        dedicatedBrowser: Bool = false
    ) -> CanonicalGuestDescriptor {
        let trimmedHost = host?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalHost = (trimmedHost?.isEmpty == false) ? trimmedHost! : "local"
        let trimmedDevice = device?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDevice = (trimmedDevice?.isEmpty == false) ? trimmedDevice! : nil
        let trimmedTarget = targetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTarget = (trimmedTarget?.isEmpty == false) ? trimmedTarget! : nil

        let formalProduct: WebBrowserProduct? = {
            guard platform == .web else { return nil }
            if let normalizedDevice, let parsed = try? WebBrowserProduct.parse(normalizedDevice) {
                return parsed
            }
            if let normalizedTarget, let parsed = try? WebBrowserProduct.parse(normalizedTarget) {
                return parsed
            }
            return nil
        }()
        // An explicit development runner owns a browser process, with no VM or guest device.
        let standalone = dedicatedBrowser && formalProduct != nil
        let plan = faber_placement_v1(ProjectTargetPolicy.platformID(platform),
                                      formalProduct != nil && !standalone, normalizedDevice != nil && !standalone)
        switch plan {
        case 2, 3, 4:
            if let product = formalProduct {
                let kind: ResourceGovernor.WorkloadKind
                switch product {
                case .safari: kind = .browserSafari
                case .chrome: kind = .browserChrome
                case .firefox: kind = .browserFirefox
                }
                return CanonicalGuestDescriptor(
                    host: canonicalHost,
                    guest: plan == 4 ? "web:dedicated:" + product.targetId : LocalVMManager.canonicalGuestKey(
                        platform: .macos, vmName: LocalVMManager.defaultVMName(for: .macos)
                    ),
                    workloadKind: kind,
                    requiresExclusiveForeground: true,
                    standaloneHostPlatform: plan == 4
                )
            }
            let previewGuest = normalizedDevice ?? "web:preview:\(normalizedTarget ?? "default")"
            return CanonicalGuestDescriptor(
                host: canonicalHost,
                guest: previewGuest,
                workloadKind: .browserPreview,
                requiresExclusiveForeground: false,
                standaloneHostPlatform: plan == 4
            )
        case 1:
            let livePlatform = LivePlatform(rawValue: platform.rawValue)
            let vmName = normalizedDevice
                ?? livePlatform.map(LocalVMManager.defaultVMName(for:))
                ?? platform.rawValue
            return CanonicalGuestDescriptor(
                host: canonicalHost,
                guest: LocalVMManager.canonicalGuestKey(platform: platform, vmName: vmName),
                workloadKind: .vmGuest,
                requiresExclusiveForeground: true,
                standaloneHostPlatform: false
            )
        default:
            let deviceKey: String
            if let normalizedDevice, let livePlatform = LivePlatform(rawValue: platform.rawValue) {
                deviceKey = MobileDeviceSelector.canonicalize(platform: livePlatform, device: normalizedDevice) ?? normalizedDevice
            } else {
                deviceKey = normalizedTarget ?? "default"
            }
            return CanonicalGuestDescriptor(
                host: canonicalHost,
                guest: "mobile:\(platform.rawValue):\(deviceKey)",
                workloadKind: .native,
                requiresExclusiveForeground: true,
                standaloneHostPlatform: false
            )
        }
    }

    /// A browser close is a verified process exit, but only a standalone
    /// browser owns its host charge. Use the persisted placement across restart.
    func confirmSessionExit(leaseId: String, releaseHost: Bool) throws {
        guard let record = try store.record(leaseId: leaseId) else {
            throw GuestReservationStore.Failure.notFound(leaseId)
        }
        let browser = record.platform == .web
        let standalone = try browser && store.guestInstance(host: record.host, guest: record.guest)?.platform == .web
        let release = faber_resource_release_idle_v1(releaseHost, browser, standalone)
        _ = try confirmExit(leaseId: leaseId, verified: true, releaseHostIfIdle: release)
    }

    /// A failed launch may have spawned a guest. Never infer a successful
    /// teardown from an empty session list or a disconnected transport.
    package func recordStartFailure(leaseId: String, error: any Error) -> any Error {
        let rollback = (error as? VerifiedGuestRollback)?.failure ?? (error as? VerifiedBrowserRollback)?.failure
        let rollbackKind: UInt8 = if error is VerifiedBrowserRollback { 2 }
            else if error is VerifiedGuestRollback { 1 }
            else { 0 }
        let (domain, code) = Self.classifyLaunchError(error)
        let plan = faber_resource_start_failure_v1(rollbackKind, domain, code)
        do {
            switch plan.action {
            case 0:
                try confirmSessionExit(leaseId: leaseId, releaseHost: true)
            case 1:
                try stateLock.withLock {
                    guard let record = try store.record(leaseId: leaseId) else {
                        throw GuestReservationStore.Failure.notFound(leaseId)
                    }
                    _ = try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: true, preLaunch: true)
                }
            default:
                _ = try failLaunch(leaseId: leaseId, confirmedNotRunning: plan.confirmed_not_running,
                                   releaseHostIfIdle: plan.release_host_if_idle)
            }
        } catch let persistenceError {
            return LiveRuntimeError.ioFailed("Could not settle failed launch: \(persistenceError.localizedDescription). \(error.localizedDescription)")
        }
        return rollback ?? error
    }

    private static func classifyLaunchError(_ error: Error) -> (UInt8, Int32) {
        if error is ResourceGovernor.Refusal { return (1, 0) }
        if let web = error as? WebBrowserIdentityError {
            let code: Int32 = switch web {
            case .driverUnavailable: 0
            case .permissionRequired: 1
            case .nonLoopbackEndpoint: 2
            default: 3
            }
            return (2, code)
        }
        if let rpc = error as? JSONRPCError { return (3, Int32(rpc.code)) }
        if let runtimeError = error as? LiveRuntimeError {
            let code: Int32 = switch runtimeError {
            case .unavailable: 0
            case .invalidInput: 1
            case .invalidRemoteHost: 2
            case .missingTool: 3
            case .sandboxRestricted: 4
            case .adapterNotImplemented: 5
            case .routeNotFound: 6
            case .flowNotFound: 7
            case .platformNotSupportedForRoute: 8
            case .sessionNotFound: 9
            case .commandFailed: 10
            case .ioFailed: 11
            }
            return (4, code)
        }
        return (0, 0)
    }

    /// Returns `true` ONLY when `error` provably represents a pre-launch refusal before any
    /// VM, emulator, or WebDriver process could have been started. All other launch errors
    /// default to conservative `.unverified` retention.
    public static func isPreLaunchRefusal(_ error: Error) -> Bool {
        let (domain, code) = classifyLaunchError(error)
        return faber_resource_prelaunch_refusal_v1(domain, code)
    }

    /// Shared persistent `GuestScheduler` backed by the same `guest-reservations.sqlite`
    /// ledger used by `DaemonRouter`, so CLI `vm` / `live` entrypoints and `faberd`
    /// coordinate capacity and foreground locks atomically.
    public static func sharedPersistentScheduler(
        paths: DaemonPaths = .standard,
        governor: ResourceGovernor = .shared,
        volumeURL: URL? = nil
    ) throws -> GuestScheduler {
        let storeURL = paths.databaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("guest-reservations.sqlite")
        let store = try GuestReservationStore(url: storeURL)
        let resolvedVolume = volumeURL ?? (
            paths == .standard
                ? LocalVMManager.defaultVMRootDirectory
                : paths.rootURL.appendingPathComponent("vms")
        )
        return GuestScheduler(governor: governor, store: store, volumeURL: resolvedVolume)
    }

    /// Canonical key scoping a guest to its execution host while preserving plain `guest`
    /// names on the default `"local"` host for backwards compatibility.
    public static func guestKey(host: String, guest: String) -> String {
        host == "local" ? guest : "\(host)::\(guest)"
    }

    private func admission(
        for request: GuestJobRequest, budget: ResourceGovernor.WorkloadBudget,
        boot: UInt64, at url: URL?
    ) -> GuestReservationStore.Admission {
        let charge = budget.hostGuestReservation
        let usage = governor.usage
        let internalLimits = governor.guestInternalUsage(for: budget.guestId)
        return GuestReservationStore.Admission(
            instance: .init(
                host: request.host, guest: request.guest, platform: charge.platform, bootGeneration: boot,
                configuredRAMBytes: request.hostGuestRAMBytes ?? defaultConfiguredRAM(for: charge.platform),
                hostRAMReservedBytes: charge.ramBytes, hostDiskReservedBytes: charge.growthBytes, state: .reserving
            ),
            ramLimit: usage.memoryCeilingBytes > ResourceGovernor.baselineBytes
                ? usage.memoryCeilingBytes - ResourceGovernor.baselineBytes : 0,
            diskLimit: governor.diskBudget(at: url), heavyLimit: usage.maxActiveHeavyVMs,
            guestRAMLimit: internalLimits.internalRAMBudgetBytes,
            guestDiskLimit: internalLimits.internalDiskBudgetBytes,
            guestRAM: budget.guestInternalRAMBytes, guestDisk: budget.guestInternalDiskBytes
        )
    }

    /// Refresh closed cache entries only. Never writes to SQLite, mutates queues, or takes a reservation.
    public func dryRun(_ request: GuestJobRequest, at url: URL? = nil) -> ResourceGovernor.PreflightResult {
        stateLock.withLock {
            let key = Self.guestKey(host: request.host, guest: request.guest)
            let budget = request.workloadBudget(leaseId: "dryrun-\(request.jobId)")
            let activeFG: String?
            do {
                activeFG = try foregroundOwner(host: request.host, guest: request.guest, key: key)?.jobId
            } catch {
                return governor.dryRun(budget, at: url ?? volumeURL)
                    .denied("Cannot verify shared guest ownership", unavailable: true)
            }
            let result = governor.dryRun(budget, at: url ?? volumeURL, activeForegroundJob: activeFG)
            guard result.availability == .available else { return result }
            do {
                let boot = try store.currentBootGeneration()
                try store.checkCapacity(admission(for: request, budget: budget, boot: boot, at: url ?? volumeURL))
                return result
            } catch GuestReservationStore.Failure.capacityInsufficient(let reason) {
                return result.denied(reason)
            } catch {
                return result.denied("Cannot verify shared guest capacity", unavailable: true)
            }
        }
    }

    /// Atomically evaluate preflight and either admit (persisting `.reserving` BEFORE launch),
    /// enqueue in fair FIFO order on temporary shortage, or fail closed on hard ceiling / unknown disk.
    public func submit(
        _ request: GuestJobRequest,
        at url: URL? = nil,
        enqueueOnTemporaryShortage: Bool = true
    ) throws -> GuestLeaseDecision {
        try stateLock.withLock {
            let targetURL = url ?? volumeURL
            let leaseId = UUID().uuidString
            let bootGen = try store.currentBootGeneration()
            let key = Self.guestKey(host: request.host, guest: request.guest)
            let activeFG = try foregroundOwner(host: request.host, guest: request.guest, key: key)?.jobId
            let budget = request.workloadBudget(leaseId: leaseId)
            let preflight = governor.dryRun(budget, at: targetURL, activeForegroundJob: activeFG)

            switch preflight.availability {
            case .rejected:
                return .rejected(reason: preflight.remediation ?? "Request exceeds hard resource ceiling")
            case .unavailable:
                return .unavailable(remediation: preflight.remediation ?? "Resources unavailable")
            case .queued:
                if !faber_resource_preflight_queue_v1(preflight.availability == .queued, enqueueOnTemporaryShortage) {
                    return .rejected(reason: preflight.queueReason ?? "Temporarily unavailable. Retry later.")
                }
                return try enqueueUnlocked(
                    request: request,
                    budget: budget,
                    leaseId: leaseId,
                    bootGen: bootGen,
                    key: key,
                    reason: preflight.queueReason ?? "Temporarily queued"
                )
            case .available:
                // Reserve BEFORE launch: persist `.reserving` in SQLite first (enforcing DB-level
                // unique foreground lease per (host, guest, boot_generation)), then commit in governor.
                let record = GuestReservationStore.Record(
                    host: request.host,
                    guest: request.guest,
                    platform: request.platform,
                    workloadKind: request.workloadKind,
                    bootGeneration: bootGen,
                    jobId: request.jobId,
                    leaseId: leaseId,
                    ramReservedBytes: preflight.incrementalHostRAMBytes,
                    diskReservedBytes: preflight.incrementalHostDiskBytes,
                    guestInternalRAMBytes: budget.guestInternalRAMBytes,
                    guestInternalDiskBytes: budget.guestInternalDiskBytes,
                    requiresForeground: request.requiresExclusiveForeground,
                    measured: request.measured,
                    state: .reserving,
                    configuredHostRAMBytes: request.hostGuestRAMBytes
                )
                do {
                    try store.insert(record, admission: admission(for: request, budget: budget, boot: bootGen, at: targetURL))
                } catch GuestReservationStore.Failure.capacityInsufficient(let reason) {
                    guard faber_resource_preflight_queue_v1(true, enqueueOnTemporaryShortage) else { return .rejected(reason: reason) }
                    return try enqueueUnlocked(request: request, budget: budget, leaseId: leaseId,
                                               bootGen: bootGen, key: key, reason: reason)
                } catch GuestReservationStore.Failure.foregroundContended(_, _, let holderLeaseId) {
                    // Another daemon instance sharing the same SQLite DB won the foreground lease!
                    let reason = "Foreground display lock on guest '\(request.guest)' (host '\(request.host)') is held by '\(holderLeaseId ?? "another instance")'"
                    if !faber_resource_preflight_queue_v1(true, enqueueOnTemporaryShortage) {
                        return .rejected(reason: reason)
                    }
                    return try enqueueUnlocked(
                        request: request,
                        budget: budget,
                        leaseId: leaseId,
                        bootGen: bootGen,
                        key: key,
                        reason: reason
                    )
                }
                do {
                    _ = try governor.admitWorkload(budget, at: targetURL, activeForegroundJob: activeFG)
                } catch {
                    _ = try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: true, preLaunch: true)
                    throw error
                }
                let lease = GuestLease(
                    leaseId: leaseId,
                    host: request.host,
                    guest: request.guest,
                    jobId: request.jobId,
                    bootGeneration: bootGen,
                    reusedGuest: preflight.reusedGuestId != nil,
                    hostRAMReservedBytes: preflight.incrementalHostRAMBytes,
                    hostDiskReservedBytes: preflight.incrementalHostDiskBytes,
                    guestInternalRAMBytes: budget.guestInternalRAMBytes,
                    guestInternalDiskBytes: budget.guestInternalDiskBytes,
                    state: .reserving
                )
                state.withLock { s in
                    s.requestsByLease[leaseId] = request
                    s.activeLeases[leaseId] = lease
                    if faber_resource_queue_owner_v1(request.requiresExclusiveForeground, record.state.holdsForeground) {
                        s.foregroundHolderByGuest[key] = leaseId
                    }
                }
                return .admitted(lease)
            }
        }
    }

    public func confirmLaunched(
        leaseId: String,
        processId: Int32? = nil,
        processIdentity: String? = nil
    ) throws -> GuestLease {
        try stateLock.withLock {
            let updated = try store.acknowledge(
                leaseId: leaseId, state: .running, processId: processId, processIdentity: processIdentity
            )
            let reused = state.withLock { $0.activeLeases[leaseId]?.reusedGuest } ?? (updated.ramReservedBytes == 0)
            let lease = GuestLease(
                leaseId: updated.leaseId,
                host: updated.host,
                guest: updated.guest,
                jobId: updated.jobId,
                bootGeneration: updated.bootGeneration,
                reusedGuest: reused,
                hostRAMReservedBytes: updated.ramReservedBytes,
                hostDiskReservedBytes: updated.diskReservedBytes,
                guestInternalRAMBytes: updated.guestInternalRAMBytes,
                guestInternalDiskBytes: updated.guestInternalDiskBytes,
                state: .running
            )
            state.withLock { $0.activeLeases[leaseId] = lease }
            return lease
        }
    }

    /// Rebind a pre-launch reservation's guest identifier to the driver's authoritative session ID.
    package func rebindGuestKey(
        leaseId: String,
        to newGuest: String,
        processIdentity: String? = nil
    ) throws {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            let oldKey = Self.guestKey(host: record.host, guest: record.guest)
            let newKey = Self.guestKey(host: record.host, guest: newGuest)
            try governor.rebindGuestKey(oldKey, to: newKey, workloadId: leaseId)
            _ = try store.updateState(
                leaseId: leaseId,
                state: record.state,
                guest: newGuest,
                processIdentity: processIdentity
            )
            try store.rebindGuestInstance(
                host: record.host,
                from: record.guest,
                to: newGuest,
                processIdentity: processIdentity
            )
            state.withLock { s in
                if s.foregroundHolderByGuest[oldKey] == leaseId {
                    s.foregroundHolderByGuest[oldKey] = nil
                    s.foregroundHolderByGuest[newKey] = leaseId
                }
                if let existing = s.activeLeases[leaseId] {
                    s.activeLeases[leaseId] = GuestLease(
                        leaseId: existing.leaseId,
                        host: existing.host,
                        guest: newGuest,
                        jobId: existing.jobId,
                        bootGeneration: existing.bootGeneration,
                        reusedGuest: existing.reusedGuest,
                        hostRAMReservedBytes: existing.hostRAMReservedBytes,
                        hostDiskReservedBytes: existing.hostDiskReservedBytes,
                        guestInternalRAMBytes: existing.guestInternalRAMBytes,
                        guestInternalDiskBytes: existing.guestInternalDiskBytes,
                        state: existing.state
                    )
                }
            }
        }
    }

    /// Handle a launch failure. Only refunds if the process is confirmed NOT running;
    /// otherwise transitions to `.unverified` and keeps all reservations held.
    @discardableResult
    public func failLaunch(
        leaseId: String,
        confirmedNotRunning: Bool,
        releaseHostIfIdle: Bool = false
    ) throws -> [GuestLease] {
        try confirmExit(leaseId: leaseId, verified: confirmedNotRunning, releaseHostIfIdle: releaseHostIfIdle)
    }

    /// Cancel a queued or active lease. Cancelling a queued item removes it from the queue
    /// and launches zero processes; cancelling an active item persists `cancel_requested=1`
    /// in SQLite without prematurely refunding resources.
    public func cancel(leaseId: String) throws -> GuestCancelOutcome {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            let key = Self.guestKey(host: record.host, guest: record.guest)
            switch try GuestScheduling.cancel(record.state) {
            case .withdraw:
                // Conditional atomic cancel: only transitions to `.cancelled` if still `.queued`
                // in SQLite (`sqlite3_changes == 1`). If another connection concurrently promoted
                // the row to `.reserving`, fall through to `markCancelRequested` instead of clobbering it.
                if try store.cancelQueuedRecord(leaseId: leaseId) != nil {
                    state.withLock { s in
                        s.fifoQueueByGuest[key]?.removeAll { $0 == leaseId }
                        s.requestsByLease[leaseId] = nil
                    }
                    return .cancelledBeforeLaunch
                }
                _ = try store.markCancelRequested(leaseId: leaseId)
                return .cancellationRequestedWhileActive
            case .request:
                _ = try store.markCancelRequested(leaseId: leaseId)
                return .cancellationRequestedWhileActive
            case .terminal:
                return .alreadyTerminal
            }
        }
    }

    /// Mark an active lease paused (keeps RAM and disk reserved).
    public func markPaused(leaseId: String) throws {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            let key = Self.guestKey(host: record.host, guest: record.guest)
            try store.acknowledge(leaseId: leaseId, state: .paused)
            governor.updateWorkloadState(leaseId, on: key, state: .paused)
        }
    }

    fileprivate func reserveResume(_ record: GuestReservationStore.Record, ram: UInt64) throws {
        try stateLock.withLock {
            let request = GuestJobRequest(
                host: record.host, guest: record.guest, platform: record.platform,
                workloadKind: record.workloadKind, jobId: record.jobId,
                hostGuestRAMBytes: ram > ResourceGovernor.gib ? ram - ResourceGovernor.gib : nil,
                guestInternalDiskBytes: record.guestInternalDiskBytes,
                requiresExclusiveForeground: record.requiresForeground, measured: record.measured
            )
            let budget = request.workloadBudget(leaseId: record.leaseId)
            try store.reserveResume(record, admission: admission(
                for: request, budget: budget, boot: record.bootGeneration, at: volumeURL
            ))
            governor.updateWorkloadState(record.leaseId, on: budget.guestId, state: .running)
            if record.requiresForeground {
                state.withLock { $0.foregroundHolderByGuest[budget.guestId] = record.leaseId }
            }
        }
    }

    /// Confirm guest suspension (refunds RAM to 0, keeps disk reserved & preserves configured guest RAM).
    public func confirmSuspended(leaseId: String) throws {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            let key = Self.guestKey(host: record.host, guest: record.guest)
            try store.acknowledge(leaseId: leaseId, state: .suspended)
            governor.updateWorkloadState(leaseId, on: key, state: .suspended)
            state.withLock { s in
                if s.foregroundHolderByGuest[key] == leaseId {
                    s.foregroundHolderByGuest[key] = nil
                }
            }
        }
    }

    /// Only the selected session may release its pre-stop lease. A detached
    /// registration has no evidence of process exit. A browser job can end
    /// while the shared macOS guest remains running.
    public func reconcileLiveStop(
        _ receipt: LiveActionReceipt,
        candidates: [GuestReservationStore.Record],
        session: LiveSession? = nil
    ) throws {
        let isDetach = receipt.action == "detach"
        guard let id = receipt.sessionId,
              faber_resource_stop_receipt_v1(receipt.ok, receipt.action == "stop" || isDetach, !id.isEmpty) else { return }
        let platform = PlatformCapabilityMetadata.descriptor(for: receipt.platform).faberPlatform
        let matches = candidates.filter { $0.platform == platform && $0.processIdentity == id && $0.state.holdsResources }
        guard matches.count == 1, let expected = matches.first else { return }
        let isPhysical: Bool
        if let session {
            isPhysical = MobileObservationDriver.isPhysicalSession(session)
        } else {
            isPhysical = MobileDeviceSelector.isUnambiguousPhysicalGuestKey(expected.guest, platform: expected.platform)
        }
        let isRemote = expected.host != "local"
        guard faber_resource_detach_refund_v1(isDetach, isPhysical, isRemote) else { return }
        let guestStopped = isDetach
            ? true
            : (platform != .windows && (platform != .web || expected.workloadKind == .browserPreview))
        try stateLock.withLock {
            do {
                _ = try releaseAndPromoteUnlocked(
                    record: expected, releaseHostIfIdle: guestStopped, expectedLiveStop: expected
                )
            } catch GuestReservationStore.Failure.staleStopReceipt {
                // Another process changed the lease or the boot. Keep every charge.
                return
            }
        }
    }

    /// Confirm process exit. If `verified == false` (lost exit receipt), transitions to `.unverified`
    /// and REFUSES to refund RAM, disk, or foreground lock. If `verified == true`, refunds and
    /// promotes eligible FIFO-queued item(s) across ALL capacity-waiting guest queues.
    @discardableResult
    public func confirmExit(
        leaseId: String,
        verified: Bool,
        releaseHostIfIdle: Bool = false
    ) throws -> [GuestLease] {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            return try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: releaseHostIfIdle, verified: verified)
        }
    }

    public func activeForegroundLeaseId(on guest: String, host: String = "local") -> String? {
        stateLock.withLock {
            let key = Self.guestKey(host: host, guest: guest)
            do {
                return try foregroundOwner(host: host, guest: guest, key: key)?.leaseId
            } catch {
                return state.withLock { $0.foregroundHolderByGuest[key] }
            }
        }
    }

    public func queuedLeaseIds(on guest: String, host: String = "local") -> [String] {
        stateLock.withLock {
            let key = Self.guestKey(host: host, guest: guest)
            return state.withLock { $0.fifoQueueByGuest[key] ?? [] }
        }
    }

    /// Crash-safe daemon restart recovery. Reconciles live processes, pending pre-launch
    /// reservations, custom-RAM warm guest instances, persisted cancel intents, paused/suspended
    /// guests, legacy zero-reservation Web records, and promotes newly unblocked cross-guest queues.
    /// Strictly idempotent across repeated daemon restarts (zero double-deduction).
    @discardableResult
    public func recover(
        probe: @Sendable (GuestReservationStore.Record) -> LiveProcessStatus,
        legacyWebSessions: [SQLiteLedger.Session] = [],
        defaultWebGuest: String = LocalVMManager.defaultVMName(for: .macos)
    ) throws -> RecoveryReport {
        try stateLock.withLock {
            let bootGen = try store.advanceBootGeneration()

            // First, import any legacy zero-reservation Web sessions from SQLiteLedger
            // that aren't already tracked in GuestReservationStore.
            for legacy in legacyWebSessions where legacy.platform == .web {
                let leaseId = "legacy-web-\(legacy.session)"
                if try store.record(leaseId: leaseId) == nil {
                    let isZeroCost = legacy.ramReservedBytes == 0 && legacy.diskReservedBytes == 0
                    let conservativeRAM = ResourceGovernor.WorkloadBudget.defaultInternalRAM(for: .browserPreview)
                    let conservativeDisk = ResourceGovernor.WorkloadBudget.defaultInternalDisk(for: .browserPreview)
                    let record = GuestReservationStore.Record(
                        host: "local",
                        guest: legacy.device ?? defaultWebGuest,
                        platform: .web,
                        workloadKind: .browserPreview,
                        bootGeneration: bootGen,
                        jobId: legacy.targetId,
                        leaseId: leaseId,
                        ramReservedBytes: legacy.ramReservedBytes,
                        diskReservedBytes: legacy.diskReservedBytes,
                        guestInternalRAMBytes: isZeroCost ? conservativeRAM : legacy.ramReservedBytes,
                        guestInternalDiskBytes: isZeroCost ? conservativeDisk : legacy.diskReservedBytes,
                        requiresForeground: false,
                        measured: false,
                        state: isZeroCost ? .reprobeRequired : .running
                    )
                    try store.insert(record)
                }
            }

            // Load durable physical VM guest instances independently of individual job rows.
            let activeInstances = try store.activeGuestInstances()
            var instanceByKey: [String: GuestReservationStore.GuestInstance] = [:]
            for inst in activeInstances {
                instanceByKey[Self.guestKey(host: inst.host, guest: inst.guest)] = inst
            }

            let active = try store.activeRecords()
            var keptRunning: [String] = []
            var keptPaused: [String] = []
            var keptSuspended: [String] = []
            var markedUnverified: [String] = []
            var markedReprobeRequired: [String] = []
            var releasedConfirmedDead: [String] = []
            var cancelRequestedIds: [String] = []
            var seenInstanceKeys: Set<String> = []

            // Rebuild in-memory queue/foreground maps cleanly so repeated recovery never duplicates.
            state.withLock { s in
                s.foregroundHolderByGuest.removeAll()
                s.fifoQueueByGuest.removeAll()
                s.activeLeases.removeAll()
            }

            for record in active {
                let key = Self.guestKey(host: record.host, guest: record.guest)
                let guestInstance = instanceByKey[key]

                let next = try GuestScheduling.recover(
                    record.state, web: record.platform == .web,
                    zero: record.ramReservedBytes == 0 && record.guestInternalRAMBytes == 0,
                    cancelled: record.cancelRequested
                ) { probe(record) }

                switch try store.reconcileStartup(record, exited: next == .released || next == .cancelled) {
                case .ordinary: break
                case .pending:
                    recoverIntoGovernor(record, state: .running, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    if next == .running { keptRunning.append(record.leaseId) }
                    else { markedUnverified.append(record.leaseId) }
                    if record.cancelRequested { cancelRequestedIds.append(record.leaseId) }
                    continue
                case .dead:
                    releasedConfirmedDead.append(record.leaseId)
                    forgetWorkload(record.leaseId, key: key,
                                   releaseHostIfIdle: try store.guestInstance(host: record.host, guest: record.guest)?.state == .released)
                    continue
                case .superseded:
                    seenInstanceKeys.insert(key)
                    let snapshot = try store.startupSnapshot(leaseId: record.leaseId, host: record.host, guest: record.guest)
                    if let restored = try projectStartup(snapshot, replacing: record.leaseId, key: key) {
                        switch restored.state {
                        case .running: keptRunning.append(restored.leaseId)
                        case .paused: keptPaused.append(restored.leaseId)
                        case .suspended: keptSuspended.append(restored.leaseId)
                        case .reprobeRequired: markedReprobeRequired.append(restored.leaseId)
                        default: markedUnverified.append(restored.leaseId)
                        }
                        if restored.cancelRequested { cancelRequestedIds.append(restored.leaseId) }
                    }
                    continue
                }

                switch next {
                case .queued:
                    state.withLock { s in
                        var q = s.fifoQueueByGuest[key] ?? []
                        if !q.contains(record.leaseId) { q.append(record.leaseId) }
                        s.fifoQueueByGuest[key] = q
                        if s.requestsByLease[record.leaseId] == nil {
                            s.requestsByLease[record.leaseId] = GuestJobRequest(
                                host: record.host,
                                guest: record.guest,
                                platform: record.platform,
                                workloadKind: record.workloadKind,
                                jobId: record.jobId,
                                hostGuestRAMBytes: record.configuredHostRAMBytes,
                                guestInternalRAMBytes: record.guestInternalRAMBytes,
                                guestInternalDiskBytes: record.guestInternalDiskBytes,
                                requiresExclusiveForeground: record.requiresForeground,
                                measured: record.measured
                            )
                        }
                    }
                case .reprobeRequired:
                    let conservativeRAM = record.guestInternalRAMBytes > 0
                        ? record.guestInternalRAMBytes
                        : ResourceGovernor.WorkloadBudget.defaultInternalRAM(for: record.workloadKind)
                    let conservativeDisk = record.guestInternalDiskBytes > 0
                        ? record.guestInternalDiskBytes
                        : ResourceGovernor.WorkloadBudget.defaultInternalDisk(for: record.workloadKind)
                    let updated = try store.updateState(
                        leaseId: record.leaseId,
                        state: .reprobeRequired,
                        bootGeneration: bootGen,
                        guestInternalRAMBytes: conservativeRAM,
                        guestInternalDiskBytes: conservativeDisk,
                        measured: false
                    )
                    recoverIntoGovernor(updated, state: .running, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    markedReprobeRequired.append(updated.leaseId)
                    if updated.cancelRequested { cancelRequestedIds.append(updated.leaseId) }
                case .paused, .suspended:
                    let updated = try store.updateState(leaseId: record.leaseId, state: next, bootGeneration: bootGen)
                    recoverIntoGovernor(updated, state: next == .paused ? .paused : .suspended, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    if next == .paused { keptPaused.append(updated.leaseId) }
                    else { keptSuspended.append(updated.leaseId) }
                    if updated.cancelRequested { cancelRequestedIds.append(updated.leaseId) }
                case .cancelled, .released:
                    _ = try store.updateState(
                        leaseId: record.leaseId,
                        state: next,
                        bootGeneration: bootGen,
                        ramReservedBytes: 0,
                        diskReservedBytes: 0,
                        guestInternalRAMBytes: 0,
                        guestInternalDiskBytes: 0
                    )
                    let hasOtherActiveOnGuest = active.contains {
                        $0.leaseId != record.leaseId &&
                        $0.host == record.host &&
                        $0.guest == record.guest &&
                        $0.state.holdsResources
                    }
                    if !hasOtherActiveOnGuest {
                        _ = try store.updateGuestInstanceState(host: record.host, guest: record.guest, state: .released)
                    }
                    governor.releaseWorkload(record.leaseId, on: key, releaseHostIfIdle: !hasOtherActiveOnGuest)
                    releasedConfirmedDead.append(record.leaseId)
                case .running, .unverified:
                    let updated = try store.updateState(leaseId: record.leaseId, state: next, bootGeneration: bootGen)
                    _ = try store.updateGuestInstanceState(host: record.host, guest: record.guest, state: next, bootGeneration: bootGen)
                    recoverIntoGovernor(updated, state: .running, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    if next == .running { keptRunning.append(updated.leaseId) }
                    else { markedUnverified.append(updated.leaseId) }
                    if updated.cancelRequested { cancelRequestedIds.append(updated.leaseId) }
                case .reserving:
                    throw GuestReservationStore.Failure.invalidRecord("Invalid recovery transition")
                }
            }

            // Recover any warm idle physical guest instances (e.g. a 16 GiB VM still running
            // after its last job exited with `releaseHostIfIdle: false`).
            for inst in activeInstances {
                let key = Self.guestKey(host: inst.host, guest: inst.guest)
                if seenInstanceKeys.contains(key) { continue }
                let refreshed = try store.guestInstance(host: inst.host, guest: inst.guest) ?? inst
                guard refreshed.state.holdsResources else { continue }
                let hostRes = ResourceGovernor.Reservation(
                    platform: refreshed.platform,
                    guestRAMBytes: refreshed.configuredRAMBytes, remoteDesktop: refreshed.host != "local"
                )
                let next = try GuestScheduling.recover(refreshed.state, web: false, zero: false, cancelled: false) {
                    let synthetic = GuestReservationStore.Record(
                        host: refreshed.host,
                        guest: refreshed.guest,
                        platform: refreshed.platform,
                        workloadKind: .vmGuest,
                        bootGeneration: bootGen,
                        jobId: refreshed.processIdentity ?? refreshed.guest,
                        leaseId: "guest-instance-\(key)",
                        ramReservedBytes: refreshed.hostRAMReservedBytes,
                        diskReservedBytes: refreshed.hostDiskReservedBytes,
                        guestInternalRAMBytes: 0,
                        guestInternalDiskBytes: 0,
                        requiresForeground: false,
                        measured: false,
                        state: refreshed.state,
                        configuredHostRAMBytes: refreshed.configuredRAMBytes,
                        processId: refreshed.processId,
                        processIdentity: refreshed.processIdentity
                    )
                    return probe(synthetic)
                }
                switch next {
                case .paused:
                    governor.recoverHostGuest(key, reservation: hostRes, state: .paused)
                case .suspended:
                    governor.recoverHostGuest(key, reservation: hostRes, state: .suspended)
                case .running, .unverified, .released:
                    _ = try store.updateGuestInstanceState(host: refreshed.host, guest: refreshed.guest,
                                                          state: next, bootGeneration: bootGen)
                    if next == .released { governor.release(key) }
                    else { governor.recoverHostGuest(key, reservation: hostRes, state: .running) }
                default:
                    throw GuestReservationStore.Failure.invalidRecord("Invalid guest recovery transition")
                }
            }

            // Re-scan ALL queued guest queues after recovery in case confirmed-dead leases freed capacity!
            let promoted = try promoteEligibleQueuedWorkloadsUnlocked()
            let remainingQueued = try store.queuedRecords().count

            return RecoveryReport(
                bootGeneration: bootGen,
                keptRunning: keptRunning,
                keptPaused: keptPaused,
                keptSuspended: keptSuspended,
                markedUnverified: markedUnverified,
                markedReprobeRequired: markedReprobeRequired,
                releasedConfirmedDead: releasedConfirmedDead,
                cancelRequested: cancelRequestedIds,
                promotedFromQueue: promoted,
                queuedCount: remainingQueued
            )
        }
    }

    // MARK: - Private Helpers

    private func defaultConfiguredRAM(for platform: FaberPlatform) -> UInt64 {
        faber_guest_memory_v1(ProjectTargetPolicy.platformID(platform), 0, true)
    }

    // SQLite owns the display across processes. A cached holder is only a
    // handle for removing the workload once another process closes its lease.
    private func foregroundOwner(host: String, guest: String, key: String) throws -> GuestReservationStore.Record? {
        guard let cached = state.withLock({ $0.foregroundHolderByGuest[key] }) else {
            return try store.activeForegroundRecord(host: host, guest: guest)
        }
        let snapshot = try store.startupSnapshot(leaseId: cached, host: host, guest: guest)
        if faber_startup_prune_v1(true, cached == snapshot.owner?.leaseId, snapshot.original?.state.isActive != true) {
            _ = try projectStartup(snapshot, replacing: cached, key: key)
        }
        return snapshot.owner
    }

    // Unverified and pending leases carry full cost. Their actual state stays
    // in the durable record and recovery report.
    private func chargeState(_ state: GuestReservationStore.ReservationState) -> ResourceGovernor.State {
        switch state {
        case .paused: .paused
        case .suspended: .suspended
        default: .running
        }
    }

    private func syncInstance(_ instance: GuestReservationStore.GuestInstance, key: String) {
        governor.synchronizeHostGuest(key, reservation: .init(platform: instance.platform,
            guestRAMBytes: instance.configuredRAMBytes, remoteDesktop: instance.host != "local"), state: chargeState(instance.state))
    }

    /// Reconstruct the charge from committed facts, ignoring the stale probe.
    private func projectStartup(_ snapshot: GuestReservationStore.StartupSnapshot, replacing id: String,
                                key: String) throws -> GuestReservationStore.Record? {
        let action = faber_startup_projection_v1(snapshot.original?.state.holdsResources == true,
            snapshot.owner != nil, snapshot.instance?.state.holdsResources == true)
        if action != 1 { forgetWorkload(id, key: key, releaseHostIfIdle: action == 0) }
        if let instance = snapshot.instance, instance.state.holdsResources {
            syncInstance(instance, key: key)
        }
        switch action {
        case 0, 3: return nil
        case 1, 2:
            guard let restored = action == 1 ? snapshot.original : snapshot.owner else {
                throw GuestReservationStore.Failure.invalidRecord("Missing committed startup workload")
            }
            recoverIntoGovernor(restored, state: chargeState(restored.state), instance: snapshot.instance)
            return restored
        default:
            throw GuestReservationStore.Failure.invalidRecord("Invalid startup projection")
        }
    }

    private func forgetWorkload(_ id: String, key: String, releaseHostIfIdle: Bool) {
        governor.releaseWorkload(id, on: key, releaseHostIfIdle: releaseHostIfIdle)
        state.withLock { s in
            s.activeLeases[id] = nil
            s.requestsByLease[id] = nil
            if s.foregroundHolderByGuest[key] == id { s.foregroundHolderByGuest[key] = nil }
        }
    }

    private func enqueueUnlocked(
        request: GuestJobRequest,
        budget: ResourceGovernor.WorkloadBudget,
        leaseId: String,
        bootGen: UInt64,
        key: String,
        reason: String
    ) throws -> GuestLeaseDecision {
        let record = GuestReservationStore.Record(
            host: request.host,
            guest: request.guest,
            platform: request.platform,
            workloadKind: request.workloadKind,
            bootGeneration: bootGen,
            jobId: request.jobId,
            leaseId: leaseId,
            ramReservedBytes: 0,
            diskReservedBytes: 0,
            guestInternalRAMBytes: budget.guestInternalRAMBytes,
            guestInternalDiskBytes: budget.guestInternalDiskBytes,
            requiresForeground: request.requiresExclusiveForeground,
            measured: request.measured,
            state: .queued,
            configuredHostRAMBytes: request.hostGuestRAMBytes
        )
        try store.insert(record)
        let position = state.withLock { s -> Int in
            var queue = s.fifoQueueByGuest[key] ?? []
            queue.append(leaseId)
            s.fifoQueueByGuest[key] = queue
            s.requestsByLease[leaseId] = request
            return queue.count
        }
        return .queued(leaseId: leaseId, position: position, reason: reason)
    }

    private func recoverIntoGovernor(
        _ record: GuestReservationStore.Record,
        state status: ResourceGovernor.State,
        instance: GuestReservationStore.GuestInstance?
    ) {
        let key = Self.guestKey(host: record.host, guest: record.guest)
        let hostPlatform: FaberPlatform = instance?.platform ?? (record.platform == .web ? .macos : record.platform)
        let hostRAMOverride: UInt64?
        let legacy = faber_guest_memory_v1(ProjectTargetPolicy.platformID(hostPlatform), record.ramReservedBytes, false)
        switch faber_memory_source_v1(instance != nil, record.configuredHostRAMBytes != nil, legacy > 0) {
        case 1: hostRAMOverride = instance?.configuredRAMBytes
        case 2: hostRAMOverride = record.configuredHostRAMBytes
        case 3: hostRAMOverride = legacy
        default: hostRAMOverride = nil
        }
        let hostRes = ResourceGovernor.Reservation(platform: hostPlatform, guestRAMBytes: hostRAMOverride,
                                                   remoteDesktop: record.host != "local" && record.platform != .web)
        let budget = ResourceGovernor.WorkloadBudget(
            workloadId: record.leaseId,
            guestId: key,
            kind: record.workloadKind,
            hostGuestReservation: hostRes,
            guestInternalRAMBytes: record.guestInternalRAMBytes,
            guestInternalDiskBytes: record.guestInternalDiskBytes,
            requiresExclusiveForeground: record.requiresForeground,
            measured: record.measured
        )
        governor.recoverWorkload(budget, state: status)
        let lease = GuestLease(
            leaseId: record.leaseId,
            host: record.host,
            guest: record.guest,
            jobId: record.jobId,
            bootGeneration: record.bootGeneration,
            reusedGuest: record.ramReservedBytes == 0,
            hostRAMReservedBytes: record.ramReservedBytes,
            hostDiskReservedBytes: record.diskReservedBytes,
            guestInternalRAMBytes: record.guestInternalRAMBytes,
            guestInternalDiskBytes: record.guestInternalDiskBytes,
            state: record.state
        )
        state.withLock { s in
            s.activeLeases[record.leaseId] = lease
            if faber_resource_restore_owner_v1(record.requiresForeground, status != .suspended) {
                s.foregroundHolderByGuest[key] = record.leaseId
            }
        }
    }

    private func releaseAndPromoteUnlocked(
        record: GuestReservationStore.Record,
        releaseHostIfIdle: Bool,
        expectedLiveStop: GuestReservationStore.Record? = nil,
        verified: Bool = true,
        preLaunch: Bool = false
    ) throws -> [GuestLease] {
        let key = Self.guestKey(host: record.host, guest: record.guest)
        guard let plan = try store.settle(record, verified: verified, releaseHostIfIdle: releaseHostIfIdle,
                                          expectedLiveStop: expectedLiveStop, preLaunch: preLaunch) else { return [] }
        if plan == .retain {
            state.withLock { s in
                if let lease = s.activeLeases[record.leaseId] {
                    s.activeLeases[record.leaseId] = GuestLease(
                        leaseId: lease.leaseId, host: lease.host, guest: lease.guest, jobId: lease.jobId,
                        bootGeneration: lease.bootGeneration, reusedGuest: lease.reusedGuest,
                        hostRAMReservedBytes: lease.hostRAMReservedBytes, hostDiskReservedBytes: lease.hostDiskReservedBytes,
                        guestInternalRAMBytes: lease.guestInternalRAMBytes, guestInternalDiskBytes: lease.guestInternalDiskBytes,
                        state: .unverified
                    )
                }
            }
            return []
        }
        forgetWorkload(record.leaseId, key: key, releaseHostIfIdle: plan.releaseHostIfIdle)

        // Re-scan ALL capacity-waiting guest queues (not just `record.guest`) in global FIFO order!
        return try promoteEligibleQueuedWorkloadsUnlocked()
    }

    /// Public entry point to scan and atomically promote any eligible FIFO-queued workloads.
    /// Safe under concurrent multi-connection calls: only the caller whose conditional SQLite
    /// `UPDATE ... WHERE lease_id=? AND state='queued' AND cancel_requested=0 AND boot_generation=?`
    /// yields `sqlite3_changes == 1` receives the promoted `GuestLease`.
    @discardableResult
    public func promoteEligibleQueuedWorkloads() throws -> [GuestLease] {
        try stateLock.withLock {
            try promoteEligibleQueuedWorkloadsUnlocked()
        }
    }

    private func promoteEligibleQueuedWorkloadsUnlocked() throws -> [GuestLease] {
        var promoted: [GuestLease] = []
        var blockedForegroundGuests: Set<String> = []
        let allQueued = try store.queuedRecords()
        let bootGen = try store.currentBootGeneration()
        let hostCeiling = governor.usage.memoryCeilingBytes > ResourceGovernor.baselineBytes
            ? governor.usage.memoryCeilingBytes - ResourceGovernor.baselineBytes
            : 0

        for queuedRecord in allQueued {
            let nextLeaseId = queuedRecord.leaseId
            let key = Self.guestKey(host: queuedRecord.host, guest: queuedRecord.guest)
            func queuePlan(_ stage: GuestScheduling.Stage) throws -> GuestScheduling.Queue {
                try GuestScheduling.queue(stage, foreground: queuedRecord.requiresForeground,
                    blocked: blockedForegroundGuests.contains(key), cancelled: queuedRecord.cancelRequested)
            }
            guard try queuePlan(.waiting) == .attempt else { continue }
            let nextRequest: GuestJobRequest = state.withLock { $0.requestsByLease[nextLeaseId] } ?? GuestJobRequest(
                host: queuedRecord.host,
                guest: queuedRecord.guest,
                platform: queuedRecord.platform,
                workloadKind: queuedRecord.workloadKind,
                jobId: queuedRecord.jobId,
                hostGuestRAMBytes: queuedRecord.configuredHostRAMBytes,
                guestInternalRAMBytes: queuedRecord.guestInternalRAMBytes,
                guestInternalDiskBytes: queuedRecord.guestInternalDiskBytes,
                requiresExclusiveForeground: queuedRecord.requiresForeground,
                measured: queuedRecord.measured
            )
            let activeFG = try foregroundOwner(host: nextRequest.host, guest: nextRequest.guest, key: key)?.jobId
            let budget = nextRequest.workloadBudget(leaseId: nextLeaseId)
            let preflight = governor.dryRun(budget, at: volumeURL, activeForegroundJob: activeFG)
            guard preflight.availability == .available else {
                if try queuePlan(.shortage) == .fence { blockedForegroundGuests.insert(key) }
                continue
            }
            let hostPlatform: FaberPlatform = (nextRequest.platform == .web && !nextRequest.standaloneHostPlatform)
                ? .macos : nextRequest.platform
            let configuredRAM = nextRequest.hostGuestRAMBytes ?? defaultConfiguredRAM(for: hostPlatform)
            let internalLimits = governor.guestInternalUsage(for: key)
            let outcome = try store.promoteQueuedRecord(
                leaseId: nextLeaseId,
                expectedBootGeneration: queuedRecord.bootGeneration,
                targetBootGeneration: bootGen,
                ramReservedBytes: preflight.incrementalHostRAMBytes,
                diskReservedBytes: preflight.incrementalHostDiskBytes,
                guestInternalRAMBytes: budget.guestInternalRAMBytes,
                guestInternalDiskBytes: budget.guestInternalDiskBytes,
                hostPlatform: hostPlatform,
                configuredHostRAMBytes: configuredRAM,
                hostInstanceRAMBytes: budget.hostGuestReservation.ramBytes,
                hostInstanceDiskBytes: budget.hostGuestReservation.growthBytes,
                reusedGuest: preflight.reusedGuestId != nil,
                hostRAMCeilingBytes: hostCeiling,
                guestInternalRAMCeilingBytes: internalLimits.internalRAMBudgetBytes,
                guestInternalDiskCeilingBytes: internalLimits.internalDiskBudgetBytes,
                hostDiskCeilingBytes: governor.diskBudget(at: volumeURL),
                heavyLimit: governor.usage.maxActiveHeavyVMs
            )
            let stage: GuestScheduling.Stage = switch outcome {
            case .notEligible: .lost
            case .foregroundContended: .contended
            case .capacityInsufficient: .shortage
            case .promoted: .promoted
            }
            let plan = try queuePlan(stage)
            switch plan {
            case .discard:
                state.withLock { $0.fifoQueueByGuest[key]?.removeAll { $0 == nextLeaseId } }
                continue
            case .fence:
                blockedForegroundGuests.insert(key)
                continue
            case .skip:
                continue
            case .admit, .admitAndFence:
                break
            case .attempt:
                throw GuestReservationStore.Failure.invalidRecord("Invalid promotion transition")
            }
            do {
                _ = try governor.admitWorkload(budget, at: volumeURL, activeForegroundJob: activeFG)
            } catch {
                _ = try? store.updateState(leaseId: nextLeaseId, state: .queued, ramReservedBytes: 0, diskReservedBytes: 0)
                if plan == .admitAndFence {
                    blockedForegroundGuests.insert(key)
                }
                continue
            }
            let lease = GuestLease(
                leaseId: nextLeaseId,
                host: nextRequest.host,
                guest: nextRequest.guest,
                jobId: nextRequest.jobId,
                bootGeneration: bootGen,
                reusedGuest: preflight.reusedGuestId != nil,
                hostRAMReservedBytes: preflight.incrementalHostRAMBytes,
                hostDiskReservedBytes: preflight.incrementalHostDiskBytes,
                guestInternalRAMBytes: budget.guestInternalRAMBytes,
                guestInternalDiskBytes: budget.guestInternalDiskBytes,
                state: .reserving
            )
            state.withLock { s in
                s.fifoQueueByGuest[key]?.removeAll { $0 == nextLeaseId }
                s.activeLeases[nextLeaseId] = lease
                if plan == .admitAndFence {
                    s.foregroundHolderByGuest[key] = nextLeaseId
                }
            }
            promoted.append(lease)
            if plan == .admitAndFence {
                blockedForegroundGuests.insert(key)
            }
        }
        return promoted
    }
}

// MARK: - LocalVMManager Coordinator Conformance

extension GuestScheduler: VMReservationCoordinator {
    public func reserveVMStart(
        platform: FaberPlatform,
        guestId: String,
        hostGuestRAMBytes: UInt64?,
        at volumeURL: URL
    ) throws -> String {
        let req = GuestJobRequest(
            host: "local",
            guest: guestId,
            platform: platform,
            workloadKind: .vmGuest,
            jobId: "vm-start-\(guestId)",
            hostGuestRAMBytes: hostGuestRAMBytes,
            requiresExclusiveForeground: true,
            measured: false
        )
        let decision = try submit(req, at: volumeURL, enqueueOnTemporaryShortage: false)
        switch decision {
        case .admitted(let lease):
            return lease.leaseId
        case .queued(_, _, let reason), .rejected(let reason):
            let res = ResourceGovernor.Reservation(platform: platform, guestRAMBytes: hostGuestRAMBytes)
            throw ResourceGovernor.Refusal(
                reason: reason,
                usage: governor.usage,
                requestedBytes: res.ramBytes,
                requiredDiskBytes: ResourceGovernor.diskFloorBytes
                    .addingSaturatedForControl(governor.usage.cloneGrowthBytes)
                    .addingSaturatedForControl(res.growthBytes),
                availableDiskBytes: ResourceGovernor.availableCapacity(at: volumeURL)
            )
        case .unavailable(let remediation):
            let res = ResourceGovernor.Reservation(platform: platform, guestRAMBytes: hostGuestRAMBytes)
            throw ResourceGovernor.Refusal(
                reason: remediation,
                usage: governor.usage,
                requestedBytes: res.ramBytes,
                requiredDiskBytes: ResourceGovernor.diskFloorBytes
                    .addingSaturatedForControl(governor.usage.cloneGrowthBytes)
                    .addingSaturatedForControl(res.growthBytes),
                availableDiskBytes: ResourceGovernor.availableCapacity(at: volumeURL)
            )
        }
    }

    public func confirmVMStarted(
        leaseId: String,
        guestId: String,
        configuredRAMBytes: UInt64,
        processId: Int32?,
        processIdentity: String?
    ) throws {
        try stateLock.withLock {
            let instance = try store.completeStartup(leaseId: leaseId, guest: guestId, ram: configuredRAMBytes,
                                                    pid: processId, identity: processIdentity)
            let key = Self.guestKey(host: instance.host, guest: guestId)
            forgetWorkload(leaseId, key: key, releaseHostIfIdle: false)
            syncInstance(instance, key: key)
            _ = try promoteEligibleQueuedWorkloadsUnlocked()
        }
    }

    public func failVMStart(leaseId: String, confirmedNotRunning: Bool) throws {
        _ = try failLaunch(leaseId: leaseId, confirmedNotRunning: confirmedNotRunning, releaseHostIfIdle: true)
    }

    public func confirmVMStopped(platform: FaberPlatform, guestId: String, verified: Bool) throws {
        let records = try store.activeRecords(host: "local", guest: guestId)
        for rec in records where rec.state.holdsResources {
            _ = try confirmExit(leaseId: rec.leaseId, verified: verified, releaseHostIfIdle: true)
        }
        if verified {
            _ = try store.updateGuestInstanceState(host: "local", guest: guestId, state: .released)
            if records.isEmpty { governor.release(guestId) }
        }
    }

    public func confirmVMStopped(
        leaseId: String,
        platform: FaberPlatform,
        guestId: String,
        verified: Bool,
        expectedProcessIdentity: String?
    ) throws {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId),
                  record.host == "local",
                  record.guest == guestId else {
                return
            }
            if record.state.holdsResources {
                _ = try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: true, verified: verified)
                return
            }
            if verified, let expectedProcessIdentity,
               try store.releaseSettledStartupInstance(
                   leaseId: leaseId,
                   host: "local",
                   guest: guestId,
                   expectedProcessIdentity: expectedProcessIdentity
               ) {
                governor.release(guestId)
            }
        }
    }
}

private extension UInt64 {
    func addingSaturatedForControl(_ rhs: UInt64) -> UInt64 {
        let (result, overflow) = addingReportingOverflow(rhs)
        return overflow ? .max : result
    }
}
