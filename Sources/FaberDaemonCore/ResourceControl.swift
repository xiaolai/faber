#if !FABER_APP_STORE
import Darwin
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization

enum CheckpointFailure: Error { case resumeUnverified }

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
        switch charge.platform {
        case .macos, .windows, .linux:
            return charge.ramBytes > ResourceGovernor.gib ? charge.ramBytes - ResourceGovernor.gib : nil
        case .ios, .android, .harmony:
            let overhead = ResourceGovernor.gib / 2
            return charge.ramBytes > overhead ? charge.ramBytes - overhead : nil
        case .web:
            return charge.ramBytes
        }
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

    func guestJobRequest(for request: SessionStart, charge: ResourceGovernor.Reservation) throws -> GuestJobRequest {
        let resolvedDevice = try (runtime as? RuntimeSessions)?.resolvedGuestDevice(for: request) ?? request.device
        let remoteHost = (runtime as? RuntimeSessions)?.remoteSSHHost(for: request.platform)
        let canonical = GuestScheduler.canonicalGuestDescriptor(
            platform: request.platform,
            host: remoteHost ?? "local",
            device: resolvedDevice,
            targetId: request.targetId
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
        // Pin the runner profile selection through charging, lock acquisition and launch.
        let request: SessionStart
        if let sessions = runtime as? RuntimeSessions, let platform = LivePlatform(rawValue: initial.platform.rawValue),
           LocalVMManager.supportedPlatforms.contains(platform) {
            let device = try sessions.resolvedGuestDevice(for: initial) ?? LocalVMManager.defaultVMName(for: platform)
            request = SessionStart(targetId: initial.targetId, platform: initial.platform, device: device,
                                   posture: initial.posture, viewport: initial.viewport, baseURL: initial.baseURL,
                                   bundleId: initial.bundleId, manifestPath: initial.manifestPath)
        } else {
            request = initial
        }
        try requireStartCapability(request)
        if request.posture != nil && !(request.platform == .linux && request.posture == .desktop &&
            LocalVMManager.isManagedLinuxDesktop(.linux, name: request.device)) {
            try requireCapability(.posture, for: request.platform)
        }
        let entry = try routerSchedulerEntry()
        let scheduler = entry.scheduler
        let charge = try runtime.reservation(for: request)
        let jobRequest = try guestJobRequest(for: request, charge: charge)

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
            // Conservative failure policy: keep `.unverified` reservation by default unless
            // the error provably refused pre-launch before spawning any guest/driver.
            let preLaunchRefusal = GuestScheduler.isPreLaunchRefusal(error)
            _ = try? scheduler.failLaunch(
                leaseId: lease.leaseId,
                confirmedNotRunning: preLaunchRefusal,
                releaseHostIfIdle: preLaunchRefusal
            )
            throw error
        }

        let record: Session
        do {
            guard live.platform.rawValue == request.platform.rawValue else {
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
                _ = try? scheduler.failLaunch(
                    leaseId: lease.leaseId,
                    confirmedNotRunning: true,
                    releaseHostIfIdle: true
                )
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
        if record.platform == .linux, let message = live.metadata["linuxLaunchError"] {
            if live.metadata["linuxBootedHere"] == "1", (try? stopUnderOwnershipLock(record)) != nil {
                throw JSONRPCError.offline(message + " The VM was stopped. Retry target up after correcting the build.")
            }
            linuxRefreshErrors.withLock { $0[record.session] = message }
            throw JSONRPCError.offline(message + " Release the running VM with faber target down --id \(record.session) before retrying.")
        }
        return try JSONValue(encoding: record)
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
                guard session.targetId == rec.jobId, session.platform == rec.platform,
                      !preRecoveryRecords.contains(where: { $0.processIdentity == session.session }) else { return false }
                let descriptor = GuestScheduler.canonicalGuestDescriptor(
                    platform: session.platform, host: rec.host, device: session.device, targetId: session.targetId
                )
                return descriptor.guest == rec.guest
            }
            guard matches.count == 1, let match = matches.first,
                  preRecoveryRecords.filter({ $0.jobId == rec.jobId && $0.guest == rec.guest &&
                      $0.host == rec.host && $0.state == .reserving }).count == 1 else { continue }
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
        if let runtimeSessions, hasTrackedVM {
            for vm in runtimeSessions.windows.list().vms {
                let faberPlatform = PlatformCapabilityMetadata.descriptor(for: vm.platform).faberPlatform
                let key = LocalVMManager.canonicalGuestKey(platform: faberPlatform, vmName: vm.vmName)
                vmStateByGuestKey[key] = vm.state
            }
        }
        let vmStatesSnapshot = vmStateByGuestKey
        let hasLiveRuntimeProbe = runtimeSessions != nil

        // Reconcile persisted GuestReservationStore records first.
        let report = try scheduler.recover(
            probe: { rec in
                // 1. Direct OS process check when a local PID was recorded.
                if rec.host == "local", let pid = rec.processId, pid > 0 {
                    if kill(pid, 0) == 0 || errno == EPERM {
                        return .alive
                    }
                    if errno == ESRCH {
                        // Only confirm exited if no live VM or adapter registration contradicts it.
                        if let vmState = vmStatesSnapshot[rec.guest],
                           vmState == "running" || vmState == "paused" {
                            return .alive
                        }
                        if let identity = rec.processIdentity, liveRegistrationBySessionId[identity] != nil {
                            return .unknown
                        }
                        return .exited
                    }
                }
                // 2. Live VM / adapter driver probe when running against real RuntimeSessions.
                if hasLiveRuntimeProbe {
                    if rec.host == "local", let vmState = vmStatesSnapshot[rec.guest] {
                        if vmState == "running" || vmState == "paused" {
                            return .alive
                        }
                        if vmState == "stopped" {
                            if let identity = rec.processIdentity, liveRegistrationBySessionId[identity] != nil {
                                return .unknown
                            }
                            return .exited
                        }
                    }
                    if let identity = rec.processIdentity,
                       let reg = liveRegistrationBySessionId[identity] {
                        return (reg.status == "running" || reg.status == "live") ? .alive : .unknown
                    }
                    // Never trust SQLite alone when no live process/VM/driver evidence confirms exit or liveness.
                    return .unknown
                }
                // 3. Non-RuntimeSessions test doubles without PID: stay conservative on pre-launch/unverified.
                if rec.state == .reserving || rec.state == .unverified {
                    return .unknown
                }
                if let sess = rec.processIdentity.flatMap({ sessionById[$0] }) ?? sessionById[rec.guest] {
                    return sess.status == "unverified" ? .unknown : .alive
                }
                return .unknown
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
            live.host != "local" && (live.platform == .macos || (live.platform == .windows && live.metadata["vmPID"] == nil))
        }

        // Recover ONLY legacy SQLiteLedger sessions that predate or sit outside GuestReservationStore.
        for session in sessions where !trackedSessionIds.contains(session.session) {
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

        // A crash can interrupt the hand-off between the adapter registry
        // and SQLite. Keep the guest charged and allow only verified cleanup,
        // without double-charging guests already tracked in GuestReservationStore.
        if let runtime = runtimeSessions {
            let known = Set(sessions.map(\.session))
            for live in liveRegistrations where live.platform != .web && !known.contains(live.sessionId) {
                guard let platform = FaberPlatform(rawValue: live.platform.rawValue) else { continue }
                let device = live.metadata["vmName"] ?? live.metadata["instance"] ?? live.device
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
                if !trackedSessionIds.contains(live.sessionId) && !trackedGuestKeys.contains(canonicalGuest) {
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

    func stop(_ current: Session) throws -> JSONValue {
        try withOwnership(current.platform) { try stopUnderOwnershipLock(current) }
    }

    private func stopUnderOwnershipLock(_ current: Session) throws -> JSONValue {
        let outcome = try runtime.stop(current)
        if outcome == .detached, current.platform != .web {
            let peers = try ledger.sessions(platform: current.platform)
            guard peers.contains(where: { $0.session != current.session && $0.device == current.device &&
                $0.ramReservedBytes >= current.ramReservedBytes }) else {
                throw JSONRPCError.offline("Guest exit was not verified. The RAM reservation remains active.")
            }
        }
        let entry = try routerSchedulerEntry()
        let matches = try entry.scheduler.store.activeRecords().filter {
            $0.processIdentity == current.session && $0.platform == current.platform && $0.state.holdsResources
        }
        guard matches.count <= 1 else { throw JSONRPCError.offline("Ambiguous guest reservation") }
        try ledger.stopSession(current.session)
        if let record = matches.first {
            let guestStopped = record.platform == .web ? record.workloadKind == .browserPreview : outcome == .stopped
            _ = try entry.scheduler.confirmExit(
                leaseId: record.leaseId, verified: true, releaseHostIfIdle: guestStopped
            )
        } else {
            // Old sessions predating the lease store were charged by adapter ID.
            governor.release(current.session)
        }
        entry.leaseBySession.withLock { $0[current.session] = nil }
        media.end(session: current.session)
        if outcome == .detached {
            return .object(["ok": .bool(true), "verifiedDead": .bool(false), "detached": .bool(true)])
        }
        return .object(["ok": .bool(true), "verifiedDead": .bool(true)])
    }

    /// Called under the session lane. Invalidate references before any
    /// potentially state-changing driver operation, even if the reply is lost.
    func checkpoint(_ op: CheckpointOperation, _ session: Session) throws -> JSONValue {
        let id = session.session
        guard [.macos, .linux, .windows].contains(session.platform) else {
            throw JSONRPCError.offline("This target has no VM checkpoint driver.")
        }
        guard session.status == (op == .resume ? "suspended" : "running") else {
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
        if op == .resume {
            let ram = try ledger.suspendedRAM(id)
            try governor.reserveResume(govKey)
            do {
                if let leaseRec { try entry.scheduler.reserveResume(leaseRec, ram: ram) }
            } catch {
                governor.markSuspended(govKey)
                throw error
            }
            do {
                try ledger.beginResume(id)
            } catch {
                if let leaseId { try entry.scheduler.confirmSuspended(leaseId: leaseId) }
                governor.markSuspended(govKey)
                throw error
            }
            do { try runtime.checkpoint(op, session: session, tag: tag) }
            catch CheckpointFailure.resumeUnverified {
                throw JSONRPCError.offline("Resume was not confirmed. RAM remains reserved until a verified stop.")
            } catch {
                try ledger.finishResume(id, running: false)
                if let leaseId { try entry.scheduler.confirmSuspended(leaseId: leaseId) }
                governor.markSuspended(govKey)
                throw error
            }
            if let leaseId { _ = try entry.scheduler.confirmLaunched(leaseId: leaseId, processIdentity: id) }
            try ledger.finishResume(id, running: true)
        } else {
            try governor.checkDiskHeadroom()
            if op != .snapshot {
                try ledger.advanceEpoch(id)
                media.end(session: id)
            }
            try runtime.checkpoint(op, session: session, tag: tag)
            if op == .suspend {
                try ledger.confirmSuspension(id)
                if let leaseId {
                    try entry.scheduler.confirmSuspended(leaseId: leaseId)
                } else {
                    governor.markSuspended(govKey)
                }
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
        targetId: String? = nil
    ) -> CanonicalGuestDescriptor {
        let trimmedHost = host?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalHost = (trimmedHost?.isEmpty == false) ? trimmedHost! : "local"
        let trimmedDevice = device?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDevice = (trimmedDevice?.isEmpty == false) ? trimmedDevice! : nil
        let trimmedTarget = targetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTarget = (trimmedTarget?.isEmpty == false) ? trimmedTarget! : nil

        switch platform {
        case .web:
            let formalProduct: WebBrowserProduct? = {
                if let normalizedDevice, let parsed = try? WebBrowserProduct.parse(normalizedDevice) {
                    return parsed
                }
                if let normalizedTarget, let parsed = try? WebBrowserProduct.parse(normalizedTarget) {
                    return parsed
                }
                return nil
            }()
            if let product = formalProduct {
                let kind: ResourceGovernor.WorkloadKind
                switch product {
                case .safari: kind = .browserSafari
                case .chrome: kind = .browserChrome
                case .firefox: kind = .browserFirefox
                }
                return CanonicalGuestDescriptor(
                    host: canonicalHost,
                    guest: LocalVMManager.canonicalGuestKey(
                        platform: .macos, vmName: LocalVMManager.defaultVMName(for: .macos)
                    ),
                    workloadKind: kind,
                    requiresExclusiveForeground: true,
                    standaloneHostPlatform: false
                )
            }
            let previewGuest = normalizedDevice ?? "web:preview:\(normalizedTarget ?? "default")"
            return CanonicalGuestDescriptor(
                host: canonicalHost,
                guest: previewGuest,
                workloadKind: .browserPreview,
                requiresExclusiveForeground: false,
                standaloneHostPlatform: normalizedDevice == nil
            )
        case .macos, .linux, .windows:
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
        case .ios, .android, .harmony:
            let deviceKey = normalizedDevice ?? normalizedTarget ?? "default"
            return CanonicalGuestDescriptor(
                host: canonicalHost,
                guest: "mobile:\(platform.rawValue):\(deviceKey)",
                workloadKind: .native,
                requiresExclusiveForeground: true,
                standaloneHostPlatform: false
            )
        }
    }

    /// Returns `true` ONLY when `error` provably represents a pre-launch refusal before any
    /// VM, emulator, or WebDriver process could have been started. All other launch errors
    /// default to conservative `.unverified` retention.
    public static func isPreLaunchRefusal(_ error: Error) -> Bool {
        if error is ResourceGovernor.Refusal {
            return true
        }
        if let web = error as? WebBrowserIdentityError {
            switch web {
            case .driverUnavailable, .permissionRequired, .nonLoopbackEndpoint: return true
            default: return false
            }
        }
        if let rpc = error as? JSONRPCError {
            return rpc.code == -32602 || rpc.code == -32601
        }
        if let runtimeError = error as? LiveRuntimeError {
            switch runtimeError {
            case .invalidInput, .invalidRemoteHost, .missingTool, .sandboxRestricted,
                 .adapterNotImplemented, .routeNotFound, .flowNotFound, .platformNotSupportedForRoute:
                return true
            case .sessionNotFound, .commandFailed, .ioFailed:
                return false
            }
        }
        return false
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

    /// Zero-side-effect preflight. Never writes to SQLite, mutates queues, or holds any reservation.
    public func dryRun(_ request: GuestJobRequest, at url: URL? = nil) -> ResourceGovernor.PreflightResult {
        stateLock.withLock {
            let key = Self.guestKey(host: request.host, guest: request.guest)
            let activeFG = resolveActiveForegroundJob(
                host: request.host,
                guest: request.guest,
                key: key,
                bootGeneration: try? store.currentBootGeneration()
            )
            let budget = request.workloadBudget(leaseId: "dryrun-\(request.jobId)")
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
            let activeFG = resolveActiveForegroundJob(
                host: request.host,
                guest: request.guest,
                key: key,
                bootGeneration: bootGen
            )
            let budget = request.workloadBudget(leaseId: leaseId)
            let preflight = governor.dryRun(budget, at: targetURL, activeForegroundJob: activeFG)

            switch preflight.availability {
            case .rejected:
                return .rejected(reason: preflight.remediation ?? "Request exceeds hard resource ceiling")
            case .unavailable:
                return .unavailable(remediation: preflight.remediation ?? "Resources unavailable")
            case .queued:
                if !enqueueOnTemporaryShortage {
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
                    guard enqueueOnTemporaryShortage else { return .rejected(reason: reason) }
                    return try enqueueUnlocked(request: request, budget: budget, leaseId: leaseId,
                                               bootGen: bootGen, key: key, reason: reason)
                } catch GuestReservationStore.Failure.foregroundContended(_, _, let holderLeaseId) {
                    // Another daemon instance sharing the same SQLite DB won the foreground lease!
                    let reason = "Foreground display lock on guest '\(request.guest)' (host '\(request.host)') is held by '\(holderLeaseId ?? "another instance")'"
                    if !enqueueOnTemporaryShortage {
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
                    _ = try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: true)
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
                    if request.requiresExclusiveForeground {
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
            let updated = try store.updateState(
                leaseId: leaseId,
                state: .running,
                processId: processId,
                processIdentity: processIdentity
            )
            _ = try store.updateGuestInstanceState(
                host: updated.host,
                guest: updated.guest,
                state: .running,
                bootGeneration: updated.bootGeneration,
                processId: processId,
                processIdentity: processIdentity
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
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            if !confirmedNotRunning {
                _ = try store.updateState(leaseId: leaseId, state: .unverified)
                _ = try store.updateGuestInstanceState(host: record.host, guest: record.guest, state: .unverified)
                state.withLock { s in
                    if let existing = s.activeLeases[leaseId] {
                        s.activeLeases[leaseId] = GuestLease(
                            leaseId: existing.leaseId,
                            host: existing.host,
                            guest: existing.guest,
                            jobId: existing.jobId,
                            bootGeneration: existing.bootGeneration,
                            reusedGuest: existing.reusedGuest,
                            hostRAMReservedBytes: existing.hostRAMReservedBytes,
                            hostDiskReservedBytes: existing.hostDiskReservedBytes,
                            guestInternalRAMBytes: existing.guestInternalRAMBytes,
                            guestInternalDiskBytes: existing.guestInternalDiskBytes,
                            state: .unverified
                        )
                    }
                }
                return []
            }
            return try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: releaseHostIfIdle)
        }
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
            switch record.state {
            case .queued:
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
            case .reserving, .running, .paused, .suspended, .unverified, .reprobeRequired:
                _ = try store.markCancelRequested(leaseId: leaseId)
                return .cancellationRequestedWhileActive
            case .cancelled, .released:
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
            _ = try store.updateState(leaseId: leaseId, state: .paused)
            _ = try store.updateGuestInstanceState(host: record.host, guest: record.guest, state: .paused)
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
            _ = try store.updateState(
                leaseId: leaseId,
                state: .suspended,
                ramReservedBytes: 0,
                guestInternalRAMBytes: 0
            )
            _ = try store.updateGuestInstanceState(host: record.host, guest: record.guest, state: .suspended)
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
        _ receipt: LiveActionReceipt, candidates: [GuestReservationStore.Record]
    ) throws {
        guard receipt.ok, receipt.action == "stop", let id = receipt.sessionId, !id.isEmpty else { return }
        let platform = PlatformCapabilityMetadata.descriptor(for: receipt.platform).faberPlatform
        let matches = candidates.filter { $0.platform == platform && $0.processIdentity == id && $0.state.holdsResources }
        guard matches.count == 1, let expected = matches.first else { return }
        let guestStopped = platform != .windows && (platform != .web || expected.workloadKind == .browserPreview)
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
            guard verified else {
                _ = try store.updateState(leaseId: leaseId, state: .unverified)
                _ = try store.updateGuestInstanceState(host: record.host, guest: record.guest, state: .unverified)
                return []
            }
            return try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: releaseHostIfIdle)
        }
    }

    public func activeForegroundLeaseId(on guest: String, host: String = "local") -> String? {
        stateLock.withLock {
            let key = Self.guestKey(host: host, guest: guest)
            if let local = state.withLock({ $0.foregroundHolderByGuest[key] }) {
                return local
            }
            return try? store.activeForegroundRecord(host: host, guest: guest)?.leaseId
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

                if record.state == .queued {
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
                    continue
                }

                // Legacy zero-reservation Web record check: never treat as zero-cost!
                if record.platform == .web && (record.state == .reprobeRequired || (record.ramReservedBytes == 0 && record.guestInternalRAMBytes == 0)) {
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
                    continue
                }

                if record.state == .paused {
                    let updated = try store.updateState(leaseId: record.leaseId, state: .paused, bootGeneration: bootGen)
                    recoverIntoGovernor(updated, state: .paused, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    keptPaused.append(updated.leaseId)
                    if updated.cancelRequested { cancelRequestedIds.append(updated.leaseId) }
                    continue
                }

                if record.state == .suspended {
                    let updated = try store.updateState(leaseId: record.leaseId, state: .suspended, bootGeneration: bootGen)
                    recoverIntoGovernor(updated, state: .suspended, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    keptSuspended.append(updated.leaseId)
                    if updated.cancelRequested { cancelRequestedIds.append(updated.leaseId) }
                    continue
                }

                // `.reserving` (crash before launch), `.running` (crash after launch), or `.unverified`:
                let status = probe(record)
                switch status {
                case .exited:
                    let terminalState: GuestReservationStore.ReservationState = record.cancelRequested ? .cancelled : .released
                    _ = try store.updateState(
                        leaseId: record.leaseId,
                        state: terminalState,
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
                case .alive:
                    let updated = try store.updateState(
                        leaseId: record.leaseId,
                        state: .running,
                        bootGeneration: bootGen
                    )
                    _ = try store.updateGuestInstanceState(
                        host: record.host,
                        guest: record.guest,
                        state: .running,
                        bootGeneration: bootGen
                    )
                    recoverIntoGovernor(updated, state: .running, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    keptRunning.append(updated.leaseId)
                    if updated.cancelRequested { cancelRequestedIds.append(updated.leaseId) }
                case .unknown:
                    let updated = try store.updateState(
                        leaseId: record.leaseId,
                        state: .unverified,
                        bootGeneration: bootGen
                    )
                    _ = try store.updateGuestInstanceState(
                        host: record.host,
                        guest: record.guest,
                        state: .unverified,
                        bootGeneration: bootGen
                    )
                    recoverIntoGovernor(updated, state: .running, instance: guestInstance)
                    seenInstanceKeys.insert(key)
                    markedUnverified.append(updated.leaseId)
                    if updated.cancelRequested { cancelRequestedIds.append(updated.leaseId) }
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
                switch refreshed.state {
                case .paused:
                    governor.recoverHostGuest(key, reservation: hostRes, state: .paused)
                case .suspended:
                    governor.recoverHostGuest(key, reservation: hostRes, state: .suspended)
                default:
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
                    switch probe(synthetic) {
                    case .exited:
                        _ = try store.updateGuestInstanceState(
                            host: refreshed.host,
                            guest: refreshed.guest,
                            state: .released,
                            bootGeneration: bootGen
                        )
                        governor.release(key)
                    case .alive:
                        _ = try store.updateGuestInstanceState(
                            host: refreshed.host,
                            guest: refreshed.guest,
                            state: .running,
                            bootGeneration: bootGen
                        )
                        governor.recoverHostGuest(key, reservation: hostRes, state: .running)
                    case .unknown:
                        _ = try store.updateGuestInstanceState(
                            host: refreshed.host,
                            guest: refreshed.guest,
                            state: .unverified,
                            bootGeneration: bootGen
                        )
                        governor.recoverHostGuest(key, reservation: hostRes, state: .running)
                    }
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
        switch platform {
        case .macos, .windows, .linux:
            return 8 * ResourceGovernor.gib
        case .ios, .android, .harmony:
            return 2 * ResourceGovernor.gib
        case .web:
            return ResourceGovernor.WorkloadBudget.defaultInternalRAM(for: .browserPreview)
        }
    }

    private func resolveActiveForegroundJob(
        host: String,
        guest: String,
        key: String,
        bootGeneration: UInt64?
    ) -> String? {
        if let local = state.withLock({ s -> String? in
            guard let holderLease = s.foregroundHolderByGuest[key] else { return nil }
            return s.activeLeases[holderLease]?.jobId ?? holderLease
        }) {
            return local
        }
        if let dbHolder = try? store.activeForegroundRecord(host: host, guest: guest, bootGeneration: bootGeneration) {
            return dbHolder.jobId
        }
        return nil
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
        if let configured = instance?.configuredRAMBytes {
            hostRAMOverride = configured
        } else if let configured = record.configuredHostRAMBytes {
            hostRAMOverride = configured
        } else if record.ramReservedBytes > ResourceGovernor.gib {
            hostRAMOverride = record.ramReservedBytes - ResourceGovernor.gib
        } else {
            hostRAMOverride = nil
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
            if record.requiresForeground && status != .suspended {
                s.foregroundHolderByGuest[key] = record.leaseId
            }
        }
    }

    private func releaseAndPromoteUnlocked(
        record: GuestReservationStore.Record,
        releaseHostIfIdle: Bool,
        expectedLiveStop: GuestReservationStore.Record? = nil
    ) throws -> [GuestLease] {
        let key = Self.guestKey(host: record.host, guest: record.guest)
        let terminalState: GuestReservationStore.ReservationState = record.cancelRequested ? .cancelled : .released
        _ = try store.updateState(
            leaseId: record.leaseId,
            state: terminalState,
            ramReservedBytes: 0,
            diskReservedBytes: 0,
            guestInternalRAMBytes: 0,
            guestInternalDiskBytes: 0,
            expectedLiveStop: expectedLiveStop
        )
        let hasQueuedForGuest = try store.activeRecords(host: record.host, guest: record.guest)
            .contains { $0.state == .queued }
        let hasOtherActiveOnGuest = try store.activeRecords(host: record.host, guest: record.guest)
            .contains { $0.leaseId != record.leaseId && $0.state.holdsResources }
        let shouldReleaseHost = releaseHostIfIdle && !hasQueuedForGuest && !hasOtherActiveOnGuest
        governor.releaseWorkload(record.leaseId, on: key, releaseHostIfIdle: shouldReleaseHost)
        if shouldReleaseHost {
            _ = try store.updateGuestInstanceState(host: record.host, guest: record.guest, state: .released)
        }
        state.withLock { s in
            s.activeLeases[record.leaseId] = nil
            s.requestsByLease[record.leaseId] = nil
            if s.foregroundHolderByGuest[key] == record.leaseId {
                s.foregroundHolderByGuest[key] = nil
            }
        }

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
            if queuedRecord.cancelRequested {
                continue
            }
            let nextLeaseId = queuedRecord.leaseId
            let key = Self.guestKey(host: queuedRecord.host, guest: queuedRecord.guest)
            if queuedRecord.requiresForeground && blockedForegroundGuests.contains(key) {
                continue
            }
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
            let activeFG = resolveActiveForegroundJob(
                host: nextRequest.host,
                guest: nextRequest.guest,
                key: key,
                bootGeneration: bootGen
            )
            let budget = nextRequest.workloadBudget(leaseId: nextLeaseId)
            let preflight = governor.dryRun(budget, at: volumeURL, activeForegroundJob: activeFG)
            guard preflight.availability == .available else {
                // Fair FIFO per guest: if the head foreground job on THIS guest cannot run yet,
                // don't let later foreground jobs for the SAME guest jump ahead of it,
                // while still allowing OTHER guests to wake up if host capacity is available.
                if nextRequest.requiresExclusiveForeground {
                    blockedForegroundGuests.insert(key)
                }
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
            switch outcome {
            case .notEligible:
                // Another instance already promoted or cancelled this queued lease (`sqlite3_changes == 0`).
                state.withLock { s in
                    s.fifoQueueByGuest[key]?.removeAll { $0 == nextLeaseId }
                }
                continue
            case .foregroundContended:
                blockedForegroundGuests.insert(key)
                continue
            case .capacityInsufficient:
                if nextRequest.requiresExclusiveForeground {
                    blockedForegroundGuests.insert(key)
                }
                continue
            case .promoted:
                break
            }
            do {
                _ = try governor.admitWorkload(budget, at: volumeURL, activeForegroundJob: activeFG)
            } catch {
                _ = try? store.updateState(leaseId: nextLeaseId, state: .queued, ramReservedBytes: 0, diskReservedBytes: 0)
                if nextRequest.requiresExclusiveForeground {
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
                if nextRequest.requiresExclusiveForeground {
                    s.foregroundHolderByGuest[key] = nextLeaseId
                }
            }
            promoted.append(lease)
            if nextRequest.requiresExclusiveForeground {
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
        _ = try confirmLaunched(leaseId: leaseId, processId: processId, processIdentity: processIdentity)
        let res = ResourceGovernor.Reservation(platform: .macos, guestRAMBytes: configuredRAMBytes)
        _ = try store.updateGuestInstanceState(
            host: "local",
            guest: guestId,
            state: .running,
            configuredRAMBytes: configuredRAMBytes,
            hostRAMReservedBytes: res.ramBytes,
            processId: processId,
            processIdentity: processIdentity
        )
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
        }
    }
}

private extension UInt64 {
    func addingSaturatedForControl(_ rhs: UInt64) -> UInt64 {
        let (result, overflow) = addingReportingOverflow(rhs)
        return overflow ? .max : result
    }
}
#endif
