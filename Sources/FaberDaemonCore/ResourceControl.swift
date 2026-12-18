#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization

enum CheckpointFailure: Error { case resumeUnverified }

enum CheckpointOperation: String, Sendable { case snapshot, restore, suspend, resume }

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
    func startSession(_ request: SessionStart) throws -> JSONValue {
        try requireCapability(.start, for: request.platform)
        if request.posture != nil { try requireCapability(.posture, for: request.platform) }
        let charge = try runtime.reservation(for: request)
        let pending = UUID().uuidString
        try governor.admit(charge, id: pending)
        var reservationID = pending
        var refund = true
        defer { if refund { governor.release(reservationID) } }
        let live = try runtime.start(request)
        refund = false
        // A duplicate driver ID is ambiguous. Never compensate by removing
        // somebody else's registration or stopping their guest.
        try governor.bind(pending, to: live.sessionId)
        reservationID = live.sessionId
        let record: Session
        do {
            guard live.platform.rawValue == request.platform.rawValue else {
                throw JSONRPCError.offline("Unexpected runtime platform")
            }
            record = try ledger.startSession(targetId: request.targetId, platform: request.platform,
                device: live.device, posture: live.posture?.rawValue,
                captureKind: request.platform == .web ? .continuousVideo : .sampledPreview,
                sessionId: live.sessionId, manifestPath: request.manifestPath,
                ramReservedBytes: charge.ramBytes, diskReservedBytes: charge.growthBytes)
        } catch {
            try runtime.discardStart(live)
            refund = true
            throw error
        }
        return try JSONValue(encoding: record)
    }

    func recoverReservations() throws {
        let sessions = try ledger.sessions(includeSuspended: true)
        for session in sessions {
            let state = ResourceGovernor.State(rawValue: session.status) ?? .running
            let ram = state == .suspended ? try ledger.suspendedRAM(session.session) : session.ramReservedBytes
            let overhead = ResourceGovernor.Reservation(platform: session.platform, guestRAMBytes: 0).ramBytes
            let charge = ResourceGovernor.Reservation(platform: session.platform,
                guestRAMBytes: ram > overhead ? ram - overhead : nil)
            governor.recover(charge, id: session.session, state: state)
        }
        // A crash can interrupt the hand-off between the adapter registry
        // and SQLite. Keep the guest charged and allow only verified cleanup.
        if let runtime = runtime as? RuntimeSessions {
            let known = Set(sessions.map(\.session))
            for live in try runtime.registrations() where live.platform != .web && !known.contains(live.sessionId) {
                guard let platform = FaberPlatform(rawValue: live.platform.rawValue) else { continue }
                let device = live.metadata["vmName"] ?? live.metadata["instance"] ?? live.device
                let ram = LocalVMManager.supportedPlatforms.contains(live.platform)
                    ? try runtime.windows.configuredRAM(platform: live.platform, name: device) : nil
                let charge = ResourceGovernor.Reservation(platform: platform, guestRAMBytes: ram)
                try ledger.startSession(targetId: live.metadata["targetId"] ?? live.sessionId, platform: platform,
                    device: device, posture: live.posture?.rawValue, sessionId: live.sessionId,
                    ramReservedBytes: charge.ramBytes, diskReservedBytes: charge.growthBytes, unverified: true)
                governor.recover(charge, id: live.sessionId, state: .running)
            }
        }
    }

    func evict(_ victim: ResourceGovernor.Eviction) {
        do {
            try serialized(victim.id) {
                guard governor.isCurrent(victim),
                      let current = try ledger.sessions().first(where: { $0.session == victim.id }) else { return }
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
            evictionError.withLock { $0 = "Guest eviction could not be verified. Check target list and retry." }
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
        try ledger.stopSession(current.session)
        governor.release(current.session)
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
        if op == .resume {
            try governor.reserveResume(id)
            do { try ledger.beginResume(id) }
            catch { governor.markSuspended(id); throw error }
            do { try runtime.checkpoint(op, session: session, tag: tag) }
            catch CheckpointFailure.resumeUnverified {
                throw JSONRPCError.offline("Resume was not confirmed. RAM remains reserved until a verified stop.")
            } catch {
                try ledger.finishResume(id, running: false)
                governor.markSuspended(id)
                throw error
            }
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
                governor.markSuspended(id)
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

    public init(
        host: String = "local",
        guest: String = "faber-macos",
        platform: FaberPlatform = .macos,
        workloadKind: ResourceGovernor.WorkloadKind = .native,
        jobId: String,
        hostGuestRAMBytes: UInt64? = nil,
        guestInternalRAMBytes: UInt64? = nil,
        guestInternalDiskBytes: UInt64? = nil,
        requiresExclusiveForeground: Bool = true,
        measured: Bool = false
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
    }

    public func workloadBudget(leaseId: String) -> ResourceGovernor.WorkloadBudget {
        // Web workloads run inside a shared desktop guest VM (macOS by default)
        // rather than a separate zero-cost fourth VM backend.
        let hostPlatform: FaberPlatform = platform == .web ? .macos : platform
        let hostReservation = ResourceGovernor.Reservation(
            platform: hostPlatform,
            guestRAMBytes: hostGuestRAMBytes
        )
        return ResourceGovernor.WorkloadBudget(
            workloadId: leaseId,
            guestId: guest,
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
    public let queuedCount: Int
}

/// Coordinates host VM reservations (`ResourceGovernor`), guest-internal budgets,
/// per-guest foreground serialization, fair FIFO queueing, and crash-safe SQLite recovery.
public final class GuestScheduler: Sendable {
    public let governor: ResourceGovernor
    public let store: GuestReservationStore
    private let volumeURL: URL?

    private struct QueueState {
        var foregroundHolderByGuest: [String: String] = [:] // guest -> leaseId
        var fifoQueueByGuest: [String: [String]] = [:]      // guest -> [leaseId]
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

    /// Zero-side-effect preflight. Never writes to SQLite, mutates queues, or holds any reservation.
    public func dryRun(_ request: GuestJobRequest, at url: URL? = nil) -> ResourceGovernor.PreflightResult {
        stateLock.withLock {
            let activeFG = state.withLock { s -> String? in
                guard let holderLease = s.foregroundHolderByGuest[request.guest] else { return nil }
                return s.activeLeases[holderLease]?.jobId ?? holderLease
            }
            let budget = request.workloadBudget(leaseId: "dryrun-\(request.jobId)")
            return governor.dryRun(budget, at: url ?? volumeURL, activeForegroundJob: activeFG)
        }
    }

    /// Atomically evaluate preflight and either admit (persisting `.reserving` BEFORE launch),
    /// enqueue in fair FIFO order on temporary shortage, or fail closed on hard ceiling / unknown disk.
    public func submit(_ request: GuestJobRequest, at url: URL? = nil) throws -> GuestLeaseDecision {
        try stateLock.withLock {
            let targetURL = url ?? volumeURL
            let leaseId = UUID().uuidString
            let bootGen = try store.currentBootGeneration()
            let activeFG = state.withLock { s -> String? in
                guard let holderLease = s.foregroundHolderByGuest[request.guest] else { return nil }
                return s.activeLeases[holderLease]?.jobId ?? holderLease
            }
            let budget = request.workloadBudget(leaseId: leaseId)
            let preflight = governor.dryRun(budget, at: targetURL, activeForegroundJob: activeFG)

            switch preflight.availability {
            case .rejected:
                return .rejected(reason: preflight.remediation ?? "Request exceeds hard resource ceiling")
            case .unavailable:
                return .unavailable(remediation: preflight.remediation ?? "Resources unavailable")
            case .queued:
                // Persist queued intent without holding any RAM/disk reservation or launching any process.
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
                    state: .queued
                )
                try store.insert(record)
                let position = state.withLock { s -> Int in
                    var queue = s.fifoQueueByGuest[request.guest] ?? []
                    queue.append(leaseId)
                    s.fifoQueueByGuest[request.guest] = queue
                    s.requestsByLease[leaseId] = request
                    return queue.count
                }
                return .queued(
                    leaseId: leaseId,
                    position: position,
                    reason: preflight.queueReason ?? "Temporarily queued"
                )
            case .available:
                // Reserve BEFORE launch: persist `.reserving` first, then commit in governor.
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
                    state: .reserving
                )
                try store.insert(record)
                do {
                    _ = try governor.admitWorkload(budget, at: targetURL, activeForegroundJob: activeFG)
                } catch {
                    _ = try? store.updateState(leaseId: leaseId, state: .released, ramReservedBytes: 0, diskReservedBytes: 0)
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
                        s.foregroundHolderByGuest[request.guest] = leaseId
                    }
                }
                return .admitted(lease)
            }
        }
    }

    public func confirmLaunched(leaseId: String) throws -> GuestLease {
        try stateLock.withLock {
            let updated = try store.updateState(leaseId: leaseId, state: .running)
            let lease = GuestLease(
                leaseId: updated.leaseId,
                host: updated.host,
                guest: updated.guest,
                jobId: updated.jobId,
                bootGeneration: updated.bootGeneration,
                reusedGuest: updated.ramReservedBytes == 0,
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
    /// and launches zero processes; cancelling an active item does NOT prematurely refund.
    public func cancel(leaseId: String) throws -> GuestCancelOutcome {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            switch record.state {
            case .queued:
                _ = try store.updateState(
                    leaseId: leaseId,
                    state: .cancelled,
                    ramReservedBytes: 0,
                    diskReservedBytes: 0,
                    guestInternalRAMBytes: 0,
                    guestInternalDiskBytes: 0
                )
                state.withLock { s in
                    s.fifoQueueByGuest[record.guest]?.removeAll { $0 == leaseId }
                    s.requestsByLease[leaseId] = nil
                }
                return .cancelledBeforeLaunch
            case .reserving, .running, .paused, .suspended, .unverified, .reprobeRequired:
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
            _ = try store.updateState(leaseId: leaseId, state: .paused)
            governor.updateWorkloadState(leaseId, on: record.guest, state: .paused)
        }
    }

    /// Confirm guest suspension (refunds RAM to 0, keeps disk reserved).
    public func confirmSuspended(leaseId: String) throws {
        try stateLock.withLock {
            guard let record = try store.record(leaseId: leaseId) else {
                throw GuestReservationStore.Failure.notFound(leaseId)
            }
            _ = try store.updateState(
                leaseId: leaseId,
                state: .suspended,
                ramReservedBytes: 0,
                guestInternalRAMBytes: 0
            )
            governor.updateWorkloadState(leaseId, on: record.guest, state: .suspended)
        }
    }

    /// Confirm process exit. If `verified == false` (lost exit receipt), transitions to `.unverified`
    /// and REFUSES to refund RAM, disk, or foreground lock. If `verified == true`, refunds and
    /// promotes the next eligible FIFO-queued item(s) for this guest.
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
                return []
            }
            return try releaseAndPromoteUnlocked(record: record, releaseHostIfIdle: releaseHostIfIdle)
        }
    }

    public func activeForegroundLeaseId(on guest: String) -> String? {
        stateLock.withLock {
            state.withLock { $0.foregroundHolderByGuest[guest] }
        }
    }

    public func queuedLeaseIds(on guest: String) -> [String] {
        stateLock.withLock {
            state.withLock { $0.fifoQueueByGuest[guest] ?? [] }
        }
    }

    /// Crash-safe daemon restart recovery. Reconciles live processes, pending pre-launch
    /// reservations, paused/suspended guests, and legacy zero-reservation Web records.
    /// Strictly idempotent across repeated daemon restarts (zero double-deduction).
    @discardableResult
    public func recover(
        probe: @Sendable (GuestReservationStore.Record) -> LiveProcessStatus,
        legacyWebSessions: [SQLiteLedger.Session] = [],
        defaultWebGuest: String = "faber-macos"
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

            let active = try store.activeRecords()
            var keptRunning: [String] = []
            var keptPaused: [String] = []
            var keptSuspended: [String] = []
            var markedUnverified: [String] = []
            var markedReprobeRequired: [String] = []
            var releasedConfirmedDead: [String] = []
            var queuedCount = 0

            // Rebuild in-memory queue/foreground maps cleanly so repeated recovery never duplicates.
            state.withLock { s in
                s.foregroundHolderByGuest.removeAll()
                s.fifoQueueByGuest.removeAll()
                s.activeLeases.removeAll()
            }

            for record in active {
                if record.state == .queued {
                    queuedCount += 1
                    state.withLock { s in
                        var q = s.fifoQueueByGuest[record.guest] ?? []
                        if !q.contains(record.leaseId) { q.append(record.leaseId) }
                        s.fifoQueueByGuest[record.guest] = q
                        if s.requestsByLease[record.leaseId] == nil {
                            s.requestsByLease[record.leaseId] = GuestJobRequest(
                                host: record.host,
                                guest: record.guest,
                                platform: record.platform,
                                workloadKind: record.workloadKind,
                                jobId: record.jobId,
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
                    recoverIntoGovernor(updated, state: .running)
                    markedReprobeRequired.append(updated.leaseId)
                    continue
                }

                if record.state == .paused {
                    recoverIntoGovernor(record, state: .paused)
                    keptPaused.append(record.leaseId)
                    continue
                }

                if record.state == .suspended {
                    recoverIntoGovernor(record, state: .suspended)
                    keptSuspended.append(record.leaseId)
                    continue
                }

                // `.reserving` (crash before launch), `.running` (crash after launch), or `.unverified`:
                let status = probe(record)
                switch status {
                case .exited:
                    _ = try store.updateState(
                        leaseId: record.leaseId,
                        state: .released,
                        bootGeneration: bootGen,
                        ramReservedBytes: 0,
                        diskReservedBytes: 0,
                        guestInternalRAMBytes: 0,
                        guestInternalDiskBytes: 0
                    )
                    governor.releaseWorkload(record.leaseId, on: record.guest, releaseHostIfIdle: true)
                    releasedConfirmedDead.append(record.leaseId)
                case .alive:
                    let updated = try store.updateState(
                        leaseId: record.leaseId,
                        state: .running,
                        bootGeneration: bootGen
                    )
                    recoverIntoGovernor(updated, state: .running)
                    keptRunning.append(updated.leaseId)
                case .unknown:
                    let updated = try store.updateState(
                        leaseId: record.leaseId,
                        state: .unverified,
                        bootGeneration: bootGen
                    )
                    recoverIntoGovernor(updated, state: .running)
                    markedUnverified.append(updated.leaseId)
                }
            }

            return RecoveryReport(
                bootGeneration: bootGen,
                keptRunning: keptRunning,
                keptPaused: keptPaused,
                keptSuspended: keptSuspended,
                markedUnverified: markedUnverified,
                markedReprobeRequired: markedReprobeRequired,
                releasedConfirmedDead: releasedConfirmedDead,
                queuedCount: queuedCount
            )
        }
    }

    private func recoverIntoGovernor(_ record: GuestReservationStore.Record, state status: ResourceGovernor.State) {
        let hostPlatform: FaberPlatform = record.platform == .web ? .macos : record.platform
        let defaultHostRes = ResourceGovernor.Reservation(platform: hostPlatform)
        let hostRAMOverride: UInt64?
        if record.ramReservedBytes > ResourceGovernor.gib {
            hostRAMOverride = record.ramReservedBytes - ResourceGovernor.gib
        } else {
            hostRAMOverride = nil
        }
        let hostRes = record.ramReservedBytes > 0
            ? ResourceGovernor.Reservation(platform: hostPlatform, guestRAMBytes: hostRAMOverride)
            : defaultHostRes
        let budget = ResourceGovernor.WorkloadBudget(
            workloadId: record.leaseId,
            guestId: record.guest,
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
                s.foregroundHolderByGuest[record.guest] = record.leaseId
            }
        }
    }

    private func releaseAndPromoteUnlocked(
        record: GuestReservationStore.Record,
        releaseHostIfIdle: Bool
    ) throws -> [GuestLease] {
        _ = try store.updateState(
            leaseId: record.leaseId,
            state: .released,
            ramReservedBytes: 0,
            diskReservedBytes: 0,
            guestInternalRAMBytes: 0,
            guestInternalDiskBytes: 0
        )
        let hasQueuedForGuest = state.withLock { !($0.fifoQueueByGuest[record.guest] ?? []).isEmpty }
        governor.releaseWorkload(record.leaseId, on: record.guest, releaseHostIfIdle: releaseHostIfIdle && !hasQueuedForGuest)
        state.withLock { s in
            s.activeLeases[record.leaseId] = nil
            s.requestsByLease[record.leaseId] = nil
            if s.foregroundHolderByGuest[record.guest] == record.leaseId {
                s.foregroundHolderByGuest[record.guest] = nil
            }
        }

        // Promote next eligible queued item(s) in strict FIFO order for this guest.
        var promoted: [GuestLease] = []
        let queue = state.withLock { $0.fifoQueueByGuest[record.guest] ?? [] }
        for nextLeaseId in queue {
            guard let nextRequest = state.withLock({ $0.requestsByLease[nextLeaseId] }) else { continue }
            let activeFG = state.withLock { s -> String? in
                guard let holder = s.foregroundHolderByGuest[record.guest] else { return nil }
                return s.activeLeases[holder]?.jobId ?? holder
            }
            let budget = nextRequest.workloadBudget(leaseId: nextLeaseId)
            let preflight = governor.dryRun(budget, at: volumeURL, activeForegroundJob: activeFG)
            guard preflight.availability == .available else {
                // Fair FIFO: if the head of the foreground queue cannot run yet, stop scanning foreground jobs.
                if nextRequest.requiresExclusiveForeground { break }
                continue
            }
            let bootGen = try store.currentBootGeneration()
            _ = try store.updateState(
                leaseId: nextLeaseId,
                state: .reserving,
                bootGeneration: bootGen,
                ramReservedBytes: preflight.incrementalHostRAMBytes,
                diskReservedBytes: preflight.incrementalHostDiskBytes,
                guestInternalRAMBytes: budget.guestInternalRAMBytes,
                guestInternalDiskBytes: budget.guestInternalDiskBytes
            )
            do {
                _ = try governor.admitWorkload(budget, at: volumeURL, activeForegroundJob: activeFG)
            } catch {
                _ = try? store.updateState(leaseId: nextLeaseId, state: .queued, ramReservedBytes: 0, diskReservedBytes: 0)
                break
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
                s.fifoQueueByGuest[record.guest]?.removeAll { $0 == nextLeaseId }
                s.activeLeases[nextLeaseId] = lease
                if nextRequest.requiresExclusiveForeground {
                    s.foregroundHolderByGuest[record.guest] = nextLeaseId
                }
            }
            promoted.append(lease)
            if nextRequest.requiresExclusiveForeground {
                break
            }
        }
        return promoted
    }
}
#endif
