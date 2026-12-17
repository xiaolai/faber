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
#endif
